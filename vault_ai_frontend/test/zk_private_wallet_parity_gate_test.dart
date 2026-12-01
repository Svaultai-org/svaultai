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

  test('backup source cannot retire before owner cutover is validated', () {
    expect(app.kWalletBackupV2UiReaderWired, isFalse);
    expect(app.kEnableSensitiveWalletBackupItemRetire, isFalse);
    expect(app.kPrivateWalletFeatureParityReady, isFalse);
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
