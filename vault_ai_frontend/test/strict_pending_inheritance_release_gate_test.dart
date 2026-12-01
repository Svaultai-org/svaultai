import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/main.dart';
import 'package:vault_ai_frontend/services/zk_auth_service.dart';

void main() {
  test('private-only release exposes owner upgrade for old pending links', () {
    if (!kPrivateOnlyUnlockEnabled) return;
    expect(kSignedBeneficiaryClientEnabled, isTrue);
    expect(kEnableZkBeneficiaryProof, isTrue);
    expect(kEnableZkBeneficiaryV2Pairing, isTrue);
    expect(kEnableZkPendingBeneficiaryUpgrade, isTrue);
  });
}
