import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/main.dart'
    show
        kPrivateOnlyUnlockEnabled,
        kZkPrivateOnlyClientReady,
        requirePrivateOnlyClientReadiness;
import 'package:vault_ai_frontend/services/zk_auth_service.dart'
    show kSignedPrivateChatClientEnabled, kSignedPrivateChatLocalReadersReady;

void main() {
  test('private-only build refuses incomplete signed private chat', () {
    if (!kPrivateOnlyUnlockEnabled) {
      expect(requirePrivateOnlyClientReadiness, returnsNormally);
      return;
    }

    if (!kSignedPrivateChatClientEnabled ||
        !kSignedPrivateChatLocalReadersReady) {
      expect(kZkPrivateOnlyClientReady, isFalse);
      expect(
        requirePrivateOnlyClientReadiness,
        throwsA(isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('signed private chat with complete local readers'),
        )),
      );
    }
  });
}
