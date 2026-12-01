import 'session_termination.dart';

enum VaultFileReadRoute { v2, proofBoundLegacy, legacy }

/// Select the file reader after checking the V2 inventory. An older file in a
/// private session can only use the offered, proof-bound local reader. A card
/// explicitly bound to V2 never falls back to an older file with the same ID.
VaultFileReadRoute chooseVaultFileReadRoute({
  required bool v2Available,
  required bool requireReadyV2,
  required bool requirePinFreeChat,
  required bool strictPinFreeFiles,
  required bool signedPrivateChatOffered,
  required bool signedLegacyDownloadOffered,
}) {
  if (requireReadyV2 && !v2Available) {
    throw StateError('Private file changed. Refresh and try again.');
  }
  if (v2Available) return VaultFileReadRoute.v2;
  if (requirePinFreeChat || strictPinFreeFiles || signedPrivateChatOffered) {
    if (!signedLegacyDownloadOffered) {
      throw StateError('Private file access changed. Sign in again.');
    }
    return VaultFileReadRoute.proofBoundLegacy;
  }
  return VaultFileReadRoute.legacy;
}

/// File-route offers from the exact authenticated OPAQUE session. A failed
/// PIN-free request never retries through a PIN-bearing route in that bearer.
final class ZkPinFreeFileSession {
  ZkPinFreeFileSession._();

  static final ZkPinFreeFileSession instance = ZkPinFreeFileSession._();

  SessionRequestScope? _scope;
  bool _listOffered = false;
  bool _downloadOffered = false;

  void bind({
    required String sessionToken,
    required bool listOffered,
    required bool downloadOffered,
  }) {
    final scope = SessionTermination.instance.captureRequest(sessionToken);
    if (!SessionTermination.instance.isCurrentRequest(scope)) {
      throw StateError('Vault file session changed.');
    }
    _scope = scope;
    _listOffered = listOffered;
    _downloadOffered = downloadOffered;
  }

  bool listOfferedForToken(String token) => _listOffered && _sameSession(token);

  bool downloadOfferedForToken(String token) =>
      _downloadOffered && _sameSession(token);

  bool _sameSession(String token) {
    final scope = _scope;
    return scope != null &&
        SessionTermination.instance.isCurrentRequest(scope) &&
        SessionTermination.instance.isCurrentRequest(
          SessionTermination.instance.captureRequest(token),
        );
  }

  void clear() {
    _scope = null;
    _listOffered = false;
    _downloadOffered = false;
  }
}
