// Owner-only, copy-only upgrade for older sensitive wallet backups. The old
// PIN-key ciphertext is exported with a one-use OPAQUE proof, decrypted only
// on this device, and preserved. No route here deletes or reveals a backup.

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
const _secretTypeForItem = <String, String>{
  'crypto_seed_phrase': 'seed_phrase',
  'crypto_private_key': 'private_key',
  'crypto_recovery_phrase': 'recovery_phrase',
};

class WalletBackupV2PreparationResult {
  final int inspected;
  final int created;
  final int verified;

  const WalletBackupV2PreparationResult({
    required this.inspected,
    required this.created,
    required this.verified,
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
    final key = await VaultKeyHierarchy(mvk).walletBackupIdKey();
    final mac = await Hmac.sha256().calculateMac(
      utf8.encode('$vaultId\x00$itemId\x00$sourceSnapshot'),
      secretKey: key,
    );
    _checkAccess();
    return 'wb2_${base64Url.encode(mac.bytes).replaceAll('=', '')}';
  }

  Map<String, dynamic> _validateLegacyRecord(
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

  Future<String> _wrap(Map<String, dynamic> payload) async {
    final key = await VaultKeyHierarchy(mvk).walletBackupWrapKey();
    final bytes = await aesGcmWrap(key, utf8.encode(jsonEncode(payload)));
    _checkAccess();
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  Future<void> _verifyReadback({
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
  }) async {
    _checkAccess();
    if (maxRecords <= 0 || maxRecords > 5000) {
      throw const FormatException('Invalid wallet backup limit');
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
          !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(source.sourceSnapshot)) {
        throw const FormatException('Older wallet backup source changed');
      }
      final legacyRecord = _validateLegacyRecord(
          await legacyCodec.decodeLegacyItem(source.ciphertext),
          itemType as String,
          secretType);
      _checkAccess();
      final recordId = await _recordId(itemId, source.sourceSnapshot);
      if (existingIds.contains(recordId)) {
        await _verifyReadback(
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
          await _verifyReadback(
            recordId: recordId,
            secretType: secretType,
            itemId: itemId,
            sourceSnapshot: source.sourceSnapshot,
            legacyRecord: legacyRecord,
          );
          readbackVerified = true;
        }
        if (!readbackVerified) {
          await _verifyReadback(
            recordId: recordId,
            secretType: secretType,
            itemId: itemId,
            sourceSnapshot: source.sourceSnapshot,
            legacyRecord: legacyRecord,
            expectedCiphertext: ciphertext,
          );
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
      verified++;
    }
    return WalletBackupV2PreparationResult(
        inspected: inspected, created: created, verified: verified);
  }
}
