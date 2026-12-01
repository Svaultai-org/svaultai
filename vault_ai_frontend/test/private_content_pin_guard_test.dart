import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vault_ai_frontend/api_client.dart';
import 'package:vault_ai_frontend/services/private_content_pin_guard.dart';
import 'package:vault_ai_frontend/services/zk_active_mvk.dart';

void main() {
  const syntheticPin = 'synthetic-test-pin';

  setUp(() {
    ZkActiveMvk.clear();
    setApiClientDeviceId('synthetic-private-guard-device');
  });
  tearDown(() {
    ZkActiveMvk.clear();
    setApiClientDeviceId('');
  });

  test('private ZK unlock never dispatches deep start, poll or related search',
      () async {
    ZkActiveMvk.set(
      mvk: SecretKey(List<int>.filled(32, 11)),
      vaultId: 'synthetic-vault-id',
      vaultHandle: 'synthetic-zk-handle',
    );
    final requests = <http.Request>[];
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.example',
      httpClient: MockClient((request) async {
        requests.add(request);
        fail('A private content route reached the network');
      }),
    );

    await expectLater(
      client.startDeepAnswer(
        pin: syntheticPin,
        authToken: 'synthetic-session',
      ),
      throwsA(isA<PrivateContentSearchUnavailable>()),
    );
    await expectLater(
      client.pollDeepAnswerJob(
        pin: syntheticPin,
        authToken: 'synthetic-session',
        jobId: 'synthetic-job',
      ),
      throwsA(isA<PrivateContentSearchUnavailable>()),
    );
    await expectLater(
      client.fetchRelatedFiles(
        fileId: 'synthetic-file',
        pin: syntheticPin,
        authToken: 'synthetic-session',
      ),
      throwsA(isA<PrivateContentSearchUnavailable>()),
    );
    expect(requests, isEmpty);
    expect(blocksZkLegacyContentRoute(vaultHandle: 'synthetic-zk-handle'), true);
    // A key-loss race must still be blocked when the authenticated UI says
    // this session belongs to a ZK vault.
    ZkActiveMvk.clear();
    await expectLater(
      client.startDeepAnswer(
        pin: syntheticPin,
        authToken: 'synthetic-session',
        vaultHandle: 'synthetic-zk-handle',
      ),
      throwsA(isA<PrivateContentSearchUnavailable>()),
    );
    expect(requests, isEmpty);
  }, skip: !kGuardZkPrivateContentPinRoutes);

  test('old deep and related routes never send a PIN even without a key',
      () async {
    final requests = <http.Request>[];
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.example',
      httpClient: MockClient((request) async {
        requests.add(request);
        fail('Retired PIN route reached the network');
      }),
    );

    await expectLater(
      client.startDeepAnswer(
        pin: syntheticPin,
        authToken: 'synthetic-session',
      ),
      throwsA(isA<PrivateContentSearchUnavailable>()),
    );
    await expectLater(
      client.pollDeepAnswerJob(
        pin: syntheticPin,
        authToken: 'synthetic-session',
        jobId: 'synthetic-job',
      ),
      throwsA(isA<PrivateContentSearchUnavailable>()),
    );
    await expectLater(
      client.fetchRelatedFiles(
        fileId: 'synthetic-file',
        pin: syntheticPin,
        authToken: 'synthetic-session',
      ),
      throwsA(isA<PrivateContentSearchUnavailable>()),
    );
    expect(requests, isEmpty);
    expect(blocksZkLegacyContentRoute(), false);
  });

  test('guard is dormant in ordinary builds', () {
    ZkActiveMvk.set(
      mvk: SecretKey(List<int>.filled(32, 11)),
      vaultId: 'synthetic-vault-id',
      vaultHandle: 'synthetic-zk-handle',
    );
    expect(blocksZkLegacyContentRoute(), false);
  }, skip: kGuardZkPrivateContentPinRoutes);
}
