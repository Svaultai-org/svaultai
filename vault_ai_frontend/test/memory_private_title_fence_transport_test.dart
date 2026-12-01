import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vault_ai_frontend/api_client.dart';
import 'package:vault_ai_frontend/services/memory_title_identity.dart';
import 'package:vault_ai_frontend/services/session_termination.dart'
    as sessions;
import 'package:vault_ai_frontend/services/zk_active_mvk.dart';

const _enabled = bool.fromEnvironment(
  'VAULTAI_ENABLE_MEMORY_TITLE_FENCE_ACTIVATION', defaultValue: false,
) && kEnableLegacyMemoryV2ActiveRead;
const _token = 'synthetic-memory-fence-session';
const _vaultId = 'synthetic-memory-fence-vault';

Map<String, Object> _status({bool enabled = false, int older = 0,
    String generation = '4'}) => {
  'enabled': enabled,
  'generation': generation,
  'active_older_count': older,
  'active_private_count': 0,
};

void main() {
  late SecretKey mvk;
  setUp(() {
    sessions.SessionTermination.instance.resetForTests();
    sessions.SessionTermination.instance.bindSession(_token);
    mvk = SecretKey(List<int>.filled(32, 17));
    ZkActiveMvk.set(
      mvk: mvk, vaultId: _vaultId, vaultHandle: 'synthetic-handle',
    );
    setApiClientDeviceId('synthetic-device');
  });
  tearDown(() {
    sessions.SessionTermination.instance.resetForTests();
    ZkActiveMvk.clear();
  });

  test('complete inventory activates with proof token and no PIN or titles',
      () async {
    final requests = <String>[];
    var activated = false;
    var proofs = 0;
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.invalid',
      httpClient: MockClient((request) async {
        requests.add('${request.method} ${request.url.path}');
        expect(request.body, isNot(contains('123456')));
        expect(request.body, isNot(contains('synthetic-memory-title')));
        switch (request.url.path) {
          case '/vault/memory/private-title-fence/status':
            return http.Response(jsonEncode(_status(enabled: activated)), 200);
          case '/vault/memory/legacy-copy/generation':
            return http.Response('{"generation":"4"}', 200);
          case '/vault/ciphertext/vault-ai-memory':
            return http.Response('[]', 200);
          case '/vault/memory/legacy-copy/list':
            return http.Response(jsonEncode({
              'copies': [], 'unavailable_count': 0,
              'next_after_memory_id': 0, 'has_more': false,
            }), 200);
          case '/vault/memory/private-title-fence/activate':
            expect(request.method, 'POST');
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            expect(body, {
              'expected_memory_generation': '4',
              'client_verified_complete_inventory': true,
              'zk_proof_token': 'opaque-proof-token',
            });
            activated = true;
            return http.Response(jsonEncode(_status(enabled: true)), 200);
          default:
            fail('Unexpected ${request.method} ${request.url}');
        }
      }),
    );
    final result = await client.activatePrivateMemoryTitleFence(
      authToken: _token,
      vaultId: _vaultId,
      mvk: mvk,
      freshZkProof: () async {
        proofs++;
        return 'opaque-proof-token';
      },
    );
    expect(result['enabled'], true);
    expect(proofs, 1);
    expect(requests, [
      'GET /vault/memory/private-title-fence/status',
      'GET /vault/memory/legacy-copy/generation',
      'GET /vault/ciphertext/vault-ai-memory',
      'GET /vault/memory/legacy-copy/list',
      'GET /vault/memory/legacy-copy/generation',
      'POST /vault/memory/private-title-fence/activate',
      'GET /vault/memory/private-title-fence/status',
    ]);
  }, skip: !_enabled);

  test('active older Memory aborts before proof or mutation', () async {
    var requests = 0;
    var proofs = 0;
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.invalid',
      httpClient: MockClient((request) async {
        requests++;
        expect(request.url.path, '/vault/memory/private-title-fence/status');
        return http.Response(jsonEncode(_status(older: 1)), 200);
      }),
    );
    await expectLater(
      client.activatePrivateMemoryTitleFence(
        authToken: _token,
        vaultId: _vaultId,
        mvk: mvk,
        freshZkProof: () async { proofs++; return 'opaque-proof-token'; },
      ),
      throwsA(isA<MemoryPrivateTitleFenceNotReadyException>()),
    );
    expect(requests, 1);
    expect(proofs, 0);
  }, skip: !_enabled);

  test('changed inventory aborts before proof or mutation', () async {
    var proofs = 0;
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.invalid',
      httpClient: MockClient((request) async {
        if (request.url.path == '/vault/memory/private-title-fence/status') {
          return http.Response(jsonEncode(_status()), 200);
        }
        if (request.url.path == '/vault/memory/legacy-copy/generation') {
          return http.Response('{"generation":"5"}', 200);
        }
        if (request.url.path == '/vault/ciphertext/vault-ai-memory') {
          return http.Response('[]', 200);
        }
        if (request.url.path == '/vault/memory/legacy-copy/list') {
          return http.Response(jsonEncode({
            'copies': [], 'unavailable_count': 0,
            'next_after_memory_id': 0, 'has_more': false,
          }), 200);
        }
        fail('Mutation attempted after generation changed');
      }),
    );
    await expectLater(
      client.activatePrivateMemoryTitleFence(
        authToken: _token,
        vaultId: _vaultId,
        mvk: mvk,
        freshZkProof: () async { proofs++; return 'opaque-proof-token'; },
      ),
      throwsA(isA<MemoryInventoryIncompleteException>()),
    );
    expect(proofs, 0);
  }, skip: !_enabled);
}
