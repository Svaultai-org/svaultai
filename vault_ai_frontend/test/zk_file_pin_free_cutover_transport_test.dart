import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vault_ai_frontend/api_client.dart';
import 'package:vault_ai_frontend/services/zk_active_mvk.dart';
import 'package:vault_ai_frontend/services/vault_key_hierarchy.dart';

void main() {
  setUp(ZkActiveMvk.clear);
  tearDown(ZkActiveMvk.clear);

  test('private folder navigation never sends a decrypted path', () async {
    ZkActiveMvk.set(
      mvk: SecretKey(List<int>.filled(32, 54)),
      vaultId: 'synthetic-zk-vault',
      vaultHandle: 'synthetic-zk-handle',
    );
    final requests = <http.Request>[];
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.example',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response('{}', 200);
      }),
    );
    await expectLater(
      client.listFolder(
        authToken: 'synthetic-session',
        path: 'Private/Family',
      ),
      throwsStateError,
    );
    expect(requests, isEmpty);
  });

  test('legacy-only folder navigation retains its server route', () async {
    final requests = <http.Request>[];
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.example',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response('{"folders":[],"files":[]}', 200);
      }),
    );
    await client.listFolder(
      authToken: 'synthetic-session',
      path: 'Shared Folder',
    );
    expect(requests, hasLength(1));
    expect(requests.single.url.path, '/folders');
    expect(requests.single.url.queryParameters['path'], 'Shared Folder');
  });

  test(
    'cutover rejects every legacy PIN file request before network',
    () async {
      final mvk = SecretKey(List<int>.filled(32, 54));
      ZkActiveMvk.set(
        mvk: mvk,
        vaultId: 'synthetic-zk-vault',
        vaultHandle: 'synthetic-zk-handle',
      );
      final requests = <http.Request>[];
      final client = VaultAIClient(
        baseUrl: 'https://synthetic.example',
        httpClient: MockClient((request) async {
          requests.add(request);
          return http.Response('{}', 200);
        }),
      );
      final calls = <Future<Object?> Function()>[
        () => client.listVaultFiles(
          vaultName: '',
          pin: '123456',
          authToken: 'synthetic-session',
        ),
        () => client.downloadVaultFile(
          vaultName: '',
          fileId: 'synthetic-file',
          pin: '123456',
          authToken: 'synthetic-session',
        ),
        () => client.getDownloadManifest(
          vaultName: '',
          fileId: 'synthetic-file',
          pin: '123456',
          authToken: 'synthetic-session',
        ),
        () => client.initChunkedUpload(
          vaultName: '',
          pin: '123456',
          authToken: 'synthetic-session',
          filename: 'synthetic.bin',
          contentType: 'application/octet-stream',
          totalBytes: 1,
          chunkSize: 1,
        ),
        () => client.uploadVaultFile(
          vaultName: '',
          pin: '123456',
          authToken: 'synthetic-session',
          filename: 'synthetic.bin',
          fileBytes: Uint8List.fromList([1]),
        ),
      ];
      for (final call in calls) {
        await expectLater(call(), throwsStateError);
      }
      expect(requests, isEmpty);
    },
    skip: !kRequirePinFreeZkFiles,
  );

  test('retired upload and download PIN routes never send without an offer',
      () async {
    final requests = <http.Request>[];
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.example',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response('{}', 200);
      }),
    );
    await expectLater(client.uploadVaultFile(
      vaultName: 'synthetic', pin: '123456',
      authToken: 'synthetic-session', filename: 'synthetic.bin',
      fileBytes: Uint8List.fromList([1]),
    ), throwsStateError);
    await expectLater(client.initChunkedUpload(
      vaultName: 'synthetic', pin: '123456',
      authToken: 'synthetic-session', filename: 'synthetic.bin',
      contentType: 'application/octet-stream', totalBytes: 1, chunkSize: 1,
    ), throwsStateError);
    await expectLater(client.downloadVaultFile(
      vaultName: 'synthetic', pin: '123456',
      authToken: 'synthetic-session', fileId: 'synthetic-file',
    ), throwsStateError);
    await expectLater(client.getDownloadManifest(
      vaultName: 'synthetic', pin: '123456',
      authToken: 'synthetic-session', fileId: 'synthetic-file',
    ), throwsStateError);
    expect(requests, isEmpty);
  });

  test('file list without a private offer never sends a PIN', () async {
    final requests = <http.Request>[];
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.example',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response('{"files":[]}', 200);
      }),
    );
    await expectLater(
      client.listVaultFiles(
        vaultName: 'synthetic-legacy-vault',
        pin: '123456',
        authToken: 'synthetic-session',
      ),
      throwsStateError,
    );
    expect(requests, isEmpty);
  });

  test('unlocked vault without a signed list offer reads encrypted labels',
      () async {
    final mvk = SecretKey(List<int>.filled(32, 54));
    ZkActiveMvk.set(
      mvk: mvk,
      vaultId: 'synthetic-zk-vault',
      vaultHandle: 'synthetic-zk-handle',
    );
    final metadataKey = await VaultKeyHierarchy(mvk).metadataKey();
    final label = b64urlEncode(
      await aesGcmWrap(metadataKey, utf8.encode('Synthetic private file')),
    );
    final requests = <http.Request>[];
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.example',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(jsonEncode({
          'records': [
            {
              'file_id': 'synthetic-file',
              'file_name_ciphertext': label,
              'file_size': 1,
              'needs_naming': false,
            },
          ],
          'has_more': false,
        }), 200);
      }),
    );
    final listed = await client.listVaultFiles(
      vaultName: 'Do not send', pin: '123456',
      authToken: 'synthetic-session',
    );
    final file = (listed['files'] as List).single as Map;
    expect(file['file_name'], 'Synthetic private file');
    expect(requests, hasLength(1));
    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '/vault/files/metadata');
    expect(requests.single.body, isEmpty);
  });

  test('pending chunk ID completes and aborts with its upload token only',
      () async {
    final requests = <http.Request>[];
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.example',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(
          jsonEncode(<String, dynamic>{
            'status': 'complete',
            'file_id': 'synthetic-pending-file',
          }),
          200,
        );
      }),
    );
    const token = 'synthetic-upload-token-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    await client.finalizeChunkedUpload(
      authToken: 'synthetic-session',
      fileId: 'synthetic-pending-file',
      uploadToken: token,
    );
    await client.abortChunkedUpload(
      authToken: 'synthetic-session',
      fileId: 'synthetic-pending-file',
      uploadToken: token,
    );
    expect(requests.map((request) => request.url.path), <String>[
      '/upload-file/finalize-token',
      '/upload-file/abort-token',
    ]);
    for (final request in requests) {
      expect(request.method, 'POST');
      expect(jsonDecode(request.body), <String, dynamic>{
        'file_id': 'synthetic-pending-file',
        'upload_token': token,
      });
      expect(request.body, isNot(contains('pin')));
    }
    await expectLater(
      client.finalizeChunkedUpload(
        authToken: 'synthetic-session',
        fileId: 'synthetic-pending-file',
        uploadToken: '123456',
      ),
      throwsFormatException,
    );
    expect(requests, hasLength(2));
  });

  test('ZK V2 inventory sends only a trusted session GET', () async {
    ZkActiveMvk.set(
      mvk: SecretKey(List<int>.filled(32, 54)),
      vaultId: 'synthetic-zk-vault',
      vaultHandle: 'synthetic-zk-handle',
    );
    final requests = <http.Request>[];
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.example',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(
          '{"records":[],"has_more":false,"next_after_file_id":""}',
          200,
        );
      }),
    );
    final result = await client.listZkFileMetadata(
      authToken: 'synthetic-session',
    );
    expect(result['files'], isEmpty);
    expect(requests, hasLength(1));
    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '/vault/files/metadata');
    expect(requests.single.body, isEmpty);
    expect(
      requests.single.headers['authorization'],
      'Bearer synthetic-session',
    );
  });
}
