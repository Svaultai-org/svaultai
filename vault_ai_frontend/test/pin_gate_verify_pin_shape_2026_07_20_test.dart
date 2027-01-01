import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _lib(String path) => File('lib/$path').readAsStringSync();

void main() {
  test('authLogin derives a lookup and refuses legacy PINs in private mode', () {
    final src = _lib('api_client.dart');
    final idx = src.indexOf('Future<Map<String, dynamic>> authLogin(');
    expect(idx, greaterThan(-1));
    final body = src.substring(idx, src.indexOf('    _vlog(', idx));
    expect(body, contains('vault_handle.deriveUsernameLookupV1(vaultName)'));
    expect(body, isNot(contains("'vault_name'")));
    expect(body, contains('if (kPrivateOnlyTransportRejectPin) {\n      throw StateError'));
  });

  group('PinGatePage handles verifyPin false without crash or loop', () {
    // If the backend rejects the PIN (wrong PIN case, or the pre-fix
    // case-mismatch case), verifyPin returns false and PinGatePage
    // must stay on /pin with a "try again" message. It must NOT
    // navigate anywhere. The production PIN loop symptom was exactly
    // this branch firing (verifyPin returning false for a CORRECT
    // PIN because of the backend lookup bug) — the backend fix
    // resolves the false-return-for-correct-PIN case; this test
    // makes sure the false-return path itself stays quietly on /pin
    // and doesn't accidentally start doing something more disruptive.
    test('PinGatePage._submit shows error and stays on /pin on false', () {
      final src = _lib('main.dart');
      final classIdx = src.indexOf('class _PinGatePageState');
      expect(classIdx, greaterThan(-1));
      final classBlock =
          src.substring(classIdx, (classIdx + 20000).clamp(0, src.length));

      // The submit method calls verifyPin and inspects the boolean.
      final verifyPinIdx = classBlock.indexOf('await app.verifyPin(');
      expect(verifyPinIdx, greaterThan(-1),
          reason: 'PinGate._submit must call app.verifyPin');

      // The immediately-following block must handle !ok by setting
      // an error message and returning — NOT by navigating to a
      // different route.
      final tail = classBlock.substring(verifyPinIdx);
      final ifNotOkIdx = tail.indexOf('if (!ok)');
      expect(ifNotOkIdx, greaterThan(-1),
          reason: 'PinGate._submit must guard on !ok from verifyPin');

      // Extract the `if (!ok) { ... }` body.
      final ifBodyStart = tail.indexOf('{', ifNotOkIdx);
      final ifBodyEnd = tail.indexOf('}', ifBodyStart);
      expect(ifBodyStart, greaterThan(-1));
      expect(ifBodyEnd, greaterThan(-1));
      final ifBody = tail.substring(ifBodyStart, ifBodyEnd + 1);
      expect(
        ifBody.contains('err = '),
        isTrue,
        reason: '!ok branch must set the error message so the user '
                'can see the failure and retry',
      );
      // The !ok branch must NOT call Navigator to push away from
      // /pin. If it did, a wrong PIN would boot the user somewhere,
      // and the PIN-loop symptom would surface as a nav-loop.
      expect(
        ifBody.contains('Navigator.'),
        isFalse,
        reason: '!ok branch must NOT push a route — stay on /pin and '
                'let the user retry. Navigation belongs to the ok=true '
                'branch only',
      );
      expect(
        ifBody.contains('clearSession'),
        isFalse,
        reason: '!ok branch must NOT clear the session — a wrong PIN '
                'attempt is not grounds for dumping the session',
      );
    });

    test('PinGatePage._submit routes exceptions through handleApiException', () {
      // Any thrown exception (device_not_trusted / device_revoked /
      // AuthExpired / SessionTerminated / ...) is a distinct path
      // from verifyPin returning false. It must go through the
      // AppState error router so route + session state stay
      // consistent across the app.
      final src = _lib('main.dart');
      final classIdx = src.indexOf('class _PinGatePageState');
      final classBlock =
          src.substring(classIdx, (classIdx + 20000).clamp(0, src.length));
      final catchIdx = classBlock.indexOf('} catch (e) {');
      expect(catchIdx, greaterThan(-1),
          reason: 'PinGate._submit must catch exceptions from verifyPin');
      final catchTail = classBlock.substring(catchIdx);
      final endOfCatch = catchTail.indexOf('} finally {');
      expect(endOfCatch, greaterThan(-1));
      final catchBody = catchTail.substring(0, endOfCatch);
      expect(
        catchBody.contains('app.handleApiException(e)'),
        isTrue,
        reason: 'PinGate._submit exception handler must delegate to '
                'AppState.handleApiException so DeviceNotTrusted / '
                'SessionTerminated / AuthExpired etc. route through '
                'the app-wide error path (not a per-page duplicate)',
      );
    });
  });

  group('verifyPin still uses the legacy /auth/login endpoint', () {
    // The fix is on the /auth/login backend endpoint. If a future
    // refactor moves verifyPin to a different endpoint (e.g. the ZK
    // path) without also matching the case-preservation contract,
    // this test flags it so the fix boundary stays visible.
    test('AppState.verifyPin calls client.authLogin', () {
      final src = _lib('main.dart');
      final verifyIdx = src.indexOf('Future<bool> verifyPin');
      expect(verifyIdx, greaterThan(-1),
          reason: 'AppState.verifyPin must exist');
      final window =
          src.substring(verifyIdx, (verifyIdx + 4000).clamp(0, src.length));
      expect(
        window.contains('client.authLogin('),
        isTrue,
        reason: 'verifyPin must call client.authLogin — the fix in '
                'auth_routes.py landed on that endpoint\'s DB lookup. '
                'If verifyPin is retargeted to a different endpoint, '
                'validate the new endpoint also preserves vault_name '
                'case-precedence semantics.',
      );
    });
  });
}
