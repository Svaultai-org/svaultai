// Final, owner-initiated retirement after local exact readback of every
// older item and file in the current inventory. The server independently
// checks all legacy source tables under locks before clearing the verifier.

import 'legacy_content_migration_stager.dart';
import 'legacy_content_retirement_coordinator.dart';
import 'zk_proof_token_guard.dart';

typedef PostPinVerifierRetirement =
    Future<Map<String, dynamic>> Function(Map<String, dynamic> body);

bool localPinVerifierRetirementReady(
  LegacyStageResult staged,
  LegacyRetirementResult retired,
) =>
    staged.itemsDeferredForSize == 0 &&
    staged.itemsDeferredForUnreadableSource == 0 &&
    staged.filesDeferredForSize == 0 &&
    staged.filesDeferredForUnreadableSource == 0 &&
    staged.filesDeferredForExtraLegacyData == 0 &&
    retired.receiptsExpired == 0 &&
    retired.itemsRetired == staged.itemsVerified &&
    retired.filesRetired == staged.filesVerified;

class PinVerifierRetirement {
  const PinVerifierRetirement({
    this.enabled = false,
    required this.accessIsCurrent,
    required this.freshProof,
    required this.post,
  });

  final bool enabled;
  final bool Function() accessIsCurrent;
  final Future<String> Function() freshProof;
  final PostPinVerifierRetirement post;

  /// This is an irreversible server change. No request is sent for a partial
  /// pass; the backend still rejects any legacy ciphertext missed by the
  /// client's inventory or pending in other feature families.
  Future<bool> complete({
    required LegacyStageResult staged,
    required LegacyRetirementResult retired,
    required bool ownerInitiated,
  }) async {
    if (!enabled || !ownerInitiated || !accessIsCurrent()) {
      throw StateError('PIN verifier retirement is unavailable');
    }
    if (!localPinVerifierRetirementReady(staged, retired)) {
      throw StateError('Older content still needs a verified upgrade');
    }
    final proof = rejectPinShapedZkProof(await freshProof());
    if (!accessIsCurrent()) throw StateError('Vault session changed');
    if (proof.isEmpty || proof.length > 128) {
      throw StateError('Fresh vault verification is unavailable');
    }
    final reply = await post(<String, dynamic>{
      'zk_proof_token': proof,
      'client_verified_exact_readback': true,
    });
    if (!accessIsCurrent()) throw StateError('Vault session changed');
    if (reply['retired'] != true || reply['already_retired'] is! bool) {
      throw const FormatException('Invalid PIN verifier retirement response');
    }
    return reply['already_retired'] as bool;
  }
}
