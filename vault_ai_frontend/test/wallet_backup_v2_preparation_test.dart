import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/services/legacy_ciphertext_export_client.dart';
import 'package:vault_ai_frontend/services/legacy_ciphertext_migration_codec.dart';
import 'package:vault_ai_frontend/services/vault_key_hierarchy.dart';
import 'package:vault_ai_frontend/services/wallet_backup_v2_preparation.dart';

const _snapshotA = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
const _snapshotB = 'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB';
const _secret = 'synthetic wallet backup secret';

class _Export extends LegacyCiphertextExportClient {
  _Export(this.source, this.itemType)
      : super(
          post: (_, __) async => throw StateError('Unexpected export request'),
          proofProvider: () async => 'synthetic-proof',
        );

  LegacyCiphertextSource source;
  final String itemType;
  LegacyCiphertextSource? laterSource;
  int reads = 0;

  @override
  Future<List<Map<String, dynamic>>> listItemsBounded({
    required int maxRecords,
  }) async =>
      [
        {
          'item_id': 42,
          'item_type': itemType,
          'ciphertext_chars': source.ciphertext.length
        },
      ];

  @override
  Future<LegacyCiphertextSource> readItemSource({
    required int itemId,
    required int ciphertextChars,
  }) async {
    expect(itemId, 42);
    expect(ciphertextChars, source.ciphertext.length);
    reads++;
    return reads > 1 && laterSource != null ? laterSource! : source;
  }
}

class _MultipleExport extends LegacyCiphertextExportClient {
  _MultipleExport(this.sources, {this.failReadId})
      : super(
          post: (_, __) async => throw StateError('Unexpected export request'),
          proofProvider: () async => 'synthetic-proof',
        );

  final Map<int, LegacyCiphertextSource> sources;
  final int? failReadId;

  @override
  Future<List<Map<String, dynamic>>> listItemsBounded({
    required int maxRecords,
  }) async => [
        for (final entry in sources.entries)
          {
            'item_id': entry.key,
            'item_type': entry.value.sourceMetadata['item_type'],
            'ciphertext_chars': entry.value.ciphertext.length,
          },
      ];

  @override
  Future<LegacyCiphertextSource> readItemSource({
    required int itemId,
    required int ciphertextChars,
  }) async {
    if (itemId == failReadId) throw StateError('Synthetic export failure');
    final source = sources[itemId]!;
    expect(ciphertextChars, source.ciphertext.length);
    return source;
  }
}

class _Server {
  final rows = <String, Map<String, dynamic>>{};
  final writes = <Map<String, dynamic>>[];
  final reads = <String>[];
  final bindings = <String, Map<String, dynamic>>{};
  bool tamperReadback = false;
  bool losePostResponse = false;
  void Function()? afterPost;

  Future<Map<String, dynamic>> post(
      String path, Map<String, dynamic> body) async {
    if (path.endsWith('/bind-legacy-source')) {
      final id = path.split('/')[3];
      expect(rows.containsKey(id), isTrue);
      expect(body.keys, {'source_item_id', 'source_snapshot'});
      expect(jsonEncode(body), isNot(contains(_secret)));
      bindings[id] = Map<String, dynamic>.from(body);
      return {
        'backup_record_id': id,
        'source_item_id': body['source_item_id'],
        'bound': true,
        'already_bound': false,
      };
    }
    expect(path, '/vault/wallet-backup-v2');
    final wire = jsonEncode(body);
    expect(wire, isNot(contains(_secret)));
    expect(wire, isNot(contains('raw-pin-sentinel')));
    expect(
        body.keys,
        containsAll(<String>[
          'backup_record_id',
          'secret_type',
          'payload_ciphertext',
          'envelope_version',
        ]));
    expect(body.keys, hasLength(4));
    writes.add(Map<String, dynamic>.from(body));
    final id = body['backup_record_id'] as String;
    rows[id] = Map<String, dynamic>.from(body);
    afterPost?.call();
    if (losePostResponse) throw StateError('Synthetic lost response');
    return {'backup_record_id': id, 'envelope_version': 'client_mvk_v2'};
  }

  Future<Map<String, dynamic>> get(String path) async {
    reads.add(path);
    if (path == '/vault/wallet-backup-v2') {
      return {
        'backups': rows.values
            .map((row) => {
                  'backup_record_id': row['backup_record_id'],
                  'secret_type': row['secret_type'],
                  'envelope_version': row['envelope_version'],
                })
            .toList()
      };
    }
    final id = path.split('/').last;
    final row = rows[id];
    if (row == null) throw StateError('Synthetic 404');
    return {
      ...row,
      if (tamperReadback) 'payload_ciphertext': 'AQIDBA',
    };
  }
}

Future<
    ({
      WalletBackupV2Preparation preparation,
      _Export export,
      _Server server
    })> _setup({
  String? schema = 'crypto_sensitive_backup_v1',
  String category = 'crypto_private_key',
  String fieldType = 'private_key',
  String secretField = 'private_key',
}) async {
  final legacyKey = SecretKey(List<int>.filled(32, 7));
  final mvk = SecretKey(List<int>.filled(32, 9));
  final codec = LegacyCiphertextMigrationCodec(
    legacyKey: legacyKey,
    mvk: mvk,
  );
  final ciphertext = await codec.encodeLegacyItem({
    'category': category,
    'title': 'Synthetic wallet key',
    'fields': {
      secretField: _secret,
      'secret_type': fieldType,
      'asset': 'ETH',
      'network': 'Ethereum',
      'wallet_label': 'Synthetic wallet',
    },
    'notes': 'synthetic note',
    'item_id': 'synthetic-item-uuid',
    if (schema != null) 'schema': schema,
    'warningConfirmed': true,
  });
  final source = LegacyCiphertextSource(
    ciphertext: ciphertext,
    sourceSnapshot: _snapshotA,
    sourceMetadata: {'item_type': category},
  );
  final export = _Export(source, category);
  final server = _Server();
  final preparation = WalletBackupV2Preparation(
    export: export,
    legacyCodec: codec,
    mvk: mvk,
    vaultId: 'synthetic-vault',
    post: server.post,
    get: server.get,
    accessIsCurrent: () => true,
  );
  return (preparation: preparation, export: export, server: server);
}

void main() {
  test('copy-only owner pass defers unreadable backup and prepares next row',
      () async {
    final setup = await _setup();
    final broken = LegacyCiphertextSource(
      ciphertext: 'not-base64',
      sourceSnapshot: _snapshotA,
      sourceMetadata: const {'item_type': 'crypto_private_key'},
    );
    final export = _MultipleExport({42: broken, 43: setup.export.source});
    final preparation = WalletBackupV2Preparation(
      export: export,
      legacyCodec: setup.preparation.legacyCodec,
      mvk: setup.preparation.mvk,
      vaultId: 'synthetic-vault',
      post: setup.server.post,
      get: setup.server.get,
      accessIsCurrent: () => true,
    );
    final result = await preparation.prepareAll(deferUnreadableSource: true);
    expect((result.inspected, result.created, result.verified,
        result.deferredUnreadable), (2, 1, 1, 1));
    expect(result.verifiedBackups.keys, {43});
    expect(setup.server.writes, hasLength(1));
    expect(broken.ciphertext, 'not-base64');
    await expectLater(
      preparation.verifyPreparedSourcesUnchanged(result),
      throwsFormatException,
    );
    await expectLater(
      preparation.prepareAll(
        bindForRetirement: true,
        deferUnreadableSource: true,
      ),
      throwsFormatException,
    );
  });

  test('strict retirement and export failures never defer an unreadable row',
      () async {
    final setup = await _setup();
    final broken = LegacyCiphertextSource(
      ciphertext: 'not-base64',
      sourceSnapshot: _snapshotA,
      sourceMetadata: const {'item_type': 'crypto_private_key'},
    );
    WalletBackupV2Preparation withExport(_MultipleExport export) =>
        WalletBackupV2Preparation(
          export: export,
          legacyCodec: setup.preparation.legacyCodec,
          mvk: setup.preparation.mvk,
          vaultId: 'synthetic-vault',
          post: setup.server.post,
          get: setup.server.get,
          accessIsCurrent: () => true,
        );
    await expectLater(
      withExport(_MultipleExport({42: broken, 43: setup.export.source}))
          .prepareAll(bindForRetirement: true),
      throwsFormatException,
    );
    await expectLater(
      withExport(_MultipleExport(
        {42: broken, 43: setup.export.source},
        failReadId: 42,
      )).prepareAll(deferUnreadableSource: true),
      throwsStateError,
    );
    expect(setup.server.writes, isEmpty);
  });

  test('copy-only pass defers an authentication-failed old ciphertext',
      () async {
    final setup = await _setup();
    final altered = base64.decode(setup.export.source.ciphertext);
    altered[15] ^= 1;
    final broken = LegacyCiphertextSource(
      ciphertext: base64.encode(altered),
      sourceSnapshot: _snapshotA,
      sourceMetadata: const {'item_type': 'crypto_private_key'},
    );
    final preparation = WalletBackupV2Preparation(
      export: _MultipleExport({42: broken, 43: setup.export.source}),
      legacyCodec: setup.preparation.legacyCodec,
      mvk: setup.preparation.mvk,
      vaultId: 'synthetic-vault',
      post: setup.server.post,
      get: setup.server.get,
      accessIsCurrent: () => true,
    );
    final result = await preparation.prepareAll(deferUnreadableSource: true);
    expect((result.deferredUnreadable, result.verified), (1, 1));
    expect(setup.server.writes, hasLength(1));
    expect(result.verifiedBackups.keys, {43});
  });

  test('all three supported sensitive backup types stay encrypted on wire',
      () async {
    for (final backup in <({String category, String secretType})>[
      (category: 'crypto_private_key', secretType: 'private_key'),
      (category: 'crypto_seed_phrase', secretType: 'seed_phrase'),
      (category: 'crypto_recovery_phrase', secretType: 'recovery_phrase'),
    ]) {
      final setup = await _setup(
        category: backup.category,
        fieldType: backup.secretType,
        secretField: backup.secretType,
      );
      final result = await setup.preparation.prepareAll();
      expect(result.verified, 1);
      expect(setup.server.writes.single['secret_type'], backup.secretType);
      expect(jsonEncode(setup.server.writes.single), isNot(contains(_secret)));
    }
  });

  test('copies an exact backup once and verifies a retry locally', () async {
    final setup = await _setup();
    final first = await setup.preparation.prepareAll();
    expect((first.inspected, first.created, first.verified), (1, 1, 1));
    expect(setup.server.writes, hasLength(1));
    final id = setup.server.writes.single['backup_record_id'] as String;
    expect(id, startsWith('wb2_'));
    expect(setup.server.writes.single['secret_type'], 'private_key');
    expect(setup.export.source.sourceSnapshot, _snapshotA);
    final second = await setup.preparation.prepareAll();
    expect((second.inspected, second.created, second.verified), (1, 0, 1));
    expect(setup.server.writes, hasLength(1));
  });

  test('retirement preparation binds only the locally verified backup',
      () async {
    final setup = await _setup();
    final first = await setup.preparation.prepareAll(bindForRetirement: true);
    expect(first.verified, 1);
    expect(setup.server.writes, hasLength(1));
    final id = setup.server.writes.single['backup_record_id'] as String;
    expect(setup.server.bindings[id], {
      'source_item_id': 42,
      'source_snapshot': _snapshotA,
    });
    await setup.preparation.prepareAll(bindForRetirement: true);
    expect(setup.server.writes, hasLength(1));
    expect(setup.server.bindings, hasLength(1));
  });

  test(
      'generic sidecar staging can change the snapshot without duplicating '
      'a prepared backup', () async {
    final setup = await _setup();
    final prepared = await setup.preparation.prepareAll();
    expect(prepared.verifiedLegacySources.keys, {42});
    expect(prepared.verifiedLegacySources[42], hasLength(43));
    setup.export.laterSource = LegacyCiphertextSource(
      ciphertext: setup.export.source.ciphertext,
      sourceSnapshot: _snapshotB,
      sourceMetadata: const {'item_type': 'crypto_private_key'},
    );
    await setup.preparation.verifyPreparedSourcesUnchanged(prepared);
    expect(setup.server.writes, hasLength(1));
  });

  test('final retirement pass reopens the exact backup copy', () async {
    final setup = await _setup();
    final prepared = await setup.preparation.prepareAll(
      bindForRetirement: true,
    );
    final id = setup.server.writes.single['backup_record_id'] as String;
    expect(prepared.verifiedBackups.keys, {42});
    expect(prepared.verifiedBackups[42].toString(), isNot(contains(_secret)));
    setup.server.reads.clear();
    await setup.preparation.verifyPreparedSourcesUnchanged(prepared);
    expect(setup.server.reads, contains('/vault/wallet-backup-v2/$id'));

    // An unchanged old source is insufficient if the dedicated copy changes.
    setup.server.tamperReadback = true;
    await expectLater(
      setup.preparation.verifyPreparedSourcesUnchanged(prepared),
      throwsFormatException,
    );
    setup.server.tamperReadback = false;
    final original = setup.server.rows[id]!['payload_ciphertext'] as String;
    final key = await VaultKeyHierarchy(setup.preparation.mvk)
        .walletBackupWrapKey();
    final plaintext = await aesGcmUnwrap(
      key,
      Uint8List.fromList(base64Url.decode(base64Url.normalize(original))),
    );
    final samePayloadWithNewNonce = base64Url
        .encode(await aesGcmWrap(key, plaintext))
        .replaceAll('=', '');
    expect(samePayloadWithNewNonce, isNot(original));
    setup.server.rows[id]!['payload_ciphertext'] = samePayloadWithNewNonce;
    await expectLater(
      setup.preparation.verifyPreparedSourcesUnchanged(prepared),
      throwsFormatException,
    );
    setup.server.rows.remove(id);
    await expectLater(
      setup.preparation.verifyPreparedSourcesUnchanged(prepared),
      throwsStateError,
    );
    expect(setup.export.source.sourceSnapshot, _snapshotA);
  });

  test('changed old backup or label stops conversion before retirement',
      () async {
    final setup = await _setup();
    final prepared = await setup.preparation.prepareAll();
    setup.export.laterSource = LegacyCiphertextSource(
      ciphertext: '${setup.export.source.ciphertext}X',
      sourceSnapshot: _snapshotB,
      sourceMetadata: const {'item_type': 'crypto_private_key'},
    );
    await expectLater(
      setup.preparation.verifyPreparedSourcesUnchanged(prepared),
      throwsFormatException,
    );
    setup.export.laterSource = LegacyCiphertextSource(
      ciphertext: setup.export.source.ciphertext,
      sourceSnapshot: _snapshotB,
      sourceMetadata: const {
        'item_type': 'crypto_private_key',
        'service': 'changed label',
      },
    );
    await expectLater(
      setup.preparation.verifyPreparedSourcesUnchanged(prepared),
      throwsFormatException,
    );
    expect(setup.server.writes, hasLength(1));
  });

  test('a lost stage response verifies the saved copy without duplicating it',
      () async {
    final setup = await _setup();
    setup.server.losePostResponse = true;
    final result = await setup.preparation.prepareAll();
    expect((result.created, result.verified), (0, 1));
    expect(setup.server.writes, hasLength(1));
    await setup.preparation.prepareAll();
    expect(setup.server.writes, hasLength(1));
  });

  test('tampered readback cannot count as prepared', () async {
    final setup = await _setup();
    setup.server.tamperReadback = true;
    await expectLater(setup.preparation.prepareAll(), throwsFormatException);
    expect(setup.export.source.sourceSnapshot, _snapshotA);
    expect(setup.server.writes, hasLength(1));
  });

  test('unsupported source schema and contradictory type fail before write',
      () async {
    for (final options
        in <({String? schema, String category, String fieldType})>[
      (schema: null, category: 'crypto_private_key', fieldType: 'private_key'),
      (
        schema: 'crypto_sensitive_backup_v1',
        category: 'crypto_seed_phrase',
        fieldType: 'private_key'
      ),
      (
        schema: 'crypto_sensitive_backup_v1',
        category: 'crypto_private_key',
        fieldType: 'seed_phrase'
      ),
    ]) {
      final setup = await _setup(
        schema: options.schema,
        category: options.category,
        fieldType: options.fieldType,
      );
      await expectLater(setup.preparation.prepareAll(), throwsFormatException);
      expect(setup.server.writes, isEmpty);
    }
  });

  test('source change after readback leaves the source and rejects success',
      () async {
    final setup = await _setup();
    setup.export.laterSource = LegacyCiphertextSource(
      ciphertext: setup.export.source.ciphertext,
      sourceSnapshot: _snapshotB,
      sourceMetadata: const {'item_type': 'crypto_private_key'},
    );
    await expectLater(setup.preparation.prepareAll(), throwsFormatException);
    expect(setup.server.writes, hasLength(1));
    expect(setup.export.source.sourceSnapshot, _snapshotA);
  });

  test('session change before stage cannot write a backup', () async {
    final setup = await _setup();
    var current = true;
    final preparation = WalletBackupV2Preparation(
      export: setup.export,
      legacyCodec: setup.preparation.legacyCodec,
      mvk: setup.preparation.mvk,
      vaultId: 'synthetic-vault',
      post: setup.server.post,
      get: (path) async {
        final response = await setup.server.get(path);
        current = false;
        return response;
      },
      accessIsCurrent: () => current,
    );
    await expectLater(preparation.prepareAll(), throwsStateError);
    expect(setup.server.writes, isEmpty);
  });

  test('owner verification precedes an exact local secret read', () async {
    final setup = await _setup();
    await setup.preparation.prepareAll();
    final id = setup.server.writes.single['backup_record_id'] as String;
    setup.server.reads.clear();
    var verified = 0;
    final reader = WalletBackupV2Reader(
      mvk: setup.preparation.mvk,
      vaultId: 'synthetic-vault',
      get: setup.server.get,
      verifyOwner: () async { verified++; },
      accessIsCurrent: () => true,
    );
    final summaries = await reader.listBackups();
    expect(summaries.single.recordId, id);
    expect(summaries.single.secretType, 'private_key');
    expect(verified, 0);
    final revealed = await reader.revealOne(id);
    expect(verified, 1);
    expect(setup.server.reads.last, '/vault/wallet-backup-v2/$id');
    expect(revealed.title, 'Synthetic wallet key');
    expect(revealed.secretType, 'private_key');
    expect(revealed.value, _secret);
    expect(jsonEncode(setup.server.writes.single), isNot(contains(_secret)));
  });

  test('failed owner check and stale session never reveal or fetch a secret',
      () async {
    final setup = await _setup();
    await setup.preparation.prepareAll();
    final id = setup.server.writes.single['backup_record_id'] as String;
    setup.server.reads.clear();
    final denied = WalletBackupV2Reader(
      mvk: setup.preparation.mvk,
      vaultId: 'synthetic-vault',
      get: setup.server.get,
      verifyOwner: () async => throw StateError('Synthetic denied'),
      accessIsCurrent: () => true,
    );
    await expectLater(denied.revealOne(id), throwsStateError);
    expect(setup.server.reads, isEmpty);

    var current = true;
    final stale = WalletBackupV2Reader(
      mvk: setup.preparation.mvk,
      vaultId: 'synthetic-vault',
      get: (path) async {
        final response = await setup.server.get(path);
        current = false;
        return response;
      },
      verifyOwner: () async {},
      accessIsCurrent: () => current,
    );
    await expectLater(stale.revealOne(id), throwsStateError);
  });

  test('wrong vault, wrong key, and changed type cannot reveal a copy',
      () async {
    final setup = await _setup();
    await setup.preparation.prepareAll();
    final id = setup.server.writes.single['backup_record_id'] as String;
    WalletBackupV2Reader reader(SecretKey key, String vaultId) =>
        WalletBackupV2Reader(
          mvk: key,
          vaultId: vaultId,
          get: setup.server.get,
          verifyOwner: () async {},
          accessIsCurrent: () => true,
        );
    await expectLater(
      reader(setup.preparation.mvk, 'different-vault').revealOne(id),
      throwsFormatException,
    );
    await expectLater(
      reader(SecretKey(List<int>.filled(32, 10)), 'synthetic-vault')
          .revealOne(id),
      throwsFormatException,
    );
    setup.server.rows[id]!['secret_type'] = 'seed_phrase';
    await expectLater(
      reader(setup.preparation.mvk, 'synthetic-vault').revealOne(id),
      throwsFormatException,
    );
  });

  test('valid ciphertext with forged schema or identity is rejected locally',
      () async {
    final setup = await _setup();
    await setup.preparation.prepareAll();
    final id = setup.server.writes.single['backup_record_id'] as String;
    final row = setup.server.rows[id]!;
    final key = await VaultKeyHierarchy(setup.preparation.mvk)
        .walletBackupWrapKey();
    final decoded = jsonDecode(utf8.decode(await aesGcmUnwrap(
      key,
      b64urlDecode(row['payload_ciphertext'] as String),
    ))) as Map<String, dynamic>;
    final reader = WalletBackupV2Reader(
      mvk: setup.preparation.mvk,
      vaultId: 'synthetic-vault',
      get: setup.server.get,
      verifyOwner: () async {},
      accessIsCurrent: () => true,
    );
    for (final changed in <Map<String, dynamic>>[
      {...decoded, 'schema': 'unexpected'},
      {...decoded, 'backup_record_id': 'wb2_${''.padRight(43, 'A')}'},
      {...decoded, 'source_item_id': 43},
    ]) {
      row['payload_ciphertext'] =
          b64urlEncode(await aesGcmWrap(key, utf8.encode(jsonEncode(changed))));
      await expectLater(reader.revealOne(id), throwsFormatException);
    }
  });
}
