import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/main.dart' as app;

void main() {
  test('strict release exposes owner-opened older Memory', () {
    if (!app.kPrivateOnlyUnlockEnabled) return;
    expect(app.kPrivateMemoryFeatureParityReady, isTrue);
    expect(app.kEnableLegacyMemoryV2OnDemandAccess, isTrue);
    expect(app.kZkPrivateOnlyClientReady, isTrue);
  });
}
