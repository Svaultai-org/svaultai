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
}
