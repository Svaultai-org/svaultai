/// Stops server-side content discovery from receiving a ZK vault PIN while
/// the private chat or explicit private-content guard is enabled.
library;

import 'zk_active_mvk.dart';

const bool kGuardZkPrivateContentPinRoutes = bool.fromEnvironment(
      'VAULTAI_ENABLE_ZK_PRIVATE_ONLY_UNLOCK',
      defaultValue: false,
    ) ||
    bool.fromEnvironment(
      'VAULTAI_ENABLE_ZK_PRIVATE_CHAT',
      defaultValue: false,
    );

bool blocksZkLegacyContentRoute({String? vaultHandle}) =>
    kGuardZkPrivateContentPinRoutes &&
    ((vaultHandle?.isNotEmpty ?? false) ||
        (ZkActiveMvk.currentVaultHandle()?.isNotEmpty ?? false));

class PrivateContentSearchUnavailable implements Exception {
  final String message;

  const PrivateContentSearchUnavailable(this.message);

  @override
  String toString() => message;
}

const deepScanPrivateMessage =
    'This older server scan is unavailable. '
    'Use Scan remaining in chat to search your files on this device.';

const relatedFilesPrivateMessage =
    'This older server search is unavailable. '
    'Open a file in chat and choose Show related to search on this device.';
