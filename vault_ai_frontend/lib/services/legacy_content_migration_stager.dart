// Opt-in, stage-and-readback-only migration of legacy ciphertext. This
// deliberately has no retirement request: until all V2 readers are live,
// legacy ciphertext must remain available to existing app versions.

import 'dart:convert';

import 'package:cryptography/cryptography.dart'
    show SecretBoxAuthenticationError;

import 'legacy_ciphertext_export_client.dart';
import 'legacy_ciphertext_migration_codec.dart';
import 'vault_key_hierarchy.dart';

Map<String, String> legacyContentMigrationHeaders({
  required String sessionToken,
  required String? deviceId,
}) {
  if (sessionToken.isEmpty || deviceId == null || deviceId.isEmpty) {
    throw StateError('Trusted vault session is unavailable for migration');
  }
  return <String, String>{
    'Authorization': 'Bearer $sessionToken',
    'X-Device-Id': deviceId,
    'Content-Type': 'application/json',
  };
}

class MigrationReply {
  final int statusCode;
  final Object? data;

  const MigrationReply(this.statusCode, this.data);
}

typedef MigrationRequest =
    Future<MigrationReply> Function(
      String method,
      String path, [
      Map<String, dynamic>? body,
    ]);

/// Reports counts only, without record IDs, contents, keys, or proof tokens.
typedef LegacyStageProgress = void Function(
  int itemsVerified,
  int filesVerified,
);

/// Closed-set phase markers for temporary, content-free migration diagnosis.
enum LegacyStagePhase {
  itemsComplete,
  filesListed,
  fileSourceRead,
  filePrepared,
}

class LegacyStageResult {
  final int itemsVerified;
  final int filesVerified;
  final int itemsDeferredForSize;
  final int itemsDeferredForUnreadableSource;
  final int filesDeferredForSize;
  final int filesDeferredForUnreadableSource;
  final int filesDeferredForExtraLegacyData;
  /// Short-lived, source-bound evidence for a separate, owner-approved
  /// completion flow. No retirement is performed by this stager.
  final List<LegacyStageReadbackEvidence> verifiedReadbacks;

  const LegacyStageResult({
    required this.itemsVerified,
    required this.filesVerified,
    this.itemsDeferredForSize = 0,
    this.itemsDeferredForUnreadableSource = 0,
    this.filesDeferredForSize = 0,
    this.filesDeferredForUnreadableSource = 0,
    this.filesDeferredForExtraLegacyData = 0,
    this.verifiedReadbacks = const <LegacyStageReadbackEvidence>[],
  });
}

class LegacyStageReadbackEvidence {
  final bool isFile;
  final String recordId;
  final String sourceSnapshot;
  final String readbackReceipt;
  final DateTime receiptExpiresAt;
  final bool verifiedExtraFields;

  const LegacyStageReadbackEvidence({
    required this.isFile,
    required this.recordId,
    required this.sourceSnapshot,
    required this.readbackReceipt,
    required this.receiptExpiresAt,
    this.verifiedExtraFields = false,
  });
}

class LegacyContentMigrationStager {
  // The current codec holds old ciphertext, plaintext, prepared V2 chunks,
  // and fetched readback chunks at once. Keep automatic unlock-time work
  // below a conservative per-record memory budget until it streams.
  static const int maxAutomaticCiphertextChars = 8 * 1024 * 1024;
  static const int maxOwnerInitiatedFileCiphertextChars = 64 * 1024 * 1024;
  // Only independent V2 status/chunk requests run together. Export grant
  // pages, proof operations, and whole-file verification remain sequential.
  // Keep writes and status preflight at two; readback GETs may use four after
  // the manifest and source have been checked. Every chunk is still fetched.
  static const int maxConcurrentV2Requests = 2;
  static const int maxConcurrentV2ReadbackRequests = 4;

  final bool enabled;
  final bool recoveryEnabled;
  final bool prioritizeUnstagedFiles;
  final bool extraFileMetadataEnabled;
  final bool extraFileMetadataV3Enabled;
  final bool requireReadbackEvidence;
  final int maxFileCiphertextChars;
  final LegacyCiphertextExportClient export;
  final LegacyCiphertextMigrationCodec codec;
  final MigrationRequest request;
  final void Function(LegacyStagePhase)? onPhase;
  final LegacyStageProgress? onProgress;

  const LegacyContentMigrationStager({
    this.enabled = false,
    this.recoveryEnabled = false,
    this.prioritizeUnstagedFiles = false,
    this.extraFileMetadataEnabled = false,
    this.extraFileMetadataV3Enabled = false,
    this.requireReadbackEvidence = false,
    this.maxFileCiphertextChars = maxAutomaticCiphertextChars,
    required this.export,
    required this.codec,
    required this.request,
    this.onPhase,
    this.onProgress,
  });

  Future<LegacyStageResult> stageAndVerify() async {
    if (!enabled) {
      return const LegacyStageResult(itemsVerified: 0, filesVerified: 0);
    }
    if (maxFileCiphertextChars <= 0 ||
        maxFileCiphertextChars > maxOwnerInitiatedFileCiphertextChars) {
      throw ArgumentError('Invalid file migration limit');
    }
    var itemsVerified = 0;
    var filesVerified = 0;
    var itemsDeferredForSize = 0;
    var itemsDeferredForUnreadableSource = 0;
    var filesDeferredForSize = 0;
    var filesDeferredForUnreadableSource = 0;
    var filesDeferredForExtraLegacyData = 0;
    final verifiedReadbacks = <LegacyStageReadbackEvidence>[];
    try {
      final items = await export.listItems();
      for (final item in items) {
        if (item['ciphertext_chars'] is int &&
            (item['ciphertext_chars'] as int) > maxAutomaticCiphertextChars) {
          itemsDeferredForSize++;
          continue;
        }
        try {
          if (await _stageItem(item, verifiedReadbacks.add)) {
            itemsVerified++;
            onProgress?.call(itemsVerified, filesVerified);
          }
        } on _UnreadableLegacyItemSource {
          // Only a local, pre-write decode failure can be deferred. Keep the
          // original row and continue preparing later records for this owner.
          itemsDeferredForUnreadableSource++;
        }
      }
      onPhase?.call(LegacyStagePhase.itemsComplete);
      final files = await export.listFiles();
      onPhase?.call(LegacyStagePhase.filesListed);
      final eligibleFiles = <Map<String, dynamic>>[];
      for (final file in files) {
        if (extraFileMetadataEnabled) {
          final textBytes = file['extra_text_bytes'];
          final pathBytes = file['extra_path_bytes'];
          if (textBytes is! int || textBytes < 0 ||
              pathBytes is! int || pathBytes < 0) {
            throw const FormatException('Legacy file extra size unavailable');
          }
          if (textBytes > (extraFileMetadataV3Enabled
                  ? 256 * 1024 : 64 * 1024) || pathBytes > 4096) {
            filesDeferredForSize++;
            continue;
          }
        }
        if (file['ciphertext_chars'] is int &&
            (file['ciphertext_chars'] as int) > maxFileCiphertextChars) {
          filesDeferredForSize++;
          continue;
        }
        eligibleFiles.add(file);
      }
      // A short owner PIN lease must not repeatedly spend its whole budget
      // rechecking the same early sidecars while later files remain unstaged.
      // This status-only preflight never counts a sidecar as verified: both
      // groups still undergo the full source and V2 readback checks below.
      final orderedFiles = prioritizeUnstagedFiles
          ? await _unstagedFilesFirst(eligibleFiles)
          : eligibleFiles;
      for (final file in orderedFiles) {
        try {
          await _stageFile(file, verifiedReadbacks.add);
          filesVerified++;
          onProgress?.call(itemsVerified, filesVerified);
        } on _UnreadableLegacyFileSource {
          // A historical file can be malformed or encrypted under a key that
          // no longer opens it. Keep the old row intact and try later files.
          // Export, session, network, quota, and V2 conflicts still abort.
          filesDeferredForUnreadableSource++;
        } on _ExtraLegacyFileData {
          // The V2 sidecar cannot represent all legacy file metadata yet.
          // Preserve the original and any unverified sidecar; continue safely.
          filesDeferredForExtraLegacyData++;
        }
      }
      return LegacyStageResult(
        itemsVerified: itemsVerified,
        filesVerified: filesVerified,
        itemsDeferredForSize: itemsDeferredForSize,
        itemsDeferredForUnreadableSource: itemsDeferredForUnreadableSource,
        filesDeferredForSize: filesDeferredForSize,
        filesDeferredForUnreadableSource: filesDeferredForUnreadableSource,
        filesDeferredForExtraLegacyData: filesDeferredForExtraLegacyData,
        verifiedReadbacks: List<LegacyStageReadbackEvidence>.unmodifiable(
          verifiedReadbacks,
        ),
      );
    } finally {
      export.clearGrant();
    }
  }

  Future<List<Map<String, dynamic>>> _unstagedFilesFirst(
      List<Map<String, dynamic>> files) async {
    final unstaged = <Map<String, dynamic>>[];
    final existing = <Map<String, dynamic>>[];
    for (final file in files) {
      final id = file['file_id'];
      final chars = file['ciphertext_chars'];
      if (id is! String || id.isEmpty || id.length > 128 ||
          chars is! int || chars <= 0) {
        throw const FormatException('Invalid legacy file listing');
      }
    }
    final hasManifest = await _boundedV2Requests<bool>(
      files.length,
      (index) async {
        final id = files[index]['file_id'] as String;
        final response = await request(
          'GET', '/vault/file-v2/${Uri.encodeComponent(id)}/manifest',
        );
        if (response.statusCode == 404 &&
            _detailCode(response) == 'file_v2_not_found') {
          return false;
        }
        _require200(response);
        _requireMap(response);
        return true;
      },
    );
    for (var index = 0; index < files.length; index++) {
      (hasManifest[index] ? existing : unstaged).add(files[index]);
    }
    return <Map<String, dynamic>>[...unstaged, ...existing];
  }

  Future<List<T>> _boundedV2Requests<T>(
    int count,
    Future<T> Function(int index) task, {
    int maxConcurrent = maxConcurrentV2Requests,
  }) async {
    if (maxConcurrent < 1 ||
        maxConcurrent > maxConcurrentV2ReadbackRequests) {
      throw ArgumentError('Invalid V2 readback concurrency');
    }
    final results = <T>[];
    for (var start = 0; start < count; start += maxConcurrent) {
      final end = start + maxConcurrent < count
          ? start + maxConcurrent
          : count;
      results.addAll(await Future.wait<T>(
        <Future<T>>[
          for (var index = start; index < end; index++) task(index),
        ],
        // A failed write must not start recovery while a paired request is
        // still in flight; a failed readback must not start the next batch.
        eagerError: false,
      ));
    }
    return results;
  }

  Future<bool> _stageItem(Map<String, dynamic> record,
      void Function(LegacyStageReadbackEvidence) onVerified) async {
    try {
      return await _stageItemOnce(record, onVerified);
    } on _StageConflict {
      if (!recoveryEnabled) rethrow;
      final id = record['item_id'];
      if (id is! int || id <= 0) rethrow;
      await _resetItemStageAfterFreshExport(id);
      try {
        return await _stageItemOnce(await _freshItemRecord(id), onVerified);
      } on _UnreadableLegacyItemSource {
        // A proof-bound reset already changed the V2 sidecar. Do not report
        // this as an ordinary untouched-source deferral.
        throw StateError('Legacy item became unreadable after stage reset');
      }
    }
  }

  Future<bool> _stageItemOnce(Map<String, dynamic> record,
      void Function(LegacyStageReadbackEvidence) onVerified) async {
    final id = record['item_id'];
    final chars = record['ciphertext_chars'];
    if (id is! int || id <= 0 || chars is! int) {
      throw const FormatException('Invalid legacy item listing');
    }
    final source = await export.readItemSource(
      itemId: id,
      ciphertextChars: chars,
    );
    final metadata = source.sourceMetadata;
    late final String itemType;
    try {
      itemType = await _itemLabel(
        metadata['item_type'],
        metadata['item_type_ciphertext'],
      );
    } on FormatException {
      throw const _UnreadableLegacyItemSource();
    }
    // Wallet-engine accounts have a dedicated migration and reader contract.
    // Generic saved-item V2 staging would obstruct that cutover.
    if (itemType == 'crypto_wallet_account') return false;
    late final String service;
    try {
      service = await _itemLabel(
        metadata['service'],
        metadata['service_ciphertext'],
      );
    } on FormatException {
      throw const _UnreadableLegacyItemSource();
    }
    final legacy = source.ciphertext;
    var expectedSnapshot = source.sourceSnapshot;
    final readPath = '/vault/legacy-ciphertext/migrate/item-staged/$id';
    var readback = await request('GET', readPath);
    if (readback.statusCode == 409 &&
        _detailCode(readback) == 'item_not_staged') {
      late final StagedLegacyItem staged;
      try {
        staged = await codec.stageItem(
          itemId: id,
          itemType: itemType,
          service: service,
          legacyCiphertext: legacy,
        );
      } on FormatException {
        throw const _UnreadableLegacyItemSource();
      } on SecretBoxAuthenticationError {
        throw const _UnreadableLegacyItemSource();
      }
      final response = await request(
        'POST',
        '/vault/legacy-ciphertext/migrate/item-stage',
        <String, dynamic>{
          ...staged.toStageBody(),
          'source_snapshot': source.sourceSnapshot,
        },
      );
      if (response.statusCode == 409 &&
          _detailCode(response) == 'staged_item_conflict') {
        throw const _StageConflict();
      }
      _require200(response);
      if ((response.data as Map?)?['item_id'] != id ||
          (response.data as Map?)?['staged'] != true ||
          !_validSnapshot((response.data as Map?)?['source_snapshot'])) {
        throw const FormatException('Invalid item stage acknowledgement');
      }
      expectedSnapshot = (response.data as Map)['source_snapshot'] as String;
      readback = await request('GET', readPath);
    }
    _require200(readback);
    final body = _requireMap(readback);
    if (body['item_id'] != id ||
        !_validSnapshot(body['source_snapshot']) ||
        body['item_type_ciphertext'] is! String ||
        body['service_ciphertext'] is! String ||
        body['payload_ciphertext'] is! String) {
      throw const FormatException('Invalid staged item readback');
    }
    // An older client can change the legacy row after its V2 copy was
    // staged. The server returns the authoritative snapshot with this read;
    // a well-formed mismatch is a stale sidecar eligible for one proof-bound
    // reset, not an invalid response that permanently blocks later files.
    if (body['source_snapshot'] != expectedSnapshot) {
      throw const _StageConflict();
    }
    if (!await codec.verifyStagedItem(
      itemType: itemType,
      service: service,
      legacyCiphertext: legacy,
      itemTypeCiphertext: body['item_type_ciphertext'] as String,
      serviceCiphertext: body['service_ciphertext'] as String,
      payloadCiphertext: body['payload_ciphertext'] as String,
    )) {
      throw const _StageConflict();
    }
    final evidence = _readbackEvidence(
      body, isFile: false, recordId: '$id',
      sourceSnapshot: expectedSnapshot,
      requireEvidence: requireReadbackEvidence,
    );
    if (evidence != null) onVerified(evidence);
    return true;
  }

  Future<Map<String, dynamic>> _freshItemRecord(int itemId) async {
    export.clearGrant();
    final matches = (await export.listItems())
        .where((record) => record['item_id'] == itemId)
        .toList();
    if (matches.length != 1 || matches.single['ciphertext_chars'] is! int) {
      throw const FormatException('Legacy item is unavailable for recovery');
    }
    return matches.single;
  }

  Future<void> _resetItemStageAfterFreshExport(int itemId) async {
    final record = await _freshItemRecord(itemId);
    final source = await export.readItemSource(
      itemId: itemId,
      ciphertextChars: record['ciphertext_chars'] as int,
    );
    final proof = await export.proofProvider();
    if (proof.isEmpty) throw StateError('PIN proof is unavailable');
    final response = await request(
      'POST',
      '/vault/legacy-ciphertext/migrate/item-reset-stage',
      <String, dynamic>{
        'item_id': itemId,
        'source_snapshot': source.sourceSnapshot,
        'zk_proof_token': proof,
      },
    );
    _require200(response);
    final body = _requireMap(response);
    if (body['item_id'] != itemId || body['stage_reset'] != true) {
      throw const FormatException('Invalid item stage reset acknowledgement');
    }
    export.clearGrant();
  }

  Future<String> _itemLabel(Object? plain, Object? encrypted) async {
    if (plain is String && plain.isNotEmpty) return plain;
    if (encrypted is! String || encrypted.isEmpty) {
      throw const FormatException('Legacy item label is unavailable');
    }
    try {
      final key = await VaultKeyHierarchy(codec.mvk).metadataKey();
      final value = utf8.decode(
        await aesGcmUnwrap(key, b64urlDecode(encrypted)),
      );
      if (value.isEmpty) throw const FormatException('Empty item label');
      return value;
    } catch (_) {
      throw const FormatException('Legacy item label could not be read');
    }
  }

  Future<void> _stageFile(Map<String, dynamic> record,
      void Function(LegacyStageReadbackEvidence) onVerified) async {
    try {
      await _stageFileOnce(record, onVerified);
    } on _StageConflict {
      if (!recoveryEnabled) rethrow;
      final id = record['file_id'];
      if (id is! String || id.isEmpty) rethrow;
      await _resetFileStageAfterFreshExport(id);
      try {
        await _stageFileOnce(await _freshFileRecord(id), onVerified);
      } on _UnreadableLegacyFileSource {
        // The recovery reset may already have changed a V2 sidecar. Abort
        // rather than counting this as a harmless pre-write deferral.
        throw StateError('Legacy file became unreadable after stage reset');
      }
    }
  }

  Future<Map<String, dynamic>> _freshFileRecord(String fileId) async {
    export.clearGrant();
    final matches = (await export.listFiles())
        .where((record) => record['file_id'] == fileId)
        .toList();
    if (matches.length != 1 || matches.single['ciphertext_chars'] is! int) {
      throw const FormatException('Legacy file is unavailable for recovery');
    }
    return matches.single;
  }

  Future<void> _resetFileStageAfterFreshExport(String fileId) async {
    final record = await _freshFileRecord(fileId);
    final source = await export.readFileSource(
      fileId: fileId,
      ciphertextChars: record['ciphertext_chars'] as int,
    );
    final proof = await export.proofProvider();
    if (proof.isEmpty) throw StateError('PIN proof is unavailable');
    final response = await request(
      'POST',
      '/vault/legacy-ciphertext/migrate/file-reset-stage',
      <String, dynamic>{
        'file_id': fileId,
        'source_snapshot': source.sourceSnapshot,
        'zk_proof_token': proof,
      },
    );
    _require200(response);
    final body = _requireMap(response);
    if (body['file_id'] != fileId || body['stage_reset'] != true) {
      throw const FormatException('Invalid file stage reset acknowledgement');
    }
    export.clearGrant();
  }

  Future<void> _stageFileOnce(Map<String, dynamic> record,
      void Function(LegacyStageReadbackEvidence) onVerified) async {
    final id = record['file_id'];
    final chars = record['ciphertext_chars'];
    if (id is! String || id.isEmpty || chars is! int) {
      throw const FormatException('Invalid legacy file listing');
    }
    final source = await export.readFileSource(
      fileId: id,
      ciphertextChars: chars,
    );
    onPhase?.call(LegacyStagePhase.fileSourceRead);
    final metadata = source.sourceMetadata;
    final size = metadata['file_size'];
    final contentType = metadata['content_type'];
    if (size is! int ||
        size < 0 ||
        (contentType != null && contentType is! String)) {
      throw const _UnreadableLegacyFileSource();
    }
    Map<String, String?>? legacyExtra;
    var extraVersion = 2;
    if (extraFileMetadataEnabled) {
      final hasExtra = metadata['has_legacy_extra_data'];
      if (hasExtra is! bool) {
        throw const FormatException('Legacy file extra contract unavailable');
      }
      if (hasExtra) {
        final listedTextBytes = record['extra_text_bytes'];
        if (listedTextBytes is! int || listedTextBytes < 0 ||
            listedTextBytes > 256 * 1024) {
          throw const FormatException('Legacy file extra size unavailable');
        }
        extraVersion = listedTextBytes > 64 * 1024 ? 3 : 2;
        if (extraVersion == 3 && !extraFileMetadataV3Enabled) {
          throw const FormatException('Large legacy text is unavailable');
        }
        legacyExtra = await export.readFileExtras(
          fileId: id,
          sourceSnapshot: source.sourceSnapshot,
          useV3: extraVersion == 3,
        );
        if (legacyExtra.values.every((value) => value == null)) {
          throw const FormatException('Legacy file extra source changed');
        }
      }
    }
    late final Map<String, String?> encryptedMetadata;
    try {
      encryptedMetadata = await _fileEncryptedMetadata(metadata);
    } on FormatException {
      throw const _UnreadableLegacyFileSource();
    }
    if (encryptedMetadata['file_name_ciphertext'] == null &&
        encryptedMetadata['saved_name_ciphertext'] == null) {
      throw const _UnreadableLegacyFileSource();
    }
    final legacy = source.ciphertext;
    late final StagedLegacyFile prepared;
    try {
      prepared = await codec.stageFile(
        fileId: id,
        legacyCiphertext: legacy,
        declaredFileSize: size,
        contentType: contentType as String?,
        encryptedMetadata: encryptedMetadata,
        legacyExtra: legacyExtra,
        extraVersion: extraVersion,
      );
    } on FormatException {
      throw const _UnreadableLegacyFileSource();
    } on SecretBoxAuthenticationError {
      throw const _UnreadableLegacyFileSource();
    }
    onPhase?.call(LegacyStagePhase.filePrepared);
    final encodedId = Uri.encodeComponent(id);
    final stagePath = '/vault/legacy-ciphertext/migrate/file-staged/$encodedId';
    var staged = await request('GET', stagePath);
    if (_hasExtraLegacyFileData(staged)) {
      if (legacyExtra != null) throw const _StageConflict();
      throw const _ExtraLegacyFileData();
    }
    if (staged.statusCode == 409 &&
        <String>{
          'file_v2_not_staged',
          'file_v2_chunks_incomplete',
        }.contains(_detailCode(staged))) {
      final manifestPath = '/vault/file-v2/$encodedId/manifest';
      final manifest = await request('GET', manifestPath);
      var manifestWasAbsent = false;
      if (manifest.statusCode == 404 &&
          _detailCode(manifest) == 'file_v2_not_found') {
        manifestWasAbsent = true;
        final ack =
            await request('POST', '/vault/file-v2/manifest', <String, dynamic>{
              ...prepared.toManifestBody(),
              'migrating_legacy': true,
              'source_snapshot': source.sourceSnapshot,
            });
        if (ack.statusCode == 409 &&
            _detailCode(ack) == 'file_v2_manifest_conflict') {
          throw const _StageConflict();
        }
        _require200(ack);
      } else {
        _require200(manifest);
        final body = _requireMap(manifest);
        if (body['file_id'] != id ||
            body['total_bytes'] is! int ||
            body['chunk_size'] is! int ||
            body['chunk_count'] is! int ||
            body['manifest_ciphertext'] is! String ||
            (body['migration_metadata_version'] ?? 1) !=
                prepared.migrationMetadataVersion) {
          throw const FormatException('Invalid existing file manifest');
        }
        if (body['total_bytes'] != size ||
            body['chunk_size'] != prepared.chunkSize ||
            body['chunk_count'] != prepared.chunkCiphertexts.length ||
            !await codec.verifyStagedFileManifest(
              fileId: id,
              declaredFileSize: size,
              contentType: contentType,
              encryptedMetadata: encryptedMetadata,
              legacyExtra: legacyExtra,
              extraVersion: extraVersion,
              chunkSize: prepared.chunkSize,
              chunkCount: prepared.chunkCiphertexts.length,
              manifestCiphertext: body['manifest_ciphertext'] as String,
            )) {
          throw const _StageConflict();
        }
      }
      await _boundedV2Requests<bool>(
        prepared.chunkCiphertexts.length,
        (i) async {
          if (manifestWasAbsent) {
            // The manifest was missing before this pass. PUT is idempotent
            // and the server compares exact ciphertext on conflict, so a
            // speculative GET adds a round trip without improving safety.
            // The full GET/readback pass below still verifies every byte.
            final ack = await request(
              'PUT',
              '/vault/file-v2/chunk',
              Map<String, dynamic>.from(prepared.chunkBody(i)),
            );
            _require200(ack);
          } else {
            final chunkPath = '/vault/file-v2/$encodedId/chunk/$i';
            final existing = await request('GET', chunkPath);
            if (existing.statusCode == 404 &&
                _detailCode(existing) == 'file_v2_chunk_not_found') {
              final ack = await request(
                'PUT',
                '/vault/file-v2/chunk',
                Map<String, dynamic>.from(prepared.chunkBody(i)),
              );
              _require200(ack);
            } else {
              _require200(existing);
            }
          }
          return true;
        },
      );
      staged = await request('GET', stagePath);
    }
    if (_hasExtraLegacyFileData(staged)) {
      if (legacyExtra != null) throw const _StageConflict();
      throw const _ExtraLegacyFileData();
    }
    _require200(staged);
    final readback = _requireMap(staged);
    if (readback['file_id'] != id ||
        readback['source_snapshot'] != source.sourceSnapshot ||
        readback['total_bytes'] is! int ||
        readback['chunk_count'] is! int ||
        readback['manifest_ciphertext'] is! String ||
        (readback['migration_metadata_version'] ?? 1) !=
            prepared.migrationMetadataVersion) {
      throw const FormatException('Invalid staged file readback');
    }
    if (readback['total_bytes'] != size ||
        readback['chunk_count'] != prepared.chunkCiphertexts.length) {
      throw const _StageConflict();
    }
    final chunks = await _boundedV2Requests<String>(
      prepared.chunkCiphertexts.length,
      (i) async {
        final response = await request(
          'GET',
          '/vault/file-v2/$encodedId/chunk/$i',
        );
        _require200(response);
        final chunk = _requireMap(response);
        if (chunk['file_id'] != id ||
            chunk['chunk_index'] != i ||
            chunk['ciphertext'] is! String) {
          throw const FormatException('Invalid staged file chunk');
        }
        return chunk['ciphertext'] as String;
      },
      maxConcurrent: maxConcurrentV2ReadbackRequests,
    );
    if (!await codec.verifyStagedFile(
      fileId: id,
      legacyCiphertext: legacy,
      declaredFileSize: size,
      contentType: contentType,
      encryptedMetadata: encryptedMetadata,
      legacyExtra: legacyExtra,
      extraVersion: extraVersion,
      chunkSize: prepared.chunkSize,
      chunkCount: prepared.chunkCiphertexts.length,
      manifestCiphertext: readback['manifest_ciphertext'] as String,
      chunkCiphertexts: chunks,
    )) {
      throw const _StageConflict();
    }
    final finalSource = await request('GET', stagePath);
    if (_hasExtraLegacyFileData(finalSource)) {
      if (legacyExtra != null) throw const _StageConflict();
      throw const _ExtraLegacyFileData();
    }
    _require200(finalSource);
    final finalBody = _requireMap(finalSource);
    if (finalBody['source_snapshot'] != source.sourceSnapshot) {
      throw const FormatException('Legacy file changed during readback');
    }
    if (requireReadbackEvidence &&
        (readback['v2_ciphertext_sha256'] is! String ||
         finalBody['v2_ciphertext_sha256'] !=
             readback['v2_ciphertext_sha256'] ||
         finalBody['manifest_ciphertext'] !=
             readback['manifest_ciphertext'] ||
         finalBody['chunk_count'] != readback['chunk_count'] ||
         finalBody['total_bytes'] != readback['total_bytes'])) {
      throw const FormatException('Staged file changed during readback');
    }
    final evidence = _readbackEvidence(
      finalBody, isFile: true, recordId: id,
      sourceSnapshot: source.sourceSnapshot,
      verifiedExtraFields: legacyExtra != null,
      requireEvidence: requireReadbackEvidence,
    );
    if (evidence != null) onVerified(evidence);
  }

  Future<Map<String, String?>> _fileEncryptedMetadata(
    Map<String, dynamic> metadata,
  ) async {
    const names = <String, String>{
      'file_name_ciphertext': 'file_name',
      'saved_name_ciphertext': 'saved_name',
      'content_type_ciphertext': 'content_type',
      'detected_type_ciphertext': 'detected_type',
      'detected_service_ciphertext': 'detected_service',
      'asset_type_ciphertext': 'asset_type',
    };
    final key = await VaultKeyHierarchy(codec.mvk).metadataKey();
    final result = <String, String?>{};
    for (final entry in names.entries) {
      final encrypted = metadata[entry.key];
      final plain = metadata[entry.value];
      if ((encrypted != null && encrypted is! String) ||
          (plain != null && plain is! String)) {
        throw const FormatException('Invalid legacy file metadata');
      }
      // Old clients can rename or classify a file by changing the plaintext
      // columns while leaving older encrypted labels in place. The export
      // snapshot binds this latest source row; re-encrypt every nonempty
      // plaintext label from it rather than carrying stale ciphertext into V2.
      final usePlain = plain is String && plain.isNotEmpty;
      result[entry.key] = usePlain
          ? b64urlEncode(await aesGcmWrap(key, utf8.encode(plain)))
          : encrypted is String && encrypted.isNotEmpty
          ? encrypted
          : null;
    }
    return result;
  }
}

/// Only an exact, well-formed stale V2 sidecar may enter one owner-approved
/// reset attempt. Missing source data and unexpected responses fail closed.
class _StageConflict implements Exception {
  const _StageConflict();
}

class _ExtraLegacyFileData implements Exception {
  const _ExtraLegacyFileData();
}

class _UnreadableLegacyItemSource implements Exception {
  const _UnreadableLegacyItemSource();
}

bool _hasExtraLegacyFileData(MigrationReply reply) =>
    reply.statusCode == 409 &&
    _detailCode(reply) == 'file_extra_legacy_data_requires_migration';

/// Only pre-write, deterministic local source failures may be deferred. This
/// marker carries no record identifier, ciphertext, plaintext, or error body.
class _UnreadableLegacyFileSource implements Exception {
  const _UnreadableLegacyFileSource();
}

bool _validSnapshot(Object? value) =>
    value is String && RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(value);

LegacyStageReadbackEvidence? _readbackEvidence(
  Map<String, dynamic> body, {
  required bool isFile,
  required String recordId,
  required String sourceSnapshot,
  required bool requireEvidence,
  bool verifiedExtraFields = false,
}) {
  final receipt = body['readback_receipt'];
  final expires = body['receipt_expires_at'];
  final parts = receipt is String ? receipt.split('.') : const <String>[];
  final expirySeconds = parts.length == 4 ? int.tryParse(parts[1]) : null;
  final expiresAt = expires is String ? DateTime.tryParse(expires) : null;
  final expectedPrefix = isFile ? 'fr1' : 'ir1';
  final now = DateTime.now().toUtc();
  // The server signs a ten-minute receipt using its own clock. A browser
  // whose clock is even one second behind would reject a fresh receipt if we
  // enforced that TTL against local time without a small skew allowance.
  // The server verifies the signed expiry again before any retirement.
  const clockSkewAllowance = Duration(minutes: 2);
  final valid = _validSnapshot(sourceSnapshot) &&
      parts.length == 4 && parts[0] == expectedPrefix &&
      RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(parts[2]) &&
      RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(parts[3]) &&
      expirySeconds != null && expiresAt != null &&
      expiresAt.isAfter(now) &&
      expiresAt.difference(now) <=
          const Duration(minutes: 10) + clockSkewAllowance &&
      (expiresAt.millisecondsSinceEpoch ~/ 1000 - expirySeconds).abs() <= 1;
  if (!valid) {
    if (requireEvidence) {
      throw const FormatException('Readback receipt is unavailable');
    }
    return null;
  }
  return LegacyStageReadbackEvidence(
    isFile: isFile, recordId: recordId,
    sourceSnapshot: sourceSnapshot,
    readbackReceipt: receipt as String,
    receiptExpiresAt: expiresAt.toUtc(),
    verifiedExtraFields: verifiedExtraFields,
  );
}

String? _detailCode(MigrationReply reply) {
  final data = reply.data;
  if (data is! Map) return null;
  final detail = data['detail'];
  if (detail is String) return detail;
  if (detail is Map) return detail['code']?.toString();
  return null;
}

Map<String, dynamic> _requireMap(MigrationReply reply) {
  final data = reply.data;
  if (data is! Map<String, dynamic>) {
    throw const FormatException('Invalid migration response');
  }
  return data;
}

void _require200(MigrationReply reply) {
  if (reply.statusCode == 409 &&
      _detailCode(reply) == 'legacy_source_changed') {
    throw StateError(
      'Legacy source changed. Restart migration to use the latest record.',
    );
  }
  if (reply.statusCode != 200) {
    // Never attach server response bodies, ciphertext, or identifiers.
    throw StateError('Migration endpoint unavailable (${reply.statusCode})');
  }
}
