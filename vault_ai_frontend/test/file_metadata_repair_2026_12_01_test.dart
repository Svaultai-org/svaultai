import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/services/metadata_migration_client.dart';
import 'package:vault_ai_frontend/services/vault_key_hierarchy.dart';

void main() {
  test('owner device encrypts later file labels and forwards the CAS version',
      () async {
    final mvk = SecretKey(Uint8List.fromList(List<int>.generate(32, (i) => i)));
    final metadataKey = await VaultKeyHierarchy(mvk).metadataKey();
    final savedCiphertext = b64urlEncode(
      await aesGcmWrap(metadataKey, utf8.encode('Synthetic saved label')),
    );
    var nextCalls = 0;
    Map<String, dynamic>? appliedBody;
    final client = MetadataMigrationClient(
      mvk: mvk,
      sessionToken: 'session',
      proofProvider: () async => 'fresh-proof',
      get: (path, {bearerToken}) async => {},
      post: (path, body, {bearerToken}) async {
        expect(bearerToken, 'session');
        expect(body['zk_proof_token'], 'fresh-proof');
        if (path.endsWith('repair-next')) {
          if (nextCalls++ > 0) return {'rows': []};
          return {
            'rows': [
              {
                'row_id': 'synthetic-file',
                'row_version': '42',
                'plaintext': {
                  'file_name': 'Synthetic file name',
                  'saved_name': 'Synthetic saved label',
                },
                'existing_ciphertext': {
                  'saved_name_ciphertext': savedCiphertext,
                },
              },
            ],
          };
        }
        expect(path, '/vault/metadata-migration/files/repair-apply');
        appliedBody = body;
        return {'applied': 1, 'skipped': 0};
      },
    );

    final result = await client.repairFileLabelsOnce();
    expect(result.error, isNull);
    expect(result.completed, isTrue);
    expect(result.rowsApplied, 1);
    final encoded = jsonEncode(appliedBody);
    expect(encoded, isNot(contains('Synthetic file name')));
    expect(encoded, isNot(contains('Synthetic saved label')));
    final row = (appliedBody!['rows'] as List).single as Map;
    expect(row['row_version'], '42');
    final newCiphertext = row['ciphertext'] as Map;
    expect(newCiphertext.keys, ['file_name_ciphertext']);
    expect(
      utf8.decode(await aesGcmUnwrap(
        metadataKey,
        b64urlDecode(newCiphertext['file_name_ciphertext'] as String),
      )),
      'Synthetic file name',
    );
    expect((row['existing_ciphertext'] as Map)['saved_name_ciphertext'],
        savedCiphertext);
  });

  test('unverifiable existing ciphertext is never submitted', () async {
    var applyCalled = false;
    final client = MetadataMigrationClient(
      mvk: SecretKey(Uint8List(32)),
      sessionToken: 'session',
      proofProvider: () async => 'fresh-proof',
      get: (path, {bearerToken}) async => {},
      post: (path, body, {bearerToken}) async {
        if (path.endsWith('repair-next')) {
          return {
            'rows': [
              {
                'row_id': 'synthetic-file',
                'row_version': '42',
                'plaintext': {'file_name': 'Synthetic name'},
                'existing_ciphertext': {
                  'file_name_ciphertext': b64urlEncode(Uint8List.fromList(
                      [1, ...List<int>.filled(28, 0)])),
                },
              },
            ],
          };
        }
        applyCalled = true;
        return {'applied': 1, 'skipped': 0};
      },
    );
    final result = await client.repairFileLabelsOnce();
    expect(result.completed, isFalse);
    expect(result.error, isNotNull);
    expect(applyCalled, isFalse);
  });

  test('offer refresh callback runs after repair and old-session batch work',
      () async {
    final events = <String>[];
    var repairNextCalls = 0;
    final result = await runMetadataMigrationBestEffort(
      mvk: SecretKey(Uint8List(32)),
      sessionToken: 'synthetic-session',
      proofProvider: () async => 'fresh-proof',
      post: (path, body, {bearerToken}) async {
        expect(bearerToken, 'synthetic-session');
        if (path.endsWith('repair-next')) {
          events.add('repair-next');
          if (repairNextCalls++ == 0) {
            return {
              'rows': [{
                'row_id': 'synthetic-file', 'row_version': '42',
                'plaintext': {'file_name': 'Synthetic label'},
                'existing_ciphertext': {},
              }],
            };
          }
          return {'rows': []};
        }
        if (path.endsWith('repair-apply')) {
          events.add('repair-apply');
          return {'applied': 1, 'skipped': 0};
        }
        expect(path, '/vault/metadata-migration/next-batch');
        events.add('migration-next');
        return {'table': '', 'rows': []};
      },
      get: (path, {bearerToken}) async {
        expect(path, '/vault/metadata-migration/status');
        expect(bearerToken, 'synthetic-session');
        events.add('migration-status');
        return {'completed_at': null};
      },
      afterFileRepair: (repair) async {
        expect(repair.rowsApplied, 1);
        events.add('offer-refresh');
      },
    );
    expect(result.error, isNull);
    expect(events, [
      'repair-next', 'repair-apply', 'repair-next',
      'migration-next', 'migration-status', 'offer-refresh',
    ]);
  });

  test('completed repair rechecks offers after another device repaired labels',
      () async {
    var refreshed = false;
    final result = await runMetadataMigrationBestEffort(
      mvk: SecretKey(Uint8List(32)),
      sessionToken: 'synthetic-session',
      proofProvider: () async => 'synthetic-proof',
      post: (path, body, {bearerToken}) async {
        if (path.endsWith('/repair-next')) return {'rows': []};
        expect(path, '/vault/metadata-migration/next-batch');
        return {'table': '', 'rows': []};
      },
      get: (path, {bearerToken}) async => {'completed_at': null},
      afterFileRepair: (repair) async {
        expect(repair.completed, isTrue);
        expect(repair.rowsApplied, 0);
        refreshed = true;
      },
    );
    expect(result.error, isNull);
    expect(refreshed, isTrue);
  });

  test('metadata migration returns the source version without plaintext',
      () async {
    var nextCalls = 0;
    Map<String, dynamic>? appliedBody;
    final client = MetadataMigrationClient(
      mvk: SecretKey(Uint8List(32)),
      sessionToken: 'synthetic-session',
      proofProvider: () async => 'fresh-proof',
      get: (path, {bearerToken}) async => {'completed_at': true},
      post: (path, body, {bearerToken}) async {
        if (path.endsWith('next-batch')) {
          if (nextCalls++ > 0) return {'table': '', 'rows': []};
          return {
            'table': 'notifications',
            'rows': [
              {
                'row_id': 1,
                'row_version': '42',
                'plaintext': {'title': 'Synthetic title'},
              },
            ],
          };
        }
        expect(path, '/vault/metadata-migration/apply-batch');
        appliedBody = body;
        return {'applied': 1, 'skipped': 0};
      },
    );

    final result = await client.runOnce();
    expect(result.error, isNull);
    expect(result.rowsApplied, 1);
    final row = (appliedBody!['rows'] as List).single as Map;
    expect(row['row_version'], '42');
    expect(jsonEncode(appliedBody), isNot(contains('Synthetic title')));
  });

  test('metadata migration refuses a server without source versions',
      () async {
    var applyCalled = false;
    final client = MetadataMigrationClient(
      mvk: SecretKey(Uint8List(32)),
      sessionToken: 'synthetic-session',
      proofProvider: () async => 'fresh-proof',
      get: (path, {bearerToken}) async => {},
      post: (path, body, {bearerToken}) async {
        if (path.endsWith('next-batch')) {
          return {
            'table': 'notifications',
            'rows': [
              {
                'row_id': 1,
                'plaintext': {'title': 'Synthetic title'},
              },
            ],
          };
        }
        applyCalled = true;
        return {'applied': 1, 'skipped': 0};
      },
    );

    final result = await client.runOnce();
    expect(result.error, isNotNull);
    expect(applyCalled, isFalse);
  });
}
