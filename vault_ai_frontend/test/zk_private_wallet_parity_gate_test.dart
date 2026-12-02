import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/main.dart' as app;

void main() {
  test('wallet parity matches the declared release profile', () {
    const expectReady = bool.fromEnvironment(
      'EXPECT_WALLET_PARITY_READY',
      defaultValue: false,
    );
    expect(app.kPrivateWalletFeatureParityReady, expectReady);
  });

  test('backup reader is wired and retirement follows the release profile', () {
    const retirementRequested = bool.fromEnvironment(
      'VAULTAI_ENABLE_SENSITIVE_WALLET_BACKUP_ITEM_RETIRE',
      defaultValue: false,
    );
    expect(app.kWalletBackupV2UiReaderWired, isTrue);
    expect(app.kEnableSensitiveWalletBackupItemRetire, retirementRequested);
  });

  test('strict access parity does not require destructive retirement', () {
    if (!app.kPrivateWalletFeatureParityReady) return;
    expect(app.kEnableWalletV2UiRetirement, isFalse);
    expect(app.kEnableSensitiveWalletBackupItemRetire, isFalse);
    expect(app.kEnablePrivateLegacyRetireOnDemand, isFalse);
  });

  test('strict PIN-free release refuses incomplete wallet access', () async {
    expect(app.kZkPrivateOnlyClientReady, isTrue);
    expect(app.kPrivateWalletFeatureParityReady, isFalse);
    await expectLater(
      app.main(),
      throwsA(isA<StateError>().having(
        (error) => error.message,
        'message',
        contains('PIN-free wallet access'),
      )),
    );
  }, skip: !app.kPrivateOnlyUnlockEnabled ||
      !app.kZkPrivateOnlyClientReady ||
      app.kPrivateWalletFeatureParityReady);
}
