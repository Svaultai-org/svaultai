// Owner-only, copy-only upgrade for older sensitive wallet backups. The old
// PIN-key ciphertext is exported with a one-use OPAQUE proof, decrypted only
// on this device, and preserved. A separate explicit owner read can reveal
// one verified V2 copy locally; no route here deletes a backup.

import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'legacy_ciphertext_export_client.dart';
import 'legacy_ciphertext_migration_codec.dart';
import 'vault_key_hierarchy.dart';

typedef WalletBackupV2Post = Future<Map<String, dynamic>> Function(
    String path, Map<String, dynamic> body);
typedef WalletBackupV2Get = Future<Map<String, dynamic>> Function(String path);

const _backupSchema = 'vaultai.wallet.backup.v2';
const _legacySchema = 'crypto_sensitive_backup_v1';
const _envelopeVersion = 'client_mvk_v2';
const _maxLegacyCiphertextChars = 128 * 1024;
const _maxBackupCiphertextChars = 256 * 1024;
final _backupRecordIdPattern = RegExp(r'^wb2_[A-Za-z0-9_-]{43}$');
final _sourceSnapshotPattern = RegExp(r'^[A-Za-z0-9_-]{43}$');
const _secretTypeForItem = <String, String>{
  'crypto_seed_phrase': 'seed_phrase',
  'crypto_private_key': 'private_key',
  'crypto_recovery_phrase': 'recovery_phrase',
};

Future<String> _walletBackupRecordId({
  required SecretKey mvk,
  required String vaultId,
  required int itemId,
  required String sourceSnapshot,
}) async {
  final key = await VaultKeyHierarchy(mvk).walletBackupIdKey();
  final mac = await Hmac.sha256().calculateMac(
    utf8.encode('$vaultId\x00$itemId\x00$sourceSnapshot'),
    secretKey: key,
  );
  return 'wb2_${base64Url.encode(mac.bytes).replaceAll('=', '')}';
}

Map<String, dynamic> _validatedLegacyBackup(
  Map<String, dynamic> record,
  String itemType,
  String secretType,
) {
  final fields = record['fields'];
  if (record['schema'] != _legacySchema ||
      record['category'] != itemType ||
      record['item_id'] is! String ||
      (record['item_id'] as String).isEmpty ||
      fields is! Map<String, dynamic> ||
      fields['secret_type'] != secretType ||
      fields[secretType] is! String ||
      (fields[secretType] as String).trim().isEmpty ||
      record['warningConfirmed'] != true) {
    throw const FormatException('Unsupported older wallet backup');
  }
  for (final other in _secretTypeForItem.values) {
    if (other != secretType &&
        fields[other] is String &&
        (fields[other] as String).isNotEmpty) {
      throw const FormatException('Ambiguous older wallet backup');
    }
  }
  return record;
}

class WalletBackupV2PreparationResult {
  final int inspected;
  final int created;
  final int verified;
  final int deferredUnreadable;

  /// Exact old ciphertext and stable plain labels, keyed by the original
  /// vault_items ID. A generic V2 stage may add sidecars and change its
  /// source snapshot, so the snapshot alone cannot bind later retirement.
  /// These digests stay only in this unlocked owner session.
  final Map<int, String> verifiedLegacySources;

  /// Only opaque copy identities and ciphertext digests persist between
  /// owner passes. The final pass reopens each copy before old bytes retire.
  final Map<int, ({
    String recordId,
    String secretType,
    String sourceSnapshot,
    String ciphertextDigest,
  })> verifiedBackups;

  const WalletBackupV2PreparationResult({
    required this.inspected,
    required this.created,
    required this.verified,
    this.deferredUnreadable = 0,
    this.verifiedLegacySources = const {},
    this.verifiedBackups = const {},
  });
}

class WalletBackupV2Preparation {
  final LegacyCiphertextExportClient export;
  final LegacyCiphertextMigrationCodec legacyCodec;
  final SecretKey mvk;
  final String vaultId;
  final WalletBackupV2Post post;
  final WalletBackupV2Get get;
  final bool Function() accessIsCurrent;

  const WalletBackupV2Preparation({
    required this.export,
    required this.legacyCodec,
    required this.mvk,
    required this.vaultId,
    required this.post,
    required this.get,
    required this.accessIsCurrent,
  });

  void _checkAccess() {
    if (!accessIsCurrent() || vaultId.isEmpty) {
      throw StateError('Wallet backup access changed');
    }
  }

  Future<String> _recordId(int itemId, String sourceSnapshot) async {
    final id = await _walletBackupRecordId(
      mvk: mvk,
      vaultId: vaultId,
      itemId: itemId,
      sourceSnapshot: sourceSnapshot,
    );
    _checkAccess();
    return id;
  }

  Future<String> _wrap(Map<String, dynamic> payload) async {
    final key = await VaultKeyHierarchy(mvk).walletBackupWrapKey();
    final bytes = await aesGcmWrap(key, utf8.encode(jsonEncode(payload)));
    _checkAccess();
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  Future<String> _stableLegacySourceDigest(
    int itemId,
    LegacyCiphertextSource source,
  ) async {
    final itemType = source.sourceMetadata['item_type'];
    final service = source.sourceMetadata['service'];
    if (itemType is! String ||
        !_secretTypeForItem.containsKey(itemType) ||
        (service != null && service is! String) ||
        source.ciphertext.isEmpty) {
      throw const FormatException('Invalid older wallet backup source');
    }
    final digest = await Sha256().hash(utf8.encode(jsonEncode([
      'svaultai-wallet-backup-source/v1',
      vaultId,
      itemId,
      itemType,
      service,
      source.ciphertext,
    ])));
    _checkAccess();
    return base64Url.encode(digest.bytes).replaceAll('=', '');
  }

  Future<String> _verifyReadback({
    required String recordId,
    required String secretType,
    required int itemId,
    required String sourceSnapshot,
    required Map<String, dynamic> legacyRecord,
    String? expectedCiphertext,
  }) async {
    final row = await get('/vault/wallet-backup-v2/$recordId');
    _checkAccess();
    final encoded = row['payload_ciphertext'];
    if (row['backup_record_id'] != recordId ||
        row['secret_type'] != secretType ||
        row['envelope_version'] != _envelopeVersion ||
        encoded is! String ||
        encoded.isEmpty ||
        (expectedCiphertext != null && encoded != expectedCiphertext)) {
      throw const FormatException('Wallet backup readback changed');
    }
    try {
      final bytes = base64Url.decode(base64Url.normalize(encoded));
      final key = await VaultKeyHierarchy(mvk).walletBackupWrapKey();
      final decoded = jsonDecode(
          utf8.decode(await aesGcmUnwrap(key, Uint8List.fromList(bytes))));
      _checkAccess();
      if (decoded is! Map<String, dynamic> ||
          decoded['schema'] != _backupSchema ||
          decoded['backup_record_id'] != recordId ||
          decoded['secret_type'] != secretType ||
          decoded['source_item_id'] != itemId ||
          decoded['source_snapshot'] != sourceSnapshot ||
          decoded['legacy_record'] is! Map<String, dynamic> ||
          jsonEncode(decoded['legacy_record']) != jsonEncode(legacyRecord)) {
        throw const FormatException('Wallet backup readback mismatch');
      }
      return encoded;
    } catch (_) {
      throw const FormatException('Wallet backup readback mismatch');
    }
  }

  /// Verify an exact encrypted V2 copy for each supported old backup. The
  /// server sees only a secret type, a keyed opaque ID, and MVK ciphertext.
  /// A prior copy is reused after local decrypt/readback; no duplicates are
  /// posted. Sources remain unchanged even on a successful run.
  Future<WalletBackupV2PreparationResult> prepareAll({
    int maxRecords = 5000,
    bool bindForRetirement = false,
    bool deferUnreadableSource = false,
  }) async {
    _checkAccess();
    if (maxRecords <= 0 || maxRecords > 5000) {
      throw const FormatException('Invalid wallet backup limit');
    }
    if (bindForRetirement && deferUnreadableSource) {
      throw const FormatException('Retirement requires every wallet backup');
    }
    final inventory = await export.listItemsBounded(maxRecords: maxRecords);
    _checkAccess();
    final listed = await get('/vault/wallet-backup-v2');
    _checkAccess();
    final rows = listed['backups'];
    if (rows is! List ||
        rows.length > 5000 ||
        rows.any((row) => row is! Map<String, dynamic>)) {
      throw const FormatException('Invalid wallet backup list');
    }
    final existingIds = <String>{};
    for (final row in rows.cast<Map<String, dynamic>>()) {
      final id = row['backup_record_id'];
      if (id is! String || !existingIds.add(id)) {
        throw const FormatException('Invalid wallet backup list');
      }
    }
    final seenItems = <int>{};
    var inspected = 0;
    var created = 0;
    var verified = 0;
    var deferredUnreadable = 0;
    final verifiedSources = <int, String>{};
    final verifiedBackups = <int, ({
      String recordId,
      String secretType,
      String sourceSnapshot,
      String ciphertextDigest,
    })>{};
    for (final row in inventory) {
      final itemType = row['item_type'];
      final secretType = _secretTypeForItem[itemType];
      if (secretType == null) continue;
      inspected++;
      final itemId = row['item_id'];
      final chars = row['ciphertext_chars'];
      if (itemId is! int ||
          itemId <= 0 ||
          !seenItems.add(itemId) ||
          chars is! int ||
          chars <= 0 ||
          chars > _maxLegacyCiphertextChars) {
        throw const FormatException('Invalid older wallet backup inventory');
      }
      _checkAccess();
      final source =
          await export.readItemSource(itemId: itemId, ciphertextChars: chars);
      _checkAccess();
      if (source.sourceMetadata['item_type'] != itemType ||
          !_sourceSnapshotPattern.hasMatch(source.sourceSnapshot)) {
        throw const FormatException('Older wallet backup source changed');
      }
      // Only a local decode/shape failure may be deferred during the
      // copy-only pass. Inventory, export, stage, readback, and source-change
      // failures still stop the pass. The original old row is untouched.
      late final Map<String, dynamic> legacyRecord;
      try {
        legacyRecord = _validatedLegacyBackup(
            await legacyCodec.decodeLegacyItem(source.ciphertext),
            itemType as String,
            secretType);
      } on FormatException {
        _checkAccess();
        if (!deferUnreadableSource) rethrow;
        deferredUnreadable++;
        continue;
      } on SecretBoxAuthenticationError {
        _checkAccess();
        if (!deferUnreadableSource) rethrow;
        deferredUnreadable++;
        continue;
      }
      _checkAccess();
      final recordId = await _recordId(itemId, source.sourceSnapshot);
      late final String verifiedCiphertext;
      if (existingIds.contains(recordId)) {
        verifiedCiphertext = await _verifyReadback(
          recordId: recordId,
          secretType: secretType,
          itemId: itemId,
          sourceSnapshot: source.sourceSnapshot,
          legacyRecord: legacyRecord,
        );
      } else {
        final ciphertext = await _wrap({
          'schema': _backupSchema,
          'backup_record_id': recordId,
          'secret_type': secretType,
          'source_item_id': itemId,
          'source_snapshot': source.sourceSnapshot,
          'legacy_record': legacyRecord,
        });
        _checkAccess();
        var stageAcknowledged = false;
        var readbackVerified = false;
        String? recoveredCiphertext;
        try {
          final saved = await post('/vault/wallet-backup-v2', {
            'backup_record_id': recordId,
            'secret_type': secretType,
            'payload_ciphertext': ciphertext,
            'envelope_version': _envelopeVersion,
          });
          _checkAccess();
          if (saved['backup_record_id'] != recordId ||
              saved['envelope_version'] != _envelopeVersion) {
            throw const FormatException('Wallet backup stage mismatch');
          }
          stageAcknowledged = true;
        } catch (_) {
          // A lost response or competing retry may already have created the
          // keyed ID. Only an exact local readback can count it as prepared.
          recoveredCiphertext = await _verifyReadback(
            recordId: recordId,
            secretType: secretType,
            itemId: itemId,
            sourceSnapshot: source.sourceSnapshot,
            legacyRecord: legacyRecord,
          );
          readbackVerified = true;
        }
        if (!readbackVerified) {
          verifiedCiphertext = await _verifyReadback(
            recordId: recordId,
            secretType: secretType,
            itemId: itemId,
            sourceSnapshot: source.sourceSnapshot,
            legacyRecord: legacyRecord,
            expectedCiphertext: ciphertext,
          );
        } else {
          verifiedCiphertext = recoveredCiphertext!;
        }
        if (stageAcknowledged) created++;
        existingIds.add(recordId);
      }
      final still =
          await export.readItemSource(itemId: itemId, ciphertextChars: chars);
      _checkAccess();
      if (still.sourceSnapshot != source.sourceSnapshot ||
          still.sourceMetadata['item_type'] != itemType) {
        throw const FormatException('Older wallet backup source changed');
      }
      if (bindForRetirement) {
        final binding = await post(
          '/vault/wallet-backup-v2/$recordId/bind-legacy-source',
          {
            'source_item_id': itemId,
            'source_snapshot': source.sourceSnapshot,
          },
        );
        _checkAccess();
        if (binding['backup_record_id'] != recordId ||
            binding['source_item_id'] != itemId ||
            binding['bound'] != true) {
          throw const FormatException('Wallet backup source binding failed');
        }
      }
      verifiedSources[itemId] = await _stableLegacySourceDigest(itemId, still);
      final ciphertextHash = await Sha256().hash(utf8.encode(verifiedCiphertext));
      _checkAccess();
      verifiedBackups[itemId] = (
        recordId: recordId,
        secretType: secretType,
        sourceSnapshot: source.sourceSnapshot,
        ciphertextDigest: base64Url.encode(ciphertextHash.bytes).replaceAll('=', ''),
      );
      verified++;
    }
    return WalletBackupV2PreparationResult(
      inspected: inspected,
      created: created,
      verified: verified,
      deferredUnreadable: deferredUnreadable,
      verifiedLegacySources: Map<int, String>.unmodifiable(verifiedSources),
      verifiedBackups: Map.unmodifiable(verifiedBackups),
    );
  }

  /// Call after generic V2 item staging and immediately before retiring any
  /// old item. This permits the staged sidecars to change while rejecting an
  /// old backup edit, label change, insertion, or removal after the dedicated
  /// wallet backup was verified. No new wallet backup is created here.
  Future<void> verifyPreparedSourcesUnchanged(
    WalletBackupV2PreparationResult prepared,
  ) async {
    _checkAccess();
    if (prepared.deferredUnreadable != 0 ||
        prepared.inspected != prepared.verified ||
        prepared.verifiedLegacySources.length != prepared.verified ||
        prepared.verifiedBackups.length != prepared.verified) {
      throw const FormatException('Wallet backup preparation incomplete');
    }
    final inventory = await export.listItemsBounded(maxRecords: 5000);
    _checkAccess();
    final seen = <int>{};
    for (final row in inventory) {
      final type = row['item_type'];
      if (!_secretTypeForItem.containsKey(type)) continue;
      final itemId = row['item_id'];
      final chars = row['ciphertext_chars'];
      if (itemId is! int ||
          itemId <= 0 ||
          !seen.add(itemId) ||
          chars is! int ||
          chars <= 0 ||
          chars > _maxLegacyCiphertextChars ||
          !prepared.verifiedLegacySources.containsKey(itemId)) {
        throw const FormatException('Older wallet backup inventory changed');
      }
      final source = await export.readItemSource(
        itemId: itemId,
        ciphertextChars: chars,
      );
      _checkAccess();
      if (source.sourceMetadata['item_type'] != type ||
          await _stableLegacySourceDigest(itemId, source) !=
              prepared.verifiedLegacySources[itemId]) {
        throw const FormatException('Older wallet backup source changed');
      }
      final copy = prepared.verifiedBackups[itemId];
      if (copy == null || copy.secretType != _secretTypeForItem[type] ||
          copy.recordId != await _recordId(itemId, copy.sourceSnapshot)) {
        throw const FormatException('Wallet backup copy changed');
      }
      final legacyRecord = _validatedLegacyBackup(
        await legacyCodec.decodeLegacyItem(source.ciphertext),
        type as String,
        copy.secretType,
      );
      _checkAccess();
      final ciphertext = await _verifyReadback(
        recordId: copy.recordId,
        secretType: copy.secretType,
        itemId: itemId,
        sourceSnapshot: copy.sourceSnapshot,
        legacyRecord: legacyRecord,
      );
      final hash = await Sha256().hash(utf8.encode(ciphertext));
      _checkAccess();
      if (base64Url.encode(hash.bytes).replaceAll('=', '') !=
          copy.ciphertextDigest) {
        throw const FormatException('Wallet backup copy changed');
      }
    }
    if (seen.length != prepared.verifiedLegacySources.length) {
      throw const FormatException('Older wallet backup inventory changed');
    }
  }
}

class WalletBackupV2Summary {
  final String recordId;
  final String secretType;

  const WalletBackupV2Summary({
    required this.recordId,
    required this.secretType,
  });
}

class WalletBackupV2RevealedSecret {
  final String recordId;
  final String secretType;
  final String title;
  final String value;

  const WalletBackupV2RevealedSecret({
    required this.recordId,
    required this.secretType,
    required this.title,
    required this.value,
  });
}

/// Read one MVK-encrypted copy only after a fresh owner check. The server
/// returns ciphertext; this reader verifies the payload schema and keyed ID
/// before returning a single secret for an explicit local reveal.
class WalletBackupV2Reader {
  final SecretKey mvk;
  final String vaultId;
  final WalletBackupV2Get get;
  final Future<void> Function() verifyOwner;
  final bool Function() accessIsCurrent;

  const WalletBackupV2Reader({
    required this.mvk,
    required this.vaultId,
    required this.get,
    required this.verifyOwner,
    required this.accessIsCurrent,
  });

  void _checkAccess() {
    if (vaultId.isEmpty || !accessIsCurrent()) {
      throw StateError('Wallet backup access changed');
    }
  }

  Future<List<WalletBackupV2Summary>> listBackups() async {
    _checkAccess();
    final response = await get('/vault/wallet-backup-v2');
    _checkAccess();
    final rows = response['backups'];
    if (rows is! List || rows.length > 5000) {
      throw const FormatException('Invalid wallet backup list');
    }
    final seen = <String>{};
    final result = <WalletBackupV2Summary>[];
    for (final row in rows) {
      if (row is! Map<String, dynamic>) {
        throw const FormatException('Invalid wallet backup list');
      }
      final id = row['backup_record_id'];
      final type = row['secret_type'];
      if (id is! String || !_backupRecordIdPattern.hasMatch(id) ||
          !seen.add(id) || type is! String ||
          !_secretTypeForItem.containsValue(type) ||
          row['envelope_version'] != _envelopeVersion) {
        throw const FormatException('Invalid wallet backup list');
      }
      result.add(WalletBackupV2Summary(recordId: id, secretType: type));
    }
    _checkAccess();
    return List<WalletBackupV2Summary>.unmodifiable(result);
  }

  Future<WalletBackupV2RevealedSecret> revealOne(String recordId) async {
    _checkAccess();
    if (!_backupRecordIdPattern.hasMatch(recordId)) {
      throw const FormatException('Invalid wallet backup ID');
    }
    await verifyOwner();
    _checkAccess();
    final row = await get('/vault/wallet-backup-v2/$recordId');
    _checkAccess();
    final type = row['secret_type'];
    final encoded = row['payload_ciphertext'];
    if (row['backup_record_id'] != recordId ||
        type is! String || !_secretTypeForItem.containsValue(type) ||
        row['envelope_version'] != _envelopeVersion ||
        encoded is! String || encoded.isEmpty ||
        encoded.length > _maxBackupCiphertextChars ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(encoded)) {
      throw const FormatException('Invalid wallet backup readback');
    }
    late final Map<String, dynamic> payload;
    try {
      final envelope = base64Url.decode(base64Url.normalize(encoded));
      final key = await VaultKeyHierarchy(mvk).walletBackupWrapKey();
      final plaintext = await aesGcmUnwrap(key, Uint8List.fromList(envelope));
      try {
        final decoded = jsonDecode(utf8.decode(plaintext));
        if (decoded is! Map<String, dynamic>) {
          throw const FormatException('Invalid wallet backup readback');
        }
        payload = decoded;
      } finally {
        plaintext.fillRange(0, plaintext.length, 0);
      }
    } catch (_) {
      throw const FormatException('Invalid wallet backup readback');
    }
    _checkAccess();
    final itemId = payload['source_item_id'];
    final snapshot = payload['source_snapshot'];
    final legacy = payload['legacy_record'];
    final category = _secretTypeForItem.entries
        .where((entry) => entry.value == type)
        .single.key;
    if (payload['schema'] != _backupSchema ||
        payload['backup_record_id'] != recordId ||
        payload['secret_type'] != type ||
        itemId is! int || itemId <= 0 ||
        snapshot is! String || !_sourceSnapshotPattern.hasMatch(snapshot) ||
        legacy is! Map<String, dynamic>) {
      throw const FormatException('Invalid wallet backup readback');
    }
    _validatedLegacyBackup(legacy, category, type);
    final expectedId = await _walletBackupRecordId(
      mvk: mvk,
      vaultId: vaultId,
      itemId: itemId,
      sourceSnapshot: snapshot,
    );
    _checkAccess();
    if (expectedId != recordId) {
      throw const FormatException('Wallet backup identity mismatch');
    }
    final title = legacy['title'];
    final value = (legacy['fields'] as Map<String, dynamic>)[type] as String;
    return WalletBackupV2RevealedSecret(
      recordId: recordId,
      secretType: type,
      title: title is String && title.trim().isNotEmpty
          ? title.trim()
          : 'Saved wallet secret',
      value: value,
    );
  }
}
