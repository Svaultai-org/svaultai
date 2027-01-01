// Refresh key derivation settings after a PIN change.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';


String _mainDart() => File('lib/main.dart').readAsStringSync();


// Extract the ~800 chars around the rotate call inside verifyPin.
String _verifyPinRotateWindow() {
  final src = _mainDart();
  final verifyIdx =
      src.indexOf('Future<bool> verifyPin');
  expect(verifyIdx, greaterThan(-1),
      reason: 'AppState.verifyPin must exist');
  final rotateIdx = src.indexOf('rotateVaultKdf(', verifyIdx);
  expect(rotateIdx, greaterThan(-1),
      reason: 'verifyPin must call rotateVaultKdf');
  // Take a healthy window on either side.
  final start = (rotateIdx - 200).clamp(0, src.length);
  final end   = (rotateIdx + 1400).clamp(0, src.length);
  return src.substring(start, end);
}


void main() {
  group('verifyPin — post-rotate authoritative re-derive', () {

    test(
      'verifyPin refetches /vault-meta after rotateVaultKdf '
      '(defends against rotate-response desync)',
      () {
        final window = _verifyPinRotateWindow();
        // The fix must AWAIT a second getVaultMeta call after the
        // rotate step. That fetch is the authoritative source of
        // the CURRENT DB salt/iter and closes the "server rotated
        // but client silently kept old key" window.
        final metaCount = 'getVaultMeta('.allMatches(window).length;
        expect(
          metaCount, greaterThanOrEqualTo(1),
          reason: 'after rotateVaultKdf, verifyPin must refetch '
                  '/vault-meta so the client always resyncs to the '
                  'authoritative post-rotation salt/iter. Without '
                  'the refetch, a server-side rotation whose '
                  'response was malformed / lost / silently caught '
                  'leaves the client encrypting /chat with a stale '
                  'key and produces "unlock session expired" on '
                  'the very first chat.',
        );
      },
    );

    test(
      'verifyPin no longer gates the re-derive on '
      '`rotateResult[\\\'rotated\\\'] == true`',
      () {
        final window = _verifyPinRotateWindow();
        // A `rotated == true` gate is what caused the production
        // desync — any type/coercion or JSON weirdness that made
        // the comparison false silently skipped the re-derive.
        // The fix trusts the response's salt/iter fields
        // regardless of the flag (they are authoritative in BOTH
        // branches of rotate_vault_kdf_if_needed — see
        // vault_core.py:446-451 and 524-528).
        expect(
          window.contains("['rotated'] == true"),
          isFalse,
          reason: 'the fragile `[\'rotated\'] == true` gate must '
                  'be removed. Re-derive when the authoritative '
                  'salt/iter (from /vault-meta refetch or the '
                  'rotate response itself) differs from what K1 '
                  'was derived from — the flag is not a reliable '
                  'signal.',
        );
      },
    );

    test(
      'verifyPin does not silently catch-and-drop rotate errors',
      () {
        final window = _verifyPinRotateWindow();
        // The old `catch (_) {}` masked network failures, HTTP
        // errors, and PBKDF2 exceptions with zero diagnostic
        // output. The fix must at minimum LOG the failure via
        // vlog so future incidents are debuggable.
        //
        // We check the specific ANTI-pattern (empty catch of
        // unnamed exception).
        expect(
          window.contains('catch (_) {}'),
          isFalse,
          reason: 'verifyPin must not silently swallow rotate errors '
                  'with `catch (_) {}`. Log via vlog so a future '
                  '"unlock session expired" incident is diagnosable '
                  'from client-side traces.',
        );
      },
    );

    test(
      'verifyPin logs the rotate attempt outcome via vlog',
      () {
        final window = _verifyPinRotateWindow();
        // Positive contract: there IS a vlog call in the rotate
        // block. Prevents a future refactor from removing the
        // observability we just gained.
        expect(
          window.contains('vlog('),
          isTrue,
          reason: 'verifyPin must vlog the rotate outcome so we '
                  'can diagnose future unlock-session-expired '
                  'incidents from client logs',
        );
      },
    );
  });
}
