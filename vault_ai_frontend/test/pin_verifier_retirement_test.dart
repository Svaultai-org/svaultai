import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/services/legacy_content_migration_stager.dart';
import 'package:vault_ai_frontend/services/legacy_content_retirement_coordinator.dart';
import 'package:vault_ai_frontend/services/pin_verifier_retirement.dart';

const _completeStage = LegacyStageResult(itemsVerified: 2, filesVerified: 1);
const _completeRetirement = LegacyRetirementResult(
  itemsRetired: 2,
  filesRetired: 1,
  receiptsExpired: 0,
);

void main() {
  test(
    'partial upgrade, expired receipt and mismatched count never request',
    () async {
      var proofs = 0;
      var posts = 0;
      final coordinator = PinVerifierRetirement(
        enabled: true,
        accessIsCurrent: () => true,
        freshProof: () async {
          proofs++;
          return 'opaque-proof';
        },
        post: (_) async {
          posts++;
          return {'retired': true, 'already_retired': false};
        },
      );
      final incomplete = [
        const LegacyStageResult(
          itemsVerified: 2,
          filesVerified: 1,
          itemsDeferredForSize: 1,
        ),
        const LegacyStageResult(
          itemsVerified: 2,
          filesVerified: 1,
          itemsDeferredForUnreadableSource: 1,
        ),
        const LegacyStageResult(
          itemsVerified: 2,
          filesVerified: 1,
          filesDeferredForUnreadableSource: 1,
        ),
        const LegacyStageResult(
          itemsVerified: 2,
          filesVerified: 1,
          filesDeferredForExtraLegacyData: 1,
        ),
        const LegacyStageResult(
          itemsVerified: 2,
          filesVerified: 1,
          filesDeferredForSize: 1,
        ),
      ];
      for (final stage in incomplete) {
        expect(
          localPinVerifierRetirementReady(stage, _completeRetirement),
          isFalse,
        );
        await expectLater(
          coordinator.complete(
            staged: stage,
            retired: _completeRetirement,
            ownerInitiated: true,
          ),
          throwsStateError,
        );
      }
      for (final retired in [
        const LegacyRetirementResult(
          itemsRetired: 1,
          filesRetired: 1,
          receiptsExpired: 0,
        ),
        const LegacyRetirementResult(
          itemsRetired: 2,
          filesRetired: 0,
          receiptsExpired: 0,
        ),
        const LegacyRetirementResult(
          itemsRetired: 2,
          filesRetired: 1,
          receiptsExpired: 1,
        ),
      ]) {
        await expectLater(
          coordinator.complete(
            staged: _completeStage,
            retired: retired,
            ownerInitiated: true,
          ),
          throwsStateError,
        );
      }
      expect(proofs, 0);
      expect(posts, 0);
    },
  );

  test('default-off and absent owner action preserve verifier', () async {
    var posts = 0;
    final coordinator = PinVerifierRetirement(
      accessIsCurrent: () => true,
      freshProof: () async => 'opaque-proof',
      post: (_) async {
        posts++;
        return {'retired': true, 'already_retired': false};
      },
    );
    await expectLater(
      coordinator.complete(
        staged: _completeStage,
        retired: _completeRetirement,
        ownerInitiated: true,
      ),
      throwsStateError,
    );
    final enabled = PinVerifierRetirement(
      enabled: true,
      accessIsCurrent: () => true,
      freshProof: coordinator.freshProof,
      post: coordinator.post,
    );
    await expectLater(
      enabled.complete(
        staged: _completeStage,
        retired: _completeRetirement,
        ownerInitiated: false,
      ),
      throwsStateError,
    );
    expect(posts, 0);
  });

  test(
    'complete upgrade sends only a fresh proof and readback assertion',
    () async {
      Map<String, dynamic>? sent;
      final coordinator = PinVerifierRetirement(
        enabled: true,
        accessIsCurrent: () => true,
        freshProof: () async => 'opaque-one-use-proof',
        post: (body) async {
          sent = body;
          return {'retired': true, 'already_retired': false};
        },
      );
      expect(
        await coordinator.complete(
          staged: _completeStage,
          retired: _completeRetirement,
          ownerInitiated: true,
        ),
        isFalse,
      );
      expect(sent!.keys.toSet(), {
        'zk_proof_token',
        'client_verified_exact_readback',
      });
      expect(sent!['client_verified_exact_readback'], isTrue);
      expect(jsonEncode(sent), isNot(contains('pin')));
      // The one allowed field name says "proof", never a raw PIN or verifier.
      expect(sent, isNot(containsPair('pin', anything)));
      expect(sent, isNot(containsPair('pin_verifier', anything)));
    },
  );

  test('server refusal preserves retry path; no success is inferred', () async {
    var attempts = 0;
    final coordinator = PinVerifierRetirement(
      enabled: true,
      accessIsCurrent: () => true,
      freshProof: () async => 'fresh-opaque-proof',
      post: (_) async {
        attempts++;
        if (attempts == 1) {
          throw StateError('verifier_retirement_not_ready');
        }
        return {'retired': true, 'already_retired': true};
      },
    );
    await expectLater(
      coordinator.complete(
        staged: _completeStage,
        retired: _completeRetirement,
        ownerInitiated: true,
      ),
      throwsStateError,
    );
    expect(
      await coordinator.complete(
        staged: _completeStage,
        retired: _completeRetirement,
        ownerInitiated: true,
      ),
      isTrue,
    );
    expect(attempts, 2);
  });

  test(
    'PIN-shaped proof and changed session stop before server request',
    () async {
      var posts = 0;
      final unsafe = PinVerifierRetirement(
        enabled: true,
        accessIsCurrent: () => true,
        freshProof: () async => '123456',
        post: (_) async {
          posts++;
          return {'retired': true, 'already_retired': false};
        },
      );
      await expectLater(
        unsafe.complete(
          staged: _completeStage,
          retired: _completeRetirement,
          ownerInitiated: true,
        ),
        throwsArgumentError,
      );
      var current = true;
      final changed = PinVerifierRetirement(
        enabled: true,
        accessIsCurrent: () => current,
        freshProof: () async {
          current = false;
          return 'opaque-proof';
        },
        post: unsafe.post,
      );
      await expectLater(
        changed.complete(
          staged: _completeStage,
          retired: _completeRetirement,
          ownerInitiated: true,
        ),
        throwsStateError,
      );
      expect(posts, 0);
    },
  );
}
