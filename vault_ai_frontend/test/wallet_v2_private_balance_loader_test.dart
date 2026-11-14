import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/api_client.dart';
import 'package:vault_ai_frontend/services/asset_live_store.dart';
import 'package:vault_ai_frontend/services/crypto_wallet_dashboard_reason.dart';
import 'package:vault_ai_frontend/services/wallet_v2_active_client.dart';
import 'package:vault_ai_frontend/services/wallet_v2_migration.dart';
import 'package:vault_ai_frontend/ui/crypto_wallet_engine_asset_detail_page.dart';
import 'package:vault_ai_frontend/ui/crypto_wallet_engine_send_panel.dart';

const _address = '0x1234567890123456789012345678901234567890';
const _slot = WalletV2AccountSlot('evm', 'ethereum_mainnet', 'ETH');

class _PrivateWallet extends WalletV2ActiveClient {
  _PrivateWallet({this.exists = true, this.backupValid = true})
      : super(
          codec: WalletV2EnvelopeCodec(SecretKey(List<int>.filled(32, 1))),
          post: (_, __) async => throw StateError('No wallet writes'),
          get: (_) async => throw StateError('No direct wallet reads'),
          accessIsCurrent: () => true,
        );

  final bool exists;
  final bool backupValid;
  int secretReads = 0;

  @override
  Future<WalletV2Identity?> findVerified(WalletV2AccountSlot slot) async =>
      exists
          ? WalletV2Identity(
              recordId: 'synthetic-record',
              chain: slot.chain,
              network: slot.network,
              asset: slot.asset,
              publicAddress: _address,
              label: 'Synthetic',
            )
          : null;

  @override
  Future<String> readSigningSecret(WalletV2Identity identity) async {
    secretReads++;
    if (!backupValid) throw const FormatException('Invalid backup');
    return 'synthetic-secret';
  }
}

class _BalanceApi extends VaultAIClient {
  _BalanceApi() : super(baseUrl: 'http://test.invalid');

  int receiveCalls = 0;
  int balanceCalls = 0;
  String? requestedAddress;
  Map<String, dynamic> balanceOverride = const {};
  Map<String, dynamic> receiveResponse = const {'wallet_engine': 'no_account'};

  @override
  Future<Map<String, dynamic>> getCryptoWalletReceiveNetwork({
    required String network,
    required String asset,
    required String authToken,
  }) async {
    receiveCalls++;
    return receiveResponse;
  }

  @override
  Future<Map<String, dynamic>> getCryptoWalletBalanceNetwork({
    required String network,
    required String asset,
    required String authToken,
    required String address,
  }) async {
    balanceCalls++;
    requestedAddress = address;
    return <String, dynamic>{
      'asset': asset,
      'network': 'Ethereum Mainnet',
      'networkId': network,
      'chainId': 1,
      'publicAddress': address,
      'balanceStatus': 'available',
      'availableAmount': '2.5',
      'unit': asset == 'ETH' ? 'ETH' : 'USDT',
      if (asset == 'ETH')
        'spendableBalanceWei': '2500000000000000000',
      if (asset != 'ETH') 'spendableBalanceBaseUnits': '2500000',
      ...balanceOverride,
    };
  }
}

Future<DashboardAssetLiveState> _load(
  _BalanceApi api,
  _PrivateWallet wallet,
) =>
    loadAssetWalletState(
      apiClient: api,
      authToken: 'synthetic-session',
      network: 'ethereum_mainnet',
      asset: 'ETH',
      privateWallet: wallet,
      privateWalletSlot: _slot,
    );

void main() {
  testWidgets('private token detail gets fresh token and gas balances',
      (tester) async {
    final api = _BalanceApi();
    await tester.pumpWidget(MaterialApp(
      home: CryptoWalletEngineAssetDetailPage(
        asset: 'USDT_ERC20',
        network: 'ethereum_mainnet',
        authToken: 'synthetic-session',
        apiClient: api,
        walletV2: _PrivateWallet(),
        walletV2SendEnabled: true,
        verifyPin: (_) async => true,
      ),
    ));
    await tester.pumpAndSettle();
    final send = find.byKey(
      const Key('crypto_wallet_engine_asset_detail_send_btn'),
    );
    await tester.ensureVisible(send);
    await tester.tap(send);
    await tester.pumpAndSettle();
    final panel = tester.widget<CryptoWalletEngineSendPanel>(
      find.byType(CryptoWalletEngineSendPanel),
    );
    expect(panel.fromAddress, _address);
    expect(await panel.fetchAvailableBalanceWei!(), BigInt.from(2500000));
    expect(await panel.fetchEthBalanceWei!(),
        BigInt.parse('2500000000000000000'));
    api.balanceOverride = {'networkId': 'ethereum_sepolia'};
    expect(await panel.fetchAvailableBalanceWei!(), isNull);
    expect(await panel.fetchEthBalanceWei!(), isNull);
    expect(api.receiveCalls, 0);
  });

  testWidgets('private asset detail shows and sends from V2-only account',
      (tester) async {
    AssetLiveStore.instance.clear();
    addTearDown(AssetLiveStore.instance.clear);
    final api = _BalanceApi();
    final wallet = _PrivateWallet();
    await tester.pumpWidget(MaterialApp(
      home: CryptoWalletEngineAssetDetailPage(
        asset: 'ETH',
        network: 'ethereum_mainnet',
        authToken: 'synthetic-session',
        apiClient: api,
        walletV2: wallet,
        walletV2SendEnabled: true,
        verifyPin: (_) async => true,
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text(_address), findsOneWidget);
    expect(api.requestedAddress, _address);
    expect(api.receiveCalls, 0);
    expect(AssetLiveStore.instance.getState('ETH'), isNull);
    final send = find.byKey(
      const Key('crypto_wallet_engine_asset_detail_send_btn'),
    );
    await tester.ensureVisible(send);
    await tester.tap(send);
    await tester.pumpAndSettle();
    final panel = tester.widget<CryptoWalletEngineSendPanel>(
      find.byType(CryptoWalletEngineSendPanel),
    );
    expect(panel.fromAddress, _address);
    expect(api.receiveCalls, 0);
    expect(await panel.fetchAvailableBalanceWei!(),
        BigInt.parse('2500000000000000000'));
    api.balanceOverride = {'spendableBalanceWei': '1000000000000000000'};
    expect(await panel.fetchAvailableBalanceWei!(),
        BigInt.parse('1000000000000000000'));
    api.balanceOverride = {
      'publicAddress': '0x0000000000000000000000000000000000000000',
    };
    expect(await panel.fetchAvailableBalanceWei!(), isNull);
  });

  test('V2-only wallet balance uses exact locally opened address', () async {
    final api = _BalanceApi();
    final wallet = _PrivateWallet();
    final result = await _load(api, wallet);
    expect(result.kind, DashboardAssetLiveStateKind.available);
    expect(result.publicAddress, _address);
    expect(result.balanceAmount, '2.5');
    expect(api.requestedAddress, _address);
    expect(api.receiveCalls, 0);
    expect(wallet.secretReads, 1);
  });

  test('missing V2 and older records shows no wallet without a balance', () async {
    final api = _BalanceApi();
    final result = await _load(api, _PrivateWallet(exists: false));
    expect(result.kind, DashboardAssetLiveStateKind.noWallet);
    expect(api.receiveCalls, 1);
    expect(api.balanceCalls, 0);
  });

  test('older wallet metadata is hidden until its private copy exists',
      () async {
    final api = _BalanceApi()
      ..receiveResponse = const {
        'wallet_engine': 'receive_ready',
        'publicAddress': _address,
      };
    final result = await _load(api, _PrivateWallet(exists: false));
    expect(result.kind, DashboardAssetLiveStateKind.reason);
    expect(result.backendReason, 'private_wallet_requires_upgrade');
    expect(result.publicAddress, _address);
    expect(api.receiveCalls, 1);
    expect(api.balanceCalls, 0);
  });

  test('unopenable private backup does not show or query its address', () async {
    final api = _BalanceApi();
    final result = await _load(api, _PrivateWallet(backupValid: false));
    expect(result.kind, DashboardAssetLiveStateKind.reason);
    expect(result.publicAddress, isNull);
    expect(api.receiveCalls, 0);
    expect(api.balanceCalls, 0);
  });

  for (final invalid in <Map<String, dynamic>>[
    {'publicAddress': '0x0000000000000000000000000000000000000000'},
    {'networkId': 'ethereum_sepolia'},
    {'asset': 'USDT_ERC20'},
  ]) {
    test('mismatched live balance cannot be displayed: $invalid', () async {
      final api = _BalanceApi()..balanceOverride = invalid;
      final result = await _load(api, _PrivateWallet());
      expect(result.kind, DashboardAssetLiveStateKind.reason);
      expect(result.balanceAmount, isNull);
      expect(api.receiveCalls, 0);
    });
  }
}
