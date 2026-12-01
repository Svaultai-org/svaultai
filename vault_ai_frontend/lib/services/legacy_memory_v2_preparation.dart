// Prepare an MVK-encrypted copy of older Memory records on the owner device.
// The active PIN-key record stays untouched for existing clients. No raw PIN,
// key, or plaintext memory is sent to the preparation endpoints.

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import 'legacy_ciphertext_export_client.dart';
import 'legacy_ciphertext_migration_codec.dart';
import 'vault_key_hierarchy.dart';

typedef LegacyMemoryCopyPost = Future<Map<String, dynamic>> Function(
  String path,
  Map<String, dynamic> body,
);
typedef LegacyMemoryCopyGet = Future<Map<String, dynamic>> Function(
    String path);

class LegacyMemoryV2Preparation {
  final LegacyCiphertextExportClient export;
  final LegacyCiphertextMigrationCodec codec;
  final SecretKey mvk;
  final Future<String> Function() proofProvider;
  final LegacyMemoryCopyPost post;
  final LegacyMemoryCopyGet get;
  final bool Function() accessIsCurrent;
  final void Function(int verified)? onProgress;
  final bool confirmAfterReadback;
  final bool deferUnreadableSource;

  const LegacyMemoryV2Preparation({
    required this.export,
    required this.codec,
    required this.mvk,
    required this.proofProvider,
    required this.post,
    required this.get,
    required this.accessIsCurrent,
    this.onProgress,
    this.confirmAfterReadback = false,
    this.deferUnreadableSource = false,
  });

  void _requireAccess() {
    if (!accessIsCurrent()) throw StateError('Vault session changed');
  }

  Future<int> prepare({
    int maxRecords = 5000,
    Map<int, String> existingVerifiedSnapshots = const <int, String>{},
  }) async {
    _requireAccess();
    final inventory = await export.listMemoriesBounded(maxRecords: maxRecords);
    _requireAccess();
    final memoryKey = await VaultKeyHierarchy(mvk).memoryKey();
    var prepared = 0;
    for (final row in inventory) {
      _requireAccess();
      final id = row['memory_id'];
      final size = row['ciphertext_chars'];
      final type = row['memory_type'];
      if (id is! int ||
          id <= 0 ||
          size is! int ||
          size <= 0 ||
          size > 128 * 1024 ||
          type is! String ||
          type.isEmpty) {
        throw const FormatException('Invalid older Memory inventory');
      }
      final source = await export.readMemorySource(
        memoryId: id,
        ciphertextChars: size,
      );
      _requireAccess();
      if (source.sourceMetadata['memory_type'] != type ||
          !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(source.sourceSnapshot)) {
        throw const FormatException('Older Memory source changed');
      }
      // The active reader has already decrypted and verified this exact
      // owner-protected copy. A fresh stage is forbidden after an owner edit;
      // leave that edit intact and prepare only missing rows.
      if (existingVerifiedSnapshots[id] == source.sourceSnapshot) {
        continue;
      }
      late final String plaintext;
      try {
        plaintext = await codec.decodeLegacyString(source.ciphertext);
        _requireAccess();
        final decoded = jsonDecode(plaintext);
        if (decoded is! Map<String, dynamic> ||
            decoded.isEmpty ||
            (decoded['memory_type'] != null && decoded['memory_type'] != type)) {
          throw const FormatException('Invalid older Memory payload');
        }
      } on FormatException {
        _requireAccess();
        if (!deferUnreadableSource) rethrow;
        // Only a local pre-write decode failure can be deferred. The active
        // reader continues to report this row unavailable.
        continue;
      } on SecretBoxAuthenticationError {
        _requireAccess();
        if (!deferUnreadableSource) rethrow;
        continue;
      }
      final ciphertext = b64urlEncode(
        await aesGcmWrap(memoryKey, utf8.encode(plaintext)),
      );
      _requireAccess();
      final proof = await proofProvider();
      _requireAccess();
      final base = '/vault/memory/legacy-copy/$id';
      final staged = await post('$base/stage', <String, dynamic>{
        'source_snapshot': source.sourceSnapshot,
        'payload_ciphertext': ciphertext,
        'zk_proof_token': proof,
        'client_verified_source': true,
      });
      _requireAccess();
      if (staged['memory_id'] != id ||
          staged['prepared'] != true ||
          staged['active_legacy_unchanged'] != true) {
        throw const FormatException('Older Memory copy was not prepared');
      }
      final readback = await get('$base/readback');
      _requireAccess();
      if (readback['memory_id'] != id ||
          readback['source_snapshot'] != source.sourceSnapshot ||
          readback['memory_record_id'] != 'memory-migrated-$id' ||
          readback['memory_type'] != type ||
          readback['payload_ciphertext'] is! String ||
          (staged['reused_verified_copy'] != true &&
              readback['payload_ciphertext'] != ciphertext)) {
        throw const FormatException('Older Memory copy changed');
      }
      final readbackCiphertext = readback['payload_ciphertext'] as String;
      final opened = utf8.decode(await aesGcmUnwrap(
        memoryKey,
        b64urlDecode(readbackCiphertext),
      ));
      _requireAccess();
      if (opened != plaintext) {
        throw const FormatException('Older Memory copy does not match source');
      }
      if (confirmAfterReadback) {
        // This separate opt-in blocks later older-client writes to this row.
        // Bind the confirmation to the exact bytes just decrypted locally.
        final digest = b64urlEncode(
          crypto.sha256.convert(b64urlDecode(readbackCiphertext)).bytes,
        );
        final confirmProof = await proofProvider();
        _requireAccess();
        final confirmed = await post('$base/confirm', <String, dynamic>{
          'source_snapshot': source.sourceSnapshot,
          'payload_sha256': digest,
          'zk_proof_token': confirmProof,
          'client_verified_readback': true,
        });
        _requireAccess();
        if (confirmed['memory_id'] != id ||
            confirmed['source_snapshot'] != source.sourceSnapshot ||
            confirmed['payload_sha256'] != digest ||
            confirmed['confirmed'] != true ||
            confirmed['older_client_writes_blocked'] != true) {
          throw const FormatException('Older Memory confirmation failed');
        }
      }
      prepared++;
      onProgress?.call(prepared);
    }
    return prepared;
  }

  Future<({int id, String snapshot, String plaintext, String ciphertext,
    String memoryType})> _verifyCurrent(
      Map<String, dynamic> current) async {
    _requireAccess();
    final id = current['legacy_memory_id'];
    final snapshot = current['source_snapshot'];
    if (id is! int ||
        id <= 0 ||
        snapshot is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(snapshot)) {
      throw const FormatException('Invalid older Memory identity');
    }
    final inventory = await export.listMemoriesBounded(maxRecords: 5000);
    _requireAccess();
    Map<String, dynamic>? entry;
    for (final row in inventory) {
      if (row['memory_id'] == id) {
        entry = row;
        break;
      }
    }
    if (entry == null || entry['ciphertext_chars'] is! int) {
      throw StateError('Older Memory changed. Refresh and try again.');
    }
    final source = await export.readMemorySource(
      memoryId: id,
      ciphertextChars: entry['ciphertext_chars'] as int,
    );
    _requireAccess();
    if (source.sourceSnapshot != snapshot) {
      throw StateError('Older Memory changed. Refresh and try again.');
    }
    final oldPlaintext = await codec.decodeLegacyString(source.ciphertext);
    _requireAccess();
    final readback = await get('/vault/memory/legacy-copy/$id/readback');
    _requireAccess();
    if (readback['memory_id'] != id ||
        readback['source_snapshot'] != snapshot ||
        readback['memory_record_id'] != 'memory-migrated-$id' ||
        readback['memory_type'] != entry['memory_type'] ||
        readback['payload_ciphertext'] is! String) {
      throw StateError('Older Memory changed. Refresh and try again.');
    }
    final memoryKey = await VaultKeyHierarchy(mvk).memoryKey();
    final copyPlaintext = utf8.decode(await aesGcmUnwrap(
      memoryKey,
      b64urlDecode(readback['payload_ciphertext'] as String),
    ));
    _requireAccess();
    if (copyPlaintext != oldPlaintext) {
      throw StateError('Older Memory copy differs from its source.');
    }
    return (id: id, snapshot: snapshot, plaintext: oldPlaintext,
        ciphertext: readback['payload_ciphertext'] as String,
        memoryType: entry['memory_type'] as String);
  }

  /// Owner-initiated final switch of one confirmed copy. Only a keyed title
  /// identity and ciphertext digest leave this device. The original encrypted
  /// source remains stored but becomes inactive for older clients.
  Future<int> promote({
    required Map<String, dynamic> current,
    required String expectedMemoryGeneration,
  }) async {
    if (!RegExp(r'^(0|[1-9][0-9]{0,18})$')
        .hasMatch(expectedMemoryGeneration)) {
      throw const FormatException('Invalid Memory inventory generation');
    }
    final verified = await _verifyCurrent(current);
    final decoded = jsonDecode(verified.plaintext);
    if (decoded is! Map<String, dynamic> ||
        (decoded['memory_type'] != null &&
            decoded['memory_type'] != verified.memoryType)) {
      throw const FormatException('Invalid older Memory payload');
    }
    final title = decoded['title'] ?? decoded['memory_key'];
    if (title is! String || title.trim().isEmpty) {
      throw const FormatException('Older Memory needs a title before upgrade');
    }
    final lookupKey = await VaultKeyHierarchy(mvk).memoryLookupKey();
    final lookupHash = b64urlEncode(await keyedLookupHash(
      lookupKey, utf8.encode(title.trim().toLowerCase()),
    ));
    final digest = b64urlEncode(
      crypto.sha256.convert(b64urlDecode(verified.ciphertext)).bytes,
    );
    _requireAccess();
    final path = '/vault/memory/legacy-copy/${verified.id}/promote';
    Future<Map<String, dynamic>> sendWithProof(String proof) async {
      _requireAccess();
      return post(path, <String, dynamic>{
        'source_snapshot': verified.snapshot,
        'payload_sha256': digest,
        'memory_lookup_hash': lookupHash,
        'expected_memory_generation': expectedMemoryGeneration,
        'zk_proof_token': proof,
        'client_verified_exact_readback': true,
        'client_confirmed_cutover': true,
      });
    }
    // Only transport failures are ambiguous: the server may have committed
    // before the reply was lost. Do not retry a rejected HTTP status or local
    // proof failure with a second one-use proof.
    final firstProof = await proofProvider();
    _requireAccess();
    late final Map<String, dynamic> result;
    try {
      result = await sendWithProof(firstProof);
    } on TimeoutException {
      _requireAccess();
      final retryProof = await proofProvider();
      result = await sendWithProof(retryProof);
    } on http.ClientException {
      _requireAccess();
      final retryProof = await proofProvider();
      result = await sendWithProof(retryProof);
    }
    _requireAccess();
    final nativeId = result['native_memory_id'];
    final preparedId = 'memory-migrated-${verified.id}';
    if (result['memory_id'] != verified.id ||
        (result['memory_record_id'] != preparedId &&
            result['memory_record_id'] != '$preparedId-v2') ||
        result['promoted'] != true ||
        result['old_ciphertext_preserved'] != true ||
        nativeId is! int || nativeId <= 0) {
      throw const FormatException('Older Memory upgrade was not confirmed');
    }
    return nativeId;
  }

  /// Preserve visibility to old clients by writing both ciphertext formats
  /// atomically on the server. The PIN and both encryption keys stay local.
  Future<void> edit({
    required Map<String, dynamic> current,
    required Map<String, dynamic> updated,
    required String expectedMemoryGeneration,
  }) async {
    if (!RegExp(r'^(0|[1-9][0-9]{0,18})$').hasMatch(expectedMemoryGeneration)) {
      throw const FormatException('Invalid Memory inventory generation');
    }
    final verified = await _verifyCurrent(current);
    final old = jsonDecode(verified.plaintext);
    if (old is! Map<String, dynamic>) {
      throw const FormatException('Invalid older Memory source');
    }
    final next = <String, dynamic>{...old, ...updated};
    // The editor omits cleared optional fields. Do not resurrect their old
    // values when retaining the rest of the legacy payload shape.
    for (final key in const ['event_date', 'tags', 'custom_fields']) {
      if (!updated.containsKey(key)) next.remove(key);
    }
    final type = next['memory_type'];
    if (type is! String || type.isEmpty) {
      throw const FormatException('Invalid older Memory type');
    }
    final nextPlaintext = jsonEncode(next);
    final legacyCiphertext = await codec.encodeLegacyItem(next);
    if (await codec.decodeLegacyString(legacyCiphertext) != nextPlaintext) {
      throw const FormatException('Older Memory local encryption failed');
    }
    final memoryKey = await VaultKeyHierarchy(mvk).memoryKey();
    final v2Ciphertext = b64urlEncode(
      await aesGcmWrap(memoryKey, utf8.encode(nextPlaintext)),
    );
    if (utf8.decode(await aesGcmUnwrap(
          memoryKey,
          b64urlDecode(v2Ciphertext),
        )) !=
        nextPlaintext) {
      throw const FormatException('Private Memory local encryption failed');
    }
    _requireAccess();
    final proof = await proofProvider();
    _requireAccess();
    final base = '/vault/memory/legacy-copy/${verified.id}';
    final result = await post('$base/edit', <String, dynamic>{
      'source_snapshot': verified.snapshot,
      'memory_type': type,
      'legacy_payload_ciphertext': legacyCiphertext,
      'payload_ciphertext': v2Ciphertext,
      'expected_memory_generation': expectedMemoryGeneration,
      'zk_proof_token': proof,
      'client_verified_source': true,
    });
    _requireAccess();
    final nextSnapshot = result['source_snapshot'];
    if (result['memory_id'] != verified.id ||
        nextSnapshot is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(nextSnapshot) ||
        result['active_legacy_updated'] != true ||
        result['prepared_copy_updated'] != true) {
      throw const FormatException('Older Memory edit was not committed');
    }
    final readback = await get('$base/readback');
    _requireAccess();
    if (readback['source_snapshot'] != nextSnapshot ||
        readback['payload_ciphertext'] != v2Ciphertext) {
      throw const FormatException('Older Memory edit readback changed');
    }
    final decrypted = utf8.decode(await aesGcmUnwrap(
      memoryKey,
      b64urlDecode(v2Ciphertext),
    ));
    _requireAccess();
    if (decrypted != nextPlaintext) {
      throw const FormatException('Older Memory edit readback differs');
    }
    final afterInventory = await export.listMemoriesBounded(maxRecords: 5000);
    _requireAccess();
    Map<String, dynamic>? afterEntry;
    for (final row in afterInventory) {
      if (row['memory_id'] == verified.id) {
        afterEntry = row;
        break;
      }
    }
    if (afterEntry == null || afterEntry['ciphertext_chars'] is! int) {
      throw const FormatException('Older Memory source readback unavailable');
    }
    final afterSource = await export.readMemorySource(
      memoryId: verified.id,
      ciphertextChars: afterEntry['ciphertext_chars'] as int,
    );
    _requireAccess();
    if (afterSource.sourceSnapshot != nextSnapshot ||
        await codec.decodeLegacyString(afterSource.ciphertext) !=
            nextPlaintext) {
      throw const FormatException('Older Memory source readback differs');
    }
  }

  /// Hide from both clients without physically deleting encrypted source.
  Future<void> delete(Map<String, dynamic> current) async {
    final verified = await _verifyCurrent(current);
    _requireAccess();
    final proof = await proofProvider();
    _requireAccess();
    final result = await post(
      '/vault/memory/legacy-copy/${verified.id}/delete',
      <String, dynamic>{
        'source_snapshot': verified.snapshot,
        'zk_proof_token': proof,
        'client_confirmed_delete': true,
      },
    );
    _requireAccess();
    if (result['memory_id'] != verified.id ||
        result['hidden_from_old_clients'] != true ||
        result['original_ciphertext_preserved'] != true) {
      throw const FormatException('Older Memory delete was not committed');
    }
  }
}
