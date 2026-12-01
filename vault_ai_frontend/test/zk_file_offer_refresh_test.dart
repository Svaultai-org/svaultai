import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vault_ai_frontend/main.dart';
import 'package:vault_ai_frontend/services/native_secure_store.dart';
import 'package:vault_ai_frontend/services/session_termination.dart' as st;
import 'package:vault_ai_frontend/services/zk_active_mvk.dart';
import 'package:vault_ai_frontend/services/zk_active_sk_vault.dart';
import 'package:vault_ai_frontend/services/zk_file_offer_refresh.dart';
import 'package:vault_ai_frontend/services/zk_pin_free_file_session.dart';
import 'package:vault_ai_frontend/services/zk_pin_free_item_read_session.dart';

String _token(int bits, {int idByte = 17}) {
  final id = List<int>.filled(16, idByte);
  final wire = bits <= 255
      ? <int>[3, bits, ...id, ...List<int>.filled(32, 9)]
      : <int>[4, bits >> 8, bits & 255, ...id, ...List<int>.filled(32, 9)];
  return base64Url.encode(wire).replaceAll('=', '');
}

Map<String, dynamic> _reply(String token, {bool privateChat = false}) => {
      'session_token': token,
      'pin_free_read_offers_signed': true,
      'pin_free_legacy_item_read': true,
      'pin_free_legacy_file_list': true,
      'pin_free_legacy_file_download': true,
      'pin_free_private_chat_signed': privateChat,
    };

void _installSyntheticUnlockedVault(AppState app, SecretKey mvk) {
  ZkActiveMvk.set(
    mvk: mvk, vaultId: 'synthetic-vault', vaultHandle: 'opaque-handle',
  );
  ZkActiveSkVault.set(
    skVault: SecretKey(List<int>.filled(32, 44)),
    vaultId: 'synthetic-vault',
  );
  app.unlocked = true;
  expect(app.unlocked, isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    NativeSecureStore.useSharedPreferencesForTesting = true;
    st.SessionTermination.instance.resetForTests();
    ZkPinFreeItemReadSession.instance.clear();
    ZkPinFreeFileSession.instance.clear();
    ZkActiveMvk.clear();
    ZkActiveSkVault.clear();
  });
  tearDown(() {
    NativeSecureStore.useSharedPreferencesForTesting = false;
    ZkPinFreeItemReadSession.instance.clear();
    ZkPinFreeFileSession.instance.clear();
    ZkActiveMvk.clear();
    ZkActiveSkVault.clear();
    st.SessionTermination.instance.resetForTests();
  });

  test('refresh preserves session identity and only adds file/chat bits', () {
    expect(validFileOfferRefresh(
      currentToken: _token(1), response: _reply(_token(7)),
      requestPrivateChat: false,
    ), isTrue);
    expect(validFileOfferRefresh(
      currentToken: _token(9), response: _reply(_token(527), privateChat: true),
      requestPrivateChat: true,
    ), isTrue);
    expect(validFileOfferRefresh(
      currentToken: _token(1), response: _reply(_token(7, idByte: 18)),
      requestPrivateChat: false,
    ), isFalse);
    expect(validFileOfferRefresh(
      currentToken: _token(9), response: _reply(_token(7)),
      requestPrivateChat: false,
    ), isFalse);
    expect(validFileOfferRefresh(
      currentToken: _token(1), response: _reply(_token(39)),
      requestPrivateChat: false,
    ), isFalse);
  });

  test('active vault adopts stronger same-session bearer without losing key',
      () async {
    final old = _token(1);
    final renewed = _token(519);
    final mvk = SecretKey(List<int>.filled(32, 33));
    final app = AppState(sessionValidator: (_) async => {
      'vault_id': 'synthetic-vault',
    });
    addTearDown(() { app.unlocked = false; app.dispose(); });
    await app.setSession(
      token: old, vaultIdValue: 'synthetic-vault',
      vaultNameValue: 'Synthetic vault', vaultHandleValue: 'opaque-handle',
      pinFreeLegacyItemRead: true,
    );
    _installSyntheticUnlockedVault(app, mvk);
    final oldScope = st.SessionTermination.instance.captureRequest(old);
    final oldFingerprint = oldScope.sessionFingerprint;
    final adopted = await app.adoptRefreshedFileOffers(
      expectedToken: old, expectedMvk: mvk,
      response: _reply(renewed, privateChat: true),
      requestPrivateChat: true,
    );
    expect(adopted, isTrue);
    expect(app.sessionToken, renewed);
    expect(identical(ZkActiveMvk.current(), mvk), isTrue);
    expect(ZkPinFreeFileSession.instance.listOfferedForToken(renewed), isTrue);
    expect(ZkPinFreeFileSession.instance.downloadOfferedForToken(renewed), isTrue);
    expect(ZkPinFreeFileSession.instance.listOfferedForToken(old), isFalse);
    expect(ZkPinFreeItemReadSession.instance.activeForToken(renewed), isTrue);
    expect(st.SessionTermination.instance.canUseRequest(oldScope), isFalse);
    expect(st.SessionTermination.instance.captureRequest(renewed)
        .sessionFingerprint, oldFingerprint);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('session_token'), renewed);
    await app.validateCurrentSession();
  }, skip: !kPrivateOnlyUnlockEnabled);

  test('foreign refresh bearer leaves the current vault session untouched',
      () async {
    final old = _token(1);
    final mvk = SecretKey(List<int>.filled(32, 33));
    final app = AppState(sessionValidator: (_) async => {
      'vault_id': 'synthetic-vault',
    });
    addTearDown(() { app.unlocked = false; app.dispose(); });
    await app.setSession(
      token: old, vaultIdValue: 'synthetic-vault',
      vaultNameValue: 'Synthetic vault', vaultHandleValue: 'opaque-handle',
    );
    _installSyntheticUnlockedVault(app, mvk);
    await expectLater(app.adoptRefreshedFileOffers(
      expectedToken: old, expectedMvk: mvk,
      response: _reply(_token(7, idByte: 18)),
      requestPrivateChat: false,
    ), throwsFormatException);
    expect(app.sessionToken, old);
    expect(st.SessionTermination.instance.isCurrentRequest(
      st.SessionTermination.instance.captureRequest(old),
    ), isTrue);
  }, skip: !kPrivateOnlyUnlockEnabled);
}
