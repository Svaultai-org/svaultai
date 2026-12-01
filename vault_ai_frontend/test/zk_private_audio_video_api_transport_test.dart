import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vault_ai_frontend/api_client.dart';
import 'package:vault_ai_frontend/services/file_v2_writer.dart';
import 'package:vault_ai_frontend/services/zk_active_mvk.dart';

void main() {
  test('approval sends only digest, opaque IDs, and fresh OPAQUE proof',
      () async {
    final requests = <http.Request>[];
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.example',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(
            jsonEncode(<String, Object>{'code': 'a' * 32}), 200);
      }),
    );
    final approval = await client.authorizeZkPrivateAudioVideo(
      authToken: 'synthetic-session',
      body: <String, Object>{
        'file_id': 'synthetic-file-1',
        'media_kind': 'audio',
        'packet_sha256': 'b' * 64,
      },
      zkProofToken: 'synthetic-opaque-proof',
      accessGuard: () {},
    );
    expect(approval['code'], 'a' * 32);
    expect(requests, hasLength(1));
    expect(requests.single.url.path, '/chat/zk/audio-video/authorize');
    final body = jsonDecode(requests.single.body) as Map<String, dynamic>;
    expect(
        body.keys,
        containsAll(<String>[
          'file_id',
          'media_kind',
          'packet_sha256',
          'zk_proof_token',
        ]));
    expect(body, isNot(contains('pin')));
    expect(body, isNot(contains('vault_name')));
    expect(body, isNot(contains('media_base64')));
  });

  test('changed session blocks upload before request', () async {
    var requests = 0;
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.example',
      httpClient: MockClient((_) async {
        requests++;
        return http.Response('{}', 200);
      }),
    );
    await expectLater(
      client.transcribeZkPrivateAudioVideo(
        authToken: 'synthetic-session',
        body: <String, Object>{
          'file_id': 'synthetic-file-1',
          'media_kind': 'audio',
          'mime_type': 'audio/mpeg',
          'question': 'What is said?',
          'byte_sha256': 'b' * 64,
          'size_bytes': 20,
          'media_base64': 'synthetic-media',
          'approval_code': 'a' * 32,
        },
        accessGuard: () => throw StateError('session changed'),
      ),
      throwsStateError,
    );
    expect(requests, 0);
  });

  test('bounded V2 download rejects oversized manifest before any chunk',
      () async {
    final mvk = SecretKey(List<int>.filled(32, 7));
    ZkActiveMvk.set(
      mvk: mvk,
      vaultId: 'synthetic-vault',
      vaultHandle: 'synthetic-handle',
    );
    addTearDown(ZkActiveMvk.clear);
    setApiClientDeviceId('synthetic-device');
    final source =
        Uint8List.fromList(<int>[0x49, 0x44, 0x33, ...List<int>.filled(40, 0)]);
    final staged = await FileV2Writer(mvk).prepare(
      fileId: FileV2Writer.newFileId(),
      fileName: 'synthetic.mp3',
      bytes: source,
      contentType: 'audio/mpeg',
      chunkSize: 32,
    );
    var chunkReads = 0;
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.example',
      httpClient: MockClient((request) async {
        if (request.url.path.endsWith('/manifest')) {
          return http.Response(
              jsonEncode(<String, Object>{
                ...staged.toManifestBody(),
                'verification_state': 'client_verified',
                'lifecycle_state': 'client_v2_ready',
              }),
              200);
        }
        if (request.url.path.contains('/chunk/')) {
          chunkReads++;
          final index = int.parse(request.url.path.split('/').last);
          return http.Response(jsonEncode(staged.chunkBody(index)), 200);
        }
        throw StateError('Unexpected route');
      }),
    );
    await expectLater(
      client.downloadBoundedAvailableV2File(
        authToken: 'synthetic-session',
        fileId: staged.fileId,
        maxBytes: 32,
        accessGuard: () {},
      ),
      throwsFormatException,
    );
    expect(chunkReads, 0);
    final downloaded = await client.downloadBoundedAvailableV2File(
      authToken: 'synthetic-session',
      fileId: staged.fileId,
      maxBytes: 100,
      accessGuard: () {},
    );
    expect(downloaded.bytes, source);
    expect(chunkReads, staged.chunkCount);
  });
}
