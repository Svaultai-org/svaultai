import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vault_ai_frontend/api_client.dart';
import 'package:vault_ai_frontend/services/session_termination.dart' as st;
import 'package:vault_ai_frontend/services/zk_active_mvk.dart';

void main() {
  const token = 'synthetic-memory-delete-session';
  setUp(() {
    st.SessionTermination.instance.resetForTests();
    st.SessionTermination.instance.bindSession(token);
    ZkActiveMvk.set(
      mvk: SecretKey(List<int>.filled(32, 11)),
      vaultId: 'synthetic-memory-delete-vault',
      vaultHandle: 'synthetic-memory-delete-handle',
    );
  });
  tearDown(() {
    ZkActiveMvk.clear();
    st.SessionTermination.instance.resetForTests();
  });

  test('native Memory delete sends an empty body with no PIN', () async {
    final requests = <http.Request>[];
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.invalid',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(jsonEncode({
          'status': 'deleted',
          'memory_id': 'synthetic-memory-1',
        }), 200);
      }),
    );
    await client.deleteZkMemory(
      authToken: token,
      memoryId: 'synthetic-memory-1',
    );
    expect(requests, hasLength(1));
    expect(requests.single.method, 'DELETE');
    expect(requests.single.url.path,
        '/vault/ciphertext/vault-ai-memory/synthetic-memory-1');
    expect(requests.single.body, isEmpty);
    expect(requests.single.url.toString(), isNot(contains('pin')));
  });

  test('missing private key blocks native Memory delete before network',
      () async {
    var sent = false;
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.invalid',
      httpClient: MockClient((_) async {
        sent = true;
        return http.Response('{}', 200);
      }),
    );
    ZkActiveMvk.clear();
    await expectLater(
      client.deleteZkMemory(authToken: token, memoryId: 'synthetic-memory-1'),
      throwsStateError,
    );
    expect(sent, isFalse);
  });

  test('key change during response cannot report deletion success', () async {
    var sent = false;
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.invalid',
      httpClient: MockClient((_) async {
        sent = true;
        ZkActiveMvk.set(
          mvk: SecretKey(List<int>.filled(32, 22)),
          vaultId: 'synthetic-other-vault',
          vaultHandle: 'synthetic-other-handle',
        );
        return http.Response('{}', 200);
      }),
    );
    await expectLater(
      client.deleteZkMemory(authToken: token, memoryId: 'synthetic-memory-1'),
      throwsStateError,
    );
    expect(sent, isTrue);
  });

  test('same key rebound to another vault cannot report deletion success',
      () async {
    final originalKey = ZkActiveMvk.current()!;
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.invalid',
      httpClient: MockClient((_) async {
        ZkActiveMvk.set(
          mvk: originalKey,
          vaultId: 'synthetic-other-vault',
          vaultHandle: 'synthetic-other-handle',
        );
        return http.Response('{}', 200);
      }),
    );
    await expectLater(
      client.deleteZkMemory(authToken: token, memoryId: 'synthetic-memory-1'),
      throwsStateError,
    );
  });
}
