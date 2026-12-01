import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:math';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/cryptography.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show
        kIsWeb,
        kReleaseMode,
        kDebugMode,
        defaultTargetPlatform,
        TargetPlatform,
        visibleForTesting,
        debugPrint,
        immutable;
import 'package:flutter/material.dart';
import 'ui/tokens.dart';
import 'package:flutter/services.dart';
import 'package:flutter_web_plugins/url_strategy.dart' as web_plugins;

import 'route_guard.dart';
import 'services/inheritance_reveal_classify.dart' as inh_classify;
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;
import 'logins_page.dart';
import 'api_client.dart';
import 'chunked_aead.dart';
import 'services/inheritance_credentials.dart' as inh_cred;
import 'services/inheritance_mvk_v2.dart' as inh_mvk;
import 'services/inheritance_v2_item_import.dart' as inh_import;
import 'services/beneficiary_pending_upgrade.dart';
import 'services/legacy_adoption.dart' as legacy_adopt;
import 'services/metadata_migration_client.dart' as mmc;
import 'services/legacy_ciphertext_export_client.dart' as legacy_export;
import 'services/legacy_saved_item_read_session.dart' as legacy_item_read;
import 'services/legacy_ciphertext_migration_codec.dart' as legacy_codec;
import 'services/legacy_memory_v2_preparation.dart' as memory_prep;
import 'services/legacy_saved_item_replacement.dart' as legacy_item_replace;
import 'services/legacy_saved_item_deletion.dart' as legacy_item_delete;
import 'services/legacy_content_migration_stager.dart' as legacy_stage;
import 'services/legacy_content_retirement_coordinator.dart' as legacy_retire;
import 'services/pin_verifier_retirement.dart' as verifier_retire;
import 'services/legacy_private_migration_transport.dart' as private_stage;
import 'services/legacy_stage_pin_lease.dart';
import 'services/zk_pin_gate_migration_handoff.dart';
import 'services/file_v2_writer.dart';
import 'services/wallet_v2_active_client.dart';
import 'services/wallet_v2_migration.dart';
import 'services/wallet_v2_owner_upgrade.dart';
import 'services/wallet_backup_v2_preparation.dart';
import 'services/native_secure_store.dart';
import 'services/session_persistence_lock.dart'
    if (dart.library.html) 'services/session_persistence_lock_web.dart' as session_store;
import 'services/session_termination.dart' as st;
import 'services/apple_iap_service.dart';
import 'services/opaque_client.dart'
    if (dart.library.io) 'services/opaque_client_native.dart';
import 'services/vault_handle.dart' as vh;
import 'services/zk_active_mvk.dart' as zk_mvk_store;
import 'services/private_content_pin_guard.dart' as private_content_guard;
import 'services/zk_private_chat.dart' as zk_private_chat;
import 'services/zk_general_chat_bridge.dart' as zk_general_bridge;
import 'services/zk_private_chat_flow.dart' as zk_chat_flow;
import 'services/zk_private_chat_index.dart' as zk_chat_index;
import 'services/zk_private_provider_evidence.dart' as zk_provider_evidence;
import 'services/zk_private_credential_scan.dart' as zk_credential_scan;
import 'services/zk_active_sk_vault.dart' as zk_sk_store;
import 'services/vault_key_hierarchy.dart' as vk_hier;
import 'services/zk_auth_service.dart';
import 'services/zk_pin_free_item_read_session.dart';
import 'services/zk_pin_free_file_session.dart';
import 'services/zk_file_offer_refresh.dart';
import 'services/legacy_file_read_session.dart' as legacy_file_read;
import 'services/ephemeral_legacy_file_action.dart' as ephemeral_file;
import 'services/legacy_chunked_local_download.dart' as legacy_chunked_download;
import 'services/legacy_file_metadata_consistency.dart';
import 'services/auth_retry.dart';
import 'services/billing_me_diagnostic.dart';
import 'services/upload_queue.dart';
import 'services/attachment_title_binding.dart';
import 'services/native_media_capture.dart';
import 'services/native_video_viewer.dart';
import 'services/recording_storage.dart';
import 'services/content_hash.dart';
import 'services/vault_local_file_lookup.dart';
import 'services/saved_file_rename.dart';
import 'services/zk_action_proof_prompt.dart';
import 'services/zk_proof_token_guard.dart';
import 'services/vault_local_content_command.dart';
import 'services/memory_title_identity.dart';
import 'services/zk_private_memory_recall.dart' as zk_memory_recall;
import 'services/monero_scanner.dart';
import 'services/monero_wallet.dart';
import 'services/vault_chat_stream_parser.dart' as vcs_parser;
import 'ui/chat/duplicate_dialog.dart';
import 'ui/chat/storage_limit_dialog.dart';
import 'services/folder_picker.dart';
import 'ui/folder_browser/folder_browser.dart';
import 'device_id.dart';
import 'device_pending_page.dart';
import 'devices_page.dart';
import 'security_center_page.dart';
import 'help_center_page.dart' as hc;
import 'privacy_policy_page.dart';
import 'public_download_badges.dart';
import 'public_homepage_marketing.dart';
import 'delete_vault_flow.dart';
import 'perf/frontend_cache.dart' as perf_cache;
import 'storage_page.dart';
import 'media_player.dart';
import 'pdf_preview.dart';
import 'file_downloader.dart';
import 'video_recorder.dart';

import 'ui/theme.dart';
import 'ui/app_startup_gate.dart';
import 'ui/responsive.dart';
import 'ui/chat/ask_brain_handoff.dart';
import 'ui/chat/chat_message_list.dart';
import 'ui/chat/chat_models.dart';
import 'ui/secure_item_detail.dart';
import 'ui/saved_file_rename_dialog.dart';
import 'ui/chat/vault_file_view_messages.dart';

import 'ui/dashboards/concierge_page.dart';
import 'ui/dashboards/concierge_private_dialog.dart';
import 'services/concierge_exposure.dart';
import 'services/pwned_password_check.dart';
import 'ui/dashboards/expiry_page.dart';

import 'ui/dashboards/memory_page.dart';

import 'services/crypto_chat_live_cache.dart';
import 'services/app_release_controller_scope.dart';
import 'ui/app_release_update_banner.dart';
import 'ui/native_store_experience.dart';
import 'ui/crypto_vault_locked_card.dart';
import 'ui/crypto_wallet_engine_page.dart';
import 'ui/assets_page.dart';
import 'ui/crypto_vault_chat_cards.dart' show kCryptoChatBalanceFetchTimeout;

import 'ui/crypto_wallet_engine_receive_panel.dart';
import 'ui/crypto_wallet_engine_send_panel.dart';
import 'ui/crypto_wallet_engine_sheet_chrome.dart';
import 'ui/chat/crypto_wallet_action_card.dart';

import 'ui/crypto_receive_panel.dart';

import 'l10n/app_localizations.dart';
import 'i18n/language_registry.dart';

// Whether the build was invoked with an explicit
//   --dart-define=BACKEND_BASE_URL=...
// Compile-time constant per Dart's bool.hasEnvironment contract.
const bool _kHasBackendBaseUrlOverride =
    bool.hasEnvironment('BACKEND_BASE_URL');

// Compile-time BACKEND_BASE_URL. If the build passed
//   --dart-define=BACKEND_BASE_URL=https://foo
// this holds "https://foo"; otherwise it holds the documented
// dev-fallback default 'http://localhost:8000'. The presence of
// the defaultValue string here is asserted by
// test/production_deployment_readiness_test.dart (R3) so dev
// builds keep working without --dart-define.
const String _kBackendBaseUrlFromEnv = String.fromEnvironment(
  'BACKEND_BASE_URL',
  defaultValue: 'http://localhost:8000',
);

// Production API host, baked in so a plain
//   flutter build web    --release          (web  release)
//   flutter build appbundle --release       (mobile release)
// cannot ship a build that silently talks to the dev fallback. The
// release-mode guard in main() asserts backendBaseUrl.startsWith(
// 'https://'). Web AND mobile release both hit the same FastAPI host
// today (https://api.svaultai.com); if they ever need to diverge,
// introduce a separate `_kWebProductionBaseUrl` and re-gate on
// `kIsWeb` - do NOT reintroduce a `kIsWeb` gate that leaves web
// release resolving to the localhost fallback, which trips the
// startup HTTPS guard and crashes app.svaultai.com with a black
// screen.
const String _kProductionApiBaseUrl = 'https://api.svaultai.com';

/// Resolves at first access; called from every network path.
///
/// Precedence:
///   1. If the build passed `--dart-define=BACKEND_BASE_URL=...`, use
///      it verbatim (staging / preview / CI overrides).
///   2. Else, on ANY release build (mobile or web), use the
///      production API host `https://api.svaultai.com`. This is the
///      release-safety net enforced by R3 and by the HTTPS guard at
///      the top of `main()`.
///   3. Else, use the compile-time default (dev/debug + local
///      `flutter run` + web without an override).
String get backendBaseUrl {
  if (_kHasBackendBaseUrlOverride) return _kBackendBaseUrlFromEnv;
  if (kReleaseMode) return _kProductionApiBaseUrl;
  return _kBackendBaseUrlFromEnv;
}

/// Read-only balance refresh. Resolves only an already-existing wallet, and
/// invalidates late work before it can issue a second request or cache a result.
Future<Map<String, dynamic>> resolveCryptoChatBalance({
  required String baseUrl,
  required String network,
  required String asset,
  required String address,
  required String authToken,
  required bool Function() accessIsCurrent,
  Duration timeout = kCryptoChatBalanceFetchTimeout,
}) async {
  bool active = true;
  bool current() => active && accessIsCurrent();
  void requireCurrent() {
    if (!current()) throw StateError('Vault access changed.');
  }

  Map<String, dynamic> unavailable(String reason) => {
        'balanceStatus': 'unavailable',
        'reason': reason,
        'availableAmount': null,
      };
  final client = VaultAIClient(
    baseUrl: baseUrl,
    walletResponseIsCurrent: current,
  );
  try {
    return await (() async {
      requireCurrent();
      var resolvedAddress = address.trim();
      if (resolvedAddress.isEmpty) {
        final receive = await client.getCryptoWalletReceiveNetwork(
          network: network,
          asset: asset,
          authToken: authToken,
        );
        requireCurrent();
        final value = receive['publicAddress'];
        if (receive['wallet_engine'] != 'receive_ready' ||
            value is! String || value.trim().isEmpty) {
          return unavailable(receive['wallet_engine'] == 'no_account'
              ? 'no_wallet'
              : 'receive_unavailable');
        }
        resolvedAddress = value.trim();
      }
      requireCurrent();
      final balance = await client.getCryptoWalletBalanceNetwork(
        network: network,
        asset: asset,
        authToken: authToken,
        address: resolvedAddress,
      );
      requireCurrent();
      return balance;
    })().timeout(timeout);
  } on TimeoutException {
    if (!accessIsCurrent()) rethrow;
    return unavailable('request_timed_out');
  } catch (_) {
    // Stale work must not resolve successfully into the shared live cache.
    if (!accessIsCurrent()) rethrow;
    return unavailable('network_error');
  } finally {
    active = false;
  }
}

const int kVaultStorageLimitBytes = 1024 * 1024 * 1024;

enum BillingLoadState { initial, loading, loaded, error }

const int kChunkedUploadThresholdBytes = int.fromEnvironment(
  'CHUNKED_UPLOAD_THRESHOLD_BYTES',
  defaultValue: 4 * 1024 * 1024,
);

const int kChunkedUploadChunkBytes = int.fromEnvironment(
  'CHUNKED_UPLOAD_CHUNK_BYTES',
  defaultValue: 4 * 1024 * 1024,
);

const bool kCryptoWalletEngineEnabled = bool.fromEnvironment(
  'CRYPTO_WALLET_ENGINE_ENABLED',
  defaultValue: true,
);

const List<String> kAcceptedAudioExtensions = [
  'mp3',
  'm4a',
  'wav',
  'aac',
  'ogg',
];

String generateVoiceRecordingFilename({
  required DateTime now,
  String extension = 'm4a',
}) {
  String two(int n) => n.toString().padLeft(2, '0');
  final date = '${now.year.toString().padLeft(4, '0')}-'
      '${two(now.month)}-${two(now.day)}';
  final time = '${two(now.hour)}-${two(now.minute)}-${two(now.second)}';
  return 'Voice recording - $date $time.$extension';
}

class UploadCancelledException implements Exception {
  const UploadCancelledException();
  @override
  String toString() => 'UploadCancelledException';
}

final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>();
final nativeStoreRouteObserver = NativeStoreRouteObserver();

final GlobalKey<ScaffoldMessengerState> rootScaffoldMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

Future<void> openHelpCenter(
  BuildContext context, {
  required hc.HelpCenterMode mode,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      settings: RouteSettings(
        name: mode == hc.HelpCenterMode.public
            ? '/help-and-faq-public'
            : '/help-and-faq',
      ),
      builder: (routeCtx) {
        return Scaffold(
          key: Key(mode == hc.HelpCenterMode.public
              ? 'help_center_route_public'
              : 'help_center_route_signed_in'),
          backgroundColor: VaultColors.canvas,
          appBar: AppBar(
            backgroundColor: VaultColors.canvas,
            title: const Text(hc.kHelpCenterTitle),
            leading: IconButton(
              key: const Key('help_center_route_back'),
              icon: const Icon(Icons.arrow_back),
              onPressed: () => Navigator.of(routeCtx).maybePop(),
            ),
          ),
          body: hc.HelpCenterPage(
            mode: mode,
            onRequireSignIn: mode == hc.HelpCenterMode.public
                ? () {
                    Navigator.of(routeCtx).pop();
                    Navigator.of(context).pushNamed('/login');
                  }
                : null,
          ),
        );
      },
    ),
  );
}

String? _guessMimeTypeFromName(String name) {
  final lower = name.toLowerCase();
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
  if (lower.endsWith('.webp')) return 'image/webp';
  if (lower.endsWith('.gif')) return 'image/gif';
  if (lower.endsWith('.bmp')) return 'image/bmp';
  if (lower.endsWith('.pdf')) return 'application/pdf';
  if (lower.endsWith('.txt')) return 'text/plain';
  if (lower.endsWith('.csv')) return 'text/csv';
  if (lower.endsWith('.json')) return 'application/json';
  if (lower.endsWith('.mp4')) return 'video/mp4';
  if (lower.endsWith('.mov')) return 'video/quicktime';
  if (lower.endsWith('.webm')) return 'video/webm';
  if (lower.endsWith('.mkv')) return 'video/x-matroska';
  if (lower.endsWith('.avi')) return 'video/x-msvideo';
  if (lower.endsWith('.mp3')) return 'audio/mpeg';
  if (lower.endsWith('.m4a')) return 'audio/mp4';
  if (lower.endsWith('.wav')) return 'audio/wav';
  if (lower.endsWith('.ogg')) return 'audio/ogg';
  if (lower.endsWith('.aac')) return 'audio/aac';
  if (lower.endsWith('.docx')) {
    return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
  }
  if (lower.endsWith('.xlsx')) {
    return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
  }
  return 'application/octet-stream';
}

bool _isImageMime(String? mime) =>
    (mime ?? '').toLowerCase().startsWith('image/');
bool _isVideoMime(String? mime) =>
    (mime ?? '').toLowerCase().startsWith('video/');
bool _isAudioMime(String? mime) =>
    (mime ?? '').toLowerCase().startsWith('audio/');

bool _isTextPreviewable(String? mime, String filename) {
  final m = (mime ?? '').toLowerCase();
  final lower = filename.toLowerCase();
  return m.startsWith('text/') ||
      m == 'application/json' ||
      lower.endsWith('.txt') ||
      lower.endsWith('.csv') ||
      lower.endsWith('.json');
}

class _BillingLoadingCard extends StatelessWidget {
  final String label;
  const _BillingLoadingCard({required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: VaultColors.textSecondary,
          ),
        ),
        const SizedBox(width: 12),
        Text(
          label,
          style: const TextStyle(
            color: VaultColors.textSecondary,
            fontSize: 15,
          ),
        ),
      ],
    );
  }
}

class _BillingErrorCard extends StatelessWidget {
  final VoidCallback onRetry;
  const _BillingErrorCard({required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(
          Icons.cloud_off_outlined,
          color: Color(0xFFEFB66B),
          size: 22,
        ),
        const SizedBox(width: 10),
        const Flexible(
          child: Text(
            'Storage plan unavailable',
            style: TextStyle(
              color: Color(0xFFEFB66B),
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: 12),
        TextButton(
          onPressed: onRetry,
          style: TextButton.styleFrom(
            foregroundColor: const Color(0xFFE6E6E6),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          child: const Text('Retry'),
        ),
      ],
    );
  }
}

String _formatBytes(int bytes) {
  if (bytes >= 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '$bytes B';
}

enum _DashboardSection {
  dashboard,
  chat,
  files,
  logins,

  cryptoVault,
  concierge,
  expiry,
  memory,
  inheritance,
  settings,
}

typedef _Msg = ChatMessage;

class ChatAttachmentPanel extends StatelessWidget {
  final int count;

  final Widget Function(BuildContext context, int index) itemBuilder;

  final VoidCallback? onClear;

  final bool isMobile;

  static const double maxHeightDesktop = 240;
  static const double maxHeightMobile = 180;

  const ChatAttachmentPanel({
    super.key,
    required this.count,
    required this.itemBuilder,
    required this.isMobile,
    this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final maxHeight = isMobile ? maxHeightMobile : maxHeightDesktop;
    return Container(
      margin: EdgeInsets.fromLTRB(isMobile ? 10 : 16, 0, isMobile ? 10 : 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: VaultColors.surfaceElevated,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white10),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: Scrollbar(
              child: ListView.builder(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                itemCount: count,
                itemBuilder: itemBuilder,
              ),
            ),
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  '$count attachment(s) ready',
                  style:
                      const TextStyle(fontSize: 12, color: VaultColors.textSecondary),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.clear, size: 16),
                onPressed: onClear,
                tooltip: 'Clear attachments',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _UploadContext {
  final VaultAIClient client;
  final String vaultName;
  final String pin;
  final String authToken;
  final String? vaultId;
  final SecretKey? v2Mvk;
  final List<int>? keyBytes;
  final String? accompanyingText;
  final bool isBatchUpload;
  final bool zkImportSessionOnly;
  final bool allowCloudAnalysis;
  final int uploadSafetyCapBytes;

  final String? importId;

  const _UploadContext({
    required this.client,
    required this.vaultName,
    required this.pin,
    required this.authToken,
    required this.vaultId,
    required this.v2Mvk,
    required this.keyBytes,
    required this.accompanyingText,
    required this.isBatchUpload,
    this.zkImportSessionOnly = false,
    this.allowCloudAnalysis = false,
    required this.uploadSafetyCapBytes,
    this.importId,
  });
}

final Random _attachmentIdRand = Random();

String _newAttachmentId() {
  final t = DateTime.now().microsecondsSinceEpoch;
  final r = _attachmentIdRand.nextInt(1 << 30);
  return 'att_${t}_$r';
}

class _Attachment {
  final String id;
  final String name;
  final String? displayName;
  final String kind;
  final String? mimeType;
  final int size;

  final Future<Uint8List> Function() readBytes;

  final String? relativePath;

  String? importId;

  String? uploadedFileId;
  bool uploaded;

  _Attachment({
    required this.id,
    required this.name,
    required this.kind,
    required this.size,
    required this.readBytes,
    this.displayName,
    this.mimeType,
    this.relativePath,
    this.importId,
    this.uploadedFileId,
    this.uploaded = false,
  });

  _Attachment copy({String? displayName}) {
    return _Attachment(
      id: id,
      name: name,
      displayName: displayName ?? this.displayName,
      kind: kind,
      size: size,
      readBytes: readBytes,
      mimeType: mimeType,
      relativePath: relativePath,
      importId: importId,
      uploadedFileId: uploadedFileId,
      uploaded: uploaded,
    );
  }
}

class _UploadAttachmentsOutcome {
  final List<String> uploadedIds;
  final bool autoNamedAny;

  const _UploadAttachmentsOutcome({
    required this.uploadedIds,
    required this.autoNamedAny,
  });
}

class _OverviewCardData {
  final String title;
  final String value;
  final IconData icon;
  final Color iconColor;
  final Color bgColor;

  const _OverviewCardData({
    required this.title,
    required this.value,
    required this.icon,
    required this.iconColor,
    required this.bgColor,
  });
}

class VaultRecoveryInfo {
  final String? vaultName;
  final int itemCount;
  final int fileCount;

  const VaultRecoveryInfo({
    this.vaultName,
    this.itemCount = 0,
    this.fileCount = 0,
  });

  factory VaultRecoveryInfo.fromMap(Map<String, dynamic>? map) {
    if (map == null) return const VaultRecoveryInfo();
    return VaultRecoveryInfo(
      vaultName: map['vault_name']?.toString(),
      itemCount: (map['item_count'] as num?)?.toInt() ?? 0,
      fileCount: (map['file_count'] as num?)?.toInt() ?? 0,
    );
  }

  bool get isEmpty => itemCount == 0 && fileCount == 0;
}

class _VaultStoredFile {
  final String id;
  final String fileName;
  final String? savedName;
  final String? contentType;
  final String? assetType;
  final int fileSize;
  final bool needsNaming;
  final bool v2Retired;
  final bool v2Ready;
  final bool cloudAnalysisAllowed;
  final bool cloudAnalysisEligible;

  bool get v2Available => v2Retired || v2Ready;

  final String? relativePath;

  const _VaultStoredFile({
    required this.id,
    required this.fileName,
    required this.fileSize,
    this.savedName,
    this.contentType,
    this.assetType,
    this.needsNaming = false,
    this.v2Retired = false,
    this.v2Ready = false,
    this.cloudAnalysisAllowed = false,
    this.cloudAnalysisEligible = false,
    this.relativePath,
  });

  factory _VaultStoredFile.fromJson(Map<String, dynamic> json) {
    return _VaultStoredFile(
      id: (json['id'] ?? '').toString(),
      fileName: (json['file_name'] ?? 'Unnamed file').toString(),
      savedName: json['saved_name']?.toString(),
      contentType: json['content_type']?.toString(),
      assetType: json['asset_type']?.toString(),
      fileSize: (json['file_size'] as num?)?.toInt() ?? 0,
      needsNaming: json['needs_naming'] == true,
      v2Retired: json['v2_retired'] == true,
      v2Ready: json['v2_ready'] == true,
      cloudAnalysisAllowed: json['cloud_analysis_allowed'] == true,
      cloudAnalysisEligible: json['cloud_analysis_eligible'] == true,
      relativePath: json['relative_path']?.toString(),
    );
  }
}

class _VaultLocalDeleteTarget {
  final VaultLocalContentKind kind;
  final String id;
  final String label;
  final String? service;
  final String? itemType;
  final bool Function()? accessIsCurrent;

  const _VaultLocalDeleteTarget({
    required this.kind,
    required this.id,
    required this.label,
    this.service,
    this.itemType,
    this.accessIsCurrent,
  });
}

void vlog(String tag, [Map<String, Object?>? data]) {
  if (kReleaseMode) return;
  final payload = data == null
      ? ''
      : data.entries
          .map((e) => '${e.key}=${_safeVlogValue(tag, e.key, e.value)}')
          .join(' ');

  print('[vault-debug] $tag $payload');
}

String _safeVlogValue(String tag, String key, Object? value) {
  if (value == null) return 'null';
  final lowerKey = key.toLowerCase();
  final lowerTag = tag.toLowerCase();
  final text = value.toString();

  if (value is Map) {
    return '{${value.entries.map((entry) {
      final nestedKey = entry.key.toString();
      return '$nestedKey: ${_safeVlogValue(tag, nestedKey, entry.value)}';
    }).join(', ')}}';
  }

  if (lowerKey.contains('vault_id') ||
      lowerKey == 'vaultid' ||
      lowerKey.endsWith('vaultid')) {
    return inheritanceRevealIdFingerprint(text);
  }
  if (lowerKey.contains('vaultname') ||
      lowerKey.contains('vault_name') ||
      lowerKey.contains('username') ||
      lowerKey.contains('display_name') ||
      lowerKey.contains('token') ||
      lowerKey.contains('password') ||
      lowerKey.contains('secret') ||
      lowerKey.contains('ciphertext') ||
      lowerKey.contains('error') ||
      lowerKey.contains('exception') ||
      lowerKey.contains('stack') ||
      lowerKey == 'body' ||
      lowerKey == 'prompt' ||
      lowerKey == 'query' ||
      (lowerTag.contains('vaultname') &&
          (lowerKey == 'prev' || lowerKey == 'next'))) {
    return '<redacted>';
  }
  if (lowerKey.contains('pin') &&
      lowerKey != 'pin_len' &&
      lowerKey != 'pinattempts') {
    return '<redacted>';
  }
  return text;
}

void releaseWebDiagnosticPrint(String message) {
  if (kReleaseMode && !kIsWeb) return;
  // ignore: avoid_print
  print(message);
}

const bool kAuthTimingDiagnosticsEnabled = bool.fromEnvironment(
  'VAULTAI_AUTH_TIMING_DIAGNOSTICS',
  defaultValue: false,
);

// Legacy accounts require a separate, explicit migration build. An unknown
// OPAQUE identifier must not silently send the typed PIN to /auth/login.
const bool kEnableLegacyAuthFallback = bool.fromEnvironment(
  'VAULTAI_ENABLE_LEGACY_AUTH_FALLBACK',
  defaultValue: false,
);

// Coordinated ZK-only builds retain only OPAQUE-unwrapped MVK/Sk in memory.
const bool kPrivateOnlyUnlockEnabled = bool.fromEnvironment(
  'VAULTAI_ENABLE_ZK_PRIVATE_ONLY_UNLOCK',
  defaultValue: false,
);

// Only stages and verifies MVK-wrapped copies. It cannot retire legacy rows.
const bool kEnableLegacyContentStage = bool.fromEnvironment(
  'VAULTAI_ENABLE_LEGACY_CONTENT_STAGE',
  defaultValue: false,
);

// An explicit owner action can stage and verify older ciphertext with a
// one-time OPAQUE proof and a local key in a normal, access-preserving build.
// It never retires the original rows unless the separate private-only
// completion switch is also enabled.
const bool kEnablePrivateLegacyStageOnDemand = bool.fromEnvironment(
  'VAULTAI_ENABLE_PRIVATE_LEGACY_STAGE_ON_DEMAND',
  defaultValue: false,
);

// Paired with the backend Memory-copy flag. The owner verifies an encrypted
// V2 copy while the old Memory row remains available to existing clients.
const bool kEnableLegacyMemoryV2Preparation = bool.fromEnvironment(
  'VAULTAI_ENABLE_LEGACY_MEMORY_V2_PREPARATION',
  defaultValue: false,
) && kEnablePrivateLegacyStageOnDemand;

// A separate, owner-initiated cutover. Keep off until every reader, wallet,
// and older metadata family has been reviewed on web and both mobile apps.
const bool kEnablePrivateLegacyRetireOnDemand = bool.fromEnvironment(
  'VAULTAI_ENABLE_PRIVATE_LEGACY_RETIRE_ON_DEMAND',
  defaultValue: false,
);

// An irreversible, separately enabled final step. Keep this off until the
// strict backend gate and every signed private feature are deployed together.
const bool kEnablePinVerifierRetirement = bool.fromEnvironment(
  'VAULTAI_ENABLE_ZK_PIN_VERIFIER_RETIRE',
  defaultValue: false,
) && kPrivateOnlyUnlockEnabled && kEnablePrivateLegacyRetireOnDemand &&
    kSignedReadOffersClientEnabled && kSignedFileCreateClientEnabled &&
    kSignedFileMutationClientEnabled && kSignedPasswordAnalysisClientEnabled &&
    kSignedBeneficiaryClientEnabled && kSignedPrivateChatClientEnabled &&
    kSignedPrivateChatLocalReadersReady;

const bool kEnableLegacyMemoryV2ActiveMutation = bool.fromEnvironment(
  'VAULTAI_ENABLE_LEGACY_MEMORY_V2_ACTIVE_MUTATION',
  defaultValue: false,
) && kEnableLegacyMemoryV2ActiveRead;

// Confirm an owner-decrypted, exact-readback Memory copy only after the
// active V2 reader and editor are present. Confirmation fences older-client
// edits to that one row while preserving the original ciphertext for reads.
// The backend has a matching, separate confirmation switch.
const bool kEnableLegacyMemoryV2StageConfirm = bool.fromEnvironment(
  'VAULTAI_ENABLE_LEGACY_MEMORY_V2_STAGE_CONFIRM',
  defaultValue: false,
) &&
    kEnableLegacyMemoryV2Preparation &&
    kEnableLegacyMemoryV2ActiveMutation;

// Let an owner prepare missing older Memory copies when they open Memory.
// This is separate from the signed offer and never runs automatically.
const bool kEnableLegacyMemoryV2OnDemandAccess = bool.fromEnvironment(
  'VAULTAI_ENABLE_LEGACY_MEMORY_V2_ON_DEMAND_ACCESS',
  defaultValue: false,
) && kSignedMemoryClientEnabled && kEnableLegacyMemoryV2ActiveRead &&
    kEnableLegacyMemoryV2StageConfirm;
// Temporary, opt-in browser-only trace for the stage-only rollout. The
// formatter accepts an enum, never a PIN, identifier, key, token or error.
const bool kEnableLegacyStageDiagnostics = bool.fromEnvironment(
  'VAULTAI_ENABLE_LEGACY_STAGE_DIAGNOSTICS',
  defaultValue: false,
) && kEnableLegacyContentStage && kIsWeb;

enum LegacyStageDiagnosticCode {
  pinGateMetadataScheduleFailed,
  pinGateContentScheduleFailed,
  schedulerEnter,
  schedulerMissingContext,
  schedulerQueued,
  workerEnter,
  workerMissingHandle,
  workerMissingKey,
  workerReady,
  workerLeaseExpired,
  workerNotUnlocked,
  workerSessionChanged,
  proofAttempt,
  proofComplete,
  itemsComplete,
  filesListed,
  fileSourceRead,
  filePrepared,
  fileDeferred,
  fileExtraLegacyDataDeferred,
  stageComplete,
  stageDeferred,
}

@visibleForTesting
String legacyStageDiagnosticMessage(LegacyStageDiagnosticCode code) =>
    '[zk-stage-diag] ${code.name}';

void _legacyStageDiagnostic(LegacyStageDiagnosticCode code) {
  if (!kEnableLegacyStageDiagnostics) return;
  releaseWebDiagnosticPrint(legacyStageDiagnosticMessage(code));
}

// Requires backend VAULTAI_ZK_LEGACY_STAGE_RECOVERY_ENABLED. A fresh OPAQUE
// proof resets only a stale, unfinished stage; old ciphertext is retained.
const bool kEnableLegacyStageRecovery = bool.fromEnvironment(
  'VAULTAI_ENABLE_LEGACY_STAGE_RECOVERY',
  defaultValue: false,
) && (kEnableLegacyContentStage || kEnablePrivateLegacyStageOnDemand);

// Requires backend 0056 and the proof-bound read_file_extra export mode.
// Keep off until V2 readers on all supported clients can read V2 manifests.
const bool kEnableLegacyFileExtraStage = bool.fromEnvironment(
  'VAULTAI_ENABLE_LEGACY_FILE_EXTRA_STAGE',
  defaultValue: false,
) && kEnableLegacyStageRecovery;

// Version 3 preserves a larger legacy transcript/OCR field in an encrypted
// manifest. It is available only in the explicit owner upgrade action.
const bool kEnableLegacyFileExtraStageV3 = bool.fromEnvironment(
  'VAULTAI_ENABLE_LEGACY_FILE_EXTRA_V3_STAGE',
  defaultValue: false,
) && kEnableLegacyFileExtraStage && kEnablePrivateLegacyStageOnDemand;

const bool kEnableFileV2UiRead = bool.fromEnvironment(
  'VAULTAI_ENABLE_FILE_V2_UI_READ',
  defaultValue: false,
);

// Requires the backend encrypted rename route and V2 reader in this build.
const bool kEnableZkFileV2Rename = bool.fromEnvironment(
  'VAULTAI_ENABLE_ZK_FILE_V2_RENAME',
  defaultValue: false,
) && kEnableFileV2UiRead;

// The existing ciphertext metadata route can rename an older OPAQUE file
// without retrieving its PIN. Keep separate from ready-V2 rename rollout.
const bool kEnableZkLegacyFileRename = bool.fromEnvironment(
  'VAULTAI_ENABLE_ZK_LEGACY_FILE_RENAME',
  defaultValue: false,
);

// This path reads only MVK ciphertext and keeps private search on the client.
// It stays off until file V2 viewing and all chat entry points are verified.
const bool kEnableZkPrivateChat = bool.fromEnvironment(
  'VAULTAI_ENABLE_ZK_PRIVATE_CHAT',
  defaultValue: false,
);
// Show client-decrypted evidence previews only with the matching server-side
// digest ticket gate enabled for this release.
const bool kEnableExactSearchEvidenceApproval = bool.fromEnvironment(
  'VAULTAI_EXACT_SEARCH_EVIDENCE_APPROVAL_ENABLED',
  defaultValue: false,
);
// Transitional opt-in for PIN-free OPAQUE chat. General questions use the
// retrieval-free AI route; every other question stays on the local vault path.
const bool kEnableZkGeneralChatBridge = bool.fromEnvironment(
  'VAULTAI_ENABLE_ZK_GENERAL_CHAT_BRIDGE',
  defaultValue: false,
);
// Transitional general-only routing. Clearly general turns use the PIN-free
// endpoint; private turns and attachments keep their existing working path.
// This does not claim that the legacy /chat path is retired.
const bool kEnableZkGeneralOnlyChatBridge = bool.fromEnvironment(
  'VAULTAI_ENABLE_ZK_GENERAL_ONLY_CHAT_BRIDGE',
  defaultValue: false,
);
const bool kZkChatFileCardsEnabled = bool.fromEnvironment(
  'VAULTAI_ENABLE_FILE_V2_UI_READ',
  defaultValue: false,
);

const bool kEnableZkBeneficiaryProof = bool.fromEnvironment(
  'VAULTAI_ENABLE_ZK_BENEFICIARY_PROOF',
  defaultValue: false,
);

const bool kEnableZkBeneficiaryV2Pairing = bool.fromEnvironment(
  'VAULTAI_ENABLE_ZK_BENEFICIARY_V2_PAIRING',
  defaultValue: false,
);

// Explicit owner-side bridge for unpaired, empty legacy invitations. This
// uses only OPAQUE proof and remains off in normal releases.
const bool kEnableZkPendingBeneficiaryUpgrade = bool.fromEnvironment(
  'VAULTAI_ENABLE_ZK_PENDING_BENEFICIARY_UPGRADE',
  defaultValue: false,
) && kEnableZkBeneficiaryProof && kEnableZkBeneficiaryV2Pairing &&
    kSignedBeneficiaryClientEnabled;

// The old link remains active while its private replacement is prepared.
const bool kEnableLinkedOldInheritancePrepare = bool.fromEnvironment(
  'VAULTAI_ENABLE_LINKED_INHERITANCE_PREPARE',
  defaultValue: false,
) && kEnableZkBeneficiaryProof && kEnableZkBeneficiaryV2Pairing &&
    kSignedBeneficiaryClientEnabled &&
    bool.fromEnvironment(
      'VAULTAI_ENABLE_LINKED_INHERITANCE_READBACK_PROOF',
      defaultValue: false,
    );

const bool kEnableLinkedOldInheritanceKeyCheck = bool.fromEnvironment(
  'VAULTAI_ENABLE_LINKED_INHERITANCE_KEYCHECK',
  defaultValue: false,
) && kEnableZkBeneficiaryProof && kEnableZkBeneficiaryV2Pairing &&
    kSignedBeneficiaryClientEnabled;

const bool kEnableLinkedOldInheritanceItemImport = bool.fromEnvironment(
  'VAULTAI_ENABLE_LINKED_INHERITANCE_MIXED_ITEM_IMPORT',
  defaultValue: false,
) && kEnableLinkedOldInheritanceKeyCheck &&
    bool.fromEnvironment(
      'VAULTAI_ENABLE_LINKED_INHERITANCE_RELEASE_READBACK',
      defaultValue: false,
    ) &&
    bool.fromEnvironment(
      'VAULTAI_ENABLE_LINKED_INHERITANCE_READBACK_PROOF',
      defaultValue: false,
    );

const bool kEnableMemoryTitleFenceActivation = bool.fromEnvironment(
      'VAULTAI_ENABLE_MEMORY_TITLE_FENCE_ACTIVATION',
      defaultValue: false,
    ) &&
    kSignedMemoryClientEnabled &&
    kEnableLegacyMemoryV2ActiveRead;

const bool kEnableLinkedOldInheritanceMemoryImport = bool.fromEnvironment(
      'VAULTAI_ENABLE_LINKED_INHERITANCE_MEMORY_IMPORT',
      defaultValue: false,
    ) &&
    kEnableLinkedOldInheritanceKeyCheck &&
    kEnableMemoryTitleFenceActivation &&
    bool.fromEnvironment(
      'VAULTAI_ENABLE_LINKED_INHERITANCE_RELEASE_READBACK',
      defaultValue: false,
    ) &&
    bool.fromEnvironment(
      'VAULTAI_ENABLE_LINKED_INHERITANCE_READBACK_PROOF',
      defaultValue: false,
    );

class _MemoryTitleActionCancelled implements Exception {
  const _MemoryTitleActionCancelled();
}

const bool kEnableZkLegacyFileDeleteProof = bool.fromEnvironment(
  'VAULTAI_ENABLE_ZK_LEGACY_FILE_DELETE_PROOF',
  defaultValue: false,
);

const bool kEnableZkImportSessionActions = bool.fromEnvironment(
  'VAULTAI_ENABLE_ZK_IMPORT_SESSION_ACTIONS',
  defaultValue: false,
);

Future<String?> _promptForActionPin(BuildContext context, String title) async {
  return showDialog<String>(
    context: context,
    builder: (_) => ZkActionPinDialog(title: title),
  );
}

/// Reuse the existing PIN-only action dialog for a local security check.
Future<String?> promptForLocalSecurityCheckPin(BuildContext context) =>
    _promptForActionPin(context, 'Verify local password check');

Future<String?> promptForSensitiveWalletBackupPin(BuildContext context) =>
    _promptForActionPin(context, 'Prepare saved wallet secrets');

Future<String?> promptForSensitiveWalletBackupReadPin(BuildContext context) =>
    _promptForActionPin(context, 'View saved wallet secret');

class ZkActionPinDialog extends StatefulWidget {
  const ZkActionPinDialog({super.key, required this.title});

  final String title;

  @override
  State<ZkActionPinDialog> createState() => _ZkActionPinDialogState();
}

class _ZkActionPinDialogState extends State<ZkActionPinDialog> {
  final _controller = TextEditingController();
  final _formKey = GlobalKey<FormState>();

  @override
  void dispose() {
    _controller.clear();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: Form(
          key: _formKey,
          child: TextFormField(
            key: const Key('zk_action_pin_field'),
            controller: _controller,
            autofillHints: kIsWeb ? null : const <String>[],
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: 64,
            validator: (value) {
              final pin = value?.trim() ?? '';
              if (!RegExp(r'^\d{6,64}$').hasMatch(pin)) {
                return 'Enter your 6–64 digit PIN.';
              }
              return null;
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (!(_formKey.currentState?.validate() ?? false)) return;
              final pin = _controller.text.trim();
              _controller.clear();
              Navigator.pop(context, pin);
            },
            child: const Text('Continue'),
          ),
        ],
      );
}

Future<String> _zkActionProof(
  AppState app, String token, String pin,
) async {
  final handle = app.vaultHandle;
  if (handle == null || handle.isEmpty || app.sessionToken != token) {
    throw StateError('Vault verification is unavailable.');
  }
  final proof = await ZkAuthService(_zkHttpPost).verifyPinProof(
    vaultHandle: handle,
    pin: pin,
    sessionToken: token,
  );
  if (app.sessionToken != token || app.vaultHandle != handle) {
    throw StateError('Vault access changed during verification.');
  }
  return proof.token;
}

/// Ask for a fresh OPAQUE action proof without sending the entered PIN to the
/// server. Device-management callers must bind the proof to the vault/session
/// that was visible before the dialog opened.
Future<String?> requestZkDeviceActionProof(
  BuildContext context,
  AppState app,
  String token,
  String title,
) async {
  final vaultId = app.vaultId;
  final handle = app.vaultHandle;
  if (vaultId == null || handle == null || handle.isEmpty ||
      app.sessionToken != token) {
    throw StateError('Vault verification is unavailable. Sign in again.');
  }
  final pin = await _promptForActionPin(context, title);
  if (pin == null) return null;
  if (!context.mounted || app.sessionToken != token ||
      app.vaultId != vaultId || app.vaultHandle != handle) {
    throw StateError('Vault access changed during verification.');
  }
  final proof = await _zkActionProof(app, token, pin);
  if (!context.mounted || app.sessionToken != token ||
      app.vaultId != vaultId || app.vaultHandle != handle || proof.isEmpty) {
    throw StateError('Vault access changed during verification.');
  }
  return proof;
}

bool _privateBeneficiarySession(AppState app, String token) =>
    app.vaultHandle?.isNotEmpty == true &&
    ((kEnableZkBeneficiaryProof && kEnableZkBeneficiaryV2Pairing) ||
        kPrivateOnlyUnlockEnabled ||
        kEnableZkPendingBeneficiaryUpgrade ||
        hasSignedBeneficiaryOffer(token));

bool _privateLegacyInheritanceUnavailable(String token) =>
    kPrivateOnlyUnlockEnabled ||
    kSignedBeneficiaryClientEnabled ||
    hasSignedBeneficiaryOffer(token);

void _requireAvailableBeneficiaryOffer(AppState app, String token) {
  if (kSignedBeneficiaryClientEnabled &&
      app.vaultHandle?.isNotEmpty == true &&
      !hasSignedBeneficiaryOffer(token) &&
      !(kEnableZkBeneficiaryProof && kEnableZkBeneficiaryV2Pairing)) {
    throw StateError('Private inheritance access is unavailable for this vault.');
  }
}

/// Derive an older file key for one owner-approved read. Keep it out of the
/// vault-wide PIN and key caches; only the current file action holds it.
Future<SecretKey> _ephemeralLegacyContentKey({
  required AppState app,
  required String token,
  required String vaultId,
  required String pin,
  required bool Function() accessIsCurrent,
}) async {
  final name = app.vaultName;
  if (!accessIsCurrent() || name == null || app.vaultId != vaultId) {
    throw StateError('Vault access changed');
  }
  final meta = await _API.getVaultMeta(vaultName: name, authToken: token);
  if (!accessIsCurrent() || meta['vault_id'] != vaultId) {
    throw StateError('Vault access changed');
  }
  final salt = meta['pin_salt'];
  final iterations = meta['kdf_iterations'];
  if (salt is! String || salt.isEmpty || salt.length > 200 ||
      iterations is! int || iterations < 100000 || iterations > 2000000) {
    throw const FormatException('Older vault key metadata is unavailable');
  }
  final key = await _deriveVaultPbkdf2Key(
    pin: pin,
    pinSaltBase64: salt,
    iterations: iterations,
  );
  if (!accessIsCurrent()) throw StateError('Vault access changed');
  return key;
}

class _ZkActionPromptCancelled implements Exception {
  const _ZkActionPromptCancelled();
}

Future<({String? pin, String? zkProofToken})?> _beneficiaryCredential(
  BuildContext context,
  AppState app,
  String token,
) async {
  final handle = app.vaultHandle;
  _requireAvailableBeneficiaryOffer(app, token);
  if (hasSignedBeneficiaryOffer(token) && !kEnableZkBeneficiaryProof) {
    throw StateError('Private inheritance proof is unavailable in this build.');
  }
  if (kEnableZkBeneficiaryProof && handle != null && handle.isNotEmpty) {
    final proofToken = await resolveZkActionProof(
      promptForPrivateSession: _privateBeneficiarySession(app, token),
      promptPin: () => _promptForActionPin(
        context, 'Verify inheritance access',
      ),
      cachedPin: _VaultCrypto.currentPinOrThrow,
      verifyPin: (pin) => _zkActionProof(app, token, pin),
    );
    if (proofToken == null) return null;
    return (pin: null, zkProofToken: proofToken);
  }
  if (kEnableZkBeneficiaryProof && !kEnableLegacyAuthFallback) {
    throw StateError('Sign in again to verify beneficiary access.');
  }
  return (
    pin: await _VaultCrypto.currentPinOrThrow(),
    zkProofToken: null,
  );
}

// Requires backend VAULTAI_ZK_NEW_FILE_V2_ENABLED and file-v2 read/write.
// New-file upload is enabled only in coordinated builds.
const bool kEnableNewFileV2Upload = bool.fromEnvironment(
  'VAULTAI_ENABLE_NEW_FILE_V2_UPLOAD',
  defaultValue: false,
);

const bool kRequirePinFreeFileRoutes = bool.fromEnvironment(
  'VAULTAI_ENABLE_ZK_FILE_PIN_FREE_ONLY',
  defaultValue: false,
);

const bool kZkPrivateOnlyClientReady = kEnableZkPrivateChat &&
    kVerifierFreeZkRegistration &&
    kEnableFileV2UiRead &&
    kEnableNewFileV2Upload &&
    kRequirePinFreeFileRoutes &&
    kEnableKeylessSavedItemRead &&
    kEnableKeylessSavedItemWrite &&
    kEnableKeylessLegacySavedItemEdit &&
    kEnableKeylessLegacySavedItemRename &&
    kEnableKeylessLegacySavedItemDelete &&
    kEnableZkBeneficiaryProof &&
    kEnableZkBeneficiaryV2Pairing &&
    kEnableZkLegacyFileRename &&
    kEnableZkLegacyFileDeleteProof &&
    kEnableZkImportSessionActions;

// Wallet V2 remains opt-in until its client-held-key receive, creation,
// signing, owner migration, and backup paths are enabled together.
const bool kEnableWalletV2UiRead = bool.fromEnvironment(
  'VAULTAI_ENABLE_WALLET_V2_UI_READ',
  defaultValue: false,
);
const bool kEnableWalletV2UiCreate = bool.fromEnvironment(
  'VAULTAI_ENABLE_WALLET_V2_UI_CREATE',
  defaultValue: false,
) && kEnableWalletV2UiRead;
const bool kEnableWalletV2UiSend = bool.fromEnvironment(
  'VAULTAI_ENABLE_WALLET_V2_UI_SEND',
  defaultValue: false,
) && kEnableWalletV2UiRead;
const bool kEnableWalletV2UiMigration = bool.fromEnvironment(
  'VAULTAI_ENABLE_WALLET_V2_UI_MIGRATION',
  defaultValue: false,
);
// Completing an owner-verified wallet copy retires the older PIN-encrypted
// wallet row. Keep this separate from preparation and disabled by default.
const bool kEnableWalletV2UiRetirement = bool.fromEnvironment(
  'VAULTAI_ENABLE_WALLET_V2_UI_RETIREMENT',
  defaultValue: false,
) && kEnableWalletV2UiMigration && kEnableWalletV2UiSend;

// Copies older seed phrases, private keys and recovery phrases into locally
// verified MVK ciphertext. Existing records remain available.
const bool kEnableWalletBackupV2Preparation = bool.fromEnvironment(
  'VAULTAI_ENABLE_WALLET_BACKUP_V2_PREPARATION',
  defaultValue: false,
);

const bool kEnableWalletBackupV2Read = bool.fromEnvironment(
  'VAULTAI_ENABLE_WALLET_BACKUP_V2_READ',
  defaultValue: false,
);
// Generic saved-item retirement also reaches old seed phrases and keys.
// Keep that conversion separately off until the dedicated V2 backup copy and
// its reader have been reviewed for a full owner cutover.
const bool kEnableSensitiveWalletBackupItemRetire = bool.fromEnvironment(
  'VAULTAI_ENABLE_SENSITIVE_WALLET_BACKUP_ITEM_RETIRE',
  defaultValue: false,
) && kEnableWalletBackupV2Preparation && kEnableWalletBackupV2Read;

// A strict build must never fall back to a PIN-derived wallet callback. Keep
// this gate tied to the actual wallet and backup capabilities rather than a
// manual switch; the separate backend flags must be enabled for these routes.
const bool kPrivateWalletFeatureParityReady =
    kCryptoWalletEngineEnabled &&
    kEnableWalletV2UiRead &&
    kEnableWalletV2UiCreate &&
    kEnableWalletV2UiSend &&
    kEnableWalletV2UiMigration &&
    kEnableWalletV2UiRetirement &&
    kEnableWalletBackupV2Preparation &&
    kEnableWalletBackupV2Read &&
    kEnableSensitiveWalletBackupItemRetire &&
    kEnablePrivateLegacyStageOnDemand &&
    kEnableLegacyStageRecovery &&
    kEnablePrivateLegacyRetireOnDemand;

bool legacyAuthFallbackPermitted({
  required bool opaqueLookupMissed,
  required bool isHandle,
}) =>
    !kPrivateOnlyUnlockEnabled &&
    kEnableLegacyAuthFallback && opaqueLookupMissed && !isHandle;

Future<bool> verifyCurrentVaultPinForWallet(AppState app, String pin) async {
  final token = app.sessionToken;
  final vaultId = app.vaultId;
  final handle = app.vaultHandle;
  if (!app.unlocked || token == null || vaultId == null) return false;
  if (handle == null || handle.isEmpty) {
    // Explicit legacy migration builds may still hold a pre-ZK vault.
    if (!kEnableLegacyAuthFallback) return false;
    return _VaultCrypto.cachedPinFor(
          vaultId: vaultId,
          vaultName: app.vaultName ?? '',
        ) == pin;
  }
  try {
    await ZkAuthService(_zkHttpPost).verifyPinProof(
      vaultHandle: handle,
      pin: pin,
      sessionToken: token,
    );
  } on OpaqueAuthenticationFailed {
    return false;
  }
  return app.unlocked && app.sessionToken == token && app.vaultId == vaultId;
}

void authTimingDiagnosticPrint(
  String stage,
  Duration elapsed, {
  bool success = true,
  int? httpStatus,
}) {
  if (!kAuthTimingDiagnosticsEnabled) return;
  final statusPart = httpStatus == null ? '' : ' http_status=$httpStatus';
  // ignore: avoid_print
  print(
    '[auth-timing] stage=$stage '
    'elapsed_ms=${elapsed.inMilliseconds} '
    'success=$success$statusPart',
  );
}

const String kAuthDeviceSafeError =
    'Sign in could not be completed on this device. Please try again.';
const String kUnlockDeviceSafeError =
    'Unlock could not be completed on this device. Please try again.';

@visibleForTesting
bool shouldBypassPublicLandingForAuth({
  bool? isWeb,
  TargetPlatform? platform,
}) {
  final web = isWeb ?? kIsWeb;
  final target = platform ?? defaultTargetPlatform;
  return !web && target == TargetPlatform.android;
}

void debugAuthFailureTrace(
  String tag,
  Object error,
  StackTrace stack, {
  String? step,
}) {
  if (!kDebugMode) return;
  final prefix = step == null ? '' : ' step=$step';
  debugPrint('[$tag]$prefix type=${error.runtimeType}');
  debugPrintStack(label: '[$tag] stack', stackTrace: stack);
}

Future<void> main() async {
  if (kPrivateOnlyUnlockEnabled && !kZkPrivateOnlyClientReady) {
    throw StateError(
      'Private-only unlock requires private chat, V2 file read/upload, '
      'keyless saved-item read/write/edit/delete, and PIN-free action routes '
      'in the same build.',
    );
  }
  if (kPrivateOnlyUnlockEnabled && !kPrivateWalletFeatureParityReady) {
    throw StateError(
      'Private-only unlock requires PIN-free wallet access for every '
      'supported asset. This build does not yet provide it.',
    );
  }
  if (kReleaseMode && !backendBaseUrl.startsWith('https://')) {
    throw StateError(
      'BACKEND_BASE_URL must use https:// in release builds. '
      'Got "$backendBaseUrl". Rebuild with '
      '--dart-define=BACKEND_BASE_URL=https://your-api.example.com',
    );
  }

  if (kIsWeb) {
    web_plugins.setUrlStrategy(web_plugins.PathUrlStrategy());
  }

  late AppState appState;
  var appStateReady = false;

  runZonedGuarded(
    () {
      WidgetsFlutterBinding.ensureInitialized();
      AppleIapService.instance.initialize();

      Future<Widget> initializeApp() async {
        // A retry is offered only before the full app is mounted. Dispose a
        // failed attempt's notifier before installing the replacement.
        if (appStateReady) {
          appState.dispose();
          appStateReady = false;
        }

        String? webOrigin;
        try {
          if (kIsWeb) {
            webOrigin = Uri.base.origin;
          }
        } catch (_) {
          webOrigin = null;
        }
        vlog('boot', {
          'backendBaseUrl': backendBaseUrl,
          'kIsWeb': kIsWeb,
          'kReleaseMode': kReleaseMode,
          'webOrigin': webOrigin ?? '-',
        });

        // Must run before device-id creation: Keychain survives uninstall, so a
        // fresh install needs to purge stale identity/session records first.
        await NativeSecureStore.purgeIosKeychainAfterReinstallIfNeeded();
        final deviceId = await getOrCreateDeviceId();
        setApiClientDeviceId(deviceId);
        vlog('device-id-set', {
          'len': deviceId.length,
          'first8': deviceId.length >= 8 ? deviceId.substring(0, 8) : deviceId
        });

        appState = AppState();
        appStateReady = true;

        // Register ONE app-wide session-termination handler before
        // hydration so any coded 401 raised inside `hydrate()`'s
        // startup `/auth/me` call routes through this exact flow.
        // Idempotence lives in SessionTermination.instance itself;
        // this handler only knows how to clear state and navigate.
        appState.installSessionTerminationHandler();
        st.SessionTermination.instance.enablePeerTabListener();

        await appState.hydrate();

        return ChangeNotifierProvider.value(
          value: appState,
          child: AppReleaseControllerScope(
            // The release manifest (/release.json) is emitted by
            // scripts/build-web-release.* into build/web/ and served
            // from the SAME origin the web app itself was loaded from,
            // i.e. https://app.svaultai.com — NOT from the FastAPI
            // backend at https://api.svaultai.com. On web we resolve
            // against the current window origin; on mobile/desktop
            // Uri.base.origin is undefined so we keep backendBaseUrl.
            baseUrl: kIsWeb ? Uri.base.origin : backendBaseUrl,
            child: SvaultaiApp(),
          ),
        );
      }

      runApp(AppStartupGate(initialize: initializeApp));
    },
    (error, stack) {
      if (appStateReady && appState.handleApiException(error)) return;
      FlutterError.reportError(
        FlutterErrorDetails(exception: error, stack: stack),
      );
    },
  );
}

const String _kAppLocaleStorageKeyV1 = 'app_locale';
const String _kAppLocaleStorageKeyV2 = 'app_locale_v2';

/// Legacy KDF rotation sends the PIN to the server. OPAQUE vaults must never
/// enter that flow after a successful private unlock.
bool shouldRotateLegacyVaultKdfAfterUnlock(String? vaultHandle) =>
    vaultHandle == null || vaultHandle.isEmpty;

class AppState extends ChangeNotifier {
  AppState({
    Future<Map<String, dynamic>> Function(String token)? sessionValidator,
    Duration sessionCheckInterval = const Duration(seconds: 15),
  })  : _sessionValidator = sessionValidator ?? _defaultSessionValidator,
        _sessionCheckInterval = sessionCheckInterval;

  static Future<Map<String, dynamic>> _defaultSessionValidator(String token) =>
      VaultAIClient(baseUrl: backendBaseUrl).authMe(authToken: token);

  final Future<Map<String, dynamic>> Function(String token) _sessionValidator;
  final Duration _sessionCheckInterval;
  bool _disposed = false;
  bool _sessionForeground = true;
  bool _sessionMonitoringEnabled = false;
  int _sessionEpoch = 0;
  int _sessionProbeEpoch = 0;
  Timer? _sessionCheckTimer;
  Future<void>? _sessionCheckInFlight;
  bool _sessionCheckRequestedAfterPending = false;
  String? _checkingSessionToken;
  int? _checkingSessionEpoch;
  int? _checkingProbeEpoch;
  Future<void> _sessionPersistenceTail = Future<void>.value();
  bool _sessionVerificationBlocked = false;
  bool _sessionVerificationUnavailable = false;
  st.SessionTerminationCode? _signedOutCode;

  bool get sessionVerificationBlocked => _sessionVerificationBlocked;
  bool get sessionVerificationUnavailable => _sessionVerificationUnavailable;
  st.SessionTerminationCode? get signedOutCode => _signedOutCode;

  void installSessionTerminationHandler() {
    st.SessionTermination.instance.setHandler((event) async {
      if (_disposed ||
          !st.SessionTermination.instance.isCurrentTermination(event)) return;
      // clearSession removes private state synchronously before awaiting disk.
      // No delayed handler may navigate away from a newer successful login.
      await clearSession(signedOutCode: event.code);
    });
  }

  bool _isCurrentSession(String token, int epoch) =>
      !_disposed && sessionToken == token && _sessionEpoch == epoch;

  Future<void> _persistSessionMutation(
    Future<void> Function() action, {
    bool requireTokenOwnership = false,
    String? expectedToken,
  }) {
    // The local queue orders old cleanup before a newer local login's writes.
    // The named web lock extends this ordering across cooperating browser tabs.
    final operation = _sessionPersistenceTail.then((_) =>
        session_store.withSessionPersistenceLock((exclusive) async {
          if (requireTokenOwnership) {
            // Without a cross-tab lock, keep disk state rather than risk
            // deleting/relabeling the winning login in a different tab.
            if (kIsWeb && !exclusive) return;
            if (kIsWeb) {
              final prefs = await SharedPreferences.getInstance();
              await prefs.reload();
            }
            final stored = await NativeSecureStore.readString('session_token');
            if (stored != null && stored != expectedToken) return;
          }
          await action();
        }));
    _sessionPersistenceTail = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> _persistSessionIdentity(
      String key, String value, {required String token}) {
    final epoch = _sessionEpoch;
    return _persistSessionMutation(() async {
      if (!_isCurrentSession(token, epoch)) return;
      await NativeSecureStore.writeString(key, value);
    }, requireTokenOwnership: true, expectedToken: token);
  }

  void _stopSessionChecks() {
    _sessionCheckTimer?.cancel();
    _sessionCheckTimer = null;
  }

  void startSessionMonitoring() {
    _sessionMonitoringEnabled = true;
    _startSessionChecks();
  }

  void stopSessionMonitoring() {
    _sessionMonitoringEnabled = false;
    _stopSessionChecks();
  }

  void _startSessionChecks() {
    _stopSessionChecks();
    if (_disposed ||
        !_sessionMonitoringEnabled ||
        !_sessionForeground ||
        sessionToken == null) return;
    _sessionCheckTimer = Timer.periodic(_sessionCheckInterval, (_) {
      unawaited(validateCurrentSession());
    });
  }

  /// Keep the existing unlock context when backgrounding; the privacy gate
  /// covers private routes until the existing bearer is validated on resume.
  /// A picker may continue using its existing keys and completes normally.
  void sessionLifecycleChanged(AppLifecycleState state) {
    if (_disposed || sessionToken == null) return;
    if (state == AppLifecycleState.inactive) return;
    if (state != AppLifecycleState.resumed) {
      _sessionForeground = false;
      _sessionProbeEpoch++;
      _stopSessionChecks();
      _sessionVerificationBlocked = true;
      _sessionVerificationUnavailable = false;
      notifyListeners();
      return;
    }
    _sessionForeground = true;
    _startSessionChecks();
    unawaited(validateCurrentSession());
  }

  /// Foreground liveness checks never turn an unknown authorization response,
  /// timeout, or network failure into logout. Resume stays quarantined until
  /// a successful validation, with retry and the saved token retained.
  Future<void> validateCurrentSession() {
    final token = sessionToken;
    if (_disposed ||
        !_sessionForeground ||
        token == null ||
        _activeNativePickerCount > 0) return Future<void>.value();
    final pending = _sessionCheckInFlight;
    if (pending != null) {
      if (_checkingSessionToken != token ||
          _checkingSessionEpoch != _sessionEpoch ||
          _checkingProbeEpoch != _sessionProbeEpoch) {
        _sessionCheckRequestedAfterPending = true;
      }
      return pending;
    }
    final epoch = _sessionEpoch;
    final probeEpoch = _sessionProbeEpoch;
    _checkingSessionToken = token;
    _checkingSessionEpoch = epoch;
    _checkingProbeEpoch = probeEpoch;
    if (_sessionVerificationBlocked && _sessionVerificationUnavailable) {
      _sessionVerificationUnavailable = false;
      notifyListeners();
    }
    final operation = _validateCapturedSession(token, epoch, probeEpoch);
    _sessionCheckInFlight = operation;
    return operation.whenComplete(() {
      if (!identical(_sessionCheckInFlight, operation)) return;
      _sessionCheckInFlight = null;
      _checkingSessionToken = null;
      _checkingSessionEpoch = null;
      _checkingProbeEpoch = null;
      if (_sessionCheckRequestedAfterPending) {
        _sessionCheckRequestedAfterPending = false;
        unawaited(validateCurrentSession());
      }
    });
  }

  Future<void> _validateCapturedSession(
      String token, int epoch, int probeEpoch) async {
    try {
      final me =
          await _sessionValidator(token).timeout(const Duration(seconds: 8));
      if (!_isCurrentSession(token, epoch) ||
          !_sessionForeground ||
          _sessionProbeEpoch != probeEpoch) return;
      final validatedVaultId = me['vault_id']?.toString();
      if (validatedVaultId == null ||
          validatedVaultId.isEmpty ||
          (vaultId != null && vaultId != validatedVaultId)) {
        throw const FormatException('Invalid session validation response');
      }
      vaultId = validatedVaultId;
      final name = me['vault_name']?.toString().trim();
      if (name != null && name.isNotEmpty) {
        vaultName = name;
        lastVaultName = name;
      }
      final display = me['display_username']?.toString();
      if (display != null && display.isNotEmpty) displayName = display;
      final handle = me['vault_handle']?.toString().trim();
      if (handle != null && handle.isNotEmpty) vaultHandle = handle;
      authed = true;
      _signedOutCode = null;
      _sessionVerificationBlocked = false;
      _sessionVerificationUnavailable = false;
      notifyListeners();
      await _persistSessionMutation(() async {
        if (!_isCurrentSession(token, epoch)) return;
        await NativeSecureStore.deleteString('session_signed_out_code');
        if (name != null && name.isNotEmpty) {
          await NativeSecureStore.writeString('last_vault_name', name);
        }
        if (display != null && display.isNotEmpty) {
          await NativeSecureStore.writeString('last_display_name', display);
        }
        if (handle != null && handle.isNotEmpty) {
          await NativeSecureStore.writeString('last_vault_handle', handle);
        }
      }, requireTokenOwnership: true, expectedToken: token);
    } catch (error) {
      if (!_isCurrentSession(token, epoch)) return;
      if (error is SessionTerminatedException) {
        final scope = error.requestScope;
        if (!error.handledBySessionCore &&
            scope != null &&
            st.SessionTermination.instance.isCurrentRequest(scope)) {
          await st.SessionTermination.instance
              .handle(error.code, request: scope);
        }
        return;
      }
      if (error is DeviceNotTrustedException &&
          error.requestScope != null &&
          st.SessionTermination.instance
              .isCurrentRequest(error.requestScope!)) {
        await st.SessionTermination.instance.handle(
            st.SessionTerminationCode.revoked,
            request: error.requestScope);
        return;
      }
      if (_sessionVerificationBlocked &&
          _sessionForeground &&
          _sessionProbeEpoch == probeEpoch) {
        _sessionVerificationUnavailable = true;
        notifyListeners();
      }
    }
  }

  void requestSignInAfterTermination() {
    _signedOutCode = null;
    final epoch = _sessionEpoch;
    unawaited(_persistSessionMutation(() async {
      if (_disposed || _sessionEpoch != epoch) return;
      await NativeSecureStore.deleteString('session_signed_out_code');
    }, requireTokenOwnership: true, expectedToken: null));
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _clearLegacySavedItemReadSession();
    _clearLegacyFileReadSession();
    ZkPinFreeItemReadSession.instance.clear();
    ZkPinFreeFileSession.instance.clear();
    _sessionEpoch++;
    _sessionProbeEpoch++;
    _sessionCheckRequestedAfterPending = false;
    _stopSessionChecks();
    _stopInactivityWatch();
    super.dispose();
  }

  bool authed = false;

  // Per-file in-flight state. The chat card widgets watch AppState so
  // they can render a spinner + disable the button while a fetch is
  // running, and reject a second tap on the same file. Keeping this on
  // AppState (rather than local widget state) is deliberate — the file
  // list card is rebuilt whenever the chat message list changes, so
  // local state would be lost between rebuilds.
  final Set<String> _viewInFlight = <String>{};
  final Set<String> _downloadInFlight = <String>{};

  bool isFileViewInFlight(String fileId) => _viewInFlight.contains(fileId);
  bool isFileDownloadInFlight(String fileId) =>
      _downloadInFlight.contains(fileId);
  bool isFileBusy(String fileId) =>
      _viewInFlight.contains(fileId) || _downloadInFlight.contains(fileId);

  /// Read-only snapshots of the current in-flight file ids, so
  /// widgets can pass them down without exposing mutable state.
  Set<String> get viewInFlightFileIds =>
      Set<String>.unmodifiable(_viewInFlight);
  Set<String> get downloadInFlightFileIds =>
      Set<String>.unmodifiable(_downloadInFlight);

  /// Returns true if this call registered the lock (i.e. the file was
  /// not already in-flight). A false return means a concurrent tap won
  /// — the caller MUST NOT proceed with the fetch.
  bool beginFileView(String fileId) {
    if (fileId.isEmpty) return false;
    if (_viewInFlight.contains(fileId)) return false;
    _viewInFlight.add(fileId);
    notifyListeners();
    return true;
  }

  void endFileView(String fileId) {
    if (fileId.isEmpty) return;
    if (_viewInFlight.remove(fileId)) notifyListeners();
  }

  bool beginFileDownload(String fileId) {
    if (fileId.isEmpty) return false;
    if (_downloadInFlight.contains(fileId)) return false;
    _downloadInFlight.add(fileId);
    notifyListeners();
    return true;
  }

  void endFileDownload(String fileId) {
    if (fileId.isEmpty) return;
    if (_downloadInFlight.remove(fileId)) notifyListeners();
  }

  void clearAllFileInFlight() {
    if (_viewInFlight.isEmpty && _downloadInFlight.isEmpty) return;
    _viewInFlight.clear();
    _downloadInFlight.clear();
    notifyListeners();
  }

  /// True while a Show more request for the file list is in flight.
  /// Kept as a single boolean because there is only one "current"
  /// paginated file list per chat session — the backend tracks the
  /// offset in its active-entity store.
  bool _showMoreFilesInFlight = false;
  bool get showMoreFilesInFlight => _showMoreFilesInFlight;

  bool beginShowMoreFiles() {
    if (_showMoreFilesInFlight) return false;
    _showMoreFilesInFlight = true;
    notifyListeners();
    return true;
  }

  void endShowMoreFiles() {
    if (!_showMoreFilesInFlight) return;
    _showMoreFilesInFlight = false;
    notifyListeners();
  }

  bool _hydrated = false;
  bool get hydrated => _hydrated;

  Locale? _appLocale;
  Locale? get appLocale => _appLocale;

  static String Function() deviceLanguageCodeResolver =
      _defaultDeviceLanguageCode;

  static String _defaultDeviceLanguageCode() {
    try {
      return WidgetsBinding.instance.platformDispatcher.locale.languageCode;
    } catch (_) {
      return 'en';
    }
  }

  Locale? get shellLocale {
    if (_appLocale == null) return null;
    if (kFullyLocalisedCodes.contains(_appLocale!.languageCode)) {
      return _appLocale;
    }
    return const Locale('en');
  }

  String get effectiveLanguageCode {
    final manual = _appLocale?.languageCode;
    if (manual != null && isSupportedLanguageCode(manual)) {
      return manual;
    }
    String? device;
    try {
      device = deviceLanguageCodeResolver();
    } catch (_) {
      device = null;
    }
    if (device != null && isSupportedLanguageCode(device)) {
      return device;
    }
    return 'en';
  }

  String get chatReplyLanguageCode {
    final manual = _appLocale?.languageCode;
    if (manual != null && isSupportedLanguageCode(manual)) {
      return manual;
    }
    return 'en';
  }

  Future<void> setAppLocale(Locale? value) async {
    if (value != null && !isSupportedLanguageCode(value.languageCode)) {
      return;
    }
    _appLocale = value;
    final sp = await SharedPreferences.getInstance();
    if (value == null) {
      await sp.remove(_kAppLocaleStorageKeyV2);
    } else {
      await sp.setString(_kAppLocaleStorageKeyV2, value.languageCode);
    }
    notifyListeners();
  }

  Future<void> _loadAppLocale() async {
    try {
      final sp = await SharedPreferences.getInstance();

      if (sp.containsKey(_kAppLocaleStorageKeyV1)) {
        await sp.remove(_kAppLocaleStorageKeyV1);
      }

      final tag = sp.getString(_kAppLocaleStorageKeyV2);
      if (tag != null && tag.isNotEmpty) {
        final parts = tag.split('-');
        final loc =
            parts.length == 1 ? Locale(parts[0]) : Locale(parts[0], parts[1]);
        if (isSupportedLanguageCode(loc.languageCode)) {
          _appLocale = loc;
        } else {
          await sp.remove(_kAppLocaleStorageKeyV2);
          _appLocale = null;
        }
      }
    } catch (_) {
      _appLocale = null;
    }
  }

  bool _unlocked = false;

  /// Return true only when the app state carries EVERY component of
  /// a valid unlock context for the current vault:
  ///   * a persisted ``_unlocked`` flag from a successful PIN
  ///     verification or ZK login
  ///   * an authenticated session (``authed == true``)
  ///   * a concrete ``vaultId`` and ``vaultName`` (so we know which
  ///     vault the unlock applies to)
  ///   * a live entry in the process-local key cache for that
  ///     exact (``vaultId``, ``vaultName``) pair (so a subsequent
  ///     chat encrypt can succeed)
  ///
  /// The 2026-07-20 desync had ``_unlocked == true`` while the key
  /// cache had already been cleared (or was keyed under a stale
  /// ``vaultName``): every chat request then tripped
  /// ``InvalidVaultUnlockException`` on the backend but the UI still
  /// showed "unlocked". This getter closes that gap by refusing to
  /// report unlocked when the invariant is violated. Any code that
  /// clears the key cache no longer needs to remember to also flip
  /// ``_unlocked`` — the getter derives the truth.
  bool get unlocked {
    if (!_unlocked) return false;
    if (!authed) return false;
    final vId = vaultId;
    final vName = _vaultName;
    if (vId == null || vName == null) return false;
    if (kPrivateOnlyUnlockEnabled) {
      return vaultHandle != null &&
          vaultHandle!.isNotEmpty &&
          zk_mvk_store.ZkActiveMvk.current() != null &&
          zk_mvk_store.ZkActiveMvk.currentVaultId() == vId &&
          zk_mvk_store.ZkActiveMvk.currentVaultHandle() == vaultHandle &&
          zk_sk_store.ZkActiveSkVault.current() != null &&
          zk_sk_store.ZkActiveSkVault.currentVaultId() == vId &&
          VaultCryptoRegistry.current == null &&
          !_VaultCrypto.hasKeyFor(vaultId: vId, vaultName: vName) &&
          _VaultCrypto.cachedPinFor(vaultId: vId, vaultName: vName) == null;
    }
    if (!_VaultCrypto.hasKeyFor(vaultId: vId, vaultName: vName)) return false;
    return true;
  }

  set unlocked(bool value) {
    if (!value) {
      ZkPinFreeItemReadSession.instance.lock();
      _clearLegacySavedItemReadSession();
      _clearLegacyFileReadSession();
      // The lock transition itself must discard the PIN and derived keys.
      // Callers cannot be trusted to remember a separate cache clear, and
      // even a repeated lock must not retain credentials from a failed
      // unlock attempt. A later PIN entry installs a fresh context.
      _VaultCrypto.clearAllCachedCredentials();
      VaultCryptoRegistry.clear(reason: 'vault_lock');
      // Also discard the ZK keys. Keep PrivateZkPinTransportSession bound to
      // the current session so it still blocks legacy PIN HTTP while locked.
      zk_mvk_store.ZkActiveMvk.clear();
      zk_sk_store.ZkActiveSkVault.clear();
    }
    if (_unlocked == value) return;
    _unlocked = value;
    if (value) {
      _startInactivityWatch();
    } else {
      _stopInactivityWatch();
    }
  }

  static const Duration _kInactivityTimeout = Duration(minutes: 10);
  Timer? _inactivityTimer;
  DateTime _lastActivityAt = DateTime.now();

  final List<bool Function()> _keepAliveProbes = [];
  final List<bool Function()> _storeInterruptionProbes = [];

  void registerStoreInterruptionProbe(bool Function() probe) {
    if (!_storeInterruptionProbes.contains(probe)) {
      _storeInterruptionProbes.add(probe);
    }
  }

  void unregisterStoreInterruptionProbe(bool Function() probe) {
    _storeInterruptionProbes.remove(probe);
  }

  /// Store UI must not interrupt ongoing work. This is separate from the
  /// inactivity timeout: choosing a dashboard tab must not keep a vault open.
  bool get storeInterruptionAllowed {
    // Native store UI is disabled in this web release. Keep its preserved
    // billing service untouched; dashboard and file operations still gate
    // the shared interruption wrapper without initializing a store adapter.
    if (_hasActiveKeepAlive() || _viewInFlight.isNotEmpty ||
        _downloadInFlight.isNotEmpty) {
      return false;
    }
    for (final probe in _storeInterruptionProbes) {
      try {
        if (probe()) {
          return false;
        }
      } catch (_) {
        return false;
      }
    }
    return true;
  }

  // Native document/photo/camera pickers temporarily hand control to an
  // Apple-owned view controller. A user can legitimately spend longer than
  // the inactivity timeout choosing a file. Keep the unlock context alive
  // only for the lifetime of that trusted picker future; normal app
  // backgrounding remains subject to the existing inactivity lock.
  int _activeNativePickerCount = 0;

  final List<void Function()> _shutdownHooks = [];

  String? sessionToken;

  /// One-time inheritance device-enrollment token minted after
  /// credential reveal. When present, the next successful login on
  /// the inherited account should POST it to
  /// ``/inheritance/device/consume`` to trust the current device
  /// without waiting for another approver.
  String? pendingInheritanceDeviceToken;

  String? vaultId;

  /// The human owner's visible name — an optional, human-facing
  /// label for the person who owns this vault (e.g. "Chosen
  /// Abdullahi"). Persisted as ``last_display_name`` through
  /// NativeSecureStore on native builds. Shown in the profile /
  /// account menu.
  ///
  /// This is NOT the vault name and NOT the AI's name — those are
  /// carried by [vaultName]. If missing at render time, UI
  /// surfaces use a neutral human-facing fallback like "Account".
  String? displayName;

  /// Deterministic hidden vault handle (``VLT-XXXX-...``) — the ZK
  /// backend lookup identifier. Populated at signup + login. Used
  /// by unlock-flow re-derivation and by inheritance / crypto-cache
  /// operations that need the stable internal identity. NEVER
  /// shown to the user. Distinct from [vaultName], which is the
  /// product-facing identity.
  String? vaultHandle;

  String? lastVaultName;
  Stopwatch? _pendingSuccessfulLoginTiming;

  String? _vaultName;
  String? get vaultName => _vaultName;
  set vaultName(String? value) {
    final prev = _vaultName;
    _vaultName = value;
    final currentVaultId = vaultId;

    vlog('appstate.vaultName.set', {
      'prev': prev,
      'next': value,
      'rebind': prev != value,
      'vault_id': currentVaultId,
    });
    if (currentVaultId == null) return;
    if (prev != null && prev != value) {
      vlog('appstate.vaultName.rebind-clears-cache', {
        'vault_id': currentVaultId,
        'prev': prev,
        'next': value,
      });
      _VaultCrypto.clearCache(currentVaultId);
    }
    if (value != null) {
      _VaultCrypto.setActiveVault(vaultId: currentVaultId, vaultName: value);
    }
  }

  int pinAttempts = 0;
  DateTime? lockoutUntil;
  String? lockMessage;

  int loginCount = 0;
  String? _loginInventoryToken;
  String? _loginInventoryVaultName;
  int cardCount = 0;
  int idCount = 0;
  int fileCount = 0;

  int storageUsedBytes = 0;
  int storageLimitBytes = kVaultStorageLimitBytes;

  int storagePendingBytes = 0;

  int billingEffectiveLimitBytes = 0;
  int billingBlockCount = 0;
  int billingPurchasedBytes = 0;
  int billingIncludedBytes = 0;

  BillingLoadState billingLoadState = BillingLoadState.initial;

  String? billingLoadError;

  int _billingRefreshSeq = 0;
  int _billingRefreshLatestApplied = 0;

  bool get isBillingLoaded => billingLoadState == BillingLoadState.loaded;

  bool get isBillingLoading =>
      billingLoadState == BillingLoadState.initial ||
      billingLoadState == BillingLoadState.loading;

  bool get isBillingError => billingLoadState == BillingLoadState.error;

  int get effectiveStorageLimitBytes {
    if (billingEffectiveLimitBytes > 0) return billingEffectiveLimitBytes;
    if (storageLimitBytes > 0) return storageLimitBytes;
    return kVaultStorageLimitBytes;
  }

  String get planLabel {
    if (billingBlockCount > 0 && billingPurchasedBytes > 0) {
      return '${formatBytes(billingPurchasedBytes)} Storage Plan';
    }
    return 'Free Vault Plan';
  }

  /// Crypto Vault is a paid-tier feature. The same rule is applied on
  /// the backend (`user_tier=="upgraded"` in
  /// vault_chat_crypto_data.populate_crypto_delegated_card_data) and on
  /// the destination page (`_buildCryptoVaultSection.isKnownNotUpgraded`).
  /// Chat cards, follow-up dispatch, and the direct route all consult
  /// this getter to keep the entitlement enforcement in one place.
  bool get isCryptoEntitled =>
      billingBlockCount > 0 && billingPurchasedBytes > 0;

  int uploadSafetyCapBytes = 100 * 1024 * 1024;

  VaultRecoveryInfo? recoveryInfo;

  List<Map<String, dynamic>> availableVaults = [];

  List<Map<String, dynamic>> notifications = [];
  int unreadNotificationCount = 0;

  Future<void> refreshNotifications() async {
    final token = sessionToken;
    if (token == null) return;
    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final result = await client.listNotifications(authToken: token);
      final raw = result['notifications'];
      notifications = raw is List
          ? raw
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList()
          : <Map<String, dynamic>>[];
      unreadNotificationCount = (result['unread_count'] as num?)?.toInt() ?? 0;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> markNotificationRead(int? notificationId) async {
    final token = sessionToken;
    if (token == null) return;
    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      await client.markNotificationRead(
        notificationId: notificationId,
        authToken: token,
      );
      await refreshNotifications();
    } catch (_) {}
  }

  Future<void> refreshAvailableVaults() async {
    final token = sessionToken;
    if (token == null) return;
    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final result = await client.listMyVaults(authToken: token);
      final raw = result['vaults'];
      if (raw is List) {
        availableVaults = raw
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList();
      } else {
        availableVaults = [];
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> requestSwitchVault(
      String newVaultName, BuildContext context) async {
    final currentVaultId = vaultId;
    if (currentVaultId == null) return;
    if (newVaultName == vaultName) return;

    PrivateZkPinTransportSession.clear();

    perf_cache.clearCacheOnVaultSwitch(currentVaultId, null);

    _VaultCrypto.clearCache(currentVaultId);
    vaultName = newVaultName;
    unlocked = false;
    pinAttempts = 0;
    lockoutUntil = null;
    notifyListeners();

    if (context.mounted) {
      Navigator.pushNamedAndRemoveUntil(context, '/pin', (route) => false);
    }
  }

  bool handleApiException(Object error) {
    if (error is ClientUpgradeRequiredException) {
      rootScaffoldMessengerKey.currentState?.clearSnackBars();
      rootScaffoldMessengerKey.currentState?.showSnackBar(
        const SnackBar(content: Text(ClientUpgradeRequiredException.message)),
      );
      return true;
    }
    if (error is VaultFrozenException) {
      lockMessage = error.message;
      unlocked = false;
      if (vaultId != null) _VaultCrypto.clearCache(vaultId!);
      notifyListeners();
      rootNavigatorKey.currentState?.pushNamedAndRemoveUntil(
        '/vault-frozen',
        (_) => false,
      );
      return true;
    }
    if (error is VaultLockedException) {
      lockMessage = error.message;
      unlocked = false;
      if (vaultId != null) _VaultCrypto.clearCache(vaultId!);
      notifyListeners();
      rootNavigatorKey.currentState?.pushNamedAndRemoveUntil(
        '/pin',
        (_) => false,
      );
      return true;
    }

    if (error is InvalidVaultUnlockException) {
      lockMessage = error.message;
      unlocked = false;
      if (vaultId != null) _VaultCrypto.clearCache(vaultId!);
      notifyListeners();
      rootScaffoldMessengerKey.currentState?.clearSnackBars();
      rootScaffoldMessengerKey.currentState?.showSnackBar(
        SnackBar(content: Text(error.message)),
      );
      rootNavigatorKey.currentState?.pushNamedAndRemoveUntil(
        '/pin',
        (_) => false,
      );
      return true;
    }
    // 2026-07-22 typed crypto-context mismatch (server 400 "Invalid
    // PIN or corrupted data"). The session and unlock are both
    // intact — the client's ciphertext just did not decrypt under
    // the server's current key. NEVER clear the session, NEVER
    // navigate away, NEVER show "Incorrect PIN". Callers (chat send
    // paths) surface a typed snackbar and preserve the input. If a
    // caller propagates this to the generic error boundary we just
    // return true so no other handler misinterprets it.
    if (error is CryptoContextMismatchException) {
      rootScaffoldMessengerKey.currentState?.clearSnackBars();
      rootScaffoldMessengerKey.currentState?.showSnackBar(
        SnackBar(content: Text(error.message)),
      );
      return true;
    }
    // 2026-07-22 typed 401 invalid_pin. The session is fine; the
    // supplied PIN just didn't match. Do NOT clear the session or
    // navigate; the caller (usually PinGatePage._submit) already
    // surfaces its own PIN-specific error. Returning true here
    // suppresses the generic error boundary — the caller UX owns
    // the message.
    if (error is StaleSessionResponseException) return true;
    if (error is PinInvalidException) {
      lockMessage = error.message;
      notifyListeners();
      return true;
    }
    // 2026-07-22 (2) REVIEW-GATE FIX. Every 401 the api_client
    // couldn't positively classify as a session-termination code
    // or as invalid_pin arrives here. **HTTP 401 alone is NOT
    // proof that the session expired.** Surface a generic,
    // retryable authorization error and do NOT clear the session.
    // The only paths that may clear the session are the four
    // explicit session-termination codes handled above via
    // [SessionTerminatedException].
    if (error is ApiAuthorizationException) {
      rootScaffoldMessengerKey.currentState?.clearSnackBars();
      rootScaffoldMessengerKey.currentState?.showSnackBar(
        SnackBar(content: Text(error.message)),
      );
      return true;
    }
    if (error is AuthExpiredException) {
      if (!authed && !unlocked) {
        return false;
      }
      lockMessage = error.message;
      unlocked = false;
      authed = false;
      if (vaultId != null) _VaultCrypto.clearCache(vaultId!);

      clearSession(keepLastVaultName: true);
      notifyListeners();
      rootScaffoldMessengerKey.currentState?.showSnackBar(
        SnackBar(content: Text(error.message)),
      );
      rootNavigatorKey.currentState?.pushNamedAndRemoveUntil(
        lastVaultName != null ? '/unlock' : '/login',
        (_) => false,
      );
      return true;
    }

    // Coded 401 from the backend's session-revocation layer
    // (Step B.3/B.4). Note: api_client already funnelled the code
    // into SessionTermination.instance.handle() before throwing, so
    // reaching here means the app-registered handler (installed in
    // main()) is doing the actual clearSession + navigation. This
    // branch exists so any caller that catches the exception via
    // handleApiException also returns `true` (handled), and to be
    // idempotent if a stray SessionTerminatedException surfaces
    // outside the api layer.
    if (error is SessionTerminatedException) {
      return true;
    }

    if (error is DeviceNotTrustedException) {
      final scope = error.requestScope;
      if (scope != null &&
          !st.SessionTermination.instance.isCurrentRequest(scope)) {
        return true;
      }
      final activeDeviceId = apiClientDeviceId() ?? '';
      final activeDeviceIdPrefix = activeDeviceId.length >= 8
          ? activeDeviceId.substring(0, 8)
          : activeDeviceId;
      // Single-active-device model (2026-07-20): a device_not_trusted
      // or device_revoked response from any protected endpoint means
      // this browser's session is no longer valid — either it was
      // never trusted in the first place, or a fresh login on another
      // device revoked it. Drop the local session and route straight
      // to the login screen. The legacy /device-pending waiting-period
      // flow is bypassed for normal login.
      vlog('handleApiException.device_not_trusted', {
        'status': error.status,
        'backend_device_id': error.deviceId ?? '-',
        'active_device_id_prefix': activeDeviceIdPrefix,
        'message': error.message,
        'route_target': '/auth',
      });
      clearSession(keepLastVaultName: true);
      notifyListeners();
      rootScaffoldMessengerKey.currentState?.clearSnackBars();
      rootScaffoldMessengerKey.currentState?.showSnackBar(
        SnackBar(content: Text(error.message)),
      );
      rootNavigatorKey.currentState?.pushNamedAndRemoveUntil(
        '/auth',
        (_) => false,
      );
      return true;
    }
    return false;
  }

  void resetInactivityTimer() {
    if (!_unlocked) return;
    final now = DateTime.now();
    if (now.difference(_lastActivityAt).inMilliseconds < 1000) return;
    _lastActivityAt = now;
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(_kInactivityTimeout, _onInactivityExpired);
  }

  void _startInactivityWatch() {
    _lastActivityAt = DateTime.now();
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(_kInactivityTimeout, _onInactivityExpired);
  }

  void _stopInactivityWatch() {
    _inactivityTimer?.cancel();
    _inactivityTimer = null;
  }

  void registerKeepAliveProbe(bool Function() probe) {
    if (_keepAliveProbes.contains(probe)) return;
    _keepAliveProbes.add(probe);
  }

  void unregisterKeepAliveProbe(bool Function() probe) {
    _keepAliveProbes.remove(probe);
  }

  Future<T> runWithNativePickerKeepAlive<T>(Future<T> Function() action) async {
    _activeNativePickerCount += 1;
    resetInactivityTimer();
    try {
      return await action();
    } finally {
      _activeNativePickerCount = math.max(0, _activeNativePickerCount - 1);
      resetInactivityTimer();
      if (_activeNativePickerCount == 0 &&
          _sessionForeground &&
          _sessionVerificationBlocked) {
        unawaited(validateCurrentSession());
      }
    }
  }

  void registerShutdownHook(void Function() hook) {
    if (_shutdownHooks.contains(hook)) return;
    _shutdownHooks.add(hook);
  }

  void unregisterShutdownHook(void Function() hook) {
    _shutdownHooks.remove(hook);
  }

  bool _hasActiveKeepAlive() {
    if (_activeNativePickerCount > 0) return true;
    for (final probe in _keepAliveProbes) {
      try {
        if (probe()) return true;
      } catch (_) {}
    }
    return false;
  }

  void _runShutdownHooks() {
    for (final hook in [..._shutdownHooks]) {
      try {
        hook();
      } catch (_) {}
    }
  }

  @visibleForTesting
  bool shouldLockOnInactivityExpiry() {
    if (!_unlocked) return false;
    if (_hasActiveKeepAlive()) return false;
    return true;
  }

  void _onInactivityExpired() {
    if (!_unlocked) return;
    if (_hasActiveKeepAlive()) {
      _inactivityTimer?.cancel();
      _inactivityTimer = Timer(_kInactivityTimeout, _onInactivityExpired);
      return;
    }
    lockMessage = 'Vault locked due to inactivity.';
    if (vaultId != null) _VaultCrypto.clearCache(vaultId!);
    unlocked = false;
    notifyListeners();

    final messengerState = rootScaffoldMessengerKey.currentState;
    String localised = 'Vault locked due to inactivity.';
    final ctx = messengerState?.context;
    if (ctx != null) {
      try {
        localised = AppLocalizations.of(ctx).errorInactivityLocked;
      } catch (_) {}
    }
    messengerState?.showSnackBar(
      SnackBar(content: Text(localised)),
    );
    rootNavigatorKey.currentState?.pushNamedAndRemoveUntil(
      '/pin',
      (_) => false,
    );
  }

  void applyBackendStats(Map<String, dynamic> stats) {
    // The server cannot classify encrypted item types. Once this session's
    // inventory has been decrypted, use the same login rows as the Logins
    // page instead of letting the legacy-only statistic replace that count.
    if (_loginInventoryToken == null || _loginInventoryToken != sessionToken ||
        _loginInventoryVaultName != vaultName) {
      loginCount = (stats['login_count'] as num?)?.toInt() ?? loginCount;
    }
    cardCount = (stats['card_count'] as num?)?.toInt() ?? cardCount;
    idCount = (stats['id_count'] as num?)?.toInt() ?? idCount;
    fileCount = (stats['file_count'] as num?)?.toInt() ?? fileCount;
    storageUsedBytes =
        (stats['storage_used_bytes'] as num?)?.toInt() ?? storageUsedBytes;
    storageLimitBytes =
        (stats['storage_limit_bytes'] as num?)?.toInt() ?? storageLimitBytes;
    storagePendingBytes =
        (stats['storage_pending_bytes'] as num?)?.toInt() ?? 0;
    uploadSafetyCapBytes =
        (stats['upload_safety_cap_bytes'] as num?)?.toInt() ??
            uploadSafetyCapBytes;
    notifyListeners();
  }

  void applyLoginInventoryCount(
    Iterable<VaultLoginItem> items, {
    required String authToken,
    required String requestVaultName,
  }) {
    if (!unlocked || sessionToken != authToken ||
        vaultName != requestVaultName) return;
    _loginInventoryToken = authToken;
    _loginInventoryVaultName = requestVaultName;
    loginCount = items.where((item) => isLoginLikeType(item.itemType)).length;
    notifyListeners();
  }

  Future<void> hydrate() async {
    ZkPinFreeItemReadSession.instance.clear();
    ZkPinFreeFileSession.instance.clear();
    final epoch = _sessionEpoch;
    final sp = await SharedPreferences.getInstance();
    // Older web builds stored auth identity in localStorage. Web sessions now
    // live only in memory, so forget those values before reading restore state.
    await NativeSecureStore.clearPreviouslySavedWebAuth();
    final savedToken = await NativeSecureStore.readString('session_token');
    final savedName = await NativeSecureStore.readString('last_vault_name');
    final persistedDisplay =
        await NativeSecureStore.readString('last_display_name') ??
            sp.getString('last_display_username');
    final persistedName = savedName ??
        sp.getString('last_canonical_username') ??
        sp.getString('last_vault_ai_name');
    var persistedHandle =
        await NativeSecureStore.readString('last_vault_handle');
    if (persistedHandle == null || persistedHandle.isEmpty) {
      persistedHandle = await legacy_adopt.readCachedVaultHandle();
    }
    final signedOutCode = st.parseSessionTerminationCode(
        await NativeSecureStore.readString('session_signed_out_code'));
    await _loadAppLocale();
    // A login may complete while disk hydration is pending. It owns the state.
    if (_disposed || _sessionEpoch != epoch) return;
    lastVaultName = savedName;
    if (persistedDisplay != null && persistedDisplay.isNotEmpty) {
      displayName = persistedDisplay;
    }
    if (persistedName != null && persistedName.isNotEmpty) {
      vaultName = persistedName;
      lastVaultName = persistedName;
    }
    if (persistedHandle != null && persistedHandle.isNotEmpty) {
      vaultHandle = persistedHandle;
    }
    _signedOutCode = signedOutCode;
    _hydrated = true;
    sessionToken =
        savedToken != null && savedToken.isNotEmpty ? savedToken : null;
    if (sessionToken != null) {
      st.SessionTermination.instance.bindSession(sessionToken!);
      _sessionVerificationBlocked = true;
      _sessionVerificationUnavailable = false;
    }
    if (_disposed || _sessionEpoch != epoch) return;
    // Identity migration uses the same storage queue as login/logout, so an
    // old startup task cannot overwrite a subsequently established session.
    await _persistSessionMutation(() async {
      if (_disposed || _sessionEpoch != epoch) return;
      if (persistedDisplay != null && persistedDisplay.isNotEmpty) {
        await NativeSecureStore.writeString(
            'last_display_name', persistedDisplay);
      }
      if (persistedName != null && persistedName.isNotEmpty) {
        await NativeSecureStore.writeString('last_vault_name', persistedName);
      }
      if (persistedHandle != null && persistedHandle.isNotEmpty) {
        await NativeSecureStore.writeString(
            'last_vault_handle', persistedHandle);
      }
      await sp.remove('last_display_username');
      await sp.remove('last_canonical_username');
      await sp.remove('last_vault_ai_name');
    }, requireTokenOwnership: true, expectedToken: savedToken);
    if (_disposed || _sessionEpoch != epoch) return;
    if (sessionToken != null) await validateCurrentSession();
    if (_disposed || _sessionEpoch != epoch) return;
    _hydrated = true;
    _startSessionChecks();
    notifyListeners();
  }

  Future<void> setSession({
    required String token,
    required String vaultIdValue,
    required String vaultNameValue,
    String? displayNameValue,
    String? vaultHandleValue,
    bool pinFreeLegacyItemRead = false,
    bool pinFreeLegacyFileList = false,
    bool pinFreeLegacyFileDownload = false,
  }) async {
    // Bind before the first await. Late responses/cleanup from an old login
    // cannot revoke, resurrect, or overwrite this replacement session.
    PrivateZkPinTransportSession.clear();
    _clearLegacySavedItemReadSession();
    _clearLegacyFileReadSession();
    final epoch = ++_sessionEpoch;
    _sessionProbeEpoch++;
    st.SessionTermination.instance.bindSession(token);
    ZkPinFreeItemReadSession.instance.bind(
      sessionToken: token,
      offered: pinFreeLegacyItemRead && vaultHandleValue?.isNotEmpty == true,
    );
    ZkPinFreeFileSession.instance.bind(
      sessionToken: token,
      listOffered: pinFreeLegacyFileList &&
          vaultHandleValue?.isNotEmpty == true,
      downloadOffered: pinFreeLegacyFileDownload &&
          vaultHandleValue?.isNotEmpty == true,
    );
    _signedOutCode = null;
    _sessionVerificationBlocked = false;
    _sessionVerificationUnavailable = false;
    sessionToken = token;
    vaultId = vaultIdValue;
    vaultName = vaultNameValue;
    lastVaultName = vaultNameValue;
    if (vaultHandleValue != null && vaultHandleValue.isNotEmpty) {
      vaultHandle = vaultHandleValue;
    }
    if (displayNameValue != null && displayNameValue.isNotEmpty) {
      displayName = displayNameValue;
    }
    authed = true;
    _hydrated = true;
    await _persistSessionMutation(() async {
      if (!_isCurrentSession(token, epoch)) return;
      if (vaultHandleValue != null && vaultHandleValue.isNotEmpty) {
        await NativeSecureStore.writeString(
            'last_vault_handle', vaultHandleValue);
      }
      if (displayNameValue != null && displayNameValue.isNotEmpty) {
        await NativeSecureStore.writeString(
            'last_display_name', displayNameValue);
      }
      await NativeSecureStore.writeString('session_token', token);
      await NativeSecureStore.writeString('last_vault_name', vaultNameValue);
      await NativeSecureStore.deleteString('session_signed_out_code');
    });
    if (!_isCurrentSession(token, epoch)) return;
    _startSessionChecks();
    notifyListeners();
  }

  /// Adopt only additional offers for the current OPAQUE session. The server
  /// re-signs the same session ID after a fresh proof and readiness checks;
  /// rebinding locally discards responses still using the older bearer.
  Future<bool> adoptRefreshedFileOffers({
    required String expectedToken,
    required SecretKey expectedMvk,
    required Map<String, dynamic> response,
    required bool requestPrivateChat,
  }) async {
    if (!_isCurrentSession(expectedToken, _sessionEpoch) ||
        !authed || !unlocked || vaultHandle?.isNotEmpty != true ||
        !identical(zk_mvk_store.ZkActiveMvk.current(), expectedMvk)) {
      return false;
    }
    if (!validFileOfferRefresh(
      currentToken: expectedToken,
      response: response,
      requestPrivateChat: requestPrivateChat,
    )) {
      throw const FormatException('Invalid refreshed private file offers');
    }
    final renewedToken = response['session_token'] as String;
    if (renewedToken == expectedToken) return false;
    final privateOnly = PrivateZkPinTransportSession.active;
    _clearLegacySavedItemReadSession();
    _clearLegacyFileReadSession();
    final epoch = ++_sessionEpoch;
    _sessionProbeEpoch++;
    st.SessionTermination.instance.bindSession(renewedToken);
    ZkPinFreeItemReadSession.instance.bind(
      sessionToken: renewedToken, offered: true,
    );
    ZkPinFreeFileSession.instance.bind(
      sessionToken: renewedToken, listOffered: true,
      downloadOffered: true,
    );
    PrivateZkPinTransportSession.clear();
    if (privateOnly) PrivateZkPinTransportSession.bind(renewedToken);
    sessionToken = renewedToken;
    try {
      await _persistSessionMutation(() async {
        if (!_isCurrentSession(renewedToken, epoch)) return;
        await NativeSecureStore.writeString('session_token', renewedToken);
      }, requireTokenOwnership: true, expectedToken: expectedToken);
    } finally {
      if (_isCurrentSession(renewedToken, epoch)) {
        _startSessionChecks();
        notifyListeners();
        unawaited(validateCurrentSession());
      }
    }
    return _isCurrentSession(renewedToken, epoch);
  }

  Future<void> clearSession({
    bool keepLastVaultName = true,
    st.SessionTerminationCode? signedOutCode,
  }) async {
    PrivateZkPinTransportSession.clear();
    ZkPinFreeItemReadSession.instance.clear();
    ZkPinFreeFileSession.instance.clear();
    _clearLegacySavedItemReadSession();
    _clearLegacyFileReadSession();
    final departingToken = sessionToken;
    final epoch = ++_sessionEpoch;
    _sessionProbeEpoch++;
    _stopSessionChecks();
    st.SessionTermination.instance.clearSession();
    _sessionVerificationBlocked = false;
    _sessionVerificationUnavailable = false;
    _signedOutCode = signedOutCode;
    _pendingSuccessfulLoginTiming?.stop();
    _pendingSuccessfulLoginTiming = null;
    _runShutdownHooks();

    perf_cache.clearCacheOnLogout();

    try {
      CryptoChatLiveCache.instance.clear();
    } catch (_) {}
    // Clear the process-global active MVK BEFORE nulling session
    // fields. Any downstream write path (crypto send, upload, ZK
    // memory finalize) that races with logout will see current()
    // == null and fall through to legacy plaintext-refuse behavior.
    try {
      zk_mvk_store.ZkActiveMvk.clear();
      zk_sk_store.ZkActiveSkVault.clear();
    } catch (_) {}
    // Wipe the _VaultCrypto key cache slot for the vault we are
    // leaving. This drops both the derived key and the cached PIN
    // from process memory. Wiping BEFORE the session is nulled so
    // any concurrent access sees an empty cache rather than a stale
    // (vault_id, vault_name) hit.
    try {
      final leavingVaultId = vaultId;
      final leavingVaultName = vaultName;
      if (leavingVaultId != null && leavingVaultName != null) {
        _VaultCrypto._keyCache.remove(
          _VaultCrypto._ck(leavingVaultId, leavingVaultName),
        );
        _VaultCrypto._pinCache.remove(
          _VaultCrypto._ck(leavingVaultId, leavingVaultName),
        );
        _VaultCrypto._keyOrigin.remove(
          _VaultCrypto._ck(leavingVaultId, leavingVaultName),
        );
      }
      // 2026-07-22: clear the authoritative crypto context too. Any
      // subsequent unlock will install a fresh context; leaving the
      // previous context live across a session boundary is a
      // recipe for the exact TOCTOU class we just eliminated.
      VaultCryptoRegistry.clear(reason: 'clearSession');
    } catch (_) {}
    sessionToken = null;
    vaultId = null;
    loginCount = 0;
    _loginInventoryToken = null;
    _loginInventoryVaultName = null;
    vaultName = null;
    vaultHandle = null;
    displayName = null;
    authed = false;
    unlocked = false;
    if (kIsWeb || !keepLastVaultName) lastVaultName = null;
    // Hide private screens/keys immediately; persistent cleanup is serialized
    // behind any existing write and before a replacement login's write.
    notifyListeners();
    await _persistSessionMutation(() async {
      if (_disposed || _sessionEpoch != epoch) return;
      await NativeSecureStore.deleteString('session_token');
      if (signedOutCode != null) {
        final wire = switch (signedOutCode) {
          st.SessionTerminationCode.superseded => 'session_superseded',
          st.SessionTerminationCode.expired => 'session_expired',
          st.SessionTerminationCode.revoked => 'session_revoked',
          st.SessionTerminationCode.invalid => 'invalid_session',
        };
        await NativeSecureStore.writeString('session_signed_out_code', wire);
      } else {
        await NativeSecureStore.deleteString('session_signed_out_code');
      }
      if (kIsWeb || !keepLastVaultName) {
        await NativeSecureStore.deleteString('last_vault_name');
        await NativeSecureStore.deleteString('last_vault_handle');
        await NativeSecureStore.deleteString('last_display_name');
        final sp = await SharedPreferences.getInstance();
        await sp.remove('last_display_username');
        await sp.remove('last_canonical_username');
        await sp.remove('last_vault_ai_name');
        if (kIsWeb) await legacy_adopt.clearCachedVaultHandle();
      }
    }, requireTokenOwnership: true, expectedToken: departingToken);
  }

  void markUnlocked() {
    unlocked = true;
    pinAttempts = 0;
    lockoutUntil = null;
    notifyListeners();
  }

  void _recordSuccessfulLoginTiming(Stopwatch timing) {
    if (!kAuthTimingDiagnosticsEnabled) return;
    _pendingSuccessfulLoginTiming?.stop();
    _pendingSuccessfulLoginTiming = timing;
  }

  void _reportSuccessfulLoginFirstFrame() {
    final timing = _pendingSuccessfulLoginTiming;
    _pendingSuccessfulLoginTiming = null;
    if (timing == null) return;
    timing.stop();
    authTimingDiagnosticPrint('submit_to_dashboard_first_frame', timing.elapsed);
  }

  Future<LoginResult?> _restoreZkSessionKeysAfterPin({
    required String pin,
    String? expectedVaultId,
    required String vaultNameHint,
    String? vaultHandleHint,
    required String reason,
  }) async {
    final loginId = selectInheritanceRevealLoginIdentifier(
      vaultName: vaultNameHint,
      lastVaultName: lastVaultName,
      vaultHandle: vaultHandleHint ?? vaultHandle,
    );
    if (!loginId.hasIdentifier) {
      inheritanceRevealDiag('${reason}_zk_restore_no_identifier', {
        'expected_vault_fpr': inheritanceRevealIdFingerprint(expectedVaultId),
        'expected_role': 'beneficiary',
      });
      return null;
    }
    inheritanceRevealDiag('${reason}_zk_restore_attempt', {
      'expected_vault_fpr': inheritanceRevealIdFingerprint(expectedVaultId),
      'expected_role': 'beneficiary',
      'id_source': loginId.source,
      'has_vault_handle': loginId.vaultHandle != null,
      'active_sk_present': zk_sk_store.ZkActiveSkVault.current() != null,
      'active_sk_vault_match':
          zk_sk_store.ZkActiveSkVault.currentVaultId() == expectedVaultId,
    });

    String lastStep = 'begin';
    try {
      final zk = ZkAuthService(_zkHttpPost);
      final result = await zk.loginVault(
        vaultName: loginId.vaultName,
        vaultHandle: loginId.vaultHandle,
        pin: pin,
        onStep: (step) => lastStep = step,
      );
      if (expectedVaultId != null && result.vaultId != expectedVaultId) {
        inheritanceRevealDiag('${reason}_zk_restore_vault_mismatch', {
          'expected_vault_fpr': inheritanceRevealIdFingerprint(expectedVaultId),
          'actual_vault_fpr': inheritanceRevealIdFingerprint(result.vaultId),
          'expected_role': 'beneficiary',
          'id_source': loginId.source,
        });
        return null;
      }

      final resolvedVaultName = _nonEmptyTrimmed(result.vaultName) ??
          loginId.vaultName ??
          _nonEmptyTrimmed(vaultNameHint) ??
          _nonEmptyTrimmed(vaultName) ??
          _nonEmptyTrimmed(lastVaultName) ??
          _nonEmptyTrimmed(result.displayName) ??
          result.vaultHandle;

      if (!kPrivateOnlyUnlockEnabled) {
        _VaultCrypto._keyCache[
            _VaultCrypto._ck(result.vaultId, resolvedVaultName)] = result.mvk;
        _VaultCrypto._pinCache[
            _VaultCrypto._ck(result.vaultId, resolvedVaultName)] = pin;
        _VaultCrypto.setActiveVault(
          vaultId: result.vaultId,
          vaultName: resolvedVaultName,
        );
      }
      zk_mvk_store.ZkActiveMvk.set(
        mvk: result.mvk,
        vaultId: result.vaultId,
        vaultHandle: result.vaultHandle,
      );
      zk_sk_store.ZkActiveSkVault.set(
        skVault: result.skVaultPrivate,
        vaultId: result.vaultId,
      );
      inheritanceRevealDiag('${reason}_zk_restore_success', {
        'vault_fpr': inheritanceRevealIdFingerprint(result.vaultId),
        'expected_role': 'beneficiary',
        'id_source': loginId.source,
        'active_sk_present': zk_sk_store.ZkActiveSkVault.current() != null,
          'active_sk_vault_match':
              zk_sk_store.ZkActiveSkVault.currentVaultId() == result.vaultId,
      });
      return result;
    } on OpaqueAuthenticationFailed catch (e) {
      inheritanceRevealDiag('${reason}_zk_restore_opaque_failed', {
        'stage': e.stage,
        'last_step': lastStep,
        'expected_role': 'beneficiary',
        'id_source': loginId.source,
      });
      return null;
    } on AuthRetryException {
      rethrow;
    } on AuthServiceUnavailableException {
      rethrow;
    } on OpaqueUnavailable {
      rethrow;
    } catch (e) {
      inheritanceRevealDiag('${reason}_zk_restore_failed', {
        'exception_type': e.runtimeType.toString(),
        'last_step': lastStep,
        'expected_role': 'beneficiary',
        'id_source': loginId.source,
      });
      return null;
    }
  }

  Future<void> wipeOrphanDataAndClear() async {
    final token = sessionToken;
    if (token == null) {
      throw Exception('Session expired. Please sign in again.');
    }
    final client = VaultAIClient(baseUrl: backendBaseUrl);
    await client.wipeOrphanData(authToken: token, confirm: true);
    recoveryInfo = null;
    notifyListeners();
  }

  Future<void> signOut({
    VaultAIClient? logoutClient,
  }) async {
    final token = sessionToken;
    final currentVaultId = vaultId;
    if (currentVaultId != null) {
      _VaultCrypto.clearCache(currentVaultId);
    }
    // Clear the UI, PIN, keys, and bearer token before an unreliable network
    // request can hold them in memory after the user chooses Sign out.
    try {
      await clearSession(keepLastVaultName: true);
    } finally {
      if (token != null) {
        try {
          await (logoutClient ?? VaultAIClient(baseUrl: backendBaseUrl))
              .authLogout(authToken: token);
        } catch (_) {}
      }
    }
  }

  Future<bool> verifyPin(
    String pin, {
    bool restoreZkSessionKeys = false,
    bool scheduleZkMigrationAfterUnlock = false,
  }) async {
    final knownVaultName = vaultName ?? lastVaultName;
    if (knownVaultName == null) return false;

    vlog('pin.verify.start', {
      'vaultName': knownVaultName,
      'vaultNameLen': knownVaultName.length,
      'pinLen': pin.length,
    });

    if (lockoutUntil != null && DateTime.now().isBefore(lockoutUntil!)) {
      throw Exception('Too many attempts. Wait ${_getLockoutSeconds()}s');
    }

    final tTotal0 = DateTime.now();
    int tPrev = tTotal0.millisecondsSinceEpoch;
    int tick() {
      final now = DateTime.now().millisecondsSinceEpoch;
      final delta = now - tPrev;
      tPrev = now;
      return delta;
    }

    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);

      // Verify with OPAQUE first. A returning ZK vault must not send the
      // entered PIN to the legacy /auth/login endpoint before key restore.
      LoginResult? zkRestore = await _restoreZkSessionKeysAfterPin(
        pin: pin,
        expectedVaultId: vaultId,
        vaultNameHint: knownVaultName,
        vaultHandleHint: vaultHandle,
        reason: 'verify_pin',
      );
      final Map<String, dynamic> loginResult;
      if (zkRestore != null) {
        loginResult = {
          'session_token': zkRestore.sessionToken,
          'vault_id': zkRestore.vaultId,
          'vault_name': zkRestore.vaultName ?? knownVaultName,
          'display_username': zkRestore.displayName,
          'vault_handle': zkRestore.vaultHandle,
        };
      } else {
        if (!legacyAuthFallbackPermitted(
          opaqueLookupMissed: true,
          isHandle: vaultHandle != null && vaultHandle!.isNotEmpty,
        )) {
          lockMessage = 'Wrong vault name or PIN. Try again.';
          pinAttempts++;
          notifyListeners();
          return false;
        }
        try {
          loginResult = await client.authLogin(
            vaultName: knownVaultName,
            pin: pin,
          );
        } on InvalidCredentialsException catch (e) {
          lockMessage = e.message;
          pinAttempts++;
          notifyListeners();
          return false;
        }
      }
      vlog('pin.timing.auth_login', {'elapsed_ms': tick()});

      final newToken = loginResult['session_token']?.toString();
      final newVaultId = loginResult['vault_id']?.toString();
      final newVaultName =
          loginResult['vault_name']?.toString() ?? knownVaultName;
      final newDisplay = loginResult['display_username']?.toString();
      final newVaultHandle = loginResult['vault_handle']?.toString();
      if (newToken == null || newToken.isEmpty || newVaultId == null) {
        throw Exception('Login response missing session_token or vault_id');
      }

      var activeToken = newToken;
      var activeVaultId = newVaultId;
      var activeVaultName = newVaultName;
      var activeDisplay = newDisplay;
      var activeVaultHandle = newVaultHandle;
      if (zkRestore == null && restoreZkSessionKeys &&
          newVaultHandle != null &&
          newVaultHandle.isNotEmpty) {
        zkRestore = await _restoreZkSessionKeysAfterPin(
          pin: pin,
          expectedVaultId: newVaultId,
          vaultNameHint: newVaultName,
          vaultHandleHint: newVaultHandle,
          reason: 'verify_pin',
        );
        if (zkRestore == null) {
          // A ZK vault is not usable without its unwrapped MVK. The old
          // PIN-only path continued with the legacy session here, painted the
          // vault as unlocked, and then every encrypted Memory/Login/File
          // read failed with "Vault encryption key is unavailable". Keep the
          // user on the unlock screen instead of entering a partial session.
          lockMessage =
              'Could not unlock encrypted vault data. Log in with your vault name and PIN.';
          notifyListeners();
          return false;
        }
        activeToken = zkRestore.sessionToken;
        activeVaultId = zkRestore.vaultId;
        activeVaultName = _nonEmptyTrimmed(zkRestore.vaultName) ?? newVaultName;
        activeDisplay = zkRestore.displayName;
        activeVaultHandle = zkRestore.vaultHandle;
      } else if (restoreZkSessionKeys) {
        inheritanceRevealDiag('verify_pin_zk_restore_skipped', {
          'expected_vault_fpr': inheritanceRevealIdFingerprint(newVaultId),
          'expected_role': 'beneficiary',
          'has_vault_handle': false,
        });
      }

      await setSession(
        token: activeToken,
        vaultIdValue: activeVaultId,
        vaultNameValue: activeVaultName,
        displayNameValue: activeDisplay,
        vaultHandleValue: activeVaultHandle,
        pinFreeLegacyItemRead: zkRestore?.pinFreeLegacyItemRead ?? false,
        pinFreeLegacyFileList: zkRestore?.pinFreeLegacyFileList ?? false,
        pinFreeLegacyFileDownload:
            zkRestore?.pinFreeLegacyFileDownload ?? false,
      );

      if (kPrivateOnlyUnlockEnabled) {
        if (zkRestore == null) {
          throw StateError('OPAQUE verification is required in private mode.');
        }
        installZkPrivateOnlyUnlockKeys(
          app: this,
          origin: ZkPrivateUnlockOrigin.pinGate,
          sessionToken: activeToken,
          vaultId: activeVaultId,
          vaultName: activeVaultName,
          vaultHandle: activeVaultHandle ?? '',
          mvk: zkRestore.mvk,
          skVault: zkRestore.skVaultPrivate,
        );
        lockMessage = null;
        pinAttempts = 0;
        lockoutUntil = null;
        markUnlocked();
        _refreshSessionListsBestEffort(this);
        return unlocked;
      }

      lockMessage = null;

      final activeDeviceId = apiClientDeviceId() ?? '';
      final activeDeviceIdPrefix = activeDeviceId.length >= 8
          ? activeDeviceId.substring(0, 8)
          : activeDeviceId;
      vlog('pin.verify.result', {
        'result': 'success',
        'vaultName': activeVaultName,
        'next_call': '/vault-meta',
        'device_id_prefix': activeDeviceIdPrefix,
        'device_id_present': activeDeviceId.isNotEmpty,
        'zk_restore': zkRestore != null,
      });

      final vaultMeta = await _API.getVaultMeta(
        vaultName: activeVaultName,
        authToken: activeToken,
      );
      vlog('pin.timing.vault_meta', {'elapsed_ms': tick()});
      vlog('pin.post_verify.vault_meta_ok', {
        'vaultName': activeVaultName,
        'device_id_prefix': activeDeviceIdPrefix,
      });

      final pinSalt = vaultMeta['pin_salt']?.toString();
      if (pinSalt == null || pinSalt.isEmpty) {
        throw Exception('Backend did not return pin salt');
      }
      final iterations =
          (vaultMeta['kdf_iterations'] as num?)?.toInt() ?? 100000;

      // 2026-07-22 crypto-context refactor: derive PBKDF2 AND
      // install the atomic VaultCryptoContext in one guarded
      // operation. Reserves an operation id before the derive and
      // refuses to install if a later reservation superseded us.
      // Both the registry AND the legacy _VaultCrypto caches are
      // updated atomically so no read path sees a half-updated
      // state.
      final _preRotateCtx = await deriveAndInstallCryptoContext(
        vaultId: activeVaultId,
        vaultName: activeVaultName,
        pin: pin,
        pinSaltBase64: pinSalt,
        iterations: iterations,
        source: 'verify_pin',
      );
      if (_preRotateCtx == null) {
        vlog('pin.verify.derive.superseded', {
          'phase': 'initial',
          'vaultName': activeVaultName,
        });
        return false;
      }
      vlog('pin.timing.derive_key', {
        'elapsed_ms': tick(),
        'iterations': iterations,
      });

      // Legacy-only: this endpoint accepts a raw PIN. OPAQUE vaults keep
      // the key derived from the metadata already fetched above and skip it.
      // 2026-07-21 (c2f917e first-chat regression fix): the previous
      // shape wrapped the rotate call, a rotated-flag inspection,
      // and the re-derive in ONE try block that silently swallowed
      // every failure. That silently desynced the client key from
      // the DB whenever the server rotated but the flag inspection
      // failed for any reason, and the very first /chat POST then
      // encrypted with the stale key. Server re-derived from the
      // (now-rotated) DB salt, and vault_core.decrypt_message
      // raised "Invalid PIN or corrupted data" -->
      // InvalidVaultUnlockException on the client.
      //
      // New shape (three-part):
      //   * Attempt the rotation. Do NOT silently swallow errors -
      //     log the outcome via vlog. If the rotate call threw the
      //     server transaction rolled back (see
      //     vault_core.py:530-533), so K1 from /vault-meta above is
      //     still valid and no client action is needed.
      //   * REGARDLESS of the rotate outcome, refetch /vault-meta.
      //     That is the authoritative source of the CURRENT DB
      //     salt/iter and closes the "server committed but response
      //     was malformed or lost" window that no flag inspection
      //     can catch.
      //   * If the fresh salt/iter differ from what K1 was derived
      //     from, re-derive K2 and REPLACE the cached key so the
      //     next /chat's server-side re-derive matches.
      if (shouldRotateLegacyVaultKdfAfterUnlock(activeVaultHandle)) {
        Object? _rotateError;
        try {
          await client.rotateVaultKdf(
            vaultName: activeVaultName,
            pin: pin,
            authToken: activeToken,
          );
        } catch (e) {
          _rotateError = e;
        }
        vlog('pin.rotate.attempt', {
          'ok': _rotateError == null,
          if (_rotateError != null)
            'error_type': _rotateError.runtimeType.toString(),
          if (_rotateError != null) 'error': _rotateError.toString(),
        });

        final freshMeta = await _API.getVaultMeta(
          vaultName: activeVaultName,
          authToken: activeToken,
        );
        final freshSalt = freshMeta['pin_salt']?.toString();
        final freshIter =
            (freshMeta['kdf_iterations'] as num?)?.toInt() ?? iterations;
        final saltChanged =
            freshSalt != null && freshSalt.isNotEmpty && freshSalt != pinSalt;
        final iterChanged = freshIter != iterations;
        vlog('pin.rotate.post_meta', {
          'salt_changed': saltChanged,
          'iter_changed': iterChanged,
          'new_iterations': freshIter,
        });
        if (freshSalt != null &&
            freshSalt.isNotEmpty &&
            (saltChanged || iterChanged)) {
          // Re-derive the legacy key if a concurrent rotation changed the
          // authoritative server metadata. Never do this on an OPAQUE vault.
          final _postRotateCtx = await deriveAndInstallCryptoContext(
            vaultId: activeVaultId,
            vaultName: activeVaultName,
            pin: pin,
            pinSaltBase64: freshSalt,
            iterations: freshIter,
            source: 'verify_pin.post_rotate',
          );
          if (_postRotateCtx == null) {
            vlog('pin.verify.derive.superseded', {
              'phase': 'post_rotate',
              'vaultName': activeVaultName,
            });
            return false;
          }
        }
      }
      vlog('pin.timing.rotate_kdf', {'elapsed_ms': tick()});

      pinAttempts = 0;
      lockoutUntil = null;
      unlocked = true;
      notifyListeners();
      vlog('pin.post_verify.unlocked', {
        'vaultName': activeVaultName,
        'device_id_prefix': activeDeviceIdPrefix,
        'route_target': '/chat',
      });

      _refreshSessionListsBestEffort(this);
      vlog('pin.timing.refresh_fan_queued', {'elapsed_ms': tick()});

      if (!kPrivateOnlyUnlockEnabled) {
        runZkPinGateMigrationBestEffort(
          pinGateRequested: scheduleZkMigrationAfterUnlock,
          opaqueRestored: zkRestore != null,
          scheduleMetadata: () => _scheduleMetadataMigration(app: this, pin: pin),
          scheduleContent: () => _scheduleLegacyContentStage(app: this, pin: pin),
          onScheduleFailure: (failure) => _legacyStageDiagnostic(
            failure == ZkPinGateMigrationScheduleFailure.metadata
                ? LegacyStageDiagnosticCode.pinGateMetadataScheduleFailed
                : LegacyStageDiagnosticCode.pinGateContentScheduleFailed,
          ),
        );
      }

      vlog('pin.timing.verify_pin_total', {
        'elapsed_ms': DateTime.now().difference(tTotal0).inMilliseconds,
      });
      return true;
    } on DeviceNotTrustedException catch (e) {
      vlog('pin.verify.result', {
        'result': 'device_not_trusted',
        'status': e.status,
      });
      lockMessage = null;
      rethrow;
    } on RateLimitedException catch (e) {
      lockMessage = authRetryMessage(e.resetInSeconds);
      notifyListeners();
      return false;
    } on AuthServiceUnavailableException {
      lockMessage = AuthServiceUnavailableException.message;
      notifyListeners();
      return false;
    } on OpaqueUnavailable {
      lockMessage = kAuthDeviceSafeError;
      notifyListeners();
      return false;
    } on VaultLockedException catch (e) {
      // Preserve an existing authenticated-sensitive-PIN lock. A retryable
      // server lock is not another wrong PIN and must never be silent.
      lockMessage = e.message;
      notifyListeners();
      return false;
    } catch (e) {
      pinAttempts++;
      vlog('pin.verify.result', {
        'result': 'failure',
        'reason': 'exception',
        'error': e.toString(),
      });
      notifyListeners();
      return false;
    }
  }

  /// Apply the authoritative (pin_salt, kdf_iterations) the server
  /// returned in a 409 kdf_generation_stale response body. Re-derives
  /// the cached vault key IN PLACE using the currently-cached PIN and
  /// the fresh salt/iter. No HTTP call — the server already told us
  /// the current values, so this cannot re-race the DB the way a
  /// pre-encrypt GET could (the pre-encrypt-GET approach was rejected
  /// on 2026-07-21 review because a GET+POST is not atomic and a
  /// concurrent rotation between the two can still leave the client
  /// on a stale key).
  ///
  /// Returns true when the re-derive succeeded (the caller may then
  /// prompt the user to re-send their message); false when it could
  /// not (no cached PIN, malformed salt) and the caller must fall
  /// back to forcing PIN re-entry with a specific reason.
  ///
  /// Never mutates the session token, the ``authed`` flag, the
  /// ``unlocked`` flag, or navigation. Purely a crypto-cache
  /// resynchronization step.
  Future<bool> applyFreshKdfMetadata({
    required String pinSaltBase64,
    required int iterations,
  }) async {
    if (kPrivateOnlyUnlockEnabled) return false;
    final vId = vaultId;
    final vName = _vaultName;
    if (vId == null || vName == null) return false;
    if (pinSaltBase64.isEmpty || iterations <= 0) return false;
    // Read the PIN from the current authoritative context if there is
    // one — falls back to the legacy _pinCache for pre-refactor
    // ZK-login state where the context was not yet installed.
    final currentCtx = VaultCryptoRegistry.current;
    final String? pin = (currentCtx != null &&
            currentCtx.vaultId == vId &&
            currentCtx.vaultName == vName)
        ? currentCtx.pin
        : _VaultCrypto.cachedPinFor(vaultId: vId, vaultName: vName);
    if (pin == null) {
      vlog('crypto.applyFreshKdfMetadata.no_pin', {});
      return false;
    }
    try {
      // Derive AND install a new atomic context. The install is
      // generation-guarded; if a concurrent derive completes later
      // with a lower generation, it will be refused.
      final newCtx = await deriveAndInstallCryptoContext(
        vaultId: vId,
        vaultName: vName,
        pin: pin,
        pinSaltBase64: pinSaltBase64,
        iterations: iterations,
        source: '409_refresh',
      );
      if (newCtx == null) {
        vlog('crypto.applyFreshKdfMetadata.superseded', {});
        return false;
      }
      vlog('crypto.applyFreshKdfMetadata.rederived', {
        'iterations': iterations,
        'saltLen': pinSaltBase64.length,
        'generation': newCtx.generation,
      });
      return true;
    } catch (e) {
      vlog('crypto.applyFreshKdfMetadata.failed', {'error': e.toString()});
      return false;
    }
  }

  int _getLockoutSeconds() {
    if (lockoutUntil == null) return 0;
    final diff = lockoutUntil!.difference(DateTime.now()).inSeconds;
    return diff < 0 ? 0 : diff;
  }

  Future<bool> hasPin() async {
    final token = sessionToken;
    if (token == null) return false;

    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final result = await client.getMyVault(
        authToken: token,
      );

      if (sessionToken != token) return false;
      final backendVaultName = result['vault_name']?.toString();
      vlog('pin.hasPin', {
        'currentAppVaultName': vaultName,
        'backendVaultName': backendVaultName,
        'differs': vaultName != null &&
            backendVaultName != null &&
            vaultName != backendVaultName,
        'has_pin': result['has_pin'],
      });
      if (backendVaultName != null && backendVaultName.trim().isNotEmpty) {
        vaultName = backendVaultName.trim();
        lastVaultName = vaultName;
        await _persistSessionIdentity('last_vault_name', vaultName!, token: token);
      }

      notifyListeners();
      return result['has_pin'] == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> loadVaultName() async {
    final token = sessionToken;
    final localVaultName = lastVaultName;

    if (token == null) {
      if (localVaultName != null && localVaultName.trim().isNotEmpty) {
        vaultName = localVaultName.trim();
      }
      vlog('pin.loadVaultName', {
        'source': 'local_offline',
        'vaultName': vaultName,
      });
      notifyListeners();
      return;
    }

    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final result = await client.getMyVault(
        authToken: token,
      );

      final hasVault = result['has_vault'] == true;
      if (sessionToken != token) return;
      final backendVaultName = result['vault_name']?.toString();
      vlog('pin.loadVaultName', {
        'source': 'backend',
        'has_vault': hasVault,
        'currentAppVaultName': vaultName,
        'backendVaultName': backendVaultName,
        'differs': vaultName != null &&
            backendVaultName != null &&
            vaultName != backendVaultName,
      });

      if (hasVault &&
          backendVaultName != null &&
          backendVaultName.trim().isNotEmpty) {
        vaultName = backendVaultName.trim();
        lastVaultName = vaultName;
        await _persistSessionIdentity('last_vault_name', vaultName!, token: token);
      } else {
        vaultName = null;
      }
    } catch (e) {
      if (sessionToken != token) return;
      if (localVaultName != null && localVaultName.trim().isNotEmpty) {
        vaultName = localVaultName.trim();
      }
      vlog('pin.loadVaultName', {
        'source': 'local_fallback_after_error',
        'error': e.toString(),
        'vaultName': vaultName,
      });
    }

    notifyListeners();
  }

  Future<void> refreshVaultStats() async {
    final currentVaultName = vaultName;
    final token = sessionToken;
    if (currentVaultName == null || token == null) return;

    try {
      final Map<String, dynamic> stats;
      if (vaultHandle != null && vaultHandle!.isNotEmpty) {
        stats = await _API.getZkVaultStats(authToken: token);
      } else {
        stats = await _API.getVaultStats(
          authToken: token,
        );
      }
      applyBackendStats(stats);
    } catch (_) {}

    await refreshBilling();
  }

  Future<void> refreshBilling() async {
    final token = sessionToken;
    if (token == null) {
      _logDevBillingMeStarted(reason: 'no_session_token', seq: -1);
      return;
    }

    final seq = ++_billingRefreshSeq;

    final hadPriorSuccess = isBillingLoaded;
    if (!hadPriorSuccess) {
      billingLoadState = BillingLoadState.loading;
      billingLoadError = null;
      notifyListeners();
    }

    _logDevBillingMeStarted(reason: 'call', seq: seq);

    final started = DateTime.now();
    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);

      final ent = await client.getBillingMe(authToken: token).timeout(
        const Duration(seconds: 12),
        onTimeout: () {
          throw TimeoutException(
            'Billing check timed out after 12s',
            const Duration(seconds: 12),
          );
        },
      );

      _logDevBillingMeShape(ent, seq: seq);

      final parsedOk = ent.isNotEmpty &&
          (ent['included_bytes'] != null ||
              ent['effective_limit_bytes'] != null ||
              ent['status'] != null);

      if (seq < _billingRefreshLatestApplied) {
        _logDevBillingMe(
          status: '200',
          errorCode: 'ok_stale',
          ms: DateTime.now().difference(started).inMilliseconds,
          parseOk: parsedOk,
          stateAfter: 'unchanged_stale_win',
          seq: seq,
        );
        return;
      }
      _billingRefreshLatestApplied = seq;

      billingEffectiveLimitBytes =
          (ent['effective_limit_bytes'] as num?)?.toInt() ??
              billingEffectiveLimitBytes;
      billingBlockCount =
          (ent['block_count'] as num?)?.toInt() ?? billingBlockCount;
      billingPurchasedBytes =
          (ent['purchased_bytes'] as num?)?.toInt() ?? billingPurchasedBytes;
      billingIncludedBytes =
          (ent['included_bytes'] as num?)?.toInt() ?? billingIncludedBytes;

      billingLoadState = BillingLoadState.loaded;
      billingLoadError = null;
      final okMs = DateTime.now().difference(started).inMilliseconds;
      _logDevTiming('crypto_access_check_ms', okMs);
      _logDevBillingMe(
        status: '200',
        errorCode: 'ok',
        ms: okMs,
        parseOk: parsedOk,
        stateAfter: 'loaded',
        seq: seq,
      );
      _logDevBillingMeStateAfterSuccess();
      notifyListeners();
    } catch (e) {
      final errMs = DateTime.now().difference(started).inMilliseconds;
      final classified = classifyBillingMeError(e);
      final safeCopy = billingBannerCopyForCode(classified.errorCode);

      if (seq < _billingRefreshLatestApplied) {
        _logDevBillingMe(
          status: classified.statusLabel,
          errorCode: '${classified.errorCode}_stale',
          ms: errMs,
          parseOk: false,
          stateAfter: 'unchanged_success_holds',
          seq: seq,
        );
        return;
      }
      _billingRefreshLatestApplied = seq;

      String stateAfter;
      if (hadPriorSuccess) {
        billingLoadError = safeCopy;
        stateAfter = 'loaded';
      } else {
        billingLoadState = BillingLoadState.error;
        billingLoadError = safeCopy;
        stateAfter = 'error';
        notifyListeners();
      }
      _logDevTiming('crypto_access_check_ms', errMs, error: true);
      _logDevBillingMe(
        status: classified.statusLabel,
        errorCode: classified.errorCode,
        ms: errMs,
        parseOk: false,
        stateAfter: stateAfter,
        seq: seq,
      );
    }
  }

  void _logDevTiming(String label, int ms, {bool error = false}) {
    if (!kDebugMode) return;

    developer.log('$label=$ms${error ? ' error' : ''}', name: 'CryptoVault');
  }

  void _logDevBillingMe({
    required String status,
    required String errorCode,
    required int ms,
    required bool parseOk,
    required String stateAfter,
    required int seq,
  }) {
    if (!kDebugMode) return;
    developer.log(
      'billing_me_path=/billing/me '
      'billing_me_seq=$seq '
      'billing_me_status=$status '
      'billing_me_error_code=$errorCode '
      'billing_me_ms=$ms '
      'billing_me_parse_ok=$parseOk '
      'billing_me_state_after_refresh=$stateAfter',
      name: 'CryptoVault',
    );
  }

  void _logDevBillingMeStarted({required String reason, required int seq}) {
    if (!kDebugMode) return;
    developer.log(
      'billing_me_request_started '
      'billing_me_path=/billing/me '
      'billing_me_seq=$seq '
      'billing_me_reason=$reason',
      name: 'CryptoVault',
    );
  }

  void _logDevBillingMeShape(Map<String, dynamic> ent, {required int seq}) {
    if (!kDebugMode) return;

    final keys = ent.keys.toList()..sort();
    final billingStateVal = ent['billing_state']?.toString() ?? '<absent>';
    final statusVal = ent['status']?.toString() ?? '<absent>';
    final includedPresent = ent['included_bytes'] != null;
    final effectiveLimitPresent = ent['effective_limit_bytes'] != null;
    final hasActiveSubPresent = ent['has_active_subscription'] != null;
    developer.log(
      'billing_me_shape '
      'billing_me_seq=$seq '
      'body_top_keys=${keys.join(",")} '
      'billing_state=$billingStateVal '
      'status=$statusVal '
      'included_bytes_present=$includedPresent '
      'effective_limit_bytes_present=$effectiveLimitPresent '
      'has_active_subscription_present=$hasActiveSubPresent',
      name: 'CryptoVault',
    );
  }

  void _logDevBillingMeStateAfterSuccess() {
    if (!kDebugMode) return;
    developer.log(
      'billing_me_state_after_success '
      'loaded=${isBillingLoaded} '
      'error=${isBillingError} '
      'load_error_null=${billingLoadError == null} '
      'banner_should_show=${isBillingLoading || isBillingError}',
      name: 'CryptoVault',
    );
  }

  Future<void> retryBilling() => refreshBilling();

  void applyBillingPayload(Map<String, dynamic> ent) {
    billingEffectiveLimitBytes =
        (ent['effective_limit_bytes'] as num?)?.toInt() ??
            billingEffectiveLimitBytes;
    billingBlockCount =
        (ent['block_count'] as num?)?.toInt() ?? billingBlockCount;
    billingPurchasedBytes =
        (ent['purchased_bytes'] as num?)?.toInt() ?? billingPurchasedBytes;
    billingIncludedBytes =
        (ent['included_bytes'] as num?)?.toInt() ?? billingIncludedBytes;
    billingLoadState = BillingLoadState.loaded;
    billingLoadError = null;
    notifyListeners();
  }

  Future<void> signOutEverywhere() async {
    final currentVaultId = vaultId;
    if (currentVaultId != null) {
      _VaultCrypto.clearCache(currentVaultId);
    }
    await signOut();
    if (_disposed || sessionToken != null) return;
    pinAttempts = 0;
    lockoutUntil = null;
    recoveryInfo = null;
    availableVaults = [];
    notifications = [];
    unreadNotificationCount = 0;
    billingEffectiveLimitBytes = 0;
    billingBlockCount = 0;
    billingPurchasedBytes = 0;
    billingIncludedBytes = 0;
    billingLoadState = BillingLoadState.initial;
    billingLoadError = null;
    notifyListeners();
  }

  Future<void> handleVaultDeleted() async {
    final deletedVaultId = vaultId;

    if (deletedVaultId != null) {
      try {
        _VaultCrypto.clearCache(deletedVaultId);
      } catch (_) {}
    }

    final cleanup = clearSession(keepLastVaultName: false);
    final clearedEpoch = _sessionEpoch;
    await cleanup;
    if (_disposed || _sessionEpoch != clearedEpoch) return;

    pinAttempts = 0;
    lockoutUntil = null;
    storageUsedBytes = 0;
    storageLimitBytes = kVaultStorageLimitBytes;
    storagePendingBytes = 0;
    uploadSafetyCapBytes = 100 * 1024 * 1024;
    billingEffectiveLimitBytes = 0;
    billingBlockCount = 0;
    billingPurchasedBytes = 0;
    billingIncludedBytes = 0;
    billingLoadState = BillingLoadState.initial;
    billingLoadError = null;
    recoveryInfo = null;
    availableVaults = [];
    notifications = [];
    unreadNotificationCount = 0;

    notifyListeners();

    rootNavigatorKey.currentState?.pushNamedAndRemoveUntil(
      '/auth',
      (_) => false,
    );

    final messengerState = rootScaffoldMessengerKey.currentState;
    String message = 'Your vault has been deleted.';
    final ctx = messengerState?.context;
    if (ctx != null) {
      try {
        message = AppLocalizations.of(ctx).deleteVaultSuccess;
      } catch (_) {}
    }
    messengerState?.clearSnackBars();
    messengerState?.showSnackBar(
      SnackBar(
        key: const Key('delete_vault_success_snackbar'),
        content: Text(message),
      ),
    );
  }

  Future<void> resetLocalState() async {
    final currentVaultId = vaultId;
    if (currentVaultId != null) {
      _VaultCrypto.clearCache(currentVaultId);
    }

    final cleanup = clearSession(keepLastVaultName: false);
    final clearedEpoch = _sessionEpoch;
    await cleanup;
    if (_disposed || _sessionEpoch != clearedEpoch) return;
    pinAttempts = 0;
    lockoutUntil = null;
    storageUsedBytes = 0;
    storageLimitBytes = kVaultStorageLimitBytes;
    storagePendingBytes = 0;
    uploadSafetyCapBytes = 100 * 1024 * 1024;
    billingEffectiveLimitBytes = 0;
    billingBlockCount = 0;
    billingPurchasedBytes = 0;
    billingIncludedBytes = 0;
    billingLoadState = BillingLoadState.initial;
    billingLoadError = null;
    recoveryInfo = null;
    notifyListeners();
  }
}

class _API {
  static final VaultAIClient _client = VaultAIClient(baseUrl: backendBaseUrl);

  static Future<Map<String, dynamic>> getZkVaultStats({
    required String authToken,
  }) => _client.getZkVaultStats(authToken: authToken);

  static Future<Map<String, dynamic>> getVaultStats({
    required String authToken,
  }) async {
    return _client.getVaultStats(
      authToken: authToken,
    );
  }

  static Future<Map<String, dynamic>> getVaultMeta({
    required String vaultName,
    required String authToken,
  }) async {
    return _client.getVaultMeta(
      vaultName: vaultName,
      authToken: authToken,
    );
  }
}

Locale resolveShellLocale(
  List<Locale>? preferred,
  Iterable<Locale> supported,
) {
  final supportedList = supported.toList(growable: false);
  final english = supportedList.firstWhere(
    (l) => l.languageCode == 'en',
    orElse: () =>
        supportedList.isEmpty ? const Locale('en') : supportedList.first,
  );
  if (preferred == null || preferred.isEmpty) return english;
  for (final want in preferred) {
    for (final s in supportedList) {
      if (s.languageCode == want.languageCode) {
        return s;
      }
    }
  }
  return english;
}

class SvaultaiApp extends StatelessWidget {
  const SvaultaiApp({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    void signIn() => rootNavigatorKey.currentState?.pushNamedAndRemoveUntil(
        app.lastVaultName != null ? '/unlock' : '/login', (_) => false);
    Widget privateRoute(Widget page) =>
        SessionStatusGate(onSignIn: signIn, child: page);
    return MaterialApp(
      navigatorKey: rootNavigatorKey,
      scaffoldMessengerKey: rootScaffoldMessengerKey,
      navigatorObservers: [
        appRouteObserver,
        nativeStoreRouteObserver,
        sessionPrivacyRouteObserver
      ],
      builder: (context, child) {
        if (child == null) return const SizedBox.shrink();
        return NativeStoreExperience(
          routeObserver: nativeStoreRouteObserver,
          updateAllowed: () => app.storeInterruptionAllowed &&
              nativeStoreRouteObserver.updateAllowed,
          reviewAllowed: () => app.unlocked && app.storeInterruptionAllowed &&
              nativeStoreRouteObserver.reviewAllowed,
          child: ValueListenableBuilder<bool>(
            valueListenable: sessionPrivacyRouteObserver.publicMarketingVisible,
            builder: (context, publicVisible, _) => SessionStatusGate(
              publicMarketingVisible: publicVisible,
              onSignIn: () => rootNavigatorKey.currentState
                  ?.pushNamedAndRemoveUntil(
                      app.lastVaultName != null ? '/unlock' : '/login',
                      (_) => false),
              child: _ActivityWrapper(child: child),
            ),
          ),
        );
      },
      debugShowCheckedModeBanner: false,
      title: 'SVaultAI — Encrypted Digital Vault',
      locale: app.shellLocale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      localeListResolutionCallback: resolveShellLocale,
      theme: VaultTheme.dark(),
      routes: {
        '/': (_) => const LandingPage(),
        '/auth': (_) => privateRoute(const LoginPage()),
        '/login': (_) => privateRoute(const LoginPage()),
        '/signup': (_) => privateRoute(const SignupPage()),
        '/unlock': (_) => privateRoute(const UnlockPage()),
        '/pin': (_) => privateRoute(const PinGatePage()),
        '/vault-frozen': (_) => privateRoute(const VaultFrozenPage()),
        '/recover': (_) => privateRoute(const VaultRecoveryPage()),
        '/chat': (_) => privateRoute(const ChatDashboardPage()),
        '/device-pending': (_) => privateRoute(const DevicePendingPage()),
        '/devices': (_) => privateRoute(const DevicesPage()),
        '/security-center': (_) => privateRoute(const SecurityCenterPage()),
        '/storage': (_) => privateRoute(const StoragePage()),
        kVaultAiPrivacyRoute: (_) => const PrivacyPolicyPage(),
      },
      // Web starts at the browser URL (including `/` and explicit deep links).
      // Native apps retain their authentication-first startup.
      initialRoute: resolveInitialAppRoute(isWeb: kIsWeb),
    );
  }
}

/// Tracks only whether the current navigation stack belongs to the public
/// marketing shell. Dialogs inherit their underlying route's privacy status.
class SessionPrivacyRouteObserver extends NavigatorObserver {
  final ValueNotifier<bool> publicMarketingVisible = ValueNotifier<bool>(false);
  final Map<Route<dynamic>, bool> _publicRoutes = {};
  final List<Route<dynamic>> _routes = [];

  void _remember(Route<dynamic> route, Route<dynamic>? inherited) {
    final name = route.settings.name;
    _publicRoutes[route] = name == null
        ? (_publicRoutes[inherited] ?? false)
        : name == '/' || name == kVaultAiPrivacyRoute;
  }

  void _publish() {
    final isPublic =
        _routes.isNotEmpty && (_publicRoutes[_routes.last] ?? false);
    // Navigator can report changes during its own build.
    scheduleMicrotask(() {
      publicMarketingVisible.value = isPublic;
    });
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _remember(route, previousRoute);
    _routes.add(route);
    _publish();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _publicRoutes.remove(route);
    _routes.remove(route);
    _publish();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _publicRoutes.remove(route);
    _routes.remove(route);
    _publish();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : _routes.indexOf(oldRoute);
    if (newRoute != null) {
      _remember(newRoute, oldRoute);
      if (index >= 0) {
        _routes[index] = newRoute;
      } else {
        _routes.add(newRoute);
      }
    } else {
      _routes.remove(oldRoute);
    }
    _publicRoutes.remove(oldRoute);
    _publish();
  }
}

final sessionPrivacyRouteObserver = SessionPrivacyRouteObserver();

/// Covers the whole private Navigator (including dialogs) until the existing
/// session is checked. Removing keys is reserved for confirmed termination.
class SessionStatusGate extends StatelessWidget {
  const SessionStatusGate(
      {super.key,
      required this.child,
      required this.onSignIn,
      this.publicMarketingVisible = false});
  final Widget child;
  final VoidCallback onSignIn;
  final bool publicMarketingVisible;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    if (publicMarketingVisible) return child;
    final code = app.signedOutCode;
    if (code == null && !app.sessionVerificationBlocked) return child;
    final signedOut = code != null;
    final unavailable = app.sessionVerificationUnavailable;
    return Stack(fit: StackFit.expand, children: [
      Offstage(child: TickerMode(enabled: false, child: child)),
      Scaffold(
          body: SafeArea(
              child: Center(
                  child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.lock_outline, size: 48),
                const SizedBox(height: 24),
                Text(signedOut ? 'Signed out' : 'Checking your session',
                    style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: 16),
                Text(
                    signedOut
                        ? st.userMessageFor(code)
                        : unavailable
                            ? 'We could not verify your session. Your saved session has '
                                'been kept. Check your connection and retry.'
                            : 'Please wait while we check your session.',
                    textAlign: TextAlign.center),
                const SizedBox(height: 28),
                if (signedOut)
                  FilledButton(
                      onPressed: () {
                        app.requestSignInAfterTermination();
                        onSignIn();
                      },
                      child: const Text('Sign in'))
                else if (unavailable)
                  FilledButton(
                      onPressed: () => unawaited(app.validateCurrentSession()),
                      child: const Text('Retry'))
                else
                  const CircularProgressIndicator(),
              ],
            ))),
      )))),
    ]);
  }
}

class _ActivityWrapper extends StatefulWidget {
  final Widget child;
  const _ActivityWrapper({required this.child});

  @override
  State<_ActivityWrapper> createState() => _ActivityWrapperState();
}

class _ActivityWrapperState extends State<_ActivityWrapper>
    with WidgetsBindingObserver {
  AppState? _monitoredApp;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = context.read<AppState>();
    if (identical(app, _monitoredApp)) return;
    _monitoredApp?.stopSessionMonitoring();
    _monitoredApp = app;
    app.startSessionMonitoring();
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    WidgetsBinding.instance.removeObserver(this);
    _monitoredApp?.stopSessionMonitoring();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    context.read<AppState>().sessionLifecycleChanged(state);
  }

  bool _onKey(KeyEvent event) {
    if (event is KeyDownEvent) _bump();
    return false;
  }

  void _bump() {
    try {
      context.read<AppState>().resetInactivityTimer();
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _bump(),
      onPointerSignal: (_) => _bump(),
      child: AppReleaseUpdateBanner(child: widget.child),
    );
  }
}

class TopNavBar extends StatelessWidget implements PreferredSizeWidget {
  final bool showActions;
  final bool isMobile;
  final VoidCallback? onMenuTap;
  final VoidCallback? onCreateTap;
  final bool showMenuButton;

  const TopNavBar({
    super.key,
    this.showActions = true,
    this.isMobile = false,
    this.onMenuTap,
    this.onCreateTap,
    this.showMenuButton = false,
  });

  @override
  Size get preferredSize => const Size.fromHeight(72);

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    // 2026-07-21: the account chip's maxWidth on isMobile used to be
    // a flat 180 which, combined with a 42px shield + 12px gap +
    // menu IconButton + AppBar titleSpacing, consumed enough of the
    // 320-360px viewports that the Flexible-wrapped wordmark laid
    // out at 0 width (long display names amplified this). Tighten
    // the chip cap on the narrowest phones so the wordmark keeps
    // some space to render.
    final screenWidth = MediaQuery.of(context).size.width;
    final double accountChipMaxWidth = !isMobile
        ? 260.0
        : screenWidth < 360
            ? 42.0
            : screenWidth < 430
                ? 140.0
                : 180.0;
    final compactAccountChip = isMobile && screenWidth < 360;

    return AppBar(
      toolbarHeight: 72,
      automaticallyImplyLeading: false,
      elevation: 0,
      backgroundColor: VaultColors.canvas,
      titleSpacing: 14,
      title: Row(
        children: [
          if (showMenuButton)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Semantics(
                container: true,
                identifier: 'top_nav_menu_button',
                button: true,
                child: IconButton(
                  constraints: const BoxConstraints.tightFor(
                    width: 40,
                    height: 40,
                  ),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  onPressed: onMenuTap,
                  icon: const Icon(Icons.menu_rounded, size: 24),
                ),
              ),
            ),
          Container(
            key: const Key('svaultai_brand_logo'),
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: VaultColors.accent.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                  color: VaultColors.accent.withValues(alpha: 0.18)),
            ),
            clipBehavior: Clip.antiAlias,
            child: Image.asset(
              'assets/branding/vaultai-icon-1024.png',
              fit: BoxFit.cover,
              semanticLabel: 'SVaultAI logo',
            ),
          ),
          // 2026-07-21 (c2f917e follow-up): on phone-width viewports
          // (< 600 CSS px) hide the wordmark entirely and show only
          // the shield logo. The previous Flexible+ellipsis approach
          // produced "V..." at 320-390px which reads as broken UI.
          // Tablet + desktop (>= 600px) keep the full wordmark.
          if (screenWidth >= 600) ...[
            const SizedBox(width: 12),
            const Flexible(
              child: Text(
                'SVaultAI',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 18,
                  letterSpacing: -0.2,
                ),
              ),
            ),
          ],
        ],
      ),
      actions: !showActions
          ? null
          : [
              if (!app.authed) ...[
                if (!isMobile)
                  TextButton.icon(
                    key: const Key('top_nav_help_and_faq_public'),
                    onPressed: () => openHelpCenter(
                      context,
                      mode: hc.HelpCenterMode.public,
                    ),
                    icon: const Icon(Icons.help_outline, size: 16),
                    label: const Text('Help & FAQ'),
                  ),
                if (!isMobile)
                  Semantics(
                    container: true,
                    identifier: 'auth_landing_sign_in_button',
                    button: true,
                    child: TextButton(
                      key: const Key('auth_landing_sign_in_button'),
                      onPressed: () => Navigator.pushNamed(context, '/login'),
                      child: Text(AppLocalizations.of(context).commonSignIn),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.only(right: 14),
                  child: Semantics(
                    container: true,
                    identifier: 'auth_landing_primary_button',
                    button: true,
                    child: FilledButton(
                      key: const Key('auth_landing_primary_button'),
                      onPressed: () => Navigator.pushNamed(
                        context,
                        isMobile ? '/login' : '/signup',
                      ),
                      child: Text(
                        isMobile
                            ? AppLocalizations.of(context).commonSignIn
                            : AppLocalizations.of(context).commonSignUp,
                      ),
                    ),
                  ),
                ),
              ] else ...[
                if (app.unlocked && onCreateTap != null)
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: isMobile
                        ? IconButton(
                            key: const Key('top_nav_create_button'),
                            tooltip: 'Create',
                            onPressed: onCreateTap,
                            icon: const Icon(Icons.add_circle_outline),
                          )
                        : FilledButton.icon(
                            key: const Key('top_nav_create_button'),
                            onPressed: onCreateTap,
                            icon: const Icon(Icons.add, size: 18),
                            label: const Text('Create'),
                          ),
                  ),
                if (app.unlocked) const _NotificationBell(),
                Padding(
                  padding: const EdgeInsets.only(right: 16),
                  child: PopupMenuButton<String>(
                    key: const Key('account_menu_button'),
                    tooltip: 'Account',
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        enabled: false,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 220),
                          child: Text(
                            app.displayName ?? 'Account',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      const PopupMenuDivider(),
                      PopupMenuItem(
                        key: const Key('account_menu_help_and_faq'),
                        value: 'help_and_faq',
                        child: Row(
                          children: [
                            const Icon(Icons.help_outline, size: 16),
                            const SizedBox(width: 8),
                            Text(AppLocalizations.of(context).helpCenterTitle),
                          ],
                        ),
                      ),
                      const PopupMenuDivider(),
                      PopupMenuItem(
                        key: const Key('account_menu_sign_out'),
                        value: 'sign_out',
                        child: Text(
                          AppLocalizations.of(context).commonSignOut,
                        ),
                      ),
                    ],
                    onSelected: (v) async {
                      if (v == 'help_and_faq') {
                        await openHelpCenter(
                          context,
                          mode: hc.HelpCenterMode.signedIn,
                        );
                        return;
                      }
                      if (v == 'sign_out') {
                        final app = context.read<AppState>();
                        final hadLastVaultName =
                            !kIsWeb && app.lastVaultName != null;
                        await app.signOutEverywhere();
                        if (app.sessionToken != null) return;
                        if (context.mounted) {
                          Navigator.pushNamedAndRemoveUntil(
                            context,
                            hadLastVaultName ? '/unlock' : '/login',
                            (_) => false,
                          );
                        }
                      }
                    },
                    child: Container(
                      constraints:
                          BoxConstraints(maxWidth: accountChipMaxWidth),
                      padding: EdgeInsets.symmetric(
                        horizontal: compactAccountChip ? 8 : 14,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: VaultColors.surface,
                        borderRadius: BorderRadius.circular(28),
                        border: Border.all(color: Colors.white10),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.account_circle_outlined,
                              size: 22, color: VaultColors.textSecondary),
                          if (!compactAccountChip) ...[
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                app.displayName ?? 'Account',
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            const Icon(Icons.expand_more_rounded, size: 18),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ],
    );
  }
}

/// Client-side mirror of the backend's `_default_asset_type_for_upload`.
///
/// Returns a stable asset_type slug ('image', 'video', 'audio',
/// 'pdf', 'docx', 'spreadsheet', 'id_image', 'file') derived from
/// filename + MIME type. The mapping intentionally mirrors the
/// backend heuristic so that ZK vault clients — which encrypt this
/// value locally and POST the ciphertext to
/// /vault/ciphertext/uploaded-files — produce the same UX as
/// non-ZK vaults where the backend does the mapping.
///
/// Filename-only heuristic: NEVER opens the file body. Safe to run
/// after a chunked upload finalize returns just a file_id.
String inferAssetTypeForUpload({
  required String fileName,
  required String? contentType,
}) {
  final ct = (contentType ?? '').toLowerCase();
  final name = fileName.toLowerCase();

  if (ct.startsWith('image/') ||
      name.endsWith('.jpg') ||
      name.endsWith('.jpeg') ||
      name.endsWith('.png') ||
      name.endsWith('.gif') ||
      name.endsWith('.webp') ||
      name.endsWith('.heic')) {
    // Identity documents that arrive as photos still classify as
    // id_image so the vault UI can group them properly.
    for (final tok in const [
      'passport',
      'driver license',
      'drivers license',
      "driver's license",
      'photo id',
      'id card',
      'identity card',
      'national id',
    ]) {
      if (name.contains(tok)) return 'id_image';
    }
    return 'image';
  }

  if (ct.startsWith('video/') ||
      name.endsWith('.mp4') ||
      name.endsWith('.mov') ||
      name.endsWith('.webm') ||
      name.endsWith('.mkv')) {
    return 'video';
  }

  if (ct.startsWith('audio/') ||
      name.endsWith('.mp3') ||
      name.endsWith('.wav') ||
      name.endsWith('.m4a') ||
      name.endsWith('.ogg') ||
      name.endsWith('.flac')) {
    return 'audio';
  }

  if (name.endsWith('.pdf')) return 'pdf';
  if (name.endsWith('.docx')) return 'docx';
  if (name.endsWith('.xlsx')) return 'spreadsheet';

  return 'file';
}

/// Client-side heuristic for detected_type/detected_service.
/// Returns the pair as (detected_type, detected_service). Both are
/// null if no confident inference can be made from the filename
/// alone. NEVER opens the file body.
({String? detectedType, String? detectedService})
    inferDetectedTypeAndServiceForUpload({
  required String fileName,
}) {
  final name = fileName.toLowerCase();
  String? dt;
  String? ds;
  if (name.contains('passport')) dt = 'passport';
  if (name.contains('driver license') ||
      name.contains('drivers license') ||
      name.contains("driver's license") ||
      name.contains('driver licence')) {
    dt = 'driver_license';
  }
  if (name.contains('id card') ||
      name.contains('identity card') ||
      name.contains('national id')) {
    dt = 'id_card';
  }
  // Filename-based service hints: keep conservative to avoid false
  // positives. The backend runs richer OCR-based detection; when
  // that lands as a client-finalized flow, this heuristic will be
  // superseded.
  for (final entry in const {
    'chase': 'chase',
    'wells fargo': 'wells_fargo',
    'wellsfargo': 'wells_fargo',
    'bank of america': 'bank_of_america',
    'boa': 'bank_of_america',
    'citi': 'citi',
    'amex': 'american_express',
    'american express': 'american_express',
    'paypal': 'paypal',
    'venmo': 'venmo',
    'coinbase': 'coinbase',
    'binance': 'binance',
  }.entries) {
    if (name.contains(entry.key)) {
      ds = entry.value;
      break;
    }
  }
  return (detectedType: dt, detectedService: ds);
}

Future<String> encryptZkBeneficiaryLabelCiphertext(String label) async {
  final mvk = zk_mvk_store.ZkActiveMvk.current();
  if (mvk == null) throw StateError('Private vault key is unavailable.');
  final hierarchy = vk_hier.VaultKeyHierarchy(mvk);
  final metaKey = await hierarchy.metadataKey();
  final ct = await vk_hier.aesGcmWrap(metaKey, utf8.encode(label));
  return vk_hier.b64urlEncode(ct);
}

/// ZK client-finalize of a beneficiary label. Encrypts `label`
/// locally under the active vault's metadataKey and POSTs the
/// ciphertext to /vault/ciphertext/beneficiary-links. Returns true
/// on success, false on any failure (network, crypto, HTTP error).
///
/// Non-ZK vaults (no active MVK): returns true and does nothing,
/// because the label was already persisted in plaintext by the
/// upstream /beneficiary/create call.
Future<bool> tryZkFinalizeBeneficiaryLabelCiphertext({
  required String baseUrl,
  required String authToken,
  required int linkId,
  required String label,
}) async {
  final mvk = zk_mvk_store.ZkActiveMvk.current();
  if (mvk == null) return true; // legacy vault → already persisted
  try {
    final hierarchy = vk_hier.VaultKeyHierarchy(mvk);
    final metaKey = await hierarchy.metadataKey();
    final ct = await vk_hier.aesGcmWrap(metaKey, utf8.encode(label));
    final uri = Uri.parse('$baseUrl/vault/ciphertext/beneficiary-links');
    final resp = await http.post(
      uri,
      headers: <String, String>{
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $authToken',
      },
      body: jsonEncode(<String, dynamic>{
        'link_id': linkId,
        'passer_label_ciphertext': vk_hier.b64urlEncode(ct),
      }),
    );
    return resp.statusCode == 200;
  } catch (_) {
    return false;
  }
}

String? _displayLabelString(Object? value) {
  if (value is! String) return null;
  return value.trim().isEmpty ? null : value;
}

@visibleForTesting
Future<Map<String, dynamic>> resolveOwnerBeneficiaryLabelForDisplay(
  Map<String, dynamic> row, {
  SecretKey? mvk,
}) async {
  final out = Map<String, dynamic>.from(row);
  final plaintext = _displayLabelString(out['label']);
  if (plaintext != null) {
    out['label'] = plaintext;
    return out;
  }

  final encrypted = _displayLabelString(out['passer_label_ciphertext']);
  final activeMvk = mvk ?? zk_mvk_store.ZkActiveMvk.current();
  if (encrypted == null) return out;
  out['has_stored_label'] = true;
  if (activeMvk == null) return out;

  try {
    final hierarchy = vk_hier.VaultKeyHierarchy(activeMvk);
    final metaKey = await hierarchy.metadataKey();
    final labelBytes = await vk_hier.aesGcmUnwrap(
      metaKey,
      vk_hier.b64urlDecode(encrypted),
    );
    final label = utf8.decode(labelBytes);
    if (label.trim().isNotEmpty) {
      out['label'] = label;
    }
  } catch (_) {
    // Corrupt or unavailable owner-only metadata should not break the list.
  }
  return out;
}

/// Best-effort ZK finalize of the inferred metadata for a
/// just-uploaded file. Silent no-op when the vault is not
/// ZK-adopted (legacy vaults get the backend heuristic path). For
/// ZK vaults, encrypts the inferred values under metadataKey and
/// POSTs the ciphertext to /vault/ciphertext/uploaded-files.
///
/// Fail-closed: if the POST fails, the file remains stored with
/// NULL metadata — the correct privacy failure mode. No plaintext
/// fallback ever writes to the DB.
Future<void> tryZkFinalizeInferredUploadMetadataBestEffort({
  required String baseUrl,
  required String authToken,
  required String fileId,
  required String fileName,
  required String? contentType,
}) async {
  if (zk_mvk_store.ZkActiveMvk.current() == null) return;
  try {
    final at = inferAssetTypeForUpload(
      fileName: fileName,
      contentType: contentType,
    );
    final det = inferDetectedTypeAndServiceForUpload(fileName: fileName);
    final client = VaultAIClient(baseUrl: baseUrl);
    await client.tryZkUploadedFileCiphertextUpdate(
      baseUrl: baseUrl,
      authToken: authToken,
      fileId: fileId,
      assetType: at,
      detectedType: det.detectedType,
      detectedService: det.detectedService,
    );
  } catch (_) {
    // Fail-closed: leave the row with NULL metadata rather than
    // silently reverting to plaintext. Correct privacy tradeoff.
  }
}

/// Banner shown near the vault-file search UI when the active vault
/// is ZK-adopted. Semantic content search (embeddings-based) is
/// intentionally unavailable for ZK vaults: the backend refuses to
/// index encrypted content into a vector store on OpenAI's
/// embeddings API, and the client-finalized semantic flow is not
/// yet shipped. This banner tells the user honestly that content
/// search is unavailable — it must NOT imply indexing succeeded.
///
/// Renders as a no-op (SizedBox.shrink) for non-ZK vaults.
class ZkSemanticSearchUnavailableBanner extends StatelessWidget {
  const ZkSemanticSearchUnavailableBanner({super.key});

  @override
  Widget build(BuildContext context) {
    if (zk_mvk_store.ZkActiveMvk.current() == null) {
      return const SizedBox.shrink();
    }
    return Container(
      key: const Key('zk_semantic_search_unavailable_banner'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF3B82F6).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: const Color(0xFF3B82F6).withValues(alpha: 0.35),
        ),
      ),
      child: const Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.lock_outline, size: 18, color: Color(0xFF90CAF9)),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'Semantic content search is unavailable for this '
              'private vault. Filename search still works.',
              style: TextStyle(
                color: Color(0xFFCFE2FF),
                fontSize: 12,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Neutral, kind-only fallback rendering for ZK notifications.
///
/// The backend writes `title` and `body` as NULL for ZK/adopted
/// vaults (per the R3 privacy contract — no user-derived text ever
/// hits the DB in readable form). The notification bell UI must
/// still render *something* useful, without reconstructing user
/// text from server-side context. This function maps the neutral
/// `kind` slug to a fixed, generic (title, body) pair that:
///   * tells the user what happened at a categorical level,
///   * never quotes any user data (no vault_name, no device label,
///     no beneficiary label, no filename, no counterparty label),
///   * remains stable across locales' English fallback,
///   * gracefully covers unknown kinds by treating the kind slug as
///     the title in a normalized form.
///
/// File-scope so the mapping is testable in isolation and cannot
/// diverge across UI call sites.
Map<String, String> zkNotificationFallback(String? rawKind) {
  final kind = (rawKind ?? '').trim();
  switch (kind) {
    case 'transfer_requested':
      return const {
        'title': 'Beneficiary transfer requested',
        'body': 'A beneficiary linked to this vault has requested a '
            'transfer. Open the Inheritance page for details.',
      };
    case 'transfer_cancelled':
      return const {
        'title': 'Beneficiary transfer cancelled',
        'body': 'A pending beneficiary transfer for this vault was '
            'cancelled.',
      };
    case 'transfer_completed':
      return const {
        'title': 'Beneficiary transfer completed',
        'body': 'A beneficiary transfer for this vault has '
            'completed. Open the Inheritance page for details.',
      };
    case 'device_approved':
      return const {
        'title': 'Device approved',
        'body': 'A device on this vault was approved. Open the '
            'Devices page to review.',
      };
    case 'device_revoked':
      return const {
        'title': 'Device revoked',
        'body': 'A device on this vault was revoked. Open the '
            'Devices page to review.',
      };
    case 'device_approval_pending':
      return const {
        'title': 'Self-approval started on a new device',
        'body': 'A new device is pending self-approval. Open the '
            'Devices page to review or cancel.',
      };
    case 'device_self_approval_cancelled':
      return const {
        'title': 'Self-approval cancelled',
        'body': 'A device self-approval was cancelled.',
      };
    case 'credential_files':
      return const {
        'title': 'Saved credential files',
        'body': 'Files were added to this vault. Open the Vault to '
            'review.',
      };
    case 'upload':
      return const {
        'title': 'Upload activity',
        'body': 'An upload occurred on this vault.',
      };
    case '':
      return const {
        'title': 'Vault activity',
        'body': 'An update occurred on this vault.',
      };
    default:
      // Unknown / future kinds: normalize the slug so at least the
      // category surfaces without any user text.
      final title = kind
          .replaceAll('_', ' ')
          .split(' ')
          .where((w) => w.isNotEmpty)
          .map((w) => w[0].toUpperCase() + w.substring(1))
          .join(' ');
      return {
        'title': title.isEmpty ? 'Vault activity' : title,
        'body': 'An update of type "$kind" occurred on this vault.',
      };
  }
}

class _NotificationBell extends StatelessWidget {
  const _NotificationBell();

  String _ago(String? iso) {
    if (iso == null) return '';
    try {
      final t = DateTime.parse(iso).toLocal();
      final diff = DateTime.now().difference(t);
      if (diff.inMinutes < 1) return 'just now';
      if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
      if (diff.inHours < 24) return '${diff.inHours} h ago';
      return '${diff.inDays} d ago';
    } catch (_) {
      return '';
    }
  }

  void _openPanel(BuildContext context) async {
    final app = context.read<AppState>();
    await app.refreshNotifications();
    if (!context.mounted) return;

    showDialog(
      context: context,
      builder: (dialogCtx) {
        final screenSize = MediaQuery.of(dialogCtx).size;
        final dialogWidth = (screenSize.width - 32).clamp(240.0, 420.0);
        final listMaxHeight = (screenSize.height - 220).clamp(200.0, 480.0);
        final compact = screenSize.width < 400;
        return AlertDialog(
          backgroundColor: VaultColors.surfaceElevated,
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          contentPadding:
              EdgeInsets.fromLTRB(compact ? 14 : 20, 16, compact ? 14 : 20, 8),
          title: Row(
            children: [
              Expanded(
                child: Text(
                  AppLocalizations.of(dialogCtx).notificationsTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Consumer<AppState>(
                builder: (_, a, __) => TextButton(
                  onPressed: a.unreadNotificationCount == 0
                      ? null
                      : () => a.markNotificationRead(null),
                  child: Text(
                    AppLocalizations.of(dialogCtx).notificationsMarkAllRead,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: dialogWidth,
            child: Consumer<AppState>(
              builder: (_, a, __) {
                if (a.notifications.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Text(
                      'No notifications yet.',
                      style: TextStyle(color: VaultColors.textSecondary),
                    ),
                  );
                }
                return ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: listMaxHeight),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: a.notifications.length,
                    separatorBuilder: (_, __) =>
                        const Divider(color: Colors.white10, height: 1),
                    itemBuilder: (_, i) {
                      final n = a.notifications[i];
                      final isUnread = n['read_at'] == null;
                      // ZK notifications: title and body are NULL
                      // (backend refuses to persist user-derived
                      // text). Fall back to a neutral kind-based
                      // label without ever reconstructing user
                      // text server-side. Non-ZK rows still show
                      // their existing title/body verbatim.
                      final rawTitle = (n['title'] ?? '').toString();
                      final rawBody = (n['body'] ?? '').toString();
                      final needsFallback =
                          rawTitle.trim().isEmpty && rawBody.trim().isEmpty;
                      final fallback = needsFallback
                          ? zkNotificationFallback(
                              n['kind']?.toString(),
                            )
                          : const <String, String>{};
                      final displayTitle = rawTitle.trim().isNotEmpty
                          ? rawTitle
                          : (fallback['title'] ?? 'Vault activity');
                      final displayBody = rawBody.trim().isNotEmpty
                          ? rawBody
                          : (fallback['body'] ??
                              'An update occurred on this vault.');
                      return InkWell(
                        onTap: isUnread
                            ? () => a.markNotificationRead(
                                (n['id'] as num?)?.toInt())
                            : null,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              vertical: 12, horizontal: 4),
                          color: isUnread
                              ? VaultColors.accent.withValues(alpha: 0.05)
                              : null,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  if (isUnread)
                                    Container(
                                      width: 8,
                                      height: 8,
                                      margin: const EdgeInsets.only(right: 8),
                                      decoration: const BoxDecoration(
                                        color: VaultColors.accent,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                  Expanded(
                                    child: Text(
                                      displayTitle,
                                      style: TextStyle(
                                        fontWeight: isUnread
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        fontSize: 14,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    _ago(n['created_at']?.toString()),
                                    style: const TextStyle(
                                        color: VaultColors.textTertiary, fontSize: 11),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                displayBody,
                                style: const TextStyle(
                                    color: VaultColors.textSecondary,
                                    fontSize: 12,
                                    height: 1.4),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final unread = app.unreadNotificationCount;
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          IconButton(
            tooltip: 'Notifications',
            onPressed: () => _openPanel(context),
            icon: const Icon(Icons.notifications_outlined, size: 24),
          ),
          if (unread > 0)
            Positioned(
              right: 6,
              top: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: Colors.redAccent,
                  borderRadius: BorderRadius.circular(10),
                ),
                constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                child: Text(
                  unread > 9 ? '9+' : '$unread',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class LandingPage extends StatefulWidget {
  const LandingPage({super.key});

  @override
  State<LandingPage> createState() => _LandingPageState();
}

class _LandingPageState extends State<LandingPage> with RouteAware {
  bool _publicVisible = false;

  @override
  void initState() {
    super.initState();
    _scheduleGuard('initState');
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    final route = ModalRoute.of(context);
    if (route != null) {
      appRouteObserver.subscribe(this, route);
    }
  }

  @override
  void didPopNext() {
    super.didPopNext();
    if (_publicVisible) {
      setState(() {
        _publicVisible = false;
      });
    }
    _scheduleGuard('didPopNext');
  }

  void _scheduleGuard(String source) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // An initial deep link may keep `/` underneath its requested screen.
      // Only the current marketing route may redirect the Navigator.
      final currentRoute = ModalRoute.of(context);
      if (currentRoute?.isCurrent != true) return;
      final app = context.read<AppState>();

      if (!app.hydrated) {
        debugPrint(
          '[ROUTE-GUARD] landing loaded source=$source '
          'authed=${app.authed} unlocked=${app.unlocked} '
          'hydrated=false dest=null '
          'route=${ModalRoute.of(context)?.settings.name} '
          'redirectFired=false skipReason=not_hydrated',
        );
        return;
      }
      final dest = resolveLandingRedirect(
        authed: app.authed,
        unlocked: app.unlocked,
        lockedRoute: shouldBypassPublicLandingForAuth() ? '/unlock' : '/pin',
      );
      final routeName = ModalRoute.of(context)?.settings.name;
      debugPrint(
        '[ROUTE-GUARD] landing loaded source=$source '
        'authed=${app.authed} unlocked=${app.unlocked} '
        'hydrated=true dest=$dest '
        'route=$routeName '
        'redirectFired=${dest != null}',
      );
      if (dest != null) {
        Navigator.of(context).pushReplacementNamed(dest);
        return;
      }
      if (shouldBypassPublicLandingForAuth()) {
        Navigator.of(context).pushReplacementNamed('/login');
        return;
      }
      if (!_publicVisible) {
        setState(() {
          _publicVisible = true;
        });
      }
    });
  }

  @override
  void dispose() {
    appRouteObserver.unsubscribe(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_publicVisible) {
      return const Scaffold();
    }

    final w = MediaQuery.of(context).size.width;
    final isMobile = w < 900;

    return Scaffold(
      appBar: TopNavBar(isMobile: w < 760),
      body: ListView(
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: isMobile ? 18 : 28,
                  vertical: isMobile ? 24 : 52,
                ),
                child: isMobile
                    ? const Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _HeroText(),
                          SizedBox(height: 24),
                          _HeroCard(),
                        ],
                      )
                    : const Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: _HeroText()),
                          SizedBox(width: 40),
                          Expanded(child: _HeroCard()),
                        ],
                      ),
              ),
            ),
          ),
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: isMobile ? 18 : 28,
                  vertical: 24,
                ),
                child: const PublicHomepageDetails(),
              ),
            ),
          ),
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: isMobile ? 18 : 28),
                child: const PublicHomepageFinalCta(),
              ),
            ),
          ),
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: isMobile ? 18 : 28,
                  vertical: 24,
                ),
                child: PublicLandingFooter(
                  onHelpCenter: () => openHelpCenter(
                    context,
                    mode: hc.HelpCenterMode.public,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroText extends StatelessWidget {
  const _HeroText();

  @override
  Widget build(BuildContext context) => const PublicHomepageHero();
}

class _HeroCard extends StatelessWidget {
  const _HeroCard();

  @override
  Widget build(BuildContext context) => const PublicHomepageDemo();
}

Future<void> _registerDeviceBestEffort(String authToken) async {
  try {
    final id = currentDeviceId() ?? await getOrCreateDeviceId();
    await VaultAIClient(baseUrl: backendBaseUrl).registerDevice(
      authToken: authToken,
      deviceId: id,
      label: currentDeviceLabel(),
    );
  } catch (_) {}
}

void _refreshSessionListsBestEffort(AppState app) {
  unawaited(() async {
    try {
      await app.refreshAvailableVaults();
    } catch (_) {}
    try {
      await app.refreshNotifications();
    } catch (_) {}
  }());
}

/// Decide whether a failed consume call should keep the pending
/// token around for a later login attempt.
///
/// Only ``INH-DEV-004`` (the caller's current session is not the
/// inherited owner) means "we may still succeed on a subsequent
/// login to a different account". Every other error — expired,
/// replayed, wrong device, revoked release, missing session — makes
/// the token permanently useless, so we clear it and let the user
/// go through the reveal → authorize flow again if they need to.
///
/// Exposed as a top-level function for unit tests.
bool shouldPreservePendingInheritanceToken(String errorText) {
  return errorText.contains('INH-DEV-004');
}

@visibleForTesting
enum InheritanceRevealLocalKeyStatus {
  ready,
  invalidPin,
  missingLocalKey,
}

@visibleForTesting
class InheritanceRevealLocalKeyResult {
  final InheritanceRevealLocalKeyStatus status;
  final SecretKey? skVault;
  final String reason;

  const InheritanceRevealLocalKeyResult._(
    this.status,
    this.skVault,
    this.reason,
  );

  const InheritanceRevealLocalKeyResult.ready(
    SecretKey skVault, {
    String reason = 'ready',
  }) : this._(InheritanceRevealLocalKeyStatus.ready, skVault, reason);

  const InheritanceRevealLocalKeyResult.invalidPin({
    String reason = 'invalid_pin',
  }) : this._(InheritanceRevealLocalKeyStatus.invalidPin, null, reason);

  const InheritanceRevealLocalKeyResult.missingLocalKey({
    String reason = 'missing_local_key',
  }) : this._(InheritanceRevealLocalKeyStatus.missingLocalKey, null, reason);
}

typedef InheritanceCachedPinCheck = Future<bool?> Function(String pin);
typedef InheritanceUnlockWithPin = Future<bool> Function(String pin);
typedef InheritanceSkReader = SecretKey? Function();
typedef InheritanceSkVaultIdReader = String? Function();
typedef InheritanceSkRehydrate = Future<SecretKey?> Function(String pin);

@visibleForTesting
class InheritanceRevealLoginIdentifier {
  final String? vaultName;
  final String? vaultHandle;
  final String source;

  const InheritanceRevealLoginIdentifier({
    required this.vaultName,
    required this.vaultHandle,
    required this.source,
  });

  bool get hasIdentifier =>
      (vaultName != null && vaultName!.isNotEmpty) ||
      (vaultHandle != null && vaultHandle!.isNotEmpty);
}

String? _nonEmptyTrimmed(String? value) {
  final trimmed = value?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

String inheritanceRevealIdFingerprint(String? value) {
  final trimmed = _nonEmptyTrimmed(value);
  if (trimmed == null) return '-';
  return _fp12(Uint8List.fromList(utf8.encode(trimmed)));
}

void inheritanceRevealDiag(String branch, [Map<String, Object?>? data]) {
  final payload = data == null
      ? ''
      : data.entries.map((e) => '${e.key}=${e.value}').join(' ');
  // Values passed here must be closed-set branch names, booleans,
  // or short one-way fingerprints only. Never pass PINs, keys,
  // tokens, ciphertext, or decrypted values.
  releaseWebDiagnosticPrint(
    '[inheritance-reveal-diag] branch=$branch $payload',
  );
}

@visibleForTesting
InheritanceRevealLoginIdentifier selectInheritanceRevealLoginIdentifier({
  required String? vaultName,
  required String? lastVaultName,
  required String? vaultHandle,
}) {
  final handle = _nonEmptyTrimmed(vaultHandle);
  if (handle != null) {
    return InheritanceRevealLoginIdentifier(
      vaultName: null,
      vaultHandle: handle,
      source: 'stored_vault_handle',
    );
  }

  final name = _nonEmptyTrimmed(vaultName) ?? _nonEmptyTrimmed(lastVaultName);
  if (name == null) {
    return const InheritanceRevealLoginIdentifier(
      vaultName: null,
      vaultHandle: null,
      source: 'none',
    );
  }
  if (vh.isExplicitVaultHandleEntry(name)) {
    return InheritanceRevealLoginIdentifier(
      vaultName: null,
      vaultHandle: name,
      source: 'name_is_vault_handle',
    );
  }
  return InheritanceRevealLoginIdentifier(
    vaultName: name,
    vaultHandle: null,
    source: vaultName != null && vaultName.trim().isNotEmpty
        ? 'vault_name'
        : 'last_vault_name',
  );
}

@visibleForTesting
Future<InheritanceRevealLocalKeyResult> resolveInheritanceRevealLocalKey({
  required String vaultId,
  required String pin,
  required InheritanceCachedPinCheck cachedPinMatches,
  required InheritanceUnlockWithPin unlockWithPin,
  required InheritanceSkReader currentSk,
  required InheritanceSkVaultIdReader currentSkVaultId,
  required InheritanceSkRehydrate rehydrateSkWithPin,
}) async {
  SecretKey? usableCurrentSk() {
    final sk = currentSk();
    if (sk == null) return null;
    if (currentSkVaultId() != vaultId) return null;
    return sk;
  }

  final cachedMatch = await cachedPinMatches(pin);
  if (cachedMatch == false) {
    return const InheritanceRevealLocalKeyResult.invalidPin(
      reason: 'cached_pin_mismatch',
    );
  }
  if (cachedMatch == null) {
    final unlocked = await unlockWithPin(pin);
    if (!unlocked) {
      return const InheritanceRevealLocalKeyResult.invalidPin(
        reason: 'pin_unlock_rejected',
      );
    }
  }

  final active = usableCurrentSk();
  if (active != null) {
    return InheritanceRevealLocalKeyResult.ready(
      active,
      reason: 'active_sk_ready',
    );
  }

  final rehydrated = await rehydrateSkWithPin(pin);
  if (rehydrated != null) {
    return InheritanceRevealLocalKeyResult.ready(
      rehydrated,
      reason: 'rehydrated_sk_ready',
    );
  }
  final afterRehydrate = usableCurrentSk();
  if (afterRehydrate != null) {
    return InheritanceRevealLocalKeyResult.ready(
      afterRehydrate,
      reason: 'active_sk_ready_after_rehydrate',
    );
  }
  return const InheritanceRevealLocalKeyResult.missingLocalKey(
    reason: 'missing_sk_after_rehydrate',
  );
}

/// Best-effort consume of any pending inheritance device-enrollment
/// token immediately after a successful login. If the token matches
/// the account the caller just logged in to (and the current device),
/// the backend flips the device row to ``trusted`` and returns 200 —
/// no second manual step is required.
///
/// If no token is pending (the vast majority of logins), this is a
/// silent no-op so normal login behaviour is unchanged for every
/// non-inheritance user.
Future<void> _autoConsumeInheritanceTokenIfPresent(
  String authToken,
  AppState app,
) async {
  final token = app.pendingInheritanceDeviceToken;
  if (token == null || token.isEmpty) return;
  try {
    await VaultAIClient(baseUrl: backendBaseUrl)
        .consumeInheritanceDeviceAuthorization(
      token: token,
      authToken: authToken,
    );
    // Success: this device is trusted on the inherited account
    // and the one-time token is now consumed server-side. Clear it
    // so a re-login doesn't try to replay.
    app.pendingInheritanceDeviceToken = null;
    _notifyNewDeviceTrustedIfNeeded(true);
  } catch (e) {
    final msg = e.toString();
    if (shouldPreservePendingInheritanceToken(msg)) {
      // Wrong account — the caller might log in as the inherited
      // owner on the next attempt.
      vlog('inheritance.consume.wrong_account', const {});
      return;
    }
    vlog('inheritance.consume.exhausted', {'error': msg});
    app.pendingInheritanceDeviceToken = null;
  }
}

void _notifyNewDeviceTrustedIfNeeded(bool flag) {
  if (!flag) return;
  final messenger = rootScaffoldMessengerKey.currentState;
  if (messenger == null) return;

  final ctx = messenger.context;
  String label = 'New device trusted.';
  try {
    label = AppLocalizations.of(ctx).snackDeviceTrusted;
  } catch (_) {}
  messenger.clearSnackBars();
  messenger.showSnackBar(
    SnackBar(
      content: Text(label),
      behavior: SnackBarBehavior.floating,
    ),
  );
}

Widget _authAutofillScaffold({
  required PreferredSizeWidget appBar,
  required Widget body,
}) {
  final scaffold = Scaffold(appBar: appBar, body: body);
  // Web PIN input is not a browser password. Native autofill stays unchanged.
  return kIsWeb
      ? scaffold
      : AutofillGroup(
          onDisposeAction: AutofillContextAction.cancel,
          child: scaffold,
        );
}

// Auth cards keep their portrait centering while their contents can scroll
// inside the height left by the app bar, safe area and on-screen keyboard.
Widget _authScrollableCardBody({
  required double width,
  required Widget child,
}) =>
    SafeArea(
      child: Center(
        child: SizedBox(
          width: width,
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: child,
          ),
        ),
      ),
    );

Widget _authGuardProgress() => const Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text('Preparing sign-in…'),
          ],
        ),
      ),
    );

Widget _authErrorBox(String text) {
  return Container(
    width: double.infinity,
    margin: const EdgeInsets.only(top: 10),
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(
      color: Colors.red.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: Colors.red.withValues(alpha: 0.25)),
    ),
    child: Text(text, style: const TextStyle(color: Colors.redAccent)),
  );
}

Future<Map<String, dynamic>> _zkHttpPost(
  String path,
  Map<String, dynamic> body, {
  String? bearerToken,
}) async {
  final uri = zkLoginRequestUri(
    backendBaseUrl: backendBaseUrl,
    path: path,
    isWeb: kIsWeb,
    pageUri: Uri.base,
  );
  final headers = <String, String>{'Content-Type': 'application/json'};
  if (kEnableFileV2UiRead) {
    headers['X-SVaultAI-File-V2-Reader'] = '1';
  }
  if ((path == '/auth/zk-login-finalize' ||
          path == '/vault/metadata-migration/files/refresh-offers') &&
      kSignedReadOffersClientEnabled) {
    if (!kEnableFileV2UiRead) {
      throw OpaqueUnavailable('Signed offers need the V2 reader.');
    }
    headers['X-SVaultAI-Pin-Free-Read-Offers'] = '1';
  }
  if (path == '/auth/zk-login-finalize' && kSignedFileCreateClientEnabled) {
    if (!kSignedReadOffersClientEnabled ||
        !kEnableFileV2UiRead || !kEnableNewFileV2Upload) {
      throw OpaqueUnavailable('Signed file creation needs the V2 writer.');
    }
    headers['X-SVaultAI-Pin-Free-File-Create'] = '1';
  }
  if (path == '/auth/zk-login-finalize' && kSignedFileMutationClientEnabled) {
    if (!kSignedReadOffersClientEnabled || !kEnableFileV2UiRead ||
        !kEnableZkLegacyFileRename || !kEnableZkLegacyFileDeleteProof) {
      throw OpaqueUnavailable(
          'Signed file mutation needs private rename and delete.');
    }
    headers['X-SVaultAI-Pin-Free-File-Mutation'] = '1';
  }
  if ((path == '/auth/zk-login-finalize' ||
          path == '/vault/metadata-migration/files/refresh-offers') &&
      kSignedPrivateChatClientEnabled) {
    if (!kSignedPrivateChatLocalReadersReady ||
        !kSignedReadOffersClientEnabled || !kEnableZkPrivateChat ||
        !kEnableFileV2UiRead) {
      throw OpaqueUnavailable('Signed private chat needs complete local readers.');
    }
    headers['X-SVaultAI-Pin-Free-Private-Chat'] = '1';
  }
  if (path == '/auth/zk-login-finalize' &&
      kSignedPasswordAnalysisClientEnabled) {
    if (!kSignedReadOffersClientEnabled || !kEnableFileV2UiRead) {
      throw OpaqueUnavailable(
          'Signed password analysis needs the local reader.');
    }
    headers['X-SVaultAI-Pin-Free-Password-Analysis'] = '1';
  }
  if (path == '/auth/zk-login-finalize' && kSignedBeneficiaryClientEnabled) {
    if (!kSignedReadOffersClientEnabled || !kEnableFileV2UiRead ||
        !kEnableZkBeneficiaryProof || !kEnableZkBeneficiaryV2Pairing) {
      throw OpaqueUnavailable(
          'Signed beneficiary access needs the private pairing flow.');
    }
    headers['X-SVaultAI-Pin-Free-Beneficiary'] = '1';
  }
  if (path == '/auth/zk-login-finalize' && kSignedAuthDeviceClientEnabled) {
    if (!kSignedReadOffersClientEnabled || !kEnableFileV2UiRead ||
        !kEnableZkPendingDeviceProof) {
      throw OpaqueUnavailable(
          'Signed auth and device access needs pending OPAQUE proof.');
    }
    headers['X-SVaultAI-Pin-Free-Auth-Device'] = '1';
  }
  if (path == '/auth/zk-login-finalize' && kSignedImportClientEnabled) {
    if (!kSignedReadOffersClientEnabled || !kEnableFileV2UiRead ||
        !kEnableZkImportSessionActions) {
      throw OpaqueUnavailable(
          'Signed import needs private import bookkeeping.');
    }
    headers['X-SVaultAI-Pin-Free-Import'] = '1';
  }
  if (path == '/auth/zk-login-finalize' && kSignedMemoryClientEnabled) {
    if (!kSignedReadOffersClientEnabled) {
      throw OpaqueUnavailable('Signed Memory access needs private reads.');
    }
    headers['X-SVaultAI-Pin-Free-Memory'] = '1';
    if (kEnableLegacyMemoryV2ActiveMutation) {
      headers['X-SVaultAI-Memory-Active-Copy'] = '1';
    }
    if (kEnableLegacyMemoryV2OnDemandAccess) {
      headers['X-SVaultAI-Memory-On-Demand'] = '1';
    }
  }
  if (path == '/auth/zk-login-finalize' ||
      path == '/auth/zk-register-finalize') {
    headers.addAll(strictPinFreeAuthHeaders(
      path,
      privateOnlyBuild: kPrivateOnlyUnlockEnabled,
      clientReady:
          kZkPrivateOnlyClientReady && kPrivateWalletFeatureParityReady,
    ));
  }
  if (path == '/auth/zk-pin-verifier-retire') {
    if (!kEnablePinVerifierRetirement || !kZkPrivateOnlyClientReady ||
        !kPrivateWalletFeatureParityReady) {
      throw StateError('PIN verifier retirement is unavailable');
    }
    headers.addAll(strictPinFreeClientHeaders(
      privateOnlyBuild: kPrivateOnlyUnlockEnabled,
      clientReady: kZkPrivateOnlyClientReady && kPrivateWalletFeatureParityReady,
    ));
  }
  final deviceId = apiClientDeviceId();
  if (deviceId != null && deviceId.isNotEmpty) {
    headers['X-Device-Id'] = deviceId;
  }
  if (bearerToken != null && bearerToken.isNotEmpty) {
    headers['Authorization'] = 'Bearer $bearerToken';
  }
  final requestBody = Map<String, dynamic>.from(body);
  if (path == '/auth/zk-login-finalize' &&
      deviceId != null &&
      deviceId.isNotEmpty) {
    requestBody.putIfAbsent('device_id', () => deviceId);
  }
  assertPrivateOnlyPinFreeBody(requestBody);
  final response = await http
      .post(
        uri,
        headers: headers,
        body: jsonEncode(requestBody),
      )
      .timeout(const Duration(seconds: 30));
  throwIfClientUpgradeRequired(response.statusCode, response.body);
  if (response.statusCode == 429) {
    throw AuthRetryException.fromResponse(
      responseBody: response.body,
      retryAfter: response.headers['retry-after'],
    );
  }
  if (response.statusCode == 503 &&
      isAuthServiceUnavailableResponse(response.body)) {
    throw const AuthServiceUnavailableException();
  }
  if (response.statusCode < 200 || response.statusCode >= 300) {
    throw Exception(
      'ZK POST $path failed ${response.statusCode}',
    );
  }
  final decoded = jsonDecode(response.body);
  if (decoded is! Map<String, dynamic>) {
    throw Exception('ZK POST $path returned non-object body');
  }
  return decoded;
}

Future<Map<String, dynamic>> _zkHttpGet(
  String path, {
  String? bearerToken,
}) async {
  final uri = Uri.parse('$backendBaseUrl$path');
  final headers = <String, String>{};
  if (bearerToken != null && bearerToken.isNotEmpty) {
    headers['Authorization'] = 'Bearer $bearerToken';
  }
  final deviceId = apiClientDeviceId();
  if (deviceId != null && deviceId.isNotEmpty) {
    headers['X-Device-Id'] = deviceId;
  }
  final response = await http.get(uri, headers: headers);
  throwIfClientUpgradeRequired(response.statusCode, response.body);
  if (response.statusCode < 200 || response.statusCode >= 300) {
    throw Exception(
      'ZK GET $path failed ${response.statusCode}',
    );
  }
  final decoded = jsonDecode(response.body);
  if (decoded is! Map<String, dynamic>) {
    return <String, dynamic>{};
  }
  return decoded;
}

/// Client-held wallet key access is bound to one unlocked OPAQUE session.
/// The V2 service stages ciphertext, then verifies local readback before
/// publishing a new wallet. A stale route cannot keep using the prior MVK.
WalletV2ActiveClient? _walletV2ClientFor(
  AppState app, {
  bool migrationOnly = false,
}) {
  if (migrationOnly
      ? !kEnableWalletV2UiMigration
      : !kEnableWalletV2UiRead) {
    return null;
  }
  final token = app.sessionToken;
  final vaultId = app.vaultId;
  final handle = app.vaultHandle;
  final epoch = app._sessionEpoch;
  final mvk = zk_mvk_store.ZkActiveMvk.current();
  final deviceId = apiClientDeviceId();
  if (!app.unlocked || token == null || vaultId == null ||
      handle == null || handle.isEmpty || mvk == null ||
      deviceId == null || deviceId.isEmpty ||
      zk_mvk_store.ZkActiveMvk.currentVaultId() != vaultId ||
      zk_mvk_store.ZkActiveMvk.currentVaultHandle() != handle) {
    return null;
  }
  bool current() => app.unlocked && app._isCurrentSession(token, epoch) &&
      app.vaultId == vaultId && app.vaultHandle == handle &&
      apiClientDeviceId() == deviceId &&
      identical(zk_mvk_store.ZkActiveMvk.current(), mvk) &&
      zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId &&
      zk_mvk_store.ZkActiveMvk.currentVaultHandle() == handle;
  return WalletV2ActiveClient(
    codec: WalletV2EnvelopeCodec(mvk),
    accessIsCurrent: current,
    creationEnabled: kEnableWalletV2UiCreate,
    post: (path, body) async {
      if (!current()) throw StateError('Wallet access changed');
      final response = await _zkHttpPost(path, body, bearerToken: token);
      if (!current()) throw StateError('Wallet access changed');
      return response;
    },
    get: (path) async {
      if (!current()) throw StateError('Wallet access changed');
      final response = await _zkHttpGet(path, bearerToken: token)
          .timeout(const Duration(seconds: 30));
      if (!current()) throw StateError('Wallet access changed');
      return response;
    },
  );
}

/// Save only locally verified MVK copies of older sensitive wallet backups.
/// PIN entry stays on the owner device; the export uses a one-time OPAQUE
/// proof, and no old record is deleted or made available to the server.
WalletBackupV2Preparation _walletBackupPreparationForSource({
  required legacy_export.LegacyCiphertextExportClient export,
  required legacy_codec.LegacyCiphertextMigrationCodec codec,
  required SecretKey mvk,
  required String vaultId,
  required String token,
  required bool Function() accessIsCurrent,
}) {
  if (!kEnableWalletBackupV2Preparation) {
    throw StateError('Private wallet backup preparation is disabled');
  }
  return WalletBackupV2Preparation(
    export: export,
    legacyCodec: codec,
    mvk: mvk,
    vaultId: vaultId,
    accessIsCurrent: accessIsCurrent,
    post: (path, body) async {
      if ((path != '/vault/wallet-backup-v2' &&
              !RegExp(
                r'^/vault/wallet-backup-v2/wb2_[A-Za-z0-9_-]{43}/bind-legacy-source$',
              ).hasMatch(path)) ||
          !accessIsCurrent()) {
        throw StateError('Wallet backup access changed');
      }
      assertPrivateOnlyPinFreeBody(body);
      final response = await _zkHttpPost(path, body, bearerToken: token);
      if (!accessIsCurrent()) throw StateError('Vault access changed');
      return response;
    },
    get: (path) async {
      if (path != '/vault/wallet-backup-v2' &&
          !RegExp(r'^/vault/wallet-backup-v2/[A-Za-z0-9_-]{16,128}$')
              .hasMatch(path)) {
        throw StateError('Invalid wallet backup path');
      }
      if (!accessIsCurrent()) throw StateError('Vault access changed');
      final response = await _zkHttpGet(path, bearerToken: token);
      if (!accessIsCurrent()) throw StateError('Vault access changed');
      return response;
    },
  );
}

Future<WalletBackupV2PreparationResult> prepareSensitiveWalletBackupsForOwner(
  AppState app, {
  required Future<String?> Function() promptPin,
}) async {
  if (!kEnableWalletBackupV2Preparation) {
    throw StateError('Private wallet backup preparation is disabled');
  }
  final token = app.sessionToken;
  final vaultId = app.vaultId;
  final mvk = zk_mvk_store.ZkActiveMvk.current();
  if (token == null || vaultId == null || mvk == null ||
      zk_mvk_store.ZkActiveMvk.currentVaultId() != vaultId) {
    throw StateError('Unlock your vault before preparing saved secrets');
  }
  final source = await createLocalLegacyPasswordSourceForActiveVault(
    app, promptPin: promptPin,
  );
  try {
    if (!source.stillCurrent()) throw StateError('Vault access changed');
    return await _walletBackupPreparationForSource(
      export: source.export,
      codec: source.codec,
      mvk: mvk,
      vaultId: vaultId,
      token: token,
      accessIsCurrent: source.stillCurrent,
    ).prepareAll();
  } finally {
    source.close();
  }
}

/// Read one private encrypted wallet backup after a fresh OPAQUE proof.
WalletBackupV2Reader? walletBackupV2ReaderFor(
  AppState app, {
  required Future<String?> Function() promptPin,
}) {
  if (!kEnableWalletBackupV2Read) return null;
  final token = app.sessionToken;
  final vaultId = app.vaultId;
  final handle = app.vaultHandle;
  final epoch = app._sessionEpoch;
  final foregroundEpoch = app._sessionProbeEpoch;
  final terminationGeneration = st.SessionTermination.instance.generation;
  final mvk = zk_mvk_store.ZkActiveMvk.current();
  final deviceId = apiClientDeviceId();
  if (!app.authed || !app.unlocked || !app._sessionForeground ||
      app.sessionVerificationBlocked ||
      st.SessionTermination.instance.isTerminated ||
      token == null || vaultId == null ||
      handle == null || handle.isEmpty || mvk == null ||
      deviceId == null || deviceId.isEmpty ||
      zk_mvk_store.ZkActiveMvk.currentVaultId() != vaultId ||
      zk_mvk_store.ZkActiveMvk.currentVaultHandle() != handle) {
    return null;
  }
  bool current() => app.authed && app.unlocked &&
      app._sessionForeground && !app.sessionVerificationBlocked &&
      app._sessionProbeEpoch == foregroundEpoch &&
      st.SessionTermination.instance.generation == terminationGeneration &&
      !st.SessionTermination.instance.isTerminated &&
      app._isCurrentSession(token, epoch) &&
      app.vaultId == vaultId && app.vaultHandle == handle &&
      apiClientDeviceId() == deviceId &&
      identical(zk_mvk_store.ZkActiveMvk.current(), mvk) &&
      zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId &&
      zk_mvk_store.ZkActiveMvk.currentVaultHandle() == handle;
  return WalletBackupV2Reader(
    mvk: mvk,
    vaultId: vaultId,
    accessIsCurrent: current,
    verifyOwner: () async {
      if (!current()) throw StateError('Wallet backup access changed');
      final pin = await promptPin();
      if (pin == null) throw StateError('Wallet backup view cancelled');
      if (!current()) throw StateError('Wallet backup access changed');
      await _zkActionProof(app, token, pin);
      if (!current()) throw StateError('Wallet backup access changed');
    },
    get: (path) async {
      if (path != '/vault/wallet-backup-v2' &&
          !RegExp(r'^/vault/wallet-backup-v2/wb2_[A-Za-z0-9_-]{43}$')
              .hasMatch(path)) {
        throw StateError('Invalid wallet backup path');
      }
      if (!current()) throw StateError('Wallet backup access changed');
      final response = await _zkHttpGet(path, bearerToken: token)
          .timeout(const Duration(seconds: 30));
      if (!current()) throw StateError('Wallet backup access changed');
      return response;
    },
  );
}

/// Fire-and-forget lazy metadata migration triggered after unlock.
///
/// 2026-07-22 (2) — CORRECTED after the crypto-context refactor.
/// The prior version read the MVK from `_VaultCrypto._keyCache` and
/// re-published it to `ZkActiveMvk`. That is now WRONG: the
/// atomic-context refactor's legacy-mirror step overwrites the
/// _keyCache slot with the PBKDF2 vault key (so `/chat` decrypt
/// works), so reading _keyCache here would publish the PBKDF2 key
/// as if it were the MVK — silently corrupting every downstream ZK
/// metadata encrypt.
///
/// New source of truth for MVK: [ZkActiveMvk.current] — populated
/// EXPLICITLY at each ZK login/signup site right after OPAQUE
/// unwrap. This helper only publishes when a live MVK is already
/// visible (i.e. the caller went through a ZK path); legacy vaults
/// have no MVK and this helper safely no-ops for them.
void _scheduleMetadataMigration({required AppState app, required String pin}) {
  final token = app.sessionToken;
  final vaultName = app.vaultName;
  final vaultId = app.vaultId;
  if (token == null || vaultName == null || vaultId == null) return;
  // Read the MVK from the authoritative ZK-metadata store. Legacy
  // vaults leave this null; the migration is a no-op there.
  final mvk = zk_mvk_store.ZkActiveMvk.current();
  if (mvk == null) return;

  unawaited(mmc.runMetadataMigrationBestEffort(
    mvk: mvk,
    sessionToken: token,
    post: _zkHttpPost,
    get: _zkHttpGet,
    proofProvider: () => _zkActionProof(app, token, pin),
    afterFileRepair: (_) async {
      if (!kSignedReadOffersClientEnabled || !kEnableFileV2UiRead ||
          ZkPinFreeFileSession.instance.listOfferedForToken(token) ||
          !app.unlocked || app.sessionToken != token || app.vaultId != vaultId ||
          !identical(zk_mvk_store.ZkActiveMvk.current(), mvk)) return;
      final proof = await _zkActionProof(app, token, pin);
      if (!app.unlocked || app.sessionToken != token ||
          !identical(zk_mvk_store.ZkActiveMvk.current(), mvk)) return;
      final response = await _zkHttpPost(
        '/vault/metadata-migration/files/refresh-offers',
        {'zk_proof_token': proof}, bearerToken: token,
      );
      await app.adoptRefreshedFileOffers(
        expectedToken: token, expectedMvk: mvk,
        response: response,
        requestPrivateChat: kSignedPrivateChatClientEnabled,
      );
    },
  ));
}

Future<({
  legacy_export.LegacyCiphertextExportClient export,
  legacy_codec.LegacyCiphertextMigrationCodec codec,
  Future<String> Function() proof,
  bool Function() stillCurrent,
  void Function() close,
})> createLocalLegacyPasswordSourceForActiveVault(
  AppState app, {
  required Future<String?> Function() promptPin,
  void Function()? requireProofLeaseActive,
}) async {
  final token = app.sessionToken;
  final vaultId = app.vaultId;
  final vaultName = app.vaultName;
  final handle = app.vaultHandle;
  final mvk = zk_mvk_store.ZkActiveMvk.current();
  if (token == null || vaultId == null || vaultName == null ||
      handle == null || handle.isEmpty || mvk == null ||
      !app.authed || !app.unlocked || !app._sessionForeground ||
      app.sessionVerificationBlocked) {
    throw StateError('Unlock this vault before checking older passwords');
  }
  final sessionEpoch = app._sessionEpoch;
  final foregroundEpoch = app._sessionProbeEpoch;
  final terminationGeneration = st.SessionTermination.instance.generation;
  bool current() => app.authed && app.unlocked &&
      app._sessionForeground && !app.sessionVerificationBlocked &&
      app.sessionToken == token && app.vaultId == vaultId &&
      app.vaultName == vaultName && app.vaultHandle == handle &&
      app._sessionEpoch == sessionEpoch &&
      app._sessionProbeEpoch == foregroundEpoch &&
      st.SessionTermination.instance.generation == terminationGeneration &&
      !st.SessionTermination.instance.isTerminated &&
      zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId &&
      identical(zk_mvk_store.ZkActiveMvk.current(), mvk);
  void requireCurrent() {
    if (!current()) throw StateError('Vault session changed');
  }
  final action = ephemeral_file.EphemeralLegacyFileAction(
    promptPin: promptPin,
    verifyPin: (pin) async {
      requireCurrent();
      final proof = await _zkActionProof(app, token, pin);
      requireProofLeaseActive?.call();
      return proof;
    },
    deriveKey: (pin) => _ephemeralLegacyContentKey(
      app: app, token: token, vaultId: vaultId, pin: pin,
      accessIsCurrent: current,
    ),
    accessIsCurrent: current,
  );
  try {
    final legacyKey = await action.open();
    requireCurrent();
    final export = legacy_export.LegacyCiphertextExportClient(
      proofProvider: action.proof,
      post: (path, body) async {
        if (path != '/vault/legacy-ciphertext/export/start' &&
            path != '/vault/legacy-ciphertext/export/page') {
          throw StateError('Unsupported older password export route');
        }
        requireCurrent();
        assertPrivateOnlyPinFreeBody(body);
        final reply = await _zkHttpPost(path, body, bearerToken: token);
        requireCurrent();
        return reply;
      },
    );
    return (
      export: export,
      codec: legacy_codec.LegacyCiphertextMigrationCodec(
        legacyKey: legacyKey, mvk: mvk,
      ),
      proof: action.proof,
      stillCurrent: current,
      close: () {
        export.clearGrant();
        action.close();
      },
    );
  } catch (_) {
    action.close();
    rethrow;
  }
}

Future<void> _prepareOlderMemoriesOnDemand({
  required AppState app,
  required BuildContext promptContext,
}) async {
  if (!kEnableLegacyMemoryV2OnDemandAccess) {
    throw StateError('Older Memory access is unavailable');
  }
  final pinLease = RenewableLegacyStagePinLease(promptPin: () {
    if (!promptContext.mounted) throw StateError('Memory screen closed');
    return _promptForActionPin(promptContext, 'Open older memories');
  });
  try {
    final source = await createLocalLegacyPasswordSourceForActiveVault(
      app,
      promptPin: pinLease.requireOrPrompt,
      requireProofLeaseActive: pinLease.requireActive,
    );
    try {
      final token = app.sessionToken;
      if (token == null || !source.stillCurrent()) {
        throw StateError('Vault session changed');
      }
      final activeInventory = await VaultAIClient(baseUrl: backendBaseUrl)
          .listZkMemories(authToken: token, limit: 0);
      if (!source.stillCurrent()) throw StateError('Vault session changed');
      final verifiedSnapshots = <int, String>{};
      for (final row in activeInventory['items'] as List? ?? const []) {
        if (row is Map && row['owner_verified'] == true &&
            row['legacy_memory_id'] is int &&
            row['source_snapshot'] is String) {
          verifiedSnapshots[row['legacy_memory_id'] as int] =
              row['source_snapshot'] as String;
        }
      }
      await memory_prep.LegacyMemoryV2Preparation(
        export: source.export,
        codec: source.codec,
        mvk: source.codec.mvk,
        proofProvider: source.proof,
        accessIsCurrent: source.stillCurrent,
        confirmAfterReadback: true,
        post: (path, body) async {
          if (!RegExp(
                  r'^/vault/memory/legacy-copy/[1-9][0-9]*/(stage|confirm)$')
              .hasMatch(path)) {
            throw StateError('Unsupported older Memory action');
          }
          if (!source.stillCurrent()) throw StateError('Vault session changed');
          assertPrivateOnlyPinFreeBody(body);
          final reply = await _zkHttpPost(path, body, bearerToken: token);
          if (!source.stillCurrent()) throw StateError('Vault session changed');
          return reply;
        },
        get: (path) async {
          if (!RegExp(r'^/vault/memory/legacy-copy/[1-9][0-9]*/readback$')
              .hasMatch(path)) {
            throw StateError('Unsupported older Memory readback');
          }
          if (!source.stillCurrent()) throw StateError('Vault session changed');
          final reply = await _zkHttpGet(path, bearerToken: token);
          if (!source.stillCurrent()) throw StateError('Vault session changed');
          return reply;
        },
      ).prepare(
        maxRecords: 5000,
        existingVerifiedSnapshots: verifiedSnapshots,
      );
    } finally {
      source.close();
    }
  } finally {
    pinLease.clear();
  }
}

Future<void> _mutatePreparedLegacyMemory({
  required AppState app,
  required BuildContext promptContext,
  required Map<String, dynamic> current,
  Map<String, dynamic>? updated,
}) async {
  if (!kEnableLegacyMemoryV2ActiveMutation ||
      current['legacy_memory_id'] is! int) {
    throw StateError('Older Memory editing is unavailable');
  }
  final token = app.sessionToken;
  if (token == null) throw StateError('Unlock your vault');
  String? expectedMemoryGeneration;
  if (updated != null) {
    final inventory = await VaultAIClient(baseUrl: backendBaseUrl)
        .listZkMemories(authToken: token, limit: 0);
    if (inventory['unavailable_count'] != 0 ||
        inventory['generation'] is! String) {
      throw const MemoryInventoryIncompleteException();
    }
    if (memoryTitleConflicts(
      title: '${updated['title'] ?? updated['memory_key'] ?? ''}',
      memories: ((inventory['items'] as List?) ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row)),
      editingMemoryId: '${current['id'] ?? ''}',
    )) {
      throw const MemoryTitleConflictException();
    }
    expectedMemoryGeneration = inventory['generation'] as String;
  }
  final source = await createLocalLegacyPasswordSourceForActiveVault(
    app,
    promptPin: () {
      if (!promptContext.mounted) {
        throw StateError('Memory screen closed');
      }
      return _promptForActionPin(
        promptContext,
        updated == null ? 'Verify Memory deletion' : 'Verify Memory edit',
      );
    },
  );
  try {
    final action = memory_prep.LegacyMemoryV2Preparation(
      export: source.export,
      codec: source.codec,
      mvk: source.codec.mvk,
      proofProvider: source.proof,
      accessIsCurrent: source.stillCurrent,
      post: (path, body) async {
        if (!RegExp(r'^/vault/memory/legacy-copy/[1-9][0-9]*/(edit|delete)$')
            .hasMatch(path)) {
          throw StateError('Unsupported older Memory action');
        }
        if (!source.stillCurrent()) throw StateError('Vault session changed');
        assertPrivateOnlyPinFreeBody(body);
        final response = await _zkHttpPost(path, body, bearerToken: token);
        if (!source.stillCurrent()) throw StateError('Vault session changed');
        return response;
      },
      get: (path) async {
        if (!RegExp(r'^/vault/memory/legacy-copy/[1-9][0-9]*/readback$')
            .hasMatch(path)) {
          throw StateError('Unsupported older Memory readback');
        }
        if (!source.stillCurrent()) throw StateError('Vault session changed');
        final response = await _zkHttpGet(path, bearerToken: token);
        if (!source.stillCurrent()) throw StateError('Vault session changed');
        return response;
      },
    );
    if (updated == null) {
      await action.delete(current);
    } else {
      await action.edit(
        current: current,
        updated: updated,
        expectedMemoryGeneration: expectedMemoryGeneration!,
      );
    }
  } finally {
    source.close();
  }
}

void _scheduleLegacyContentStage({
  required AppState app,
  required String pin,
}) {
  if (kPrivateOnlyUnlockEnabled) return;
  if (!kEnableLegacyContentStage) return;
  _legacyStageDiagnostic(LegacyStageDiagnosticCode.schedulerEnter);
  final token = app.sessionToken;
  final vaultId = app.vaultId;
  final vaultName = app.vaultName;
  final mvk = zk_mvk_store.ZkActiveMvk.current();
  if (token == null || vaultId == null || vaultName == null || mvk == null) {
    _legacyStageDiagnostic(LegacyStageDiagnosticCode.schedulerMissingContext);
    return;
  }
  final pinLease = LegacyStagePinLease(pin);
  _legacyStageDiagnostic(LegacyStageDiagnosticCode.schedulerQueued);
  unawaited(_stageLegacyContentBestEffort(
    app: app,
    pinLease: pinLease,
    token: token,
    vaultId: vaultId,
    vaultName: vaultName,
    mvk: mvk,
  ).whenComplete(pinLease.clear));
}

Future<void> _stageLegacyContentBestEffort({
  required AppState app,
  required LegacyStagePinLease pinLease,
  required String token,
  required String vaultId,
  required String vaultName,
  required SecretKey mvk,
}) async {
  if (kPrivateOnlyUnlockEnabled) return;
  if (!kEnableLegacyContentStage) return;
  _legacyStageDiagnostic(LegacyStageDiagnosticCode.workerEnter);
  final handle = app.vaultHandle;
  final legacyKey =
      _VaultCrypto._keyCache[_VaultCrypto._ck(vaultId, vaultName)];
  if (handle == null || handle.isEmpty) {
    _legacyStageDiagnostic(LegacyStageDiagnosticCode.workerMissingHandle);
    return;
  }
  if (legacyKey == null) {
    _legacyStageDiagnostic(LegacyStageDiagnosticCode.workerMissingKey);
    return;
  }
  _legacyStageDiagnostic(LegacyStageDiagnosticCode.workerReady);

  void checkSession() {
    if (!app.unlocked) {
      _legacyStageDiagnostic(LegacyStageDiagnosticCode.workerNotUnlocked);
      throw StateError('Vault session changed during migration');
    }
    if (app.sessionToken != token ||
        app.vaultId != vaultId ||
        !identical(zk_mvk_store.ZkActiveMvk.current(), mvk)) {
      _legacyStageDiagnostic(LegacyStageDiagnosticCode.workerSessionChanged);
      throw StateError('Vault session changed during migration');
    }
  }
  final stageGuard = LegacyStageSessionGuard(
    pinLease: pinLease,
    requireSession: checkSession,
    onPinLeaseExpired: () =>
        _legacyStageDiagnostic(LegacyStageDiagnosticCode.workerLeaseExpired),
  );

  Future<legacy_stage.MigrationReply> request(
    String method,
    String path, [
    Map<String, dynamic>? body,
  ]) async {
    stageGuard.requireRequest();
    final uri = Uri.parse('$backendBaseUrl$path');
    final headers = legacy_stage.legacyContentMigrationHeaders(
      sessionToken: token,
      deviceId: apiClientDeviceId(),
    );
    late http.Response response;
    switch (method) {
      case 'GET':
        response = await http.get(uri, headers: headers);
      case 'POST':
        response =
            await http.post(uri, headers: headers, body: jsonEncode(body));
      case 'PUT':
        response =
            await http.put(uri, headers: headers, body: jsonEncode(body));
      default:
        throw StateError('Unsupported migration request');
    }
    stageGuard.requireRequest();
    Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } catch (_) {
      throw const FormatException('Invalid migration response');
    }
    return legacy_stage.MigrationReply(response.statusCode, decoded);
  }

  try {
    final export = legacy_export.LegacyCiphertextExportClient(
      proofProvider: () async {
        _legacyStageDiagnostic(LegacyStageDiagnosticCode.proofAttempt);
        final proof = await ZkAuthService(_zkHttpPost).verifyPinProof(
          vaultHandle: handle,
          pin: stageGuard.requirePinForProof(),
          sessionToken: token,
        );
        stageGuard.requireProofCompletion();
        _legacyStageDiagnostic(LegacyStageDiagnosticCode.proofComplete);
        return proof.token;
      },
      post: (path, body) async {
        final response = await request('POST', path, body);
        if (response.statusCode != 200 ||
            response.data is! Map<String, dynamic>) {
          throw StateError('Legacy export unavailable');
        }
        return response.data as Map<String, dynamic>;
      },
    );
    final stageResult = await legacy_stage.LegacyContentMigrationStager(
      enabled: true,
      recoveryEnabled: kEnableLegacyStageRecovery,
      prioritizeUnstagedFiles: true,
      extraFileMetadataEnabled: kEnableLegacyFileExtraStage,
      export: export,
      codec: legacy_codec.LegacyCiphertextMigrationCodec(
        legacyKey: legacyKey,
        mvk: mvk,
      ),
      request: request,
      onPhase: (phase) => _legacyStageDiagnostic(switch (phase) {
        legacy_stage.LegacyStagePhase.itemsComplete =>
          LegacyStageDiagnosticCode.itemsComplete,
        legacy_stage.LegacyStagePhase.filesListed =>
          LegacyStageDiagnosticCode.filesListed,
        legacy_stage.LegacyStagePhase.fileSourceRead =>
          LegacyStageDiagnosticCode.fileSourceRead,
        legacy_stage.LegacyStagePhase.filePrepared =>
          LegacyStageDiagnosticCode.filePrepared,
      }),
    ).stageAndVerify();
    if (stageResult.filesDeferredForUnreadableSource > 0) {
      _legacyStageDiagnostic(LegacyStageDiagnosticCode.fileDeferred);
    }
    if (stageResult.filesDeferredForExtraLegacyData > 0) {
      _legacyStageDiagnostic(
          LegacyStageDiagnosticCode.fileExtraLegacyDataDeferred);
    }
    _legacyStageDiagnostic(LegacyStageDiagnosticCode.stageComplete);
    vlog('legacy_content_stage.summary', {
      'items_verified': stageResult.itemsVerified,
      'files_verified': stageResult.filesVerified,
      'items_deferred_for_size': stageResult.itemsDeferredForSize,
      'files_deferred_for_size': stageResult.filesDeferredForSize,
      'files_deferred_for_unreadable_source':
          stageResult.filesDeferredForUnreadableSource,
      'files_deferred_for_extra_legacy_data':
          stageResult.filesDeferredForExtraLegacyData,
    });
  } catch (error) {
    _legacyStageDiagnostic(LegacyStageDiagnosticCode.stageDeferred);
    // A failed stage retains the complete legacy row. Never log error bodies,
    // decrypted content, ciphertext, or the active PIN.
    vlog('legacy_content_stage.deferred', {
      'error_type': error.runtimeType.toString(),
    });
  }
}

Future<({
  legacy_stage.LegacyStageResult stage,
  legacy_retire.LegacyRetirementResult? retirement,
  int memoriesPrepared,
})> _runPrivateLegacyContentOnDemand(
  AppState app, {
  required Future<String?> Function() promptPin,
  required bool finishUpgrade,
  legacy_stage.LegacyStageProgress? onProgress,
  void Function(int verified)? onMemoryProgress,
}) async {
  if (!kEnablePrivateLegacyStageOnDemand) {
    throw StateError('Private content preparation is unavailable');
  }
  if (finishUpgrade &&
      (!kPrivateOnlyUnlockEnabled || !kEnablePrivateLegacyRetireOnDemand)) {
    throw StateError('Private content completion is unavailable');
  }
  final pinLease = RenewableLegacyStagePinLease(promptPin: promptPin);
  try {
    final source = await createLocalLegacyPasswordSourceForActiveVault(
      app,
      promptPin: pinLease.requireOrPrompt,
      requireProofLeaseActive: pinLease.requireActive,
    );
    final token = app.sessionToken;
    final vaultId = app.vaultId;
    if (token == null || vaultId == null || !source.stillCurrent()) {
      source.close();
      throw StateError('Vault session changed');
    }
    final transport = private_stage.LegacyPrivateMigrationTransport(
      backendBaseUrl: backendBaseUrl,
      sessionToken: token,
      deviceId: apiClientDeviceId(),
      accessIsCurrent: source.stillCurrent,
      allowRetire: finishUpgrade,
    );
    try {
      // The generic in-place V2 item conversion preserves the original
      // vault_items ID and its linked records. First make and verify the
      // dedicated wallet backup copy while the old source snapshot is still
      // unchanged; recheck its stable old ciphertext after generic staging.
      final backupInventory = finishUpgrade
          ? await source.export.listItems()
          : const <Map<String, dynamic>>[];
      if (!source.stillCurrent()) throw StateError('Vault session changed');
      if (backupInventory.any((item) =>
          item['item_type'] is! String ||
          (item['item_type'] as String).isEmpty)) {
        throw StateError('Older saved item type cannot be classified');
      }
      final hasOldSensitiveBackup = backupInventory.any((item) => const {
            'crypto_seed_phrase',
            'crypto_private_key',
            'crypto_recovery_phrase',
          }.contains(item['item_type']));
      if (hasOldSensitiveBackup && !kEnableSensitiveWalletBackupItemRetire) {
        throw StateError('Older wallet backup conversion is disabled');
      }
      final backupPreparation = hasOldSensitiveBackup
          ? _walletBackupPreparationForSource(
              export: source.export,
              codec: source.codec,
              mvk: source.codec.mvk,
              vaultId: vaultId,
              token: token,
              accessIsCurrent: source.stillCurrent,
            )
          : null;
      final preparedBackups = await backupPreparation?.prepareAll(
        bindForRetirement: true,
      );
      if (!source.stillCurrent()) throw StateError('Vault session changed');
      final result = await legacy_stage.LegacyContentMigrationStager(
        enabled: true,
        recoveryEnabled: kEnableLegacyStageRecovery,
        prioritizeUnstagedFiles: true,
        extraFileMetadataEnabled: kEnableLegacyFileExtraStage,
        extraFileMetadataV3Enabled: kEnableLegacyFileExtraStageV3,
        requireReadbackEvidence: true,
        maxFileCiphertextChars:
            legacy_stage.LegacyContentMigrationStager
                .maxOwnerInitiatedFileCiphertextChars,
        export: source.export,
        codec: source.codec,
        request: transport.request,
        onProgress: onProgress,
      ).stageAndVerify();
      if (!source.stillCurrent()) throw StateError('Vault session changed');
      final memoriesPrepared = kEnableLegacyMemoryV2Preparation
          ? await memory_prep.LegacyMemoryV2Preparation(
              export: source.export,
              codec: source.codec,
              mvk: source.codec.mvk,
              proofProvider: source.proof,
              accessIsCurrent: source.stillCurrent,
              onProgress: onMemoryProgress,
              post: (path, body) async {
                if (!RegExp(r'^/vault/memory/legacy-copy/[1-9][0-9]*/stage$')
                    .hasMatch(path)) {
                  throw StateError('Unsupported older Memory action');
                }
                if (!source.stillCurrent()) {
                  throw StateError('Vault session changed');
                }
                assertPrivateOnlyPinFreeBody(body);
                final reply = await _zkHttpPost(path, body,
                    bearerToken: token);
                if (!source.stillCurrent()) {
                  throw StateError('Vault session changed');
                }
                return reply;
              },
              get: (path) async {
                if (!RegExp(r'^/vault/memory/legacy-copy/[1-9][0-9]*/readback$')
                    .hasMatch(path)) {
                  throw StateError('Unsupported older Memory readback');
                }
                if (!source.stillCurrent()) {
                  throw StateError('Vault session changed');
                }
                final reply = await _zkHttpGet(path, bearerToken: token);
                if (!source.stillCurrent()) {
                  throw StateError('Vault session changed');
                }
                return reply;
              },
            ).prepare()
          : 0;
      if (!source.stillCurrent()) throw StateError('Vault session changed');
      if (preparedBackups != null) {
        await backupPreparation!.verifyPreparedSourcesUnchanged(
          preparedBackups,
        );
        if (!source.stillCurrent()) throw StateError('Vault session changed');
        final stagedItemIds = <int>{
          for (final evidence in result.verifiedReadbacks)
            if (!evidence.isFile)
              if (int.tryParse(evidence.recordId) case final int itemId) itemId,
        };
        if (!stagedItemIds.containsAll(
          preparedBackups.verifiedLegacySources.keys,
        )) {
          throw StateError('Older wallet backup conversion is incomplete');
        }
      } else if (finishUpgrade) {
        // A sensitive backup may have appeared after the first inventory.
        // Never retire it through the generic item path without its own copy.
        final latestItems = await source.export.listItems();
        if (latestItems.any((item) =>
            item['item_type'] is! String ||
            (item['item_type'] as String).isEmpty)) {
          throw StateError('Older saved item type cannot be classified');
        }
        if (latestItems.any((item) => const {
              'crypto_seed_phrase',
              'crypto_private_key',
              'crypto_recovery_phrase',
            }.contains(item['item_type']))) {
          throw StateError('Older wallet backup conversion is incomplete');
        }
      }
      final retirement = finishUpgrade
          ? await legacy_retire.LegacyContentRetirementCoordinator(
              enabled: true,
              accessIsCurrent: source.stillCurrent,
              mvk: source.codec.mvk,
              request: transport.request,
              freshProof: source.export.proofProvider,
              now: DateTime.now,
            ).complete(result.verifiedReadbacks, ownerInitiated: true)
          : null;
      return (stage: result, retirement: retirement,
          memoriesPrepared: memoriesPrepared);
    } finally {
      transport.close();
      source.close();
    }
  } finally {
    pinLease.clear();
  }
}

Future<legacy_stage.LegacyStageResult> preparePrivateLegacyContentOnDemand(
  AppState app, {
  required Future<String?> Function() promptPin,
  legacy_stage.LegacyStageProgress? onProgress,
}) async => (await _runPrivateLegacyContentOnDemand(
  app, promptPin: promptPin, finishUpgrade: false,
  onProgress: onProgress,
)).stage;

Future<({
  legacy_stage.LegacyStageResult stage,
  legacy_retire.LegacyRetirementResult retirement,
})> finishPrivateLegacyContentOnDemand(
  AppState app, {
  required Future<String?> Function() promptPin,
  legacy_stage.LegacyStageProgress? onProgress,
}) async {
  final result = await _runPrivateLegacyContentOnDemand(
    app, promptPin: promptPin, finishUpgrade: true,
    onProgress: onProgress,
  );
  final retirement = result.retirement;
  if (retirement == null) throw StateError('Private upgrade did not complete');
  return (stage: result.stage, retirement: retirement);
}

final class _BoundLegacySavedItemReadSession {
  const _BoundLegacySavedItemReadSession({
    required this.token,
    required this.vaultId,
    required this.mvk,
    required this.legacyKey,
    required this.generation,
    required this.reader,
  });

  final String token;
  final String vaultId;
  final SecretKey mvk;
  final SecretKey legacyKey;
  final int generation;
  final legacy_item_read.LegacySavedItemReadSession reader;
}

_BoundLegacySavedItemReadSession? _boundLegacySavedItemReadSession;

void _clearLegacySavedItemReadSession() {
  _boundLegacySavedItemReadSession?.reader.close();
  _boundLegacySavedItemReadSession = null;
}

final class _BoundLegacyFileReadSession {
  const _BoundLegacyFileReadSession({
    required this.owner,
    required this.token,
    required this.vaultId,
    required this.mvk,
    required this.legacyKey,
    required this.generation,
    required this.sessionEpoch,
    required this.foregroundEpoch,
    required this.reader,
  });

  final Object owner;
  final String token;
  final String vaultId;
  final SecretKey mvk;
  final SecretKey legacyKey;
  final int generation;
  final int sessionEpoch;
  final int foregroundEpoch;
  final legacy_file_read.LegacyFileReadSession reader;
}

_BoundLegacyFileReadSession? _boundLegacyFileReadSession;

void _clearLegacyFileReadSession() {
  _boundLegacyFileReadSession?.reader.close();
  _boundLegacyFileReadSession = null;
}

VaultAIClient _savedItemClient(AppState app) => VaultAIClient(
      baseUrl: backendBaseUrl,
      legacyZkItemReader: (kEnableKeylessSavedItemRead ||
              (app.sessionToken != null &&
                  ZkPinFreeItemReadSession.instance
                      .activeForToken(app.sessionToken!)))
          ? (itemId) => _readLegacyZkSavedItem(app, itemId)
          : null,
      legacyZkItemUpdater: kEnableKeylessLegacySavedItemEdit
          ? ({required itemId, required itemType, required oldService,
              newService, fields}) => _replaceLegacyZkSavedItem(
                app, itemId: itemId, itemType: itemType,
                oldService: oldService, newService: newService,
                fields: fields,
              )
          : null,
      legacyZkItemDeleter: kEnableKeylessLegacySavedItemDelete
          ? ({required itemId, required itemType, required service}) =>
              _deleteLegacyZkSavedItem(
                app, itemId: itemId, itemType: itemType, service: service,
              )
          : null,
    );

bool _privateZkSavedItemSession(AppState app) =>
    kPrivateOnlyUnlockEnabled && app.vaultHandle?.isNotEmpty == true;

Future<Map<String, dynamic>> _readLegacyZkSavedItem(
  AppState app,
  int itemId,
) async {
  if (kPrivateOnlyUnlockEnabled) {
    return _readLegacyZkSavedItemEphemeral(app, itemId);
  }
  final token = app.sessionToken;
  final vaultId = app.vaultId;
  final vaultName = app.vaultName;
  final handle = app.vaultHandle;
  final mvk = zk_mvk_store.ZkActiveMvk.current();
  if (token == null || vaultId == null || vaultName == null ||
      handle == null || mvk == null || itemId <= 0) {
    throw StateError('Private saved-item reader is unavailable');
  }
  final legacyKey = _VaultCrypto._keyCache[
    _VaultCrypto._ck(vaultId, vaultName)
  ];
  if (legacyKey == null) {
    throw StateError('Private saved-item reader is unavailable');
  }
  final generation = st.SessionTermination.instance.generation;
  bool currentSession() => app.unlocked && app.sessionToken == token &&
      app.vaultId == vaultId && app.vaultName == vaultName &&
      app.vaultHandle == handle &&
      identical(zk_mvk_store.ZkActiveMvk.current(), mvk) &&
      identical(_VaultCrypto._keyCache[_VaultCrypto._ck(vaultId, vaultName)],
          legacyKey) &&
      st.SessionTermination.instance.generation == generation &&
      !st.SessionTermination.instance.isTerminated;
  void checkSession() {
    if (!currentSession()) {
      throw StateError('Vault session changed during saved-item read');
    }
  }
  var bound = _boundLegacySavedItemReadSession;
  if (bound == null || bound.token != token || bound.vaultId != vaultId ||
      !identical(bound.mvk, mvk) ||
      !identical(bound.legacyKey, legacyKey) ||
      bound.generation != generation) {
    _clearLegacySavedItemReadSession();
    final export = legacy_export.LegacyCiphertextExportClient(
      proofProvider: () async {
        checkSession();
        final pin = await _VaultCrypto.currentPinOrThrow();
        checkSession();
        final proof = await ZkAuthService(_zkHttpPost).verifyPinProof(
          vaultHandle: handle, pin: pin, sessionToken: token,
        );
        checkSession();
        return proof.token;
      },
      post: (path, body) async {
        checkSession();
        final result = await _zkHttpPost(path, body, bearerToken: token);
        checkSession();
        return result;
      },
    );
    bound = _BoundLegacySavedItemReadSession(
      token: token, vaultId: vaultId, mvk: mvk, legacyKey: legacyKey,
      generation: generation,
      reader: legacy_item_read.LegacySavedItemReadSession(
        export: export, isCurrent: currentSession,
      ),
    );
    _boundLegacySavedItemReadSession = bound;
  }
  return bound.reader.readItemWith(itemId, (_, source) async {
    final key = await vk_hier.VaultKeyHierarchy(mvk).metadataKey();
    Future<String> label(String plainField, String cipherField) async {
      final encrypted = source.sourceMetadata[cipherField];
      if (encrypted is String && encrypted.isNotEmpty) {
        return utf8.decode(await vk_hier.aesGcmUnwrap(
          key, vk_hier.b64urlDecode(encrypted),
        ));
      }
      final plain = source.sourceMetadata[plainField];
      if (plain is String && plain.isNotEmpty) return plain;
      throw const FormatException('Saved-item label is unavailable');
    }
    final itemType = await label('item_type', 'item_type_ciphertext');
    final service = await label('service', 'service_ciphertext');
    final raw = await legacy_codec.LegacyCiphertextMigrationCodec(
      legacyKey: legacyKey, mvk: mvk,
    ).decodeLegacyItem(source.ciphertext);
    checkSession();
    final hasEnvelope = const {'category', 'title', 'fields', 'item_id'}
        .any(raw.containsKey);
    final fields = hasEnvelope ? raw['fields'] : raw;
    if (fields is! Map) throw const FormatException('Invalid saved-item fields');
    return <String, dynamic>{
      'id': itemId,
      'item_type': itemType,
      'service': service,
      'fields': Map<String, dynamic>.from(fields),
      'notes': hasEnvelope ? raw['notes'] : null,
      'storage_engine': 'legacy_compatibility',
    };
  });
}

Future<String?> _promptLegacyItemActionPin(String title) {
  final context = rootNavigatorKey.currentContext;
  if (context == null) {
    throw StateError('Vault verification is unavailable');
  }
  return _promptForActionPin(context, title);
}

Future<Map<String, dynamic>> _readLegacyZkSavedItemEphemeral(
  AppState app,
  int itemId,
) async {
  final token = app.sessionToken;
  final vaultId = app.vaultId;
  final vaultName = app.vaultName;
  final handle = app.vaultHandle;
  final mvk = zk_mvk_store.ZkActiveMvk.current();
  if (token == null || vaultId == null || vaultName == null ||
      handle?.isNotEmpty != true || mvk == null || itemId <= 0) {
    throw StateError('Private saved-item reader is unavailable');
  }
  final sessionEpoch = app._sessionEpoch;
  final foregroundEpoch = app._sessionProbeEpoch;
  final generation = st.SessionTermination.instance.generation;
  bool current() => app.authed && app.unlocked && app._sessionForeground &&
      !app.sessionVerificationBlocked && app.sessionToken == token &&
      app.vaultId == vaultId && app.vaultName == vaultName &&
      app.vaultHandle == handle && app._sessionEpoch == sessionEpoch &&
      app._sessionProbeEpoch == foregroundEpoch &&
      st.SessionTermination.instance.generation == generation &&
      !st.SessionTermination.instance.isTerminated &&
      zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId &&
      identical(zk_mvk_store.ZkActiveMvk.current(), mvk);
  void requireCurrent() {
    if (!current()) throw StateError('Vault session changed during saved-item read');
  }
  final action = ephemeral_file.EphemeralLegacyFileAction(
    promptPin: () => _promptLegacyItemActionPin('Verify saved-item view'),
    verifyPin: (pin) => _zkActionProof(app, token, pin),
    deriveKey: (pin) => _ephemeralLegacyContentKey(
      app: app, token: token, vaultId: vaultId, pin: pin,
      accessIsCurrent: current,
    ),
    accessIsCurrent: current,
  );
  legacy_item_read.LegacySavedItemReadSession? reader;
  try {
    final legacyKey = await action.open();
    requireCurrent();
    reader = legacy_item_read.LegacySavedItemReadSession(
      export: legacy_export.LegacyCiphertextExportClient(
        proofProvider: action.proof,
        post: (path, body) async {
          requireCurrent();
          assertPrivateOnlyPinFreeBody(body);
          final reply = await _zkHttpPost(path, body, bearerToken: token);
          requireCurrent();
          return reply;
        },
      ),
      isCurrent: current,
    );
    return await reader.readItemWith(itemId, (_, source) async {
      requireCurrent();
      final key = await vk_hier.VaultKeyHierarchy(mvk).metadataKey();
      Future<String> label(String plainField, String cipherField) async {
        final encrypted = source.sourceMetadata[cipherField];
        if (encrypted is String && encrypted.isNotEmpty) {
          return utf8.decode(await vk_hier.aesGcmUnwrap(
            key, vk_hier.b64urlDecode(encrypted),
          ));
        }
        final plain = source.sourceMetadata[plainField];
        if (plain is String && plain.isNotEmpty) return plain;
        throw const FormatException('Saved-item label is unavailable');
      }
      final itemType = await label('item_type', 'item_type_ciphertext');
      final service = await label('service', 'service_ciphertext');
      final raw = await legacy_codec.LegacyCiphertextMigrationCodec(
        legacyKey: legacyKey, mvk: mvk,
      ).decodeLegacyItem(source.ciphertext);
      requireCurrent();
      final hasEnvelope = const {'category', 'title', 'fields', 'item_id'}
          .any(raw.containsKey);
      final fields = hasEnvelope ? raw['fields'] : raw;
      if (fields is! Map) throw const FormatException('Invalid saved-item fields');
      return <String, dynamic>{
        'id': itemId,
        'item_type': itemType,
        'service': service,
        'fields': Map<String, dynamic>.from(fields),
        'notes': hasEnvelope ? raw['notes'] : null,
        'storage_engine': 'legacy_compatibility',
      };
    });
  } finally {
    reader?.close();
    action.close();
  }
}

Future<Map<String, dynamic>> _replaceLegacyZkSavedItem(
  AppState app, {
  required int itemId,
  required String itemType,
  required String oldService,
  String? newService,
  Map<String, dynamic>? fields,
}) async {
  final token = app.sessionToken;
  final vaultId = app.vaultId;
  final vaultName = app.vaultName;
  final handle = app.vaultHandle;
  final mvk = zk_mvk_store.ZkActiveMvk.current();
  if (token == null || vaultId == null || vaultName == null ||
      handle == null || mvk == null || itemId <= 0) {
    throw StateError('Private saved-item editor is unavailable');
  }
  final sessionEpoch = app._sessionEpoch;
  final foregroundEpoch = app._sessionProbeEpoch;
  final generation = st.SessionTermination.instance.generation;
  void checkSession() {
    if (!app.authed || !app.unlocked || !app._sessionForeground ||
        app.sessionVerificationBlocked ||
        app._sessionEpoch != sessionEpoch ||
        app._sessionProbeEpoch != foregroundEpoch ||
        app.sessionToken != token ||
        app.vaultId != vaultId || app.vaultName != vaultName ||
        app.vaultHandle != handle ||
        !identical(zk_mvk_store.ZkActiveMvk.current(), mvk) ||
        st.SessionTermination.instance.generation != generation ||
        st.SessionTermination.instance.isTerminated) {
      throw StateError('Vault session changed during saved-item edit');
    }
  }
  bool current() {
    try {
      checkSession();
      return true;
    } catch (_) {
      return false;
    }
  }
  ephemeral_file.EphemeralLegacyFileAction? action;
  late final SecretKey legacyKey;
  String? cachedPin;
  if (kPrivateOnlyUnlockEnabled) {
    action = ephemeral_file.EphemeralLegacyFileAction(
      promptPin: () => _promptLegacyItemActionPin('Verify saved-item edit'),
      verifyPin: (pin) => _zkActionProof(app, token, pin),
      deriveKey: (pin) => _ephemeralLegacyContentKey(
        app: app, token: token, vaultId: vaultId, pin: pin,
        accessIsCurrent: current,
      ),
      accessIsCurrent: current,
    );
    legacyKey = await action.open();
  } else {
    final key = _VaultCrypto._keyCache[_VaultCrypto._ck(vaultId, vaultName)];
    if (key == null) {
      throw StateError('Private saved-item editor is unavailable');
    }
    legacyKey = key;
    cachedPin = await _VaultCrypto.currentPinOrThrow();
  }
  Future<String> proof() async {
    checkSession();
    if (action != null) return action.proof();
    final result = await ZkAuthService(_zkHttpPost).verifyPinProof(
      vaultHandle: handle, pin: cachedPin!, sessionToken: token,
    );
    checkSession();
    return result.token;
  }
  final export = legacy_export.LegacyCiphertextExportClient(
    proofProvider: proof,
    post: (path, body) async {
      checkSession();
      assertPrivateOnlyPinFreeBody(body);
      final result = await _zkHttpPost(path, body, bearerToken: token);
      checkSession();
      return result;
    },
  );
  late final SecretKey metadataKey;
  Future<String> label(Map<String, dynamic> row,
      String plainField, String cipherField) async {
    final encrypted = row[cipherField];
    if (encrypted is String && encrypted.isNotEmpty) {
      return utf8.decode(await vk_hier.aesGcmUnwrap(
        metadataKey, vk_hier.b64urlDecode(encrypted),
      ));
    }
    final plain = row[plainField];
    if (plain is String && plain.isNotEmpty) return plain;
    throw const FormatException('Saved-item label is unavailable');
  }
  try {
    metadataKey = await vk_hier.VaultKeyHierarchy(mvk).metadataKey();
    checkSession();
    return await legacy_item_replace.LegacySavedItemReplacement(
      legacyKey: legacyKey,
      mvk: mvk,
      allowEncryptedRename: kEnableKeylessLegacySavedItemRename,
      requireCurrentSession: checkSession,
      proofProvider: proof,
      sourceReader: (id) async {
        checkSession();
        final records = await export.listItems();
        checkSession();
        final matches = records.where((row) => row['item_id'] == id).toList();
        if (matches.length != 1) {
          throw StateError('Saved item is unavailable');
        }
        final row = matches.single;
        final chars = row['ciphertext_chars'];
        if (chars is! int || chars <= 0 ||
            chars > legacy_item_replace.LegacySavedItemReplacement
                .maxCiphertextChars) {
          throw const FormatException('Saved item is too large');
        }
        final source = await export.readItemSource(
          itemId: id, ciphertextChars: chars,
        );
        checkSession();
        final type = await label(source.sourceMetadata,
            'item_type', 'item_type_ciphertext');
        final service = await label(source.sourceMetadata,
            'service', 'service_ciphertext');
        checkSession();
        if (type != itemType || service != oldService ||
            await label(row, 'item_type', 'item_type_ciphertext') != type ||
            await label(row, 'service', 'service_ciphertext') != service) {
          throw const FormatException('Saved-item identity changed');
        }
        checkSession();
        return legacy_item_replace.LegacySavedItemSource(
          itemId: id, itemType: type, service: service,
          sourceSnapshot: source.sourceSnapshot,
          ciphertext: source.ciphertext,
        );
      },
      post: (path, body) async {
        checkSession();
        assertPrivateOnlyPinFreeBody(body);
        final response = await _zkHttpPost(path, body, bearerToken: token);
        checkSession();
        return response;
      },
      get: (path) async {
        checkSession();
        final response = await _zkHttpGet(path, bearerToken: token);
        checkSession();
        return response;
      },
    ).replace(
      itemId: itemId, itemType: itemType, oldService: oldService,
      newService: newService, fields: fields,
    );
  } finally {
    export.clearGrant();
    action?.close();
    cachedPin = null;
  }
}

Future<void> _deleteLegacyZkSavedItem(
  AppState app, {
  required int itemId,
  required String itemType,
  required String service,
}) async {
  final token = app.sessionToken;
  final vaultId = app.vaultId;
  final handle = app.vaultHandle;
  final mvk = zk_mvk_store.ZkActiveMvk.current();
  if (token == null || vaultId == null || handle?.isNotEmpty != true ||
      mvk == null || itemId <= 0) {
    throw StateError('Private saved-item deletion is unavailable');
  }
  final sessionEpoch = app._sessionEpoch;
  final foregroundEpoch = app._sessionProbeEpoch;
  final generation = st.SessionTermination.instance.generation;
  void checkSession() {
    if (!app.authed || !app.unlocked || !app._sessionForeground ||
        app.sessionVerificationBlocked || app.sessionToken != token ||
        app.vaultId != vaultId || app.vaultHandle != handle ||
        app._sessionEpoch != sessionEpoch ||
        app._sessionProbeEpoch != foregroundEpoch ||
        !identical(zk_mvk_store.ZkActiveMvk.current(), mvk) ||
        st.SessionTermination.instance.generation != generation ||
        st.SessionTermination.instance.isTerminated) {
      throw StateError('Vault session changed during saved-item deletion');
    }
  }
  Future<String> proof() async {
    checkSession();
    final entered = await _promptLegacyItemActionPin(
      'Verify saved-item deletion',
    );
    if (entered == null) throw const ephemeral_file.LegacyFileActionCancelled();
    checkSession();
    final result = await _zkActionProof(app, token, entered);
    checkSession();
    return result;
  }
  final export = legacy_export.LegacyCiphertextExportClient(
    proofProvider: proof,
    post: (path, body) async {
      checkSession();
      assertPrivateOnlyPinFreeBody(body);
      final result = await _zkHttpPost(path, body, bearerToken: token);
      checkSession();
      return result;
    },
  );
  try {
    await legacy_item_delete.LegacySavedItemDeletion(
      requireCurrentSession: checkSession,
      proofProvider: proof,
      sourceReader: (id) async {
        checkSession();
        final records = await export.listItems();
        checkSession();
        final matches = records.where((row) => row['item_id'] == id).toList();
        if (matches.length != 1) throw StateError('Saved item is unavailable');
        final row = matches.single;
        final chars = row['ciphertext_chars'];
        if (chars is! int || chars <= 0 ||
            chars > legacy_export.LegacyCiphertextExportClient.maxTotalChars) {
          throw const FormatException('Saved item is too large');
        }
        final source = await export.readItemSource(
          itemId: id, ciphertextChars: chars,
        );
        checkSession();
        final metadataKey = await vk_hier.VaultKeyHierarchy(mvk).metadataKey();
        Future<String> label(Map<String, dynamic> data,
            String plainField, String cipherField) async {
          final encrypted = data[cipherField];
          if (encrypted is String && encrypted.isNotEmpty) {
            return utf8.decode(await vk_hier.aesGcmUnwrap(
              metadataKey, vk_hier.b64urlDecode(encrypted),
            ));
          }
          final plain = data[plainField];
          if (plain is String && plain.isNotEmpty) return plain;
          throw const FormatException('Saved-item label is unavailable');
        }
        final actualType = await label(source.sourceMetadata,
            'item_type', 'item_type_ciphertext');
        final actualService = await label(source.sourceMetadata,
            'service', 'service_ciphertext');
        legacy_item_delete.requireStagedLegacyDeleteIdentity(
          source: source.sourceMetadata,
          listing: row,
          itemType: actualType,
          service: actualService,
        );
        if (actualType != itemType || actualService != service ||
            await label(row, 'item_type', 'item_type_ciphertext') != actualType ||
            await label(row, 'service', 'service_ciphertext') != actualService) {
          throw const FormatException('Saved-item identity changed');
        }
        checkSession();
        return legacy_item_delete.LegacySavedItemDeleteSource(
          itemId: id, itemType: actualType, service: actualService,
          sourceSnapshot: source.sourceSnapshot,
          deleteSnapshot: source.deleteSnapshot ?? '',
        );
      },
      post: (path, body) async {
        checkSession();
        assertPrivateOnlyPinFreeBody(body);
        final result = await _zkHttpPost(path, body, bearerToken: token);
        checkSession();
        return result;
      },
    ).delete(
      itemId: itemId, itemType: itemType, service: service,
      userConfirmed: true,
    );
  } finally {
    export.clearGrant();
  }
}

Future<void> _deleteSelectedZkSavedItem(
  AppState app, {
  required String itemId,
  required String itemType,
  required String service,
}) async {
  final token = app.sessionToken;
  final mvk = zk_mvk_store.ZkActiveMvk.current();
  final selectedId = int.tryParse(itemId);
  if (token == null || mvk == null || selectedId == null || selectedId <= 0) {
    throw StateError('Saved-item identity is unavailable');
  }
  final client = VaultAIClient(baseUrl: backendBaseUrl);
  final metadata = await client.listZkItemMetadataRaw(authToken: token);
  if (!app.unlocked || app.sessionToken != token ||
      !identical(zk_mvk_store.ZkActiveMvk.current(), mvk)) {
    throw StateError('Vault session changed during saved-item deletion');
  }
  final matches = metadata.where((row) => row['item_id'] == selectedId).toList();
  if (matches.length != 1) throw StateError('Saved item is unavailable');
  final row = matches.single;
  final metadataKey = await vk_hier.VaultKeyHierarchy(mvk).metadataKey();
  Future<String> label(String plainField, String cipherField) async {
    final encrypted = row[cipherField];
    if (encrypted is String && encrypted.isNotEmpty) {
      return utf8.decode(await vk_hier.aesGcmUnwrap(
        metadataKey, vk_hier.b64urlDecode(encrypted),
      ));
    }
    final plain = row[plainField];
    if (row['is_legacy'] == true && plain is String && plain.isNotEmpty) {
      return plain;
    }
    throw const FormatException('Saved-item label is unavailable');
  }
  if (await label('item_type', 'item_type_ciphertext') != itemType ||
      await label('service', 'service_ciphertext') != service) {
    throw const FormatException('Saved-item identity changed');
  }
  if (!app.unlocked || app.sessionToken != token ||
      !identical(zk_mvk_store.ZkActiveMvk.current(), mvk)) {
    throw StateError('Vault session changed during saved-item deletion');
  }
  if (legacy_item_delete.savedItemDeleteStorage(row) ==
      legacy_item_delete.SavedItemDeleteStorage.legacy) {
    await _deleteLegacyZkSavedItem(
      app, itemId: selectedId, itemType: itemType, service: service,
    );
  } else {
    await client.deleteZkVaultSecureItemOnly(
      authToken: token, service: service,
      itemType: itemType, itemId: itemId,
    );
  }
}

/// Best-effort transparent adoption after successful legacy unlock.
/// A failure never breaks the user's session. Returns true if the
/// widget already navigated to the save screen (caller must skip its
/// own navigation), false otherwise.
Future<bool> _tryLegacyAdoptionBestEffort({
  required BuildContext context,
  required AppState app,
  required String pin,
}) async {
  final token = app.sessionToken;
  final vaultName = app.vaultName;
  final vaultId = app.vaultId;
  if (token == null || vaultName == null || vaultId == null) return false;
  if (!_VaultCrypto.hasKeyFor(vaultId: vaultId, vaultName: vaultName)) {
    return false;
  }

  try {
    final SecretKey? legacyKey =
        _VaultCrypto._keyCache[_VaultCrypto._ck(vaultId, vaultName)];
    if (legacyKey == null) return false;

    final result = await legacy_adopt.tryAdoptLegacyVault(
      legacyDisplayName: app.displayName ?? vaultName,
      pin: pin,
      legacyVaultKey: legacyKey,
      sessionToken: token,
      post: _zkHttpPost,
      get: _zkHttpGet,
    );

    if (app.sessionToken != token || app.vaultId != vaultId) return true;

    if (result.adopted && result.newVaultHandle != null) {
      app.vaultHandle = result.newVaultHandle;
      try {
        await app._persistSessionIdentity(
          'last_vault_handle', result.newVaultHandle!, token: token);
      } catch (_) {}
      if (!context.mounted) return true;
      // Adoption completes silently and the user lands in /chat. The
      // internal vault handle is stored via legacy_adoption for
      // subsequent ZK login, but the user never sees it — Svaultai's
      // user-facing credentials are username + PIN only.
      Navigator.of(context).pushReplacementNamed('/chat');
      return true;
    }
    return false;
  } catch (_) {
    // Adoption failure is non-fatal: legacy unlock succeeded and the
    // user's session is intact. The next unlock will retry.
    return false;
  }
}

Future<bool> _deriveKeyAndUnlock({
  required AppState app,
  required String pin,
}) async {
  if (kPrivateOnlyUnlockEnabled) {
    throw StateError('Legacy PIN unlock is unavailable in private mode.');
  }
  final vaultName = app.vaultName;
  final vaultId = app.vaultId;
  final token = app.sessionToken;
  if (vaultName == null || vaultId == null || token == null) return false;

  final vaultMeta = await _API.getVaultMeta(
    vaultName: vaultName,
    authToken: token,
  );
  final pinSalt = vaultMeta['pin_salt']?.toString();
  if (pinSalt == null || pinSalt.isEmpty) {
    throw Exception('Backend did not return pin salt');
  }
  final iterations = (vaultMeta['kdf_iterations'] as num?)?.toInt() ?? 100000;

  final _unlockCtx = await deriveAndInstallCryptoContext(
    vaultId: vaultId,
    vaultName: vaultName,
    pin: pin,
    pinSaltBase64: pinSalt,
    iterations: iterations,
    source: 'legacy_unlock',
  );
  if (_unlockCtx == null) {
    vlog('unlock.derive.superseded', {'vaultName': vaultName});
    return false;
  }
  app.markUnlocked();

  _refreshSessionListsBestEffort(app);
  _scheduleMetadataMigration(app: app, pin: pin);
  return true;
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> with RouteAware {
  final vaultNameCtrl = TextEditingController();
  final pinCtrl = TextEditingController();
  bool loading = false;
  String? err;
  bool _isZkHandleInput = false;

  bool _showForm = false;
  AppState? _guardAppState;
  bool _guardScheduled = false;
  bool _guardRedirecting = false;

  @override
  void initState() {
    super.initState();
    _scheduleGuard('initState');
    _autofillCachedHandle();
    vaultNameCtrl.addListener(_maybeMarkZkHandle);
  }

  void _maybeMarkZkHandle() {
    final zk = vh.isExplicitVaultHandleEntry(vaultNameCtrl.text);
    if (zk != _isZkHandleInput) {
      setState(() => _isZkHandleInput = zk);
    }
  }

  Future<void> _autofillCachedHandle() async {
    if (kIsWeb) return; // Web never suggests a remembered vault identifier.
    // Prefer the persisted vault name (last_vault_name) — that's
    // what the user actually types to sign in. Fall back to the
    // Never fall back to the internal VLT handle. That identifier is
    // protocol metadata, not a user-facing vault name. Showing it in
    // this field makes a locally generated value look like a vault
    // name returned by the backend. We never overwrite whatever the
    // user has already started typing.
    //
    // Back-compat: read the legacy pre-2026-07-20 keys
    // (last_canonical_username / last_display_username) if the new
    // key isn't populated yet — hydrate() migrates them into the
    // new key on next launch.
    try {
      final sp = await SharedPreferences.getInstance();
      final persistedName =
          await NativeSecureStore.readString('last_vault_name') ??
              sp.getString('last_canonical_username') ??
              sp.getString('last_display_username');
      if (!mounted) return;
      if (persistedName != null &&
          persistedName.isNotEmpty &&
          vaultNameCtrl.text.isEmpty) {
        vaultNameCtrl.text = persistedName;
        _maybeMarkZkHandle();
        return;
      }
    } catch (_) {}
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null) {
      appRouteObserver.subscribe(this, route);
    }
    final app = context.read<AppState>();
    if (!identical(app, _guardAppState)) {
      _guardAppState?.removeListener(_onGuardStateChanged);
      _guardAppState = app;
      app.addListener(_onGuardStateChanged);
      _scheduleGuard('dependencies');
    }
  }

  void _onGuardStateChanged() {
    if (!mounted || _showForm || _guardRedirecting) return;
    if (_guardAppState?.hydrated == true) _scheduleGuard('hydration_complete');
  }

  @override
  void didPopNext() {
    super.didPopNext();
    _guardRedirecting = false;
    if (_showForm) setState(() => _showForm = false);
    _scheduleGuard('didPopNext');
  }

  void _scheduleGuard(String source) {
    if (_guardScheduled || _guardRedirecting) return;
    _guardScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _guardScheduled = false;
      if (!mounted) return;
      final app = context.read<AppState>();
      if (!app.hydrated) return;

      final dest = resolveLandingRedirect(
        authed: app.authed,
        unlocked: app.unlocked,
        lockedRoute: shouldBypassPublicLandingForAuth() ? '/unlock' : '/pin',
      );
      debugPrint(
        '[ROUTE-GUARD] login loaded source=$source '
        'authed=${app.authed} unlocked=${app.unlocked} '
        'hydrated=true dest=$dest '
        'redirectFired=${dest != null}',
      );
      if (dest != null) {
        _guardRedirecting = true;
        Navigator.of(context).pushReplacementNamed(dest);
        return;
      }

      if (app.lastVaultName != null && app.lastVaultName!.isNotEmpty) {
        _guardRedirecting = true;
        Navigator.of(context).pushReplacementNamed('/unlock');
        return;
      }
      if (!_showForm) setState(() => _showForm = true);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    appRouteObserver.unsubscribe(this);
    _guardAppState?.removeListener(_onGuardStateChanged);
    vaultNameCtrl.removeListener(_maybeMarkZkHandle);
    vaultNameCtrl.clear();
    vaultNameCtrl.dispose();
    pinCtrl.clear();
    pinCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (loading) return;
    final vaultName = vaultNameCtrl.text.trim();
    final pin = pinCtrl.text.trim();
    if (kIsWeb) pinCtrl.clear();
    if (vaultName.isEmpty) {
      setState(() => err = 'Enter your vault name.');
      return;
    }
    final digitsOnly = RegExp(r'^\d+$');
    if (!digitsOnly.hasMatch(pin)) {
      setState(() => err = 'PIN can only contain digits.');
      return;
    }
    if (pin.length < 6) {
      setState(() => err = 'PIN must be at least 6 digits.');
      return;
    }
    if (pin.length > 64) {
      setState(() => err = 'PIN must be 64 digits or fewer.');
      return;
    }
    if (!kIsWeb) pinCtrl.clear();
    setState(() {
      loading = true;
      err = null;
    });

    final authTiming = Stopwatch()..start();
    void pageTiming(
      String stage, {
      bool success = true,
      int? httpStatus,
    }) {
      authTimingDiagnosticPrint(
        stage,
        authTiming.elapsed,
        success: success,
        httpStatus: httpStatus,
      );
    }

    pageTiming('submit_entry');
    final app = context.read<AppState>();

    // Post-2026-07-19 primary login path: derive the vault_handle
    // from the entered username and hit /auth/zk-login-init.
    // A legacy VLT-XXXX handle typed by an adopted user is also
    // accepted — routed via the handle branch of loginVault.
    // An unknown OPAQUE identifier stays on the ZK path in normal builds.
    // A dedicated legacy migration build can opt into /auth/login below.
    final bool entryIsHandle = vh.isExplicitVaultHandleEntry(vaultName);

    // Preflight: verify the entered identifier is derivable BEFORE
    // touching the network. Any exception (InvalidUsername from a
    // malformed input, a bang-null somewhere in the derivation
    // chain) is turned into a controlled error message — never a
    // raw "Null check operator used on a null value" leaks to the
    // user. This also produces a diagnostic vlog line so a future
    // regression can be pinpointed from production logs.
    try {
      if (entryIsHandle) {
        vh.vaultHandleFromDisplay(vaultName);
      } else {
        vh.deriveVaultHandleFromUsername(vaultName);
      }
      vlog('login.preflight.ok', {
        'entry_type': entryIsHandle ? 'handle' : 'username',
        'identifier_len': vaultName.length,
        'pin_len': pin.length,
        'auth_path': 'zk_first_then_legacy_fallback',
      });
    } on vh.InvalidUsername catch (e) {
      releaseWebDiagnosticPrint('[zk-login-diag] '
          'last_step=preflight type=InvalidUsername reason=${e.message}');
      vlog('login.preflight.invalid_username', {'reason': e.message});
      setState(() {
        err = 'Please enter your username.';
        loading = false;
      });
      return;
    } on vh.InvalidVaultHandle catch (e) {
      releaseWebDiagnosticPrint('[zk-login-diag] '
          'last_step=preflight type=InvalidVaultHandle reason=${e.message}');
      vlog('login.preflight.invalid_handle', {'reason': e.message});
      setState(() {
        err = 'Please enter your username.';
        loading = false;
      });
      return;
    } catch (e, stack) {
      final typeName = e.runtimeType.toString();
      releaseWebDiagnosticPrint('[zk-login-diag] '
          'last_step=preflight type=$typeName');
      debugAuthFailureTrace('zk-login-diag', e, stack, step: 'preflight');
      vlog('login.preflight.derivation_failed',
          {'error_type': typeName});
      setState(() {
        err = kAuthDeviceSafeError;
        loading = false;
      });
      return;
    }

    // Step tracker for post-preflight diagnostics.
    //
    // The pre-2026-07-21 build surfaced "Login failed. Please try
    // again." with no clue WHICH step in the ZK login pipeline
    // threw. When the operator sees no /auth/zk-login-init request
    // hit the backend, the failure is by definition before the first
    // POST — the step recorded here is the last one that COMPLETED,
    // so the failing step is (recorded + 1) in the pipeline order.
    //
    // Steps emitted by ZkAuthService.loginVault:
    //   begin, opaque_ready, derive_handle, handle_encoded,
    //   opaque_start_login, post_login_init,   <-- first HTTP
    //   opaque_finish_login, post_login_finalize, decode_response,
    //   unwrap_mvk, unwrap_display_name.
    // The LoginPage's OWN post-loginVault steps use the ``page_``
    // prefix so operators can distinguish page-side from service-side.
    String loginLastStep = 'submit_entry';
    bool zkLoginNotFound = false;
    {
      try {
        releaseWebDiagnosticPrint('[zk-login-step] page/submit_entry '
            'entry_type=${entryIsHandle ? "handle" : "username"} '
            'identifier_len=${vaultName.length} pin_len=${pin.length}');
        vlog('login.zk.attempt', {
          'entry_type': entryIsHandle ? 'handle' : 'username',
        });
        await OpaqueClient.ready();
        loginLastStep = 'page_opaque_ready';
        final zk = ZkAuthService(_zkHttpPost);
        final loginResult = await zk.loginVault(
          vaultName: entryIsHandle ? null : vaultName,
          vaultHandle: entryIsHandle ? vaultName : null,
          pin: pin,
          onStep: (s) => loginLastStep = s,
        );
        loginLastStep = 'page_zk_login_returned';
        // Product-name resolution priority: server-authoritative
        // (backfilled vault_name) > user-typed (when entry was a
        // vault name) > displayName (legacy fallback). Never the
        // VLT handle.
        final resolvedVaultName = loginResult.vaultName ??
            (entryIsHandle ? loginResult.displayName : vaultName);
        app.unlocked = false;
        await app.setSession(
          token: loginResult.sessionToken,
          vaultIdValue: loginResult.vaultId,
          vaultNameValue: resolvedVaultName,
          vaultHandleValue: loginResult.vaultHandle,
          displayNameValue: loginResult.displayName,
          pinFreeLegacyItemRead: loginResult.pinFreeLegacyItemRead,
          pinFreeLegacyFileList: loginResult.pinFreeLegacyFileList,
          pinFreeLegacyFileDownload: loginResult.pinFreeLegacyFileDownload,
        );
        pageTiming('secure_store_complete');
        final LoginVaultMeta? loginMeta;
        if (kPrivateOnlyUnlockEnabled) {
          if (!loginResult.deviceTrustComplete) {
            await _registerDeviceBestEffort(loginResult.sessionToken);
          }
          await _autoConsumeInheritanceTokenIfPresent(
            loginResult.sessionToken, app,
          );
          loginMeta = null;
        } else {
          loginMeta = await resolveLoginVaultMeta(
            loginResult: loginResult,
            registerDevice: () => _registerDeviceBestEffort(loginResult.sessionToken),
            afterDeviceReady: () => _autoConsumeInheritanceTokenIfPresent(
              loginResult.sessionToken, app,
            ),
            fetchVaultMeta: () => _API.getVaultMeta(
              vaultName: resolvedVaultName,
              authToken: loginResult.sessionToken,
            ),
          );
        }
        if (!mounted || app.sessionToken != loginResult.sessionToken ||
            app.vaultId != loginResult.vaultId) {
          throw StateError('Sign-in initialization was superseded.');
        }
        // 2026-07-22 crypto-context refactor. The MVK unwrapped by
        // OPAQUE is preserved in the legacy _keyCache slot for the
        // ZK metadata surface (ZkActiveMvk publish below reads it).
        // But it is NOT the vault key /chat's server-side decrypt
        // uses: /chat derives PBKDF2(pin, vaults.pin_salt,
        // vaults.kdf_iterations) from the current DB row. For
        // ZK-adopted vaults rotated after adoption, MVK != current
        // PBKDF2 key — that divergence was the production
        // first-chat-fail symptom (LoginPage path).
        //
        // Fix: install the atomic VaultCryptoContext with the
        // FRESHLY-DERIVED PBKDF2 key from current /vault-meta.
        // /chat now reads exclusively from VaultCryptoRegistry.
        if (kPrivateOnlyUnlockEnabled) {
          installZkPrivateOnlyUnlockKeys(
            app: app,
            origin: ZkPrivateUnlockOrigin.login,
            sessionToken: loginResult.sessionToken,
            vaultId: loginResult.vaultId,
            vaultName: resolvedVaultName,
            vaultHandle: loginResult.vaultHandle,
            mvk: loginResult.mvk,
            skVault: loginResult.skVaultPrivate,
          );
        } else {
        _VaultCrypto._keyCache[
                _VaultCrypto._ck(loginResult.vaultId, resolvedVaultName)] =
            loginResult.mvk;
        _VaultCrypto._pinCache[
            _VaultCrypto._ck(loginResult.vaultId, resolvedVaultName)] = pin;
        _VaultCrypto.setActiveVault(
          vaultId: loginResult.vaultId,
          vaultName: resolvedVaultName,
        );
        // Publish MVK to the ZK metadata surface BEFORE the PBKDF2
        // derive-and-install below mirrors the vault key into
        // _keyCache (overwriting the MVK slot). ZkActiveMvk is the
        // authoritative source for MVK downstream (see
        // _scheduleMetadataMigration).
        zk_mvk_store.ZkActiveMvk.set(
          mvk: loginResult.mvk,
          vaultId: loginResult.vaultId,
          vaultHandle: loginResult.vaultHandle,
        );
        final loginContext = await deriveAndInstallCryptoContext(
          vaultId: loginResult.vaultId,
          vaultName: resolvedVaultName,
          pin: pin,
          pinSaltBase64: loginMeta!.pinSaltBase64,
          iterations: loginMeta.kdfIterations,
          source: 'zk_login',
          canInstall: () => mounted &&
              app.sessionToken == loginResult.sessionToken &&
              app.vaultId == loginResult.vaultId,
        );
        if (loginContext == null) {
          throw StateError('Sign-in initialization was superseded.');
        }
        pageTiming('vault_pbkdf2_complete');
        // Cache the X25519 private key so the inheritance credential
        // reveal path can decrypt without another OPAQUE round-trip.
        // Cleared on logout / vault switch.
        zk_sk_store.ZkActiveSkVault.set(
          skVault: loginResult.skVaultPrivate,
          vaultId: loginResult.vaultId,
        );
        }
        inheritanceRevealDiag('normal_login_zk_success', {
          'vault_fpr': inheritanceRevealIdFingerprint(loginResult.vaultId),
          'has_vault_handle': loginResult.vaultHandle.isNotEmpty,
          'active_sk_present': zk_sk_store.ZkActiveSkVault.current() != null,
          'active_sk_vault_match':
              zk_sk_store.ZkActiveSkVault.currentVaultId() ==
                  loginResult.vaultId,
        });
        app.markUnlocked();
        _refreshSessionListsBestEffort(app);
        pageTiming('session_hydrated');
        // Both post-login side-effects below can throw independently
        // of the authenticated session. If either raises, the user
        // is ALREADY authenticated — we must not surface a raw
        // exception ("Null check operator used on a null value") as
        // if the login itself failed. Swallow-and-log so the user
        // still lands on /chat.
        try {
          _scheduleMetadataMigration(app: app, pin: pin);
          if (!kPrivateOnlyUnlockEnabled) {
            _scheduleLegacyContentStage(app: app, pin: pin);
          }
        } catch (e) {
          vlog('login.post_login_side_effect_failed',
              {'step': 'schedule_metadata_migration', 'error': e.toString()});
        }
        try {
          await app._persistSessionIdentity(
            legacy_adopt.prefsVaultHandleKey,
            loginResult.vaultHandle, token: loginResult.sessionToken);
        } catch (_) {}
        if (!mounted) return;
        pageTiming('authenticated_route_visible');
        app._recordSuccessfulLoginTiming(authTiming);
        TextInput.finishAutofillContext(shouldSave: false);
        Navigator.pushReplacementNamed(context, '/chat');
        return;
      } on OpaqueUnavailable catch (e, stack) {
        releaseWebDiagnosticPrint('[zk-login-diag] '
            'last_step=$loginLastStep type=OpaqueUnavailable reason=${e.reason}');
        debugAuthFailureTrace('zk-login-diag', e, stack, step: loginLastStep);
        if (!mounted) return;
        setState(() {
          err = kAuthDeviceSafeError;
          loading = false;
        });
        return;
      } on ClientUpgradeRequiredException {
        if (!mounted) return;
        setState(() {
          err = ClientUpgradeRequiredException.message;
          loading = false;
        });
        return;
      } on OpaqueAuthenticationFailed catch (e) {
        // Wrong PIN — @serenity-kit/opaque returned undefined from
        // client.finishLogin, meaning the OPAQUE handshake could not
        // be completed against the stored registration record. Fail
        // closed on the ZK side; the legacy /auth/login fallback
        // MUST NOT run (an OPAQUE auth failure is a definitive
        // "wrong PIN" — retrying against the plaintext-verifier path
        // would produce the same result and just leak timing info).
        releaseWebDiagnosticPrint('[zk-login-diag] '
            'last_step=$loginLastStep type=OpaqueAuthenticationFailed stage=${e.stage}');
        vlog('login.zk.opaque_auth_failed', {'stage': e.stage});
        if (!mounted) return;
        setState(() {
          err = 'Wrong username or PIN.';
          loading = false;
        });
        return;
      } on AuthRetryException catch (e) {
        if (!mounted) return;
        setState(() {
          err = e.message;
          loading = false;
        });
        return;
      } on AuthServiceUnavailableException {
        if (!mounted) return;
        setState(() {
          err = AuthServiceUnavailableException.message;
          loading = false;
        });
        return;
      } on RateLimitedException catch (e) {
        if (!mounted) return;
        setState(() {
          err = authRetryMessage(e.resetInSeconds);
          loading = false;
        });
        return;
      } catch (e, stack) {
        if (app.handleApiException(e)) return;
        final msg = e.toString();
        final typeName = e.runtimeType.toString();
        // Release diagnostics include only structured, non-secret fields.
        releaseWebDiagnosticPrint('[zk-login-diag] '
            'last_step=$loginLastStep type=$typeName');
        // First line of the stack — the top frame usually names the
        // exact file+line that threw, which is the fastest way to
        // identify a bang null in a minified web build.
        final stackLines = stack.toString().split('\n');
        final topFrame = stackLines.isNotEmpty ? stackLines.first : '';
        releaseWebDiagnosticPrint('[zk-login-diag] top_frame=$topFrame');

        vlog('login.zk.failed', {
          'error_type': typeName,
          'last_step': loginLastStep,
        });
        // Only an explicit init lookup miss can enter the separately
        // enabled legacy migration path. Finalize errors, outages, and
        // malformed responses always fail closed.
        final looksLikeAuth401 =
            msg.contains('ZK POST /auth/zk-login-init failed 401');
        if (looksLikeAuth401) {
          zkLoginNotFound = true;
        } else {
          if (!mounted) return;
          debugAuthFailureTrace('zk-login-diag', e, stack, step: loginLastStep);
          setState(() {
            err = kAuthDeviceSafeError;
            loading = false;
          });
          return;
        }
      }
    }

    // Unknown names and handles fail closed. Sending the attempted PIN to
    // /auth/login after an OPAQUE miss would disclose it on the network.
    if (zkLoginNotFound && !legacyAuthFallbackPermitted(
      opaqueLookupMissed: zkLoginNotFound,
      isHandle: entryIsHandle,
    )) {
      if (!mounted) return;
      setState(() {
        err = 'Wrong username or PIN.';
        loading = false;
      });
      return;
    }

    // Legacy path — vault_name + PIN. Reserved for un-adopted vaults
    // that predate the ZK rollout.
    vlog('login.legacy.attempt', {
      'reason': entryIsHandle ? 'handle_not_zk' : 'username_not_zk',
    });
    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final result = await client.authLogin(vaultName: vaultName, pin: pin);
      final token = result['session_token']?.toString() ?? '';
      final vaultId = result['vault_id']?.toString() ?? '';
      final outName = result['vault_name']?.toString() ?? vaultName;
      final display = result['display_username']?.toString();
      final vaultHandle = result['vault_handle']?.toString();
      final newDeviceTrusted = result['new_device_trusted'] == true;
      if (token.isEmpty || vaultId.isEmpty) {
        throw Exception('Login response missing session_token / vault_id');
      }
      await app.setSession(
        token: token,
        vaultIdValue: vaultId,
        vaultNameValue: outName,
        displayNameValue: display,
        vaultHandleValue: vaultHandle,
      );
      pageTiming('secure_store_complete');
      inheritanceRevealDiag('normal_login_legacy_success', {
        'vault_fpr': inheritanceRevealIdFingerprint(vaultId),
        'has_vault_handle':
            vaultHandle != null && vaultHandle.trim().isNotEmpty,
        'active_sk_present': zk_sk_store.ZkActiveSkVault.current() != null,
        'active_sk_vault_match':
            zk_sk_store.ZkActiveSkVault.currentVaultId() == vaultId,
      });
      await _registerDeviceBestEffort(token);
      await _autoConsumeInheritanceTokenIfPresent(token, app);
      await _deriveKeyAndUnlock(app: app, pin: pin);
      pageTiming('key_unwrap_complete');
      if (!mounted) return;
      if (app.unlocked) TextInput.finishAutofillContext(shouldSave: false);
      _notifyNewDeviceTrustedIfNeeded(newDeviceTrusted);
      final adoptedNav = await _tryLegacyAdoptionBestEffort(
        context: context,
        app: app,
        pin: pin,
      );
      if (!mounted) return;
      if (!adoptedNav) {
        pageTiming('authenticated_route_visible');
        Navigator.pushReplacementNamed(context, '/chat');
      }
    } on InvalidCredentialsException catch (e) {
      if (!mounted) return;
      setState(() {
        err = e.message;
        loading = false;
      });
    } on RateLimitedException catch (e) {
      if (!mounted) return;
      setState(() {
        err = authRetryMessage(e.resetInSeconds);
        loading = false;
      });
    } on AuthServiceUnavailableException {
      if (!mounted) return;
      setState(() {
        err = AuthServiceUnavailableException.message;
        loading = false;
      });
    } on VaultFrozenException {
      if (!mounted) return;
      Navigator.pushReplacementNamed(context, '/vault-frozen');
    } on VaultLockedException catch (e) {
      if (!mounted) return;
      setState(() {
        err = e.message;
        loading = false;
      });
    } catch (e, stack) {
      if (app.handleApiException(e)) return;
      if (!mounted) return;
      final typeName = e.runtimeType.toString();
      releaseWebDiagnosticPrint('[zk-login-diag] '
          'last_step=legacy_fallback type=$typeName');
      debugAuthFailureTrace('zk-login-diag', e, stack, step: 'legacy_fallback');
      vlog('login.legacy.failed', {'error_type': typeName});
      setState(() {
        // Controlled copy — never the raw Dart exception. The old
        // "Null check operator used on a null value" from the pre-
        // 2026-07-20 build reached this branch when a bang deeper
        // in the login pipeline blew up.
        err = kAuthDeviceSafeError;
        loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_showForm) return _authGuardProgress();
    final w = MediaQuery.of(context).size.width;
    final isMobile = w < 760;
    return _authAutofillScaffold(
      appBar: TopNavBar(isMobile: isMobile),
      body: _authScrollableCardBody(
        width: w < 420 ? w - 24 : 390,
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: VaultColors.surfaceElevated,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: Colors.white10),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Sign in to your vault',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 22),
                ),
                const SizedBox(height: 10),
                const Text(
                  'Enter your vault name and PIN. Vault names are unique across Svaultai.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: VaultColors.textSecondary),
                ),
                const SizedBox(height: 14),
                Semantics(
                  container: true,
                  identifier: 'auth_vault_name_field',
                  textField: true,
                  child: TextField(
                    key: const Key('auth_vault_name_field'),
                    controller: vaultNameCtrl,
                    autofillHints: kIsWeb
                        ? null
                        : const [AutofillHints.username],
                    autocorrect: false,
                    enabled: !loading,
                    decoration: const InputDecoration(labelText: 'Vault name'),
                  ),
                ),
                const SizedBox(height: 10),
                Semantics(
                  container: true,
                  identifier: 'auth_pin_field',
                  textField: true,
                  child: TextField(
                    key: const Key('auth_pin_field'),
                    controller: pinCtrl,
                    autofillHints: kIsWeb
                        ? null
                        : const [AutofillHints.password],
                    keyboardType: TextInputType.number,
                    obscureText: true,
                    maxLength: 64,
                    maxLengthEnforcement: MaxLengthEnforcement.none,
                    enabled: !loading,
                    decoration: const InputDecoration(
                      counterText: '',
                      labelText: 'PIN',
                      helperText: 'Enter your 6–64 digit PIN.',
                    ),
                    onSubmitted: loading ? null : (_) => _submit(),
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: Semantics(
                    container: true,
                    identifier: 'auth_sign_in_button',
                    button: true,
                    child: FilledButton(
                      key: const Key('auth_sign_in_button'),
                      onPressed: loading ? null : _submit,
                      child: Text(loading ? 'Signing in…' : 'Sign in'),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                TextButton(
                  key: const Key('login_create_vault_link'),
                  onPressed: loading
                      ? null
                      : () =>
                          Navigator.pushReplacementNamed(context, '/signup'),
                  child: Text(
                    AppLocalizations.of(context).authDontHaveVault,
                  ),
                ),
                TextButton.icon(
                  key: const Key('login_form_help_and_faq'),
                  onPressed: loading
                      ? null
                      : () => openHelpCenter(
                            context,
                            mode: hc.HelpCenterMode.public,
                          ),
                  icon: const Icon(Icons.help_outline, size: 16),
                  label: const Text('Help & FAQ'),
                ),
                if (err != null) _authErrorBox(err!),
              ],
            ),
          ),
      ),
    );
  }
}

class SignupPage extends StatefulWidget {
  const SignupPage({super.key});

  @override
  State<SignupPage> createState() => _SignupPageState();
}

class _SignupPageState extends State<SignupPage> {
  final vaultNameCtrl = TextEditingController();
  final displayNameCtrl = TextEditingController();
  final pinCtrl = TextEditingController();
  final confirmPinCtrl = TextEditingController();
  bool acknowledged = false;
  bool loading = false;
  String? err;
  String? vaultNameErr;

  static const int _minPinLength = 6;
  static const int _maxPinLength = 64;

  @override
  void dispose() {
    pinCtrl.clear();
    confirmPinCtrl.clear();
    pinCtrl.dispose();
    confirmPinCtrl.dispose();
    vaultNameCtrl.clear();
    displayNameCtrl.clear();
    vaultNameCtrl.dispose();
    displayNameCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (loading) return;
    final vaultName = vaultNameCtrl.text.trim();
    final displayName = displayNameCtrl.text.trim();
    final pin = pinCtrl.text.trim();
    final confirm = confirmPinCtrl.text.trim();
    if (kIsWeb) {
      pinCtrl.clear();
      confirmPinCtrl.clear();
    }

    setState(() {
      err = null;
      vaultNameErr = null;
    });

    if (vaultName.isEmpty) {
      setState(() => vaultNameErr = 'Pick a vault name.');
      return;
    }
    final digitsOnly = RegExp(r'^\d+$');
    if (!digitsOnly.hasMatch(pin)) {
      setState(() => err = 'PIN can only contain digits.');
      return;
    }
    if (pin.length < _minPinLength) {
      setState(() => err = 'PIN must be at least 6 digits.');
      return;
    }
    if (pin.length > _maxPinLength) {
      setState(() => err = 'PIN must be 64 digits or fewer.');
      return;
    }
    if (pin != confirm) {
      setState(() => err = 'PINs do not match.');
      return;
    }
    if (!acknowledged) {
      setState(() => err =
          'Please confirm you understand Svaultai cannot recover your vault.');
      return;
    }

    if (!kIsWeb) {
      pinCtrl.clear();
      confirmPinCtrl.clear();
    }
    setState(() => loading = true);
    final app = context.read<AppState>();

    // ZK signup path: mints a fresh Vault Handle, runs OPAQUE
    // registration, wraps a random MVK. The user's chosen
    // display_username (or vault_name) is encrypted client-side and
    // never sent to the server as plaintext.
    try {
      await OpaqueClient.ready();

      // Identity contract (2026-07-20 corrected):
      //   vaultName    = user-chosen identity used both for signing
      //                  into the vault AND as the vault AI's name.
      //                  ONE string with ONE meaning. Preserved
      //                  as-typed for UI + prompt injection; used
      //                  as the sole authentication input.
      //   displayName  = optional human owner's visible name.
      //                  Rendered in the profile menu only. Never
      //                  substituted for vaultName anywhere.
      final displayNameForEncrypt =
          displayName.isEmpty ? vaultName : displayName;

      final zk = ZkAuthService(_zkHttpPost);
      final result = await zk.registerVault(
        // The vaultName the user typed drives BOTH the deterministic
        // lookup derivation (SHA-256 for username_lookup_v1 sent to
        // server) AND the server-side plaintext vault_name column
        // (needed authoritatively for LLM prompt injection). See the
        // 2026-07-20 privacy clarification: vault_name is
        // product-facing server-visible metadata, not a private
        // credential.
        vaultName: vaultName,
        displayName: displayNameForEncrypt,
        pin: pin,
      );

      await app.setSession(
        token: result.sessionToken,
        vaultIdValue: result.vaultId,
        // vaultNameValue is the USER-CHOSEN name — the same string
        // the user typed. Never the VLT handle, never a random hex.
        vaultNameValue: vaultName,
        vaultHandleValue: result.vaultHandle,
        // Optional display name — only when the user set it
        // explicitly.
        displayNameValue: displayName.isEmpty ? null : displayName,
      );
      await _registerDeviceBestEffort(result.sessionToken);
      await _autoConsumeInheritanceTokenIfPresent(
        result.sessionToken,
        app,
      );
      // Crypto cache key MUST match what the ``unlocked`` invariant
      // getter reads at [main.dart:908]:
      //     _VaultCrypto.hasKeyFor(vaultId: vId, vaultName: vName)
      // where ``vName`` is ``AppState._vaultName`` (populated with
      // the user-typed vault name via setSession above). Before the
      // ed825aa unification, this line stored the entry under
      // ``result.vaultHandle`` (the VLT-... identifier) which no
      // longer matches — that mismatch produced the "signup
      // succeeds → redirect back to PIN" symptom because
      // ``unlocked`` returned false immediately.
      if (kPrivateOnlyUnlockEnabled) {
        installZkPrivateOnlyUnlockKeys(
          app: app,
          origin: ZkPrivateUnlockOrigin.signup,
          sessionToken: result.sessionToken,
          vaultId: result.vaultId,
          vaultName: vaultName,
          vaultHandle: result.vaultHandle,
          mvk: result.mvk,
          skVault: result.skVaultPrivate,
        );
      } else {
      _VaultCrypto._keyCache[_VaultCrypto._ck(result.vaultId, vaultName)] =
          result.mvk;
      _VaultCrypto._pinCache[_VaultCrypto._ck(result.vaultId, vaultName)] = pin;
      _VaultCrypto.setActiveVault(
        vaultId: result.vaultId,
        vaultName: vaultName,
      );
      // Publish MVK explicitly before the PBKDF2 mirror overwrites
      // _keyCache — see the LoginPage ZK path.
      zk_mvk_store.ZkActiveMvk.set(
        mvk: result.mvk,
        vaultId: result.vaultId,
        vaultHandle: result.vaultHandle,
      );
      // 2026-07-22 crypto-context refactor. Fresh ZK signup writes
      // a random MVK; the server's /chat handler derives PBKDF2 from
      // the vault's pin_salt/kdf_iterations (set at signup). We
      // install the atomic VaultCryptoContext from that DB state so
      // /chat encrypt uses the same key the server will derive.
      // See LoginPage ZK path for the full incident context.
      try {
        final _zkSignupMeta = await _API.getVaultMeta(
          vaultName: vaultName,
          authToken: result.sessionToken,
        );
        final _zkSignupSalt = _zkSignupMeta['pin_salt']?.toString();
        final _zkSignupIter =
            (_zkSignupMeta['kdf_iterations'] as num?)?.toInt();
        if (_zkSignupSalt != null &&
            _zkSignupSalt.isNotEmpty &&
            _zkSignupIter != null) {
          final _zkSignupCtx = await deriveAndInstallCryptoContext(
            vaultId: result.vaultId,
            vaultName: vaultName,
            pin: pin,
            pinSaltBase64: _zkSignupSalt,
            iterations: _zkSignupIter,
            source: 'zk_signup',
          );
          if (_zkSignupCtx == null) {
            vlog('signup.zk.derive.superseded', {'vaultName': vaultName});
          }
        } else {
          vlog('signup.zk.meta_missing_fields', {
            'has_salt': _zkSignupSalt != null,
            'has_iter': _zkSignupIter != null,
          });
        }
      } catch (e) {
        vlog('signup.zk.pbkdf2_derive_failed', {
          'error': e.toString(),
          'vaultName': vaultName,
        });
      }
      }
      app.markUnlocked();
      _refreshSessionListsBestEffort(app);

      if (!mounted) return;
      // Successful ZK registration enters the app directly. The
      // internal vault handle is persisted client-side by
      // ``ZkAuthService`` for the next ZK login, but never shown to
      // the user — the only user-visible credentials are the
      // username and PIN they just chose.
      TextInput.finishAutofillContext(shouldSave: false);
      Navigator.of(context).pushReplacementNamed('/chat');
      return;
    } on OpaqueUnavailable catch (e) {
      // If WASM did not load (rare), inform the user and stop —
      // silently falling back to legacy signup would produce a
      // plaintext-vault-name row that the user cannot log into via
      // their new bundle later. Better to fail loudly.
      if (!mounted) return;
      setState(() {
        err = 'Secure signup module failed to load: ${e.reason}';
        loading = false;
      });
      return;
    } on AuthRetryException catch (e) {
      if (!mounted) return;
      setState(() {
        err = e.message;
        loading = false;
      });
      return;
    } on AuthServiceUnavailableException {
      if (!mounted) return;
      setState(() {
        err = AuthServiceUnavailableException.signupMessage;
        loading = false;
      });
      return;
    } on RateLimitedException catch (e) {
      if (!mounted) return;
      setState(() {
        err = authRetryMessage(e.resetInSeconds);
        loading = false;
      });
      return;
    } catch (e) {
      // Classify the failure so the user never sees a raw
      // "ZK POST /auth/zk-register-finalize failed 409"
      // string. The _zkHttpPost helper throws:
      //   Exception('ZK POST <path> failed <status>')
      // Match the two operationally meaningful cases and map them
      // to friendly copy; anything else stays generic.
      if (app.handleApiException(e)) return;
      final msg = e.toString();
      releaseWebDiagnosticPrint('[zk-signup-diag] error_type=${e.runtimeType}');
      String friendly;
      if (msg.contains('failed 409') || msg.contains('HTTP 409')) {
        // Duplicate username — the backend's canonical copy is
        // "Username already taken. Please choose another." but the
        // raw exception also carries the URL and status. Show only
        // the friendly form.
        friendly = 'That username is already taken. Please choose another.';
      } else if (msg.contains('failed 429') || msg.contains('HTTP 429')) {
        friendly = 'Too many attempts. Please wait and try again.';
      } else if (msg.contains('failed 500') ||
          msg.contains('failed 502') ||
          msg.contains('failed 503') ||
          msg.contains('failed 504') ||
          msg.contains('HTTP 500') ||
          msg.contains('HTTP 502') ||
          msg.contains('HTTP 503') ||
          msg.contains('HTTP 504')) {
        friendly =
            'SVaultAI is temporarily unavailable. Your vault was not created. '
            'Please try again shortly.';
      } else {
        friendly = 'Signup failed. Please try again.';
      }
      if (!mounted) return;
      setState(() {
        err = friendly;
        loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.of(context).size.width;
    final isMobile = w < 760;
    return _authAutofillScaffold(
      appBar: TopNavBar(isMobile: isMobile),
      body: Center(
        child: SizedBox(
          width: w < 480 ? w - 24 : 440,
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: VaultColors.surfaceElevated,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: Colors.white10),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Create your vault',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 22),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Pick a unique vault name and a PIN. Together they are your account.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: VaultColors.textSecondary),
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFA726).withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: const Color(0xFFFFA726).withValues(alpha: 0.45),
                      ),
                    ),
                    child: const Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.warning_amber_rounded,
                            color: Color(0xFFFFA726), size: 22),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'If you forget your vault name or PIN, Svaultai '
                            'cannot recover your vault.',
                            style: TextStyle(
                              color: Color(0xFFFFE0B2),
                              fontSize: 13,
                              height: 1.4,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    key: const Key('signup_vault_name_field'),
                    controller: vaultNameCtrl,
                    autofillHints: kIsWeb
                        ? null
                        : const [AutofillHints.newUsername],
                    autocorrect: false,
                    enabled: !loading,
                    decoration: InputDecoration(
                      labelText: 'Vault name',
                      hintText: 'e.g. Alexa, Atlas, Mira',
                      errorText: vaultNameErr,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const Key('signup_display_name_field'),
                    controller: displayNameCtrl,
                    enabled: !loading,
                    decoration: const InputDecoration(
                      labelText: 'Display name (optional)',
                      hintText: 'Shown in your welcome header',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const Key('signup_pin_field'),
                    controller: pinCtrl,
                    autofillHints: kIsWeb
                        ? null
                        : const [AutofillHints.newPassword],
                    keyboardType: TextInputType.number,
                    obscureText: true,
                    maxLength: _maxPinLength,
                    maxLengthEnforcement: MaxLengthEnforcement.none,
                    enabled: !loading,
                    decoration: const InputDecoration(
                      counterText: '',
                      labelText: 'PIN (6–64 digits)',
                      helperText: 'Create a 6–64 digit PIN.',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const Key('signup_confirm_pin_field'),
                    controller: confirmPinCtrl,
                    autofillHints: kIsWeb
                        ? null
                        : const [AutofillHints.newPassword],
                    keyboardType: TextInputType.number,
                    obscureText: true,
                    maxLength: _maxPinLength,
                    maxLengthEnforcement: MaxLengthEnforcement.none,
                    enabled: !loading,
                    decoration: const InputDecoration(
                      counterText: '',
                      labelText: 'Confirm PIN',
                    ),
                    onSubmitted: loading ? null : (_) => _submit(),
                  ),
                  const SizedBox(height: 10),
                  InkWell(
                    onTap: loading
                        ? null
                        : () => setState(() => acknowledged = !acknowledged),
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Checkbox(
                            key: const Key('signup_risk_checkbox'),
                            value: acknowledged,
                            onChanged: loading
                                ? null
                                : (v) =>
                                    setState(() => acknowledged = v ?? false),
                          ),
                          const Expanded(
                            child: Padding(
                              padding: EdgeInsets.only(top: 12),
                              child: Text(
                                'I understand and accept this risk.',
                                style: TextStyle(
                                  color: Color(0xFFE0E0E0),
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      key: const Key('signup_create_vault_button'),
                      onPressed: loading ? null : _submit,
                      child: Text(loading ? 'Creating…' : 'Create vault'),
                    ),
                  ),
                  TextButton(
                    onPressed: loading
                        ? null
                        : () =>
                            Navigator.pushReplacementNamed(context, '/login'),
                    child: Text(
                      AppLocalizations.of(context).authAlreadyHaveVault,
                    ),
                  ),
                  if (err != null) _authErrorBox(err!),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class UnlockPage extends StatefulWidget {
  const UnlockPage({super.key});

  @override
  State<UnlockPage> createState() => _UnlockPageState();
}

class _UnlockPageState extends State<UnlockPage> {
  final pinCtrl = TextEditingController();
  bool loading = false;
  String? err;
  bool _leavingForLogin = false;

  Future<void> _submit() async {
    if (loading) return;
    final app = context.read<AppState>();
    final name = app.lastVaultName;
    // Cache invariants: to run the ZK unlock path we need either the
    // last used vault_handle (VLT-... display) OR the last used
    // vault_name (legacy). A stale / partially-cleared cache — for
    // example `lastVaultName` present but `last_display_username`
    // wiped — would send us to /unlock with no way to look up the
    // account. Route the user through full /login instead of
    // attempting an unlock that would 100% miss.
    if (name == null || name.isEmpty) {
      releaseWebDiagnosticPrint(
        '[zk-unlock-diag] cache_incomplete=lastVaultName_missing',
      );
      Navigator.pushReplacementNamed(context, '/login');
      return;
    }
    final pin = pinCtrl.text.trim();
    if (kIsWeb) pinCtrl.clear();
    if (pin.isEmpty) {
      setState(() => err = 'Enter your PIN.');
      return;
    }
    final digitsOnly = RegExp(r'^\d+$');
    if (!digitsOnly.hasMatch(pin)) {
      setState(() => err = 'PIN can only contain digits.');
      return;
    }
    if (pin.length < 6) {
      setState(() => err = 'PIN must be at least 6 digits.');
      return;
    }
    if (pin.length > 64) {
      setState(() => err = 'PIN must be 64 digits or fewer.');
      return;
    }
    if (!kIsWeb) pinCtrl.clear();
    setState(() {
      loading = true;
      err = null;
    });

    final authTiming = Stopwatch()..start();
    void pageTiming(
      String stage, {
      bool success = true,
      int? httpStatus,
    }) {
      authTimingDiagnosticPrint(
        stage,
        authTiming.elapsed,
        success: success,
        httpStatus: httpStatus,
      );
    }

    pageTiming('submit_entry');
    // Under the corrected identity model (ed825aa), lastVaultName
    // holds the USER-TYPED vault name — the same string used for
    // both signing in and as the vault AI's name. Only sessions
    // predating that migration might carry a VLT-... handle in
    // this slot (via the SharedPreferences fallback chain in
    // hydrate). Route accordingly: user-typed name → ZK vault-
    // name path; literal VLT handle → ZK handle path. Legacy
    // /auth/login is a last-resort fallback for unadopted pre-ZK
    // accounts (the ZK path 401's on those because no vault_handle
    // row exists for the derived bytes).
    // A PIN-only return already has the authoritative protocol handle saved
    // locally. Prefer it over deriving a new handle from last_vault_name:
    // historical builds could persist a server-normalized/friendly name in
    // that slot, and deriving from that value selects a different OPAQUE
    // record. The handle remains internal and is never rendered in the field.
    final loginId = selectInheritanceRevealLoginIdentifier(
      vaultName: name,
      lastVaultName: app.lastVaultName,
      vaultHandle: app.vaultHandle,
    );
    final zkLoginUsesHandle = loginId.vaultHandle != null;
    String unlockLastStep = 'submit_entry';
    bool zkLoginNotFound = false;
    {
      try {
        releaseWebDiagnosticPrint('[zk-unlock-step] page/submit_entry '
            'entry_type=${zkLoginUsesHandle ? "stored_handle" : "name"}');
        await OpaqueClient.ready();
        unlockLastStep = 'page_opaque_ready';
        final zk = ZkAuthService(_zkHttpPost);
        final loginResult = await zk.loginVault(
          vaultName: loginId.vaultName,
          vaultHandle: loginId.vaultHandle,
          pin: pin,
          onStep: (s) => unlockLastStep = s,
        );
        unlockLastStep = 'page_zk_login_returned';
        // Preferred: server-authoritative vault_name from the
        // finalize response. If null (e.g. an existing account
        // whose column hasn't been backfilled yet), use the
        // typed name when the entry was a vault name, or the
        // client-side app.vaultName / decrypted displayName when
        // the entry was a VLT handle. Never the VLT handle
        // itself.
        final resolvedVaultName = loginResult.vaultName ??
            (zkLoginUsesHandle
                ? (app.vaultName ?? loginResult.displayName)
                : name);
        app.unlocked = false;
        await app.setSession(
          token: loginResult.sessionToken,
          vaultIdValue: loginResult.vaultId,
          vaultNameValue: resolvedVaultName,
          vaultHandleValue: loginResult.vaultHandle,
          displayNameValue: loginResult.displayName,
          pinFreeLegacyItemRead: loginResult.pinFreeLegacyItemRead,
          pinFreeLegacyFileList: loginResult.pinFreeLegacyFileList,
          pinFreeLegacyFileDownload: loginResult.pinFreeLegacyFileDownload,
        );
        pageTiming('secure_store_complete');
        final LoginVaultMeta? loginMeta;
        if (kPrivateOnlyUnlockEnabled) {
          if (!loginResult.deviceTrustComplete) {
            await _registerDeviceBestEffort(loginResult.sessionToken);
          }
          await _autoConsumeInheritanceTokenIfPresent(
            loginResult.sessionToken, app,
          );
          loginMeta = null;
        } else {
          loginMeta = await resolveLoginVaultMeta(
            loginResult: loginResult,
            registerDevice: () => _registerDeviceBestEffort(loginResult.sessionToken),
            afterDeviceReady: () => _autoConsumeInheritanceTokenIfPresent(
              loginResult.sessionToken, app,
            ),
            fetchVaultMeta: () => _API.getVaultMeta(
              vaultName: resolvedVaultName,
              authToken: loginResult.sessionToken,
            ),
          );
        }
        if (!mounted || app.sessionToken != loginResult.sessionToken ||
            app.vaultId != loginResult.vaultId) {
          throw StateError('Unlock initialization was superseded.');
        }
        // 2026-07-22 crypto-context refactor. Preserve MVK in
        // _keyCache for the ZK metadata surface, but install the
        // freshly-derived PBKDF2 VaultCryptoContext for /chat. See
        // the LoginPage ZK path above for the full incident context.
        if (kPrivateOnlyUnlockEnabled) {
          installZkPrivateOnlyUnlockKeys(
            app: app,
            origin: ZkPrivateUnlockOrigin.unlock,
            sessionToken: loginResult.sessionToken,
            vaultId: loginResult.vaultId,
            vaultName: resolvedVaultName,
            vaultHandle: loginResult.vaultHandle,
            mvk: loginResult.mvk,
            skVault: loginResult.skVaultPrivate,
          );
        } else {
        _VaultCrypto._keyCache[
                _VaultCrypto._ck(loginResult.vaultId, resolvedVaultName)] =
            loginResult.mvk;
        _VaultCrypto._pinCache[
            _VaultCrypto._ck(loginResult.vaultId, resolvedVaultName)] = pin;
        _VaultCrypto.setActiveVault(
          vaultId: loginResult.vaultId,
          vaultName: resolvedVaultName,
        );
        // Publish MVK explicitly before the PBKDF2 mirror overwrites
        // _keyCache — see the LoginPage ZK path above.
        zk_mvk_store.ZkActiveMvk.set(
          mvk: loginResult.mvk,
          vaultId: loginResult.vaultId,
          vaultHandle: loginResult.vaultHandle,
        );
        final loginContext = await deriveAndInstallCryptoContext(
          vaultId: loginResult.vaultId,
          vaultName: resolvedVaultName,
          pin: pin,
          pinSaltBase64: loginMeta!.pinSaltBase64,
          iterations: loginMeta.kdfIterations,
          source: 'zk_unlock',
          canInstall: () => mounted &&
              app.sessionToken == loginResult.sessionToken &&
              app.vaultId == loginResult.vaultId,
        );
        if (loginContext == null) {
          throw StateError('Unlock initialization was superseded.');
        }
        pageTiming('vault_pbkdf2_complete');
        // Cache the X25519 private key so the inheritance credential
        // reveal path can decrypt without another OPAQUE round-trip.
        // Cleared on logout / vault switch.
        zk_sk_store.ZkActiveSkVault.set(
          skVault: loginResult.skVaultPrivate,
          vaultId: loginResult.vaultId,
        );
        }
        inheritanceRevealDiag('normal_unlock_zk_success', {
          'vault_fpr': inheritanceRevealIdFingerprint(loginResult.vaultId),
          'has_vault_handle': loginResult.vaultHandle.isNotEmpty,
          'active_sk_present': zk_sk_store.ZkActiveSkVault.current() != null,
          'active_sk_vault_match':
              zk_sk_store.ZkActiveSkVault.currentVaultId() ==
                  loginResult.vaultId,
        });
        app.markUnlocked();
        _refreshSessionListsBestEffort(app);
        pageTiming('session_hydrated');
        // Post-login side-effects are best-effort; a failure here
        // must not surface as a raw Dart exception (the old
        // "Null check operator used on a null value" symptom).
        try {
          _scheduleMetadataMigration(app: app, pin: pin);
          if (!kPrivateOnlyUnlockEnabled) {
            _scheduleLegacyContentStage(app: app, pin: pin);
          }
        } catch (e) {
          vlog('unlock.post_login_side_effect_failed',
              {'step': 'schedule_metadata_migration', 'error': e.toString()});
        }
        if (!mounted) return;
        pageTiming('authenticated_route_visible');
        app._recordSuccessfulLoginTiming(authTiming);
        TextInput.finishAutofillContext(shouldSave: false);
        Navigator.pushReplacementNamed(context, '/chat');
        return;
      } on OpaqueUnavailable catch (e, stack) {
        releaseWebDiagnosticPrint('[zk-unlock-diag] '
            'last_step=$unlockLastStep type=OpaqueUnavailable reason=${e.reason}');
        debugAuthFailureTrace('zk-unlock-diag', e, stack, step: unlockLastStep);
        if (!mounted) return;
        setState(() {
          err = kUnlockDeviceSafeError;
          loading = false;
        });
        return;
      } on ClientUpgradeRequiredException {
        if (!mounted) return;
        setState(() {
          err = ClientUpgradeRequiredException.message;
          loading = false;
        });
        return;
      } on OpaqueAuthenticationFailed catch (e) {
        // Same wrong-PIN classification as LoginPage — see the
        // matching catch there for the rationale.
        releaseWebDiagnosticPrint('[zk-unlock-diag] '
            'last_step=$unlockLastStep type=OpaqueAuthenticationFailed stage=${e.stage}');
        vlog('unlock.zk.opaque_auth_failed', {'stage': e.stage});
        if (!mounted) return;
        setState(() {
          err = 'Wrong username or PIN.';
          loading = false;
        });
        return;
      } on AuthRetryException catch (e) {
        if (!mounted) return;
        setState(() {
          err = e.message;
          loading = false;
        });
        return;
      } on AuthServiceUnavailableException {
        if (!mounted) return;
        setState(() {
          err = AuthServiceUnavailableException.message;
          loading = false;
        });
        return;
      } catch (e, stack) {
        if (app.handleApiException(e)) return;
        final typeName = e.runtimeType.toString();
        final msg = e.toString();
        releaseWebDiagnosticPrint('[zk-unlock-diag] '
            'last_step=$unlockLastStep type=$typeName');
        debugAuthFailureTrace('zk-unlock-diag', e, stack, step: unlockLastStep);
        vlog('unlock.zk.failed', {
          'error_type': typeName,
          'last_step': unlockLastStep,
        });
        // Only an explicit OPAQUE init miss is eligible for the
        // separately enabled legacy migration path.
        final looksLikeAuth401 =
            msg.contains('ZK POST /auth/zk-login-init failed 401');
        if (looksLikeAuth401 && !zkLoginUsesHandle) {
          zkLoginNotFound = true;
        } else {
          if (!mounted) return;
          setState(() {
            err = kUnlockDeviceSafeError;
            loading = false;
          });
          return;
        }
      }
    }

    // An OPAQUE miss cannot trigger a plaintext PIN request in normal builds.
    if (zkLoginNotFound && !legacyAuthFallbackPermitted(
      opaqueLookupMissed: zkLoginNotFound,
      isHandle: zkLoginUsesHandle,
    )) {
      if (!mounted) return;
      setState(() {
        err = 'Wrong username or PIN.';
        loading = false;
      });
      return;
    }

    // Legacy /auth/login fallback — reserved for un-adopted vaults
    // that predate the ZK rollout (no vault_handle row exists for
    // their derived bytes, so the ZK path 401's; the plaintext
    // pin_verifier still works).
    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final result = await client.authLogin(vaultName: name, pin: pin);
      final token = result['session_token']?.toString() ?? '';
      final vaultId = result['vault_id']?.toString() ?? '';
      final outName = result['vault_name']?.toString() ?? name;
      final display = result['display_username']?.toString();
      final vaultHandle = result['vault_handle']?.toString();
      final newDeviceTrusted = result['new_device_trusted'] == true;
      if (token.isEmpty || vaultId.isEmpty) {
        throw Exception('Login response missing session_token / vault_id');
      }
      await app.setSession(
        token: token,
        vaultIdValue: vaultId,
        vaultNameValue: outName,
        displayNameValue: display,
        vaultHandleValue: vaultHandle,
      );
      pageTiming('secure_store_complete');
      inheritanceRevealDiag('normal_unlock_legacy_success', {
        'vault_fpr': inheritanceRevealIdFingerprint(vaultId),
        'has_vault_handle':
            vaultHandle != null && vaultHandle.trim().isNotEmpty,
        'active_sk_present': zk_sk_store.ZkActiveSkVault.current() != null,
        'active_sk_vault_match':
            zk_sk_store.ZkActiveSkVault.currentVaultId() == vaultId,
      });
      await _registerDeviceBestEffort(token);
      await _autoConsumeInheritanceTokenIfPresent(token, app);
      await _deriveKeyAndUnlock(app: app, pin: pin);
      pageTiming('key_unwrap_complete');
      if (!mounted) return;
      if (app.unlocked) TextInput.finishAutofillContext(shouldSave: false);
      _notifyNewDeviceTrustedIfNeeded(newDeviceTrusted);
      final adoptedNav = await _tryLegacyAdoptionBestEffort(
        context: context,
        app: app,
        pin: pin,
      );
      if (!mounted) return;
      if (!adoptedNav) {
        pageTiming('authenticated_route_visible');
        Navigator.pushReplacementNamed(context, '/chat');
      }
    } on InvalidCredentialsException catch (e) {
      if (!mounted) return;
      setState(() {
        err = e.message;
        loading = false;
      });
    } on RateLimitedException catch (e) {
      if (!mounted) return;
      setState(() {
        err = authRetryMessage(e.resetInSeconds);
        loading = false;
      });
    } on AuthServiceUnavailableException {
      if (!mounted) return;
      setState(() {
        err = AuthServiceUnavailableException.message;
        loading = false;
      });
    } on VaultFrozenException {
      if (!mounted) return;
      Navigator.pushReplacementNamed(context, '/vault-frozen');
    } on VaultLockedException catch (e) {
      if (!mounted) return;
      setState(() {
        err = e.message;
        loading = false;
      });
    } catch (e, stack) {
      if (app.handleApiException(e)) return;
      final typeName = e.runtimeType.toString();
      releaseWebDiagnosticPrint('[zk-unlock-diag] '
          'last_step=legacy_fallback type=$typeName');
      debugAuthFailureTrace('zk-unlock-diag', e, stack,
          step: 'legacy_fallback');
      vlog('unlock.legacy.failed', {'error_type': typeName});
      if (!mounted) return;
      setState(() {
        err = kUnlockDeviceSafeError;
        loading = false;
      });
    }
  }

  Future<void> _useAnotherVault() async {
    if (_leavingForLogin) return;
    setState(() => _leavingForLogin = true);
    final app = context.read<AppState>();
    await app.clearSession(keepLastVaultName: false);
    if (!mounted) return;
    Navigator.pushReplacementNamed(context, '/login');
  }

  @override
  void dispose() {
    pinCtrl.clear();
    pinCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();

    if (app.lastVaultName == null && !_leavingForLogin) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_leavingForLogin) {
          _leavingForLogin = true;
          Navigator.pushReplacementNamed(context, '/login');
        }
      });
      return const Scaffold();
    }
    if (_leavingForLogin) return const Scaffold();
    final w = MediaQuery.of(context).size.width;
    final isMobile = w < 760;
    return _authAutofillScaffold(
      appBar: TopNavBar(isMobile: isMobile),
      body: _authScrollableCardBody(
        width: w < 420 ? w - 24 : 390,
          child: Container(
            padding: const EdgeInsets.all(22),
            decoration: BoxDecoration(
              color: VaultColors.surfaceElevated,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: Colors.white10),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Welcome back',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 22,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Enter your 6–64 digit PIN.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: VaultColors.textSecondary),
                ),
                const SizedBox(height: 14),
                Semantics(
                  container: true,
                  identifier: 'auth_unlock_pin_field',
                  textField: true,
                  child: TextField(
                    key: const Key('auth_unlock_pin_field'),
                    controller: pinCtrl,
                    autofillHints: kIsWeb
                        ? null
                        : const [AutofillHints.password],
                    keyboardType: TextInputType.number,
                    obscureText: true,
                    autofocus: true,
                    maxLength: 64,
                    maxLengthEnforcement: MaxLengthEnforcement.none,
                    enabled: !loading,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 22, letterSpacing: 10),
                    decoration: const InputDecoration(
                      counterText: '',
                      hintText: '••••••',
                    ),
                    onSubmitted: loading ? null : (_) => _submit(),
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: Semantics(
                    container: true,
                    identifier: 'auth_unlock_button',
                    button: true,
                    child: FilledButton(
                      key: const Key('auth_unlock_button'),
                      onPressed: loading ? null : _submit,
                      child: Text(loading ? 'Unlocking…' : 'Unlock'),
                    ),
                  ),
                ),
                TextButton(
                  key: const Key('unlock_use_another_vault_button'),
                  onPressed: loading ? null : _useAnotherVault,
                  child: Text(
                    AppLocalizations.of(context).authUseAnotherVault,
                  ),
                ),
                if (err != null) _authErrorBox(err!),
              ],
            ),
          ),
      ),
    );
  }
}

class PinGatePage extends StatefulWidget {
  const PinGatePage({super.key});

  @override
  State<PinGatePage> createState() => _PinGatePageState();
}

class _PinGatePageState extends State<PinGatePage> {
  final pinController = TextEditingController();
  String? err;

  bool? creating;

  bool _submitting = false;

  bool _acknowledgedNoRecovery = false;

  static const int _minPinLengthCreate = 6;
  static const int _minPinLengthUnlock = 6;
  static const int _maxPinLength = 64;

  @override
  void dispose() {
    pinController.clear();
    pinController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _decide();
  }

  Future<void> _decide() async {
    vlog('pin.mode.loading');
    final app = context.read<AppState>();
    final token = app.sessionToken;

    if (token == null) {
      if (mounted) {
        Navigator.pushReplacementNamed(
          context,
          app.lastVaultName != null ? '/unlock' : '/login',
        );
      }
      return;
    }

    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final result = await client.getMyVault(authToken: token);
      if (app.sessionToken != token) return;

      final hasVault = result['has_vault'] == true;
      final isOrphaned = result['is_orphaned'] == true;
      final mustReset = result['must_reset'] == true;
      final backendVaultName = result['vault_name']?.toString();

      vlog('pin.mode.backend', {
        'has_vault': hasVault,
        'vault_name': backendVaultName,
        'is_orphaned': isOrphaned,
        'must_reset': mustReset,
      });

      if (isOrphaned) {
        app.recoveryInfo = VaultRecoveryInfo.fromMap(
          result['orphan_data'] is Map<String, dynamic>
              ? result['orphan_data'] as Map<String, dynamic>
              : null,
        );
        if (!mounted) return;
        Navigator.pushReplacementNamed(context, '/recover');
        return;
      }

      if (mustReset) {
        if (!mounted) return;
        Navigator.pushReplacementNamed(context, '/vault-frozen');
        return;
      }

      app.recoveryInfo = null;

      if (hasVault &&
          backendVaultName != null &&
          backendVaultName.trim().isNotEmpty) {
        app.vaultName = backendVaultName.trim();
        app.lastVaultName = backendVaultName.trim();
        await app._persistSessionIdentity(
          'last_vault_name', backendVaultName.trim(), token: token);
      }

      if (mounted) {
        setState(() {
          creating = false;
        });
      }
    } catch (e) {
      if (app.handleApiException(e)) return;
      vlog('pin.mode.final', {
        'mode': 'enter',
        'reason': 'getMyVault_error',
        'error': e.toString(),
      });
      if (mounted) {
        setState(() => creating = false);
      }
    }
  }

  String get _pin => pinController.text.trim();

  Future<void> _useAnotherVault() async {
    if (_submitting) return;
    final app = context.read<AppState>();
    await app.clearSession(keepLastVaultName: false);
    if (!mounted) return;
    Navigator.pushReplacementNamed(context, '/login');
  }

  Future<void> _submit() async {
    if (_submitting) return;

    final mode = creating;
    if (mode == null) return;
    final pin = _pin;
    if (kIsWeb) pinController.clear();
    final minLen = _minPinLengthUnlock;
    final digitsOnly = RegExp(r'^\d+$');
    if (!digitsOnly.hasMatch(pin)) {
      setState(() {
        err = 'PIN can only contain digits.';
      });
      return;
    }
    if (pin.length < minLen) {
      setState(() {
        err = 'PIN must be at least 6 digits.';
      });
      return;
    }
    if (pin.length > _maxPinLength) {
      setState(() {
        err = 'PIN must be 64 digits or fewer.';
      });
      return;
    }

    if (!kIsWeb) pinController.clear();
    setState(() {
      _submitting = true;
      err = null;
    });

    final submitStartedAt = DateTime.now();
    final app = context.read<AppState>();
    try {
      final ok = await app.verifyPin(
        pin,
        restoreZkSessionKeys: true,
        scheduleZkMigrationAfterUnlock: true,
      );
      if (!ok) {
        setState(() {
          err = app.lockMessage ?? 'Incorrect PIN. Try again.';
        });
        return;
      }

      if (!mounted) return;
      vlog('pin.timing.post_pin_navigate', {
        'mode': 'unlock',
        'elapsed_ms': DateTime.now().difference(submitStartedAt).inMilliseconds,
        'route': '/chat',
      });
      TextInput.finishAutofillContext(shouldSave: false);
      Navigator.pushReplacementNamed(context, '/chat');
    } on RateLimitedException catch (e) {
      if (!mounted) return;
      final seconds = (e.resetInSeconds ?? 60).clamp(1, 86400);
      setState(() => err = 'Too many attempts. Try again in $seconds seconds.');
    } on AuthRetryException catch (e) {
      if (!mounted) return;
      setState(() => err = e.message);
    } catch (e) {
      if (app.handleApiException(e)) return;
      setState(() => err = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.of(context).size.width;
    final isMobile = w < 760;

    final mode = creating;
    if (mode == null) {
      return Scaffold(
        appBar: TopNavBar(showActions: false, isMobile: isMobile),
        body: Center(
          child: SizedBox(
            width: w < 420 ? w - 24 : 390,
            child: Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: VaultColors.surfaceElevated,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: Colors.white10),
              ),
              child: const Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    height: 28,
                    width: 28,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(height: 14),
                  Text(
                    'Checking your vault...',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    final title = mode ? 'Create your PIN' : 'Enter your PIN';

    return _authAutofillScaffold(
      appBar: TopNavBar(showActions: false, isMobile: isMobile),
      body: _authScrollableCardBody(
        width: w < 420 ? w - 24 : 390,
          child: Container(
            padding: const EdgeInsets.all(22),
            decoration: BoxDecoration(
              color: VaultColors.surfaceElevated,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: Colors.white10),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title,
                    style: const TextStyle(
                        fontSize: 24, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                Text(
                  mode
                      ? 'Create a 6–64 digit PIN.'
                      : 'Enter your 6–64 digit PIN.',
                  style:
                      const TextStyle(color: VaultColors.textSecondary, fontSize: 12),
                ),
                const SizedBox(height: 16),
                if (mode) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFA726).withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: const Color(0xFFFFA726).withValues(alpha: 0.45),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.warning_amber_rounded,
                          color: Color(0xFFFFA726),
                          size: 22,
                        ),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Text(
                            'Svaultai cannot reset, recover, view, or '
                            'bypass your PIN.\n'
                            'If you forget it, your vault may become '
                            'permanently inaccessible.',
                            style: TextStyle(
                              color: Color(0xFFFFE0B2),
                              fontSize: 13,
                              height: 1.4,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  InkWell(
                    onTap: _submitting
                        ? null
                        : () => setState(() {
                              _acknowledgedNoRecovery =
                                  !_acknowledgedNoRecovery;
                            }),
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Checkbox(
                            value: _acknowledgedNoRecovery,
                            onChanged: _submitting
                                ? null
                                : (v) => setState(() {
                                      _acknowledgedNoRecovery = v ?? false;
                                    }),
                          ),
                          const Expanded(
                            child: Padding(
                              padding: EdgeInsets.only(top: 12),
                              child: Text(
                                'I understand that Svaultai cannot '
                                'recover my PIN.',
                                style: TextStyle(
                                  color: Color(0xFFE0E0E0),
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ] else ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: VaultColors.surface,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.info_outline,
                          color: VaultColors.textSecondary,
                          size: 18,
                        ),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Remember: Svaultai cannot recover forgotten PINs.',
                            style: TextStyle(
                              color: VaultColors.textSecondary,
                              fontSize: 12,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  key: const Key('pin_gate_pin_field'),
                  controller: pinController,
                  autofillHints: kIsWeb
                      ? null
                      : [mode ? AutofillHints.newPassword : AutofillHints.password],
                  keyboardType: TextInputType.number,
                  obscureText: true,
                  maxLength: _maxPinLength,
                  maxLengthEnforcement: MaxLengthEnforcement.none,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 22, letterSpacing: 10),
                  decoration: const InputDecoration(
                    counterText: '',
                    hintText: '••••••',
                  ),
                  enabled: !_submitting,
                  onSubmitted: _submitting ? null : (_) => _submit(),
                ),
                const SizedBox(height: 10),
                if (err != null)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.red.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(err!,
                        style: const TextStyle(color: Colors.redAccent)),
                  ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const Key('pin_gate_submit_button'),
                    onPressed:
                        (_submitting || (mode && !_acknowledgedNoRecovery))
                            ? null
                            : _submit,
                    child: _submitting
                        ? const SizedBox(
                            height: 18,
                            width: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(mode ? 'Create PIN' : 'Unlock'),
                  ),
                ),
                if (!mode)
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: Text(
                      'Returning users only need their PIN to get back into their vault.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: VaultColors.textSecondary, fontSize: 12),
                    ),
                  ),
                if (!mode)
                  TextButton(
                    onPressed: _submitting ? null : _useAnotherVault,
                    child: Text(
                      AppLocalizations.of(context).authLogInAnotherVault,
                    ),
                  ),
              ],
            ),
          ),
      ),
    );
  }
}

class VaultFrozenPage extends StatelessWidget {
  const VaultFrozenPage({super.key});

  Future<void> _signOut(BuildContext context) async {
    final app = context.read<AppState>();
    await app.signOutEverywhere();
    if (app.sessionToken != null || !context.mounted) return;
    Navigator.pushNamedAndRemoveUntil(context, '/', (route) => false);
  }

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.of(context).size.width;
    final isMobile = w < 760;

    return Scaffold(
      appBar: TopNavBar(showActions: false, isMobile: isMobile),
      body: Center(
        child: SizedBox(
          width: w < 480 ? w - 24 : 460,
          child: Container(
            padding: const EdgeInsets.all(22),
            decoration: BoxDecoration(
              color: VaultColors.surfaceElevated,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: Colors.white10),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: const [
                    Icon(Icons.ac_unit, color: Colors.amber, size: 28),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Vault frozen',
                        style: TextStyle(
                            fontSize: 22, fontWeight: FontWeight.w800),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                const Text(
                  'This vault has been frozen because an inheritance transfer '
                  'completed. Its contents have already been moved to the '
                  'beneficiary\'s account, and the original vault can no '
                  'longer be unlocked.',
                  style: TextStyle(
                      color: Color(0xFFECECEC), fontSize: 14, height: 1.5),
                ),
                const SizedBox(height: 20),
                OutlinedButton.icon(
                  onPressed: () => _signOut(context),
                  icon: const Icon(Icons.logout),
                  label: Text(AppLocalizations.of(context).commonSignOut),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class VaultRecoveryPage extends StatefulWidget {
  const VaultRecoveryPage({super.key});

  @override
  State<VaultRecoveryPage> createState() => _VaultRecoveryPageState();
}

class _VaultRecoveryPageState extends State<VaultRecoveryPage> {
  bool _wiping = false;
  String? _err;

  Future<void> _confirmAndWipe(BuildContext context) async {
    final app = context.read<AppState>();
    final info = app.recoveryInfo;
    if (info == null) {
      Navigator.pushReplacementNamed(context, '/pin');
      return;
    }

    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) {
        return AlertDialog(
          backgroundColor: VaultColors.surfaceElevated,
          title: Text(
            AppLocalizations.of(dialogCtx).confirmEraseTitle,
          ),
          content: Text(
            'This permanently removes ${info.itemCount} encrypted login(s) '
            'and ${info.fileCount} encrypted file(s) that can no longer be unlocked '
            'because the recovery key for the previous vault was lost.\n\n'
            'This cannot be undone.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              child: Text(AppLocalizations.of(dialogCtx).commonCancel),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
              onPressed: () => Navigator.pop(dialogCtx, true),
              child: Text(
                AppLocalizations.of(dialogCtx).confirmEraseButton,
              ),
            ),
          ],
        );
      },
    );

    if (ok != true) return;

    setState(() {
      _wiping = true;
      _err = null;
    });

    try {
      await app.wipeOrphanDataAndClear();
      if (!context.mounted) return;
      Navigator.pushReplacementNamed(context, '/pin');
    } catch (e) {
      if (app.handleApiException(e)) return;
      if (!mounted) return;
      setState(() {
        _err = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _wiping = false);
    }
  }

  Future<void> _signOut(BuildContext context) async {
    final app = context.read<AppState>();
    await app.signOutEverywhere();
    if (app.sessionToken != null || !context.mounted) return;
    Navigator.pushNamedAndRemoveUntil(context, '/', (route) => false);
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final info = app.recoveryInfo ?? const VaultRecoveryInfo();
    final w = MediaQuery.of(context).size.width;
    final isMobile = w < 760;

    return Scaffold(
      appBar: TopNavBar(showActions: false, isMobile: isMobile),
      body: Center(
        child: SizedBox(
          width: w < 480 ? w - 24 : 460,
          child: Container(
            padding: const EdgeInsets.all(22),
            decoration: BoxDecoration(
              color: VaultColors.surfaceElevated,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: Colors.white10),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: const [
                    Icon(Icons.warning_amber_rounded,
                        color: Colors.amber, size: 28),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Vault recovery required',
                        style: TextStyle(
                            fontSize: 22, fontWeight: FontWeight.w800),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  info.vaultName != null && info.vaultName!.isNotEmpty
                      ? 'We found encrypted data tied to your account from a previous '
                          'vault ("${info.vaultName}"), but the vault profile that held '
                          'the recovery key is missing.'
                      : 'We found encrypted data tied to your account, but the vault '
                          'profile that held the recovery key is missing.',
                  style: const TextStyle(
                      color: Color(0xFFECECEC), fontSize: 14, height: 1.5),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Without that key, the old data cannot be decrypted by anyone, '
                  'including you. To protect your account, Svaultai will not let a '
                  'new vault be created on top of it. You must erase the unrecoverable '
                  'data before starting fresh.',
                  style: TextStyle(
                      color: VaultColors.textSecondary, fontSize: 13, height: 1.5),
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.black26,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Unrecoverable logins: ${info.itemCount}',
                          style: const TextStyle(fontSize: 13)),
                      const SizedBox(height: 4),
                      Text('Unrecoverable files: ${info.fileCount}',
                          style: const TextStyle(fontSize: 13)),
                    ],
                  ),
                ),
                if (_err != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.red.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(_err!,
                        style: const TextStyle(color: Colors.redAccent)),
                  ),
                ],
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _wiping ? null : () => _confirmAndWipe(context),
                  style:
                      FilledButton.styleFrom(backgroundColor: Colors.redAccent),
                  icon: _wiping
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.delete_forever_outlined),
                  label: Text(_wiping ? 'Erasing…' : 'Erase and start over'),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _wiping ? null : () => _signOut(context),
                  icon: const Icon(Icons.logout),
                  label: Text(AppLocalizations.of(context).commonSignOut),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class ChatDashboardPage extends StatefulWidget {
  const ChatDashboardPage({super.key});

  @override
  State<ChatDashboardPage> createState() => _ChatDashboardPageState();
}

class _CreateChoiceTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _CreateChoiceTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      onTap: onTap,
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.chevron_right),
    );
  }
}

class MemoryProposalStripResult {
  final String strippedBuffer;
  final String? jsonPayload;
  const MemoryProposalStripResult({
    required this.strippedBuffer,
    required this.jsonPayload,
  });
}

const String kMemoryProposalOpen = '<<VAULTAI_MEMORY_PROPOSAL>>';
const String kMemoryProposalClose = '<<END>>';

/// Scan `buffer` for the `<<VAULTAI_MEMORY_PROPOSAL>>{json}<<END>>`
/// sentinel. If a full sentinel is found, returns the JSON payload
/// and a buffer with the sentinel + one trailing blank line
/// removed. If only the opening marker is present (mid-chunk), the
/// buffer is truncated at the marker to keep the sentinel out of
/// user view until the closing marker arrives. If `alreadyFinalized`
/// is true, `jsonPayload` is returned as null even when the full
/// sentinel is present, so the caller does not re-fire the finalize
/// call — but the buffer is still stripped so repeated observations
/// across SSE chunks do not leak the sentinel.
///
/// File-scope function (not a method) so the sentinel-strip logic
/// can be tested in isolation without a widget harness.
MemoryProposalStripResult extractAndStripMemoryProposal({
  required String buffer,
  required bool alreadyFinalized,
}) {
  final openIdx = buffer.indexOf(kMemoryProposalOpen);
  if (openIdx < 0) {
    return MemoryProposalStripResult(
      strippedBuffer: buffer,
      jsonPayload: null,
    );
  }
  final closeIdx = buffer.indexOf(
    kMemoryProposalClose,
    openIdx + kMemoryProposalOpen.length,
  );
  if (closeIdx < 0) {
    return MemoryProposalStripResult(
      strippedBuffer: buffer.substring(0, openIdx),
      jsonPayload: null,
    );
  }
  final jsonStart = openIdx + kMemoryProposalOpen.length;
  final jsonPayload = buffer.substring(jsonStart, closeIdx);
  final afterClose = closeIdx + kMemoryProposalClose.length;
  final tail =
      buffer.substring(afterClose).replaceFirst(RegExp(r'^\r?\n\r?\n'), '');
  final strippedBuffer = buffer.substring(0, openIdx) + tail;
  return MemoryProposalStripResult(
    strippedBuffer: strippedBuffer,
    jsonPayload: alreadyFinalized ? null : jsonPayload,
  );
}

bool isClientSecureItemDeleteConfirmationPhrase(String message) {
  return RegExp(
    r'^\s*(?:yes|confirm(?:\s+delete)?|delete\s+(?:it|that|now)|go\s+ahead(?:\s+and\s+delete\s+it)?|proceed|do\s+it)\s*[.!?]*\s*$',
    caseSensitive: false,
  ).hasMatch(message);
}

bool isClientSecureItemDeleteCancellationPhrase(String message) {
  return RegExp(
    r"^\s*(?:no|nope|cancel(?:\s+(?:it|that|delete))?|keep\s+it|never\s*mind|don'?t\s+delete(?:\s+(?:it|that))?)\s*[.!?]*\s*$",
    caseSensitive: false,
  ).hasMatch(message);
}

bool conciergeKeysAllowBinding({
  required String vaultId,
  required VaultCryptoContext? keyContext,
  required SecretKey? mvk,
  required String? mvkVaultId,
  required bool privateOnly,
}) {
  if (mvk == null || mvkVaultId != vaultId) return false;
  if (privateOnly) return keyContext == null;
  return keyContext != null && keyContext.vaultId == vaultId;
}

class _ChatDashboardPageState extends State<ChatDashboardPage> {
  bool _cryptoBillingBannerDismissed = false;
  BillingLoadState? _cryptoBillingBannerLastState;
  late final VaultAIClient _assetsApiClient =
      VaultAIClient(baseUrl: backendBaseUrl);
  ConciergeExposureBindings? _conciergeExposureBindings;
  ConciergeVaultRepository? _conciergeExposureRepository;
  bool _conciergeLoginEditBusy = false;
  String? _conciergeExposureSession;
  String? _conciergeExposureDeviceId;
  VaultCryptoContext? _conciergeExposureKeyContext;
  SecretKey? _conciergeExposureMvk;
  http.Client? _conciergeExposureHttp;

  void _clearConciergeExposureBindings() {
    _conciergeExposureBindings = null;
    _conciergeExposureRepository = null;
    _conciergeExposureSession = null;
    _conciergeExposureDeviceId = null;
    _conciergeExposureKeyContext = null;
    _conciergeExposureMvk = null;
    _conciergeExposureHttp?.close();
    _conciergeExposureHttp = null;
  }

  ConciergeExposureBindings? _exposureBindingsFor(AppState app) {
    final token = app.sessionToken;
    final deviceId = apiClientDeviceId();
    final vaultId = app.vaultId;
    final keyContext = VaultCryptoRegistry.current;
    final mvk = zk_mvk_store.ZkActiveMvk.current();
    if (!app.authed || !app.unlocked || token == null || vaultId == null ||
        deviceId == null || deviceId.isEmpty ||
        !conciergeKeysAllowBinding(
          vaultId: vaultId,
          keyContext: keyContext,
          mvk: mvk,
          mvkVaultId: zk_mvk_store.ZkActiveMvk.currentVaultId(),
          privateOnly: kPrivateOnlyUnlockEnabled,
        )) {
      _clearConciergeExposureBindings();
      return null;
    }
    if (_conciergeExposureSession == token &&
        _conciergeExposureDeviceId == deviceId &&
        identical(_conciergeExposureKeyContext, keyContext) &&
        identical(_conciergeExposureMvk, mvk)) {
      return _conciergeExposureBindings;
    }
    _clearConciergeExposureBindings();
    final transport = http.Client();
    _conciergeExposureHttp = transport;
    _conciergeExposureSession = token;
    _conciergeExposureDeviceId = deviceId;
    _conciergeExposureKeyContext = keyContext;
    _conciergeExposureMvk = mvk;
    final repository = ConciergeVaultRepository(
      baseUrl: backendBaseUrl, authToken: token, vaultId: vaultId,
      deviceId: deviceId,
      client: transport,
    );
    _conciergeExposureRepository = repository;
    _conciergeExposureBindings = ConciergeExposureBindings(
      accessChanges: app,
      captureAccess: () => ConciergeAccessLease(isCurrent: () =>
          mounted && app.authed && app.unlocked &&
          app.sessionToken == token && app.vaultId == vaultId &&
          apiClientDeviceId() == deviceId &&
          identical(VaultCryptoRegistry.current, keyContext) &&
          identical(zk_mvk_store.ZkActiveMvk.current(), mvk) &&
          identical(_conciergeExposureHttp, transport)),
      loadLogins: repository.loadLogins,
      readEncryptedState: repository.readEncryptedState,
      writeEncryptedState: repository.writeEncryptedState,
      provider: ConciergeBackendProvider(
        baseUrl: backendBaseUrl, authToken: token, deviceId: deviceId,
        client: transport,
      ),
      passwordChecker: PwnedPasswordChecker(client: transport),
      onUpdateLogin: (loginId, title, itemType) =>
          _openConciergeLoginEditor(loginId, itemType),
    );
    return _conciergeExposureBindings;
  }

  Future<void> _openConciergeLoginEditor(String loginId, String itemType) async {
    if (_conciergeLoginEditBusy) return;
    final bindings = _conciergeExposureBindings;
    final repository = _conciergeExposureRepository;
    if (bindings == null || repository == null) return;
    final access = bindings.captureAccess();
    final app = context.read<AppState>();
    _conciergeLoginEditBusy = true;
    try {
      access.assertCurrent();
      final item = await repository.loadLoginForEdit(loginId, access);
      access.assertCurrent();
      if (!mounted || item.itemType != itemType) return;
      await showConciergeLeaseDialog<bool>(
        context: context,
        sessionChanges: app,
        access: access,
        builder: (_) => SecureItemEditDialog(
          title: item.title,
          itemType: item.itemType,
          dialogTitle: 'Update saved login',
          initialFields: {
            for (final field in item.fields.entries)
              if (field.value is String) field.key: field.value as String,
          },
          onSave: ({
            required String oldTitle,
            required String itemType,
            required String newTitle,
            required Map<String, String> fields,
          }) async {
            try {
              access.assertCurrent();
              await repository.updateLoginById(
                loginId, newTitle, fields, access,
                expectedItemType: item.itemType,
              );
              access.assertCurrent();
              _showSnack('Saved vault entry updated.');
              // Refresh through the normal Logins page only when opened;
              // Concierge never invokes the legacy PIN-reading list fallback.
              setState(() {
                hasLoadedSecureItems = false;
                secureItemsError = null;
              });
              return true;
            } on ConciergeAccessExpired {
              return false;
            } on SavedItemUpdateRequiredException catch (e) {
              if (access.isCurrent && mounted) _showSnack(e.toString());
              return false;
            } catch (_) {
              if (access.isCurrent && mounted) {
                _showSnack('Could not update this entry. Refresh and try again.');
              }
              return false;
            }
          },
        ),
      );
    } on ConciergeAccessExpired {
      // Stale private UI is dismissed by the lease-bound dialog.
    } catch (_) {
      if (access.isCurrent && mounted) {
        _showSnack('This saved login is unavailable. Refresh and try again.');
      }
    } finally {
      _conciergeLoginEditBusy = false;
    }
  }

  Future<void> _openSecureItemView(String service, String itemType,
      {String? itemId}) async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultName = app.vaultName;
    final safeTitle = service.trim();
    if (token == null || vaultName == null || safeTitle.isEmpty) {
      _showSnack('Session expired.');
      return;
    }

    try {
      final privateZk = _privateZkSavedItemSession(app);
      final pin = privateZk ? null : await _VaultCrypto.currentPinOrThrow();
      if (!mounted || app.sessionToken != token || app.vaultName != vaultName ||
          !app.unlocked) {
        return;
      }
      final client = _savedItemClient(app);
      // The selected reader accepts V2 items and proof-gated legacy items.
      // A private unlock has no cached PIN: the legacy reader prompts for a
      // one-time local proof and never uses the raw-PIN detail endpoint.
      final fetched = await client.getVaultSecureItem(
        vaultName: vaultName,
        service: safeTitle,
        itemId: itemId,
        itemType: itemType,
        pin: privateZk ? '' : pin!,
        authToken: token,
      );
      final rawFields = fetched['fields'];
      final fields = <String, String>{
        if (rawFields is Map)
          for (final entry in rawFields.entries)
            if (entry.value is String)
              entry.key.toString(): entry.value as String,
      };
      if (!mounted || app.sessionToken != token || app.vaultName != vaultName ||
          !app.unlocked) {
        return;
      }

      final readableValue = secureItemViewTextFor(itemType, fields);
      final legacyPrivate =
          privateZk && fetched['storage_engine'] == 'legacy_compatibility';
      await showSecureItemDetailSheet(
        context,
        title: safeTitle,
        itemType: itemType,
        username: fields['username'],
        revealedValue: readableValue.isEmpty ? null : readableValue,
        onCopyUsername: (value) {
          Clipboard.setData(ClipboardData(text: value));
          _showSnack('Username copied');
        },
        onCopyValue: (value) {
          Clipboard.setData(ClipboardData(text: value));
          _showSnack('Value copied');
        },
        onEdit: legacyPrivate && !kEnableKeylessLegacySavedItemEdit
            ? null
            : (title, type) {
                Navigator.of(context).pop();
                _openSecureItemEditDialog(
                  title,
                  type,
                  initialFields: fields,
                  itemId: fetched['id']?.toString() ?? itemId,
                );
              },
        onDelete: legacyPrivate && !kEnableKeylessLegacySavedItemDelete
            ? null
            : (title, type) {
                Navigator.of(context).pop();
                _startSecureItemDeleteConfirmation(title, type,
                    itemId: fetched['id']?.toString() ?? itemId);
              },
      );
    } catch (e) {
      if (app.handleApiException(e)) return;
      _showSnack('Could not open saved item: $e');
    }
  }

  Future<void> _showCreateMenu() async {
    final app = context.read<AppState>();
    if (!app.authed || !app.unlocked) {
      _showSnack('Unlock your vault first.');
      return;
    }
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 520),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 18),
            child: Column(
              key: const Key('vault_create_menu'),
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Create',
                  style: Theme.of(ctx).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                _CreateChoiceTile(
                  key: const Key('create_choice_login'),
                  icon: Icons.key_outlined,
                  title: 'Login',
                  subtitle: 'Credentials and access details',
                  onTap: () => Navigator.pop(ctx, 'login'),
                ),
                _CreateChoiceTile(
                  key: const Key('create_choice_file'),
                  icon: Icons.upload_file_outlined,
                  title: 'File',
                  subtitle: 'Documents, images, videos, and uploads',
                  onTap: () => Navigator.pop(ctx, 'file'),
                ),
                _CreateChoiceTile(
                  key: const Key('create_choice_memory'),
                  icon: Icons.auto_stories_outlined,
                  title: 'Memory',
                  subtitle: 'Notes, facts, keys, Wi-Fi details, and more',
                  onTap: () => Navigator.pop(ctx, 'memory'),
                ),
                const SizedBox(height: 8),
                TextButton(
                  key: const Key('create_menu_cancel'),
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(AppLocalizations.of(ctx).commonCancel),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'login':
        await _openSecureItemEditDialog('', 'login', createMode: true);
        break;
      case 'file':
        await _pickFile();
        break;
      case 'memory':
        await _openCreateMemoryDialog();
        break;
    }
  }

  Future<void> _openCreateMemoryDialog() async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultName = app.vaultName;
    if (token == null || vaultName == null || vaultName.isEmpty) {
      _showSnack('Session expired.');
      return;
    }
    try {
      await _requireMemoryWriteAccess(app, token);
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final inventory = await client.listZkMemories(authToken: token, limit: 0);
      if (!mounted || app.sessionToken != token) return;
      final data = await showMemoryEditorDialog(
        context,
        existingMemories: ((inventory['items'] as List?) ?? const [])
            .whereType<Map>()
            .map((row) => Map<String, dynamic>.from(row)),
      );
      if (data == null || !mounted || app.sessionToken != token) return;
      await client.upsertZkMemory(
        authToken: token,
        data: data,
      );
      if (!mounted) return;
      _showSnack('Memory saved');
      setState(() {
        selectedSection = _DashboardSection.memory;
        _memoryRefreshGeneration++;
      });
      unawaited(app.refreshVaultStats());
    } on InvalidVaultUnlockException {
      _showSnack(kPrivateOnlyUnlockEnabled
          ? 'Unlock your vault again to save memory.'
          : 'Your vault is locked. Please enter your PIN again.');
    } catch (e) {
      if (app.handleApiException(e)) return;
      _showSnack(e is MemoryTitleConflictException
          ? kMemoryTitleConflictMessage
          : e is MemorySaveReadbackException
              ? e.toString()
              : 'Could not save memory: $e');
    }
  }

  Future<void> _requireMemoryWriteAccess(AppState app, String token) async {
    if (!app.unlocked || app.sessionToken != token) {
      throw const InvalidVaultUnlockException();
    }
    if (kPrivateOnlyUnlockEnabled &&
        (app.vaultHandle?.isNotEmpty == true ||
            PrivateZkPinTransportSession.active)) {
      if (!PrivateZkPinTransportSession.active ||
          zk_mvk_store.ZkActiveMvk.current() == null ||
          zk_mvk_store.ZkActiveMvk.currentVaultId() != app.vaultId ||
          zk_mvk_store.ZkActiveMvk.currentVaultHandle() != app.vaultHandle) {
        throw const InvalidVaultUnlockException();
      }
      return;
    }
    await _VaultCrypto.currentPinOrThrow();
  }

  Future<void> _openSecureItemEditDialog(String service, String itemType,
      {Map<String, String>? initialFields, bool createMode = false,
      String? itemId}) async {
    final app = context.read<AppState>();
    final dialogToken = app.sessionToken;
    final dialogVaultId = app.vaultId;
    final keylessZkWrite = kEnableKeylessSavedItemWrite &&
        (zk_mvk_store.ZkActiveMvk.current() != null ||
            app.vaultHandle?.isNotEmpty == true);
    final dialogMvk = keylessZkWrite
        ? zk_mvk_store.ZkActiveMvk.current() : null;
    if (keylessZkWrite &&
        (!kEnableKeylessSavedItemRead || dialogMvk == null)) {
      _showSnack('Private saved-item editing needs a fresh vault unlock.');
      return;
    }
    bool dialogIsCurrent() => mounted && app.unlocked &&
        app.sessionToken == dialogToken && app.vaultId == dialogVaultId &&
        (!keylessZkWrite ||
            identical(zk_mvk_store.ZkActiveMvk.current(), dialogMvk));

    Map<String, String> resolved = initialFields ?? const {};
    bool legacyKeylessEdit = false;
    // A create dialog has no existing item to fetch. Calling the read endpoint
    // with an empty service produced a misleading "Could not load" banner on
    // both web and iOS before the user had entered anything.
    if (!createMode &&
        (resolved.isEmpty || (keylessZkWrite && itemId == null) ||
            (keylessZkWrite && kEnableKeylessLegacySavedItemEdit))) {
      final token = app.sessionToken;
      if (token != null && app.vaultName != null) {
        try {
          final pin = keylessZkWrite
              ? '' : await _VaultCrypto.currentPinOrThrow();
          if (!dialogIsCurrent()) return;
          final privateZk = _privateZkSavedItemSession(app);
          final client = _savedItemClient(app);
          final fetched = privateZk && !kEnableKeylessLegacySavedItemEdit
              ? await client.getZkVaultSecureItemOnly(
                  authToken: token,
                  service: service,
                  itemType: itemType,
                  itemId: itemId,
                )
              : await client.getVaultSecureItem(
                  vaultName: app.vaultName!,
                  service: service,
                  itemId: itemId,
                  itemType: itemType,
                  pin: pin,
                  authToken: token,
                );
          legacyKeylessEdit = keylessZkWrite &&
              kEnableKeylessLegacySavedItemEdit &&
              fetched['storage_engine'] == 'legacy_compatibility';
          if (keylessZkWrite && !legacyKeylessEdit &&
              fetched['storage_engine'] != 'ciphertext') {
            _showSnack('This saved item needs migration before editing.');
            return;
          }
          final raw = fetched['fields'];
          if (!dialogIsCurrent()) return;
          itemId = fetched['id']?.toString() ?? itemId;
          if (raw is Map) {
            resolved = <String, String>{
              for (final e in raw.entries)
                if (e.value is String) e.key.toString(): e.value as String,
            };
          }
        } catch (e) {
          if (app.handleApiException(e)) return;

          _showSnack('Could not load this saved item. Refresh and try again.');
          return;
        }
      }
    }
    if (!mounted || !dialogIsCurrent()) return;
    await showSecureItemEditDialog(
      context,
      title: service,
      itemType: itemType,
      dialogTitle: createMode
          ? 'New ${kSecureItemTypeLabelsForDetail[itemType] ?? 'saved item'}'
          : null,
      initialFields: resolved,
      onSave: ({
        required String oldTitle,
        required String itemType,
        required String newTitle,
        required Map<String, String> fields,
      }) async {
        final token = app.sessionToken;
        if (token == null || app.vaultName == null || !dialogIsCurrent()) {
          _showSnack('Session expired.');
          return false;
        }
        try {
          final pin = keylessZkWrite
              ? '' : await _VaultCrypto.currentPinOrThrow();
          if (!dialogIsCurrent()) return false;
          final client = _savedItemClient(app);
          final oldServiceForRequest =
              oldTitle.trim().isEmpty ? newTitle : oldTitle;
          if (keylessZkWrite && !legacyKeylessEdit) {
            await client.saveZkVaultSecureItem(
              authToken: token,
              itemType: itemType,
              service: newTitle,
              fields: Map<String, dynamic>.from(fields),
              itemId: createMode ? null : int.tryParse(itemId ?? ''),
              expectedOldService: createMode ? null : oldServiceForRequest,
            );
          } else {
            await client.updateVaultSecureItem(
              vaultName: app.vaultName!,
              oldService: oldServiceForRequest,
              itemId: itemId,
              createOnly: createMode,
              itemType: itemType,
              newService: newTitle == oldServiceForRequest ? null : newTitle,
              fields: fields.isEmpty ? null : fields,
              pin: pin,
              authToken: token,
            );
          }
          if (!dialogIsCurrent()) return false;

          final isLogin = itemType == 'login' || itemType == 'credential';
          _showSnack(createMode
              ? (isLogin ? 'Login saved' : 'Saved item')
              : (isLogin ? 'Updated login' : 'Updated saved item'));
          await _reloadVaultLoginsAfterMutation();
          if (!keylessZkWrite || legacyKeylessEdit) {
            unawaited(app.refreshVaultStats());
          }
          if (createMode && isLogin) {
            setState(() => selectedSection = _DashboardSection.logins);
          }
          return true;
        } catch (e) {
          if (app.handleApiException(e)) return false;
          // Keep failures inside the still-open editor. Its safe error
          // mapping preserves entered fields and makes retry feedback visible.
          rethrow;
        }
      },
    );
  }

  bool _isCryptoItemType(String itemType) {
    switch (itemType) {
      case 'crypto_wallet_address':
      case 'crypto_seed_phrase':
      case 'crypto_private_key':
      case 'crypto_recovery_phrase':
      case 'crypto_note':
      case 'crypto_transaction_note':
      case 'crypto_exchange_note':
      case 'crypto_hardware_wallet_note':
        return true;
      default:
        return false;
    }
  }

  String _copyFieldKeyForCryptoType(String itemType) {
    switch (itemType) {
      case 'crypto_wallet_address':
        return 'wallet_address';
      case 'crypto_seed_phrase':
        return 'seed_phrase';
      case 'crypto_private_key':
        return 'private_key';
      case 'crypto_recovery_phrase':
        return 'recovery_phrase';
      case 'crypto_note':
        return 'crypto_note';
      case 'crypto_transaction_note':
        return 'transaction_note';
      case 'crypto_exchange_note':
        return 'exchange_note';
      case 'crypto_hardware_wallet_note':
        return 'hardware_wallet_note';
      default:
        return '';
    }
  }

  Future<void> _copyCryptoValueToClipboard(
      String service, String itemType) async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultName = app.vaultName;
    if (token == null || vaultName == null) {
      _showSnack('Session expired.');
      return;
    }
    final fieldKey = _copyFieldKeyForCryptoType(itemType);
    if (fieldKey.isEmpty) {
      _showSnack("Can't copy this record type.");
      return;
    }
    try {
      final privateZk = _privateZkSavedItemSession(app);
      final pin = privateZk ? '' : await _VaultCrypto.currentPinOrThrow();
      if (!mounted || !app.unlocked || app.sessionToken != token ||
          app.vaultName != vaultName) {
        return;
      }
      final client = _savedItemClient(app);
      final fetched = await client.getVaultSecureItem(
        vaultName: vaultName,
        service: service,
        itemType: itemType,
        pin: pin,
        authToken: token,
      );
      if (!mounted || !app.unlocked || app.sessionToken != token ||
          app.vaultName != vaultName) {
        return;
      }
      final raw = fetched['fields'];
      String? value;
      if (raw is Map && raw[fieldKey] is String) {
        value = raw[fieldKey] as String;
      }
      if (value == null || value.isEmpty) {
        _showSnack("Couldn't copy — value not found.");
        return;
      }
      await Clipboard.setData(ClipboardData(text: value));
      _showSnack('Copied to clipboard');
    } catch (e) {
      if (app.handleApiException(e)) return;
      _showSnack('Could not copy value.');
    }
  }

  Future<void> _openCryptoReceivePanel(String service, String itemType) async {
    if (itemType != 'crypto_wallet_address') {
      _showSnack("Receive QR is available only for saved wallet addresses.");
      return;
    }
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultName = app.vaultName;
    if (token == null || vaultName == null) {
      _showSnack('Session expired.');
      return;
    }
    try {
      final privateZk = _privateZkSavedItemSession(app);
      final pin = privateZk ? '' : await _VaultCrypto.currentPinOrThrow();
      if (!mounted || !app.unlocked || app.sessionToken != token ||
          app.vaultName != vaultName) {
        return;
      }
      final client = _savedItemClient(app);
      final fetched = await client.getVaultSecureItem(
        vaultName: vaultName,
        service: service,
        itemType: itemType,
        pin: pin,
        authToken: token,
      );
      if (!mounted || !app.unlocked || app.sessionToken != token ||
          app.vaultName != vaultName) {
        return;
      }
      final raw = fetched['fields'];
      String? address;
      String? network;
      if (raw is Map) {
        if (raw['wallet_address'] is String) {
          address = raw['wallet_address'] as String;
        }
        if (raw['network'] is String) {
          network = raw['network'] as String;
        }
      }
      if (address == null || address.isEmpty) {
        _showSnack("Couldn't open Receive — saved address not found.");
        return;
      }
      if (!mounted) return;
      await showReceivePanelDialog(
        context,
        title: service.isNotEmpty ? service : 'Crypto wallet',
        address: address,
        network: network,
        onCopy: (a) async {
          await Clipboard.setData(ClipboardData(text: a));
          _showSnack('Address copied');
        },
      );
    } catch (e) {
      if (app.handleApiException(e)) return;
      _showSnack('Could not open Receive panel.');
    }
  }

  Future<void> _startSecureItemDeleteConfirmation(
      String service, String itemType, {String? itemId}) async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultName = app.vaultName;
    final activeVaultId = app.vaultId;
    if (token == null || vaultName == null) {
      _showSnack('Session expired.');
      return;
    }
    if (!app.unlocked) {
      _showSnack('Your vault is locked. Please enter your PIN again.');
      return;
    }
    final privateZk = _privateZkSavedItemSession(app);
    if (activeVaultId == null ||
        (privateZk
            ? !kEnableKeylessSavedItemRead ||
                zk_mvk_store.ZkActiveMvk.current() == null ||
                zk_mvk_store.ZkActiveMvk.currentVaultId() != activeVaultId
            : !_VaultCrypto.hasKeyFor(
                vaultId: activeVaultId, vaultName: vaultName))) {
      app.handleApiException(const InvalidVaultUnlockException());
      return;
    }

    final safeService =
        service.trim().isEmpty ? 'this saved item' : service.trim();
    final isLogin = itemType == 'login' || itemType == 'credential';
    final visibleBubble = isLogin
        ? 'Delete $safeService login from my vault'
        : (service.trim().isEmpty
            ? 'Delete this saved item from my vault'
            : 'Delete $safeService from my vault');

    // Ciphertext vault items are intentionally opaque to the backend, so the
    // dashboard must keep confirmation client-side and execute the confirmed
    // delete through the authenticated ciphertext endpoint. The previous
    // chat sentinel could only delete legacy server-readable rows and falsely
    // reported that a visible ZK login was already gone.
    if (app.unlocked) {
      final question = isLogin
          ? 'Are you sure you want to delete $safeService login from your vault?'
          : 'Are you sure you want to delete $safeService from your vault?';
      setState(() {
        selectedSection = _DashboardSection.chat;
        _pendingClientSecureItemDeleteService = safeService;
        _pendingClientSecureItemDeleteType = itemType;
        _pendingClientSecureItemDeleteId = itemId;
        _pendingClientSecureItemDeleteToken = token;
        msgs.add(_Msg('user', visibleBubble));
        msgs.add(_Msg('assistant', question));
      });
      _scrollToBottom();
      return;
    }

    final sentinel = '__delete_item:$itemType:$safeService';

    setState(() {
      selectedSection = _DashboardSection.chat;
      sending = true;
      thinking = true;
      msgs.add(_Msg('user', visibleBubble));
    });
    _scrollToBottom();

    final client = VaultAIClient(baseUrl: backendBaseUrl);
    try {
      // Snapshot the crypto context ONCE; use it for both encrypt
      // and declared metadata. See _send() for the incident-context
      // rationale — the delete-sentinel path was subject to the
      // exact same race.
      final ctxSnapshot = VaultCryptoRegistry.current;
      if (ctxSnapshot == null ||
          ctxSnapshot.vaultId != activeVaultId ||
          ctxSnapshot.vaultName != vaultName) {
        vlog('delete_sentinel.no_context', {
          'has_ctx': ctxSnapshot != null,
        });
        setState(() {
          sending = false;
          thinking = false;
          if (msgs.isNotEmpty && msgs.last.role == 'user') {
            msgs.removeLast();
          }
        });
        rootScaffoldMessengerKey.currentState?.showSnackBar(
          const SnackBar(
            content: Text(
              'Vault crypto state is out of sync. Please tap Delete '
              'again.',
            ),
          ),
        );
        return;
      }
      final pin = ctxSnapshot.pin;
      final encryptedMessage = await encryptWithContext(
        plaintext: sentinel,
        context: ctxSnapshot,
      );
      int? assistantIndex;
      String buffer = '';
      bool memoryProposalFinalized = false;
      bool memoryProposalFinalizeFailed = false;

      final stream = client.chatStream(
        encryptedMessage: encryptedMessage,
        vaultName: vaultName,
        pin: pin,
        authToken: token,
        uploadedFileIds: const <String>[],
        appLocale: context.read<AppState>().chatReplyLanguageCode,
        kdfSaltUsed: ctxSnapshot.saltBase64,
        kdfIterationsUsed: ctxSnapshot.iterations,
      );

      try {
        await for (final encryptedChunk in stream) {
          try {
            final decryptedChunk = await _VaultCrypto.decrypt(encryptedChunk);
            if (!mounted) return;
            buffer += decryptedChunk;
            if (memoryProposalFinalizeFailed) {
              buffer = 'I could not confirm that memory was saved. '
                  'Check Memory before retrying.';
            }

            // ZK memory-proposal sentinel: strip it BEFORE any
            // downstream parse/render and fire the ciphertext-first
            // finalize exactly once. See _send() for the full policy.
            final _stripped = extractAndStripMemoryProposal(
              buffer: buffer,
              alreadyFinalized: memoryProposalFinalized,
            );
            buffer = _stripped.strippedBuffer;
            if (_stripped.jsonPayload != null && !memoryProposalFinalized) {
              memoryProposalFinalized = true;
              final saved = await _finalizeMemoryProposalBestEffort(
                jsonPayload: _stripped.jsonPayload!,
                authToken: token,
              );
              if (!saved) {
                memoryProposalFinalizeFailed = true;
                buffer = 'I could not confirm that memory was saved. '
                    'Check Memory before retrying.';
              }
            }

            // dart format off
            final structuredNow = _tryParseAssistantStructuredMessage(buffer);
            final _Msg replacement = structuredNow ?? _Msg('assistant', buffer);
            // dart format on
            setState(() {
              if (assistantIndex == null) {
                msgs.add(replacement);
                assistantIndex = msgs.length - 1;
                thinking = false;
              } else {
                msgs[assistantIndex!] = replacement;
              }
            });
            _scrollToBottom();
          } catch (e) {
            if (app.handleApiException(e)) return;
            if (!mounted) return;
            setState(() {
              thinking = false;
              if (assistantIndex == null) {
                msgs.add(_Msg('assistant', 'Decrypt error: $e'));
                assistantIndex = msgs.length - 1;
              } else {
                msgs[assistantIndex!] = _Msg('assistant', 'Decrypt error: $e');
              }
            });
          }
        }
      } catch (err) {
        // 2026-07-22 crypto-context mismatch (server 400) — same
        // policy as _send: preserve session, snackbar, no navigate.
        if (err is CryptoContextMismatchException) {
          if (!mounted) return;
          setState(() {
            thinking = false;
            sending = false;
            if (msgs.isNotEmpty && msgs.last.role == 'user') {
              msgs.removeLast();
            }
          });
          rootScaffoldMessengerKey.currentState?.clearSnackBars();
          rootScaffoldMessengerKey.currentState?.showSnackBar(
            SnackBar(content: Text(err.message)),
          );
          return;
        }
        // 2026-07-21 KDF-generation-stale: identical policy to _send.
        // Re-derive from response salt/iter, drop the just-added
        // user bubble, show snackbar, do NOT force PIN, do NOT
        // auto-retry. The user tapped "Delete X"; if the underlying
        // request 409'd they just tap the delete-confirmation button
        // again.
        if (err is KdfGenerationStaleException) {
          bool rederived = false;
          final freshSalt = err.currentPinSalt;
          final freshIter = err.currentKdfIterations;
          if (freshSalt != null &&
              freshSalt.isNotEmpty &&
              freshIter != null &&
              freshIter > 0) {
            rederived = await app.applyFreshKdfMetadata(
              pinSaltBase64: freshSalt,
              iterations: freshIter,
            );
          }
          if (!mounted) return;
          setState(() {
            thinking = false;
            sending = false;
            if (msgs.isNotEmpty && msgs.last.role == 'user') {
              msgs.removeLast();
            }
          });
          rootScaffoldMessengerKey.currentState?.clearSnackBars();
          if (rederived) {
            rootScaffoldMessengerKey.currentState?.showSnackBar(
              SnackBar(content: Text(err.message)),
            );
          } else {
            rootScaffoldMessengerKey.currentState?.showSnackBar(
              const SnackBar(
                content: Text(
                  'The vault was updated. Please enter your PIN '
                  'again to continue.',
                ),
              ),
            );
            rootNavigatorKey.currentState?.pushNamedAndRemoveUntil(
              '/pin',
              (_) => false,
            );
          }
          return;
        }
        // Route InvalidVaultUnlockException / VaultLockedException /
        // SessionTerminatedException / DeviceNotTrustedException
        // through the AppState handler so the vault re-locks, the
        // key cache is cleared, and the user lands on the correct
        // recovery screen. Without this, the SSE stream's outer
        // catch would paint the raw exception ("Error:
        // InvalidVaultUnlockException(message: ...)") straight into
        // the assistant bubble AND leave app.unlocked=true — the
        // 2026-07-20 dashboard-says-unlocked/chat-says-expired
        // desync symptom.
        if (app.handleApiException(err)) return;
        if (!mounted) return;
        setState(() {
          thinking = false;
          if (assistantIndex == null) {
            msgs.add(_Msg('assistant', 'Error: $err'));
            assistantIndex = msgs.length - 1;
          } else {
            msgs[assistantIndex!] = _Msg('assistant', 'Error: $err');
          }
        });
      }

      if (assistantIndex != null && buffer.isNotEmpty) {
        final structured = _tryParseAssistantStructuredMessage(buffer);
        if (structured != null && mounted) {
          setState(() => msgs[assistantIndex!] = structured);
        }
      }
      if (mounted && thinking) setState(() => thinking = false);
      await app.refreshVaultStats();
      await _reloadVaultLoginsAfterMutation();
    } catch (e) {
      if (app.handleApiException(e)) return;
      if (!mounted) return;
      setState(() {
        thinking = false;
        msgs.add(_Msg('assistant', 'Could not start delete: $e'));
      });
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Future<bool> _tryResolveClientSecureItemDelete(String text) async {
    final service = _pendingClientSecureItemDeleteService;
    final itemType = _pendingClientSecureItemDeleteType;
    final itemId = _pendingClientSecureItemDeleteId;
    final requestToken = _pendingClientSecureItemDeleteToken;
    if (service == null || itemType == null) return false;

    final isConfirm = isClientSecureItemDeleteConfirmationPhrase(text);
    final isCancel = isClientSecureItemDeleteCancellationPhrase(text);
    if (!isConfirm && !isCancel) return false;

    input.clear();
    if (isCancel) {
      if (!mounted) return true;
      setState(() {
        _pendingClientSecureItemDeleteService = null;
        _pendingClientSecureItemDeleteType = null;
        _pendingClientSecureItemDeleteId = null;
        _pendingClientSecureItemDeleteToken = null;
        msgs.add(_Msg('user', text));
        msgs.add(_Msg('assistant', "Okay — I won't delete it."));
      });
      _scrollToBottom();
      return true;
    }

    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultName = app.vaultName;
    if (token == null || vaultName == null || !app.unlocked ||
        requestToken != token) {
      _appendAssistantMessage('Session expired. Please sign in again.');
      return true;
    }

    setState(() {
      sending = true;
      thinking = true;
      msgs.add(_Msg('user', text));
      input.clear();
    });
    _scrollToBottom();

    try {
      final privateZk = _privateZkSavedItemSession(app);
      final keylessDelete = kEnableKeylessLegacySavedItemDelete &&
          app.vaultHandle?.isNotEmpty == true &&
          zk_mvk_store.ZkActiveMvk.current() != null;
      final pin = privateZk || keylessDelete
          ? null : await _VaultCrypto.currentPinOrThrow();
      if (!mounted || app.sessionToken != token || !app.unlocked) return true;
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      if (keylessDelete) {
        if (itemId == null) {
          throw StateError('Saved-item identity is unavailable');
        }
        await _deleteSelectedZkSavedItem(
          app, itemId: itemId, itemType: itemType, service: service,
        );
      } else if (privateZk) {
        await client.deleteZkVaultSecureItemOnly(
          authToken: token,
          service: service,
          itemType: itemType,
          itemId: itemId,
        );
      } else {
        await client.deleteVaultSecureItem(
          vaultName: vaultName,
          service: service,
          itemId: itemId,
          itemType: itemType,
          pin: pin!,
          authToken: token,
        );
      }
      if (!mounted || app.sessionToken != token || !app.unlocked) return true;
      final isLogin = itemType == 'login' || itemType == 'credential';
      setState(() {
        _pendingClientSecureItemDeleteService = null;
        _pendingClientSecureItemDeleteType = null;
        _pendingClientSecureItemDeleteId = null;
        _pendingClientSecureItemDeleteToken = null;
        thinking = false;
        msgs.add(_Msg(
          'assistant',
          isLogin
              ? 'Deleted $service login from your vault.'
              : 'Deleted $service from your vault.',
        ));
      });
      await _reloadVaultLoginsAfterMutation();
      await app.refreshVaultStats();
    } catch (e) {
      if (app.handleApiException(e)) return true;
      if (!mounted) return true;
      setState(() {
        thinking = false;
        msgs.add(_Msg(
          'assistant',
          'Could not delete that saved item. Please try again.',
        ));
      });
    } finally {
      if (mounted) setState(() => sending = false);
    }
    return true;
  }

  final input = TextEditingController();
  final List<_Msg> msgs = <_Msg>[];
  final List<_Attachment> attachments = [];
  zk_chat_flow.ZkPrivateChatFlow? _zkPrivateChatFlow;
  String? _zkPrivateChatToken;
  String? _zkPrivateChatVaultId;
  SecretKey? _zkPrivateChatMvk;
  zk_general_bridge.ZkGeneralChatBridge? _zkGeneralChatBridge;
  String? _zkGeneralChatBridgeToken;
  String? _zkGeneralChatBridgeVaultId;
  SecretKey? _zkGeneralChatBridgeMvk;
  int? _zkGeneralChatBridgeEpoch;
  int? _zkGeneralChatBridgeForegroundEpoch;
  int? _zkGeneralChatBridgeTerminationGeneration;
  bool _filePickerInFlight = false;
  final ScrollController _scrollController = ScrollController();
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  bool sending = false;
  // Claimed synchronously at the very start of a composer dispatch. The
  // existing `sending` flag is intentionally set later, after local command
  // routing. That left a window where repeated iOS tap/submit events could
  // run the same lookup several times. This gate covers that entire window.
  bool _sendDispatchInFlight = false;
  bool thinking = false;
  final Set<String> _generatedLoginDraftActionsInFlight = <String>{};
  final Set<String> _resolvedGeneratedLoginDrafts = <String>{};
  final Set<String> _providerEvidenceApprovalsInFlight = <String>{};
  String? _pendingClientSecureItemDeleteService;
  String? _pendingClientSecureItemDeleteType;
  String? _pendingClientSecureItemDeleteId;
  String? _pendingClientSecureItemDeleteToken;
  bool loadingFiles = false;
  bool _fileListRefreshRequired = false;
  bool loadingLogins = false;
  Future<void>? _vaultLoginsLoadFuture;
  String? _vaultLoginsLoadToken;
  String? _vaultLoginsLoadVault;

  bool hasLoadedSecureItems = false;
  String? secureItemsError;

  final stt.SpeechToText _speech = stt.SpeechToText();
  bool _speechAvailable = false;
  bool _isListening = false;
  String _preMicText = '';

  final AudioRecorder _audioRecorder = AudioRecorder();
  bool _isRecording = false;
  String? _audioRecordingName;

  final VideoRecorder _videoRecorder = VideoRecorder();
  bool _isVideoRecording = false;
  String? _videoPreviewViewType;

  late final NativeMediaCaptureService _nativeMediaCapture;
  late final RecordingStorage _recordingStorage;

  late final UploadQueueController _uploadQueue;
  bool _privateLegacyStageBusy = false;

  _UploadContext? _currentUploadContext;

  late final FolderPickerService _folderPicker;

  bool Function()? _uploadKeepAliveProbe;
  bool Function()? _storeInterruptionProbe;
  void Function()? _uploadShutdownHook;
  bool _wasUploadQueueBusy = false;

  List<_VaultStoredFile> vaultFiles = [];

  String? activeDeepScanJobId;
  bool _privateCredentialScanInFlight = false;
  String? activeDeepScanIntent;
  String? activeDeepScanQuery;
  String? activeDeepScanStatus;
  GlobalKey? activeDeepScanCardKey;

  bool isDeepScanActive({
    required String intent,
    required String normalizedQuery,
  }) {
    if (activeDeepScanJobId == null) return false;
    if (activeDeepScanStatus != 'scanning') return false;
    if (activeDeepScanIntent != intent) return false;
    if (activeDeepScanQuery != normalizedQuery) return false;
    return true;
  }

  String normalizeDeepScanQuery(String? query) {
    if (query == null || query.isEmpty) return '';
    return query.toLowerCase().trim().split(RegExp(r'\s+')).join(' ');
  }

  String _currentFolderPath = '';
  FolderTreeData? _folderTreeData;
  String _folderSearchQuery = '';
  List<VaultLoginItem> vaultLogins = [];
  _VaultLocalDeleteTarget? _pendingLocalDelete;
  final Set<String> _fileDeletesInFlight = <String>{};
  final Set<String> _fileRenamesInFlight = <String>{};
  final Set<String> _fileAnalysisChoicesInFlight = <String>{};
  bool _fileRenameDialogOpen = false;
  int _savedFileLabelMutationGeneration = 0;

  _DashboardSection selectedSection = _DashboardSection.chat;
  int _memoryRefreshGeneration = 0;
  final CryptoWalletMainnetSendApprovalSession _chatMainnetSendApprovalSession =
      CryptoWalletMainnetSendApprovalSession();

  List<Map<String, dynamic>> beneficiaries = [];
  List<Map<String, dynamic>> inheritances = [];
  final Set<int> _upgradingPendingBeneficiaryIds = <int>{};
  bool loadingBeneficiaries = false;
  bool loadingInheritances = false;
  bool _inheritanceLoadedOnce = false;

  // Monotonic generation counter for _loadBeneficiaries. 2026-07-22:
  // ``_loadBeneficiaries`` is called from ~10 UI sites (dialog
  // dismissals, refresh buttons, post-mutation reloads). On iOS
  // Safari an in-flight fetch that is superseded by a newer call —
  // or by a page teardown — surfaces as ``ClientException: Load
  // failed`` from package:http. That aborted request is unrelated
  // to the newer 200 the backend records; showing it as a toast
  // misleads the operator. We record the generation at entry and
  // only apply results / show errors when it still matches, so a
  // stale invocation is silently discarded.
  int _loadBeneficiariesGen = 0;

  Future<void> _loadBeneficiaries() async {
    final myGen = ++_loadBeneficiariesGen;
    final app = context.read<AppState>();
    final token = app.sessionToken;
    if (token == null || app.vaultName == null) return;

    setState(() => loadingBeneficiaries = true);
    // Per-invocation correlation id sent on the wire so an
    // operator can align nginx access-log entries with the
    // client-diagnostic log line. Never used for auth. Bounded
    // by the api_client to 64 chars.
    final clientRequestId =
        'lm-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-'
        '${myGen.toRadixString(36)}';
    try {
      final credential = await _beneficiaryCredential(context, app, token);
      if (credential == null || !mounted || myGen != _loadBeneficiariesGen) {
        return;
      }
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final result = await client.listBeneficiaries(
        vaultName: app.vaultName!,
        pin: credential.pin,
        zkProofToken: credential.zkProofToken,
        authToken: token,
        clientRequestId: clientRequestId,
      );
      // Discard results from a superseded invocation. A newer
      // _loadBeneficiaries has already started; its result is
      // what should populate the panel.
      if (!mounted || myGen != _loadBeneficiariesGen) return;
      final raw = result['beneficiaries'];
      final resolved = raw is List
          ? await Future.wait(raw
              .whereType<Map>()
              .map((m) => resolveOwnerBeneficiaryLabelForDisplay(
                    Map<String, dynamic>.from(m),
                  )))
          : <Map<String, dynamic>>[];
      if (!mounted || myGen != _loadBeneficiariesGen) return;
      setState(() {
        beneficiaries = resolved;
      });
    } catch (e) {
      // Skip stale errors — a newer invocation is in flight or
      // already resolved.
      if (myGen != _loadBeneficiariesGen) {
        vlog('inheritance.list_mine.stale', {
          'gen': myGen,
          'current_gen': _loadBeneficiariesGen,
          'exception_type': e.runtimeType.toString(),
        });
        // Fire-and-forget diagnostic (safe fields only).
        unawaited(VaultAIClient(baseUrl: backendBaseUrl)
            .postInheritanceClientDiagnostic(
          authToken: token,
          body: {
            'area': 'beneficiary_list',
            'reference_code': 'INH-LIST-MINE-STALE',
            'client_request_id': clientRequestId,
            'exception_type': e.runtimeType.toString(),
            'category': 'stale',
          },
        ));
        return;
      }
      if (app.handleApiException(e)) return;
      // Distinguish network-level aborts (iOS Safari "Load
      // failed" ClientException, browser cancellations) from
      // real backend errors. A network abort is informational
      // — a subsequent refresh will populate the panel — and
      // must not toast the user with a scary "ClientException"
      // string. Real errors (auth, backend-side exceptions
      // that surfaced with a body) still toast.
      if (_looksLikeNetworkAbort(e)) {
        vlog('inheritance.list_mine.network_abort', {
          'exception_type': e.runtimeType.toString(),
          'client_request_id': clientRequestId,
        });
        unawaited(VaultAIClient(baseUrl: backendBaseUrl)
            .postInheritanceClientDiagnostic(
          authToken: token,
          body: {
            'area': 'beneficiary_list',
            'reference_code': 'INH-LIST-MINE-ABORT',
            'client_request_id': clientRequestId,
            'exception_type': e.runtimeType.toString(),
            'category': 'network_abort',
          },
        ));
        return;
      }
      _showSnack('Could not load beneficiaries: $e');
    } finally {
      // Only clear the loading spinner if we're still the latest
      // invocation. Otherwise the newer invocation is in charge
      // of the spinner state.
      if (mounted && myGen == _loadBeneficiariesGen) {
        setState(() => loadingBeneficiaries = false);
      }
    }
  }

  // Recognises the browser fetch-level failures that
  // ``package:http`` surfaces as `ClientException`. On iOS Safari
  // these carry the message "Load failed"; other browsers use
  // "Failed to fetch" / "aborted" / "cancelled". None of these
  // are backend errors — the request either was aborted client-
  // side (page navigation, superseded refresh, `AbortController`)
  // or failed at the network layer before a status code was
  // returned. Treat as informational: log via the diagnostic
  // endpoint and let the next refresh populate the panel.
  bool _looksLikeNetworkAbort(Object e) {
    final s = e.toString().toLowerCase();
    return s.contains('clientexception') ||
        s.contains('load failed') ||
        s.contains('failed to fetch') ||
        s.contains('aborted') ||
        s.contains('cancelled') ||
        s.contains('canceled') ||
        s.contains('network is offline') ||
        s.contains('network request failed');
  }

  Future<void> _loadInheritances() async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    if (token == null || app.vaultName == null) return;

    setState(() => loadingInheritances = true);
    try {
      final credential = await _beneficiaryCredential(context, app, token);
      if (credential == null || !mounted) return;
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final result = await client.listInheritances(
        vaultName: app.vaultName!,
        pin: credential.pin,
        zkProofToken: credential.zkProofToken,
        authToken: token,
      );
      final raw = result['inheritances'];
      if (!mounted) return;
      setState(() {
        inheritances = raw is List
            ? raw
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList()
            : <Map<String, dynamic>>[];
      });
    } catch (e) {
      if (app.handleApiException(e)) return;
      _showSnack('Could not load inheritances: $e');
    } finally {
      if (mounted) setState(() => loadingInheritances = false);
    }
  }

  Future<void> _upgradePendingBeneficiary(
      int oldLinkId, String? existingLabel) async {
    if (!kEnableZkPendingBeneficiaryUpgrade ||
        _upgradingPendingBeneficiaryIds.contains(oldLinkId)) return;
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultId = app.vaultId;
    final mvk = zk_mvk_store.ZkActiveMvk.current();
    if (token == null || vaultId == null || mvk == null ||
        zk_mvk_store.ZkActiveMvk.currentVaultId() != vaultId ||
        app.vaultHandle?.isNotEmpty != true) {
      _showSnack('Unlock your private vault to upgrade this invitation.');
      return;
    }
    final labelCtrl = TextEditingController(text: existingLabel ?? '');
    final formKey = GlobalKey<FormState>();
    String? chosenLabel;
    try {
      chosenLabel = await showDialog<String>(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          backgroundColor: VaultColors.surfaceElevated,
          title: const Text('Upgrade invitation'),
          content: Form(
            key: formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Choose a name for the replacement invitation. '
                    'The existing invitation stays saved until the new one '
                    'is checked.'),
                const SizedBox(height: 12),
                TextFormField(
                  key: const Key('pending_beneficiary_upgrade_label'),
                  controller: labelCtrl,
                  maxLength: 60,
                  autocorrect: false,
                  enableSuggestions: false,
                  autofillHints: const <String>[],
                  decoration: const InputDecoration(labelText: 'Name'),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Enter a name for this invitation.'
                      : null,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogCtx),
                child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                if (formKey.currentState?.validate() == true) {
                  Navigator.pop(dialogCtx, labelCtrl.text.trim());
                }
              },
              child: const Text('Upgrade'),
            ),
          ],
        ),
      );
    } finally {
      labelCtrl.dispose();
    }
    if (chosenLabel == null || !mounted) return;
    bool current() => mounted && app.unlocked &&
        app.sessionToken == token && app.vaultId == vaultId &&
        identical(zk_mvk_store.ZkActiveMvk.current(), mvk) &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId;
    setState(() => _upgradingPendingBeneficiaryIds.add(oldLinkId));
    try {
      final upgraded = await PendingBeneficiaryUpgradeClient(
        post: (path, body) => _zkHttpPost(path, body, bearerToken: token),
        get: (path) => _zkHttpGet(path, bearerToken: token),
        encryptLabel: encryptZkBeneficiaryLabelCiphertext,
        proofProvider: () async {
          if (!current()) throw StateError('Vault access changed');
          final entered = await _promptForActionPin(
              context, 'Verify invitation upgrade');
          if (entered == null) throw const _ZkActionPromptCancelled();
          return _zkActionProof(app, token, entered);
        },
        accessIsCurrent: current,
      ).replaceUnpaired(oldLinkId: oldLinkId,
          ownerVisibleLabel: chosenLabel);
      if (!current()) return;
      setState(() {
        beneficiaries = beneficiaries
            .where((row) => (row['id'] as num?)?.toInt() != oldLinkId)
            .toList();
      });
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogCtx) => AlertDialog(
          backgroundColor: VaultColors.surfaceElevated,
          title: const Text('Private pairing code'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Share this code with your beneficiary. It works '
                  'once and expires in 60 minutes.'),
              const SizedBox(height: 12),
              SelectableText(upgraded.pairingCode),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Clipboard.setData(
                  ClipboardData(text: upgraded.pairingCode)),
              child: const Text('Copy code'),
            ),
            FilledButton(onPressed: () => Navigator.pop(dialogCtx),
                child: const Text('Done')),
          ],
        ),
      );
    } on _ZkActionPromptCancelled {
      // The original invitation remains while an owner action is cancelled.
    } catch (_) {
      if (mounted) _showSnack('Could not confirm the invitation upgrade. '
          'Refresh the list before retrying.');
    } finally {
      if (mounted) {
        setState(() => _upgradingPendingBeneficiaryIds.remove(oldLinkId));
      }
    }
  }

  Future<void> _prepareLinkedOldPrivateAccess({
    required int linkId,
    required String beneficiaryLabel,
  }) async {
    if (!kEnableLinkedOldInheritancePrepare) return;
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultId = app.vaultId;
    final mvk = zk_mvk_store.ZkActiveMvk.current();
    if (token == null || vaultId == null || mvk == null ||
        !_privateBeneficiarySession(app, token) ||
        zk_mvk_store.ZkActiveMvk.currentVaultId() != vaultId) {
      _showSnack('Unlock your private vault before preparing access.');
      return;
    }
    final fingerprintCtrl = TextEditingController();
    String? fingerprint;
    try {
      fingerprint = await showDialog<String>(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          backgroundColor: VaultColors.surfaceElevated,
          title: Text('Prepare private access for $beneficiaryLabel'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Ask the beneficiary for the key fingerprint shown '
                  'in their vault and confirm every character through a '
                  'separate channel. The older inheritance link stays saved.'),
              const SizedBox(height: 12),
              TextField(
                key: Key('inheritance_linked_fingerprint_$linkId'),
                controller: fingerprintCtrl,
                autocorrect: false,
                enableSuggestions: false,
                autofillHints: const <String>[],
                decoration: const InputDecoration(
                    labelText: 'Beneficiary key fingerprint'),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogCtx),
                child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(
                dialogCtx, fingerprintCtrl.text.trim()),
                child: const Text('Prepare private copy')),
          ],
        ),
      );
    } finally {
      fingerprintCtrl.clear();
      fingerprintCtrl.dispose();
    }
    if (fingerprint == null || !mounted) return;
    if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(
        fingerprint.replaceAll(RegExp(r'[\s-]'), ''))) {
      _showSnack('Enter the full beneficiary key fingerprint.');
      return;
    }
    final epoch = app._sessionEpoch;
    bool current() => mounted && app.unlocked && app._sessionForeground &&
        !app.sessionVerificationBlocked &&
        app._isCurrentSession(token, epoch) && app.vaultId == vaultId &&
        identical(zk_mvk_store.ZkActiveMvk.current(), mvk) &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId;
    if (!current()) return;
    final client = VaultAIClient(baseUrl: backendBaseUrl);
    try {
      final firstPin = await _promptForActionPin(
          context, 'Verify private inheritance preparation');
      if (firstPin == null || !current()) return;
      final stageProof = rejectPinShapedZkProof(
          await _zkActionProof(app, token, firstPin));
      if (!current()) throw StateError('Owner vault access changed');
      final meta = await client.getVaultMeta(
          vaultName: app.vaultName ?? '', authToken: token);
      if (!current() || meta['vault_id'] != vaultId ||
          meta['pin_salt'] is! String ||
          meta['kdf_iterations'] is! int ||
          (meta['kdf_iterations'] as int) < 100000 ||
          (meta['kdf_iterations'] as int) > 2000000) {
        throw StateError('Owner legacy key metadata changed');
      }
      final ownerLegacyKey = await _deriveVaultPbkdf2Key(
        pin: firstPin,
        pinSaltBase64: meta['pin_salt'] as String,
        iterations: meta['kdf_iterations'] as int,
      );
      if (!current()) throw StateError('Owner vault access changed');
      final previousRevision = await client.linkedOldInheritanceStageRevision(
        authToken: token,
        linkId: linkId,
        accessGuard: () {
          if (!current()) throw StateError('Owner vault access changed');
        },
      );
      if (!current()) throw StateError('Owner vault access changed');
      final staged = await client.stageLinkedOldInheritanceV2(
        authToken: token,
        linkId: linkId,
        ownerVaultId: vaultId,
        ownerMvk: mvk,
        ownerLegacyKey: ownerLegacyKey,
        confirmedBeneficiaryFingerprint: fingerprint,
        zkProofToken: stageProof,
        expectedStageRevision: previousRevision,
        responseIsCurrent: current,
      );
      if (!current()) return;
      final secondPin = await _promptForActionPin(
          context, 'Verify private inheritance readback');
      if (secondPin == null || !current()) {
        _showSnack('Private copy saved. Finish verification later.');
        return;
      }
      final verifierProof = rejectPinShapedZkProof(
          await _zkActionProof(app, token, secondPin));
      if (!current()) throw StateError('Owner vault access changed');
      await client.registerLinkedOldInheritanceReadbackVerifier(
        authToken: token,
        staged: staged,
        ownerVaultId: vaultId,
        ownerMvk: mvk,
        zkProofToken: verifierProof,
        responseIsCurrent: current,
      );
      if (!current()) return;
      _showSnack('Private inheritance copy prepared.');
      await _loadBeneficiaries();
    } catch (e) {
      if (app.handleApiException(e)) return;
      if (mounted) _showSnack('Private inheritance preparation paused.');
    }
  }

  Future<void> _showAddBeneficiaryDialog() async {
    final labelCtrl = TextEditingController();
    final formKey = GlobalKey<FormState>();
    String? pairingCode;
    String? createErr;
    bool creating = false;

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            return AlertDialog(
              backgroundColor: VaultColors.surfaceElevated,
              title: Text(
                pairingCode == null
                    ? AppLocalizations.of(dialogCtx).inheritanceAddBeneficiary
                    : 'Pairing code',
              ),
              content: pairingCode == null
                  ? Form(
                      key: formKey,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text(
                            'Give this beneficiary a label only you will see, '
                            'like "Son - John". You\'ll get a one-time code to '
                            'share with them out-of-band.',
                            style: TextStyle(
                                color: VaultColors.textSecondary, fontSize: 13),
                          ),
                          const SizedBox(height: 12),
                          TextFormField(
                            controller: labelCtrl,
                            maxLength: 60,
                            decoration: const InputDecoration(
                              counterText: '',
                              hintText: 'Label (e.g. Son - John)',
                            ),
                            validator: (v) => (v == null || v.trim().isEmpty)
                                ? 'Required'
                                : null,
                          ),
                          if (createErr != null) ...[
                            const SizedBox(height: 10),
                            Text(createErr!,
                                style:
                                    const TextStyle(color: Colors.redAccent)),
                          ],
                        ],
                      ),
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'Share this code with your beneficiary out-of-band '
                          '(Signal, in person, paper). It works once and '
                          'expires in 60 minutes.',
                          style:
                              TextStyle(color: VaultColors.textSecondary, fontSize: 13),
                        ),
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              vertical: 14, horizontal: 12),
                          decoration: BoxDecoration(
                            color:
                                VaultColors.accent.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: SelectableText(
                            pairingCode!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 2,
                              color: VaultColors.accent,
                            ),
                          ),
                        ),
                      ],
                    ),
              actions: pairingCode == null
                  ? [
                      TextButton(
                        onPressed:
                            creating ? null : () => Navigator.pop(dialogCtx),
                        child: Text(AppLocalizations.of(context).commonCancel),
                      ),
                      FilledButton.icon(
                        onPressed: creating
                            ? null
                            : () async {
                                if (formKey.currentState?.validate() != true)
                                  return;
                                final app = context.read<AppState>();
                                final token = app.sessionToken;
                                if (token == null || app.vaultName == null) {
                                  setLocal(
                                      () => createErr = 'Session expired.');
                                  return;
                                }
                                setLocal(() {
                                  creating = true;
                                  createErr = null;
                                });
                                try {
                                  final client =
                                      VaultAIClient(baseUrl: backendBaseUrl);
                                  final labelText = labelCtrl.text.trim();
                                  late final Map<String, dynamic> result;
                                  _requireAvailableBeneficiaryOffer(app, token);
                                  if (_privateBeneficiarySession(app, token)) {
                                    if (!kEnableZkBeneficiaryV2Pairing) {
                                      throw StateError('Beneficiary pairing is not available in this build.');
                                    }
                                    final entered = await _promptForActionPin(
                                      context, 'Verify beneficiary pairing',
                                    );
                                    if (entered == null) {
                                      setLocal(() => creating = false);
                                      return;
                                    }
                                    final proof = await _zkActionProof(app, token, entered);
                                    final labelCiphertext =
                                        await encryptZkBeneficiaryLabelCiphertext(labelText);
                                    if (app.sessionToken != token) {
                                      throw StateError('Vault access changed.');
                                    }
                                    result = await client.createZkBeneficiary(
                                      passerLabelCiphertext: labelCiphertext,
                                      zkProofToken: proof,
                                      authToken: token,
                                    );
                                  } else {
                                    requireLegacyBeneficiaryPinActionAllowed(
                                        vaultHandle: app.vaultHandle);
                                    final pin =
                                        await _VaultCrypto.currentPinOrThrow();
                                    result = await client.createBeneficiary(
                                      vaultName: app.vaultName!,
                                      pin: pin,
                                      label: labelText,
                                      authToken: token,
                                    );
                                  }
                                  // ZK client-finalize: for ZK vaults,
                                  // /beneficiary/create wrote
                                  // passer_label = NULL. Encrypt the
                                  // label locally under metadataKey
                                  // and POST the ciphertext to
                                  // /vault/ciphertext/beneficiary-links
                                  // BEFORE surfacing the pairing code.
                                  // If the finalize fails, do NOT
                                  // silently claim success — refuse
                                  // to hand out the pairing code with
                                  // an unlabelled row (the beneficiary
                                  // list would be unreadable). Show
                                  // the error and let the user retry.
                                  if (!_privateBeneficiarySession(app, token) &&
                                      zk_mvk_store.ZkActiveMvk.current() != null) {
                                    final linkId =
                                        (result['link_id'] as num?)?.toInt();
                                    if (linkId == null) {
                                      setLocal(() {
                                        createErr = 'Could not finalize the '
                                            'label: missing link_id in '
                                            'the create response.';
                                        creating = false;
                                      });
                                      return;
                                    }
                                    final ok =
                                        await tryZkFinalizeBeneficiaryLabelCiphertext(
                                      baseUrl: backendBaseUrl,
                                      authToken: token,
                                      linkId: linkId,
                                      label: labelText,
                                    );
                                    if (!ok) {
                                      // Full detail is captured by
                                      // the network log inside
                                      // tryZkFinalizeBeneficiaryLabelCiphertext;
                                      // surface only a safe reference
                                      // to the user so we never leak
                                      // an SQL trace or an internal
                                      // field name.
                                      setLocal(() {
                                        createErr = 'Could not generate the '
                                            'pairing code. Please try '
                                            'again.\nReference: '
                                            'INH-PAIR-004';
                                        creating = false;
                                      });
                                      return;
                                    }
                                  }
                                  // dart format off
                                  setLocal(() {
                                    pairingCode =
                                        result['pairing_code']?.toString();
                                    creating = false;
                                  });
                                  // dart format on
                                  await _loadBeneficiaries();
                                } catch (e) {
                                  if (app.handleApiException(e)) return;
                                  // Log the raw exception for support;
                                  // show the safe reference to the
                                  // user so no stack / SQL text leaks.
                                  vlog('inheritance.pair.create.failed', {
                                    'error': e.toString(),
                                  });
                                  setLocal(() {
                                    createErr = 'Could not generate the '
                                        'pairing code. Please try '
                                        'again.\nReference: '
                                        'INH-PAIR-001';
                                    creating = false;
                                  });
                                }
                              },
                        icon: creating
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.qr_code_2),
                        label: Text(creating ? 'Generating…' : 'Generate code'),
                      ),
                    ]
                  : [
                      FilledButton.icon(
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: pairingCode!));
                          _showSnack('Copied to clipboard');
                        },
                        icon: const Icon(Icons.copy_all_outlined),
                        label: Text(
                          AppLocalizations.of(dialogCtx).commonCopyCode,
                        ),
                      ),
                      OutlinedButton(
                        onPressed: () => Navigator.pop(dialogCtx),
                        child: const Text('Done'),
                      ),
                    ],
            );
          },
        );
      },
    );
  }

  Future<void> _showEnterPairingCodeDialog() async {
    final codeCtrl = TextEditingController();
    String? linkErr;
    String? linkedLabel;
    String? linkedFingerprint;
    bool linking = false;

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            return AlertDialog(
              backgroundColor: VaultColors.surfaceElevated,
              title: Text(
                  linkedLabel == null ? 'Enter inheritance code' : 'Linked!'),
              content: linkedLabel == null
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          kPrivateOnlyUnlockEnabled
                              ? 'Type the pairing code the vault owner gave you. '
                                'They can then prepare private saved-item inheritance.'
                              : 'Type the pairing code your benefactor gave you. '
                                'Once linked, you\'ll be able to request transfer whenever you need to.',
                          style:
                              TextStyle(color: VaultColors.textSecondary, fontSize: 13),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: codeCtrl,
                          autocorrect: false,
                          textCapitalization: TextCapitalization.characters,
                          decoration: const InputDecoration(
                            hintText: 'XXX-XXXX-XXXX',
                          ),
                        ),
                        if (linkErr != null) ...[
                          const SizedBox(height: 10),
                          Text(linkErr!,
                              style: const TextStyle(color: Colors.redAccent)),
                        ],
                      ],
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          linkedFingerprint == null
                              ? 'You are now linked as a beneficiary of "$linkedLabel". '
                                'You can request transfer from the Inheritance page at any time.'
                              : 'You are linked. Give the owner this key fingerprint '
                                'through a separate channel so they can verify it before sharing saved items.',
                          style: const TextStyle(
                              color: Color(0xFFECECEC), fontSize: 13),
                        ),
                        if (linkedFingerprint != null) ...[
                          const SizedBox(height: 12),
                          SelectableText(linkedFingerprint!,
                              key: const Key('inheritance_beneficiary_key_fingerprint')),
                          TextButton.icon(
                            onPressed: () => Clipboard.setData(
                              ClipboardData(text: linkedFingerprint!),
                            ),
                            icon: const Icon(Icons.copy, size: 16),
                            label: const Text('Copy fingerprint'),
                          ),
                        ],
                      ],
                    ),
              actions: linkedLabel == null
                  ? [
                      TextButton(
                        onPressed:
                            linking ? null : () => Navigator.pop(dialogCtx),
                        child: Text(AppLocalizations.of(context).commonCancel),
                      ),
                      FilledButton.icon(
                        onPressed: linking
                            ? null
                            : () async {
                                final code = codeCtrl.text.trim();
                                if (code.isEmpty) {
                                  setLocal(() => linkErr = 'Enter the code.');
                                  return;
                                }
                                final app = context.read<AppState>();
                                final token = app.sessionToken;
                                if (token == null || app.vaultName == null) {
                                  setLocal(() => linkErr = 'Session expired.');
                                  return;
                                }
                                setLocal(() {
                                  linking = true;
                                  linkErr = null;
                                });
                                try {
                                  final client =
                                      VaultAIClient(baseUrl: backendBaseUrl);
                                  late final Map<String, dynamic> result;
                                  _requireAvailableBeneficiaryOffer(app, token);
                                  if (_privateBeneficiarySession(app, token)) {
                                    if (!kEnableZkBeneficiaryV2Pairing) {
                                      throw StateError('Beneficiary pairing is not available in this build.');
                                    }
                                    final beneficiarySk =
                                        zk_sk_store.ZkActiveSkVault.current();
                                    if (beneficiarySk == null ||
                                        zk_sk_store.ZkActiveSkVault.currentVaultId() != app.vaultId) {
                                      throw StateError('Unlock this vault before pairing.');
                                    }
                                    final fingerprint = await inh_mvk
                                        .beneficiaryPrivateKeyFingerprint(beneficiarySk);
                                    final entered = await _promptForActionPin(
                                      context, 'Verify inheritance pairing',
                                    );
                                    if (entered == null) {
                                      setLocal(() => linking = false);
                                      return;
                                    }
                                    final proof = await _zkActionProof(app, token, entered);
                                    if (app.sessionToken != token) {
                                      throw StateError('Vault access changed.');
                                    }
                                    result = await client.linkZkBeneficiary(
                                      pairingCode: code,
                                      zkProofToken: proof,
                                      authToken: token,
                                    );
                                    linkedFingerprint = fingerprint;
                                  } else {
                                    requireLegacyBeneficiaryPinActionAllowed(
                                        vaultHandle: app.vaultHandle);
                                    final pin =
                                        await _VaultCrypto.currentPinOrThrow();
                                    result = await client.linkBeneficiary(
                                      vaultName: app.vaultName!,
                                      pin: pin,
                                      pairingCode: code,
                                      authToken: token,
                                    );
                                  }
                                  setLocal(() {
                                    linkedLabel =
                                        result['passer_label']?.toString() ??
                                            'vault';
                                    linking = false;
                                  });
                                  await _loadInheritances();
                                } catch (e) {
                                  if (app.handleApiException(e)) return;
                                  setLocal(() {
                                    linkErr = e
                                        .toString()
                                        .replaceFirst('Exception: ', '');
                                    linking = false;
                                  });
                                }
                              },
                        icon: linking
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.link),
                        label: Text(linking ? 'Linking…' : 'Link to vault'),
                      ),
                    ]
                  : [
                      FilledButton(
                        onPressed: () => Navigator.pop(dialogCtx),
                        child: const Text('Done'),
                      ),
                    ],
            );
          },
        );
      },
    );
  }

  Future<void> _showBeneficiaryKeyFingerprint() async {
    final app = context.read<AppState>();
    final key = zk_sk_store.ZkActiveSkVault.current();
    if (key == null || app.vaultId == null ||
        zk_sk_store.ZkActiveSkVault.currentVaultId() != app.vaultId) {
      _showSnack('Unlock this vault to view its beneficiary key fingerprint.');
      return;
    }
    final fingerprint = await inh_mvk.beneficiaryPrivateKeyFingerprint(key);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Your beneficiary key fingerprint'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Give this fingerprint to the vault owner through a separate channel. '
                'They must compare every character before preparing saved-item inheritance.'),
            const SizedBox(height: 12),
            SelectableText(fingerprint,
                key: const Key('inheritance_beneficiary_key_fingerprint')),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: () => Clipboard.setData(ClipboardData(text: fingerprint)),
            icon: const Icon(Icons.copy, size: 16),
            label: const Text('Copy fingerprint'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  Future<void> _cancelTransfer(int linkId, String label) async {
    final app = context.read<AppState>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: VaultColors.surfaceElevated,
        title: Text(
          AppLocalizations.of(dialogCtx)
              .inheritanceCancelPendingTransferTitle(label),
        ),
        content: const Text(
          // 2026-07-23: Svaultai does not email — the cancel notify
          // fires via _create_notification (in-app only).
          'The 30-day countdown will be cleared. The beneficiary will '
          'be notified inside Svaultai. They can request again later.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              child: const Text('Keep')),
          FilledButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: Text(
              AppLocalizations.of(dialogCtx).inheritanceCancelTransfer,
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final token = app.sessionToken;
    if (token == null || app.vaultName == null || !mounted) return;

    try {
      final credential = await _beneficiaryCredential(context, app, token);
      if (credential == null || !mounted) return;
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      await client.cancelTransfer(
        linkId: linkId,
        vaultName: app.vaultName!,
        pin: credential.pin,
        zkProofToken: credential.zkProofToken,
        authToken: token,
      );
      _showSnack('Transfer cancelled');
      await _loadBeneficiaries();
    } catch (e) {
      if (app.handleApiException(e)) return;
      _showSnack('Could not cancel transfer: $e');
    }
  }

  Future<void> _claimInheritance(int linkId, String label) async {
    final app = context.read<AppState>();
    final token = app.sessionToken ?? '';
    if (_privateLegacyInheritanceUnavailable(token)) {
      _showSnack('This older inheritance link cannot be claimed with private access.');
      return;
    }
    final inheritedNameCtrl = TextEditingController(text: '$label (inherited)');
    String? err;
    bool claiming = false;

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            return AlertDialog(
              backgroundColor: VaultColors.surfaceElevated,
              title: Text(
                AppLocalizations.of(dialogCtx).inheritanceClaimTitle(label),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'A new vault will be created on your account containing '
                    'all of the inherited data, encrypted under your PIN. '
                    'The original vault is then frozen for 90 days.',
                    style: TextStyle(color: VaultColors.textSecondary, fontSize: 13),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: inheritedNameCtrl,
                    maxLength: 60,
                    decoration: const InputDecoration(
                      counterText: '',
                      hintText: 'Name for the inherited vault',
                    ),
                  ),
                  if (err != null) ...[
                    const SizedBox(height: 10),
                    Text(err!, style: const TextStyle(color: Colors.redAccent)),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: claiming ? null : () => Navigator.pop(dialogCtx),
                  child: Text(AppLocalizations.of(dialogCtx).commonCancel),
                ),
                FilledButton.icon(
                  onPressed: claiming
                      ? null
                      : () async {
                          final newName = inheritedNameCtrl.text.trim();
                          if (newName.isEmpty) {
                            setLocal(
                                () => err = 'Pick a name for the new vault.');
                            return;
                          }
                          final app = context.read<AppState>();
                          final token = app.sessionToken;
                          if (token == null || app.vaultName == null) {
                            setLocal(() => err = 'Session expired.');
                            return;
                          }
                          setLocal(() {
                            claiming = true;
                            err = null;
                          });
                          try {
                            requireLegacyBeneficiaryPinActionAllowed(
                                vaultHandle: app.vaultHandle);
                            final pin = await _VaultCrypto.currentPinOrThrow();
                            final client =
                                VaultAIClient(baseUrl: backendBaseUrl);
                            final result = await client.claimTransfer(
                              linkId: linkId,
                              vaultName: app.vaultName!,
                              pin: pin,
                              inheritedVaultName: newName,
                              authToken: token,
                            );
                            final inheritedName =
                                result['inherited_vault_name']?.toString() ??
                                    newName;
                            if (!context.mounted) return;
                            Navigator.pop(dialogCtx);
                            _showSnack(
                                'Claimed! New vault "$inheritedName" is available in your vault list.');
                            await _loadInheritances();
                            await app.refreshAvailableVaults();
                          } catch (e) {
                            if (app.handleApiException(e)) return;
                            setLocal(() {
                              err =
                                  e.toString().replaceFirst('Exception: ', '');
                              claiming = false;
                            });
                          }
                        },
                  icon: claiming
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.move_to_inbox),
                  label: Text(claiming ? 'Claiming…' : 'Claim'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _requestTransfer(int linkId, String label) async {
    final app = context.read<AppState>();
    if (_privateLegacyInheritanceUnavailable(app.sessionToken ?? '')) {
      _showSnack('This older inheritance link cannot be claimed with private access.');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: VaultColors.surfaceElevated,
        title: Text(
          AppLocalizations.of(dialogCtx).inheritanceRequestTransferTitle(label),
        ),
        content: const Text(
          // 2026-07-23: text corrected against the actual backend
          // state machine. Svaultai does not email — it notifies
          // owners in-app. The post-countdown behavior is NOT
          // automatic release: the beneficiary must call
          // /inheritance/access/claim → /credentials/retrieve to
          // move the escrow to 'released'. See
          // inheritance_release_routes.py::claim_access.
          'A 30-day countdown will start. The vault owner will be '
          'notified inside Svaultai and can approve or reject the '
          'request during that period. If the owner does not respond '
          'before the countdown ends, you\'ll be able to claim the '
          'credentials and open the inherited login on your account.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: Text(AppLocalizations.of(dialogCtx).commonNotYet),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: Text(
              AppLocalizations.of(dialogCtx).inheritanceStartCountdown,
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final token = app.sessionToken;
    if (token == null || app.vaultName == null || !mounted) return;

    try {
      final credential = await _beneficiaryCredential(context, app, token);
      if (credential == null || !mounted) return;
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      await client.requestTransfer(
        linkId: linkId,
        vaultName: app.vaultName!,
        pin: credential.pin,
        zkProofToken: credential.zkProofToken,
        authToken: token,
      );
      _showSnack('Transfer requested — owner has been notified');
      await _loadInheritances();
    } catch (e) {
      if (app.handleApiException(e)) return;
      _showSnack('Could not request transfer: $e');
    }
  }

  String _formatCountdown(String? isoExecutesAt) {
    if (isoExecutesAt == null) return '';
    try {
      final executes = DateTime.parse(isoExecutesAt).toLocal();
      final remaining = executes.difference(DateTime.now());
      if (remaining.isNegative) return 'Ready to claim';
      final days = remaining.inDays;
      final hours = remaining.inHours % 24;
      if (days >= 1)
        return '$days day${days == 1 ? '' : 's'}, $hours hr remaining';
      final minutes = remaining.inMinutes % 60;
      return '${remaining.inHours} hr $minutes min remaining';
    } catch (_) {
      return '';
    }
  }

  Future<void> _deleteBeneficiary(int linkId, String label) async {
    final app = context.read<AppState>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: VaultColors.surfaceElevated,
        title: Text(
          AppLocalizations.of(dialogCtx).inheritanceRemoveTitle(label),
        ),
        content: const Text(
          'They will no longer be able to inherit this vault. They can be re-added later with a new code.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: Text(AppLocalizations.of(dialogCtx).commonCancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: Text(AppLocalizations.of(dialogCtx).commonRemove),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!mounted) return;

    final token = app.sessionToken;
    if (token == null || app.vaultName == null) return;

    try {
      String? pin;
      String? proofToken;
      _requireAvailableBeneficiaryOffer(app, token);
      if (hasSignedBeneficiaryOffer(token) && !kEnableZkBeneficiaryProof) {
        throw StateError('Private inheritance proof is unavailable in this build.');
      }
      if (kEnableZkBeneficiaryProof) {
        if (app.vaultHandle == null || app.vaultHandle!.isEmpty) {
          throw StateError('Sign in again to verify beneficiary access.');
        }
        final entered = await _promptForActionPin(
          context, 'Confirm beneficiary removal',
        );
        if (entered == null || !mounted) return;
        proofToken = await _zkActionProof(app, token, entered);
      } else {
        pin = await _VaultCrypto.currentPinOrThrow();
      }
      if (app.sessionToken != token) {
        throw StateError('Vault access changed.');
      }
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      await client.deleteBeneficiary(
        linkId: linkId,
        vaultName: app.vaultName!,
        pin: pin,
        zkProofToken: proofToken,
        authToken: token,
      );
      // 2026-07-22: synchronously remove the deleted card from local
      // state BEFORE the authoritative refresh. The refresh path
      // (``_loadBeneficiaries``) is gated by a generation counter
      // that can silently discard the reload when a concurrent
      // panel refresh is in flight — without this local removal the
      // card lingered in the UI even though the backend deletion
      // succeeded (POST /beneficiary/delete → 200). See
      // test/inheritance_delete_beneficiary_refresh_2026_07_22_test.dart.
      if (mounted) {
        setState(() {
          beneficiaries = beneficiaries
              .where((b) => (b['id'] as num?)?.toInt() != linkId)
              .toList();
        });
      }
      _showSnack('Removed $label');
      await _loadBeneficiaries();
    } catch (e) {
      if (app.handleApiException(e)) return;
      _showSnack('Could not remove beneficiary: $e');
    }
  }

// ---------------------------------------------------------------------
// Inheritance credential escrow — owner side (Phase 1).
//
// Encrypts {version, username, pin, created_at} client-side against
// the beneficiary's stored X25519 public key and POSTs only the
// wrapped bytes to /inheritance/credentials/{save,replace,delete}.
// The username field is autofilled from the authenticated vault
// name to reduce typos; the owner can still edit it.
// ---------------------------------------------------------------------

  String _shortDateFromIso(String? iso) {
    if (iso == null || iso.isEmpty) return '';
    try {
      final dt = DateTime.parse(iso).toLocal();
      // "Jan 3" style — locale-neutral short date without a year.
      const months = [
        'Jan',
        'Feb',
        'Mar',
        'Apr',
        'May',
        'Jun',
        'Jul',
        'Aug',
        'Sep',
        'Oct',
        'Nov',
        'Dec',
      ];
      return '${months[dt.month - 1]} ${dt.day}';
    } catch (_) {
      return iso;
    }
  }

  Future<void> _showInheritanceCredentialsDialog({
    required int linkId,
    required String beneficiaryLabel,
    required bool isUpdate,
    bool isZkV2 = false,
  }) async {
    final app = context.read<AppState>();
    final autofilledUsername = app.vaultName ?? '';
    final usernameCtrl = TextEditingController(text: autofilledUsername);
    final pinCtrl = TextEditingController();
    final fingerprintCtrl = TextEditingController();
    final formKey = GlobalKey<FormState>();
    bool saving = false;
    String? errRef;

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: VaultColors.surfaceElevated,
          title: Text(
            isZkV2
                ? (isUpdate ? 'Update saved-item inheritance' : 'Prepare saved-item inheritance')
                : (isUpdate
                    ? 'Update credentials for $beneficiaryLabel'
                    : 'Credentials to inherit'),
          ),
          content: SingleChildScrollView(
            child: Form(
              key: formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isZkV2)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'This option lets the beneficiary import private saved items '
                          'after access is approved or the no-response countdown ends. '
                          'Files, photos, recordings, memories, wallet data and chat history '
                          'are not included. Your vault PIN is not shared.',
                          style: TextStyle(color: VaultColors.textSecondary, fontSize: 13),
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'Ask the beneficiary for the key fingerprint shown on their device. '
                          'Get it through a separate channel and compare all characters.',
                          style: TextStyle(color: VaultColors.textSecondary, fontSize: 12),
                        ),
                        const SizedBox(height: 8),
                        TextFormField(
                          key: const Key('inheritance_beneficiary_key_fingerprint_input'),
                          controller: fingerprintCtrl,
                          autocorrect: false,
                          decoration: const InputDecoration(
                            labelText: 'Beneficiary key fingerprint',
                            hintText: 'Eight groups of eight characters',
                          ),
                          validator: (value) {
                            final compact = (value ?? '')
                                .replaceAll(RegExp(r'[\s-]'), '');
                            return RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(compact)
                                ? null
                                : 'Enter the full beneficiary fingerprint';
                          },
                        ),
                      ],
                    )
                  else ...[
                  const Text(
                    'These are the Svaultai login credentials this '
                    'beneficiary will inherit. Svaultai can never read '
                    'them — they are encrypted on this device. '
                    'Approval releases them immediately, with no 30-day '
                    'wait. Without your response to a request, the '
                    'beneficiary can claim them after the 30-day '
                    'no-response countdown.',
                    style: TextStyle(color: VaultColors.textSecondary, fontSize: 13),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Svaultai username',
                    style: TextStyle(fontSize: 12, color: VaultColors.textSecondary),
                  ),
                  TextFormField(
                    key: const Key('inheritance_cred_username_field'),
                    controller: usernameCtrl,
                    autofillHints: kIsWeb
                        ? null
                        : const [AutofillHints.username],
                    decoration: const InputDecoration(
                      hintText: 'Autofilled from your account',
                      isDense: true,
                    ),
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? 'Username is required'
                        : null,
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Svaultai PIN',
                    style: TextStyle(fontSize: 12, color: VaultColors.textSecondary),
                  ),
                  TextFormField(
                    key: const Key('inheritance_cred_pin_field'),
                    controller: pinCtrl,
                    autofillHints: kIsWeb ? null : const <String>[],
                    obscureText: true,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      hintText: 'Enter the PIN to escrow',
                      isDense: true,
                    ),
                    validator: (v) {
                      final s = (v ?? '').trim();
                      if (s.isEmpty) return 'PIN is required';
                      if (s.length < 4) return 'PIN is too short';
                      return null;
                    },
                  ),
                  ],
                  if (errRef != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      errRef!,
                      style: const TextStyle(
                          color: Color(0xFFE57373), fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(dialogCtx, false),
              child: const Text('Cancel'),
            ),
            FilledButton.icon(
              key: const Key('inheritance_cred_save_button'),
              onPressed: saving
                  ? null
                  : () async {
                      if (!(formKey.currentState?.validate() ?? false)) {
                        return;
                      }
                      setLocal(() {
                        saving = true;
                        errRef = null;
                      });
                      final submittedPin = isZkV2 ? '' : pinCtrl.text.trim();
                      pinCtrl.clear();
                      final result = isZkV2
                          ? await _submitInheritanceMvk(
                              linkId: linkId, isUpdate: isUpdate,
                              beneficiaryFingerprint: fingerprintCtrl.text,
                            )
                          : await _submitInheritanceCredentials(
                              linkId: linkId,
                              username: usernameCtrl.text.trim(),
                              pin: submittedPin,
                              isUpdate: isUpdate,
                            );
                      if (result.ok) {
                        // Wipe the plaintext from the widget's memory
                        // as soon as we no longer need it.
                        usernameCtrl.text = '';
                        pinCtrl.text = '';
                        if (dialogCtx.mounted) {
                          Navigator.pop(dialogCtx, true);
                        }
                      } else {
                        // 2026-07-22: surface the ACTUAL failure code
                        // (backend detail.code when the request
                        // reached the backend, or a distinct
                        // INH-CRED-CLIENT-* sentinel when it
                        // failed before that). Never hardcode
                        // INH-CRED-004 anymore — that string was
                        // masking every non-shape failure mode.
                        setLocal(() {
                          saving = false;
                          errRef = result.code == 'INH-MVK-FINGERPRINT'
                              ? 'The beneficiary key fingerprint does not match. '
                                  'Confirm it with them before preparing access.'
                              : result.code == 'INH-CRED-CLIENT-BAD-PIN'
                                  ? 'That PIN did not unlock this vault. Try again.'
                              : result.code == 'INH-CRED-CLIENT-VAULT-MISMATCH'
                                  ? 'Use the current vault name for this inheritance link.'
                              : 'Could not save ${isZkV2 ? 'saved-item access' : 'credentials'}. '
                                  'Please try again.\nReference: ${result.code}';
                        });
                      }
                    },
              icon: saving
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.lock_outline),
              label: Text(saving ? 'Saving…' : (isZkV2 ? 'Prepare access' : 'Save securely')),
            ),
          ],
        ),
      ),
    );

    // Best-effort clear of the controllers after the dialog closes.
    usernameCtrl.dispose();
    pinCtrl.clear();
    pinCtrl.dispose();
    fingerprintCtrl.clear();
    fingerprintCtrl.dispose();
    await _loadBeneficiaries();
  }

  /// Owner-side "Save securely" handler. Returns a record so the
  /// dialog can surface the ACTUAL failure reference tag rather
  /// than the pre-2026-07-22 hardcoded ``INH-CRED-004`` fallback:
  ///
  ///   * ``ok = true``  → save succeeded; ``code`` is unused
  ///   * ``ok = false`` → save failed; ``code`` is the reference to
  ///                      display, one of:
  ///                        - the backend's ``detail.code``
  ///                          (``INH-CRED-005``, ``INH-CRED-006``,
  ///                          ``INH-CRED-007``, ``INH-CRED-001``,
  ///                          ``INH-CRED-002``, ``INH-CRED-003``,
  ///                          ``INH-CRED-004``, ``INH-CRED-401``, …)
  ///                          when the failure came from the
  ///                          backend and carried a parsable detail;
  ///                        - a ``INH-CRED-CLIENT-*`` sentinel when
  ///                          the failure was purely client-side and
  ///                          the request never left the device.
  ///
  /// The user-facing wording is set by the caller; this method only
  /// PRESERVES and RETURNS the code — no crypto, backend validation,
  /// or state-machine change.
  Future<({bool ok, String code})> _submitInheritanceCredentials({
    required int linkId,
    required String username,
    required String pin,
    required bool isUpdate,
  }) async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final ownerVaultId = app.vaultId;
    final ownerHandle = app.vaultHandle;
    final ownerVaultName = app.vaultName;
    if (token == null || ownerVaultId == null || ownerHandle == null ||
        ownerHandle.isEmpty || ownerVaultName == null || !app.unlocked) {
      vlog('inheritance.cred.save.no_session', {'link_id': linkId});
      return (ok: false, code: 'INH-CRED-CLIENT-NO-SESSION');
    }
    if (username != ownerVaultName) {
      return (ok: false, code: 'INH-CRED-CLIENT-VAULT-MISMATCH');
    }
    bool accessIsCurrent() => app.unlocked && app.sessionToken == token &&
        app.vaultId == ownerVaultId && app.vaultHandle == ownerHandle;
    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);

      // 1. Fetch the beneficiary's X25519 public key.
      final pkResp = await client.getInheritanceBeneficiaryPubKey(
        linkId: linkId,
        authToken: token,
      );
      final pkB64 = pkResp['pk_vault_public_b64url']?.toString();
      if (pkB64 == null || pkB64.isEmpty) {
        vlog('inheritance.cred.save.no_pk', {'link_id': linkId});
        return (ok: false, code: 'INH-CRED-CLIENT-NO-PUBKEY');
      }
      // Base64url decode with padding forgiveness.
      final padded = pkB64 + '=' * ((4 - pkB64.length % 4) % 4);
      final pk = base64Url.decode(padded);

      // 2. Encrypt the credential package client-side.
      final pkg = await inh_cred.encryptVerifiedInheritanceCredentials(
        username: username,
        pin: pin,
        beneficiaryPkVaultPublic: pk,
        verifyOwnerPin: (candidatePin) async {
          final proof = await _zkActionProof(app, token, candidatePin);
          rejectPinShapedZkProof(proof);
        },
        accessIsCurrent: accessIsCurrent,
      );

      // 3. POST wrapped material.
      if (!accessIsCurrent()) throw StateError('Vault access changed');
      final body = pkg.toRequestBody(beneficiaryLinkId: linkId);
      if (isUpdate) {
        await client.replaceInheritanceCredentials(
            body: body, authToken: token);
      } else {
        await client.saveInheritanceCredentials(body: body, authToken: token);
      }
      _showSnack(isUpdate ? 'Credentials updated' : 'Credentials saved');
      return (ok: true, code: '');
    } on OpaqueAuthenticationFailed {
      return (ok: false, code: 'INH-CRED-CLIENT-BAD-PIN');
    } on InheritanceCredSaveException catch (e) {
      // Backend-side failure that carried a parseable INH-CRED-* code.
      vlog('inheritance.cred.save.backend_error', {
        'link_id': linkId,
        'status': e.statusCode,
        'backend_code': e.backendCode,
      });
      if (app.handleApiException(e)) {
        return (ok: false, code: 'INH-CRED-CLIENT-AUTH');
      }
      return (
        ok: false,
        code: e.backendCode ?? 'INH-CRED-CLIENT-UNKNOWN',
      );
    } on FormatException catch (e) {
      // Malformed base64 from the pubkey response, or a bad JSON
      // body decode. Purely client-side.
      vlog('inheritance.cred.save.client_format_error', {
        'link_id': linkId,
        'error': e.toString(),
      });
      return (ok: false, code: 'INH-CRED-CLIENT-CRYPTO');
    } on ArgumentError catch (e) {
      // Thrown by encryptInheritanceCredentials when the decoded
      // beneficiary pubkey is not 32 bytes, or by the cryptography
      // package for a key/seed length mismatch. Client-side only.
      vlog('inheritance.cred.save.client_argument_error', {
        'link_id': linkId,
        'error': e.toString(),
      });
      return (ok: false, code: 'INH-CRED-CLIENT-CRYPTO');
    } on StateError catch (e) {
      // Post-decrypt / post-encrypt structural failure in the
      // cryptography package. Client-side only.
      vlog('inheritance.cred.save.client_state_error', {
        'link_id': linkId,
        'error': e.toString(),
      });
      return (ok: false, code: 'INH-CRED-CLIENT-CRYPTO');
    } catch (e) {
      // Network aborts, timeouts, TLS failures, DNS errors — all
      // travel as ClientException / SocketException from
      // package:http and never carry a backend code.
      final s = e.toString().toLowerCase();
      final isNetwork = s.contains('clientexception') ||
          s.contains('socketexception') ||
          s.contains('load failed') ||
          s.contains('failed to fetch') ||
          s.contains('aborted') ||
          s.contains('cancelled') ||
          s.contains('canceled') ||
          s.contains('network is offline') ||
          s.contains('network request failed');
      vlog('inheritance.cred.save.failed', {
        'link_id': linkId,
        'error': e.toString(),
        'network_abort': isNetwork,
      });
      if (app.handleApiException(e)) {
        return (ok: false, code: 'INH-CRED-CLIENT-AUTH');
      }
      return (
        ok: false,
        code: isNetwork ? 'INH-CRED-CLIENT-NETWORK' : 'INH-CRED-CLIENT-UNKNOWN',
      );
    }
  }

  Future<({bool ok, String code})> _submitInheritanceMvk({
    required int linkId,
    required bool isUpdate,
    required String beneficiaryFingerprint,
  }) async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final ownerVaultId = app.vaultId;
    final ownerMvk = zk_mvk_store.ZkActiveMvk.current();
    if (!kEnableZkBeneficiaryV2Pairing || token == null ||
        ownerVaultId == null || ownerMvk == null ||
        zk_mvk_store.ZkActiveMvk.currentVaultId() != ownerVaultId) {
      return (ok: false, code: 'INH-MVK-UNAVAILABLE');
    }
    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final publicKeyResponse = await client.getInheritanceBeneficiaryPubKey(
        linkId: linkId, authToken: token,
      );
      if (publicKeyResponse['crypto_version_hint'] !=
          inh_mvk.inheritanceMvkCryptoVersion) {
        return (ok: false, code: 'INH-MVK-PROTOCOL');
      }
      final encodedKey = publicKeyResponse['pk_vault_public_b64url'];
      if (encodedKey is! String) {
        return (ok: false, code: 'INH-MVK-NO-PUBKEY');
      }
      final beneficiaryPublicKey = vk_hier.b64urlDecode(encodedKey);
      final fetchedFingerprint = await inh_mvk
          .beneficiaryPublicKeyFingerprint(beneficiaryPublicKey);
      if (!inh_mvk.beneficiaryFingerprintMatches(
          fetchedFingerprint, beneficiaryFingerprint)) {
        return (ok: false, code: 'INH-MVK-FINGERPRINT');
      }
      final entered = await _promptForActionPin(
        context, 'Verify private vault sharing',
      );
      if (entered == null) return (ok: false, code: 'INH-MVK-CANCELLED');
      final proof = await _zkActionProof(app, token, entered);
      if (app.sessionToken != token ||
          zk_mvk_store.ZkActiveMvk.currentVaultId() != ownerVaultId) {
        throw StateError('Vault access changed.');
      }
      final envelope = await inh_mvk.encryptInheritanceMvk(
        beneficiaryLinkId: linkId,
        ownerVaultId: ownerVaultId,
        ownerMvk: ownerMvk,
        beneficiaryPublicKey: beneficiaryPublicKey,
      );
      final body = envelope.toRequestBody(linkId);
      body['zk_proof_token'] = proof;
      if (isUpdate) {
        await client.replaceInheritanceCredentials(
          body: body, authToken: token,
        );
      } else {
        await client.saveInheritanceCredentials(
          body: body, authToken: token,
        );
      }
      _showSnack(isUpdate ? 'Saved-item inheritance updated' : 'Saved-item inheritance prepared');
      return (ok: true, code: '');
    } on InheritanceCredSaveException catch (e) {
      if (app.handleApiException(e)) {
        return (ok: false, code: 'INH-MVK-AUTH');
      }
      return (ok: false, code: e.backendCode ?? 'INH-MVK-SAVE');
    } catch (_) {
      return (ok: false, code: 'INH-MVK-SAVE');
    }
  }

  Future<void> _deleteInheritanceCredentials({
    required int linkId,
    required String beneficiaryLabel,
    bool isZkV2 = false,
  }) async {
    final app = context.read<AppState>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: VaultColors.surfaceElevated,
        title: Text(
          isZkV2
              ? 'Remove saved-item inheritance for $beneficiaryLabel?'
              : 'Delete credentials for $beneficiaryLabel?',
        ),
        content: Text(
          isZkV2
              ? 'The encrypted saved-item package will be removed and future claims '
                'will be blocked. Items already imported into the beneficiary\'s vault '
                'cannot be recalled.'
              : 'The encrypted username and PIN will be permanently removed. '
                'They can be re-added later.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final token = app.sessionToken;
    if (token == null) return;
    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      String? proof;
      if (isZkV2) {
        final entered = await _promptForActionPin(
          context, 'Verify saved-item inheritance removal',
        );
        if (entered == null) return;
        proof = await _zkActionProof(app, token, entered);
        if (app.sessionToken != token) throw StateError('Vault access changed');
      }
      await client.deleteInheritanceCredentials(
        linkId: linkId,
        authToken: token,
        zkProofToken: proof,
      );
      _showSnack(isZkV2 ? 'Saved-item inheritance removed' : 'Credentials deleted');
      await _loadBeneficiaries();
    } on InheritanceCredSaveException catch (e) {
      // 2026-07-22: surface the ACTUAL backend code (e.g.
      // INH-CRED-007 when the caller tried to delete a link that is
      // mid-cooldown) instead of the hardcoded INH-CRED-006 the UI
      // used to show for every failure mode.
      vlog('inheritance.cred.delete.failed', {
        'link_id': linkId,
        'status': e.statusCode,
        'backend_code': e.backendCode,
      });
      if (app.handleApiException(e)) return;
      final code = (e.backendCode == null || e.backendCode!.isEmpty)
          ? 'INH-CRED-CLIENT-UNKNOWN'
          : e.backendCode!;
      _showSnack(
        'Could not remove ${isZkV2 ? 'saved-item inheritance' : 'credentials'}.\nReference: $code',
      );
    } catch (e) {
      vlog('inheritance.cred.delete.failed', {'error': e.toString()});
      if (app.handleApiException(e)) return;
      _showSnack(
        'Could not remove ${isZkV2 ? 'saved-item inheritance' : 'credentials'}.\nReference: INH-CRED-CLIENT-UNKNOWN',
      );
    }
  }

  String _beneficiaryStateLabel({
    required String pairingState,
    required bool credentialsSaved,
    required String legacyStatus,
  }) {
    switch (pairingState) {
      case 'credentials_saved':
        return 'Credentials secured';
      case 'cooldown_active':
        return 'Access requested';
      case 'claimable':
        return 'Access available';
      case 'approved':
        return 'Access approved';
      case 'released':
        return 'Access granted';
      case 'needs_reencryption':
        return 'Owner update required';
      case 'revoked':
        return 'Revoked';
      case 'rejected':
        return 'Request rejected';
      case 'paired_no_credentials':
        if (legacyStatus == 'transfer_pending') return 'Transfer pending';
        if (legacyStatus == 'linked') return 'Linked';
        return 'Waiting for credentials';
    }
    return legacyStatus.isEmpty ? 'Linked' : legacyStatus;
  }

  Color _beneficiaryStateColor(String pairingState) {
    switch (pairingState) {
      case 'released':
      case 'approved':
      case 'claimable':
        return VaultColors.accent;
      case 'cooldown_active':
      case 'needs_reencryption':
        return Colors.orange;
      case 'revoked':
      case 'rejected':
        return Colors.redAccent;
      default:
        return VaultColors.textSecondary;
    }
  }

  bool _constantTimeStringEquals(String a, String b) {
    if (a.length != b.length) return false;
    int diff = 0;
    for (int i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

// ---------------------------------------------------------------------
// Phase 2 — release-flow helpers (approve / reject / request /
// cancel / claim / reveal).
//
// Each helper wraps a single API call, refreshes the two dashboard
// lists, and surfaces safe operator-readable messages. The reveal
// helper additionally requires a local PIN reauth before showing
// plaintext credentials on screen.
// ---------------------------------------------------------------------

  Future<void> _ownerApproveInheritance({
    required int linkId,
    required String beneficiaryLabel,
  }) async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    if (token == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        backgroundColor: VaultColors.surfaceElevated,
        title: Text('Approve $beneficiaryLabel?'),
        content: const Text(
          'Approving immediately releases the saved Svaultai username '
          'and PIN to this beneficiary, with no 30-day wait. This '
          'cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dCtx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dCtx, true),
            child: const Text('Approve now'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await VaultAIClient(baseUrl: backendBaseUrl)
          .approveInheritanceAccess(linkId: linkId, authToken: token);
      _showSnack('Approved $beneficiaryLabel');
      await _loadBeneficiaries();
    } catch (e) {
      vlog('inheritance.access.approve.failed', {'error': e.toString()});
      if (app.handleApiException(e)) return;
      _showSnack(
        'Could not approve the request.\nReference: INH-ACCESS-005',
      );
    }
  }

  Future<void> _ownerRejectInheritance({
    required int linkId,
    required String beneficiaryLabel,
  }) async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    if (token == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        backgroundColor: VaultColors.surfaceElevated,
        title: Text('Reject request from $beneficiaryLabel?'),
        content: const Text(
          'Rejecting clears this request and its countdown and returns '
          'the connection to normal. The saved credentials remain '
          'private. The beneficiary can request access again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dCtx, false),
            child: const Text('Keep pending'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(dCtx, true),
            child: const Text('Reject'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await VaultAIClient(baseUrl: backendBaseUrl)
          .rejectInheritanceAccess(linkId: linkId, authToken: token);
      _showSnack('Rejected request');
      await _loadBeneficiaries();
    } catch (e) {
      vlog('inheritance.access.reject.failed', {'error': e.toString()});
      if (app.handleApiException(e)) return;
      _showSnack(
        'Could not reject the request.\nReference: INH-ACCESS-005',
      );
    }
  }

  Future<void> _beneficiaryVerifyLinkedOldKey({
    required int linkId,
    required String passerLabel,
  }) async {
    if (!kEnableLinkedOldInheritanceKeyCheck) return;
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultId = app.vaultId;
    final sk = zk_sk_store.ZkActiveSkVault.current();
    if (token == null || vaultId == null || sk == null ||
        !_privateBeneficiarySession(app, token) ||
        zk_sk_store.ZkActiveSkVault.currentVaultId() != vaultId) {
      _showSnack('Unlock your private vault before checking this link.');
      return;
    }
    final epoch = app._sessionEpoch;
    bool current() => mounted && app.unlocked && app._sessionForeground &&
        !app.sessionVerificationBlocked &&
        app._isCurrentSession(token, epoch) && app.vaultId == vaultId &&
        identical(zk_sk_store.ZkActiveSkVault.current(), sk) &&
        zk_sk_store.ZkActiveSkVault.currentVaultId() == vaultId;
    final entered = await _promptForActionPin(
        context, 'Check private access from $passerLabel');
    if (entered == null || !current()) return;
    try {
      final proof = rejectPinShapedZkProof(
          await _zkActionProof(app, token, entered));
      if (!current()) throw StateError('Beneficiary access changed');
      await VaultAIClient(baseUrl: backendBaseUrl)
          .verifyLinkedOldInheritanceBeneficiaryKey(
        authToken: token,
        linkId: linkId,
        beneficiaryVaultId: vaultId,
        beneficiaryPrivateKey: sk,
        zkProofToken: proof,
        responseIsCurrent: current,
      );
      if (!current()) return;
      _showSnack('Private inheritance key verified.');
    } catch (e) {
      if (app.handleApiException(e)) return;
      if (mounted) _showSnack('Private key check is unavailable.');
    }
  }

  Future<void> _activatePrivateMemoryTitlesForVault({
    required AppState app,
    required String token,
    required String vaultId,
    required SecretKey mvk,
    required bool Function() current,
    required String proofPrompt,
  }) async {
    await VaultAIClient(baseUrl: backendBaseUrl)
        .activatePrivateMemoryTitleFence(
      authToken: token,
      vaultId: vaultId,
      mvk: mvk,
      responseIsCurrent: current,
      freshZkProof: () async {
        if (!current()) throw StateError('Vault access changed');
        final proof = await requestZkDeviceActionProof(
          context,
          app,
          token,
          proofPrompt,
        );
        if (proof == null) throw const _MemoryTitleActionCancelled();
        if (!current()) throw StateError('Vault access changed');
        return rejectPinShapedZkProof(proof);
      },
    );
  }

  Future<void> _beneficiaryCopyLinkedOldItems({
    required int linkId,
    required String passerLabel,
  }) async {
    if (!kEnableLinkedOldInheritanceItemImport) return;
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultId = app.vaultId;
    final sk = zk_sk_store.ZkActiveSkVault.current();
    final mvk = zk_mvk_store.ZkActiveMvk.current();
    if (token == null || vaultId == null || sk == null || mvk == null ||
        !_privateBeneficiarySession(app, token) ||
        zk_sk_store.ZkActiveSkVault.currentVaultId() != vaultId ||
        zk_mvk_store.ZkActiveMvk.currentVaultId() != vaultId) {
      _showSnack('Unlock your private vault before copying saved items.');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: VaultColors.surfaceElevated,
        title: Text('Copy saved items from $passerLabel?'),
        content: const Text('This copies the released saved items into your '
            'vault. The owner’s originals and older inheritance link stay '
            'saved. Files and wallet accounts are separate.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogCtx, false),
              child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogCtx, true),
              child: const Text('Copy saved items')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final epoch = app._sessionEpoch;
    bool current() => mounted && app.unlocked && app._sessionForeground &&
        !app.sessionVerificationBlocked &&
        app._isCurrentSession(token, epoch) && app.vaultId == vaultId &&
        identical(zk_sk_store.ZkActiveSkVault.current(), sk) &&
        zk_sk_store.ZkActiveSkVault.currentVaultId() == vaultId &&
        identical(zk_mvk_store.ZkActiveMvk.current(), mvk) &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId;
    if (!current()) return;
    final client = VaultAIClient(baseUrl: backendBaseUrl);
    try {
      final entered = await _promptForActionPin(
          context, 'Verify private inheritance copy');
      if (entered == null || !current()) return;
      final proof = rejectPinShapedZkProof(
          await _zkActionProof(app, token, entered));
      if (!current()) throw StateError('Beneficiary access changed');
      final receipt = await client.proveReleasedLinkedOldInheritanceReadback(
        authToken: token,
        linkId: linkId,
        beneficiaryVaultId: vaultId,
        beneficiaryPrivateKey: sk,
        zkProofToken: proof,
        responseIsCurrent: current,
      );
      if (!current()) throw StateError('Beneficiary access changed');
      final released = await client.readReleasedLinkedOldInheritanceV2(
        authToken: token,
        linkId: linkId,
        beneficiaryVaultId: vaultId,
        beneficiaryPrivateKey: sk,
        responseIsCurrent: current,
      );
      if (!current()) throw StateError('Beneficiary access changed');
      final result = await client.importLinkedOldInheritanceV2MixedSavedItems(
        authToken: token,
        beneficiaryVaultId: vaultId,
        beneficiaryMvk: mvk,
        released: released,
        readbackReceipt: receipt,
        responseIsCurrent: current,
      );
      if (!current()) return;
      _showSnack(result.newItems == 0
          ? 'Inherited saved items are already in your vault.'
          : '${result.newItems} saved item${result.newItems == 1 ? '' : 's'} copied.');
      await _loadInheritances();
    } catch (e) {
      if (app.handleApiException(e)) return;
      if (mounted) _showSnack('Private saved-item copy paused. Try again later.');
    }
  }

  Future<void> _beneficiaryCopyLinkedOldMemories({
    required int linkId,
    required String passerLabel,
  }) async {
    if (!kEnableLinkedOldInheritanceMemoryImport) return;
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultId = app.vaultId;
    final sk = zk_sk_store.ZkActiveSkVault.current();
    final mvk = zk_mvk_store.ZkActiveMvk.current();
    if (token == null ||
        vaultId == null ||
        sk == null ||
        mvk == null ||
        !_privateBeneficiarySession(app, token) ||
        zk_sk_store.ZkActiveSkVault.currentVaultId() != vaultId ||
        zk_mvk_store.ZkActiveMvk.currentVaultId() != vaultId) {
      _showSnack('Unlock your private vault before copying Memory.');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: VaultColors.surfaceElevated,
        title: Text('Copy Memory from $passerLabel?'),
        content: const Text('This checks your Memory titles, then copies '
            'released memories into your vault. The owner’s originals stay '
            'saved. If your vault has older memories, copying will pause. '
            'Older app versions may need updating before editing Memory.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(dialogCtx, true),
              child: const Text('Copy Memory')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final epoch = app._sessionEpoch;
    bool current() =>
        mounted &&
        app.unlocked &&
        app._sessionForeground &&
        !app.sessionVerificationBlocked &&
        app._isCurrentSession(token, epoch) &&
        app.vaultId == vaultId &&
        identical(zk_sk_store.ZkActiveSkVault.current(), sk) &&
        zk_sk_store.ZkActiveSkVault.currentVaultId() == vaultId &&
        identical(zk_mvk_store.ZkActiveMvk.current(), mvk) &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId;
    if (!current()) return;
    final client = VaultAIClient(baseUrl: backendBaseUrl);
    try {
      final readbackProof = await requestZkDeviceActionProof(
        context,
        app,
        token,
        'Verify inherited Memory access',
      );
      if (readbackProof == null || !current()) return;
      final receipt = await client.proveReleasedLinkedOldInheritanceReadback(
        authToken: token,
        linkId: linkId,
        beneficiaryVaultId: vaultId,
        beneficiaryPrivateKey: sk,
        zkProofToken: rejectPinShapedZkProof(readbackProof),
        responseIsCurrent: current,
      );
      if (!current()) throw StateError('Beneficiary access changed');
      final released = await client.readReleasedLinkedOldInheritanceV2(
        authToken: token,
        linkId: linkId,
        beneficiaryVaultId: vaultId,
        beneficiaryPrivateKey: sk,
        responseIsCurrent: current,
      );
      if (!current()) throw StateError('Beneficiary access changed');
      await _activatePrivateMemoryTitlesForVault(
        app: app,
        token: token,
        vaultId: vaultId,
        mvk: mvk,
        current: current,
        proofPrompt: 'Protect Memory titles before copying',
      );
      if (!current()) throw StateError('Beneficiary access changed');
      final result = await client.importLinkedOldInheritanceV2Memories(
        authToken: token,
        beneficiaryVaultId: vaultId,
        beneficiaryMvk: mvk,
        released: released,
        readbackReceipt: receipt,
        responseIsCurrent: current,
        freshZkProof: () async {
          if (!current()) throw StateError('Beneficiary access changed');
          final proof = await requestZkDeviceActionProof(
            context,
            app,
            token,
            'Verify inherited Memory copy',
          );
          if (proof == null) throw const _MemoryTitleActionCancelled();
          if (!current()) throw StateError('Beneficiary access changed');
          return rejectPinShapedZkProof(proof);
        },
      );
      if (!current()) return;
      _showSnack(result.newMemories == 0
          ? 'Inherited memories are already in your vault.'
          : '${result.newMemories} memor${result.newMemories == 1 ? 'y' : 'ies'} copied.');
      setState(() => _memoryRefreshGeneration++);
      await _loadInheritances();
    } on _MemoryTitleActionCancelled {
      return;
    } on MemoryPrivateTitleFenceNotReadyException {
      if (mounted) _showSnack('Update your older memories before copying.');
    } on MemoryInventoryIncompleteException {
      if (mounted) _showSnack('Memory changed. Refresh and try again.');
    } catch (e) {
      if (app.handleApiException(e)) return;
      if (mounted) _showSnack('Private Memory copy paused. Try again later.');
    }
  }

  Future<void> _beneficiaryRequestAccess({
    required int linkId,
    required String passerLabel,
    bool isZkV2 = false,
  }) async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    if (token == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        backgroundColor: VaultColors.surfaceElevated,
        title: Text('Request access to $passerLabel?'),
        content: Text(
          'Request access if you believe the connected vault owner '
          'has died. The owner can sign in and approve immediately, '
          'with no 30-day wait, or reject to clear the request and '
          'return the connection to normal. If they do not respond, '
          'you can claim the prepared ${isZkV2 ? 'private saved items' : 'credentials'} '
          'after the 30-day no-response countdown.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dCtx, false),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.lock_outline),
            onPressed: () => Navigator.pop(dCtx, true),
            label: const Text('Request access'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await VaultAIClient(baseUrl: backendBaseUrl)
          .requestInheritanceAccess(linkId: linkId, authToken: token);
      _showSnack('Access requested');
      await _loadInheritances();
    } catch (e) {
      vlog('inheritance.access.request.failed', {'error': e.toString()});
      if (app.handleApiException(e)) return;
      _showSnack(
        'Could not request access.\nReference: INH-ACCESS-003',
      );
    }
  }

  Future<void> _beneficiaryCancelAccess({
    required int linkId,
    required String passerLabel,
  }) async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    if (token == null) return;
    try {
      await VaultAIClient(baseUrl: backendBaseUrl)
          .cancelInheritanceAccess(linkId: linkId, authToken: token);
      _showSnack('Request cancelled');
      await _loadInheritances();
    } catch (e) {
      vlog('inheritance.access.cancel.failed', {'error': e.toString()});
      if (app.handleApiException(e)) return;
      _showSnack('Could not cancel.\nReference: INH-ACCESS-005');
    }
  }

  Future<void> _beneficiaryClaimAccess({
    required int linkId,
    required String passerLabel,
  }) async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    if (token == null) return;
    try {
      await VaultAIClient(baseUrl: backendBaseUrl)
          .claimInheritanceAccess(linkId: linkId, authToken: token);
      await _loadInheritances();
      // Straight into reveal after successful claim.
      await _beneficiaryRevealCredentials(
        linkId: linkId,
        passerLabel: passerLabel,
      );
    } catch (e) {
      vlog('inheritance.access.claim.failed', {'error': e.toString()});
      if (app.handleApiException(e)) return;
      _showSnack(
        'Could not claim access — check the request status.'
        '\nReference: INH-CLAIM-001',
      );
    }
  }

  Future<void> _beneficiaryRevealCredentials({
    required int linkId,
    required String passerLabel,
  }) async {
    // 1. Require the beneficiary's own PIN before showing anything.
    final pin = await _promptForReauthPin(title: 'Reveal $passerLabel');
    if (pin == null) return;
    final app = context.read<AppState>();
    if (app.sessionToken == null) return;
    final vaultId = app.vaultId;
    if (vaultId == null || vaultId.isEmpty) {
      _showSnack('Session expired. Please sign in again.');
      return;
    }
    inheritanceRevealDiag('local_key_begin', {
      'vault_fpr': inheritanceRevealIdFingerprint(vaultId),
      'active_sk_present': zk_sk_store.ZkActiveSkVault.current() != null,
      'active_sk_vault_match':
          zk_sk_store.ZkActiveSkVault.currentVaultId() == vaultId,
      'has_vault_name': _nonEmptyTrimmed(app.vaultName) != null,
      'has_last_vault_name': _nonEmptyTrimmed(app.lastVaultName) != null,
      'has_vault_handle': _nonEmptyTrimmed(app.vaultHandle) != null,
    });

    // Resolve the beneficiary's local X25519 key before fetching the
    // encrypted package. Wrong PINs and missing/corrupt local keys
    // fail closed without asking the backend for ciphertext.
    InheritanceRevealLocalKeyResult localKey;
    try {
      localKey = await resolveInheritanceRevealLocalKey(
        vaultId: vaultId,
        pin: pin,
        cachedPinMatches: _inheritanceCachedPinMatches,
        unlockWithPin: (candidatePin) => app.verifyPin(
          candidatePin,
          restoreZkSessionKeys: true,
        ),
        currentSk: () => _activeInheritanceSkForVault(vaultId),
        currentSkVaultId: zk_sk_store.ZkActiveSkVault.currentVaultId,
        rehydrateSkWithPin: (candidatePin) => _rehydrateInheritanceSkVault(
          app: app,
          expectedVaultId: vaultId,
          pin: candidatePin,
        ),
      );
    } catch (e) {
      if (app.handleApiException(e)) return;
      inheritanceRevealDiag('local_key_exception', {
        'vault_fpr': inheritanceRevealIdFingerprint(vaultId),
        'exception_type': e.runtimeType.toString(),
      });
      vlog('inheritance.reveal.local_key_failed', {
        'exception_type': e.runtimeType.toString(),
      });
      _showSnack(
        'Could not unlock inherited credentials on this device. '
        'Enter your PIN again to continue.',
      );
      return;
    }
    inheritanceRevealDiag('local_key_result', {
      'vault_fpr': inheritanceRevealIdFingerprint(vaultId),
      'status': localKey.status.name,
      'reason': localKey.reason,
    });
    switch (localKey.status) {
      case InheritanceRevealLocalKeyStatus.invalidPin:
        _showSnack('PIN did not match. Try again.');
        return;
      case InheritanceRevealLocalKeyStatus.missingLocalKey:
        ZkRepairResult? repair;
        try {
          repair = await _repairInheritanceZkAfterPin(
            app: app,
            vaultId: vaultId,
            pin: pin,
          );
        } catch (e) {
          if (app.handleApiException(e)) return;
          inheritanceRevealDiag('repair_exception', {
            'vault_fpr': inheritanceRevealIdFingerprint(vaultId),
            'exception_type': e.runtimeType.toString(),
          });
        }
        if (repair == null) {
          _showSnack(
            'Could not restore this device\'s inheritance key. '
            'Unlock this beneficiary vault with your PIN, then try Reveal again.',
          );
          return;
        }
        if (repair.requiresOwnerReencryption) {
          _showSnack(
            'This device could not recover the old inheritance key. '
            'I repaired this beneficiary vault with a new key, but the owner '
            'must update the saved credentials before you can reveal them.',
          );
          await _loadInheritances();
          await _loadBeneficiaries();
          return;
        }
        localKey = InheritanceRevealLocalKeyResult.ready(
          repair.skVaultPrivate,
          reason: 'repair_preserved_sk_ready',
        );
        break;
      case InheritanceRevealLocalKeyStatus.ready:
        break;
    }

    if (localKey.skVault != null &&
        (localKey.reason == 'active_sk_ready' ||
            localKey.reason == 'active_sk_ready_after_rehydrate')) {
      try {
        final repair = await _repairInheritanceZkAfterPin(
          app: app,
          vaultId: vaultId,
          pin: pin,
          existingSkVault: localKey.skVault,
        );
        if (repair != null && repair.preservedExistingKey) {
          localKey = InheritanceRevealLocalKeyResult.ready(
            repair.skVaultPrivate,
            reason: 'repair_preserved_existing_sk',
          );
        }
      } catch (e) {
        inheritanceRevealDiag('repair_preserve_failed_non_blocking', {
          'vault_fpr': inheritanceRevealIdFingerprint(vaultId),
          'exception_type': e.runtimeType.toString(),
        });
      }
    }

    // 2. Load the wrapped package.
    final token = app.sessionToken;
    if (token == null) return;
    Map<String, dynamic> pkg;
    try {
      pkg = await VaultAIClient(baseUrl: backendBaseUrl)
          .retrieveInheritanceCredentials(
        linkId: linkId,
        authToken: token,
      );
    } catch (e) {
      vlog('inheritance.reveal.retrieve_failed', {'error': e.toString()});
      if (app.handleApiException(e)) return;
      _showSnack(
        'Could not fetch credentials.\nReference: INH-RETRIEVE-001',
      );
      return;
    }

    if (pkg['crypto_version'] == inh_mvk.inheritanceMvkCryptoVersion) {
      await _beneficiaryImportPrivateItems(
        linkId: linkId,
        token: token,
        beneficiaryVaultId: vaultId,
        beneficiarySk: localKey.skVault!,
        package: pkg,
      );
      await _loadInheritances();
      return;
    }

    // 3. Stage-complete decrypt.
    //
    // 2026-07-23: reveal now runs entirely inside
    // ``revealInheritanceCredentialsStaged``. Every one of the nine
    // decrypt stages is separately wrapped so any failure surfaces
    // as ``InheritanceRevealStageException(stage: <NAME>)``. The
    // defensive outer catch below guarantees that ANYTHING that
    // escapes gets a stage of ``UNSTAGED_UNKNOWN`` — the operator
    // will never see ``stage=None`` again.
    inh_cred.DecryptedInheritanceCredentials? decrypted;
    Object? stagedError;
    StackTrace? stagedStack;
    try {
      decrypted = await inh_cred.revealInheritanceCredentialsStaged(
        beneficiarySkVault: localKey.skVault!,
        rawPackage: pkg,
      );
    } catch (e, st) {
      // Anything that isn't already staged (should be nothing) gets
      // wrapped as UNSTAGED_UNKNOWN. If we ever see this stage in
      // production logs it means the wrapper has a hole to fix.
      if (e is inh_cred.InheritanceRevealStageException) {
        stagedError = e;
      } else {
        stagedError = inh_cred.InheritanceRevealStageException(
          stage: inh_cred.kRevealStageUnstagedUnknown,
          cause: e,
          causeStackTrace: st,
        );
      }
      stagedStack = st;
    }

    if (stagedError != null) {
      final ref = inh_classify.classifyRevealException(stagedError);
      final safeLens = inh_classify.safeLengthsFromRawPkg(pkg);
      final category = inh_classify.revealCategoryFor(ref);
      vlog('inheritance.reveal.decrypt_failed', {
        'ref': ref,
        // 2026-07-23: stage is guaranteed non-null. If the staged
        // wrapper somehow missed a code path, we surface the
        // ``kRevealStageUnstagedUnknown`` sentinel — never
        // ``stage=None``.
        'stage': inh_classify.revealStageOf(stagedError) ??
            inh_cred.kRevealStageUnstagedUnknown,
        'link_id': linkId,
        'exception_type': stagedError.runtimeType.toString(),
      });
      unawaited(VaultAIClient(baseUrl: backendBaseUrl)
          .postInheritanceClientDiagnostic(
        authToken: token,
        body: {
          'area': 'reveal',
          'reference_code': ref,
          'stage': inh_classify.revealStageOf(stagedError) ??
              inh_cred.kRevealStageUnstagedUnknown,
          'link_id': linkId,
          'exception_type': stagedError.runtimeType.toString(),
          'category': category,
          'crypto_version': safeLens['crypto_version'],
          'encrypted_payload_len': safeLens['encrypted_payload_len'],
          'payload_nonce_len': safeLens['payload_nonce_len'],
          'wrapped_key_len': safeLens['wrapped_key_len'],
          'wrapping_ephemeral_pk_len': safeLens['wrapping_ephemeral_pk_len'],
          'wrapping_nonce_len': safeLens['wrapping_nonce_len'],
          'active_sk_present': true,
          // sk_len is 32 for every ZK-adopted account (X25519 seed).
          // We report the SPEC value here rather than re-extracting
          // the sk bytes just to measure them — the LOAD_SECRET_KEY
          // stage already length-checks the actual seed.
          'active_sk_len': inh_cred.kExpectedSkVaultLen,
          // Expected wire lengths per crypto_version=1 so the
          // operator can compare actual vs expected inline.
          ...inh_classify.expectedLengthsForCryptoVersionOne(),
        },
      ));
      // stagedStack is captured for local `flutter run` debugging
      // only. It never leaves the device — stack traces on Web
      // include minified symbol names but can still identify user
      // code paths, so nothing is wired to the diagnostic body
      // beyond the safe fields above.
      // ignore: unnecessary_null_comparison
      final _ = stagedStack;
      _showSnack(
        '${inh_classify.userMessageForReveal(ref)}\n'
        'Reference: $ref',
      );
      return;
    }

    if (!mounted) return;
    await _showRevealedCredentialsDialog(
      passerLabel: passerLabel,
      username: decrypted!.username,
      pin: decrypted.pin,
      linkId: linkId,
      token: token,
    );
    await _loadInheritances();
  }

  Future<void> _beneficiaryImportPrivateItems({
    required int linkId,
    required String token,
    required String beneficiaryVaultId,
    required SecretKey beneficiarySk,
    required Map<String, dynamic> package,
  }) async {
    final app = context.read<AppState>();
    final beneficiaryMvk = zk_mvk_store.ZkActiveMvk.current();
    if (!kEnableZkBeneficiaryV2Pairing || beneficiaryMvk == null ||
        zk_mvk_store.ZkActiveMvk.currentVaultId() != beneficiaryVaultId) {
      _showSnack('Private vault import is unavailable.');
      return;
    }
    bool accessCurrent() => app.sessionToken == token &&
        app.vaultId == beneficiaryVaultId &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == beneficiaryVaultId &&
        identical(zk_mvk_store.ZkActiveMvk.current(), beneficiaryMvk);
    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final newItems = await inh_import.importReleasedV2SavedItems(
        linkId: linkId,
        beneficiaryPrivateKey: beneficiarySk,
        releasedPackage: package,
        fetchExport: (id) => client.getReleasedInheritanceV2VaultItems(
          linkId: id, authToken: token,
        ),
        listBeneficiaryItems: () =>
            client.listZkVaultItemsOnly(authToken: token),
        writeBeneficiaryItem: (item, title, payload) =>
            client.tryZkVaultItemCiphertextUpsert(
          baseUrl: backendBaseUrl,
          authToken: token,
          itemType: item.itemType,
          service: title,
          payload: payload,
        ),
        accessIsCurrent: accessCurrent,
      );
      _showSnack(newItems == 0
          ? 'Inherited saved items are already in your vault.'
          : '$newItems inherited saved item${newItems == 1 ? '' : 's'} imported.');
    } catch (e) {
      if (app.handleApiException(e)) return;
      _showSnack('Private saved-item import paused. Try again later.');
    }
  }

  Future<bool?> _inheritanceCachedPinMatches(String pin) async {
    try {
      final cached = await _VaultCrypto.currentPinOrThrow();
      final matches =
          cached.length == pin.length && _constantTimeStringEquals(cached, pin);
      inheritanceRevealDiag(matches ? 'pin_cache_match' : 'pin_cache_mismatch');
      return matches;
    } catch (_) {
      inheritanceRevealDiag('pin_cache_absent');
      return null;
    }
  }

  SecretKey? _activeInheritanceSkForVault(String vaultId) {
    if (zk_sk_store.ZkActiveSkVault.currentVaultId() != vaultId) {
      return null;
    }
    return zk_sk_store.ZkActiveSkVault.current();
  }

  Future<SecretKey> _inheritanceRepairMvkFor({
    required String vaultId,
  }) async {
    final activeMvk = zk_mvk_store.ZkActiveMvk.current();
    if (activeMvk != null &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId) {
      return activeMvk;
    }
    final activeContext = VaultCryptoRegistry.current;
    if (activeContext != null && activeContext.vaultId == vaultId) {
      return activeContext.key;
    }
    if (_VaultCrypto._activeVaultId == vaultId) {
      return _VaultCrypto._requireActiveKey();
    }
    throw const InvalidVaultUnlockException();
  }

  Future<ZkRepairResult?> _repairInheritanceZkAfterPin({
    required AppState app,
    required String vaultId,
    required String pin,
    SecretKey? existingSkVault,
  }) async {
    final pinVerified = await app.verifyPin(
      pin,
      restoreZkSessionKeys: false,
    );
    if (!pinVerified) {
      inheritanceRevealDiag('repair_pin_rejected', {
        'vault_fpr': inheritanceRevealIdFingerprint(vaultId),
      });
      return null;
    }
    final token = app.sessionToken;
    final handle = _nonEmptyTrimmed(app.vaultHandle);
    if (token == null || token.isEmpty || handle == null) {
      inheritanceRevealDiag('repair_missing_session_or_handle', {
        'vault_fpr': inheritanceRevealIdFingerprint(vaultId),
        'has_token': token != null && token.isNotEmpty,
        'has_vault_handle': handle != null,
      });
      return null;
    }
    final mvk = await _inheritanceRepairMvkFor(vaultId: vaultId);
    final display = _nonEmptyTrimmed(app.displayName) ??
        _nonEmptyTrimmed(app.vaultName) ??
        _nonEmptyTrimmed(app.lastVaultName) ??
        'Svaultai';
    final repair = await ZkAuthService(_zkHttpPost).repairVaultOpaqueRecord(
      vaultHandle: handle,
      pin: pin,
      mvk: mvk,
      displayName: display,
      currentSessionToken: token,
      existingSkVaultPrivate: existingSkVault,
    );
    if (repair.vaultId != vaultId) {
      inheritanceRevealDiag('repair_vault_mismatch', {
        'expected_vault_fpr': inheritanceRevealIdFingerprint(vaultId),
        'actual_vault_fpr': inheritanceRevealIdFingerprint(repair.vaultId),
      });
      return null;
    }
    zk_mvk_store.ZkActiveMvk.set(
      mvk: repair.mvk,
      vaultId: repair.vaultId,
      vaultHandle: repair.vaultHandle,
    );
    zk_sk_store.ZkActiveSkVault.set(
      skVault: repair.skVaultPrivate,
      vaultId: repair.vaultId,
    );
    inheritanceRevealDiag('repair_success', {
      'vault_fpr': inheritanceRevealIdFingerprint(vaultId),
      'branch': repair.branch,
      'requires_owner_reencryption': repair.requiresOwnerReencryption,
      'reencryption_required_count': repair.reencryptionRequiredCount,
    });
    return repair;
  }

  Future<SecretKey?> _rehydrateInheritanceSkVault({
    required AppState app,
    required String expectedVaultId,
    required String pin,
  }) async {
    final cachedAdoptedHandle = await legacy_adopt.readCachedVaultHandle();
    final loginId = selectInheritanceRevealLoginIdentifier(
      vaultName: app.vaultName,
      lastVaultName: app.lastVaultName,
      vaultHandle: _nonEmptyTrimmed(app.vaultHandle) ?? cachedAdoptedHandle,
    );
    if (!loginId.hasIdentifier) {
      inheritanceRevealDiag('rehydrate_no_identifier', {
        'expected_vault_fpr': inheritanceRevealIdFingerprint(expectedVaultId),
        'expected_role': 'beneficiary',
      });
      return null;
    }
    inheritanceRevealDiag('rehydrate_attempt', {
      'expected_vault_fpr': inheritanceRevealIdFingerprint(expectedVaultId),
      'expected_role': 'beneficiary',
      'id_source': loginId.source,
      'uses_handle': loginId.vaultHandle != null,
      'uses_name': loginId.vaultName != null,
    });

    String lastStep = 'begin';
    try {
      final zk = ZkAuthService(_zkHttpPost);
      final loginResult = await zk.loginVault(
        vaultName: loginId.vaultName,
        vaultHandle: loginId.vaultHandle,
        pin: pin,
        onStep: (step) => lastStep = step,
      );
      if (loginResult.vaultId != expectedVaultId) {
        inheritanceRevealDiag('rehydrate_vault_mismatch', {
          'expected_vault_fpr': inheritanceRevealIdFingerprint(expectedVaultId),
          'actual_vault_fpr':
              inheritanceRevealIdFingerprint(loginResult.vaultId),
          'expected_role': 'beneficiary',
          'id_source': loginId.source,
        });
        vlog('inheritance.reveal.rehydrate_vault_mismatch', {
          'expected_vault_fpr': inheritanceRevealIdFingerprint(expectedVaultId),
          'actual_vault_fpr':
              inheritanceRevealIdFingerprint(loginResult.vaultId),
        });
        return null;
      }

      final resolvedVaultName = _nonEmptyTrimmed(loginResult.vaultName) ??
          loginId.vaultName ??
          _nonEmptyTrimmed(app.vaultName) ??
          _nonEmptyTrimmed(app.lastVaultName) ??
          _nonEmptyTrimmed(loginResult.displayName) ??
          loginResult.vaultHandle;

      await app.setSession(
        token: loginResult.sessionToken,
        vaultIdValue: loginResult.vaultId,
        vaultNameValue: resolvedVaultName,
        vaultHandleValue: loginResult.vaultHandle,
        displayNameValue: loginResult.displayName,
        pinFreeLegacyItemRead: loginResult.pinFreeLegacyItemRead,
        pinFreeLegacyFileList: loginResult.pinFreeLegacyFileList,
        pinFreeLegacyFileDownload: loginResult.pinFreeLegacyFileDownload,
      );
      await _registerDeviceBestEffort(loginResult.sessionToken);
      await _autoConsumeInheritanceTokenIfPresent(
        loginResult.sessionToken,
        app,
      );

      if (kPrivateOnlyUnlockEnabled) {
        installZkPrivateOnlyUnlockKeys(
          app: app,
          origin: ZkPrivateUnlockOrigin.inheritance,
          sessionToken: loginResult.sessionToken,
          vaultId: loginResult.vaultId,
          vaultName: resolvedVaultName,
          vaultHandle: loginResult.vaultHandle,
          mvk: loginResult.mvk,
          skVault: loginResult.skVaultPrivate,
        );
      } else {
      _VaultCrypto._keyCache[
              _VaultCrypto._ck(loginResult.vaultId, resolvedVaultName)] =
          loginResult.mvk;
      _VaultCrypto._pinCache[
          _VaultCrypto._ck(loginResult.vaultId, resolvedVaultName)] = pin;
      _VaultCrypto.setActiveVault(
        vaultId: loginResult.vaultId,
        vaultName: resolvedVaultName,
      );
      zk_mvk_store.ZkActiveMvk.set(
        mvk: loginResult.mvk,
        vaultId: loginResult.vaultId,
        vaultHandle: loginResult.vaultHandle,
      );
      zk_sk_store.ZkActiveSkVault.set(
        skVault: loginResult.skVaultPrivate,
        vaultId: loginResult.vaultId,
      );

      try {
        final vaultMeta = await _API.getVaultMeta(
          vaultName: resolvedVaultName,
          authToken: loginResult.sessionToken,
        );
        final pinSalt = vaultMeta['pin_salt']?.toString();
        final iterations = (vaultMeta['kdf_iterations'] as num?)?.toInt();
        if (pinSalt != null && pinSalt.isNotEmpty && iterations != null) {
          await deriveAndInstallCryptoContext(
            vaultId: loginResult.vaultId,
            vaultName: resolvedVaultName,
            pin: pin,
            pinSaltBase64: pinSalt,
            iterations: iterations,
            source: 'inheritance_reveal_reauth',
          );
        }
      } catch (e) {
        vlog('inheritance.reveal.rehydrate_pbkdf2_failed', {
          'exception_type': e.runtimeType.toString(),
        });
      }
      }

      app.markUnlocked();
      inheritanceRevealDiag('rehydrate_success', {
        'vault_fpr': inheritanceRevealIdFingerprint(loginResult.vaultId),
        'expected_role': 'beneficiary',
        'id_source': loginId.source,
        'active_sk_present': zk_sk_store.ZkActiveSkVault.current() != null,
        'active_sk_vault_match':
            zk_sk_store.ZkActiveSkVault.currentVaultId() == expectedVaultId,
      });
      return loginResult.skVaultPrivate;
    } on OpaqueAuthenticationFailed catch (e) {
      inheritanceRevealDiag('rehydrate_opaque_failed', {
        'stage': e.stage,
        'last_step': lastStep,
        'expected_role': 'beneficiary',
        'id_source': loginId.source,
      });
      vlog('inheritance.reveal.rehydrate_opaque_failed', {
        'stage': e.stage,
        'last_step': lastStep,
      });
      return null;
    } catch (e) {
      inheritanceRevealDiag('rehydrate_failed', {
        'exception_type': e.runtimeType.toString(),
        'last_step': lastStep,
        'expected_role': 'beneficiary',
        'id_source': loginId.source,
      });
      vlog('inheritance.reveal.rehydrate_failed', {
        'exception_type': e.runtimeType.toString(),
        'last_step': lastStep,
      });
      return null;
    }
  }

  Future<String?> _promptForReauthPin({required String title}) async {
    final ctrl = TextEditingController();
    final formKey = GlobalKey<FormState>();
    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dCtx) => AlertDialog(
        backgroundColor: VaultColors.surfaceElevated,
        title: Text(title),
        content: Form(
          key: formKey,
          child: TextFormField(
            key: const Key('inheritance_reveal_reauth_pin_field'),
            controller: ctrl,
            autofillHints: kIsWeb ? null : const <String>[],
            obscureText: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              hintText: 'Enter your Svaultai PIN',
              isDense: true,
            ),
            validator: (v) =>
                (v == null || v.trim().length < 4) ? 'PIN is too short' : null,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dCtx, null),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (!(formKey.currentState?.validate() ?? false)) return;
              final pin = ctrl.text.trim();
              ctrl.clear();
              Navigator.pop(dCtx, pin);
            },
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    ctrl.clear();
    ctrl.dispose();
    return result;
  }

  Future<void> _showRevealedCredentialsDialog({
    required String passerLabel,
    required String username,
    required String pin,
    required int linkId,
    required String token,
  }) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dCtx) => AlertDialog(
        key: const Key('inheritance_revealed_dialog'),
        backgroundColor: VaultColors.surfaceElevated,
        title: Text('Inherited Svaultai login: $passerLabel'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'These credentials provide access to the owner\'s '
                'original Svaultai account. Keep them private.',
                style: TextStyle(
                  color: Color(0xFFFFA726),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'Username',
                style: TextStyle(color: VaultColors.textSecondary, fontSize: 12),
              ),
              SelectableText(
                username,
                key: const Key('inheritance_revealed_username'),
                style: const TextStyle(fontSize: 16),
              ),
              const SizedBox(height: 12),
              const Text(
                'PIN',
                style: TextStyle(color: VaultColors.textSecondary, fontSize: 12),
              ),
              SelectableText(
                pin,
                key: const Key('inheritance_revealed_pin'),
                style: const TextStyle(fontSize: 16, fontFeatures: [
                  FontFeature.tabularFigures(),
                ]),
              ),
              const SizedBox(height: 14),
              const Text(
                'Clipboard contents may be accessible to other apps. '
                'Copy carefully.',
                style: TextStyle(color: VaultColors.textSecondary, fontSize: 11),
              ),
            ],
          ),
        ),
        actions: [
          OutlinedButton.icon(
            key: const Key('inheritance_revealed_copy_username'),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: username));
              _showSnack('Username copied');
            },
            icon: const Icon(Icons.copy, size: 18),
            label: const Text('Copy username'),
          ),
          OutlinedButton.icon(
            key: const Key('inheritance_revealed_copy_pin'),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: pin));
              _showSnack('PIN copied');
            },
            icon: const Icon(Icons.copy, size: 18),
            label: const Text('Copy PIN'),
          ),
          FilledButton.icon(
            key: const Key('inheritance_revealed_continue'),
            onPressed: () async {
              Navigator.pop(dCtx);
              await _beneficiaryContinueToInheritedAccount(
                linkId: linkId,
                authToken: token,
              );
            },
            icon: const Icon(Icons.login),
            label: const Text('Continue to inherited account'),
          ),
        ],
      ),
    );
    // Best-effort: clear the clipboard after 60 s. Not all platforms
    // honor this; log it and move on. We intentionally do NOT claim
    // 100% clipboard clearing.
    Future.delayed(const Duration(seconds: 60), () async {
      try {
        await Clipboard.setData(const ClipboardData(text: ''));
      } catch (_) {}
    });
  }

  Future<void> _beneficiaryContinueToInheritedAccount({
    required int linkId,
    required String authToken,
  }) async {
    // Fire a one-time inheritance-scoped device enrollment token so
    // the very next login on the inherited account can convert this
    // device from pending → trusted automatically. The token is
    // held in ``AppState.pendingInheritanceDeviceToken`` and consumed
    // by ``_autoConsumeInheritanceTokenIfPresent`` immediately after
    // the next successful login (see the register+consume pair at
    // every login site).
    try {
      final resp = await VaultAIClient(baseUrl: backendBaseUrl)
          .authorizeInheritanceDevice(
        linkId: linkId,
        authToken: authToken,
      );
      final token = resp['token']?.toString();
      if (token != null && token.isNotEmpty) {
        final app = context.read<AppState>();
        app.pendingInheritanceDeviceToken = token;
      }
    } catch (e) {
      vlog('inheritance.device.authorize.failed', {'error': e.toString()});
    }
    _showSnack(
      'Sign in with the inherited username and PIN — this device '
      'will be enrolled automatically.',
    );
  }

  Widget _buildInheritanceSection(bool isMobile) {
    if (!_inheritanceLoadedOnce) {
      _inheritanceLoadedOnce = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _loadBeneficiaries();
        _loadInheritances();
      });
    }

    String statusLabel(Map<String, dynamic> row) {
      final status = (row['status'] ?? '').toString();
      switch (status) {
        case 'pairing_pending':
          return 'Awaiting beneficiary';
        case 'linked':
          return 'Linked';
        case 'transfer_pending':
          return 'Transfer pending (30-day countdown)';
        case 'transferred':
          return 'Transferred';
        case 'cancelled':
          return 'Cancelled';
        default:
          return status;
      }
    }

    Color statusColor(String status) {
      switch (status) {
        case 'pairing_pending':
          return Colors.amber;
        case 'linked':
          return VaultColors.accent;
        case 'transfer_pending':
          return Colors.orange;
        case 'transferred':
          return Colors.blueAccent;
        default:
          return VaultColors.textSecondary;
      }
    }

    final _vrInh = VaultResponsive.of(context);
    return SingleChildScrollView(
      padding: EdgeInsets.all(_vrInh.pageHorizontalPadding),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: EdgeInsets.all(_vrInh.isMobile ? 16 : 24),
                decoration: BoxDecoration(
                  color: VaultColors.surfaceElevated,
                  borderRadius:
                      BorderRadius.circular(_vrInh.isMobile ? 18 : 24),
                  border: Border.all(color: Colors.white10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(AppLocalizations.of(context).inheritanceTitle,
                        style: TextStyle(
                          fontSize: _vrInh.headingXlSize,
                          fontWeight: FontWeight.w800,
                        )),
                    SizedBox(height: _vrInh.isMobile ? 6 : 8),
                    Text(
                      'Designate who can inherit this vault if you can no longer access '
                      'it, and view vaults you\'re set up to inherit.',
                      style: TextStyle(
                        color: VaultColors.textSecondary,
                        fontSize: _vrInh.isMobile ? 13 : 15,
                        height: 1.5,
                      ),
                    ),
                    if (context.watch<AppState>().availableVaults.length >
                        1) ...[
                      SizedBox(height: _vrInh.isMobile ? 10 : 14),
                      _VaultSwitcher(),
                    ],
                  ],
                ),
              ),
              SizedBox(height: _vrInh.sectionSpacing),
              Container(
                padding: EdgeInsets.all(_vrInh.cardInsetPadding),
                decoration: BoxDecoration(
                  color: VaultColors.surfaceElevated,
                  borderRadius:
                      BorderRadius.circular(_vrInh.isMobile ? 16 : 20),
                  border: Border.all(color: Colors.white10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ResponsiveActionBar(
                      heading: const Text(
                        'People I\'ve added',
                        style: TextStyle(
                            fontSize: 18, fontWeight: FontWeight.w700),
                      ),
                      actions: [
                        OutlinedButton.icon(
                          key: const Key('inheritance_refresh_button'),
                          onPressed: _loadBeneficiaries,
                          icon: const Icon(Icons.refresh, size: 18),
                          label: Text(
                            AppLocalizations.of(context).commonRefresh,
                          ),
                        ),
                        FilledButton.icon(
                          key: const Key('inheritance_add_beneficiary_button'),
                          onPressed: _showAddBeneficiaryDialog,
                          icon: const Icon(Icons.person_add_alt_1, size: 18),
                          label: Text(
                            AppLocalizations.of(context)
                                .inheritanceAddBeneficiary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    if (loadingBeneficiaries)
                      const Center(
                          child: Padding(
                        padding: EdgeInsets.all(20),
                        child: CircularProgressIndicator(),
                      ))
                    else if (beneficiaries.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Text(
                          'No beneficiaries yet. Click "Add beneficiary" to generate a pairing code.',
                          style:
                              TextStyle(color: VaultColors.textSecondary, fontSize: 14),
                        ),
                      )
                    else
                      ...beneficiaries.map((b) {
                        final hasStoredLabel = b['has_stored_label'] == true;
                        final label = (b['label'] ??
                                (hasStoredLabel
                                    ? 'Encrypted label unavailable'
                                    : 'Unnamed'))
                            .toString();
                        final status = (b['status'] ?? '').toString();
                        final id = (b['id'] as num?)?.toInt() ?? 0;
                        final executesAt =
                            b['transfer_executes_at']?.toString();
                        final isTransferPending = status == 'transfer_pending';
                        final isLinked = b['is_linked'] == true;
                        final isZkV2 = b['zk_pairing_v2'] == true;
                        final credentialsSaved = b['credentials_saved'] == true;
                        final credentialUpdatedAt =
                            b['credential_updated_at']?.toString();
                        // Phase 2 release-flow state — authoritative
                        // source is beneficiary_links.pairing_state
                        // from the server. The legacy transfer flow
                        // is hidden once the new escrow has produced
                        // any release-flow signal.
                        final pairingState =
                            (b['pairing_state'] ?? 'paired_no_credentials')
                                .toString();
                        final needsReencryption =
                            pairingState == 'needs_reencryption';
                        final cooldownEndsAt =
                            b['cooldown_ends_at']?.toString();
                        final accessRequested =
                            pairingState == 'cooldown_active' ||
                                pairingState == 'claimable';
                        final approved = pairingState == 'approved';
                        final released = pairingState == 'released';
                        final hideLegacyTransfer = isZkV2 ||
                            credentialsSaved ||
                            accessRequested ||
                            approved ||
                            released;
                        return Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: isTransferPending
                                ? Colors.orange.withValues(alpha: 0.08)
                                : VaultColors.surface,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                                color: isTransferPending
                                    ? Colors.orange
                                    : Colors.white10),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(label,
                                            style: const TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w700)),
                                        const SizedBox(height: 4),
                                        Text(
                                          statusLabel(b),
                                          style: TextStyle(
                                              color: statusColor(status),
                                              fontSize: 12),
                                        ),
                                        if (isTransferPending &&
                                            executesAt != null) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            _formatCountdown(executesAt),
                                            style: const TextStyle(
                                                color: Colors.orange,
                                                fontSize: 11),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  if (isTransferPending && !hideLegacyTransfer)
                                    FilledButton.icon(
                                      onPressed: () =>
                                          _cancelTransfer(id, label),
                                      style: FilledButton.styleFrom(
                                          backgroundColor: Colors.orange),
                                      icon: const Icon(Icons.cancel_outlined,
                                          size: 18),
                                      label: Text(
                                        AppLocalizations.of(context)
                                            .inheritanceCancelTransfer,
                                      ),
                                    ),
                                  IconButton(
                                    tooltip: 'Remove',
                                    onPressed: () =>
                                        _deleteBeneficiary(id, label),
                                    icon: const Icon(Icons.delete_outline,
                                        color: Colors.redAccent),
                                  ),
                                ],
                              ),
                              if (kEnableZkPendingBeneficiaryUpgrade &&
                                  pendingBeneficiaryInvitationCanUpgrade(b)) ...[
                                const SizedBox(height: 8),
                                OutlinedButton.icon(
                                  key: Key('upgrade_pending_beneficiary_$id'),
                                  onPressed: _upgradingPendingBeneficiaryIds
                                          .contains(id)
                                      ? null
                                      : () => _upgradePendingBeneficiary(
                                          id,
                                          b['label'] is String
                                              ? (b['label'] as String).trim()
                                              : null),
                                  icon: const Icon(Icons.security_rounded,
                                      size: 16),
                                  label: Text(_upgradingPendingBeneficiaryIds
                                          .contains(id)
                                      ? 'Upgrading…'
                                      : 'Upgrade invitation'),
                                ),
                              ],
                              if (isLinked) ...[
                                if (kEnableLinkedOldInheritancePrepare &&
                                    !isZkV2 && credentialsSaved &&
                                    pairingState == 'credentials_saved' &&
                                    _privateBeneficiarySession(
                                        context.read<AppState>(),
                                        context.read<AppState>().sessionToken ?? ''))
                                  OutlinedButton.icon(
                                    key: Key('inheritance_linked_prepare_$id'),
                                    onPressed: () =>
                                        _prepareLinkedOldPrivateAccess(
                                      linkId: id,
                                      beneficiaryLabel: label,
                                    ),
                                    icon: const Icon(Icons.security_outlined,
                                        size: 18),
                                    label: const Text('Prepare private copy'),
                                  ),
                                const SizedBox(height: 10),
                                Container(
                                  key: Key('inheritance_credentials_row_$id'),
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: VaultColors.surfaceElevated,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: Colors.white10),
                                  ),
                                  child: Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            needsReencryption
                                                ? Icons.warning_amber_outlined
                                                : credentialsSaved
                                                    ? Icons.lock_outline
                                                    : Icons.lock_open_outlined,
                                            size: 16,
                                            color: needsReencryption
                                                ? Colors.orange
                                                : credentialsSaved
                                                    ? VaultColors.severityOk
                                                    : VaultColors.textSecondary,
                                          ),
                                          const SizedBox(width: 6),
                                          Text(
                                            needsReencryption
                                                ? (isZkV2 ? 'Saved-item inheritance: Needs update' : 'Inheritance credentials: Needs update')
                                                : credentialsSaved
                                                    ? (isZkV2 ? 'Saved-item inheritance: Prepared' : 'Inheritance credentials: Saved')
                                                    : (isZkV2 ? 'Saved-item inheritance: Not prepared' : 'Inheritance credentials: Not saved'),
                                            style: TextStyle(
                                              color: needsReencryption
                                                  ? Colors.orange
                                                  : credentialsSaved
                                                      ? VaultColors.severityOk
                                                      : VaultColors.textSecondary,
                                              fontSize: 12,
                                            ),
                                          ),
                                          if (credentialsSaved &&
                                              credentialUpdatedAt != null &&
                                              credentialUpdatedAt
                                                  .isNotEmpty) ...[
                                            const SizedBox(width: 6),
                                            Text(
                                              '• Updated ${_shortDateFromIso(credentialUpdatedAt)}',
                                              style: const TextStyle(
                                                color: VaultColors.textTertiary,
                                                fontSize: 11,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                      if (!credentialsSaved)
                                        FilledButton.icon(
                                          key: Key(
                                              'inheritance_add_credentials_$id'),
                                          onPressed: () =>
                                              _showInheritanceCredentialsDialog(
                                            linkId: id,
                                            beneficiaryLabel: label,
                                            isUpdate: false,
                                            isZkV2: isZkV2,
                                          ),
                                          icon: const Icon(
                                              Icons.add_moderator_outlined,
                                              size: 18),
                                          label: Text(isZkV2 ? 'Prepare access' : 'Add credentials'),
                                        )
                                      else ...[
                                        OutlinedButton.icon(
                                          key: Key(
                                              'inheritance_update_credentials_$id'),
                                          onPressed: () =>
                                              _showInheritanceCredentialsDialog(
                                            linkId: id,
                                            beneficiaryLabel: label,
                                            isUpdate: true,
                                            isZkV2: isZkV2,
                                          ),
                                          icon: const Icon(Icons.edit_outlined,
                                              size: 18),
                                          label: Text(needsReencryption
                                              ? (isZkV2 ? 'Re-prepare access' : 'Re-save credentials')
                                              : (isZkV2 ? 'Update access' : 'Update credentials')),
                                        ),
                                        OutlinedButton.icon(
                                          key: Key(
                                              'inheritance_delete_credentials_$id'),
                                          onPressed: () =>
                                              _deleteInheritanceCredentials(
                                            linkId: id,
                                            beneficiaryLabel: label,
                                            isZkV2: isZkV2,
                                          ),
                                          icon: const Icon(
                                              Icons.lock_open_outlined,
                                              size: 18,
                                              color: Colors.redAccent),
                                          label: Text(
                                            isZkV2 ? 'Remove saved-item access' : 'Delete credentials',
                                            style: const TextStyle(
                                                color: Colors.redAccent),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                // Phase 2: owner-side release actions.
                                if (accessRequested) ...[
                                  const SizedBox(height: 10),
                                  Container(
                                    key: Key(
                                        'inheritance_owner_release_row_$id'),
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF2A211E),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                          color: Colors.orange
                                              .withValues(alpha: 0.4)),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const Text(
                                          'Access requested',
                                          style: TextStyle(
                                            color: Color(0xFFFFA726),
                                            fontWeight: FontWeight.w700,
                                            fontSize: 13,
                                          ),
                                        ),
                                        if (cooldownEndsAt != null) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            'No-response countdown: '
                                            '${_formatCountdown(cooldownEndsAt)}',
                                            style: const TextStyle(
                                              color: VaultColors.textSecondary,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ],
                                        const SizedBox(height: 8),
                                        Wrap(
                                          spacing: 8,
                                          runSpacing: 6,
                                          children: [
                                            FilledButton.icon(
                                              key: Key(
                                                  'inheritance_owner_approve_$id'),
                                              onPressed: () =>
                                                  _ownerApproveInheritance(
                                                linkId: id,
                                                beneficiaryLabel: label,
                                              ),
                                              icon: const Icon(Icons.check,
                                                  size: 18),
                                              label: const Text('Approve now'),
                                            ),
                                            OutlinedButton.icon(
                                              key: Key(
                                                  'inheritance_owner_reject_$id'),
                                              onPressed: () =>
                                                  _ownerRejectInheritance(
                                                linkId: id,
                                                beneficiaryLabel: label,
                                              ),
                                              icon: const Icon(Icons.close,
                                                  size: 18,
                                                  color: Colors.redAccent),
                                              label: const Text(
                                                'Reject request',
                                                style: TextStyle(
                                                    color: Colors.redAccent),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ] else if (approved || released) ...[
                                  const SizedBox(height: 8),
                                  Text(
                                    released
                                        ? 'Access released'
                                        : 'Access approved',
                                    key: Key(
                                        'inheritance_owner_release_state_$id'),
                                    style: const TextStyle(
                                      color: VaultColors.severityOk,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ],
                            ],
                          ),
                        );
                      }),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: EdgeInsets.all(_vrInh.cardInsetPadding),
                decoration: BoxDecoration(
                  color: VaultColors.surfaceElevated,
                  borderRadius:
                      BorderRadius.circular(_vrInh.isMobile ? 16 : 20),
                  border: Border.all(color: Colors.white10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Same responsive pattern as "People I've added" above.
                    // On < 600dp the heading renders full-width and the
                    // buttons wrap below, so "Vaults I'll inherit" never gets
                    // squeezed into a one-char-per-line column.
                    ResponsiveActionBar(
                      heading: const Text(
                        'Vaults I\'ll inherit',
                        key: Key('inheritance_vaults_ill_inherit_heading'),
                        style: TextStyle(
                            fontSize: 18, fontWeight: FontWeight.w700),
                      ),
                      actions: [
                        OutlinedButton.icon(
                          key: const Key(
                              'inheritance_refresh_inheritances_button'),
                          onPressed: _loadInheritances,
                          icon: const Icon(Icons.refresh, size: 18),
                          label: Text(
                            AppLocalizations.of(context).commonRefresh,
                          ),
                        ),
                        FilledButton.icon(
                          key: const Key('inheritance_enter_code_button'),
                          onPressed: _showEnterPairingCodeDialog,
                          icon: const Icon(Icons.vpn_key),
                          label: Text(
                            AppLocalizations.of(context).inheritanceEnterCode,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    if (loadingInheritances)
                      const Center(
                          child: Padding(
                        padding: EdgeInsets.all(20),
                        child: CircularProgressIndicator(),
                      ))
                    else if (inheritances.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Text(
                          'No inheritances. Use "Enter code" if someone shared a pairing code with you.',
                          style:
                              TextStyle(color: VaultColors.textSecondary, fontSize: 14),
                        ),
                      )
                    else
                      ...inheritances.map((i) {
                        // 2026-07-23: prefer the passer_label the owner
                        // originally typed. For ZK-created pairings
                        // that column is NULL on the server (the
                        // plaintext is encrypted under the OWNER's
                        // metadataKey and the beneficiary cannot
                        // decrypt it), so fall back to the owner's
                        // chosen vault_name. Only render 'Unknown'
                        // when the backend genuinely has no usable
                        // identity for either field.
                        final label = (i['passer_label'] ??
                                i['owner_vault_name'] ??
                                (i['zk_pairing_v2'] == true ? 'Private vault' : 'Unknown'))
                            .toString();
                        final status = (i['status'] ?? '').toString();
                        final isZkV2 = i['zk_pairing_v2'] == true;
                        final id = (i['id'] as num?)?.toInt() ?? 0;
                        final executesAt =
                            i['transfer_executes_at']?.toString();
                        final isLinked = status == 'linked';
                        final isPending = status == 'transfer_pending';
                        final readyToClaim = isPending &&
                            executesAt != null &&
                            DateTime.tryParse(executesAt)
                                    ?.isBefore(DateTime.now()) ==
                                true;

                        // Phase 2 escrow-flow state — authoritative
                        // source is the server's ``pairing_state``.
                        final pairingState =
                            (i['pairing_state'] ?? 'paired_no_credentials')
                                .toString();
                        final needsReencryption =
                            pairingState == 'needs_reencryption';
                        final credentialsSaved = i['credentials_saved'] == true;
                        final cooldownEndsAt =
                            i['cooldown_ends_at']?.toString();
                        final showRequest = credentialsSaved &&
                            pairingState == 'credentials_saved';
                        final showCancel = pairingState == 'cooldown_active';
                        final showClaim = pairingState == 'claimable' ||
                            (pairingState == 'cooldown_active' &&
                                cooldownEndsAt != null &&
                                (DateTime.tryParse(cooldownEndsAt)
                                        ?.isBefore(DateTime.now()) ==
                                    true));
                        final showReveal = pairingState == 'approved' ||
                            pairingState == 'released';
                        final showLegacyLinked = isLinked &&
                            i['zk_pairing_v2'] != true &&
                            !credentialsSaved &&
                            pairingState == 'paired_no_credentials';
                        final app = context.read<AppState>();
                        final legacyClaimBlocked =
                            _privateLegacyInheritanceUnavailable(
                                app.sessionToken ?? '');

                        return Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: showReveal
                                ? VaultColors.accent
                                    .withValues(alpha: 0.08)
                                : (showClaim || readyToClaim)
                                    ? VaultColors.accent
                                        .withValues(alpha: 0.08)
                                    : (showCancel || isPending)
                                        ? Colors.orange.withValues(alpha: 0.06)
                                        : VaultColors.surface,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                                color: showReveal
                                    ? VaultColors.accent
                                    : (showClaim || readyToClaim)
                                        ? VaultColors.accent
                                        : (showCancel || isPending)
                                            ? Colors.orange
                                            : Colors.white10),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(label,
                                            style: const TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w700)),
                                        const SizedBox(height: 4),
                                        Text(
                                          _beneficiaryStateLabel(
                                            pairingState: pairingState,
                                            credentialsSaved: credentialsSaved,
                                            legacyStatus: status,
                                          ),
                                          style: TextStyle(
                                              color: _beneficiaryStateColor(
                                                  pairingState),
                                              fontSize: 12),
                                        ),
                                        if (showCancel &&
                                            cooldownEndsAt != null) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            'No-response countdown: ${_formatCountdown(cooldownEndsAt)}',
                                            style: const TextStyle(
                                                color: VaultColors.textSecondary,
                                                fontSize: 11),
                                          ),
                                        ] else if (needsReencryption) ...[
                                          const SizedBox(height: 2),
                                          const Text(
                                            'The owner needs to update these credentials for your repaired vault key.',
                                            style: TextStyle(
                                                color: VaultColors.textSecondary,
                                                fontSize: 11),
                                          ),
                                        ] else if (isPending &&
                                            executesAt != null &&
                                            !showCancel) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            _formatCountdown(executesAt),
                                            style: TextStyle(
                                                color: readyToClaim
                                                    ? VaultColors.accent
                                                    : Colors.orange,
                                                fontSize: 11),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  if (kEnableLinkedOldInheritanceKeyCheck &&
                                      !isZkV2 && credentialsSaved &&
                                      _privateBeneficiarySession(
                                          app, app.sessionToken ?? ''))
                                    TextButton.icon(
                                      key: Key('inheritance_linked_keycheck_$id'),
                                      onPressed: () =>
                                          _beneficiaryVerifyLinkedOldKey(
                                        linkId: id,
                                        passerLabel: label,
                                      ),
                                      icon: const Icon(
                                          Icons.verified_user_outlined,
                                          size: 18),
                                      label: const Text('Check private key'),
                                    ),
                                  if (kEnableLinkedOldInheritanceItemImport &&
                                      !isZkV2 && credentialsSaved &&
                                      (pairingState == 'claimable' ||
                                          showReveal) &&
                                      _privateBeneficiarySession(
                                          app, app.sessionToken ?? ''))
                                    FilledButton.icon(
                                      key: Key('inheritance_linked_items_$id'),
                                      onPressed: () =>
                                          _beneficiaryCopyLinkedOldItems(
                                        linkId: id,
                                        passerLabel: label,
                                      ),
                                      icon: const Icon(Icons.copy_outlined,
                                          size: 18),
                                      label: const Text('Copy saved items'),
                                    ),
                                  if (kEnableLinkedOldInheritanceMemoryImport &&
                                      !isZkV2 &&
                                      credentialsSaved &&
                                      (pairingState == 'claimable' ||
                                          showReveal) &&
                                      _privateBeneficiarySession(
                                          app, app.sessionToken ?? ''))
                                    FilledButton.icon(
                                      key: Key('inheritance_linked_memory_$id'),
                                      onPressed: () =>
                                          _beneficiaryCopyLinkedOldMemories(
                                        linkId: id,
                                        passerLabel: label,
                                      ),
                                      icon: const Icon(
                                          Icons.auto_stories_outlined,
                                          size: 18),
                                      label: const Text('Copy Memory'),
                                    ),
                                  if (showRequest)
                                    FilledButton.icon(
                                      key: Key(
                                          'inheritance_beneficiary_request_$id'),
                                      onPressed: () =>
                                          _beneficiaryRequestAccess(
                                        linkId: id,
                                        passerLabel: label,
                                        isZkV2: isZkV2,
                                      ),
                                      icon: const Icon(Icons.lock_outline,
                                          size: 18),
                                      label: const Text('Request access'),
                                    ),
                                  if (showCancel)
                                    OutlinedButton.icon(
                                      key: Key(
                                          'inheritance_beneficiary_cancel_$id'),
                                      onPressed: () => _beneficiaryCancelAccess(
                                        linkId: id,
                                        passerLabel: label,
                                      ),
                                      icon: const Icon(Icons.cancel_outlined,
                                          size: 18),
                                      label: const Text('Cancel request'),
                                    ),
                                  if (showClaim && !showReveal)
                                    FilledButton.icon(
                                      key: Key(
                                          'inheritance_beneficiary_claim_$id'),
                                      onPressed: () => _beneficiaryClaimAccess(
                                        linkId: id,
                                        passerLabel: label,
                                      ),
                                      icon: const Icon(Icons.download_done,
                                          size: 18),
                                      label: Text(isZkV2 ? 'Claim and import' : 'Claim and reveal'),
                                    ),
                                  if (showReveal)
                                    FilledButton.icon(
                                      key: Key(
                                          'inheritance_beneficiary_reveal_$id'),
                                      onPressed: () =>
                                          _beneficiaryRevealCredentials(
                                        linkId: id,
                                        passerLabel: label,
                                      ),
                                      icon: const Icon(Icons.visibility,
                                          size: 18),
                                      label: Text(isZkV2
                                          ? 'Import saved items'
                                          : 'Reveal login credentials'),
                                    ),
                                  if (showLegacyLinked && !legacyClaimBlocked)
                                    FilledButton.icon(
                                      onPressed: () =>
                                          _requestTransfer(id, label),
                                      icon:
                                          const Icon(Icons.av_timer, size: 18),
                                      label: Text(
                                        AppLocalizations.of(context)
                                            .inheritanceRequestTransfer,
                                      ),
                                    ),
                                  if (readyToClaim &&
                                      i['zk_pairing_v2'] != true &&
                                      !credentialsSaved &&
                                      pairingState == 'paired_no_credentials' &&
                                      !legacyClaimBlocked)
                                    FilledButton.icon(
                                      onPressed: () =>
                                          _claimInheritance(id, label),
                                      icon: const Icon(Icons.move_to_inbox,
                                          size: 18),
                                      label: const Text('Claim'),
                                    ),
                                ],
                              ),
                              if (legacyClaimBlocked &&
                                  !isZkV2 &&
                                  !credentialsSaved &&
                                  pairingState == 'paired_no_credentials' &&
                                  (isLinked || isPending)) ...[
                                const SizedBox(height: 8),
                                const Text(
                                  'This older inheritance link cannot be claimed with private access. '
                                  'The original vault data remains saved. '
                                  'A new private link can share supported saved items; '
                                  'files and other content are not transferable yet.',
                                  style: TextStyle(
                                    color: VaultColors.textSecondary,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                              if (isZkV2 ||
                                  (kEnableLinkedOldInheritanceKeyCheck &&
                                      !isZkV2 && credentialsSaved &&
                                      _privateBeneficiarySession(
                                          app, app.sessionToken ?? '')))
                                TextButton.icon(
                                  onPressed: _showBeneficiaryKeyFingerprint,
                                  icon: const Icon(Icons.verified_user_outlined, size: 16),
                                  label: const Text('Show my key fingerprint'),
                                ),
                            ],
                          ),
                        );
                      }),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSettingsSection(bool isMobile) {
    final app = context.watch<AppState>();
    final l = AppLocalizations.of(context);
    final used = app.storageUsedBytes;

    final limit = app.effectiveStorageLimitBytes;
    final progress = limit == 0 ? 0.0 : min(1.0, used / limit);

    return SingleChildScrollView(
      padding: EdgeInsets.all(isMobile ? 12 : 20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: Container(
            width: double.infinity,
            padding: EdgeInsets.all(
                MediaQuery.of(context).size.width < 600 ? 16 : 24),
            decoration: BoxDecoration(
              color: VaultColors.surfaceElevated,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: Colors.white10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l.settingsTitle,
                  style: TextStyle(
                      fontSize: vrHeadline(context),
                      fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 10),
                Text(
                  l.settingsSubtitle,
                  style: const TextStyle(
                    color: VaultColors.textSecondary,
                    fontSize: 15,
                    height: 1.6,
                  ),
                ),
                const SizedBox(height: 24),
                const LanguageCard(),
                const SizedBox(height: 24),

                const Text(
                  'Current plan',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: VaultColors.surface,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: Colors.white10),
                  ),
                  child: Builder(builder: (_) {
                    if (app.isBillingLoading) {
                      return const _BillingLoadingCard(label: 'Loading plan…');
                    }
                    if (app.isBillingError) {
                      return _BillingErrorCard(
                        onRetry: () => app.retryBilling(),
                      );
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          app.planLabel,
                          style: const TextStyle(
                              fontSize: 20, fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '${formatBytes(used)} used of ${formatBytes(limit)}',
                          style: const TextStyle(color: VaultColors.textSecondary),
                        ),
                        if (app.storagePendingBytes > 0) ...[
                          const SizedBox(height: 4),
                          Text(
                            '${_formatBytes(app.storagePendingBytes)} pending '
                            '(in-flight uploads)',
                            style: const TextStyle(
                              color: VaultColors.textTertiary,
                              fontSize: 13,
                            ),
                          ),
                        ],
                        const SizedBox(height: 12),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            value: progress,
                            minHeight: 10,
                          ),
                        ),
                      ],
                    );
                  }),
                ),

                const SizedBox(height: 16),

                InkWell(
                  onTap: () => Navigator.pushNamed(context, '/security-center'),
                  borderRadius: BorderRadius.circular(18),
                  child: Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: VaultColors.surface,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.white10),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.shield_outlined,
                            color: VaultColors.textSecondary),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                AppLocalizations.of(context)
                                    .securityCenterTitle,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 2),
                              const Text(
                                'Overall vault health and recommendations',
                                style: TextStyle(
                                    fontSize: 13, color: VaultColors.textSecondary),
                              ),
                            ],
                          ),
                        ),
                        const Icon(Icons.chevron_right,
                            color: VaultColors.textSecondary),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                if (kEnablePrivateLegacyStageOnDemand &&
                    app.vaultHandle?.isNotEmpty == true) ...[
                  InkWell(
                    key: const Key('settings_prepare_older_content'),
                    onTap: _privateLegacyStageBusy
                        ? null : _prepareOlderContentOnDemand,
                    borderRadius: BorderRadius.circular(18),
                    child: Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: VaultColors.surface,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: Colors.white10),
                      ),
                      child: Row(children: [
                        const Icon(Icons.upgrade,
                            color: VaultColors.textSecondary),
                        const SizedBox(width: 12),
                        const Expanded(child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(kPrivateOnlyUnlockEnabled &&
                                    kEnablePrivateLegacyRetireOnDemand
                                ? 'Complete older vault upgrade'
                                : 'Prepare older vault content',
                              style: TextStyle(fontSize: 16,
                                  fontWeight: FontWeight.w700)),
                            SizedBox(height: 2),
                            Text(kPrivateOnlyUnlockEnabled &&
                                    kEnablePrivateLegacyRetireOnDemand
                                ? 'Verify older items and files, then switch '
                                    'them to private access. You can resume later.'
                                : 'Verify encrypted copies of older saved '
                                    'items and files. You can resume later.',
                              style: TextStyle(fontSize: 13,
                                  color: VaultColors.textSecondary)),
                          ],
                        )),
                        if (_privateLegacyStageBusy)
                          const SizedBox(width: 18, height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        else
                          const Icon(Icons.chevron_right,
                              color: VaultColors.textSecondary),
                      ]),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],

                InkWell(
                  onTap: () => Navigator.pushNamed(context, '/storage'),
                  borderRadius: BorderRadius.circular(18),
                  child: Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: VaultColors.surface,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.white10),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.cloud_outlined,
                            color: VaultColors.textSecondary),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                AppLocalizations.of(context).storagePageTitle,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 2),
                              const Text(
                                'Usage, free tier, and additional pricing',
                                style: TextStyle(
                                    fontSize: 13, color: VaultColors.textSecondary),
                              ),
                            ],
                          ),
                        ),
                        const Icon(Icons.chevron_right,
                            color: VaultColors.textSecondary),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                InkWell(
                  onTap: () => Navigator.pushNamed(context, '/devices'),
                  borderRadius: BorderRadius.circular(18),
                  child: Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: VaultColors.surface,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.white10),
                    ),
                    child: Row(
                      children: const [
                        Icon(Icons.devices_other, color: VaultColors.textSecondary),
                        SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Devices',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              SizedBox(height: 2),
                              Text(
                                'Approve new devices, revoke devices you '
                                'no longer use.',
                                style: TextStyle(
                                    color: VaultColors.textSecondary, fontSize: 13),
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.chevron_right, color: VaultColors.textSecondary),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                InkWell(
                  key: const Key('settings_help_and_faq_tile'),
                  onTap: () => openHelpCenter(
                    context,
                    mode: hc.HelpCenterMode.signedIn,
                  ),
                  borderRadius: BorderRadius.circular(18),
                  child: Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: VaultColors.surface,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.white10),
                    ),
                    child: Row(
                      children: const [
                        Icon(Icons.help_outline, color: VaultColors.textSecondary),
                        SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Help & FAQ',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              SizedBox(height: 2),
                              Text(
                                'Answers about Svaultai, Assets, '
                                'Monero, billing, and support.',
                                style: TextStyle(
                                  color: VaultColors.textSecondary,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.chevron_right, color: VaultColors.textSecondary),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 12),

                InkWell(
                  key: const Key('settings_privacy_policy_tile'),
                  onTap: () => Navigator.pushNamed(
                    context,
                    kVaultAiPrivacyRoute,
                  ),
                  borderRadius: BorderRadius.circular(18),
                  child: Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: VaultColors.surface,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.white10),
                    ),
                    child: Row(
                      children: const [
                        Icon(Icons.privacy_tip_outlined,
                            color: VaultColors.textSecondary),
                        SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Privacy Policy',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              SizedBox(height: 2),
                              Text(
                                'How Svaultai handles account, '
                                'vault, inheritance, wallet, and device data.',
                                style: TextStyle(
                                  color: VaultColors.textSecondary,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.chevron_right, color: VaultColors.textSecondary),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 24),

                // Buy-More-Storage promotional card is WEB-ONLY.
                // Rationale: App Store 3.1.1 + Google Play Payments
                // Policy require in-app digital-goods purchases to use
                // StoreKit / Play Billing. Mobile users still upgrade
                // via the web at app.svaultai.com; hiding this
                // promotional entry point keeps the mobile store
                // submission compliant without touching web behavior.
                if (kIsWeb) ...[
                  InkWell(
                    onTap: () => Navigator.pushNamed(
                      context,
                      '/storage',
                      arguments: const {'autoOpenPicker': true},
                    ),
                    borderRadius: BorderRadius.circular(18),
                    child: Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: VaultColors.accent.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color:
                              VaultColors.accent.withValues(alpha: 0.30),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: const [
                              Icon(Icons.cloud_upload_outlined,
                                  color: VaultColors.accent),
                              SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Buy More Storage',
                                      style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    SizedBox(height: 4),
                                    Text(
                                      'Add storage in 50 GB blocks. Your '
                                      'limit updates automatically after '
                                      'payment.',
                                      style: TextStyle(
                                        color: VaultColors.textSecondary,
                                        height: 1.45,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          Align(
                            alignment: Alignment.centerRight,
                            child: ElevatedButton.icon(
                              onPressed: () => Navigator.pushNamed(
                                context,
                                '/storage',
                                arguments: const {'autoOpenPicker': true},
                              ),
                              icon: const Icon(Icons.add, size: 18),
                              label: Text(
                                AppLocalizations.of(context).filesChooseStorage,
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: VaultColors.accent,
                                foregroundColor: VaultColors.textOnAccent,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                  vertical: 12,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                ],

                _DeleteVaultSettingsTile(),

                const SizedBox(height: 24),

                CryptoVaultLockedCard(
                  tier: !app.isBillingLoaded
                      ? kTierLoadingLabel
                      : ((app.billingBlockCount > 0 &&
                              app.billingPurchasedBytes > 0)
                          ? kTierUpgradedLabel
                          : kTierFreeLabel),
                  onOpenCryptoVault: () {
                    setState(
                        () => selectedSection = _DashboardSection.cryptoVault);
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _prepareOlderContentOnDemand() async {
    if (_privateLegacyStageBusy) return;
    final app = context.read<AppState>();
    if (!app.unlocked || app.sessionToken == null) {
      _showSnack('Unlock your vault to prepare older content.');
      return;
    }
    final sessionToken = app.sessionToken!;
    final vaultId = app.vaultId;
    setState(() => _privateLegacyStageBusy = true);
    var ownerStarted = false;
    var itemsVerified = 0;
    var filesVerified = 0;
    var memoriesVerified = 0;
    void recordProgress(int items, int files) {
      itemsVerified = items;
      filesVerified = files;
    }
    try {
      Future<String?> ownerPrompt() async {
        if (!mounted) throw StateError('Owner upgrade screen closed');
        final pin = await _promptForActionPin(
          context, ownerStarted
              ? 'Continue preparing older vault content'
              : 'Verify older vault content',
        );
        if (pin != null) ownerStarted = true;
        return pin;
      }
      final completion = await _runPrivateLegacyContentOnDemand(
        app,
        promptPin: ownerPrompt,
        finishUpgrade:
            kPrivateOnlyUnlockEnabled && kEnablePrivateLegacyRetireOnDemand,
        onProgress: recordProgress,
        onMemoryProgress: (verified) => memoriesVerified = verified,
      );
      final result = completion.stage;
      if (!mounted) return;
      final deferred = result.itemsDeferredForSize +
          result.filesDeferredForSize +
          result.filesDeferredForUnreadableSource +
          result.filesDeferredForExtraLegacyData;
      final summary = result.itemsVerified == 0 &&
              result.filesVerified == 0 &&
              completion.memoriesPrepared == 0 && deferred == 0
          ? 'No older content needs preparation.'
          : kEnableLegacyMemoryV2Preparation
              ? 'Verified encrypted copies of ${result.itemsVerified} saved '
                  'items, ${result.filesVerified} files, and '
                  '${completion.memoriesPrepared} memories.'
              : 'Verified encrypted copies of ${result.itemsVerified} saved '
                  'items and ${result.filesVerified} files.';
      final retired = completion.retirement;
      final completionText = retired == null
          ? 'Your originals remain available.'
          : 'Switched ${retired.itemsRetired} saved items and '
              '${retired.filesRetired} files to private access. '
              '${retired.receiptsExpired} verification receipts expired.';
      var verifierText = '';
      if (kEnablePinVerifierRetirement && retired != null) {
        if (!verifier_retire.localPinVerifierRetirementReady(result, retired)) {
          verifierText = ' PIN protection still needs another upgrade pass.';
        } else {
          final approved = await showDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('Finish PIN protection'),
              content: const Text('The verified older copies are ready. '
                  'Remove the obsolete PIN verifier for this vault? This '
                  'cannot be undone. The server will refuse if any older '
                  'PIN-based records remain.'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Later'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: const Text('Finish protection'),
                ),
              ],
            ),
          );
          if (!mounted) return;
          if (approved == true) {
            try {
              await verifier_retire.PinVerifierRetirement(
                enabled: true,
                accessIsCurrent: () => app.unlocked &&
                    app.sessionToken == sessionToken &&
                    app.vaultId == vaultId,
                freshProof: () async {
                  final proof = await requestZkDeviceActionProof(
                    context, app, sessionToken, 'Finish PIN protection',
                  );
                  if (proof == null) {
                    throw StateError('Owner verification was cancelled');
                  }
                  return proof;
                },
                post: (body) => _zkHttpPost(
                  '/auth/zk-pin-verifier-retire', body,
                  bearerToken: sessionToken,
                ),
              ).complete(staged: result, retired: retired,
                  ownerInitiated: true);
              verifierText = ' The obsolete PIN verifier was removed.';
            } catch (_) {
              // A lost response could also follow a successful commit.
              verifierText = ' PIN verifier retirement could not be '
                  'confirmed. Sign in again to check its status. Your saved '
                  'vault data is preserved.';
            }
          } else {
            verifierText = ' PIN verifier retirement remains pending.';
          }
        }
      }
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(kPrivateOnlyUnlockEnabled &&
                  kEnablePrivateLegacyRetireOnDemand
              ? 'Older content upgrade' : 'Older content preparation'),
          content: Text(deferred == 0
              ? '$summary $completionText$verifierText'
              : '$summary $deferred items or files still need a later '
                  'upgrade pass. $completionText$verifierText'),
          actions: [TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Done'),
          )],
        ),
      );
    } on ephemeral_file.LegacyFileActionCancelled {
      // The first prompt can be dismissed without starting. A later renewal
      // can be dismissed after copies were verified; report that progress.
      if (ownerStarted) {
        await _showOlderContentPreparationPaused(
            itemsVerified, filesVerified, memoriesVerified);
      }
    } catch (error) {
      if (!mounted || app.handleApiException(error)) return;
      await _showOlderContentPreparationPaused(
          itemsVerified, filesVerified, memoriesVerified);
    } finally {
      if (mounted) setState(() => _privateLegacyStageBusy = false);
    }
  }

  Future<void> _showOlderContentPreparationPaused(
      int itemsVerified, int filesVerified, int memoriesVerified) async {
    if (!mounted) return;
    final progress = itemsVerified + filesVerified + memoriesVerified == 0
        ? ''
        : kEnableLegacyMemoryV2Preparation
            ? 'Verified encrypted copies of $itemsVerified saved items, '
                '$filesVerified files, and $memoriesVerified memories in '
                'this attempt. '
            : 'Verified encrypted copies of $itemsVerified saved items and '
                '$filesVerified files in this attempt. ';
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Older content preparation paused'),
        content: Text('$progress'
            'The preparation did not finish. Your original content remains '
            'available, and any encrypted copies already made are preserved. '
            'You can continue later.'),
        actions: [TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('Done'),
        )],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    final initialChatTiming = Stopwatch()..start();
    _uploadQueue = UploadQueueController(
      action: _runUploadAction,
      // A V2 upload retains its source bytes for retry. Limit concurrent
      // large uploads so several 512 MiB sources cannot exhaust mobile RAM.
      maxConcurrency: kEnableNewFileV2Upload ? 1 : 3,
      maxAttempts: 3,
      onDuplicate: _resolveUploadDuplicate,
      onNameConflict: _resolveNameConflict,
      onStorageLimitHit: _onStorageLimitHit,
    );
    _uploadQueue.addListener(_onUploadQueueChanged);
    _folderPicker = createFolderPickerService();
    _nativeMediaCapture = createNativeMediaCaptureService();
    _recordingStorage = createRecordingStorage();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final app = context.read<AppState>();

      _uploadKeepAliveProbe ??= () => _uploadQueue.isBusy;
      _storeInterruptionProbe ??= () =>
          selectedSection != _DashboardSection.chat ||
          sending || _sendDispatchInFlight || thinking ||
          _isListening || _isRecording || _isVideoRecording ||
          _conciergeLoginEditBusy || loadingFiles || loadingLogins ||
          _privateLegacyStageBusy ||
          loadingBeneficiaries || loadingInheritances ||
          _generatedLoginDraftActionsInFlight.isNotEmpty ||
          _pendingLocalDelete != null ||
          _pendingClientSecureItemDeleteService != null ||
          activeDeepScanStatus == 'scanning';
      _uploadShutdownHook ??= () => _uploadQueue.cancelAll();
      app.registerKeepAliveProbe(_uploadKeepAliveProbe!);
      app.registerStoreInterruptionProbe(_storeInterruptionProbe!);
      app.registerShutdownHook(_uploadShutdownHook!);

      if (!app.unlocked || app.vaultName == null) {
        if (!mounted) return;
        Navigator.pushReplacementNamed(context, '/pin');
        return;
      }

      if (mounted) {
        setState(() {
          msgs.add(
            _Msg(
              'assistant',
              'Your vault is unlocked 🔓\n\n'
                  'This is your private place for the important things you '
                  'may need later — documents, photos, videos, audio, IDs, '
                  'credentials, receipts, device details, notes, and '
                  'personal records.\n\n'
                  'Ask me to find something, save something, organize '
                  'what\'s inside, or help you understand what you\'ve '
                  'stored.',
            ),
          );
        });
        authTimingDiagnosticPrint(
          'initial_chat_visible',
          initialChatTiming.elapsed,
        );
        app._reportSuccessfulLoginFirstFrame();
      }
      await app.refreshVaultStats();
      if (!mounted) return;
      await _loadVaultFiles();
      if (!mounted) return;
      await _loadVaultLogins();
      authTimingDiagnosticPrint(
        'initial_vault_data_loaded',
        initialChatTiming.elapsed,
      );
    });
  }

  Future<void> _initSpeech() async {
    try {
      final ok = await _speech.initialize(
        onError: (_) {
          if (mounted) setState(() => _isListening = false);
        },
        onStatus: (_) {
          if (mounted) {
            setState(() => _isListening = _speech.isListening);
          }
        },
      );
      if (mounted) setState(() => _speechAvailable = ok);
    } catch (_) {
      if (mounted) setState(() => _speechAvailable = false);
    }
  }

  Future<void> _toggleListening() async {
    if (sending) return;
    if (!_speechAvailable) {
      await _initSpeech();
      if (!mounted) return;
    }
    if (!_speechAvailable) {
      _showSnack(
        'Voice input is unavailable or microphone permission was denied.',
      );
      return;
    }

    if (_isListening) {
      await _speech.stop();
      if (mounted) setState(() => _isListening = false);
      return;
    }

    _preMicText = input.text;
    if (mounted) setState(() => _isListening = true);

    await _speech.listen(
      onResult: (result) {
        if (!mounted) return;
        final transcript = result.recognizedWords;
        final combined =
            _preMicText.isEmpty ? transcript : '$_preMicText $transcript';
        setState(() {
          input.text = combined;
          input.selection = TextSelection.collapsed(offset: combined.length);
        });
      },
      listenFor: const Duration(minutes: 1),
      pauseFor: const Duration(seconds: 4),
    );
  }

  Future<void> _toggleRecording() async {
    if (sending) return;

    if (_isListening) {
      _showSnack('Stop voice input before recording audio.');
      return;
    }

    if (_isRecording) {
      await _stopAudioRecording();
      return;
    }

    if (!await _ensureMicrophonePermission(
      'Microphone permission is needed to record voice.',
    )) {
      return;
    }

    bool granted;
    try {
      granted = await _audioRecorder.hasPermission();
    } catch (_) {
      granted = false;
    }
    if (!granted) {
      _showPermissionSnack(
        'Microphone permission was denied or unavailable.',
      );
      return;
    }

    try {
      final recordingName = generateVoiceRecordingFilename(
        now: DateTime.now(),
      );
      final recordingPath = await _recordingStorage.audioPath(recordingName);
      await _audioRecorder.start(
        const RecordConfig(encoder: AudioEncoder.aacLc),
        path: recordingPath,
      );
      if (mounted) {
        setState(() {
          _isRecording = true;
          _audioRecordingName = recordingName;
        });
      }
    } catch (_) {
      _audioRecordingName = null;
      _showSnack('Could not start recording.');
    }
  }

  Future<void> _stopAudioRecording() async {
    String? path;
    try {
      path = await _audioRecorder.stop();
    } catch (_) {}
    final recordedName = _audioRecordingName ??
        generateVoiceRecordingFilename(now: DateTime.now());
    if (mounted) {
      setState(() {
        _isRecording = false;
        _audioRecordingName = null;
      });
    } else {
      _audioRecordingName = null;
    }

    if (path == null || path.isEmpty) return;

    Uint8List bytes;
    try {
      bytes = await _recordingStorage.readAndMaybeDelete(path);
    } catch (_) {
      _showSnack('Could not read the recording.');
      return;
    }

    if (bytes.isEmpty) {
      _showSnack('Recording is empty.');
      return;
    }

    final sizeError = _checkUploadSize(bytes.length);
    if (sizeError != null) {
      _showSnack(sizeError);
      return;
    }

    if (!mounted) return;
    final recordedBytes = bytes;
    setState(() {
      attachments.add(
        _Attachment(
          id: _newAttachmentId(),
          name: recordedName,
          kind: 'audio',
          readBytes: () async => recordedBytes,
          size: recordedBytes.length,
          mimeType: 'audio/mp4',
        ),
      );
    });
  }

  Future<void> _toggleVideoRecording() async {
    if (sending) return;

    if (!kIsWeb && _nativeMediaCapture.isSupported) {
      await _captureNativeVideo();
      return;
    }

    if (_isRecording) {
      _showSnack('Stop audio recording before recording video.');
      return;
    }
    if (_isListening) {
      _showSnack('Stop voice input before recording video.');
      return;
    }

    if (_isVideoRecording) {
      await _stopVideoRecording();
      return;
    }

    bool granted;
    try {
      granted = await _videoRecorder.requestPermission();
    } catch (_) {
      granted = false;
    }
    if (!granted) {
      _showSnack(
        'Camera/microphone permission was denied or unavailable.',
      );
      return;
    }

    final viewType =
        'vault-video-preview-${DateTime.now().microsecondsSinceEpoch}';
    _videoRecorder.registerPreview(viewType);

    try {
      _videoRecorder.start();
      if (mounted) {
        setState(() {
          _isVideoRecording = true;
          _videoPreviewViewType = viewType;
        });
      }
    } catch (_) {
      _showSnack('Could not start video recording.');
      _videoRecorder.cancel();
    }
  }

  Future<void> _stopVideoRecording() async {
    Uint8List? bytes;
    try {
      bytes = await _videoRecorder.stop();
    } catch (_) {
      bytes = null;
    }
    if (mounted) {
      setState(() {
        _isVideoRecording = false;
        _videoPreviewViewType = null;
      });
    }

    if (bytes == null || bytes.isEmpty) {
      _showSnack('Recording is empty.');
      return;
    }

    final sizeError = _checkUploadSize(bytes.length);
    if (sizeError != null) {
      _showSnack(sizeError);
      return;
    }

    if (!mounted) return;
    final recordedBytes = bytes;
    setState(() {
      attachments.add(
        _Attachment(
          id: _newAttachmentId(),
          name: 'video_${DateTime.now().millisecondsSinceEpoch}.webm',
          kind: 'video',
          readBytes: () async => recordedBytes,
          size: recordedBytes.length,
          mimeType: 'video/webm',
        ),
      );
    });
  }

  Future<void> _captureNativePhoto() async {
    if (sending) return;
    if (!await _ensureCameraPermission(
      'Camera permission is needed to take a photo.',
    )) {
      return;
    }
    CapturedMedia? captured;
    try {
      final app = context.read<AppState>();
      captured = await app.runWithNativePickerKeepAlive(
        _nativeMediaCapture.capturePhoto,
      );
    } catch (_) {
      _showSnack('Could not take a photo.');
      return;
    }
    if (captured == null) return;
    _ingestCapturedMedia(captured);
  }

  Future<void> _captureNativeVideo() async {
    if (sending) return;
    if (_isRecording) {
      _showSnack('Stop audio recording before recording video.');
      return;
    }
    if (_isListening) {
      _showSnack('Stop voice input before recording video.');
      return;
    }
    if (!await _ensureCameraAndMicrophonePermission(
      'Camera and microphone permissions are needed to record video.',
    )) {
      return;
    }

    CapturedMedia? captured;
    try {
      final app = context.read<AppState>();
      captured = await app.runWithNativePickerKeepAlive(
        _nativeMediaCapture.captureVideo,
      );
    } catch (_) {
      _showSnack('Could not record a video.');
      return;
    }
    if (captured == null) return;
    _ingestCapturedMedia(captured);
  }

  void _ingestCapturedMedia(CapturedMedia captured) {
    final sizeError = _checkUploadSize(captured.bytes.length);
    if (sizeError != null) {
      _showSnack(sizeError);
      return;
    }
    final capturedBytes = captured.bytes;
    if (!mounted) return;
    setState(() {
      attachments.add(
        _Attachment(
          id: _newAttachmentId(),
          name: captured.name,
          kind: captured.kind,
          readBytes: () async => capturedBytes,
          size: capturedBytes.length,
          mimeType: captured.mimeType,
        ),
      );
    });
  }

  Future<bool> _ensureMicrophonePermission(String message) async {
    if (kIsWeb) return true;
    try {
      final status = await Permission.microphone.request();
      if (status.isGranted || status.isLimited) return true;
    } catch (_) {
      _showPermissionSnack(message);
      return false;
    }
    _showPermissionSnack(message);
    return false;
  }

  Future<bool> _ensureCameraPermission(String message) async {
    if (kIsWeb) return true;
    try {
      final status = await Permission.camera.request();
      if (status.isGranted || status.isLimited) return true;
    } catch (_) {
      _showPermissionSnack(message);
      return false;
    }
    _showPermissionSnack(message);
    return false;
  }

  Future<bool> _ensureCameraAndMicrophonePermission(String message) async {
    if (kIsWeb) return true;
    final cameraOk = await _ensureCameraPermission(message);
    if (!cameraOk) return false;
    return _ensureMicrophonePermission(message);
  }

  void _showPermissionSnack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        action: SnackBarAction(
          label: 'Settings',
          onPressed: openAppSettings,
        ),
      ),
    );
  }

  Widget _buildRecordingBanner() {
    final viewType = _videoPreviewViewType;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      decoration: BoxDecoration(
        color: VaultColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Colors.redAccent.withValues(alpha: 0.35),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (kIsWeb && viewType != null)
            AspectRatio(
              aspectRatio: 16 / 9,
              child: HtmlElementView(viewType: viewType),
            ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            color: Colors.redAccent.withValues(alpha: 0.12),
            child: Row(
              children: [
                const Icon(
                  Icons.fiber_manual_record,
                  color: Colors.redAccent,
                  size: 14,
                ),
                const SizedBox(width: 8),
                const Text(
                  'Recording video...',
                  style: TextStyle(
                    color: Colors.redAccent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: _toggleVideoRecording,
                  icon: const Icon(Icons.stop, color: Colors.redAccent),
                  label: const Text(
                    'Stop',
                    style: TextStyle(color: Colors.redAccent),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildImportPanel() {
    final q = _uploadQueue;
    final total = q.totalCount;
    if (total == 0) return const SizedBox.shrink();

    final uploaded = q.uploadedCount;
    final failed = q.failedCount;
    final pauseSec = q.pauseRemaining?.inSeconds;
    final isBusy = q.isBusy;
    final aggregateProgress = total == 0 ? 0.0 : uploaded / total;

    String headerText;
    if (isBusy) {
      headerText = 'Uploading $uploaded of $total files'
          '${failed > 0 ? ' • $failed failed' : ''}';
    } else if (failed > 0) {
      headerText = 'Imported $uploaded of $total • $failed failed';
    } else {
      headerText = 'Imported $uploaded of $total files';
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: VaultColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white24),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                failed > 0 && !isBusy
                    ? Icons.error_outline
                    : Icons.cloud_upload_outlined,
                size: 16,
                color:
                    failed > 0 && !isBusy ? Colors.redAccent : Colors.white70,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  headerText,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (failed > 0)
                TextButton.icon(
                  onPressed: _retryFailedChatUploads,
                  icon: const Icon(Icons.refresh, size: 14),
                  label: Text(
                    AppLocalizations.of(context).cryptoRetryFailed,
                    style: const TextStyle(fontSize: 12),
                  ),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
              if (isBusy)
                TextButton.icon(
                  onPressed: _cancelActiveUploads,
                  icon: const Icon(Icons.close,
                      size: 14, color: Colors.redAccent),
                  label: const Text(
                    'Cancel',
                    style: TextStyle(color: Colors.redAccent, fontSize: 12),
                  ),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                )
              else if (total > 0)
                IconButton(
                  icon: const Icon(Icons.close, size: 16),
                  tooltip: 'Dismiss',
                  onPressed: _uploadQueue.reset,
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: aggregateProgress,
              minHeight: 5,
              backgroundColor: Colors.white12,
            ),
          ),
          if (pauseSec != null) ...[
            const SizedBox(height: 6),
            Text(
              'Rate-limited. Resuming in ${pauseSec}s…',
              style: const TextStyle(
                color: Color(0xFFFFB74D),
                fontSize: 11,
              ),
            ),
          ],
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 200),
            child: Scrollbar(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: q.jobs.length,
                itemBuilder: (context, i) => _buildImportJobRow(q.jobs[i]),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildImportJobRow(UploadJob j) {
    IconData icon;
    Color color;
    String label;
    switch (j.status) {
      case UploadJobStatus.pending:
        icon = Icons.schedule;
        color = Colors.white54;
        label = 'pending';
        break;
      case UploadJobStatus.reading:
        icon = Icons.cloud_sync;
        color = Colors.white70;
        label = 'reading…';
        break;
      case UploadJobStatus.uploading:
        icon = Icons.upload;
        color = VaultColors.accent;
        final pct = (j.progress * 100).clamp(0, 100).toStringAsFixed(0);
        label = 'uploading $pct%';
        break;
      case UploadJobStatus.uploaded:
        icon = Icons.check_circle;
        color = VaultColors.accent;
        label = 'uploaded';
        break;
      case UploadJobStatus.failed:
        icon = Icons.error_outline;
        color = Colors.redAccent;
        label = j.errorMessage ?? 'failed';
        break;
      case UploadJobStatus.retrying:
        icon = Icons.refresh;
        color = const Color(0xFFFFB74D);
        label = 'retrying (attempt ${j.attempts})';
        break;
      case UploadJobStatus.cancelled:
        icon = Icons.cancel;
        color = Colors.white38;
        label = 'cancelled';
        break;
      case UploadJobStatus.skippedDuplicate:
        icon = Icons.content_copy_outlined;
        color = const Color(0xFFFBBF24);
        label = 'already in vault';
        break;
      case UploadJobStatus.stoppedForStorage:
        icon = Icons.cloud_off_outlined;
        color = const Color(0xFFFBBF24);
        label = 'not enough storage';
        break;
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  j.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: 11),
                ),
              ],
            ),
          ),
          if (j.status == UploadJobStatus.failed)
            IconButton(
              icon: const Icon(Icons.refresh, size: 14),
              tooltip: 'Retry',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
              onPressed: () => _retryFailedChatUploads(jobId: j.id),
            ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _zkPrivateChatFlow?.clear();
    _zkPrivateChatFlow = null;
    _zkPrivateChatMvk = null;
    _zkGeneralChatBridge?.clear();
    _zkGeneralChatBridge = null;
    _zkGeneralChatBridgeMvk = null;
    if (identical(_boundLegacyFileReadSession?.owner, this)) {
      _clearLegacyFileReadSession();
    }
    _clearConciergeExposureBindings();
    _chatMainnetSendApprovalSession.clear();
    if (_speech.isListening) {
      _speech.cancel();
    }
    if (_isRecording) {
      _audioRecorder.stop();
    }
    _audioRecorder.dispose();
    if (_isVideoRecording) {
      _videoRecorder.cancel();
    }
    _videoRecorder.dispose();

    try {
      final app = context.read<AppState>();
      if (_uploadKeepAliveProbe != null) {
        app.unregisterKeepAliveProbe(_uploadKeepAliveProbe!);
      }
      if (_storeInterruptionProbe != null) {
        app.unregisterStoreInterruptionProbe(_storeInterruptionProbe!);
      }
      if (_uploadShutdownHook != null) {
        app.unregisterShutdownHook(_uploadShutdownHook!);
      }
    } catch (_) {}
    _uploadQueue.removeListener(_onUploadQueueChanged);
    _uploadQueue.dispose();
    input.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _retryFailedChatUploads({String? jobId}) {
    if (_currentUploadContext != null) {
      if (jobId == null) {
        _uploadQueue.retryAllFailed();
      } else {
        _uploadQueue.retry(jobId);
      }
      return;
    }
    final app = context.read<AppState>();
    if (kEnableZkPrivateChat &&
        app.unlocked &&
        app.vaultHandle?.isNotEmpty == true &&
        attachments.any(
          (attachment) => jobId == null || attachment.id == jobId,
        )) {
      // Re-enter the normal private send preflight. It reinstates the upload
      // context and resumes each failed job with its original prepared V2 ID.
      unawaited(_send());
      return;
    }
    if (jobId == null) {
      _uploadQueue.retryAllFailed();
    } else {
      _uploadQueue.retry(jobId);
    }
  }

  void _onUploadQueueChanged() {
    if (mounted) setState(() {});
    final nowBusy = _uploadQueue.isBusy;
    if (_wasUploadQueueBusy && !nowBusy && mounted) {
      try {
        final app = context.read<AppState>();
        app.resetInactivityTimer();
      } catch (_) {}
    }
    _wasUploadQueueBusy = nowBusy;
  }

  Future<DuplicateUploadDecision?> _resolveUploadDuplicate(
    UploadJob job,
    Map<String, dynamic> detail,
  ) async {
    if (_currentUploadContext?.isBatchUpload == true) {
      return DuplicateUploadDecision.skip;
    }
    if (!mounted) {
      return DuplicateUploadDecision.skip;
    }
    final parsed = DuplicateFoundDetail.fromJson(detail);
    final choice = await DuplicateUploadDialog.show(
      context,
      detail: parsed,
    );
    switch (choice) {
      case DuplicateDialogChoice.keepBoth:
        return DuplicateUploadDecision.keepBoth;
      case DuplicateDialogChoice.skip:
      case DuplicateDialogChoice.cancel:
        if (mounted) {
          _showSnack(
            'Skipped duplicate file already in your vault.',
          );
        }
        return DuplicateUploadDecision.skip;
    }
  }

  void _onStorageLimitHit(StorageLimitDuringUploadException error) {
    if (!mounted) return;
    _showSnack('Import stopped — not enough storage.');
  }

  Future<NameConflictDecision?> _resolveNameConflict(
    UploadJob job,
    Map<String, dynamic> detail,
  ) async {
    if (_currentUploadContext?.isBatchUpload == true) {
      return NameConflictDecision.cancel;
    }
    if (!mounted) return NameConflictDecision.cancel;
    final parsed = NameConflictDetail.fromJson(detail);
    final choice = await NameConflictDialog.show(
      context,
      detail: parsed,
    );
    switch (choice) {
      case NameConflictDialogChoice.keepBoth:
        return NameConflictDecision.keepBoth;
      case NameConflictDialogChoice.cancel:
      case NameConflictDialogChoice.replace:
        return NameConflictDecision.cancel;
    }
  }

  Future<UploadResult> _runUploadAction(
    UploadJob job,
    Uint8List bytes,
    void Function(double progress) reportProgress,
  ) async {
    final ctx = _currentUploadContext;
    if (ctx == null) {
      throw StateError(
        'Upload queue invoked without _currentUploadContext — '
        '_uploadAttachments must set the context before enqueueing.',
      );
    }

    if (ctx.v2Mvk != null) {
      final app = context.read<AppState>();
      bool accessIsCurrent() => mounted && app.unlocked &&
          job.status != UploadJobStatus.cancelled &&
          app.sessionToken == ctx.authToken &&
          app.vaultId == ctx.vaultId &&
          identical(zk_mvk_store.ZkActiveMvk.current(), ctx.v2Mvk);
      if (!accessIsCurrent()) {
        throw StateError('Private upload session changed');
      }
      if (job.importId != null) {
        throw StateError('Private import session is unavailable');
      }
      final writer = FileV2Writer(ctx.v2Mvk!);
      final prepared = job.preparedNewV2 ??= await writer.prepare(
        fileId: FileV2Writer.newFileId(),
        fileName: job.name,
        savedName: job.displayName,
        contentType: job.mimeType,
        relativePath: job.relativePath,
        userDescription: ctx.accompanyingText,
        bytes: bytes,
      );
      if (!accessIsCurrent()) {
        throw StateError('Private upload session changed');
      }
      try {
        await ctx.client.uploadNewV2File(
          authToken: ctx.authToken,
          prepared: prepared,
          originalBytes: bytes,
          mvk: ctx.v2Mvk!,
          responseIsCurrent: accessIsCurrent,
          onProgress: reportProgress,
        );
      } on StorageLimitExceededException catch (e) {
        throw StorageLimitDuringUploadException(
          message: e.message,
          usedBytes: e.usedBytes,
          limitBytes: e.limitBytes,
        );
      } on RateLimitedException catch (e) {
        final pauseSec = e.resetInSeconds ?? 30;
        throw TransientUploadException(
          'Server rate-limited the upload (retrying in ${pauseSec}s)',
          pauseFor: Duration(seconds: pauseSec),
        );
      }
      if (!accessIsCurrent()) {
        throw StateError('Private upload session changed');
      }
      return UploadResult(
        fileId: prepared.fileId,
        autoNamed: job.displayName?.trim().isNotEmpty == true,
        message: 'Saved private file.',
      );
    }

    final preferChunked = bytes.length >= kChunkedUploadThresholdBytes;

    final contentSha256 = computeContentSha256(bytes);

    final duplicateAction =
        job.duplicateAction ?? (ctx.isBatchUpload ? 'skip' : 'prompt');

    Map<String, dynamic> result;
    try {
      if (preferChunked) {
        try {
          result = await _chunkedUpload(
            client: ctx.client,
            vaultName: ctx.vaultName,
            pin: ctx.pin,
            authToken: ctx.authToken,
            keyBytes: ctx.keyBytes!,
            filename: job.name,
            mimeType: job.mimeType,
            bytes: bytes,
            onProgress: reportProgress,
            isBatchUpload: ctx.isBatchUpload,
            relativePath: job.relativePath,
            importId: job.importId,
            contentSha256: contentSha256,
          );
        } on ChunkedUploadNotAvailableException {
          if (bytes.length > ctx.uploadSafetyCapBytes) {
            throw Exception(
              'Large uploads are not enabled yet on this server. '
              'This file is ${_formatBytes(bytes.length)} and the '
              'temporary single-upload safety cap is '
              '${_formatBytes(ctx.uploadSafetyCapBytes)}.',
            );
          }
          result = await ctx.client.uploadVaultFile(
            vaultName: ctx.vaultName,
            pin: ctx.pin,
            authToken: ctx.authToken,
            filename: job.name,
            fileBytes: bytes,
            contentType: job.mimeType,
            accompanyingText: ctx.accompanyingText,
            isBatchUpload: ctx.isBatchUpload,
            relativePath: job.relativePath,
            importId: job.importId,
            contentSha256: contentSha256,
            duplicateAction: duplicateAction,
          );
        }
      } else {
        result = await ctx.client.uploadVaultFile(
          vaultName: ctx.vaultName,
          pin: ctx.pin,
          authToken: ctx.authToken,
          filename: job.name,
          fileBytes: bytes,
          contentType: job.mimeType,
          accompanyingText: ctx.accompanyingText,
          isBatchUpload: ctx.isBatchUpload,
          relativePath: job.relativePath,
          importId: job.importId,
          contentSha256: contentSha256,
          duplicateAction: duplicateAction,
        );
      }
    } on DuplicateFoundUploadException catch (e) {
      throw DuplicateUploadDecisionRequired(e.detail);
    } on NameConflictUploadException catch (e) {
      throw NameConflictDecisionRequired(e.detail);
    } on StorageLimitExceededException catch (e) {
      throw StorageLimitDuringUploadException(
        message: e.message,
        usedBytes: e.usedBytes,
        limitBytes: e.limitBytes,
      );
    } on RateLimitedException catch (e) {
      final pauseSec = e.resetInSeconds ?? 30;
      throw TransientUploadException(
        'Server rate-limited the upload (retrying in ${pauseSec}s)',
        pauseFor: Duration(seconds: pauseSec),
      );
    }

    final status = result['status']?.toString();
    if (status == 'skipped_duplicate') {
      final existingId = result['duplicate_of_file_id']?.toString() ?? '';
      return UploadResult(
        fileId: existingId,
        skippedDuplicate: true,
        message: result['message']?.toString(),
        existingRelativePath: result['existing_relative_path']?.toString(),
      );
    }

    final fileId = result['file_id']?.toString();
    if (fileId == null || fileId.isEmpty) {
      throw Exception('Upload succeeded but no file_id was returned.');
    }

    String? cloudAnalysisWarning;
    if (ctx.allowCloudAnalysis) {
      try {
        await ctx.client.setFileCloudAnalysisConsent(
          authToken: ctx.authToken, fileId: fileId, allow: true,
        );
      } catch (_) {
        // The upload is already committed. Never repeat it to retry consent.
        cloudAnalysisWarning = 'File saved. Open Files to check whether '
            'OpenAI analysis was enabled.';
      }
    }

    final requestedDisplayName = job.displayName?.trim();
    var displayNameCommitted = false;
    String? displayNameWarning;
    if (requestedDisplayName != null && requestedDisplayName.isNotEmpty) {
      try {
        await ctx.client.nameVaultFile(
          vaultName: ctx.vaultName,
          fileId: fileId,
          savedName: requestedDisplayName,
          pin: ctx.pin,
          authToken: ctx.authToken,
        );
        displayNameCommitted = true;
      } catch (_) {
        displayNameWarning = 'Saved the file, but I could not save its title. '
            'Rename it from Files.';
      }
    }

    // ZK client-finalize of server-inferred document metadata.
    // For ZK vaults the backend INSERTs uploaded_files rows with
    // detected_type / detected_service / asset_type = NULL. We
    // reconstruct these fields locally from the filename + MIME
    // type, encrypt under metadataKey, and POST the ciphertext to
    // /vault/ciphertext/uploaded-files. Fire-and-forget: an
    // upload succeeds even if the metadata finalize fails
    // (fail-closed — no plaintext fallback).
    unawaited(tryZkFinalizeInferredUploadMetadataBestEffort(
      baseUrl: backendBaseUrl,
      authToken: ctx.authToken,
      fileId: fileId,
      fileName: job.name,
      contentType: job.mimeType,
    ));

    return UploadResult(
      fileId: fileId,
      autoNamed: result['auto_named'] == true || displayNameCommitted,
      message: cloudAnalysisWarning ?? displayNameWarning ??
          (displayNameCommitted
              ? 'Saved "$requestedDisplayName".'
              : result['message']?.toString()),
      renamed: result['renamed'] == true,
      originalSavedName: result['original_saved_name']?.toString(),
    );
  }

  UploadJob? _findQueueJob(String attachmentId) {
    for (final j in _uploadQueue.jobs) {
      if (j.id == attachmentId) return j;
    }
    return null;
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent + 120,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _loadVaultLogins() {
    if (!mounted) return Future<void>.value();
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultName = app.vaultName;
    if (token == null || vaultName == null) return Future<void>.value();

    final active = _vaultLoginsLoadFuture;
    if (active != null &&
        _vaultLoginsLoadToken == token &&
        _vaultLoginsLoadVault == vaultName) {
      return active;
    }

    final next = _loadVaultLoginsOnce();
    _vaultLoginsLoadToken = token;
    _vaultLoginsLoadVault = vaultName;
    _vaultLoginsLoadFuture = next;
    next.whenComplete(() {
      if (identical(_vaultLoginsLoadFuture, next)) {
        _vaultLoginsLoadFuture = null;
        _vaultLoginsLoadToken = null;
        _vaultLoginsLoadVault = null;
      }
    });
    return next;
  }

  Future<void> _reloadVaultLoginsAfterMutation() async {
    _clearLegacySavedItemReadSession();
    final active = _vaultLoginsLoadFuture;
    if (active != null) await active;
    await _loadVaultLogins();
  }

  Future<void> _loadVaultLoginsOnce() async {
    if (!mounted) return;
    final app = context.read<AppState>();
    final token = app.sessionToken;

    if (token == null || app.vaultName == null) return;
    final requestToken = token;
    final requestVaultName = app.vaultName!;

    setState(() {
      loadingLogins = true;

      secureItemsError = null;
    });

    try {
      final pin = (kEnableKeylessSavedItemRead ||
                  kEnableZkPinFreeSavedItemIndex ||
                  ZkPinFreeItemReadSession.instance.activeForToken(token)) &&
              zk_mvk_store.ZkActiveMvk.current() != null
          ? ''
          : await _VaultCrypto.currentPinOrThrow();
      final client = VaultAIClient(baseUrl: backendBaseUrl);

      final result = await client.listVaultSecureItems(
        vaultName: app.vaultName!,
        pin: pin,
        authToken: token,
      );
      final rawItems = result['items'];
      final parsed = <VaultLoginItem>[];

      if (rawItems is List) {
        for (final item in rawItems) {
          if (item is Map<String, dynamic>) {
            parsed.add(VaultLoginItem.fromJson(item));
          } else if (item is Map) {
            parsed
                .add(VaultLoginItem.fromJson(Map<String, dynamic>.from(item)));
          }
        }
      }

      if (!mounted ||
          app.sessionToken != requestToken ||
          app.vaultName != requestVaultName) {
        return;
      }
      setState(() {
        vaultLogins = parsed;
        hasLoadedSecureItems = true;
        secureItemsError = null;
      });
      app.applyLoginInventoryCount(
        parsed,
        authToken: requestToken,
        requestVaultName: requestVaultName,
      );
    } catch (e) {
      if (app.sessionToken != requestToken ||
          app.vaultName != requestVaultName) {
        return;
      }
      if (app.handleApiException(e)) return;

      if (mounted &&
          app.sessionToken == requestToken &&
          app.vaultName == requestVaultName) {
        setState(() {
          hasLoadedSecureItems = true;
          secureItemsError = e.toString();
        });
      }
      if (mounted) _showSnack('Could not load secure items: $e');
    } finally {
      if (mounted &&
          app.sessionToken == requestToken &&
          app.vaultName == requestVaultName) {
        setState(() {
          loadingLogins = false;
        });
      }
    }
  }

  Future<void> _loadVaultFiles() async {
    if (!mounted) return;
    // A stale offer cannot become current by retrying the same bearer.
    if (_fileListRefreshRequired) return;
    final app = context.read<AppState>();
    final token = app.sessionToken;

    if (token == null || app.vaultId == null || app.vaultName == null) return;
    final labelMutationGeneration = _savedFileLabelMutationGeneration;

    setState(() {
      loadingFiles = true;
    });

    try {
      if (kRequirePinFreeZkFiles && app.vaultHandle?.isNotEmpty == true &&
          (!kEnableFileV2UiRead ||
              zk_mvk_store.ZkActiveMvk.current() == null)) {
        throw StateError('Unlock your private files on an updated app.');
      }
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final pinFreeFileListOffered = ZkPinFreeFileSession.instance
          .listOfferedForToken(token);
      if (pinFreeFileListOffered &&
          zk_mvk_store.ZkActiveMvk.current() == null) {
        throw StateError('Vault encryption key is unavailable');
      }
      final result = pinFreeFileListOffered
          ? await client.listVaultFiles(
              vaultName: app.vaultName!, pin: '', authToken: token,
            )
          : kEnableFileV2UiRead &&
              zk_mvk_store.ZkActiveMvk.current() != null
          ? await client.listZkVaultFilesWithRetiredV2(authToken: token)
          : await client.listVaultFiles(
              vaultName: app.vaultName!,
              pin: await _VaultCrypto.currentPinOrThrow(),
              authToken: token,
            );

      final rawFiles = result['files'];
      final parsed = <_VaultStoredFile>[];

      if (rawFiles is List) {
        for (final item in rawFiles) {
          if (item is Map<String, dynamic>) {
            parsed.add(_VaultStoredFile.fromJson(item));
          } else if (item is Map) {
            parsed.add(
                _VaultStoredFile.fromJson(Map<String, dynamic>.from(item)));
          }
        }
      }

      if (!mounted ||
          labelMutationGeneration != _savedFileLabelMutationGeneration) return;
      final oldIds = vaultFiles.map((file) => file.id).toSet();
      final newIds = parsed.map((file) => file.id).toSet();
      if (oldIds.length != newIds.length || !oldIds.containsAll(newIds)) {
        _boundLegacyFileReadSession?.reader.invalidate();
      }
      setState(() {
        vaultFiles = parsed;
        _fileListRefreshRequired = false;
      });
    } catch (e) {
      if (e is ZkLegacyFileListChangedException) {
        if (mounted) {
          setState(() {
            _fileListRefreshRequired = true;
            vaultFiles = [];
            _folderTreeData = null;
          });
          _showSnack('Files changed on another device. Sign in once to refresh them.');
        }
        return;
      }
      if (app.handleApiException(e)) return;
      _showSnack('Could not load files: $e');
    } finally {
      if (mounted) {
        setState(() {
          loadingFiles = false;
        });
      }
    }

    await _loadFolderTree();
  }

  Future<void> _loadFolderTree() async {
    if (_fileListRefreshRequired) return;
    final app = context.read<AppState>();
    final token = app.sessionToken;
    if (token == null) return;
    final labelMutationGeneration = _savedFileLabelMutationGeneration;

    try {
      if (zk_mvk_store.ZkActiveMvk.current() != null) {
        final privateFiles = <Map<String, dynamic>>[
          for (final file in vaultFiles)
            <String, dynamic>{
              'id': file.id,
              'file_name': file.fileName,
              'saved_name': file.savedName,
              'content_type': file.contentType,
              'asset_type': file.assetType,
              'file_size': file.fileSize,
              'needs_naming': file.needsNaming,
              'relative_path': file.relativePath,
              'v2_retired': file.v2Retired,
              'v2_ready': file.v2Ready,
              'cloud_analysis_allowed': file.cloudAnalysisAllowed,
              'cloud_analysis_eligible': file.cloudAnalysisEligible,
            },
        ];
        final tree = buildPrivateFolderTree(
          path: _currentFolderPath, files: privateFiles,
        );
        if (!mounted || _fileListRefreshRequired ||
            labelMutationGeneration != _savedFileLabelMutationGeneration) {
          return;
        }
        setState(() => _folderTreeData = tree);
        return;
      }
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final response = await client.listFolder(
        authToken: token,
        path: _currentFolderPath.isEmpty ? null : _currentFolderPath,
      );
      if (!mounted || _fileListRefreshRequired ||
          labelMutationGeneration != _savedFileLabelMutationGeneration) {
        return;
      }
      setState(() {
        _folderTreeData = FolderTreeData.fromJson(response);
      });
    } catch (e) {
      if (kDebugMode) {
        debugPrint('listFolder failed: $e');
      }
    }
  }

  void _navigateToFolder(String path) {
    if (_currentFolderPath == path) return;
    setState(() {
      _currentFolderPath = path;

      _folderSearchQuery = '';
    });

    _loadFolderTree();
  }

  Widget _buildAttachmentPlusMenu() {
    final maxMenuHeight = math.max(
      260.0,
      math.min(420.0, MediaQuery.of(context).size.height - 180.0),
    );
    final supportsNativeCapture = !kIsWeb && _nativeMediaCapture.isSupported;
    final supportsVideoRecording = kIsWeb || supportsNativeCapture;
    final supportsFolderUpload = _folderPicker.isSupported;

    return Semantics(
      container: true,
      identifier: 'attachment_menu_button',
      button: true,
      child: PopupMenuButton<String>(
        key: const Key('attachment_menu_button'),
        tooltip: 'Add attachment',
        icon: const Icon(Icons.add_circle_outline),
        constraints: BoxConstraints(
          minWidth: 260,
          maxWidth: 320,
          maxHeight: maxMenuHeight,
        ),
        enabled: !sending,
        onSelected: (value) async {
          try {
            switch (value) {
              case 'file':
                await _pickFile();
                break;
              case 'take_photo':
                await _captureNativePhoto();
                break;
              case 'photo':
                await _pickImage();
                break;
              case 'video':
                await _pickVideo();
                break;
              case 'audio':
                await _pickAudio();
                break;
              case 'folder':
                await _pickFolder();
                break;
              case 'voice':
                await _toggleRecording();
                break;
              case 'record_video':
                await _toggleVideoRecording();
                break;
            }
          } catch (_) {
            _showSnack('Could not open that attachment action.');
          }
        },
        itemBuilder: (context) => [
          PopupMenuItem(
            key: const Key('attachment_menu_upload_file'),
            value: 'file',
            child: Semantics(
              container: true,
              identifier: 'attachment_menu_upload_file',
              button: true,
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.attach_file),
                title: Text(AppLocalizations.of(context).filesUploadFile),
              ),
            ),
          ),
          if (supportsNativeCapture)
            PopupMenuItem(
              key: const Key('attachment_menu_take_photo'),
              value: 'take_photo',
              child: Semantics(
                container: true,
                identifier: 'attachment_menu_take_photo',
                button: true,
                child: ListTile(
                  dense: true,
                  leading: Icon(Icons.add_a_photo_outlined),
                  title: Text('Take photo'),
                ),
              ),
            ),
          PopupMenuItem(
            key: const Key('attachment_menu_upload_photo'),
            value: 'photo',
            child: Semantics(
              container: true,
              identifier: 'attachment_menu_upload_photo',
              button: true,
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.image),
                title: Text(AppLocalizations.of(context).filesUploadPhoto),
              ),
            ),
          ),
          PopupMenuItem(
            key: const Key('attachment_menu_upload_video'),
            value: 'video',
            child: Semantics(
              container: true,
              identifier: 'attachment_menu_upload_video',
              button: true,
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.videocam_outlined),
                title: Text(AppLocalizations.of(context).filesUploadVideo),
              ),
            ),
          ),
          PopupMenuItem(
            key: const Key('attachment_menu_upload_audio'),
            value: 'audio',
            child: Semantics(
              container: true,
              identifier: 'attachment_menu_upload_audio',
              button: true,
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.audiotrack),
                title: Text(AppLocalizations.of(context).filesUploadAudio),
              ),
            ),
          ),
          if (supportsFolderUpload)
            PopupMenuItem(
              key: const Key('attachment_menu_upload_folder'),
              value: 'folder',
              child: Semantics(
                container: true,
                identifier: 'attachment_menu_upload_folder',
                button: true,
                child: ListTile(
                  dense: true,
                  leading: const Icon(Icons.folder_open),
                  title: Text(AppLocalizations.of(context).filesUploadFolder),
                ),
              ),
            ),
          const PopupMenuDivider(),
          PopupMenuItem(
            key: const Key('attachment_menu_record_voice'),
            value: 'voice',
            child: Semantics(
              container: true,
              identifier: 'attachment_menu_record_voice',
              button: true,
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.mic_none),
                title: Text(AppLocalizations.of(context).filesRecordVoice),
              ),
            ),
          ),
          if (supportsVideoRecording)
            PopupMenuItem(
              key: const Key('attachment_menu_record_video'),
              value: 'record_video',
              child: Semantics(
                container: true,
                identifier: 'attachment_menu_record_video',
                button: true,
                child: ListTile(
                  dense: true,
                  leading: const Icon(Icons.videocam),
                  title: Text(AppLocalizations.of(context).filesRecordVideo),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _pickFile() async {
    if (_filePickerInFlight || sending || _sendDispatchInFlight) return;
    final app = context.read<AppState>();
    if (!app.authed || !app.unlocked) {
      _showSnack('Unlock your vault first.');
      return;
    }
    final token = app.sessionToken;
    final vaultId = app.vaultId;
    final keyContext = VaultCryptoRegistry.current;
    if (token == null || vaultId == null) {
      _showSnack('Session expired. Please sign in again.');
      return;
    }
    bool isCurrent() =>
        mounted &&
        app.authed &&
        app.unlocked &&
        app.sessionToken == token &&
        app.vaultId == vaultId &&
        identical(VaultCryptoRegistry.current, keyContext);
    _filePickerInFlight = true;
    try {
      final result = await app.runWithNativePickerKeepAlive(
        () => FilePicker.platform.pickFiles(
          withData: false,
          withReadStream: true,
          allowMultiple: true,
          type: FileType.any,
        ),
      );
      if (!isCurrent() || result == null || result.files.isEmpty) return;
      _ingestPickedFiles(result.files, kind: 'file');
    } catch (_) {
      if (isCurrent()) {
        _showSnack('Could not open the file picker. Please try again.');
      }
    } finally {
      _filePickerInFlight = false;
    }
  }

  Future<void> _pickImage() async {
    final app = context.read<AppState>();
    final result = await app.runWithNativePickerKeepAlive(
      () => FilePicker.platform.pickFiles(
        withData: false,
        withReadStream: true,
        allowMultiple: true,
        type: FileType.image,
      ),
    );
    if (result == null || result.files.isEmpty) return;
    _ingestPickedFiles(result.files, kind: 'image');
  }

  Future<void> _pickVideo() async {
    final app = context.read<AppState>();
    final result = await app.runWithNativePickerKeepAlive(
      () => FilePicker.platform.pickFiles(
        withData: false,
        withReadStream: true,
        allowMultiple: true,
        type: FileType.video,
      ),
    );
    if (result == null || result.files.isEmpty) return;
    _ingestPickedFiles(result.files, kind: 'video');
  }

  Future<void> _pickAudio() async {
    final app = context.read<AppState>();
    final result = await app.runWithNativePickerKeepAlive(
      () => FilePicker.platform.pickFiles(
        withData: false,
        withReadStream: true,
        allowMultiple: true,
        type: FileType.custom,
        allowedExtensions: kAcceptedAudioExtensions,
      ),
    );
    if (result == null || result.files.isEmpty) return;
    _ingestPickedFiles(result.files, kind: 'audio');
  }

  Future<void> _pickFolder() async {
    if (!_folderPicker.isSupported) {
      _showSnack(_folderPicker.unsupportedReason);
      return;
    }

    FolderPickResult? result;
    try {
      final app = context.read<AppState>();
      result = await app.runWithNativePickerKeepAlive(
        _folderPicker.pickFolder,
      );
    } catch (e) {
      _showSnack('Could not open the folder picker: $e');
      return;
    }
    if (result == null) return;
    if (result.files.isEmpty) {
      _showSnack('No readable files inside that folder.');
      return;
    }

    _ingestPickedFolderFiles(result);
  }

  void _ingestPickedFolderFiles(FolderPickResult result) {
    final accepted = <_Attachment>[];
    final skippedReasons = <String>[...result.skipped];

    for (final f in result.files) {
      final sizeError = _checkUploadSize(f.size);
      if (sizeError != null) {
        skippedReasons.add('${f.relativePath}: $sizeError');
        continue;
      }

      accepted.add(_Attachment(
        id: _newAttachmentId(),
        name: f.name,
        kind: 'file',
        readBytes: f.readBytes,
        size: f.size,
        mimeType: f.mimeType ?? _guessMimeTypeFromName(f.name),
        relativePath: f.relativePath,
      ));
    }

    if (accepted.isNotEmpty) {
      setState(() => attachments.addAll(accepted));
      final rootName =
          result.rootFolderName.isEmpty ? 'folder' : result.rootFolderName;
      _showSnack(
        'Queued ${accepted.length} file'
        '${accepted.length == 1 ? '' : 's'} from $rootName.',
      );
    }
    if (skippedReasons.isNotEmpty) {
      _showSnack(
        'Skipped ${skippedReasons.length} file'
        '${skippedReasons.length == 1 ? '' : 's'}: '
        '${skippedReasons.take(2).join(' · ')}'
        '${skippedReasons.length > 2 ? ' (+${skippedReasons.length - 2} more)' : ''}',
      );
    }
  }

  void _ingestPickedFiles(List<PlatformFile> files, {required String kind}) {
    final accepted = <_Attachment>[];
    final skippedReasons = <String>[];
    for (final f in files) {
      if (f.readStream == null && f.bytes == null) {
        skippedReasons.add('${f.name}: unreadable');
        continue;
      }
      final sizeError = _checkUploadSize(f.size);
      if (sizeError != null) {
        skippedReasons.add('${f.name}: $sizeError');
        continue;
      }

      final pf = f;
      accepted.add(_Attachment(
        id: _newAttachmentId(),
        name: f.name,
        kind: kind,
        readBytes: () => readPlatformFileBytes(pf),
        size: f.size,
        mimeType: _guessMimeTypeFromName(f.name),
      ));
    }
    if (accepted.isNotEmpty) {
      setState(() {
        attachments.addAll(accepted);
        selectedSection = _DashboardSection.chat;
      });
    }
    if (skippedReasons.isNotEmpty) {
      _showSnack(
        'Skipped ${skippedReasons.length} file${skippedReasons.length == 1 ? '' : 's'}: '
        '${skippedReasons.take(2).join(' · ')}'
        '${skippedReasons.length > 2 ? ' (+${skippedReasons.length - 2} more)' : ''}',
      );
    }
  }

  void _clearAttachments() {
    setState(() => attachments.clear());
  }

  String? _checkUploadSize(int sizeBytes) {
    final app = context.read<AppState>();
    final cap = app.uploadSafetyCapBytes;

    if (kEnableNewFileV2Upload &&
        zk_mvk_store.ZkActiveMvk.current() != null &&
        sizeBytes > FileV2Writer.maxFileBytes) {
      return 'Private file uploads currently support up to 512 MiB per file.';
    }

    if (app.isBillingLoaded) {
      final limit = app.effectiveStorageLimitBytes;
      final remaining = (limit - app.storageUsedBytes).clamp(0, limit);

      if (sizeBytes > remaining) {
        return 'Not enough vault storage left. You have '
            '${formatBytes(remaining)} remaining; this file is '
            '${formatBytes(sizeBytes)}.';
      }
    }

    if (sizeBytes < kChunkedUploadThresholdBytes && sizeBytes > cap) {
      return 'This file is ${_formatBytes(sizeBytes)}. The current '
          'single-upload safety cap is ${_formatBytes(cap)} — '
          'a temporary backend limit, not your vault storage quota.';
    }
    return null;
  }

  void _showSnack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  void _appendAssistantMessage(String text) {
    if (!mounted) return;
    setState(() {
      msgs.add(_Msg('assistant', text));
    });
    _scrollToBottom();
  }

  /// Persist a chat memory only after encrypting it under the active MVK.
  /// Returns false on any failure so chat cannot claim success unless the
  /// ciphertext endpoint acknowledged the write. No plaintext is included in
  /// an error banner or sent to a legacy persistence endpoint.
  Future<bool> _finalizeMemoryProposalBestEffort({
    required String jsonPayload,
    required String authToken,
  }) async {
    try {
      final decoded = jsonDecode(jsonPayload);
      if (decoded is! Map) return false;
      final data = Map<String, dynamic>.from(decoded);
      final hasFullPayload = data['title'] is String ||
          data['value'] is String ||
          data['body'] is String;
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      if (hasFullPayload) {
        await client.upsertZkMemory(
          authToken: authToken,
          data: data,
        );
        if (mounted) setState(() => _memoryRefreshGeneration++);
        return true;
      }
      final mt = decoded['memory_type'];
      final mk = decoded['memory_key'];
      final mv = decoded['memory_value'];
      final md = decoded['memory_event_date'];
      if (mt is! String || mt.isEmpty) return false;
      if (mk is! String || mk.isEmpty) return false;
      if (mv is! String || mv.isEmpty) return false;
      final saved = await client.tryZkFinalizeMemoryProposal(
        baseUrl: backendBaseUrl,
        authToken: authToken,
        memoryType: mt,
        memoryKey: mk,
        memoryValue: mv,
        memoryEventDate: md is String && md.isNotEmpty ? md : null,
      );
      if (saved && mounted) setState(() => _memoryRefreshGeneration++);
      return saved;
    } on MemoryTitleConflictException {
      _showSnack(kMemoryTitleConflictMessage);
      return false;
    } on MemoryInventoryIncompleteException {
      _showSnack(kMemoryInventoryIncompleteMessage);
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<void> _setSavedFileCloudAnalysisChoice(_VaultStoredFile file) async {
    if (!mounted || !file.cloudAnalysisEligible || file.v2Available) return;
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultId = app.vaultId;
    if (token == null || vaultId == null) return;
    final allow = !file.cloudAnalysisAllowed;
    final label = file.savedName?.trim().isNotEmpty == true
        ? file.savedName!.trim() : file.fileName;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(allow ? 'Allow OpenAI analysis?' : 'Turn off OpenAI analysis?'),
        content: Text(allow
            ? 'Allow OpenAI to receive the name, extracted text, and any '
              'audio or video needed to analyze “$label” for search and '
              'transcription? This choice applies only to this file.'
            : 'Stop future OpenAI analysis of “$label”? Any analysis already '
              'sent cannot be recalled.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(allow ? 'Allow for this file' : 'Turn off'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || app.sessionToken != token ||
        app.vaultId != vaultId ||
        !_fileAnalysisChoicesInFlight.add(file.id)) return;
    setState(() {});
    try {
      await VaultAIClient(baseUrl: backendBaseUrl).setFileCloudAnalysisConsent(
        authToken: token, fileId: file.id, allow: allow,
      );
      if (!mounted || app.sessionToken != token || app.vaultId != vaultId) return;
      await _loadVaultFiles();
      if (mounted) _showSnack(allow
          ? 'OpenAI analysis allowed for this file.'
          : 'Future OpenAI analysis turned off for this file.');
    } catch (e) {
      if (mounted && app.sessionToken == token && app.vaultId == vaultId &&
          !app.handleApiException(e)) {
        _showSnack('Could not update this file’s OpenAI analysis choice.');
      }
    } finally {
      _fileAnalysisChoicesInFlight.remove(file.id);
      if (mounted) setState(() {});
    }
  }

  void _askBrainAboutFile(_VaultStoredFile file) {
    if (!mounted) return;

    final handoff = buildAskBrainHandoff(
      fileId: file.id,
      fileName: file.fileName,
      savedName: file.savedName,
      mimeType: file.contentType,
      assetType: file.assetType,
      relativePath: file.relativePath,
      sizeBytes: file.fileSize,
      privateFileV2: file.v2Available,
      proofBoundLegacyFile: !file.v2Available && kRequirePinFreeZkFiles,
    );

    setState(() {
      selectedSection = _DashboardSection.chat;

      input.clear();
      attachments.clear();
      msgs.addAll(handoff);
    });
    _scrollToBottom();
  }

  SavedFileRenameController? _captureSavedFileRename(String fileId) {
    final isV2 = vaultFiles.any(
      (file) => file.id == fileId && file.v2Available,
    );
    if ((!kEnableZkFileV2Rename && isV2) ||
        (kEnableZkFileV2Rename && !kEnableZkLegacyFileRename &&
            zk_mvk_store.ZkActiveMvk.current() != null && !isV2)) {
      return null;
    }
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultId = app.vaultId;
    final vaultName = app.vaultName;
    final cryptoContext = VaultCryptoRegistry.current;
    final mvk = zk_mvk_store.ZkActiveMvk.current();
    final privateFile = kPrivateOnlyUnlockEnabled && mvk != null &&
        (isV2 ? kEnableZkFileV2Rename : kEnableZkLegacyFileRename);
    final handle = app.vaultHandle;
    final sessionEpoch = app._sessionEpoch;
    final foregroundEpoch = app._sessionProbeEpoch;
    final generation = st.SessionTermination.instance.generation;
    final deviceId = apiClientDeviceId();
    bool current() => mounted && app.authed && app.unlocked &&
        app._sessionForeground && !app.sessionVerificationBlocked &&
        token != null && vaultId != null && vaultName != null &&
        app.sessionToken == token && app.vaultId == vaultId &&
        app.vaultName == vaultName && app.vaultHandle == handle &&
        app._sessionEpoch == sessionEpoch &&
        app._sessionProbeEpoch == foregroundEpoch &&
        apiClientDeviceId() == deviceId &&
        mvk != null &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId &&
        (privateFile
            ? cryptoContext == null &&
                VaultCryptoRegistry.current == null &&
                PrivateZkPinTransportSession.active &&
                handle != null && handle.isNotEmpty &&
                zk_mvk_store.ZkActiveMvk.currentVaultHandle() == handle
            : cryptoContext != null &&
                cryptoContext.vaultId == vaultId &&
                cryptoContext.vaultName == vaultName &&
                identical(VaultCryptoRegistry.current, cryptoContext)) &&
        identical(zk_mvk_store.ZkActiveMvk.current(), mvk) &&
        st.SessionTermination.instance.generation == generation &&
        !st.SessionTermination.instance.isTerminated;
    if (!current() || fileId.isEmpty) return null;
    return SavedFileRenameController(fileId: fileId, accessIsCurrent: current);
  }

  void _applyCommittedFileRename(String fileId, String name) {
    setState(() {
      _savedFileLabelMutationGeneration++;
      vaultFiles = [
        for (final file in vaultFiles)
          if (file.id == fileId)
            _VaultStoredFile(
              id: file.id, fileName: file.fileName, savedName: name,
              contentType: file.contentType, assetType: file.assetType,
              fileSize: file.fileSize, needsNaming: false,
              v2Retired: file.v2Retired,
              v2Ready: file.v2Ready,
              cloudAnalysisAllowed: file.cloudAnalysisAllowed,
              cloudAnalysisEligible: file.cloudAnalysisEligible,
              relativePath: file.relativePath,
            )
          else file,
      ];
      final tree = _folderTreeData;
      if (tree != null) {
        _folderTreeData = FolderTreeData(
          path: tree.path, breadcrumbs: tree.breadcrumbs, folders: tree.folders,
          files: [
            for (final row in tree.files)
              if ('${row['id']}' == fileId)
                {...row, 'saved_name': name, 'needs_naming': false}
              else row,
          ],
        );
      }
      for (var i = 0; i < msgs.length; i++) {
        final msg = msgs[i];
        if (msg.kind == ChatMessage.kVaultFile && msg.fileId == fileId) {
          msgs[i] = _Msg(
            msg.role, msg.text, kind: msg.kind, fileId: msg.fileId,
            fileName: msg.fileName, mimeType: msg.mimeType,
            payload: {...?msg.payload, 'saved_name': name},
            attachments: msg.attachments, createdAt: msg.createdAt,
          );
        }
      }
    });
  }

  Future<SavedFileRenameOutcome> _commitSavedFileRename(
    SavedFileRenameController controller, String name,
  ) async {
    if (!_fileRenamesInFlight.add(controller.fileId)) {
      return SavedFileRenameOutcome.inFlight;
    }
    if (mounted) setState(() {});
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultName = app.vaultName;
    try {
      return await controller.save(
        name: name,
        write: (normalizedName) async {
          if (token == null || vaultName == null ||
              !controller.accessIsCurrent()) {
            throw StateError('File rename session changed.');
          }
          final client = VaultAIClient(baseUrl: backendBaseUrl);
          final isV2 = vaultFiles.any(
            (file) => file.id == controller.fileId && file.v2Available,
          );
          if (kEnableZkFileV2Rename && !kEnableZkLegacyFileRename &&
              zk_mvk_store.ZkActiveMvk.current() != null && !isV2) {
            throw StateError('Private file changed. Refresh and try again.');
          }
          if (isV2) {
            if (!kEnableZkFileV2Rename || !kEnableFileV2UiRead) {
              throw StateError('Private file rename is unavailable.');
            }
            final proofToken = await resolveZkActionProof(
              promptForPrivateSession: kPrivateOnlyUnlockEnabled,
              promptPin: () => _promptForActionPin(
                context, 'Verify file rename',
              ),
              cachedPin: _VaultCrypto.currentPinOrThrow,
              verifyPin: (pin) {
                if (!controller.accessIsCurrent()) {
                  throw StateError('File rename session changed.');
                }
                return _zkActionProof(app, token, pin);
              },
            );
            if (proofToken == null) throw const _ZkActionPromptCancelled();
            if (!controller.accessIsCurrent()) {
              throw StateError('File rename session changed.');
            }
            await client.renameAvailableV2File(
              authToken: token,
              fileId: controller.fileId,
              savedName: normalizedName,
              zkProofToken: proofToken,
              responseIsCurrent: controller.accessIsCurrent,
            );
          } else {
            final pin = kEnableZkLegacyFileRename
                ? null : await _VaultCrypto.currentPinOrThrow();
            await client.nameVaultFile(
              vaultName: vaultName, fileId: controller.fileId,
              savedName: normalizedName, pin: pin, authToken: token,
              requireCiphertext: true,
              responseIsCurrent: controller.accessIsCurrent,
            );
          }
        },
        onCommitted: (normalizedName) =>
            _applyCommittedFileRename(controller.fileId, normalizedName),
      );
    } on _ZkActionPromptCancelled {
      return SavedFileRenameOutcome.cancelled;
    } finally {
      _fileRenamesInFlight.remove(controller.fileId);
      if (mounted) setState(() {});
    }
  }

  Future<void> _openSavedFileRename(_VaultStoredFile file) async {
    if (file.v2Available && !kEnableZkFileV2Rename) {
      _showSnack('Renaming this file is not available yet.');
      return;
    }
    if (kEnableZkFileV2Rename && !kEnableZkLegacyFileRename &&
        zk_mvk_store.ZkActiveMvk.current() != null && !file.v2Available) {
      _showSnack('This file needs a private file upgrade before renaming.');
      return;
    }
    if (_fileRenameDialogOpen || sending || _pendingLocalDelete != null ||
        _fileDeletesInFlight.contains(file.id) ||
        _fileRenamesInFlight.contains(file.id)) {
      return;
    }
    final controller = _captureSavedFileRename(file.id);
    if (controller == null) {
      _showSnack('Unlock your vault before renaming a file.');
      return;
    }
    _fileRenameDialogOpen = true;
    try {
      final saved = await showDialog<bool>(
        context: context, useRootNavigator: false, barrierDismissible: false,
        builder: (_) => SavedFileRenameDialog(
          initialName: file.savedName?.trim().isNotEmpty == true
              ? file.savedName! : file.fileName,
          controller: controller,
          onSave: (name) => _commitSavedFileRename(controller, name),
        ),
      );
      if (saved == true && controller.accessIsCurrent()) {
        _showSnack('File renamed.');
      }
    } finally {
      _fileRenameDialogOpen = false;
      controller.cancel();
    }
  }

  Future<bool> _trySavedFileRenameCommand(
    String text, {bool Function()? accessIsCurrent,
  }) async {
    if (attachments.isNotEmpty) return false;
    final command = parseSavedFileRenameCommand(text);
    if (command == null) return false;
    if (accessIsCurrent?.call() == false) return true;
    final error = savedFileNameValidationError(command.name);
    if (error != null) {
      _appendLocalVaultReply(text, '$error Nothing was changed.');
      return true;
    }
    if (vaultFiles.isEmpty && !loadingFiles) await _loadVaultFiles();
    if (!mounted || accessIsCurrent?.call() == false) return true;
    final result = resolveLocalVaultFileLookupResult(
      query: command.target,
      files: vaultFiles.map((file) => VaultLocalFileLookupEntry(
        id: file.id, fileName: file.fileName, savedName: file.savedName,
        mimeType: file.contentType, assetType: file.assetType,
        relativePath: file.relativePath, sizeBytes: file.fileSize,
      )),
    );
    final match = result.match;
    if (result.isAmbiguous || match == null) {
      if (accessIsCurrent?.call() == false) return true;
      _appendLocalVaultReply(text, result.isAmbiguous
          ? 'Several files match "${command.target}". Open Files and use '
              'Rename on the exact file. Nothing was changed.'
          : 'No saved file matches "${command.target}". Nothing was changed.');
      return true;
    }
    final currentFile = vaultFiles.firstWhere(
      (file) => file.id == match.entry.id,
    );
    final currentName = currentFile.savedName?.trim().isNotEmpty == true
        ? currentFile.savedName!.trim() : currentFile.fileName.trim();
    if (normalizeSavedFileName(command.name) == currentName) {
      _appendLocalVaultReply(text, 'The file already has that name. Nothing was changed.');
      return true;
    }
    final controller = _captureSavedFileRename(match.entry.id);
    if (controller == null) {
      final retired = vaultFiles.any(
        (file) => file.id == match.entry.id && file.v2Available,
      );
      _appendLocalVaultReply(text,
          retired && !kEnableZkFileV2Rename
              ? 'Renaming this file is not available yet.'
              : (kEnableZkFileV2Rename || kPrivateOnlyUnlockEnabled) &&
                      !kEnableZkLegacyFileRename &&
                      zk_mvk_store.ZkActiveMvk.current() != null && !retired
                  ? 'This file needs a private file upgrade before renaming.'
                  : 'Unlock your vault before renaming a file.');
      return true;
    }
    try {
      final outcome = await _commitSavedFileRename(controller, command.name);
      if (!controller.accessIsCurrent() ||
          accessIsCurrent?.call() == false) {
        return true;
      }
      _appendLocalVaultReply(text, outcome == SavedFileRenameOutcome.saved
          ? 'Renamed the file to "${normalizeSavedFileName(command.name)}".'
          : outcome == SavedFileRenameOutcome.cancelled
              ? 'File rename cancelled. Nothing was changed.'
          : outcome == SavedFileRenameOutcome.stale
              ? 'Vault access changed. Nothing was changed.'
              : 'This file is already being renamed. Nothing else was changed.');
    } catch (_) {
      if (controller.accessIsCurrent() &&
          accessIsCurrent?.call() != false) {
        _appendLocalVaultReply(text, 'Could not rename the file. Please try again.');
      }
    }
    return true;
  }

  bool Function()? _captureSavedFileDeleteAccess(String fileId) {
    if (!mounted || fileId.isEmpty) return null;
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultId = app.vaultId;
    final vaultName = app.vaultName;
    final handle = app.vaultHandle;
    final cryptoContext = VaultCryptoRegistry.current;
    final mvk = zk_mvk_store.ZkActiveMvk.current();
    final privateFile = kPrivateOnlyUnlockEnabled &&
        kEnableZkLegacyFileDeleteProof && handle?.isNotEmpty == true;
    final sessionEpoch = app._sessionEpoch;
    final foregroundEpoch = app._sessionProbeEpoch;
    final generation = st.SessionTermination.instance.generation;
    final deviceId = apiClientDeviceId();
    bool current() => mounted && app.authed && app.unlocked &&
        app._sessionForeground && !app.sessionVerificationBlocked &&
        token != null && vaultId != null && vaultName != null &&
        app.sessionToken == token && app.vaultId == vaultId &&
        app.vaultName == vaultName && app.vaultHandle == handle &&
        app._sessionEpoch == sessionEpoch &&
        app._sessionProbeEpoch == foregroundEpoch &&
        apiClientDeviceId() == deviceId &&
        (privateFile
            ? cryptoContext == null && VaultCryptoRegistry.current == null &&
                mvk != null && PrivateZkPinTransportSession.active &&
                zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId &&
                zk_mvk_store.ZkActiveMvk.currentVaultHandle() == handle
            : cryptoContext != null &&
                cryptoContext.vaultId == vaultId &&
                cryptoContext.vaultName == vaultName &&
                identical(VaultCryptoRegistry.current, cryptoContext)) &&
        identical(zk_mvk_store.ZkActiveMvk.current(), mvk) &&
        st.SessionTermination.instance.generation == generation &&
        !st.SessionTermination.instance.isTerminated;
    return current() ? current : null;
  }

  void _startFileDeleteConfirmation(_VaultStoredFile file) {
    if (!mounted || file.id.isEmpty || _pendingLocalDelete != null ||
        _fileDeletesInFlight.contains(file.id) ||
        _fileRenamesInFlight.contains(file.id)) {
      return;
    }
    if (attachments.isNotEmpty) {
      _showSnack('Save or remove queued attachments before deleting a file.');
      return;
    }
    final current = _captureSavedFileDeleteAccess(file.id);
    if (current == null) {
      _showSnack('Unlock your vault before deleting a file.');
      return;
    }
    final label = file.savedName?.trim().isNotEmpty == true
        ? file.savedName!.trim() : file.fileName;
    setState(() {
      selectedSection = _DashboardSection.chat;
      input.clear();
      _pendingLocalDelete = _VaultLocalDeleteTarget(
        kind: VaultLocalContentKind.file,
        id: file.id,
        label: label,
        accessIsCurrent: current,
      );
      msgs.add(_Msg('user', 'Delete "$label" file from my vault'));
      msgs.add(_Msg('assistant',
          'Permanently delete the "$label" file? Reply yes or no.'));
    });
    _scrollToBottom();
  }

  Future<void> _previewLocalAttachment(_Attachment attachment) async {
    await showDialog(
      context: context,
      useRootNavigator: false,
      builder: (dCtx) => AlertDialog(
        title: Text(attachment.name),
        content: Text(
          'Type: ${attachment.mimeType ?? 'unknown'}\n'
          'Size: ${_formatBytes(attachment.size)}\n\n'
          'Preview opens after the file is saved to your vault.',
        ),
        actions: [
          TextButton(
              key: const Key('attachment_preview_dialog_close'),
              onPressed: () => Navigator.pop(dCtx),
              child: const Text('Close')),
        ],
      ),
    );
  }

  Future<Map<String, dynamic>> _chunkedUpload({
    required VaultAIClient client,
    required String vaultName,
    required String pin,
    required String authToken,
    required List<int> keyBytes,
    required String filename,
    required String? mimeType,
    required Uint8List bytes,
    required void Function(double progress) onProgress,
    bool isBatchUpload = false,
    String? relativePath,
    String? importId,
    String? contentSha256,
  }) async {
    final init = await client.initChunkedUpload(
      vaultName: vaultName,
      pin: pin,
      authToken: authToken,
      filename: filename,
      contentType: mimeType,
      totalBytes: bytes.length,
      chunkSize: kChunkedUploadChunkBytes,
      isBatchUpload: isBatchUpload,
      relativePath: relativePath,
      importId: importId,
      contentSha256: contentSha256,
    );

    final fileId = init['file_id'] as String;
    final uploadToken = init['upload_token'] as String;
    final chunkSize = (init['chunk_size'] as num).toInt();
    final chunkCount = (init['chunk_count'] as num).toInt();

    try {
      for (var i = 0; i < chunkCount; i++) {
        final start = i * chunkSize;
        final end = (i == chunkCount - 1) ? bytes.length : start + chunkSize;
        final slice = bytes.sublist(start, end);

        final frame = await encryptChunk(
          plaintext: slice,
          key: keyBytes,
          chunkIndex: i,
        );

        await client.uploadChunk(
          authToken: authToken,
          fileId: fileId,
          chunkIndex: i,
          uploadToken: uploadToken,
          chunkFrameBytes: frame,
        );
        onProgress((i + 1) / chunkCount);
      }

      final fin = await client.finalizeChunkedUpload(
        authToken: authToken,
        uploadToken: uploadToken,
        fileId: fileId,
      );

      return {
        'status': 'uploaded',
        'file_id': fileId,
        'filename': filename,
        'content_type': mimeType,
        'size': (fin['file_size'] as num?)?.toInt() ?? bytes.length,
        'message': 'Uploaded $filename.',
      };
    } catch (e) {
      try {
        await client.abortChunkedUpload(
          authToken: authToken,
          uploadToken: uploadToken,
          fileId: fileId,
        );
      } catch (_) {}
      rethrow;
    }
  }

  void _cancelActiveUploads() {
    if (!mounted) return;
    if (!_uploadQueue.isBusy) return;

    final ctx = _currentUploadContext;
    if (ctx?.importId != null) {
      ctx!.client
          .cancelImport(
            vaultName: ctx.vaultName,
            pin: ctx.zkImportSessionOnly ? null : ctx.pin,
            authToken: ctx.authToken,
            importId: ctx.importId!,
            zkSessionOnly: ctx.zkImportSessionOnly,
          )
          .catchError((_) => <String, dynamic>{});
    }
    _uploadQueue.cancelAll();
    _showSnack('Upload cancelled.');
  }

  Future<bool> _chooseCloudAnalysisForLegacyUpload(int fileCount) async {
    if (!mounted) return false;
    return await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Analyze with OpenAI?'),
            content: Text(
              'You are saving ${fileCount == 1 ? 'one file' : '$fileCount files'}. '
              'Keep private saves without cloud AI analysis. If you allow '
              'analysis, the selected file names, extracted text, and '
              'audio or video may be sent to OpenAI for search and transcription. '
              'You can turn off future analysis in Files.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Keep private'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Allow for these files'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<_UploadAttachmentsOutcome> _uploadAttachments({
    required VaultAIClient client,
    required String vaultName,
    required String pin,
    required String authToken,
    required List<_Attachment> pendingAttachments,
    String? accompanyingText,
    bool showUploadMessages = true,
  }) async {
    final preUploadedIds = <String>[];
    final freshAttachments = <_Attachment>[];
    for (final a in pendingAttachments) {
      final existing = _findQueueJob(a.id);
      if (existing != null &&
          (existing.scopeSessionToken != authToken ||
              existing.scopeVaultId != context.read<AppState>().vaultId)) {
        throw StateError('Vault session changed. Select the file again.');
      }
      if (!a.uploaded &&
          existing?.status == UploadJobStatus.uploaded &&
          existing?.uploadedFileId != null) {
        a.uploaded = true;
        a.uploadedFileId = existing!.uploadedFileId;
      }
      if (a.uploaded && a.uploadedFileId != null) {
        preUploadedIds.add(a.uploadedFileId!);
      } else {
        freshAttachments.add(a);
      }
    }

    if (freshAttachments.isEmpty) {
      return _UploadAttachmentsOutcome(
        uploadedIds: preUploadedIds,
        autoNamedAny: false,
      );
    }

    final app = context.read<AppState>();
    if (kRequirePinFreeZkFiles &&
        app.vaultHandle?.isNotEmpty == true &&
        (!kEnableFileV2UiRead ||
            !kEnableNewFileV2Upload ||
            zk_mvk_store.ZkActiveMvk.current() == null)) {
      throw StateError('Private file upload requires an updated app.');
    }
    if (kEnableNewFileV2Upload &&
        !kEnableFileV2UiRead &&
        zk_mvk_store.ZkActiveMvk.current() != null) {
      throw StateError('Private file upload needs the V2 file reader');
    }
    final v2Mvk = kEnableNewFileV2Upload
        ? zk_mvk_store.ZkActiveMvk.current()
        : null;
    if (kEnableNewFileV2Upload &&
        v2Mvk == null &&
        app.vaultHandle?.isNotEmpty == true) {
      throw StateError('Vault encryption key changed. Unlock and try again.');
    }
    if (v2Mvk != null && freshAttachments.any(
        (attachment) => attachment.size > FileV2Writer.maxFileBytes)) {
      throw StateError('Private file uploads currently support up to 512 MiB per file.');
    }
    final allowCloudAnalysis = v2Mvk == null &&
        await _chooseCloudAnalysisForLegacyUpload(freshAttachments.length);
    if (!mounted) {
      return _UploadAttachmentsOutcome(
        uploadedIds: preUploadedIds, autoNamedAny: false,
      );
    }
    final hasAccompanyingText =
        accompanyingText != null && accompanyingText.isNotEmpty;
    final freshCount = freshAttachments.length;
    final isMultiFileBatch = freshCount >= 2;

    List<int>? keyBytes;
    final needsChunked =
        v2Mvk == null &&
        freshAttachments.any((a) => a.size >= kChunkedUploadThresholdBytes);
    if (needsChunked) {
      keyBytes = await _VaultCrypto.currentKeyBytesOrThrow();
    }

    final hasFolderContext = freshAttachments.any(
      (a) => a.relativePath != null,
    );
    final zkImportSessionOnly =
        signedImportOfferedForToken(authToken) ||
        (kEnableZkImportSessionActions && app.vaultHandle?.isNotEmpty == true);
    if (zkImportSessionOnly && hasFolderContext && v2Mvk == null) {
      throw StateError('Private folder import is not available yet');
    }
    final shouldCreateBatch =
        v2Mvk == null && (isMultiFileBatch || hasFolderContext);
    String? importId;
    if (shouldCreateBatch) {
      String? rootFolderName;
      for (final a in freshAttachments) {
        if (a.relativePath == null) continue;
        final firstSeg = a.relativePath!.split('/').first;
        if (firstSeg.isNotEmpty) {
          rootFolderName = firstSeg;
          break;
        }
      }
      final totalBytesPlanned = freshAttachments.fold<int>(
        0,
        (acc, a) => acc + a.size,
      );

      try {
        final batch = await client.startImport(
          vaultName: vaultName,
          pin: zkImportSessionOnly ? null : pin,
          authToken: authToken,
          zkSessionOnly: zkImportSessionOnly,
          rootFolderName: rootFolderName,
          totalFiles: freshAttachments.length,
          totalBytesPlanned: totalBytesPlanned,
        );
        importId = batch['import_id']?.toString();
      } on StorageLimitExceededException catch (e) {
        _showSnack(e.message);
        return _UploadAttachmentsOutcome(
          uploadedIds: preUploadedIds,
          autoNamedAny: false,
        );
      } catch (e) {
        if (kDebugMode) {
          debugPrint('startImport failed; proceeding without batch: $e');
        }
      }
    }

    for (final a in freshAttachments) {
      a.importId = importId;
    }

    _currentUploadContext = _UploadContext(
      client: client,
      vaultName: vaultName,
      pin: v2Mvk == null ? pin : '',
      authToken: authToken,
      vaultId: app.vaultId,
      v2Mvk: v2Mvk,
      keyBytes: keyBytes,
      accompanyingText: accompanyingText,
      isBatchUpload: isMultiFileBatch,
      zkImportSessionOnly: zkImportSessionOnly,
      allowCloudAnalysis: allowCloudAnalysis,
      uploadSafetyCapBytes: app.uploadSafetyCapBytes,
      importId: importId,
    );

    final jobs = <UploadJob>[];
    final retryIds = <String>[];
    for (final a in freshAttachments) {
      final existing = _findQueueJob(a.id);
      if (existing != null) {
        if (existing.status != UploadJobStatus.failed &&
            existing.status != UploadJobStatus.stoppedForStorage &&
            existing.status != UploadJobStatus.cancelled) {
          throw StateError('This upload is already in progress.');
        }
        // Keep the prepared V2 ciphertext and file ID on manual retry. A new
        // queue job would publish a second file after an uncertain response.
        retryIds.add(a.id);
      } else {
        jobs.add(
          UploadJob(
            id: a.id,
            name: a.name,
            displayName: a.displayName,
            kind: a.kind,
            size: a.size,
            mimeType: a.mimeType,
            relativePath: a.relativePath,
            importId: a.importId,
            readBytes: a.readBytes,
            scopeSessionToken: authToken,
            scopeVaultId: app.vaultId,
          ),
        );
      }
    }

    try {
      _uploadQueue.enqueueAll(jobs);
      for (final id in retryIds) {
        _uploadQueue.retry(id);
      }
      await _uploadQueue.waitForIdle();
    } finally {
      _currentUploadContext = null;
    }

    if (importId != null) {
      final cancelledByUser = _uploadQueue.jobs.any(
        (j) => j.status == UploadJobStatus.cancelled,
      );
      if (!cancelledByUser) {
        try {
          await client.completeImport(
            vaultName: vaultName,
            pin: zkImportSessionOnly ? null : pin,
            authToken: authToken,
            importId: importId,
            zkSessionOnly: zkImportSessionOnly,
            failedCountDelta: _uploadQueue.failedCount,
          );
        } catch (e) {
          if (kDebugMode) {
            debugPrint('completeImport failed: $e');
          }
        }
      }
    }

    final uploadedIds = <String>[...preUploadedIds];
    var autoNamedAny = false;
    int multiFileSavedCount = 0;

    for (final a in freshAttachments) {
      final job = _findQueueJob(a.id);
      if (job == null) continue;
      if (job.status != UploadJobStatus.uploaded ||
          job.uploadedFileId == null) {
        if (job.status == UploadJobStatus.failed) {
          _showSnack(
            'Upload failed: ${a.name}. Open the import panel to retry.',
          );
        }
        continue;
      }

      a.uploaded = true;
      a.uploadedFileId = job.uploadedFileId;
      uploadedIds.add(job.uploadedFileId!);

      final res = job.lastResult;
      final autoNamed = res?.autoNamed ?? false;
      final message = res?.message;

      if (isMultiFileBatch) {
        multiFileSavedCount += 1;
      } else if (showUploadMessages && message != null && message.isNotEmpty) {
        final shouldDisplay = autoNamed || !hasAccompanyingText;
        if (shouldDisplay) {
          _appendAssistantMessage(message);
        }
      }

      if (autoNamed) {
        autoNamedAny = true;
      }
    }

    if (showUploadMessages &&
        isMultiFileBatch &&
        !hasAccompanyingText &&
        (multiFileSavedCount > 0 ||
            _uploadQueue.skippedDuplicateCount > 0 ||
            _uploadQueue.renamedCount > 0 ||
            _uploadQueue.failedCount > 0)) {
      _appendAssistantMessage(
        formatImportSummary(
          savedCount: multiFileSavedCount,
          renamedCount: _uploadQueue.renamedCount,
          skippedDuplicateCount: _uploadQueue.skippedDuplicateCount,
          failedCount: _uploadQueue.failedCount,
        ),
      );
    }

    if (_uploadQueue.jobs.every((job) =>
        job.status == UploadJobStatus.uploaded ||
        job.status == UploadJobStatus.skippedDuplicate)) {
      _uploadQueue.clearTerminal();
    }

    return _UploadAttachmentsOutcome(
      uploadedIds: uploadedIds,
      autoNamedAny: autoNamedAny,
    );
  }

  _Msg? _tryParseAssistantStructuredMessage(String text) {
    if (kDebugMode) {
      debugPrint(
        '[chat_bubble_parse] enter '
        'buffer_len=${text.length} '
        'first_char=${text.isEmpty ? "(empty)" : text[0]} '
        'last_char=${text.isEmpty ? "(empty)" : text[text.length - 1]}',
      );
    }
    final maybeCard = vcs_parser.parseVaultChatCardMessage(text);
    if (maybeCard != null) {
      return maybeCard;
    }

    final trimmed = text.trim();
    if (!trimmed.startsWith('{') || !trimmed.endsWith('}')) return null;

    try {
      final decodedRaw = jsonDecode(trimmed);
      if (decodedRaw is! Map) return null;

      final Map<String, dynamic> decoded = decodedRaw is Map<String, dynamic>
          ? decodedRaw
          : decodedRaw.map<String, dynamic>(
              (k, v) => MapEntry(k.toString(), v),
            );
      final type = decoded['type']?.toString();
      if (type == ChatMessage.kCloudMediaApproval) {
        final kind = decoded['kind']?.toString() ?? '';
        final fileId = decoded['file_id']?.toString() ?? '';
        final code = decoded['approval_code']?.toString() ?? '';
        final digest = decoded['media_sha256']?.toString() ?? '';
        if (!{'image', 'pdf'}.contains(kind) || fileId.isEmpty ||
            !RegExp(r'^[a-f0-9]{32}$').hasMatch(code) ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
          return null;
        }
        final pageCount = decoded['page_count'];
        final renderLimit = decoded['render_limit'];
        if (kind == 'pdf' &&
            (pageCount is! int || pageCount < 1 || pageCount > 99 ||
             renderLimit is! int || renderLimit < pageCount ||
             renderLimit > 99)) {
          return null;
        }
        final pageDigestsRaw = decoded['page_sha256'];
        final pageDigests = pageDigestsRaw is List
            ? pageDigestsRaw.map((value) => value.toString()).toList()
            : const <String>[];
        if (kind == 'pdf' &&
            (pageDigests.length != pageCount ||
                pageDigests.any((value) =>
                    !RegExp(r'^[a-f0-9]{64}$').hasMatch(value)))) {
          return null;
        }
        final thumbnail = decoded['thumbnail_jpeg_base64']?.toString() ?? '';
        final pageThumbnailsRaw = decoded['page_thumbnails_jpeg_base64'];
        final pageThumbnails = pageThumbnailsRaw is List
            ? pageThumbnailsRaw.map((value) => value.toString()).toList()
            : const <String>[];
        return _Msg(
          'assistant',
          decoded['message']?.toString() ??
              'Review the image before sending it to OpenAI.',
          kind: ChatMessage.kCloudMediaApproval,
          fileId: fileId,
          fileName: decoded['file_name']?.toString(),
          mimeType: decoded['mime_type']?.toString(),
          payload: {
            'kind': kind,
            'approval_code': code,
            'question': decoded['question']?.toString() ?? '',
            if (decoded['search_query'] is String)
              'search_query': decoded['search_query'],
            'media_sha256': digest,
            'size_bytes': decoded['size_bytes'],
            if (kind == 'pdf') 'page_count': pageCount,
            if (kind == 'pdf') 'render_limit': renderLimit,
            if (kind == 'pdf') 'total_pages': decoded['total_pages'],
            if (kind == 'pdf') 'page_sha256': pageDigests,
            if (thumbnail.length <= 200000)
              'thumbnail_jpeg_base64': thumbnail,
            if (kind == 'pdf' && pageThumbnails.length == pageCount)
              'page_thumbnails_jpeg_base64': pageThumbnails.map(
                (value) => value.length <= 200000 ? value : '',
              ).toList(),
          },
        );
      }
      if (type == 'vault_file' || type == 'vault_image') {
        final payload = <String, dynamic>{};
        final relativePath = decoded['relative_path']?.toString();
        if (relativePath != null && relativePath.isNotEmpty) {
          payload['relative_path'] = relativePath;
        }
        final assetType = decoded['asset_type']?.toString();
        if (assetType != null && assetType.isNotEmpty) {
          payload['asset_type'] = assetType;
        }
        // The backend's active-entity follow-up dispatcher can attach
        // a pending_action (open/view/download) so the frontend
        // triggers the corresponding UI immediately on receipt — the
        // user asked "download it" and expects a download to start,
        // not another card to click through.
        final pending = decoded['pending_action']?.toString();
        if (pending != null && pending.isNotEmpty) {
          payload['pending_action'] = pending;
        }
        return _Msg(
          'assistant',
          decoded['message']?.toString() ?? 'Here is your file.',
          kind: 'vault_file',
          fileId: decoded['file_id']?.toString(),
          fileName: decoded['file_name']?.toString(),
          mimeType: decoded['content_type']?.toString(),
          payload: payload.isEmpty ? null : payload,
        );
      }
      if (type == 'vault_file_list') {
        final filesRaw = decoded['files'];
        final files = filesRaw is List
            ? filesRaw
                .whereType<Map>()
                .map((m) => m.cast<String, dynamic>())
                .toList()
            : const <Map<String, dynamic>>[];
        final payload = <String, dynamic>{
          'files': files,
        };
        final title = decoded['title']?.toString();
        if (title != null && title.isNotEmpty) {
          payload['title'] = title;
        }
        final requestedName = decoded['requested_name']?.toString();
        if (requestedName != null && requestedName.isNotEmpty) {
          payload['requested_name'] = requestedName;
        }
        if (decoded['count'] is int) {
          payload['count'] = decoded['count'];
        }
        if (decoded['total_count'] is int) {
          payload['total_count'] = decoded['total_count'];
        }
        if (decoded['more_count'] is int) {
          payload['more_count'] = decoded['more_count'];
        }
        return _Msg(
          'assistant',
          decoded['message']?.toString() ?? '',
          kind: 'vault_file_list',
          payload: payload,
        );
      }
      if (type == 'vault_inventory') {
        final payload = <String, dynamic>{
          if (decoded['total_files'] is int)
            'total_files': decoded['total_files'],
          if (decoded['total_bytes'] is int)
            'total_bytes': decoded['total_bytes'],
          if (decoded['folder_count'] is int)
            'folder_count': decoded['folder_count'],
          'top_folders': (decoded['top_folders'] is List)
              ? (decoded['top_folders'] as List)
                  .whereType<Map>()
                  .map((m) => m.cast<String, dynamic>())
                  .toList()
              : const <Map<String, dynamic>>[],
          'type_counts': (decoded['type_counts'] is Map)
              ? (decoded['type_counts'] as Map).cast<String, dynamic>()
              : const <String, dynamic>{},
          'recent_files': (decoded['recent_files'] is List)
              ? (decoded['recent_files'] as List)
                  .whereType<Map>()
                  .map((m) => m.cast<String, dynamic>())
                  .toList()
              : const <Map<String, dynamic>>[],
        };
        return _Msg(
          'assistant',
          decoded['message']?.toString() ?? '',
          kind: 'vault_inventory',
          payload: payload,
        );
      }
      if (type == 'travel_readiness') {
        final payload = <String, dynamic>{
          'confidence': decoded['confidence']?.toString() ?? 'blocked',
          'found': (decoded['found'] is List)
              ? (decoded['found'] as List).whereType<String>().toList()
              : const <String>[],
          'missing': (decoded['missing'] is List)
              ? (decoded['missing'] as List).whereType<String>().toList()
              : const <String>[],
          'expired': (decoded['expired'] is List)
              ? (decoded['expired'] as List)
                  .whereType<Map>()
                  .map((m) => m.cast<String, dynamic>())
                  .toList()
              : const <Map<String, dynamic>>[],
          'expiring_soon': (decoded['expiring_soon'] is List)
              ? (decoded['expiring_soon'] as List)
                  .whereType<Map>()
                  .map((m) => m.cast<String, dynamic>())
                  .toList()
              : const <Map<String, dynamic>>[],
        };
        return _Msg(
          'assistant',
          decoded['message']?.toString() ?? '',
          kind: 'travel_readiness',
          payload: payload,
        );
      }
      if (type == 'credential_files') {
        final filesRaw = decoded['files'];
        final files = filesRaw is List
            ? filesRaw
                .whereType<Map>()
                .map((m) => m.cast<String, dynamic>())
                .toList()
            : const <Map<String, dynamic>>[];
        final sectionsRaw = decoded['sections'];
        final sections = sectionsRaw is Map
            ? sectionsRaw.cast<String, dynamic>()
            : const <String, dynamic>{};
        final actionsRaw = decoded['actions'];
        final actions = actionsRaw is List
            ? actionsRaw
                .whereType<Map>()
                .map((m) => m.cast<String, dynamic>())
                .toList()
            : const <Map<String, dynamic>>[];
        final payload = <String, dynamic>{
          'files': files,
          'sections': sections,
          'actions': actions,
          if (decoded['provider_approval'] is Map)
            'provider_approval':
                (decoded['provider_approval'] as Map).cast<String, dynamic>(),
          if (decoded['has_content_matches'] is bool)
            'has_content_matches': decoded['has_content_matches'],
          if (decoded['count'] is int) 'count': decoded['count'],
          if (decoded['scanned_count'] is int)
            'scanned_count': decoded['scanned_count'],
          if (decoded['not_scanned_count'] is int)
            'not_scanned_count': decoded['not_scanned_count'],
          if (decoded['is_partial'] is bool)
            'is_partial': decoded['is_partial'],
        };
        return _Msg(
          'assistant',
          decoded['message']?.toString() ?? '',
          kind: 'credential_files',
          payload: payload,
        );
      }
      if (type == 'deep_answer_progress') {
        final progress = (decoded['progress'] is Map)
            ? (decoded['progress'] as Map).cast<String, dynamic>()
            : const <String, dynamic>{};
        final payload = <String, dynamic>{
          if (decoded['job_id'] is String) 'job_id': decoded['job_id'],
          if (decoded['intent'] is String) 'intent': decoded['intent'],
          if (decoded['status'] is String) 'status': decoded['status'],
          'progress': progress,
          if (decoded['results'] is Map)
            'results': (decoded['results'] as Map).cast<String, dynamic>(),
        };
        return _Msg(
          'assistant',
          decoded['message']?.toString() ?? '',
          kind: 'deep_answer_progress',
          payload: payload,
        );
      }
      if (type == 'credential_extraction_review') {
        final recordsRaw = decoded['records'];
        final records = recordsRaw is List
            ? recordsRaw
                .whereType<Map>()
                .map((m) => m.cast<String, dynamic>())
                .toList()
            : const <Map<String, dynamic>>[];
        final fileRaw = decoded['file'];
        final fileMap = fileRaw is Map
            ? fileRaw.cast<String, dynamic>()
            : const <String, dynamic>{};
        final payload = <String, dynamic>{
          'records': records,
          'file': fileMap,
          if (decoded['count'] is int) 'count': decoded['count'],
          if (decoded['text_available'] is bool)
            'text_available': decoded['text_available'],
        };
        return _Msg(
          'assistant',
          decoded['message']?.toString() ?? '',
          kind: 'credential_extraction_review',
          payload: payload,
        );
      }
      if (type == 'file_disambiguation') {
        final filesRaw = decoded['files'];
        final files = filesRaw is List
            ? filesRaw
                .whereType<Map>()
                .map((m) => m.cast<String, dynamic>())
                .toList()
            : const <Map<String, dynamic>>[];
        final payload = <String, dynamic>{
          'files': files,
          'title': decoded['title']?.toString() ?? 'Which file do you mean?',
          if (decoded['context_kind'] is String)
            'context_kind': decoded['context_kind'],
          if (decoded['count'] is int) 'count': decoded['count'],
        };
        return _Msg(
          'assistant',
          decoded['message']?.toString() ?? '',
          kind: 'file_disambiguation',
          payload: payload,
        );
      }
      if (type == 'vault_brain_answer') {
        final evidenceRaw = decoded['evidence'];
        final evidence = evidenceRaw is List
            ? evidenceRaw
                .whereType<Map>()
                .map((m) => m.cast<String, dynamic>())
                .toList()
            : const <Map<String, dynamic>>[];
        final coverageRaw = decoded['coverage'];
        final coverage = coverageRaw is Map
            ? coverageRaw.cast<String, dynamic>()
            : const <String, dynamic>{};
        final payload = <String, dynamic>{
          'evidence': evidence,
          'coverage': coverage,
          if (decoded['provider_approval'] is Map)
            'provider_approval':
                (decoded['provider_approval'] as Map).cast<String, dynamic>(),
          if (decoded['intent'] is String) 'intent': decoded['intent'],
          if (decoded['no_evidence'] is bool)
            'no_evidence': decoded['no_evidence'],
          if (decoded['coverage_note'] is String)
            'coverage_note': decoded['coverage_note'],
          if (decoded['retrieval_mode'] is String)
            'retrieval_mode': decoded['retrieval_mode'],
          if (decoded['breadth'] is String) 'breadth': decoded['breadth'],
          if (decoded['continuation_available'] is bool)
            'continuation_available': decoded['continuation_available'],
          if (decoded['count'] is int) 'count': decoded['count'],
        };
        return _Msg(
          'assistant',
          decoded['message']?.toString() ?? '',
          kind: 'vault_brain_answer',
          payload: payload,
        );
      }
      if (type == 'secure_item_results') {
        final itemsRaw = decoded['items'];
        final items = itemsRaw is List
            ? itemsRaw
                .whereType<Map>()
                .map((m) => m.cast<String, dynamic>())
                .toList()
            : const <Map<String, dynamic>>[];
        final payload = <String, dynamic>{
          'items': items,
          if (decoded['count'] is int) 'count': decoded['count'],
          if (decoded['reveal'] is bool) 'reveal': decoded['reveal'],
          if (decoded['display_mode'] is String)
            'display_mode': decoded['display_mode'],
          if (decoded['category_filter'] is String)
            'category_filter': decoded['category_filter'],
          if (decoded['schema_version'] is String)
            'schema_version': decoded['schema_version'],
          if (decoded['copy_version'] is String)
            'copy_version': decoded['copy_version'],
          if (decoded['message'] is String) 'message': decoded['message'],
        };
        return _Msg(
          'assistant',
          decoded['message']?.toString() ?? '',
          kind: 'secure_item_results',
          payload: payload,
        );
      }
      if (type == 'vault_chat_card') {
        final intent = decoded['intent']?.toString() ?? '';
        final cardRaw = decoded['card'];
        final card = cardRaw is Map
            ? cardRaw.cast<String, dynamic>()
            : const <String, dynamic>{};
        final schema = decoded['schema']?.toString() ?? '';
        final payload = <String, dynamic>{
          'intent': intent,
          'card': card,
          if (schema.isNotEmpty) 'schema': schema,
        };
        return _Msg(
          'assistant',
          decoded['message']?.toString() ?? '',
          kind: 'vault_chat_card',
          payload: payload,
        );
      }
      if (type == 'crypto_wallet_action') {
        final payload = <String, dynamic>{
          'intent': decoded['intent']?.toString() ?? '',
          if (decoded['asset'] is String) 'asset': decoded['asset'],
          if (decoded['network'] is String) 'network': decoded['network'],
          if (decoded['amount'] is String) 'amount': decoded['amount'],
          if (decoded['amountUnit'] is String)
            'amountUnit': decoded['amountUnit'],
          if (decoded['destinationAddress'] is String)
            'destinationAddress': decoded['destinationAddress'],
          if (decoded['blockedReason'] is String)
            'blockedReason': decoded['blockedReason'],
          if (decoded['engineEnabled'] is bool)
            'engineEnabled': decoded['engineEnabled'],
        };
        return _Msg(
          'assistant',
          decoded['message']?.toString() ?? '',
          kind: 'crypto_wallet_action',
          payload: payload,
        );
      }
      if (type == 'file_search_results') {
        final resultsRaw = decoded['results'];
        final results = resultsRaw is List
            ? resultsRaw
                .whereType<Map>()
                .map((m) => m.cast<String, dynamic>())
                .toList()
            : const <Map<String, dynamic>>[];

        final schemaVersion = (decoded['schema_version'] as String?)?.trim();
        final copyVersion = (decoded['copy_version'] as String?)?.trim();
        if (kDebugMode) {
          print(
            '[file_search_results] '
            'schema_version=${schemaVersion ?? "(missing)"} '
            'copy_version=${copyVersion ?? "(missing)"} '
            'is_complete=${decoded['is_complete']} '
            'count=${decoded['count']}',
          );
        }
        final payload = <String, dynamic>{
          'results': results,
          if (decoded['query'] is String) 'query': decoded['query'],
          if (decoded['count'] is int) 'count': decoded['count'],
          if (decoded['pending_count'] is int)
            'pending_count': decoded['pending_count'],
          if (decoded['is_complete'] is bool)
            'is_complete': decoded['is_complete'],
          if (decoded['incomplete_reason'] is String)
            'incomplete_reason': decoded['incomplete_reason'],
          if (decoded['query_kind'] is String)
            'query_kind': decoded['query_kind'],
          if (decoded['weak_hits_dropped'] is int)
            'weak_hits_dropped': decoded['weak_hits_dropped'],
          if (schemaVersion != null && schemaVersion.isNotEmpty)
            'schema_version': schemaVersion,
          if (copyVersion != null && copyVersion.isNotEmpty)
            'copy_version': copyVersion,
          if (decoded['requested_person_name'] is String)
            'requested_person_name': decoded['requested_person_name'],
          if (decoded['candidate_id_docs_count'] is int)
            'candidate_id_docs_count': decoded['candidate_id_docs_count'],
          if (decoded['name_mismatch_count'] is int)
            'name_mismatch_count': decoded['name_mismatch_count'],
        };
        return _Msg(
          'assistant',
          decoded['message']?.toString() ?? '',
          kind: 'file_search_results',
          payload: payload,
        );
      }
      if (type == 'related_files_graph') {
        final relsRaw = decoded['relationships'];
        final relationships = relsRaw is List
            ? relsRaw
                .whereType<Map>()
                .map((m) => m.cast<String, dynamic>())
                .toList()
            : const <Map<String, dynamic>>[];
        final anchorRaw = decoded['anchor'];
        final anchor = anchorRaw is Map<String, dynamic>
            ? anchorRaw
            : (anchorRaw is Map
                ? anchorRaw.cast<String, dynamic>()
                : const <String, dynamic>{});
        final payload = <String, dynamic>{
          'anchor': anchor,
          'relationships': relationships,
          if (decoded['count'] is int) 'count': decoded['count'],
        };
        return _Msg(
          'assistant',
          decoded['message']?.toString() ?? '',
          kind: 'related_files_graph',
          payload: payload,
        );
      }
      if (type == 'vault_relationship_clusters') {
        final clustersRaw = decoded['clusters'];
        final clusters = clustersRaw is List
            ? clustersRaw
                .whereType<Map>()
                .map((m) => m.cast<String, dynamic>())
                .toList()
            : const <Map<String, dynamic>>[];
        final payload = <String, dynamic>{
          'clusters': clusters,
          if (decoded['count'] is int) 'count': decoded['count'],
        };
        return _Msg(
          'assistant',
          decoded['message']?.toString() ?? '',
          kind: 'vault_relationship_clusters',
          payload: payload,
        );
      }
      if (type == 'related_files') {
        final resultsRaw = decoded['results'];
        final results = resultsRaw is List
            ? resultsRaw
                .whereType<Map>()
                .map((m) => m.cast<String, dynamic>())
                .toList()
            : const <Map<String, dynamic>>[];
        final anchorRaw = decoded['anchor'];
        final anchor = anchorRaw is Map
            ? anchorRaw.cast<String, dynamic>()
            : const <String, dynamic>{};
        final payload = <String, dynamic>{
          'anchor': anchor,
          'results': results,
          if (decoded['count'] is int) 'count': decoded['count'],
        };
        return _Msg(
          'assistant',
          decoded['message']?.toString() ?? '',
          kind: 'related_files',
          payload: payload,
        );
      }

      final fallbackMessage = decoded['message']?.toString();
      if (type != null &&
          fallbackMessage != null &&
          fallbackMessage.isNotEmpty) {
        return _Msg('assistant', fallbackMessage);
      }

      if (type != null && type.isNotEmpty) {
        if (kDebugMode) {
          print(
            '[structured_message_parse] recognised envelope type '
            '"$type" but no matching renderer or fallback message. '
            'Displaying safe fallback so user never sees raw JSON.',
          );
        }
        return _Msg(
          'assistant',
          'I received a response but I can\'t render it here yet. '
              'Please make sure the app is up to date.',
        );
      }
    } catch (_) {}

    if (trimmed.length > 20 &&
        (trimmed.contains('"schema"') ||
            trimmed.contains('"cardType"') ||
            trimmed.contains('"type"'))) {
      if (kDebugMode) {
        print(
          '[structured_message_parse] JSON-shaped payload with no '
          'recognised type; showing safe fallback.',
        );
      }
      return _Msg(
        'assistant',
        'I received a response but I can\'t display it. '
            'Please try again.',
      );
    }

    return null;
  }

  Future<({Uint8List bytes, String? contentType, String fileName})>
      _fetchVaultFile({
    required VaultAIClient client,
    required String vaultName,
    required String authToken,
    required String fileId,
    required String fallbackFileName,
    required String? fallbackMime,
    bool requireReadyV2 = false,
    bool requirePinFreeChat = false,
  }) async {
    final pinFreeLegacyDownloadOffered = ZkPinFreeFileSession.instance
        .downloadOfferedForToken(authToken);
    if (pinFreeLegacyDownloadOffered &&
        zk_mvk_store.ZkActiveMvk.current() == null) {
      throw StateError('Vault encryption key is unavailable');
    }
    final pinFreeZkFile = kRequirePinFreeZkFiles &&
        context.read<AppState>().vaultHandle?.isNotEmpty == true;
    if (pinFreeZkFile &&
        (!kEnableFileV2UiRead || zk_mvk_store.ZkActiveMvk.current() == null)) {
      throw StateError('Unlock your private files on an updated app.');
    }
    if (requireReadyV2 &&
        (!kEnableFileV2UiRead || zk_mvk_store.ZkActiveMvk.current() == null)) {
      throw StateError('Private file access is unavailable.');
    }
    final availableV2 = kEnableFileV2UiRead &&
        zk_mvk_store.ZkActiveMvk.current() != null &&
        await client.isAvailableV2File(
          authToken: authToken,
          fileId: fileId,
          allowDisabledRoute:
              pinFreeLegacyDownloadOffered && !requireReadyV2,
        );
    final readRoute = chooseVaultFileReadRoute(
      v2Available: availableV2,
      requireReadyV2: requireReadyV2,
      requirePinFreeChat: requirePinFreeChat,
      strictPinFreeFiles: pinFreeZkFile,
      signedPrivateChatOffered: signedPrivateChatOfferedForToken(authToken),
      signedLegacyDownloadOffered: pinFreeLegacyDownloadOffered,
    );
    if (readRoute == VaultFileReadRoute.proofBoundLegacy) {
      return _fetchPinFreeChatLegacyFile(
        client: client,
        vaultName: vaultName,
        authToken: authToken,
        fileId: fileId,
        fallbackFileName: fallbackFileName,
        fallbackMime: fallbackMime,
      );
    }
    if (readRoute == VaultFileReadRoute.v2) {
      final v2 = await client.downloadAvailableV2File(
        authToken: authToken,
        fileId: fileId,
      );
      return (
        bytes: v2.bytes,
        contentType: v2.manifest.contentType ?? fallbackMime,
        fileName: v2.manifest.displayName,
      );
    }
    if (pinFreeLegacyDownloadOffered) {
      final app = context.read<AppState>();
      final mvk = zk_mvk_store.ZkActiveMvk.current();
      final vaultId = app.vaultId;
      final legacyKey = vaultId == null ? null :
          _VaultCrypto._keyCache[_VaultCrypto._ck(vaultId, vaultName)];
      final sessionEpoch = app._sessionEpoch;
      final foregroundEpoch = app._sessionProbeEpoch;
      final terminationGeneration = st.SessionTermination.instance.generation;
      if (app.vaultHandle?.isNotEmpty != true || mvk == null ||
          vaultId == null || legacyKey == null) {
        throw StateError('Unlock this older file before downloading it.');
      }
      bool currentAccess() => mounted && app.authed && app.unlocked &&
          app._sessionForeground && !app.sessionVerificationBlocked &&
          app.sessionToken == authToken && app.vaultId == vaultId &&
          app.vaultName == vaultName &&
          app._sessionEpoch == sessionEpoch &&
          app._sessionProbeEpoch == foregroundEpoch &&
          st.SessionTermination.instance.generation == terminationGeneration &&
          !st.SessionTermination.instance.isTerminated &&
          identical(zk_mvk_store.ZkActiveMvk.current(), mvk) &&
          identical(_VaultCrypto._keyCache[_VaultCrypto._ck(vaultId, vaultName)],
              legacyKey);
      Future<Map<String, dynamic>> post(
        String path, Map<String, dynamic> body,
      ) async {
        if (!currentAccess()) throw StateError('Vault session changed');
        if (path != '/vault/legacy-ciphertext/export/start' &&
            path != '/vault/legacy-ciphertext/export/page') {
          throw StateError('Unsupported older file export route');
        }
        final result = await _zkHttpPost(
          path, body, bearerToken: authToken,
        );
        if (!currentAccess()) throw StateError('Vault session changed');
        return result;
      }
      Future<String> proofProvider() async {
        if (!currentAccess()) throw StateError('Vault session changed');
        final proof = await resolveZkActionProof(
          promptForPrivateSession: true,
          promptPin: () => _promptForActionPin(context, 'Verify file download'),
          cachedPin: _VaultCrypto.currentPinOrThrow,
          verifyPin: (pin) {
            if (!currentAccess()) throw StateError('Vault session changed');
            return _zkActionProof(app, authToken, pin);
          },
        );
        if (proof == null) throw const _ZkActionPromptCancelled();
        if (!currentAccess()) throw StateError('Vault session changed');
        return proof;
      }
      final inventory = await client.listZkFileMetadata(
        authToken: authToken,
      );
      if (!currentAccess()) throw StateError('Vault session changed');
      final matches = (inventory['files'] as List)
          .whereType<Map<String, dynamic>>()
          .where((row) => row['id'] == fileId)
          .toList();
      if (matches.length != 1) {
        throw const FormatException('Older file is unavailable');
      }
      final listed = matches.single;
      final listedFileName = listed['saved_name'] is String &&
              (listed['saved_name'] as String).trim().isNotEmpty
          ? listed['saved_name'] as String
          : listed['file_name'] is String &&
                  (listed['file_name'] as String).trim().isNotEmpty
              ? listed['file_name'] as String
              : fallbackFileName;
      final listedMime = listed['content_type'] is String &&
              (listed['content_type'] as String).trim().isNotEmpty
          ? listed['content_type'] as String
          : fallbackMime;
      final storageMode = listed['storage_mode'] ?? 'inline';
      if (storageMode == 'chunked' || storageMode == 'chunks') {
        final proof = await proofProvider();
        final manifest = await client.getZkLegacyChunkedManifest(
          authToken: authToken,
          fileId: fileId,
          zkProofToken: proof,
          accessGuard: () {
            if (!currentAccess()) throw StateError('Vault session changed');
          },
        );
        if (!currentAccess() ||
            manifest['file_size'] != listed['file_size'] ||
            manifest['chunk_size'] != listed['chunk_size'] ||
            manifest['chunk_count'] != listed['chunk_count']) {
          throw const FormatException('Older file changed before download');
        }
        final keyBytes = await _VaultCrypto.currentKeyBytesOrThrow();
        if (!currentAccess()) throw StateError('Vault session changed');
        final bytes = await legacy_chunked_download.LegacyChunkedLocalDownload(
          readEncryptedFrame: (index) => client.downloadChunk(
            authToken: authToken,
            fileId: fileId,
            chunkIndex: index,
            downloadToken: manifest['download_token'] as String,
          ),
          legacyKey: keyBytes,
          accessIsCurrent: currentAccess,
        ).read(
          fileSize: manifest['file_size'] as int,
          chunkSize: manifest['chunk_size'] as int,
          chunkCount: manifest['chunk_count'] as int,
        );
        final refreshed = await client.listZkFileMetadata(
          authToken: authToken,
        );
        if (!currentAccess()) throw StateError('Vault session changed');
        final currentRows = (refreshed['files'] as List)
            .whereType<Map<String, dynamic>>()
            .where((row) => row['id'] == fileId)
            .toList();
        if (currentRows.length != 1) {
          throw const FormatException('Older file changed during download');
        }
        requireUnchangedLegacyFileMetadata(listed, currentRows.single);
        return (
          bytes: bytes,
          contentType: listedMime,
          fileName: listedFileName,
        );
      }
      if (storageMode != 'inline') {
        throw const FormatException('Unsupported older file storage');
      }
      var bound = _boundLegacyFileReadSession;
      if (bound == null || !identical(bound.owner, this) ||
          bound.token != authToken || bound.vaultId != vaultId ||
          !identical(bound.mvk, mvk) ||
          !identical(bound.legacyKey, legacyKey) ||
          bound.generation != terminationGeneration ||
          bound.sessionEpoch != sessionEpoch ||
          bound.foregroundEpoch != foregroundEpoch) {
        _clearLegacyFileReadSession();
        final export = legacy_export.LegacyCiphertextExportClient(
          post: post, proofProvider: proofProvider,
        );
        bound = _BoundLegacyFileReadSession(
          owner: this, token: authToken, vaultId: vaultId,
          mvk: mvk, legacyKey: legacyKey,
          generation: terminationGeneration,
          sessionEpoch: sessionEpoch,
          foregroundEpoch: foregroundEpoch,
          reader: legacy_file_read.LegacyFileReadSession(
            export: export,
            codec: legacy_codec.LegacyCiphertextMigrationCodec(
              legacyKey: legacyKey, mvk: mvk,
            ),
            isCurrent: currentAccess,
          ),
        );
        _boundLegacyFileReadSession = bound;
      }
      final opened = await bound.reader.readFileWith(fileId, (opened) async {
        requireUnchangedLegacyFileMetadata(
          listed, opened.sourceMetadata, sourceIsExport: true,
        );
        return opened;
      });
      if (!currentAccess()) throw StateError('Vault session changed');
      return (
        bytes: opened.bytes,
        contentType: listedMime,
        fileName: listedFileName,
      );
    }
    final pin = await _VaultCrypto.currentPinOrThrow();
    Map<String, dynamic>? manifest;
    try {
      manifest = await client.getDownloadManifest(
        authToken: authToken,
        vaultName: vaultName,
        pin: pin,
        fileId: fileId,
      );
    } catch (e) {
      final raw = e.toString().toLowerCase();
      final looksLikeMissingRoute =
          raw.contains('404') || raw.contains('not found');
      if (!looksLikeMissingRoute) rethrow;
      manifest = null;
    }

    if (manifest == null) {
      final payload = await client.downloadVaultFile(
        vaultName: vaultName,
        fileId: fileId,
        pin: pin,
        authToken: authToken,
      );
      final bytes = client.decodeDownloadedFileBytes(payload);
      return (
        bytes: bytes,
        contentType: fallbackMime,
        fileName: fallbackFileName,
      );
    }

    final mode = manifest['storage_mode']?.toString() ?? 'inline';
    final fileName = manifest['file_name']?.toString() ?? fallbackFileName;
    final mime = manifest['content_type']?.toString() ?? fallbackMime;

    if (mode == 'inline') {
      final payload = await client.downloadVaultFile(
        vaultName: vaultName,
        fileId: fileId,
        pin: pin,
        authToken: authToken,
      );
      final bytes = client.decodeDownloadedFileBytes(payload);
      return (bytes: bytes, contentType: mime, fileName: fileName);
    }

    if (mode != 'chunked' && mode != 'chunks') {
      throw Exception('Unsupported storage_mode from backend: $mode');
    }

    final keyBytes = await _VaultCrypto.currentKeyBytesOrThrow();
    final chunkCount = (manifest['chunk_count'] as num).toInt();
    final fileSize = (manifest['file_size'] as num).toInt();
    final downloadToken = manifest['download_token'] as String;

    final out = Uint8List(fileSize);
    var offset = 0;
    for (var i = 0; i < chunkCount; i++) {
      final frame = await client.downloadChunk(
        authToken: authToken,
        fileId: fileId,
        chunkIndex: i,
        downloadToken: downloadToken,
      );
      final plain = await decryptChunk(
        frame: frame,
        key: keyBytes,
        chunkIndex: i,
      );
      out.setRange(offset, offset + plain.length, plain);
      offset += plain.length;
    }
    if (offset != fileSize) {
      throw Exception(
        'Chunked download size mismatch (got $offset bytes, expected $fileSize).',
      );
    }
    return (bytes: out, contentType: mime, fileName: fileName);
  }

  /// Open one older chat-card file using a fresh OPAQUE proof and a local key.
  /// The card never falls through to the legacy PIN-bearing download route.
  Future<({Uint8List bytes, String? contentType, String fileName})>
      _fetchPinFreeChatLegacyFile({
    required VaultAIClient client,
    required String vaultName,
    required String authToken,
    required String fileId,
    required String fallbackFileName,
    required String? fallbackMime,
  }) async {
    final app = context.read<AppState>();
    final vaultId = app.vaultId;
    final mvk = zk_mvk_store.ZkActiveMvk.current();
    final handle = app.vaultHandle;
    final sessionEpoch = app._sessionEpoch;
    final foregroundEpoch = app._sessionProbeEpoch;
    final terminationGeneration = st.SessionTermination.instance.generation;
    bool currentAccess() =>
        mounted && app.authed && app.unlocked && app._sessionForeground &&
        !app.sessionVerificationBlocked &&
        app.sessionToken == authToken && app.vaultId == vaultId &&
        app.vaultName == vaultName && app.vaultHandle == handle &&
        app._sessionEpoch == sessionEpoch &&
        app._sessionProbeEpoch == foregroundEpoch &&
        st.SessionTermination.instance.generation == terminationGeneration &&
        !st.SessionTermination.instance.isTerminated &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId &&
        identical(zk_mvk_store.ZkActiveMvk.current(), mvk) &&
        ZkPinFreeFileSession.instance.downloadOfferedForToken(authToken);
    if (vaultId == null || mvk == null || handle?.isNotEmpty != true ||
        !currentAccess()) {
      throw StateError('Private file access is unavailable.');
    }

    final inventory = await client.listZkFileMetadata(
      authToken: authToken, requireLegacyComplete: true,
    );
    if (!currentAccess()) throw StateError('Vault session changed');
    final matches = (inventory['files'] as List)
        .whereType<Map<String, dynamic>>()
        .where((row) => row['id'] == fileId)
        .toList();
    if (matches.length != 1 || matches.single['v2_ready'] == true ||
        matches.single['v2_retired'] == true) {
      throw const FormatException('Older file is unavailable');
    }
    final listed = matches.single;
    final listedName = listed['saved_name'] is String &&
            (listed['saved_name'] as String).trim().isNotEmpty
        ? listed['saved_name'] as String
        : listed['file_name'] is String &&
                (listed['file_name'] as String).trim().isNotEmpty
            ? listed['file_name'] as String
            : fallbackFileName;
    final listedMime = listed['content_type'] is String &&
            (listed['content_type'] as String).trim().isNotEmpty
        ? listed['content_type'] as String
        : fallbackMime;
    final storageMode = listed['storage_mode'] ?? 'inline';
    if (storageMode != 'inline' && storageMode != 'chunked' &&
        storageMode != 'chunks') {
      throw const FormatException('Unsupported older file storage');
    }

    final action = ephemeral_file.EphemeralLegacyFileAction(
      promptPin: () => _promptForActionPin(context, 'Verify file download'),
      verifyPin: (pin) {
        if (!currentAccess()) throw StateError('Vault session changed');
        return _zkActionProof(app, authToken, pin);
      },
      deriveKey: (pin) => _ephemeralLegacyContentKey(
        app: app, token: authToken, vaultId: vaultId, pin: pin,
        accessIsCurrent: currentAccess,
      ),
      accessIsCurrent: currentAccess,
    );
    try {
      final legacyKey = await action.open();
      if (!currentAccess()) throw StateError('Vault session changed');
      if (storageMode == 'chunked' || storageMode == 'chunks') {
        final proof = await action.proof();
        final manifest = await client.getZkLegacyChunkedManifest(
          authToken: authToken, fileId: fileId, zkProofToken: proof,
          accessGuard: () {
            if (!currentAccess()) throw StateError('Vault session changed');
          },
        );
        if (!currentAccess() || manifest['file_size'] != listed['file_size'] ||
            manifest['chunk_size'] != listed['chunk_size'] ||
            manifest['chunk_count'] != listed['chunk_count']) {
          throw const FormatException('Older file changed before download');
        }
        final keyBytes = Uint8List.fromList(await legacyKey.extractBytes());
        late Uint8List bytes;
        try {
          bytes = await legacy_chunked_download.LegacyChunkedLocalDownload(
            readEncryptedFrame: (index) => client.downloadChunk(
              authToken: authToken, fileId: fileId, chunkIndex: index,
              downloadToken: manifest['download_token'] as String,
            ),
            legacyKey: keyBytes,
            accessIsCurrent: currentAccess,
          ).read(
            fileSize: manifest['file_size'] as int,
            chunkSize: manifest['chunk_size'] as int,
            chunkCount: manifest['chunk_count'] as int,
          );
        } finally {
          keyBytes.fillRange(0, keyBytes.length, 0);
        }
        final refreshed = await client.listZkFileMetadata(
          authToken: authToken, requireLegacyComplete: true,
        );
        if (!currentAccess()) throw StateError('Vault session changed');
        final currentRows = (refreshed['files'] as List)
            .whereType<Map<String, dynamic>>()
            .where((row) => row['id'] == fileId)
            .toList();
        if (currentRows.length != 1) {
          throw const FormatException('Older file changed during download');
        }
        requireUnchangedLegacyFileMetadata(listed, currentRows.single);
        return (bytes: bytes, contentType: listedMime, fileName: listedName);
      }

      Future<Map<String, dynamic>> post(
          String path, Map<String, dynamic> body) async {
        if (path != '/vault/legacy-ciphertext/export/start' &&
            path != '/vault/legacy-ciphertext/export/page') {
          throw StateError('Unsupported older file export route');
        }
        if (!currentAccess()) throw StateError('Vault session changed');
        final result = await _zkHttpPost(path, body, bearerToken: authToken);
        if (!currentAccess()) throw StateError('Vault session changed');
        return result;
      }
      final reader = legacy_file_read.LegacyFileReadSession(
        export: legacy_export.LegacyCiphertextExportClient(
          post: post, proofProvider: action.proof,
        ),
        codec: legacy_codec.LegacyCiphertextMigrationCodec(
          legacyKey: legacyKey, mvk: mvk,
        ),
        isCurrent: currentAccess,
      );
      try {
        final opened = await reader.readFileWith(fileId, (opened) async {
          requireUnchangedLegacyFileMetadata(
            listed, opened.sourceMetadata, sourceIsExport: true,
          );
          return opened;
        });
        if (!currentAccess()) throw StateError('Vault session changed');
        return (bytes: opened.bytes, contentType: listedMime,
                fileName: listedName);
      } finally {
        reader.close();
      }
    } finally {
      action.close();
    }
  }

  Future<Map<String, dynamic>?> _fetchRelatedFilesEnvelope(
    String fileId,
  ) async {
    if (fileId.trim().isEmpty) return null;
    final app = context.read<AppState>();
    final token = app.sessionToken;
    if (token == null || app.vaultId == null) {
      throw Exception('Session expired.');
    }
    if (private_content_guard.blocksZkLegacyContentRoute(
            vaultHandle: app.vaultHandle) ||
        signedPrivateChatOfferedForToken(token)) {
      if (!kEnableZkPrivateChat && !signedPrivateChatOfferedForToken(token)) {
        throw const private_content_guard.PrivateContentSearchUnavailable(
          private_content_guard.relatedFilesPrivateMessage,
        );
      }
      final mvk = zk_mvk_store.ZkActiveMvk.current();
      final vaultId = app.vaultId;
      final epoch = app._sessionEpoch;
      final foregroundEpoch = app._sessionProbeEpoch;
      final termination = st.SessionTermination.instance.generation;
      bool currentAccess() => mounted && app.unlocked &&
          app.sessionToken == token && app.vaultId == vaultId &&
          app._sessionEpoch == epoch &&
          app._sessionProbeEpoch == foregroundEpoch &&
          app._sessionForeground && !app.sessionVerificationBlocked &&
          vaultId != null && mvk != null &&
          identical(mvk, zk_mvk_store.ZkActiveMvk.current()) &&
          zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId &&
          st.SessionTermination.instance.generation == termination &&
          !st.SessionTermination.instance.isTerminated;
      if (!currentAccess()) throw StateError('Vault access changed');
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final index = await zk_chat_index.ZkPrivateChatIndexLoader(
        mvk: mvk!,
        accessIsCurrent: currentAccess,
        allowPartialFileListing: true,
        loadAdditionalFiles:
            ZkPinFreeFileSession.instance.listOfferedForToken(token) &&
            ZkPinFreeFileSession.instance.downloadOfferedForToken(token)
                ? () => _pinFreePrivateChatFileRecords(
                    client: client,
                    token: token,
                    accessIsCurrent: currentAccess,
                  )
                : null,
        get: (path) => client.zkPrivateChatCiphertextGet(
          authToken: token,
          path: path,
          accessGuard: () {
            if (!currentAccess()) throw StateError('Vault access changed');
          },
        ),
      ).load();
      if (!currentAccess()) throw StateError('Vault access changed');
      final anchors = index.files.where((file) => file.id == fileId).toList();
      if (anchors.length != 1) {
        throw const private_content_guard.PrivateContentSearchUnavailable(
          'This file is not available in the private search index.',
        );
      }
      final anchor = anchors.single;
      return zk_private_chat.ZkLocalFileRelations.envelope(
        anchor: anchor,
        matches: zk_private_chat.ZkLocalFileRelations.related(
          anchor, index.files,
        ),
        incomplete: index.incomplete,
      );
    }
    final pin = await _VaultCrypto.currentPinOrThrow();
    final client = VaultAIClient(baseUrl: backendBaseUrl);
    return await client.fetchRelatedFiles(
      fileId: fileId,
      pin: pin,
      authToken: token,
      vaultHandle: app.vaultHandle,
    );
  }

  Future<void> _showRelatedFilesForFile(String fileId) async {
    if (fileId.trim().isEmpty) {
      _showSnack('Missing file information.');
      return;
    }
    final app = context.read<AppState>();
    final token = app.sessionToken;
    if (token == null || app.vaultId == null) {
      _showSnack('Session expired.');
      return;
    }

    setState(() {
      msgs.add(_Msg('user', 'Show related files'));
    });
    _scrollToBottom();

    try {
      final envelope = await _fetchRelatedFilesEnvelope(fileId);
      if (envelope == null) return;

      if (!mounted) return;

      final anchorRaw = envelope['anchor'];
      final anchor = anchorRaw is Map
          ? anchorRaw.cast<String, dynamic>()
          : const <String, dynamic>{};
      final relsRaw = envelope['relationships'];
      final relationships = relsRaw is List
          ? relsRaw
              .whereType<Map>()
              .map((m) => m.cast<String, dynamic>())
              .toList()
          : const <Map<String, dynamic>>[];
      final message = (envelope['message'] as String?) ?? '';

      setState(() {
        msgs.add(_Msg(
          'assistant',
          message,
          kind: ChatMessage.kRelatedFilesGraph,
          payload: {
            'anchor': anchor,
            'relationships': relationships,
            'count': relationships.length,
          },
        ));
      });
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      _showSnack('Failed to load related files: $e');
    }
  }

  void _handleScanRemaining(ChatMessage credentialMsg) {
    unawaited(_kickOffDeepAnswerScan(credentialMsg));
  }

  Future<void> _kickOffDeepAnswerScan(ChatMessage credentialMsg) async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    if (token == null || app.vaultId == null) {
      _showSnack('Session expired. Sign in again to run a deep scan.');
      return;
    }
    if (private_content_guard.blocksZkLegacyContentRoute(
            vaultHandle: app.vaultHandle) ||
        signedPrivateChatOfferedForToken(token)) {
      await _scanPrivateCredentialFiles(app, token);
      return;
    }
    final String pin;
    try {
      pin = await _VaultCrypto.currentPinOrThrow();
    } catch (_) {
      _showSnack(
        'Vault is locked. Unlock to scan the remaining files.',
      );
      return;
    }

    const intent = 'search_files_for_credentials';
    final normalizedQuery = normalizeDeepScanQuery('');

    if (isDeepScanActive(
      intent: intent,
      normalizedQuery: normalizedQuery,
    )) {
      _focusActiveDeepScanCard();
      return;
    }

    Map<String, dynamic> snapshot;
    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      snapshot = await client.startDeepAnswer(
        pin: pin,
        authToken: token,
        vaultHandle: app.vaultHandle,
        intent: intent,
        query: '',
      );
    } catch (e) {
      if (!mounted) return;
      _showSnack('Failed to start deep scan: $e');
      return;
    }

    if (!mounted) return;

    final returnedJobId = (snapshot['job_id'] as String?) ?? '';
    final returnedStatus = (snapshot['status'] as String?) ?? 'scanning';

    if (returnedJobId.isNotEmpty && activeDeepScanJobId == returnedJobId) {
      _focusActiveDeepScanCard();
      return;
    }

    setState(() {
      _markPriorCredentialCardsStale();

      activeDeepScanJobId = returnedJobId.isNotEmpty ? returnedJobId : null;
      activeDeepScanIntent = intent;
      activeDeepScanQuery = normalizedQuery;
      activeDeepScanStatus = returnedStatus;
      activeDeepScanCardKey = GlobalKey();

      msgs.add(_Msg(
        'assistant',
        'Let me check your vault properly. '
            "I'll read the files before giving the result.",
        kind: ChatMessage.kDeepAnswerProgress,
        payload: snapshot,
      ));
    });
    _scrollToBottom();

    if (returnedStatus == 'ready') {
      _promoteDeepAnswerResult(snapshot);
    }
  }

  Future<void> _scanPrivateCredentialFiles(AppState app, String token, {
    String question = 'Scan my vault files for credentials',
  }) async {
    if (_privateCredentialScanInFlight) {
      _showSnack('Private file scan is already running.');
      return;
    }
    if (!kEnableZkPrivateChat && !signedPrivateChatOfferedForToken(token)) {
      _appendAssistantMessage(private_content_guard.deepScanPrivateMessage);
      return;
    }
    final mvk = zk_mvk_store.ZkActiveMvk.current();
    final vaultId = app.vaultId;
    final epoch = app._sessionEpoch;
    final foregroundEpoch = app._sessionProbeEpoch;
    final termination = st.SessionTermination.instance.generation;
    bool currentAccess() =>
        mounted &&
        app.unlocked &&
        app.sessionToken == token &&
        app.vaultId == vaultId &&
        app._sessionEpoch == epoch &&
        app._sessionProbeEpoch == foregroundEpoch &&
        app._sessionForeground &&
        !app.sessionVerificationBlocked &&
        vaultId != null &&
        mvk != null &&
        identical(mvk, zk_mvk_store.ZkActiveMvk.current()) &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId &&
        st.SessionTermination.instance.generation == termination &&
        !st.SessionTermination.instance.isTerminated;
    if (!currentAccess()) {
      _appendAssistantMessage('Unlock your vault to scan its private files.');
      return;
    }
    _privateCredentialScanInFlight = true;
    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final index = await zk_chat_index.ZkPrivateChatIndexLoader(
        mvk: mvk!,
        accessIsCurrent: currentAccess,
        includeSavedItems: false,
        fileLimit: 500,
        textFileLimit: 128,
        textFileByteLimit: 256 * 1024,
        extractedTextByteLimit: 256 * 1024,
        totalTextByteLimit: 4 * 1024 * 1024,
        allowPartialFileListing: true,
        loadAdditionalFiles:
            ZkPinFreeFileSession.instance.listOfferedForToken(token) &&
            ZkPinFreeFileSession.instance.downloadOfferedForToken(token)
                ? () => _pinFreePrivateChatFileRecords(
                    client: client,
                    token: token,
                    accessIsCurrent: currentAccess,
                  )
                : null,
        get: (path) => client.zkPrivateChatCiphertextGet(
          authToken: token,
          path: path,
          accessGuard: () {
            if (!currentAccess()) throw StateError('Vault access changed');
          },
        ),
      ).load();
      if (!currentAccess()) return;
      final scan = zk_credential_scan.ZkPrivateCredentialScan.scan(index);
      final providerReview = kEnableExactSearchEvidenceApproval
          ? zk_provider_evidence.ZkPrivateProviderEvidence.forCredentials(
              question: question, scan: scan,
            )
          : null;
      setState(() {
        selectedSection = _DashboardSection.chat;
        _markPriorCredentialCardsStale();
        msgs.add(_Msg('assistant', scan.summary));
        if (kZkChatFileCardsEnabled) {
          for (final file in scan.matches.take(6)) {
            msgs.add(
              _Msg(
                'assistant',
                'Possible match: “${file.title}”.',
                kind: ChatMessage.kVaultFile,
                fileId: file.id,
                fileName: file.title,
                mimeType: file.mimeType,
                payload: file.requiresLegacyProof
                    ? const {'pin_free_chat_file': true}
                    : const {'zk_private_chat_v2': true},
              ),
            );
          }
        } else if (scan.matches.isNotEmpty) {
          msgs.add(
            _Msg('assistant', 'File viewing is not enabled in this build.'),
          );
        }
        if (scan.matches.length > 6) {
          msgs.add(
            _Msg(
              'assistant',
              'Showing the first 6 possible matches. Search by saved name '
                  'to find another file.',
            ),
          );
        }
        if (providerReview != null) {
          msgs.add(_Msg(
            'assistant', '',
            kind: ChatMessage.kProviderEvidenceApproval,
            payload: {'provider_approval': providerReview.approval},
          ));
        }
      });
      _scrollToBottom();
    } catch (_) {
      if (!currentAccess()) return;
      _appendAssistantMessage(
        'The private file scan could not finish. No file was changed. '
        'Please try again later.',
      );
    } finally {
      _privateCredentialScanInFlight = false;
    }
  }

  void _focusActiveDeepScanCard() {
    if (!mounted) return;
    _scrollToBottom();
    _showSnack('Scan is already running.');
  }

  void _markPriorCredentialCardsStale() {
    for (var i = 0; i < msgs.length; i++) {
      final m = msgs[i];
      if (m.kind != ChatMessage.kCredentialFiles) continue;
      final payload = m.payload;
      if (payload == null) continue;
      if (payload['stale'] == true) continue;
      final newPayload = <String, dynamic>{
        ...payload,
        'stale': true,
      };
      msgs[i] = _Msg(
        m.role,
        m.text,
        kind: m.kind,
        payload: newPayload,
        fileId: m.fileId,
        fileName: m.fileName,
        mimeType: m.mimeType,
      );
    }
  }

  Future<Map<String, dynamic>?> _pollDeepAnswerJob(String jobId) async {
    if (!mounted) return null;
    final app = context.read<AppState>();
    final token = app.sessionToken;
    if (token == null || app.vaultId == null) return null;
    if (private_content_guard.blocksZkLegacyContentRoute(
            vaultHandle: app.vaultHandle) ||
        signedPrivateChatOfferedForToken(token)) {
      return null;
    }
    final String pin;
    try {
      pin = await _VaultCrypto.currentPinOrThrow();
    } catch (_) {
      return null;
    }
    Map<String, dynamic>? snap;
    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      snap = await client.pollDeepAnswerJob(
        pin: pin,
        authToken: token,
        jobId: jobId,
        vaultHandle: app.vaultHandle,
      );
    } catch (_) {
      return null;
    }

    if (mounted && activeDeepScanJobId == jobId) {
      final newStatus = (snap['status'] as String?) ?? 'scanning';
      if (newStatus != activeDeepScanStatus) {
        scheduleMicrotask(() {
          if (!mounted) return;
          if (activeDeepScanJobId != jobId) return;
          setState(() {
            activeDeepScanStatus = newStatus;
            if (newStatus == 'failed') {
              activeDeepScanJobId = null;
              activeDeepScanIntent = null;
              activeDeepScanQuery = null;
            }
          });
        });
      }
    }
    return snap;
  }

  void _promoteDeepAnswerResult(Map<String, dynamic> snapshot) {
    if (!mounted) return;

    final status = (snapshot['status'] as String?) ?? '';
    if (status != 'ready') return;

    final results = snapshot['results'];
    if (results is! Map) return;
    final envelopeRaw = (results)['envelope'];
    if (envelopeRaw is! Map) return;
    final envelope = envelopeRaw.cast<String, dynamic>();
    final envelopeType = (envelope['type'] as String?) ?? '';
    if (envelopeType != 'credential_files') return;

    final envScanned = (envelope['scanned_count'] is int)
        ? envelope['scanned_count'] as int
        : 0;
    final envNotScanned = (envelope['not_scanned_count'] is int)
        ? envelope['not_scanned_count'] as int
        : 0;
    final envTotal = envScanned + envNotScanned;
    if (envTotal > 0 && envScanned == 0) {
      return;
    }

    final snapJobId = (snapshot['job_id'] as String?) ?? '';
    if (snapJobId.isNotEmpty) {
      final already = msgs.any((m) =>
          m.kind == ChatMessage.kCredentialFiles &&
          (m.payload?['deep_answer_job_id'] as String?) == snapJobId);
      if (already) return;
    }

    final filesRaw = envelope['files'];
    final files = filesRaw is List
        ? filesRaw
            .whereType<Map>()
            .map((m) => m.cast<String, dynamic>())
            .toList()
        : const <Map<String, dynamic>>[];
    final sectionsRaw = envelope['sections'];
    final sections = sectionsRaw is Map
        ? sectionsRaw.cast<String, dynamic>()
        : const <String, dynamic>{};
    final actionsRaw = envelope['actions'];
    final actions = actionsRaw is List
        ? actionsRaw
            .whereType<Map>()
            .map((m) => m.cast<String, dynamic>())
            .toList()
        : const <Map<String, dynamic>>[];

    final payload = <String, dynamic>{
      'files': files,
      'sections': sections,
      'actions': actions,
      if (envelope['has_content_matches'] is bool)
        'has_content_matches': envelope['has_content_matches'],
      if (envelope['count'] is int) 'count': envelope['count'],
      if (envelope['scanned_count'] is int)
        'scanned_count': envelope['scanned_count'],
      if (envelope['not_scanned_count'] is int)
        'not_scanned_count': envelope['not_scanned_count'],
      if (envelope['is_partial'] is bool) 'is_partial': envelope['is_partial'],
      if (snapJobId.isNotEmpty) 'deep_answer_job_id': snapJobId,
    };
    setState(() {
      if (activeDeepScanJobId == snapJobId) {
        activeDeepScanJobId = null;
        activeDeepScanIntent = null;
        activeDeepScanQuery = null;
        activeDeepScanStatus = null;
        activeDeepScanCardKey = null;
      }
      msgs.add(_Msg(
        'assistant',
        (envelope['message'] as String?) ?? '',
        kind: ChatMessage.kCredentialFiles,
        payload: payload,
      ));
    });
    _scrollToBottom();
  }

  Future<void> _openVaultFileCard(_Msg msg) async {
    if (msg.fileId == null || msg.fileName == null) {
      _showSnack('Missing file information.');
      return;
    }

    final app = context.read<AppState>();
    // Per-file double-tap guard. beginFileView returns false if a
    // view fetch is already running for this file id — the second
    // tap becomes a no-op instead of firing another decrypt.
    if (!app.beginFileView(msg.fileId!)) return;
    // Remember which file the user just picked so a follow-up
    // "download it" / "delete it" targets THIS file, not whichever
    // one shares a filename.
    _rememberTappedFile(msg.fileId!);

    final token = app.sessionToken;
    if (token == null || app.vaultId == null || app.vaultName == null) {
      app.endFileView(msg.fileId!);
      _showSnack('Session expired.');
      return;
    }

    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);

      final fetched = await _fetchVaultFile(
        client: client,
        vaultName: app.vaultName!,
        authToken: token,
        fileId: msg.fileId!,
        fallbackFileName: msg.fileName!,
        fallbackMime: msg.mimeType,
        requireReadyV2: msg.payload?['zk_private_chat_v2'] == true,
        requirePinFreeChat: msg.payload?['pin_free_chat_file'] == true,
      );

      if (!mounted) return;
      final bytes = fetched.bytes;
      final mime = fetched.contentType;

      if (_isImageMime(mime)) {
        if (!mounted) return;
        await showDialog(
          context: context,
          useRootNavigator: false,
          builder: (dCtx) {
            final s = MediaQuery.of(dCtx).size;
            final w = (s.width - 32).clamp(240.0, 900.0);
            final h = (s.height - 120).clamp(200.0, 900.0);
            return Dialog(
              backgroundColor: Colors.black,
              insetPadding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: w, maxHeight: h),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppBar(
                      automaticallyImplyLeading: false,
                      backgroundColor: Colors.black,
                      title: Text(
                        msg.fileName!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      actions: [
                        IconButton(
                          key: const Key('image_viewer_dialog_close'),
                          onPressed: () => Navigator.pop(dCtx),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                    Flexible(
                      child: InteractiveViewer(
                        child: Image.memory(bytes, fit: BoxFit.contain),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
        return;
      }

      if (_isVideoMime(mime)) {
        if (!mounted) return;
        await _openMediaDialog(
          fileName: msg.fileName!,
          bytes: bytes,
          mimeType: mime,
          isVideo: true,
        );
        return;
      }

      if (_isAudioMime(mime)) {
        if (!mounted) return;
        await _openMediaDialog(
          fileName: msg.fileName!,
          bytes: bytes,
          mimeType: mime,
          isVideo: false,
        );
        return;
      }

      if (_isTextPreviewable(mime, msg.fileName!)) {
        final text = utf8.decode(bytes, allowMalformed: true);
        if (!mounted) return;
        await showDialog(
          context: context,
          useRootNavigator: false,
          builder: (dCtx) {
            final s = MediaQuery.of(dCtx).size;
            final w = (s.width - 32).clamp(240.0, 600.0);
            final h = (s.height - 200).clamp(200.0, 500.0);
            return AlertDialog(
              insetPadding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
              title: Text(
                msg.fileName!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              content: SizedBox(
                width: w,
                height: h,
                child: SingleChildScrollView(child: SelectableText(text)),
              ),
              actions: [
                TextButton(
                    key: const Key('text_viewer_dialog_close'),
                    onPressed: () => Navigator.pop(dCtx),
                    child: const Text('Close')),
              ],
            );
          },
        );
        return;
      }

      if ((mime ?? '').toLowerCase() == 'application/pdf') {
        if (!mounted) return;
        await _openPdfPreviewDialog(
          fileName: msg.fileName!,
          bytes: bytes,
        );
        return;
      }

      if (!mounted) return;
      await _showUnsupportedPreviewDialog(
        fileName: msg.fileName!,
        bytes: bytes,
        mimeType: mime,
      );
    } catch (e) {
      if (app.handleApiException(e)) return;

      _showSnack(friendlyVaultFileOpenError(e));
    } finally {
      // Always release the per-file lock — including when the fetch
      // threw before opening a dialog. Otherwise the button stays
      // stuck in the loading state.
      app.endFileView(msg.fileId!);
    }
  }

  /// Auto-trigger the backend-supplied pending action on a freshly
  /// received vault_file card. Only fires once per message — we use
  /// the payload's own `pending_action` flag which is cleared after
  /// dispatch so a rebuild does not re-fire the action.
  void _maybeTriggerPendingFileAction(_Msg msg) {
    if (msg.kind != 'vault_file') return;
    final payload = msg.payload;
    if (payload == null) return;
    final action = payload['pending_action']?.toString();
    if (action == null || action.isEmpty) return;
    // Clear so any subsequent rebuild does not re-dispatch.
    payload.remove('pending_action');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (action == 'download') {
        _downloadVaultFileCard(msg);
      } else if (action == 'open' || action == 'view' || action == 'show') {
        _openVaultFileCard(msg);
      }
    });
  }

  /// Download the file bytes and hand them to the browser as a real
  /// file save. Distinct from `_openVaultFileCard`: no viewer dialog,
  /// no `HtmlElementView`, no `Image.memory` — just `_fetchVaultFile`
  /// then `FileDownloader().downloadBytes(...)` with the original
  /// filename + MIME preserved. Per-file lock guards against double
  /// taps.
  Future<void> _downloadVaultFileCard(_Msg msg) async {
    if (msg.fileId == null || msg.fileName == null) {
      _showSnack('Missing file information.');
      return;
    }
    final app = context.read<AppState>();
    if (!app.beginFileDownload(msg.fileId!)) return;
    _rememberTappedFile(msg.fileId!);
    final token = app.sessionToken;
    if (token == null || app.vaultId == null || app.vaultName == null) {
      app.endFileDownload(msg.fileId!);
      _showSnack('Session expired.');
      return;
    }
    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final fetched = await _fetchVaultFile(
        client: client,
        vaultName: app.vaultName!,
        authToken: token,
        fileId: msg.fileId!,
        fallbackFileName: msg.fileName!,
        fallbackMime: msg.mimeType,
        requireReadyV2: msg.payload?['zk_private_chat_v2'] == true,
        requirePinFreeChat: msg.payload?['pin_free_chat_file'] == true,
      );
      if (!mounted) return;
      final ok = FileDownloader().downloadBytes(
        bytes: fetched.bytes,
        fileName:
            fetched.fileName.isNotEmpty ? fetched.fileName : msg.fileName!,
        mimeType: fetched.contentType ?? msg.mimeType,
      );
      if (!mounted) return;
      _showSnack(ok
          ? 'Download started: ${msg.fileName}'
          : 'Download failed. Try again.');
    } catch (e) {
      if (app.handleApiException(e)) return;
      _showSnack(friendlyVaultFileOpenError(e));
    } finally {
      app.endFileDownload(msg.fileId!);
    }
  }

  Future<void> _showUnsupportedPreviewDialog({
    required String fileName,
    required Uint8List bytes,
    required String? mimeType,
  }) async {
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(fileName),
        content: Text(
          '${unsupportedPreviewMessage(mimeType: mimeType)}\n\n'
          'Size: ${_formatBytes(bytes.length)}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
          FilledButton.icon(
            onPressed: () {
              if (!kIsWeb) {
                _showSnack(
                  'Saving from the desktop app is not supported '
                  'yet. Use the web version to download this file.',
                );
                return;
              }
              final ok = FileDownloader().downloadBytes(
                bytes: bytes,
                fileName: fileName,
                mimeType: mimeType,
              );
              if (!ok && mounted) {
                _showSnack(
                  'Could not start the download. Check your '
                  'browser settings and try again.',
                );
              }
            },
            icon: const Icon(Icons.download_outlined),
            label: Text(AppLocalizations.of(context).commonDownload),
          ),
        ],
      ),
    );
  }

  Future<void> _openPdfPreviewDialog({
    required String fileName,
    required Uint8List bytes,
  }) async {
    final previewer = VaultPdfPreviewer();
    final canPreview = previewer.available && kIsWeb;
    if (!canPreview) {
      await _showPdfPreviewFailureDialog(
        fileName: fileName,
        bytes: bytes,
      );
      return;
    }
    final viewType = 'vault-pdf-${DateTime.now().microsecondsSinceEpoch}';
    final registered = previewer.register(
      viewType: viewType,
      bytes: bytes,
    );
    if (!registered) {
      previewer.dispose();
      await _showPdfPreviewFailureDialog(
        fileName: fileName,
        bytes: bytes,
      );
      return;
    }

    await showDialog(
      context: context,
      builder: (ctx) {
        final size = MediaQuery.of(ctx).size;
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 24,
            vertical: 32,
          ),
          backgroundColor: VaultColors.surface,
          child: SizedBox(
            width: size.width * 0.9,
            height: size.height * 0.9,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppBar(
                  automaticallyImplyLeading: false,
                  backgroundColor: VaultColors.surface,
                  title: Text(fileName),
                  actions: [
                    IconButton(
                      tooltip: 'Download',
                      onPressed: () {
                        if (!kIsWeb) {
                          _showSnack(
                            'Saving from the desktop app is not '
                            'supported yet. Use the web version to '
                            'download this file.',
                          );
                          return;
                        }
                        final ok = FileDownloader().downloadBytes(
                          bytes: bytes,
                          fileName: fileName,
                          mimeType: 'application/pdf',
                        );
                        if (!ok && mounted) {
                          _showSnack(
                            'Could not start the download. Check '
                            'your browser settings and try again.',
                          );
                        }
                      },
                      icon: const Icon(Icons.download_outlined),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.pop(ctx),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                Expanded(
                  child: HtmlElementView(viewType: viewType),
                ),
              ],
            ),
          ),
        );
      },
    );
    previewer.dispose();
  }

  Future<void> _showPdfPreviewFailureDialog({
    required String fileName,
    required Uint8List bytes,
  }) async {
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(fileName),
        content: Text(
          '${pdfPreviewFailedMessage()}\n\n'
          'Size: ${_formatBytes(bytes.length)}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
          FilledButton.icon(
            onPressed: () {
              if (!kIsWeb) {
                _showSnack(
                  'Saving from the desktop app is not supported '
                  'yet. Use the web version to download this file.',
                );
                return;
              }
              final ok = FileDownloader().downloadBytes(
                bytes: bytes,
                fileName: fileName,
                mimeType: 'application/pdf',
              );
              if (!ok && mounted) {
                _showSnack(
                  'Could not start the download. Check your '
                  'browser settings and try again.',
                );
              }
            },
            icon: const Icon(Icons.download_outlined),
            label: Text(AppLocalizations.of(context).commonDownload),
          ),
        ],
      ),
    );
  }

  Future<void> _openMediaDialog({
    required String fileName,
    required Uint8List bytes,
    required String? mimeType,
    required bool isVideo,
  }) async {
    if (!kIsWeb) {
      if (isVideo) {
        try {
          final opened = await showNativeVideoViewer(
            context,
            fileName: fileName,
            bytes: bytes,
          );
          if (opened) return;
        } catch (_) {
          // Fall through to the safe metadata view for unsupported codecs.
        }
      }
      await _openMediaMetadataDialog(
        fileName: fileName,
        bytes: bytes,
        mimeType: mimeType,
        isVideo: isVideo,
        reason: isVideo
            ? 'This video format could not be played on this device.'
            : 'In-app audio playback is not available on this device.',
      );
      return;
    }

    if (!MediaPlayer.canPlay(mimeType: mimeType, isVideo: isVideo)) {
      await _openMediaMetadataDialog(
        fileName: fileName,
        bytes: bytes,
        mimeType: mimeType,
        isVideo: isVideo,
        reason:
            'This browser does not report playback support for ${mimeType ?? 'this format'}.',
      );
      return;
    }

    final player = MediaPlayer();
    final viewType =
        'vault-media-${isVideo ? 'video' : 'audio'}-${DateTime.now().microsecondsSinceEpoch}';
    final registered = player.register(
      viewType: viewType,
      bytes: bytes,
      mimeType: mimeType,
      isVideo: isVideo,
    );
    if (!registered) {
      player.dispose();
      await _openMediaMetadataDialog(
        fileName: fileName,
        bytes: bytes,
        mimeType: mimeType,
        isVideo: isVideo,
        reason: 'Could not prepare in-app playback for this file.',
      );
      return;
    }

    try {
      if (!mounted) return;
      await showDialog(
        context: context,
        useRootNavigator: false,
        builder: (dCtx) {
          final s = MediaQuery.of(dCtx).size;
          final w = (s.width - 32).clamp(240.0, 480.0);
          final maxH = (s.height - 200).clamp(120.0, 400.0);
          final videoH = isVideo ? maxH.clamp(160.0, 320.0) : 80.0;
          return AlertDialog(
            insetPadding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
            title: Text(
              fileName,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            content: SizedBox(
              width: w,
              height: videoH,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: HtmlElementView(viewType: viewType),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: ValueListenableBuilder<String?>(
                      valueListenable: player.errorNotifier,
                      builder: (_, err, __) {
                        if (err == null) return const SizedBox.shrink();
                        return Container(
                          key: const Key('media_video_dialog_error_banner'),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 8),
                          color: const Color(0xCC000000),
                          child: Row(
                            children: [
                              const Icon(Icons.error_outline,
                                  color: Color(0xFFFFB4A2), size: 18),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  err,
                                  style: const TextStyle(
                                      color: Color(0xFFFFB4A2), fontSize: 13),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                key: const Key('media_video_dialog_close'),
                // Close pops THIS dialog only. Using dCtx (the dialog's
                // BuildContext) — not the ChatDashboardPage's context —
                // guarantees the popped route is the DialogRoute even if
                // the tree ever nests navigators. Without useRootNavigator
                // + this fix, on some browsers/Flutter web configurations
                // the HtmlElementView video element's blob-URL revocation
                // in `finally { player.dispose(); }` fires a MediaError
                // right as the Flutter shell is between routes — a stray
                // reload then puts the user back on /pin.
                onPressed: () => Navigator.pop(dCtx),
                child: const Text('Close'),
              ),
            ],
          );
        },
      );
    } finally {
      // Defer the blob-URL revocation to the frame AFTER the dialog is
      // dismissed and the HtmlElementView has been removed from the
      // DOM. Doing this in the same microtask as the pop occasionally
      // fires a `MediaError` on Chromium — which on Flutter web is
      // observable as an unhandled `error` event that reloads the
      // shell. This scheduleMicrotask → Future.delayed pattern lets
      // the platform-view detach first.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        Future<void>.delayed(const Duration(milliseconds: 100), () {
          try {
            player.dispose();
          } catch (_) {}
        });
      });
    }
  }

  Future<void> _openMediaMetadataDialog({
    required String fileName,
    required Uint8List bytes,
    required String? mimeType,
    required bool isVideo,
    required String reason,
  }) async {
    if (!mounted) return;
    final kind = isVideo ? 'Video' : 'Audio';
    await showDialog(
      context: context,
      useRootNavigator: false,
      builder: (dCtx) => AlertDialog(
        title: Text(fileName),
        content: Text(
          '$kind decrypted in memory.\n\n'
          'Type: ${mimeType ?? (isVideo ? 'video' : 'audio')}\n'
          'Size: ${_formatBytes(bytes.length)}\n\n'
          '$reason The file stays encrypted at rest and was decrypted only '
          'for this view.',
        ),
        actions: [
          TextButton(
            key: const Key('media_metadata_dialog_close'),
            onPressed: () => Navigator.pop(dCtx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  String? _mainnetNetworkForAsset(String asset) {
    switch (asset) {
      case 'ETH':
      case 'USDT_ERC20':
      case 'USDC_ERC20':
        return 'ethereum_mainnet';
      case 'SOL':
        return 'solana_mainnet';
      case 'USDT_TRC20':
        return 'tron_mainnet';
      default:
        return null;
    }
  }

  Map<String, dynamic> _unavailableBalance(String reason) => {
        'balanceStatus': 'unavailable',
        'reason': reason,
        'availableAmount': null,
      };

  Future<Map<String, dynamic>> _fetchCryptoBalanceForChatCard({
    required String asset,
    required String address,
  }) async {
    if (asset.isEmpty) {
      return _unavailableBalance('missing_input');
    }
    if (asset == 'XMR') {
      return _unavailableBalance('scanner_gated');
    }
    final network = _mainnetNetworkForAsset(asset);
    if (network == null) {
      return _unavailableBalance('unsupported_asset');
    }
    final app = context.read<AppState>();
    final token = app.sessionToken;
    if (token == null) {
      return _unavailableBalance('not_authenticated');
    }
    final vaultId = app.vaultId;
    final cryptoContext = VaultCryptoRegistry.current;
    final mvk = zk_mvk_store.ZkActiveMvk.current();
    final sessionGeneration = st.SessionTermination.instance.generation;
    final deviceId = apiClientDeviceId();
    bool current() => mounted &&
        app.authed && app.unlocked &&
        app.sessionToken == token && app.vaultId == vaultId &&
        apiClientDeviceId() == deviceId && cryptoContext != null &&
        identical(VaultCryptoRegistry.current, cryptoContext) &&
        identical(zk_mvk_store.ZkActiveMvk.current(), mvk) &&
        st.SessionTermination.instance.generation == sessionGeneration &&
        !st.SessionTermination.instance.isTerminated;
    return resolveCryptoChatBalance(
      baseUrl: backendBaseUrl,
      network: network,
      asset: asset,
      authToken: token,
      address: address,
      accessIsCurrent: current,
    );
  }

  Map<String, dynamic> _unavailableActivity(String reason) => {
        'activityStatus': 'unavailable',
        'reason': reason,
        'transactions': const <dynamic>[],
      };

  Future<Map<String, dynamic>> _fetchCryptoActivityForChatCard({
    required String asset,
    required String address,
    int limit = 10,
  }) async {
    if (asset.isEmpty) return _unavailableActivity('missing_input');
    if (asset == 'XMR') {
      return _unavailableActivity('scanner_gated');
    }
    final network = _mainnetNetworkForAsset(asset);
    if (network == null) {
      return _unavailableActivity('unsupported_asset');
    }
    final app = context.read<AppState>();
    final token = app.sessionToken;
    if (token == null) {
      return _unavailableActivity('not_authenticated');
    }
    try {
      final client = VaultAIClient(baseUrl: backendBaseUrl);
      final result = await client.listCryptoWalletTransactionsNetwork(
        network: network,
        asset: asset,
        authToken: token,
        limit: limit,
      );
      return result;
    } catch (e) {
      return _unavailableActivity('network_error');
    }
  }

  Future<void> _sendQuickPrompt(String text) async {
    setState(() {
      selectedSection = _DashboardSection.chat;
      input.text = text;
    });
    await Future.delayed(const Duration(milliseconds: 50));
    await _send();
  }

  String _generatedLoginDraftActionKey(Map<String, dynamic>? data) {
    final draftId = '${data?['draft_id'] ?? ''}'.trim();
    if (draftId.isNotEmpty) return 'draft:$draftId';
    final service = '${data?['service'] ?? data?['service_name'] ?? ''}'
        .trim()
        .toLowerCase();
    return 'service:$service';
  }

  bool _generatedLoginDraftMatches(
    Map<dynamic, dynamic> candidate,
    Map<String, dynamic>? target,
  ) {
    final targetDraftId = '${target?['draft_id'] ?? ''}'.trim();
    final candidateDraftId = '${candidate['draft_id'] ?? ''}'.trim();
    if (targetDraftId.isNotEmpty) return candidateDraftId == targetDraftId;
    final targetService =
        '${target?['service'] ?? target?['service_name'] ?? ''}'
            .trim()
            .toLowerCase();
    final candidateService =
        '${candidate['service'] ?? candidate['service_name'] ?? ''}'
            .trim()
            .toLowerCase();
    return targetService.isNotEmpty && candidateService == targetService;
  }

  /// Persists generated-login action state in the message model, rather than
  /// only in the card widget State. ListView may dispose an off-screen card;
  /// when it comes back, this model-owned state keeps Save/Cancel one-shot.
  void _setGeneratedLoginDraftActionState(
    _Msg msg,
    Map<String, dynamic>? target,
    String? actionState,
  ) {
    void mutate() {
      final payload = msg.payload;
      final cardRaw = payload?['card'];
      if (cardRaw is! Map) return;
      final dataRaw = cardRaw['data'];
      if (dataRaw is! Map) return;

      void updateCandidate(Map<dynamic, dynamic> candidate) {
        if (!_generatedLoginDraftMatches(candidate, target)) return;
        if (actionState == null) {
          candidate.remove('action_state');
        } else {
          candidate['action_state'] = actionState;
        }
      }

      updateCandidate(dataRaw);
      final draftsRaw = dataRaw['drafts'];
      if (draftsRaw is List) {
        for (final candidate in draftsRaw.whereType<Map>()) {
          updateCandidate(candidate);
        }
      }
    }

    if (mounted) {
      setState(mutate);
    } else {
      mutate();
    }
  }

  /// Dispatcher for structured card actions surfaced through the
  /// chat bubble → chat message list plumbing. Actions carry a
  /// (msg, action, data) tuple. Today we route:
  ///   * select_login_by_id — the user tapped a specific login row
  ///     in the list. We display a natural chat prompt AND set
  ///     `_nextSelectionHint` so the backend gets the row's stable
  ///     id via /chat body — the id never appears in visible prose.
  ///   * choose_login — legacy chooser-card path (title only).
  ///     Retained for backwards compatibility; also sends a natural
  ///     prompt without a hint.
  Future<void> _handleChatCardAction(
    _Msg msg,
    String action,
    Map<String, dynamic>? data,
  ) async {
    if (action == 'approve_cloud_media') {
      final kind = data?['kind']?.toString() ?? '';
      final code = data?['approval_code']?.toString() ?? '';
      final question = data?['question']?.toString() ?? '';
      final searchQuery = data?['search_query']?.toString() ?? '';
      final pages = data?['render_limit'];
      if (!{'image', 'pdf'}.contains(kind) ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(code) ||
          question.isEmpty || question.length > 500 ||
          question.contains('\n') || question.contains('\r') ||
          searchQuery.length > 1000 ||
          (kind == 'pdf' &&
              (pages is! int || pages < 1 || pages > 99))) {
        _showSnack('This media approval is unavailable.');
        return;
      }
      final searchSuffix = searchQuery.isEmpty
          ? ''
          : ' [search=${base64Url.encode(utf8.encode(searchQuery))}]';
      await _sendQuickPrompt(kind == 'pdf'
          ? 'Approve OpenAI PDF pages $code/$pages: $question$searchSuffix'
          : 'Approve OpenAI image $code: $question$searchSuffix');
      return;
    }
    if (action == 'approve_provider_evidence') {
      final shownApproval = msg.payload?['provider_approval'];
      if (shownApproval is! Map) {
        throw StateError('Invalid evidence approval');
      }
      final privateMode = shownApproval['mode'] == 'private';
      final code = data?['code'];
      final packet = data?['packet'];
      final preview = data?['preview_json'];
      final digest = data?['digest'];
      final kind = data?['kind'];
      final sourceIds = data?['source_file_ids'];
      if (privateMode
          ? (preview is! String || digest is! String || kind is! String ||
              sourceIds is! List ||
              sourceIds.any((id) => id is! String) ||
              shownApproval['preview_json'] != preview ||
              shownApproval['digest'] != digest ||
              shownApproval['kind'] != kind ||
              jsonEncode(shownApproval['source_file_ids']) !=
                  jsonEncode(sourceIds) ||
              sha256.convert(utf8.encode(preview)).toString() != digest)
          : (code is! String || packet is! Map<String, dynamic> ||
              shownApproval['code'] != code)) {
        throw StateError('Invalid evidence approval');
      }
      final inFlightKey = privateMode ? 'private:$digest' : 'legacy:$code';
      if (_providerEvidenceApprovalsInFlight.contains(inFlightKey)) {
        throw StateError('Evidence approval is already running');
      }
      final app = context.read<AppState>();
      final token = app.sessionToken;
      final vaultId = app.vaultId;
      if (token == null || vaultId == null || !app.unlocked) {
        throw StateError('Unlock the vault before approving');
      }
      final epoch = app._sessionEpoch;
      final foregroundEpoch = app._sessionProbeEpoch;
      final termination = st.SessionTermination.instance.generation;
      bool accessIsCurrent() =>
          mounted && app.authed && app.unlocked &&
          app._sessionForeground && !app.sessionVerificationBlocked &&
          app.sessionToken == token && app.vaultId == vaultId &&
          app._sessionEpoch == epoch &&
          app._sessionProbeEpoch == foregroundEpoch &&
          st.SessionTermination.instance.generation == termination &&
          !st.SessionTermination.instance.isTerminated;
      if (!accessIsCurrent()) throw StateError('Vault access changed');
      _providerEvidenceApprovalsInFlight.add(inFlightKey);
      try {
        final client = VaultAIClient(baseUrl: backendBaseUrl);
        final answer = privateMode
            ? await client.approvePrivateSearchEvidence(
                authToken: token,
                kind: kind as String,
                digest: digest as String,
                sourceFileIds: (sourceIds as List).cast<String>(),
                previewJson: preview as String,
                accessIsCurrent: accessIsCurrent,
              )
            : await client.approveProviderSearchEvidence(
                authToken: token,
                code: code as String,
                packet: packet as Map<String, dynamic>,
              );
        if (!accessIsCurrent()) return;
        setState(() {
          msgs.add(_Msg('user', 'Approved the reviewed data for OpenAI.'));
          msgs.add(_Msg('assistant', answer));
        });
        _scrollToBottom();
      } finally {
        _providerEvidenceApprovalsInFlight.remove(inFlightKey);
      }
      return;
    }
    if (action == 'select_login_by_id') {
      final id = (data?['id'] as String?)?.trim() ?? '';
      final title = (data?['title'] as String?)?.trim() ?? '';
      if (id.isEmpty) return;
      _nextSelectionHint = {
        'kind': 'login',
        'id': id,
      };
      final prompt =
          title.isEmpty ? 'Show my selected login' : 'Show my $title login';
      _sendQuickPrompt(prompt);
      return;
    }
    if (action == 'choose_login') {
      final title = (data?['query'] as String?)?.trim() ?? '';
      if (title.isEmpty) return;
      _sendQuickPrompt('Show my $title login');
      return;
    }
    if (action == 'select_file_by_id') {
      final id = (data?['id'] as String?)?.trim() ?? '';
      final title = (data?['title'] as String?)?.trim() ?? '';
      if (id.isEmpty) return;
      _nextSelectionHint = {
        'kind': 'file',
        'id': id,
      };
      final prompt =
          title.isEmpty ? 'Show my selected file' : 'Show my $title file';
      _sendQuickPrompt(prompt);
      return;
    }
    // Generated-login Save goes directly through the ciphertext write path.
    // Re-entering chat with "save it" used the legacy server-side store, so
    // the new Logins dashboard could retrieve the item through chat but could
    // not list it. Cancel still clears the transient backend draft via chat.
    if (action == 'generated_login_save') {
      final payload =
          data == null ? <String, dynamic>{} : Map<String, dynamic>.from(data);
      final actionKey = _generatedLoginDraftActionKey(payload);
      if (_generatedLoginDraftActionsInFlight.contains(actionKey) ||
          _resolvedGeneratedLoginDrafts.contains(actionKey)) {
        return;
      }
      _generatedLoginDraftActionsInFlight.add(actionKey);
      _setGeneratedLoginDraftActionState(msg, payload, 'saving');
      try {
        await _saveGeneratedLoginDraftFromCard(payload);
        _resolvedGeneratedLoginDrafts.add(actionKey);
        _setGeneratedLoginDraftActionState(msg, payload, 'saved');
      } catch (_) {
        // A failed save remains retryable. Only successful actions become
        // permanently resolved.
        _setGeneratedLoginDraftActionState(msg, payload, null);
        rethrow;
      } finally {
        _generatedLoginDraftActionsInFlight.remove(actionKey);
      }
      return;
    }
    if (action == 'generated_login_cancel') {
      final actionKey = _generatedLoginDraftActionKey(data);
      if (_generatedLoginDraftActionsInFlight.contains(actionKey) ||
          _resolvedGeneratedLoginDrafts.contains(actionKey)) {
        return;
      }
      _generatedLoginDraftActionsInFlight.add(actionKey);
      _resolvedGeneratedLoginDrafts.add(actionKey);
      _setGeneratedLoginDraftActionState(msg, data, 'cancelled');
      final draftId = (data?['draft_id'] as String?)?.trim() ?? '';
      final service = (data?['service'] as String?)?.trim() ?? '';
      if (draftId.isNotEmpty) {
        _nextSelectionHint = {
          'kind': 'generated_login_draft',
          'id': draftId,
          if (service.isNotEmpty) 'service': service,
        };
      }
      try {
        await _sendQuickPrompt('cancel');
      } finally {
        _generatedLoginDraftActionsInFlight.remove(actionKey);
      }
      return;
    }
    if (action == 'memory_proposal_save') {
      final payload =
          data == null ? <String, dynamic>{} : Map<String, dynamic>.from(data);
      await _saveMemoryProposalFromCard(payload);
      return;
    }
    if (action == 'memory_proposal_cancel') {
      _appendAssistantMessage('Memory proposal cancelled.');
      return;
    }
  }

  Future<void> _saveGeneratedLoginDraftFromCard(
    Map<String, dynamic> payload,
  ) async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultName = app.vaultName;
    if (token == null || vaultName == null || vaultName.isEmpty) {
      _showSnack('Session expired. Please sign in again.');
      throw StateError('generated_login_session_unavailable');
    }
    final draftId = '${payload['draft_id'] ?? ''}'.trim();
    final service =
        '${payload['service'] ?? payload['service_name'] ?? ''}'.trim();
    final fields = <String, dynamic>{};
    for (final key in const ['username', 'password', 'email', 'url', 'note']) {
      final value = payload[key];
      if (value is String && value.trim().isNotEmpty) fields[key] = value;
    }
    if (draftId.isEmpty || service.isEmpty || fields.isEmpty) {
      _showSnack('This login draft is incomplete. Generate it again.');
      throw StateError('generated_login_draft_incomplete');
    }
    try {
      await VaultAIClient(baseUrl: backendBaseUrl)
          .saveGeneratedLoginDraftCiphertext(
        authToken: token,
        draftId: draftId,
        service: service,
        fields: fields,
      );
      await _reloadVaultLoginsAfterMutation();
      if (!mounted) return;
      _appendAssistantMessage('Login saved securely.');
      _showSnack('Login saved');
      unawaited(app.refreshVaultStats());
    } on InvalidVaultUnlockException {
      _showSnack('Your vault is locked. Please enter your PIN again.');
      throw StateError('generated_login_vault_locked');
    } on SavedItemConflictException catch (e) {
      _showSnack(e.toString());
      rethrow;
    } on SavedItemUpdateRequiredException catch (e) {
      if (mounted && app.sessionToken == token) _showSnack(e.toString());
      rethrow;
    } on GeneratedLoginPrivateInventoryUnavailable catch (e) {
      if (mounted && app.sessionToken == token) _showSnack(e.toString());
      rethrow;
    } catch (_) {
      _showSnack('Could not save login. Please try again.');
      throw StateError('generated_login_save_failed');
    }
  }

  Future<void> _saveMemoryProposalFromCard(
    Map<String, dynamic> payload,
  ) async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultName = app.vaultName;
    if (token == null || vaultName == null || vaultName.isEmpty) {
      _showSnack('Session expired. Please sign in again.');
      throw StateError('memory_save_session_unavailable');
    }
    try {
      await _requireMemoryWriteAccess(app, token);
      await VaultAIClient(baseUrl: backendBaseUrl).upsertZkMemory(
        authToken: token,
        data: payload,
      );
      if (mounted) {
        setState(() => _memoryRefreshGeneration++);
      }
      _appendAssistantMessage('Memory saved.');
      _showSnack('Memory saved');
    } on InvalidVaultUnlockException {
      _showSnack(kPrivateOnlyUnlockEnabled
          ? 'Your vault is locked. Unlock it and try again.'
          : 'Your vault is locked. Please enter your PIN again.');
      throw StateError('memory_save_vault_locked');
    } on MemorySaveReadbackException catch (e) {
      _showSnack(e.toString());
      rethrow;
    } catch (e) {
      _showSnack('Could not save memory.');
      throw StateError('memory_save_failed');
    }
  }

  /// One-shot selection hint attached to the NEXT chat POST. Cleared
  /// after send. The hint is a structured field on the /chat body —
  /// it never appears in the user-visible chat prose.
  Map<String, String>? _nextSelectionHint;

  /// The last file id the user opened/downloaded via a direct card
  /// tap (i.e. without a chat prompt in between). Set from
  /// `_openVaultFileCard` and `_downloadVaultFileCard` so the next
  /// chat message ("download it", "delete it", "rename it") targets
  /// the file the user just touched, even for files that share a
  /// filename. Cleared when consumed as a hint, or when a chat
  /// response resets the active entity.
  String? _lastTappedFileId;

  void _rememberTappedFile(String fileId) {
    if (fileId.isEmpty) return;
    _lastTappedFileId = fileId;
    // If no explicit hint is already queued, use the tapped file as
    // the default. An explicit row tap that already staged a hint
    // wins (staged hints are always fresher).
    _nextSelectionHint ??= {'kind': 'file', 'id': fileId};
  }

  /// Backend re-emits the paginated file-list envelope when the user
  /// says "show more". This helper acquires the per-session lock,
  /// emits the prompt, and releases the lock on completion — so
  /// rapid taps of Show more become a single request.
  Future<void> _requestMoreFiles() async {
    final app = context.read<AppState>();
    if (!app.beginShowMoreFiles()) return;
    try {
      await _sendQuickPrompt('show more');
    } finally {
      app.endShowMoreFiles();
    }
  }

  void _handleCryptoWalletChatAction(CryptoWalletActionRequest request) {
    if (request.blockedReason != null && request.blockedReason!.isNotEmpty) {
      return;
    }
    final asset = (request.asset ?? 'ETH').toUpperCase();

    if (selectedSection != _DashboardSection.cryptoVault) {
      setState(() {
        selectedSection = _DashboardSection.cryptoVault;
      });
    }

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      switch (request.intent) {
        case kCryptoWalletActionIntentSendDraft:
          await _openSendPanelFromChat(asset, request);
          break;
        case kCryptoWalletActionIntentReceiveAddress:
        case kCryptoWalletActionIntentReceiveQr:
          _openReceivePanelFromChat(asset);
          break;
        default:
          break;
      }
    });
  }

  void _openReceivePanelFromChat(String asset) {
    final app = context.read<AppState>();
    final authToken = app.sessionToken;
    final hasVaultKey = app.vaultId != null &&
        app.vaultName != null &&
        _VaultCrypto.hasKeyFor(
          vaultId: app.vaultId!,
          vaultName: app.vaultName!,
        );
    if (authToken == null || !hasVaultKey) {
      _showSnack(
        'Unlock your vault with your PIN before opening the wallet '
        'receive panel.',
      );
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetCtx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(sheetCtx).size.height * 0.85,
          ),
          child: SingleChildScrollView(
            child: CryptoWalletEngineReceivePanel(
              key: Key('chat_receive_panel_$asset'),
              authToken: authToken,
              client: VaultAIClient(baseUrl: backendBaseUrl),
              encryptForVault: (plaintext) => _VaultCrypto.encrypt(plaintext),
              isVaultKeyAvailable: () => hasVaultKey,
              asset: asset,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openSendPanelFromChat(
    String asset,
    CryptoWalletActionRequest request,
  ) async {
    final app = context.read<AppState>();
    final authToken = app.sessionToken;
    final hasVaultKey = app.vaultId != null &&
        app.vaultName != null &&
        _VaultCrypto.hasKeyFor(
          vaultId: app.vaultId!,
          vaultName: app.vaultName!,
        );
    if (authToken == null || !hasVaultKey) {
      _showSnack(
        'Unlock your vault with your PIN before opening the wallet '
        'send panel.',
      );
      return;
    }

    String? fromAddress;
    try {
      final body =
          await VaultAIClient(baseUrl: backendBaseUrl).getCryptoWalletReceive(
        asset: 'ETH',
        authToken: authToken,
      );
      final status = (body['wallet_engine'] ?? '').toString();
      if (status == 'receive_ready') {
        final raw = body['publicAddress'];
        if (raw is String && raw.isNotEmpty) fromAddress = raw;
      }
    } catch (_) {
      fromAddress = null;
    }
    if (fromAddress == null || fromAddress.isEmpty) {
      _showSnack(
        'Create your Ethereum Sepolia wallet first. Open the ETH '
        'card and tap Receive.',
      );
      return;
    }
    final resolvedFromAddress = fromAddress;
    if (!mounted) return;
    // 2026-07-13: migrate the chat structured-action send sheet onto
    // `showCryptoWalletSheet` so it inherits the shared chrome (drag
    // handle, close X, escape-to-close) and lets
    // `WalletSendScaffold` manage the sticky Review button + keyboard
    // padding. Previously this used a bare `showModalBottomSheet`
    // with a `ConstrainedBox`, so the chat-triggered send sheet
    // lacked a visible close control.
    final shortAsset = switch (asset) {
      'USDT_ERC20' => 'USDT',
      'USDC_ERC20' => 'USDC',
      _ => asset,
    };
    showCryptoWalletSheet<void>(
      context: context,
      title: 'Send $shortAsset',
      sheetKey: 'chat_send_sheet',
      bodyOwnsLayout: true,
      child: CryptoWalletEngineSendPanel(
        key: Key('chat_send_panel_$asset'),
        authToken: authToken,
        fromAddress: resolvedFromAddress,
        client: VaultAIClient(baseUrl: backendBaseUrl),
        decryptForVault: (ciphertext) => _VaultCrypto.decrypt(ciphertext),
        isVaultKeyAvailable: () => hasVaultKey,
        verifyPin: (pin) async {
          return verifyCurrentVaultPinForWallet(app, pin);
        },
        asset: asset,
        prefilledDestination: request.destinationAddress,
        prefilledAmount: request.amount,
        mainnetApprovalSession: _chatMainnetSendApprovalSession,
      ),
    ).whenComplete(_chatMainnetSendApprovalSession.clear);
  }

  /// Regex covering the ACCOUNT-USERNAME intent set — questions
  /// specifically about the human login identifier the user typed
  /// at signup. Anchored + case-insensitive so casual chat and
  /// AI-side identity questions do NOT match
  /// and fall through cleanly to the LLM with the corrected
  /// identity context.
  ///
  /// Deliberately excludes "vault name" and "which vault am I in"
  /// — both are ambiguous with the vault-AI identity concept and
  /// belong on the LLM path so the AI can answer specifically
  /// using its persistent identity profile. Only unambiguous
  /// login-identifier phrasings are intercepted here.
  static final RegExp _accountUsernameQueryRe = RegExp(
    r"^\s*(?:"
    r"what(?:'s|s|\s+is)?\s+(?:my\s+)?(?:username|account\s*name|login\s*name)"
    r"|what\s+username\s+did\s+i\s+register"
    r")\s*[.?!]?\s*$",
    caseSensitive: false,
  );

  /// Return true iff [text] matches the ACCOUNT-USERNAME intent
  /// (specifically the login identifier — not the vault AI name)
  /// AND we produced a direct reply from local state. Never hits
  /// the LLM path, never sends the raw canonical username to the
  /// backend, never surfaces the VLT handle / UUID / exception.
  ///
  /// AI-side identity questions are NOT intercepted here — they
  /// fall through to the LLM which answers using the server-
  /// injected vault-AI identity context.
  bool _tryDirectAccountUsernameReply(String text, AppState app) {
    if (!_accountUsernameQueryRe.hasMatch(text)) return false;
    final canonical = app.vaultName;
    final nickname = app.displayName;
    final String reply;
    if (canonical != null && canonical.isNotEmpty) {
      reply = 'Your username is $canonical.';
    } else if (nickname != null && nickname.isNotEmpty) {
      // Fallback for legacy accounts where the canonical username
      // was never captured on this device. Deliberately labels the
      // string as a nickname so we do NOT mislead the user into
      // treating the display name as their login identifier.
      reply = 'You haven\'t saved your username on this device. '
          'Your nickname here is $nickname.';
    } else {
      reply = 'You haven\'t saved your username on this device yet. '
          'Enter it on the sign-in screen.';
    }
    if (!mounted) return true;
    setState(() {
      msgs.add(_Msg('user', text));
      msgs.add(_Msg('assistant', reply));
    });
    _scrollToBottom();
    return true;
  }

  void _appendLocalVaultReply(
    String userText,
    String assistantText, {
    _Msg? structured,
  }) {
    if (!mounted) return;
    setState(() {
      selectedSection = _DashboardSection.chat;
      input.clear();
      msgs.add(_Msg('user', userText));
      msgs.add(structured ?? _Msg('assistant', assistantText));
    });
    _scrollToBottom();
  }

  Future<bool> _tryLocalMemorySaveCommand(
    String text, {bool Function()? accessIsCurrent,
  }) async {
    if (attachments.isNotEmpty) return false;
    if (_pendingLocalDelete != null) return false;
    final command = parseVaultLocalMemorySaveCommand(text);
    if (command == null) return false;
    if (accessIsCurrent?.call() == false) return true;

    if (command.validationError != null) {
      _appendLocalVaultReply(text, command.validationError!);
      return true;
    }

    if (command.title.isEmpty || command.value.isEmpty) {
      _appendLocalVaultReply(
        text,
        'Add a memory title and content first. Nothing was saved.',
      );
      return true;
    }

    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultName = app.vaultName;
    if (token == null || vaultName == null || vaultName.isEmpty) return false;
    final client = VaultAIClient(baseUrl: backendBaseUrl);

    try {
      await _requireMemoryWriteAccess(app, token);
      if (accessIsCurrent?.call() == false) return true;

      // A Save command is a create request, not permission to overwrite a
      // title-matched record. Only the selected memory's Edit flow has its ID.
      final existing = await client.listZkMemories(authToken: token, limit: 0);
      if (accessIsCurrent?.call() == false) return true;
      if (memoryTitleConflicts(
        title: command.title,
        memories: ((existing['items'] as List?) ?? const [])
            .whereType<Map>()
            .map((row) => Map<String, dynamic>.from(row)),
      )) {
        _appendLocalVaultReply(text, kMemoryTitleConflictMessage);
        return true;
      }

      await client.upsertZkMemory(
        authToken: token,
        data: command.toMemoryData(),
      );
      if (accessIsCurrent?.call() == false) return true;
      if (mounted) setState(() => _memoryRefreshGeneration++);
      unawaited(app.refreshVaultStats());
      _appendLocalVaultReply(
        text,
        'Memory saved securely. "${command.title}" is now in your vault.',
      );
      _showSnack('Memory saved');
      return true;
    } on MemoryTitleConflictException {
      if (accessIsCurrent?.call() == false) return true;
      _appendLocalVaultReply(text, kMemoryTitleConflictMessage);
      return true;
    } on MemoryInventoryIncompleteException {
      if (accessIsCurrent?.call() == false) return true;
      _appendLocalVaultReply(text, kMemoryInventoryIncompleteMessage);
      return true;
    } on MemorySaveReadbackException catch (e) {
      if (accessIsCurrent?.call() == false) return true;
      _appendLocalVaultReply(text, e.toString());
      return true;
    } on InvalidVaultUnlockException {
      if (accessIsCurrent?.call() == false) return true;
      _showSnack(kPrivateOnlyUnlockEnabled
          ? 'Your vault is locked. Unlock it and try again.'
          : 'Your vault is locked. Please enter your PIN again.');
      return true;
    } catch (e) {
      if (accessIsCurrent?.call() == false) return true;
      if (app.handleApiException(e)) return true;
      _appendLocalVaultReply(
        text,
        'I could not save that memory. Nothing was changed.',
      );
      return true;
    }
  }

  Future<bool> _tryLocalVaultContentCommand(String text) async {
    if (attachments.isNotEmpty) return false;

    final pending = _pendingLocalDelete;
    if (pending != null) {
      if (pending.accessIsCurrent?.call() == false) {
        _pendingLocalDelete = null;
        _appendLocalVaultReply(text,
            'Your session changed. Select the file again before deleting.');
        return true;
      }
      if (isVaultLocalDeleteCancellation(text)) {
        _pendingLocalDelete = null;
        _appendLocalVaultReply(text, 'Okay. I kept "${pending.label}".');
        return true;
      }
      if (!isVaultLocalDeleteConfirmation(text)) {
        _appendLocalVaultReply(
          text,
          'Please reply yes to permanently delete "${pending.label}", '
          'or no to keep it.',
        );
        return true;
      }
      return _executeLocalVaultDelete(text, pending);
    }

    final command = parseVaultLocalContentCommand(text);
    if (command == null) return false;
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultName = app.vaultName;
    if (token == null || vaultName == null || vaultName.isEmpty) return false;
    final client = _savedItemClient(app);

    try {
      switch (command.kind) {
        case VaultLocalContentKind.login:
          final privateZk = _privateZkSavedItemSession(app);
          final pin = privateZk ? '' : await _VaultCrypto.currentPinOrThrow();
          final result = await client.listVaultSecureItems(
            vaultName: vaultName,
            pin: pin,
            authToken: token,
          );
          final rows = ((result['items'] as List?) ?? const <dynamic>[])
              .whereType<Map>()
              .map((row) => Map<String, dynamic>.from(row))
              .where((row) => '${row['item_type'] ?? 'login'}' == 'login')
              .toList();
          final matchIndex = resolveVaultLocalContentLabelIndex(
            query: command.query,
            labels: rows
                .map((row) => '${row['service'] ?? ''}')
                .toList(growable: false),
          );
          if (matchIndex == null) {
            final normalizedQuery = normalizeVaultLocalContentText(command.query);
            final duplicateMatches = rows.where((row) =>
                normalizeVaultLocalContentText('${row['service'] ?? ''}') ==
                normalizedQuery).length;
            _appendLocalVaultReply(
              text,
              duplicateMatches > 1
                  ? 'More than one saved login has this title. Open Logins and select the specific item.'
                  : 'No saved login matches "${command.query}".',
            );
            return true;
          }
          final row = rows[matchIndex];
          final service = '${row['service'] ?? ''}'.trim();
          final itemType = '${row['item_type'] ?? 'login'}'.trim();
          final legacyPrivate =
              privateZk && row['storage_engine'] != 'ciphertext';
          if (legacyPrivate &&
              command.action == VaultLocalContentAction.delete &&
              !kEnableKeylessLegacySavedItemDelete) {
            _appendLocalVaultReply(text,
                'This login needs a private upgrade before it can be deleted.');
            return true;
          }
          if (command.action == VaultLocalContentAction.delete) {
            _pendingLocalDelete = _VaultLocalDeleteTarget(
              kind: VaultLocalContentKind.login,
              id: '${row['id'] ?? matchIndex}',
              label: service,
              service: service,
              itemType: itemType,
            );
            _appendLocalVaultReply(
              text,
              'Permanently delete the "$service" login? Reply yes or no.',
            );
            return true;
          }
          // The list endpoint is metadata-only for legacy records and omits
          // both ids and credential fields. Fetch the one exact selected
          // service after matching so the detail card contains its real
          // client-decrypted fields instead of an empty shell.
          final detail = await client.getVaultSecureItem(
            vaultName: vaultName,
            service: service,
            itemType: itemType,
            itemId: '${row['id']}',
            pin: pin,
            authToken: token,
          );
          final rawFields = detail['fields'];
          final fields = <String, String>{
            if (rawFields is Map)
              for (final entry in rawFields.entries)
                if (entry.value != null)
                  entry.key.toString(): entry.value.toString(),
          };
          final login = <String, dynamic>{
            'id': row['id'],
            'title': service,
            'service': service,
            if ((fields['username'] ?? '').isNotEmpty)
              'username': fields['username'],
            if ((fields['password'] ?? '').isNotEmpty)
              'password': fields['password'],
            if ((fields['url'] ?? fields['website'] ?? '').isNotEmpty)
              'website': fields['url'] ?? fields['website'],
            if ('${detail['notes'] ?? fields['note'] ?? ''}'.isNotEmpty)
              'notes': '${detail['notes'] ?? fields['note']}',
            'fields': fields,
            'allow_edit': !legacyPrivate || kEnableKeylessLegacySavedItemEdit,
            'allow_delete':
                !legacyPrivate || kEnableKeylessLegacySavedItemDelete,
            'generated': true,
          };
          final structured = _Msg(
            'assistant',
            'Here is your "$service" login.',
            kind: 'vault_chat_card',
            payload: <String, dynamic>{
              'intent': 'vault_login_search',
              'card': <String, dynamic>{
                'cardType': 'vault_login_card',
                'view': 'detail',
                'query': command.query,
                'data': <String, dynamic>{
                  'available': true,
                  'view': 'detail',
                  'query': command.query,
                  'login': login,
                },
              },
            },
          );
          _appendLocalVaultReply(text, structured.text, structured: structured);
          return true;

        case VaultLocalContentKind.memory:
          final result = await client.listZkMemories(authToken: token, limit: 0);
          final rows = ((result['items'] as List?) ?? const <dynamic>[])
              .whereType<Map>()
              .map((row) => Map<String, dynamic>.from(row))
              .toList();
          final entries = rows.map((row) => VaultLocalContentEntry(
                  id: '${row['id']}',
                  label: '${row['title'] ?? row['memory_key'] ?? ''}',
                  aliases: <String>[
                    if (row['memory_key'] != null) '${row['memory_key']}',
                    if (row['value'] != null) '${row['value']}',
                    if (row['memory_value'] != null) '${row['memory_value']}',
                    if (row['body'] != null) '${row['body']}',
                  ],
                )).toList();
          final match = resolveMemoryLocalContentMatch(
            query: command.query,
            entries: entries,
          );
          if (match == null) {
            if (memoryQueryIsAmbiguous(query: command.query, entries: entries)) {
              _appendLocalVaultReply(
                text,
                'Several saved memories match "${command.query}". Open Memory '
                'to reveal, edit or delete the exact one. Nothing was changed.',
              );
              return true;
            }
            if (((result['unavailable_count'] as num?)?.toInt() ?? 0) > 0) {
              _appendLocalVaultReply(
                text,
                'Some saved memories could not be opened. Unlock again or '
                'refresh Memory before trying again. Nothing was deleted.',
              );
              return true;
            }
            if (!command.explicitKind &&
                command.action == VaultLocalContentAction.retrieve) {
              return false;
            }
            _appendLocalVaultReply(
              text,
              'No saved memory matches "${command.query}".',
            );
            return true;
          }
          final row =
              rows.firstWhere((item) => '${item['id']}' == match.entry.id);
          final label =
              '${row['title'] ?? row['memory_key'] ?? match.entry.label}'
                  .trim();
          if (command.action == VaultLocalContentAction.delete) {
            _pendingLocalDelete = _VaultLocalDeleteTarget(
              kind: VaultLocalContentKind.memory,
              id: match.entry.id,
              label: label,
            );
            _appendLocalVaultReply(
              text,
              'Permanently delete the "$label" memory? Reply yes or no.',
            );
            return true;
          }
          _appendLocalVaultReply(text, memoryLocalReply(row));
          return true;

        case VaultLocalContentKind.file:
          if (command.action != VaultLocalContentAction.delete) return false;
          if (vaultFiles.isEmpty && !loadingFiles) await _loadVaultFiles();
          final match = resolveLocalVaultFileLookup(
            query: command.query,
            files: vaultFiles.map((file) => VaultLocalFileLookupEntry(
                  id: file.id,
                  fileName: file.fileName,
                  savedName: file.savedName,
                  mimeType: file.contentType,
                  assetType: file.assetType,
                  relativePath: file.relativePath,
                  sizeBytes: file.fileSize,
                )),
          );
          if (match == null) {
            _appendLocalVaultReply(
              text,
              'No saved file matches "${command.query}".',
            );
            return true;
          }
          final current = _captureSavedFileDeleteAccess(match.entry.id);
          if (current == null) {
            _appendLocalVaultReply(text,
                'Unlock your vault before deleting a file. Nothing was changed.');
            return true;
          }
          _pendingLocalDelete = _VaultLocalDeleteTarget(
            kind: VaultLocalContentKind.file,
            id: match.entry.id,
            label: match.entry.displayName,
            accessIsCurrent: current,
          );
          _appendLocalVaultReply(
            text,
            'Permanently delete the "${match.entry.displayName}" file? '
            'Reply yes or no.',
          );
          return true;
      }
    } catch (e) {
      if (app.handleApiException(e)) return true;
      _appendLocalVaultReply(
        text,
        'I could not access that saved item. Please try again.',
      );
      return true;
    }
  }

  Future<bool> _executeLocalVaultDelete(
    String userText,
    _VaultLocalDeleteTarget target,
  ) async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultName = app.vaultName;
    if (token == null || vaultName == null || vaultName.isEmpty) return false;
    final client = VaultAIClient(baseUrl: backendBaseUrl);
    _pendingLocalDelete = null;
    if (target.accessIsCurrent?.call() == false) return true;
    if (target.kind == VaultLocalContentKind.file &&
        !_fileDeletesInFlight.add(target.id)) {
      return true;
    }
    try {
      switch (target.kind) {
        case VaultLocalContentKind.login:
          if (kEnableKeylessLegacySavedItemDelete &&
              app.vaultHandle?.isNotEmpty == true &&
              zk_mvk_store.ZkActiveMvk.current() != null) {
            await _deleteSelectedZkSavedItem(
              app,
              itemId: target.id,
              itemType: target.itemType ?? 'login',
              service: target.service ?? target.label,
            );
          } else if (_privateZkSavedItemSession(app)) {
            await client.deleteZkVaultSecureItemOnly(
              authToken: token,
              service: target.service ?? target.label,
              itemType: target.itemType ?? 'login',
              itemId: target.id,
            );
          } else {
            await client.deleteVaultSecureItem(
              vaultName: vaultName,
              service: target.service ?? target.label,
              itemType: target.itemType ?? 'login',
              pin: await _VaultCrypto.currentPinOrThrow(),
              authToken: token,
            );
          }
          await _reloadVaultLoginsAfterMutation();
          break;
        case VaultLocalContentKind.memory:
          await client.deleteZkMemory(
            authToken: token,
            memoryId: target.id,
          );
          if (mounted) setState(() => _memoryRefreshGeneration++);
          break;
        case VaultLocalContentKind.file:
          final actionAccess = _captureSavedFileDeleteAccess(target.id);
          if (actionAccess == null) return true;
          bool currentFileAccess() =>
              actionAccess() && target.accessIsCurrent?.call() != false;
          if (!currentFileAccess()) return true;
          final expectedV2 = vaultFiles.any(
            (file) => file.id == target.id && file.v2Available,
          );
          final availableV2 = kEnableFileV2UiRead &&
              zk_mvk_store.ZkActiveMvk.current() != null &&
              await client.isAvailableV2File(
                authToken: token,
                fileId: target.id,
              );
          if (!currentFileAccess()) return true;
          if (expectedV2 && !availableV2) {
            throw StateError('Private file changed. Refresh and try again.');
          }
          String? pin;
          String? proofToken;
          final proofRequired = availableV2 ||
              (kEnableZkLegacyFileDeleteProof &&
                  app.vaultHandle?.isNotEmpty == true);
          if (proofRequired) {
            if (!mounted) return true;
            final handle = app.vaultHandle;
            if (handle == null || handle.isEmpty ||
                zk_mvk_store.ZkActiveMvk.current() == null) {
              throw StateError('Vault verification is unavailable');
            }
            final entered = await _promptForActionPin(
              context, 'Confirm file deletion',
            );
            if (entered == null || !currentFileAccess()) return true;
            proofToken = await _zkActionProof(app, token, entered);
          } else {
            pin = await _VaultCrypto.currentPinOrThrow();
          }
          if (!currentFileAccess()) return true;
          if (availableV2) {
            final isNewReady = await client.isNewReadyV2File(
              authToken: token, fileId: target.id,
            );
            if (!currentFileAccess()) return true;
            if (isNewReady) {
              await client.deleteNewV2File(
                authToken: token,
                fileId: target.id,
                zkProofToken: proofToken!,
                responseIsCurrent: currentFileAccess,
              );
            } else {
              await client.deleteRetiredV2File(
                authToken: token,
                fileId: target.id,
                zkProofToken: proofToken!,
                responseIsCurrent: currentFileAccess,
              );
            }
          } else {
            await client.deleteVaultFile(
              vaultName: vaultName,
              fileId: target.id,
              pin: pin,
              zkProofToken: proofToken,
              authToken: token,
              responseIsCurrent: currentFileAccess,
            );
          }
          if (!currentFileAccess()) return true;
          if (target.accessIsCurrent != null) {
            // Remove only the confirmed stable ID. A full asynchronous reload
            // could apply old-vault inventory after a new-device/session switch.
            setState(() {
              vaultFiles.removeWhere((file) => file.id == target.id);
              final tree = _folderTreeData;
              if (tree != null) {
                _folderTreeData = FolderTreeData(
                  path: tree.path,
                  breadcrumbs: tree.breadcrumbs,
                  folders: tree.folders,
                  files: tree.files.where((row) =>
                      '${row['id']}' != target.id).toList(),
                );
              }
            });
          } else {
            await _loadVaultFiles();
          }
          break;
      }
      if (target.accessIsCurrent?.call() == false) return true;
      unawaited(app.refreshVaultStats());
      _appendLocalVaultReply(
        userText,
        'Deleted "${target.label}" permanently.',
      );
      return true;
    } catch (e) {
      if (target.accessIsCurrent?.call() == false) return true;
      if (app.handleApiException(e)) return true;
      _appendLocalVaultReply(
        userText,
        'I could not delete "${target.label}". Nothing was changed.',
      );
      return true;
    } finally {
      if (target.kind == VaultLocalContentKind.file) {
        _fileDeletesInFlight.remove(target.id);
        if (mounted) setState(() {});
      }
    }
  }

  Future<bool> _tryLocalVaultFileLookupReply(String text) async {
    if (attachments.isNotEmpty) return false;
    final query = extractLocalFileLookupQuery(text);
    if (query == null) return false;

    if (vaultFiles.isEmpty && !loadingFiles) {
      await _loadVaultFiles();
    }
    if (!mounted) return true;

    final lookup = resolveLocalVaultFileLookupResult(
      query: query,
      files: vaultFiles.map((file) => VaultLocalFileLookupEntry(
            id: file.id,
            fileName: file.fileName,
            savedName: file.savedName,
            mimeType: file.contentType,
            assetType: file.assetType,
            relativePath: file.relativePath,
            sizeBytes: file.fileSize,
          )),
    );
    if (lookup.isAmbiguous) {
      _appendLocalVaultReply(
        text,
        'Multiple saved files match "$query". '
        'Open Files and choose the one you want.',
      );
      return true;
    }
    final match = lookup.match;
    if (match == null) return false;

    final file = match.entry;
    final label = file.displayName;
    final savedName = (file.savedName ?? '').trim();
    final relativePath = (file.relativePath ?? '').trim();
    final assetType = (file.assetType ?? '').trim();
    final payload = <String, dynamic>{
      if (savedName.isNotEmpty) 'saved_name': savedName,
      if (relativePath.isNotEmpty) 'relative_path': relativePath,
      if (assetType.isNotEmpty) 'asset_type': assetType,
      if (file.sizeBytes > 0) 'size_bytes': file.sizeBytes,
    };

    setState(() {
      selectedSection = _DashboardSection.chat;
      _nextSelectionHint = {'kind': 'file', 'id': file.id};
      input.clear();
      msgs.add(_Msg('user', text));
      msgs.add(_Msg(
        'assistant',
        'Here is "$label" from your vault.',
        kind: ChatMessage.kVaultFile,
        fileId: file.id,
        fileName: file.fileName,
        mimeType: file.mimeType,
        payload: payload.isEmpty ? null : payload,
      ));
    });
    _scrollToBottom();
    return true;
  }

  Future<List<_VaultStoredFile>> _listPinFreePrivateChatFiles({
    required VaultAIClient client,
    required String token,
    required bool Function() accessIsCurrent,
  }) async {
    if (!accessIsCurrent() ||
        !ZkPinFreeFileSession.instance.listOfferedForToken(token) ||
        !ZkPinFreeFileSession.instance.downloadOfferedForToken(token)) {
      throw StateError('Private file access changed');
    }
    final inventory = await client.listZkVaultFilesWithRetiredV2(
      authToken: token, requireLegacyComplete: true,
    );
    if (!accessIsCurrent()) throw StateError('Vault session changed');
    final raw = inventory['files'];
    if (raw is! List || raw.length > 500) {
      throw const FormatException('Private file inventory is unavailable');
    }
    final files = <_VaultStoredFile>[];
    final ids = <String>{};
    for (final entry in raw) {
      if (entry is! Map) {
        throw const FormatException('Private file inventory is incomplete');
      }
      final file = _VaultStoredFile.fromJson(Map<String, dynamic>.from(entry));
      if (file.id.isEmpty || !ids.add(file.id)) {
        throw const FormatException('Private file inventory is invalid');
      }
      files.add(file);
    }
    if (!accessIsCurrent()) throw StateError('Vault session changed');
    return files;
  }

  zk_private_chat.ZkLocalChatRecord _privateChatFileRecord(
      _VaultStoredFile file) =>
      zk_private_chat.ZkLocalChatRecord(
        kind: zk_private_chat.ZkLocalChatKind.file,
        id: file.id,
        title: (file.savedName ?? '').trim().isNotEmpty
            ? file.savedName!.trim() : file.fileName,
        searchText: '${file.fileName} ${file.assetType ?? ''} '
            '${file.relativePath ?? ''}',
        mimeType: file.contentType,
        mediaKind: zk_chat_index.ZkPrivateChatIndexLoader.mediaKindFor(
          file.contentType, file.fileName,
        ),
        requiresLegacyProof: !file.v2Available,
      );

  Future<List<zk_private_chat.ZkLocalChatRecord>>
      _pinFreePrivateChatFileRecords({
    required VaultAIClient client,
    required String token,
    required bool Function() accessIsCurrent,
  }) async {
    final files = await _listPinFreePrivateChatFiles(
      client: client, token: token, accessIsCurrent: accessIsCurrent,
    );
    return [for (final file in files) _privateChatFileRecord(file)];
  }

  /// A private chat filename lookup reads only session-scoped metadata. An
  /// older match becomes a card only when the same session has the proof-only
  /// download offer; opening that card derives its key on this device.
  Future<bool> _tryPinFreeChatFileLookup({
    required VaultAIClient client,
    required String token,
    required String text,
    required bool Function() accessIsCurrent,
  }) async {
    if (_zkPrivateChatFlow?.shouldUsePreviousPrivateResult(text) == true) {
      return false;
    }
    final query = extractLocalFileLookupQuery(text);
    if (query == null) return false;
    final listOffered = ZkPinFreeFileSession.instance.listOfferedForToken(token);
    final downloadOffered =
        ZkPinFreeFileSession.instance.downloadOfferedForToken(token);
    if (!listOffered || !downloadOffered) {
      if (!signedPrivateChatOfferedForToken(token)) return false;
      _appendLocalVaultReply(text,
          'Private file access changed. Sign in again to search your files.');
      return true;
    }
    final files = await _listPinFreePrivateChatFiles(
      client: client, token: token, accessIsCurrent: accessIsCurrent,
    );
    final lookup = resolveLocalVaultFileLookupResult(
      query: query,
      files: files.map((file) => VaultLocalFileLookupEntry(
        id: file.id, fileName: file.fileName, savedName: file.savedName,
        mimeType: file.contentType, assetType: file.assetType,
        relativePath: file.relativePath, sizeBytes: file.fileSize,
      )),
    );
    if (lookup.isAmbiguous) {
      final byId = {for (final file in files) file.id: file};
      final choices = [
        for (final candidate in lookup.candidates.take(5))
          _privateChatFileRecord(byId[candidate.entry.id]!),
      ];
      _zkPrivateChatFlow?.rememberLocalMatches(choices);
      final labels = choices.map((file) => '“${file.title}”').join(', ');
      _appendLocalVaultReply(text,
          'Several saved files match "$query": $labels. '
          'Say "show the first one" or "show the second one" to choose.');
      return true;
    }
    final match = lookup.match;
    if (match == null) return false;
    final selected = files.where((file) => file.id == match.entry.id).toList();
    if (selected.length != 1 || !accessIsCurrent()) {
      throw StateError('Private file selection changed');
    }
    final file = selected.single;
    final label = match.entry.displayName;
    _zkPrivateChatFlow?.rememberLocalSelection(_privateChatFileRecord(file));
    final providerReview = file.v2Available &&
            kEnableExactSearchEvidenceApproval
        ? zk_provider_evidence.ZkPrivateProviderEvidence.forFiles(
            question: text,
            matches: [zk_private_chat.ZkLocalChatRecord(
              kind: zk_private_chat.ZkLocalChatKind.file,
              id: file.id,
              title: label,
              mimeType: file.contentType,
            )],
            // This fast path searched saved names, not decrypted file text.
            incomplete: true,
          )
        : null;
    setState(() {
      selectedSection = _DashboardSection.chat;
      _nextSelectionHint = {'kind': 'file', 'id': file.id};
      input.clear();
      msgs.add(_Msg('user', text));
      msgs.add(_Msg(
        'assistant', 'Found “$label” among your saved files.',
        kind: ChatMessage.kVaultFile,
        fileId: file.id,
        fileName: file.fileName,
        mimeType: file.contentType,
        payload: file.v2Available
            ? const {'zk_private_chat_v2': true}
            : const {'pin_free_chat_file': true},
      ));
      if (providerReview != null) {
        msgs.add(_Msg(
          'assistant', '',
          kind: ChatMessage.kProviderEvidenceApproval,
          payload: {'provider_approval': providerReview.approval},
        ));
      }
    });
    _scrollToBottom();
    return true;
  }

  Future<void> _send() async {
    if (_sendDispatchInFlight || sending) return;
    if (input.text.trim().isEmpty && attachments.isEmpty) return;

    _sendDispatchInFlight = true;
    if (mounted) setState(() {});
    try {
      await _sendOnce();
    } finally {
      _sendDispatchInFlight = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _sendZkGeneralBridgeChat({
    required AppState app,
    required String token,
    required String vaultId,
    required SecretKey mvk,
    required String text,
  }) async {
    final vaultHandle = app.vaultHandle;
    final vaultName = app.vaultName;
    final sessionEpoch = app._sessionEpoch;
    final foregroundEpoch = app._sessionProbeEpoch;
    final terminationGeneration = st.SessionTermination.instance.generation;
    bool currentAccess() =>
        mounted && app.authed && app.unlocked && app._sessionForeground &&
        !app.sessionVerificationBlocked &&
        app._sessionEpoch == sessionEpoch &&
        app._sessionProbeEpoch == foregroundEpoch &&
        app.sessionToken == token && app.vaultId == vaultId &&
        app.vaultHandle == vaultHandle && app.vaultName == vaultName &&
        st.SessionTermination.instance.generation == terminationGeneration &&
        !st.SessionTermination.instance.isTerminated &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId &&
        identical(zk_mvk_store.ZkActiveMvk.current(), mvk);
    if (!currentAccess()) return;
    final client = VaultAIClient(baseUrl: backendBaseUrl);
    if (_zkGeneralChatBridge == null ||
        _zkGeneralChatBridgeToken != token ||
        _zkGeneralChatBridgeVaultId != vaultId ||
        !identical(_zkGeneralChatBridgeMvk, mvk) ||
        _zkGeneralChatBridgeEpoch != sessionEpoch ||
        _zkGeneralChatBridgeForegroundEpoch != foregroundEpoch ||
        _zkGeneralChatBridgeTerminationGeneration != terminationGeneration) {
      _zkGeneralChatBridge?.clear();
      _zkGeneralChatBridgeToken = token;
      _zkGeneralChatBridgeVaultId = vaultId;
      _zkGeneralChatBridgeMvk = mvk;
      _zkGeneralChatBridgeEpoch = sessionEpoch;
      _zkGeneralChatBridgeForegroundEpoch = foregroundEpoch;
      _zkGeneralChatBridgeTerminationGeneration = terminationGeneration;
      _zkGeneralChatBridge = zk_general_bridge.ZkGeneralChatBridge(
        accessIsCurrent: currentAccess,
        vaultName: vaultName,
        sendGeneral: (prompt, history) => client.zkGeneralChat(
          authToken: token,
          message: prompt,
          history: history,
          accessGuard: () {
            if (!currentAccess()) throw StateError('Vault access changed');
          },
        ),
      );
    }
    final bridge = _zkGeneralChatBridge!;
    setState(() {
      selectedSection = _DashboardSection.chat;
      sending = true;
      thinking = true;
      msgs.add(_Msg('user', text));
      input.clear();
    });
    _scrollToBottom();
    try {
      final reply = await bridge.send(text);
      if (!currentAccess()) return;
      setState(() {
        msgs.add(_Msg('assistant', reply));
        thinking = false;
      });
      _scrollToBottom();
    } catch (_) {
      if (currentAccess()) {
        _appendAssistantMessage(
          'General chat is temporarily unavailable. Please try again.',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          sending = false;
          thinking = false;
        });
      }
    }
  }

  Future<void> _sendZkPrivateChat({
    required AppState app,
    required String token,
    required String vaultId,
    required SecretKey mvk,
    required String text,
    bool forcePrivate = false,
    bool safeBridgeOnly = false,
  }) async {
    final vaultHandle = app.vaultHandle;
    bool currentAccess() =>
        mounted &&
        app.authed &&
        app.unlocked &&
        app.sessionToken == token &&
        app.vaultId == vaultId &&
        app.vaultHandle == vaultHandle &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId &&
        identical(zk_mvk_store.ZkActiveMvk.current(), mvk);
    if (!currentAccess()) return;
    if (attachments.isNotEmpty) {
      if (safeBridgeOnly) {
        _appendLocalVaultReply(text,
            'Private attachment analysis is unavailable in this version.');
        return;
      }
      await _sendZkPrivateAttachments(
        app: app,
        token: token,
        mvk: mvk,
        text: text,
        currentAccess: currentAccess,
      );
      return;
    }
    if (zk_credential_scan.ZkPrivateCredentialScan.shouldRouteLocally(
      text,
      privateChatEnabled: kEnableZkPrivateChat,
      signedPrivateChatOffer: signedPrivateChatOfferedForToken(token),
    )) {
      _zkPrivateChatFlow?.clear();
      setState(() {
        selectedSection = _DashboardSection.chat;
        input.clear();
        msgs.add(_Msg('user', text));
      });
      _scrollToBottom();
      await _scanPrivateCredentialFiles(app, token, question: text);
      return;
    }
    if (!safeBridgeOnly && parseVaultLocalMemorySaveCommand(text) != null) {
      final handled = await _tryLocalMemorySaveCommand(
        text, accessIsCurrent: currentAccess,
      );
      if (!handled && currentAccess()) {
        _appendLocalVaultReply(text,
            'Finish the current vault action before saving a memory.');
      }
      return;
    }
    if (!safeBridgeOnly && parseSavedFileRenameCommand(text) != null) {
      final handled = await _trySavedFileRenameCommand(
        text, accessIsCurrent: currentAccess,
      );
      if (!handled && currentAccess()) {
        _appendLocalVaultReply(text,
            'Private file rename is unavailable. Nothing was changed.');
      }
      return;
    }
    final client = VaultAIClient(baseUrl: backendBaseUrl);
    final memorySessionEpoch = app._sessionEpoch;
    final memoryForegroundEpoch = app._sessionProbeEpoch;
    final memoryTerminationGeneration =
        st.SessionTermination.instance.generation;
    bool memoryAccessIsCurrent() =>
        currentAccess() &&
        app._sessionEpoch == memorySessionEpoch &&
        app._sessionProbeEpoch == memoryForegroundEpoch &&
        app._sessionForeground &&
        !app.sessionVerificationBlocked &&
        st.SessionTermination.instance.generation ==
            memoryTerminationGeneration &&
        !st.SessionTermination.instance.isTerminated;
    try {
      final memoryReply = await zk_memory_recall.tryZkPrivateMemoryRecall(
        prompt: text,
        readMemories: () => client.listZkMemories(
          authToken: token,
          limit: 0,
        ),
        accessIsCurrent: memoryAccessIsCurrent,
      );
      if (!memoryAccessIsCurrent()) return;
      if (memoryReply != null) {
        _zkPrivateChatFlow?.clear();
        _appendLocalVaultReply(text, memoryReply);
        final review = kEnableExactSearchEvidenceApproval
            ? zk_provider_evidence.ZkPrivateProviderEvidence.forMemory(
                question: text, localReply: memoryReply,
              )
            : null;
        if (review != null && memoryAccessIsCurrent()) {
          setState(() => msgs.add(_Msg(
            'assistant', '',
            kind: ChatMessage.kProviderEvidenceApproval,
            payload: {'provider_approval': review.approval},
          )));
          _scrollToBottom();
        }
        return;
      }
    } catch (_) {
      if (!memoryAccessIsCurrent()) return;
      _appendLocalVaultReply(
        text,
        'Private memory search is unavailable. Please try again later.',
      );
      return;
    }
    if (_zkPrivateChatFlow == null ||
        _zkPrivateChatToken != token ||
        _zkPrivateChatVaultId != vaultId ||
        !identical(_zkPrivateChatMvk, mvk)) {
      _zkPrivateChatToken = token;
      _zkPrivateChatVaultId = vaultId;
      _zkPrivateChatMvk = mvk;
      _zkPrivateChatFlow = zk_chat_flow.ZkPrivateChatFlow(
        accessIsCurrent: currentAccess,
        loadIndex: () => zk_chat_index.ZkPrivateChatIndexLoader(
          mvk: mvk,
          accessIsCurrent: currentAccess,
          allowPartialFileListing: true,
          loadAdditionalFiles:
              ZkPinFreeFileSession.instance.listOfferedForToken(token) &&
              ZkPinFreeFileSession.instance.downloadOfferedForToken(token)
                  ? () => _pinFreePrivateChatFileRecords(
                      client: client,
                      token: token,
                      accessIsCurrent: currentAccess,
                    )
                  : null,
          get: (path) => client.zkPrivateChatCiphertextGet(
            authToken: token,
            path: path,
            accessGuard: () {
              if (!currentAccess()) throw StateError('Vault access changed');
            },
          ),
        ).load(),
        sendGeneral: (prompt, history) => client.zkGeneralChat(
          authToken: token,
          message: prompt,
          history: history,
        ),
        vaultName: app.vaultName,
      );
    }
    try {
      if (await _tryPinFreeChatFileLookup(
        client: client,
        token: token,
        text: text,
        accessIsCurrent: memoryAccessIsCurrent,
      )) return;
      if (!memoryAccessIsCurrent()) return;
    } catch (_) {
      if (!memoryAccessIsCurrent()) return;
      _appendLocalVaultReply(
        text,
        'Private file search is unavailable. Please try again later.',
      );
      return;
    }
    setState(() {
      selectedSection = _DashboardSection.chat;
      sending = true;
      thinking = true;
      msgs.add(_Msg('user', text));
      input.clear();
    });
    _scrollToBottom();
    try {
      final privateFileLookup =
          ZkPinFreeFileSession.instance.listOfferedForToken(token) &&
          extractLocalFileLookupQuery(text) != null;
      final turn = await _zkPrivateChatFlow!.run(
        text, forcePrivate: forcePrivate || privateFileLookup,
      );
      if (!currentAccess()) return;
      final local = turn.local;
      final selected = local.selection;
      _Msg answer;
      switch (local.disposition) {
        case zk_private_chat.ZkLocalChatDisposition.general:
          answer = _Msg(
            'assistant',
            turn.generalReply ?? 'I could not answer that question right now.',
          );
        case zk_private_chat.ZkLocalChatDisposition.found:
          if (selected == null) {
            answer = _Msg('assistant', 'I could not find a match.');
          } else if (selected.kind == zk_private_chat.ZkLocalChatKind.file &&
              kZkChatFileCardsEnabled) {
            answer = _Msg(
              'assistant',
              'Found “${selected.title}” in your vault.',
              kind: ChatMessage.kVaultFile,
              fileId: selected.id,
              fileName: selected.title,
              mimeType: selected.mimeType,
              payload: selected.requiresLegacyProof
                  ? const {'pin_free_chat_file': true}
                  : const {'zk_private_chat_v2': true},
            );
          } else {
            answer = _Msg(
              'assistant',
              'Found “${selected.title}” in your vault.'
                  '${selected.kind == zk_private_chat.ZkLocalChatKind.file ? ' File viewing is not enabled in this build.' : ''}',
            );
          }
        case zk_private_chat.ZkLocalChatDisposition.ambiguous:
          final names = local.matches
              .take(5)
              .map((r) => '“${r.title}”')
              .join(', ');
          answer = _Msg(
            'assistant',
            'I found several matches: $names. Please describe the one you want.',
          );
        case zk_private_chat.ZkLocalChatDisposition.related:
          if (selected == null) {
            answer = _Msg('assistant', 'Select a file first.');
          } else {
            final envelope = zk_private_chat.ZkLocalFileRelations.envelope(
              anchor: selected,
              matches: local.matches,
              incomplete: turn.indexIncomplete,
            );
            answer = _Msg(
              'assistant',
              envelope['message'] as String,
              kind: ChatMessage.kRelatedFilesGraph,
              payload: <String, dynamic>{
                'anchor': envelope['anchor'],
                'relationships': envelope['relationships'],
                'count': local.matches.length,
              },
            );
          }
        case zk_private_chat.ZkLocalChatDisposition.needsPrivateIndex:
          answer = _Msg(
            'assistant',
            'I could not find that media from its saved name or searchable text. '
                'Visual and spoken-content search is not available yet.',
          );
        case zk_private_chat.ZkLocalChatDisposition.notFound:
          answer = _Msg(
            'assistant',
            'I could not find a match in the searchable encrypted records.'
                '${turn.indexIncomplete ? ' Some records could not be searched.' : ''}',
          );
        case zk_private_chat.ZkLocalChatDisposition.unsupportedAction:
          answer = _Msg(
            'assistant',
            'That vault action is not available in private chat yet.',
          );
      }
      final review = kEnableExactSearchEvidenceApproval
          ? zk_provider_evidence.ZkPrivateProviderEvidence.forFiles(
              question: text,
              matches: local.matches,
              incomplete: turn.indexIncomplete,
            )
          : null;
      setState(() {
        msgs.add(answer);
        if (review != null) {
          msgs.add(_Msg(
            'assistant', '',
            kind: ChatMessage.kProviderEvidenceApproval,
            payload: {'provider_approval': review.approval},
          ));
        }
      });
      _scrollToBottom();
    } catch (_) {
      if (currentAccess()) {
        _appendAssistantMessage(
          'Private chat is temporarily unavailable. Please try again.',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          sending = false;
          thinking = false;
        });
      }
    }
  }

  Future<void> _sendZkPrivateAttachments({
    required AppState app,
    required String token,
    required SecretKey mvk,
    required String text,
    required bool Function() currentAccess,
  }) async {
    if (!kEnableFileV2UiRead || !kEnableNewFileV2Upload) {
      _appendAssistantMessage(
        'Private file upload is not available in this app version.',
      );
      return;
    }
    final vaultName = app.vaultName;
    if (!currentAccess() ||
        vaultName == null ||
        vaultName.isEmpty ||
        !identical(zk_mvk_store.ZkActiveMvk.current(), mvk)) {
      _appendAssistantMessage('Unlock your vault and try the upload again.');
      return;
    }

    final selected = List<_Attachment>.of(attachments);
    final attachmentTitle = attachmentTitleFromComposerText(
      text,
      attachmentCount: selected.length,
    );
    final pending = <_Attachment>[
      for (var i = 0; i < selected.length; i++)
        i == 0 && attachmentTitle != null
            ? selected[i].copy(displayName: attachmentTitle)
            : selected[i],
    ];
    final plannedBytes = pending
        .where((attachment) =>
            !attachment.uploaded &&
            _findQueueJob(attachment.id)?.preparedNewV2 == null)
        .fold<int>(0, (total, attachment) => total + attachment.size);
    final availableBytes =
        (app.effectiveStorageLimitBytes - app.storageUsedBytes).clamp(
          0,
          app.effectiveStorageLimitBytes,
        );
    if (plannedBytes > availableBytes) {
      final choice = await NotEnoughStorageDialog.show(
        context,
        plannedBytes: plannedBytes,
        availableBytes: availableBytes,
      );
      if (!currentAccess()) return;
      if (choice == StorageLimitDialogChoice.upgrade) {
        Navigator.pushNamed(context, '/storage');
      }
      return;
    }
    if (!currentAccess()) return;
    setState(() {
      selectedSection = _DashboardSection.chat;
      sending = true;
    });
    try {
      // Private uploads use only the active MVK and a stable V2 queue job.
      // The accompanying prompt remains local; general AI cannot analyze it.
      await _uploadAttachments(
        client: VaultAIClient(baseUrl: backendBaseUrl),
        vaultName: vaultName,
        pin: '',
        authToken: token,
        pendingAttachments: pending,
        accompanyingText: text,
        showUploadMessages: false,
      );
      if (!currentAccess()) return;

      final saved = <_Attachment>[];
      final failed = <_Attachment>[];
      for (var i = 0; i < selected.length; i++) {
        if (pending[i].uploaded && pending[i].uploadedFileId != null) {
          selected[i].uploaded = true;
          selected[i].uploadedFileId = pending[i].uploadedFileId;
          saved.add(selected[i]);
        } else {
          failed.add(selected[i]);
        }
      }
      if (saved.isNotEmpty) {
        final summaries = <ChatAttachmentSummary>[
          for (final attachment in saved)
            ChatAttachmentSummary(
              name: pending
                      .firstWhere((candidate) => candidate.id == attachment.id)
                      .displayName ??
                  attachment.name,
              kind: attachment.kind,
              mimeType: attachment.mimeType,
              size: attachment.size,
            ),
        ];
        final savedCount = saved.length;
        setState(() {
          attachments.removeWhere(saved.contains);
          msgs.add(_Msg('user', text, attachments: summaries));
          msgs.add(
            _Msg(
              'assistant',
              '$savedCount ${savedCount == 1 ? 'file' : 'files'} saved privately. '
                  'Open Files to view ${savedCount == 1 ? 'it' : 'them'}. '
                  'AI analysis of attached files is not available in private chat yet.'
                  '${failed.isNotEmpty ? ' ${failed.length} could not be saved; retry from the attachment panel.' : ''}',
            ),
          );
          input.clear();
        });
        _scrollToBottom();
        unawaited(_loadVaultFiles());
      } else {
        _appendAssistantMessage(
          _uploadQueue.stoppedForStorage
              ? 'The file was not saved because your vault has too little storage. '
                    'Free space or upgrade, then retry.'
              : 'The file was not saved. Check the upload status and retry.',
        );
      }
    } catch (_) {
      if (currentAccess()) {
        _appendAssistantMessage(
          'The private file was not saved. Check the upload status and retry.',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          sending = false;
          thinking = false;
        });
      }
    }
  }

  Future<void> _sendOnce() async {
    final text = input.text.trim();
    if ((text.isEmpty && attachments.isEmpty) || sending) return;

    final app = context.read<AppState>();
    final token = app.sessionToken;

    if (token == null) {
      _appendAssistantMessage('Session expired. Please sign in again.');
      return;
    }

    final authToken = token;
    final vaultName = app.vaultName;
    final activeVaultId = app.vaultId;

    if (!app.unlocked) {
      _appendAssistantMessage(
          'Your vault is locked. Please enter your PIN again.');
      return;
    }

    final zkChatMvk = zk_mvk_store.ZkActiveMvk.current();
    final bridgeRoute = zk_general_bridge.resolveZkGeneralBridgeRoute(
      enabled: kEnableZkGeneralChatBridge || kEnableZkGeneralOnlyChatBridge,
      hasZkHandle: app.vaultHandle?.isNotEmpty == true,
      hasMvk: zkChatMvk != null,
      mvkMatchesVault: activeVaultId != null &&
          zk_mvk_store.ZkActiveMvk.currentVaultId() == activeVaultId,
      hasAttachments: attachments.isNotEmpty,
      prompt: text,
      vaultName: vaultName,
      preserveLegacyPrivateChat:
          kEnableZkGeneralOnlyChatBridge && !kEnableZkGeneralChatBridge,
    );
    if (bridgeRoute == zk_general_bridge.ZkGeneralBridgeRoute.unavailable) {
      _appendAssistantMessage(
          'Your vault encryption key is unavailable. Please lock and unlock your vault again.');
      return;
    }
    if (bridgeRoute == zk_general_bridge.ZkGeneralBridgeRoute.general) {
      await _sendZkGeneralBridgeChat(
        app: app, token: authToken, vaultId: activeVaultId!,
        mvk: zkChatMvk!, text: text,
      );
      return;
    }
    if (bridgeRoute == zk_general_bridge.ZkGeneralBridgeRoute.privateLocal) {
      await _sendZkPrivateChat(
        app: app, token: authToken, vaultId: activeVaultId!,
        mvk: zkChatMvk!, text: text,
        forcePrivate: true, safeBridgeOnly: true,
      );
      return;
    }
    final zkRoute = zk_chat_flow.resolveZkChatEntryRoute(
      privateChatEnabled:
          kEnableZkPrivateChat || signedPrivateChatOfferedForToken(authToken),
      hasZkHandle: app.vaultHandle?.isNotEmpty ?? false,
      hasMvk: zkChatMvk != null,
      mvkMatchesVault: activeVaultId != null &&
          zk_mvk_store.ZkActiveMvk.currentVaultId() == activeVaultId,
    );
    if (zkRoute == zk_chat_flow.ZkChatEntryRoute.unavailable) {
      _appendAssistantMessage(
          'Your vault encryption key is unavailable. Please lock and unlock your vault again.');
      return;
    }
    if (zkRoute == zk_chat_flow.ZkChatEntryRoute.privateChat) {
      // Explicit saved-login actions use the local MVK-only item flow. They
      // must run before private chat dispatch, including a pending Delete
      // confirmation from the Logins page or a local login card.
      if (attachments.isEmpty &&
          _pendingClientSecureItemDeleteService != null &&
          await _tryResolveClientSecureItemDelete(text)) {
        return;
      }
      final localCommand = attachments.isEmpty
          ? parseVaultLocalContentCommand(text) : null;
      if (attachments.isEmpty &&
          (_pendingLocalDelete?.kind == VaultLocalContentKind.login ||
              localCommand?.kind == VaultLocalContentKind.login) &&
          await _tryLocalVaultContentCommand(text)) {
        return;
      }
      await _sendZkPrivateChat(
        app: app, token: authToken, vaultId: activeVaultId!,
        mvk: zkChatMvk!, text: text,
      );
      return;
    }

    vlog('chat.preSend', {
      'vault_id': activeVaultId,
      'vaultName': vaultName,
      'unlocked': app.unlocked,
      'authTokenLen': authToken.length,
      'hasKeyForRequested': activeVaultId != null && vaultName != null
          ? _VaultCrypto.hasKeyFor(vaultId: activeVaultId, vaultName: vaultName)
          : false,
      'cryptoSnapshot': _VaultCrypto.debugSnapshot(),
    });

    if (vaultName == null) {
      _appendAssistantMessage(
          'Your vault is locked. Please enter your PIN again.');
      return;
    }

    if (activeVaultId == null ||
        !_VaultCrypto.hasKeyFor(vaultId: activeVaultId, vaultName: vaultName)) {
      vlog('chat.preSend.GUARD_TRIPPED', {
        'reason': activeVaultId == null
            ? 'no vault_id'
            : 'no key for (vault_id,vaultName)',
        'vault_id': activeVaultId,
        'vaultName': vaultName,
      });
      app.handleApiException(const InvalidVaultUnlockException());
      return;
    }

    if (attachments.isEmpty && await _tryResolveClientSecureItemDelete(text)) {
      return;
    }

    // Deterministic ACCOUNT-USERNAME intent (login identifier only).
    // "What is my username" / "What's my account name" / "What
    // username did I register" is answered directly from
    // authenticated local state, without hitting the LLM path
    // (which would echo the VLT-* handle or return document
    // noise) and without sending the raw canonical username to
    // the backend. Never surfaces a raw exception, VLT handle,
    // UUID, or display name as the login identifier.
    //
    // AI-side identity questions deliberately do NOT match this
    // regex — they fall through to the LLM path where the server-
    // injected vault-AI identity context answers with the
    // persistent AI keeper's name and role.
    if (attachments.isEmpty && _tryDirectAccountUsernameReply(text, app)) {
      input.clear();
      return;
    }

    if (await _tryLocalMemorySaveCommand(text)) {
      return;
    }

    if (await _tryLocalVaultContentCommand(text)) {
      return;
    }

    if (await _trySavedFileRenameCommand(text)) {
      return;
    }

    if (await _tryLocalVaultFileLookupReply(text)) {
      return;
    }

    setState(() {
      selectedSection = _DashboardSection.chat;
    });

    final client = VaultAIClient(baseUrl: backendBaseUrl);
    final replyLanguageCode = app.chatReplyLanguageCode;
    final rawPendingAttachments = attachments.map((a) => a.copy()).toList();
    final attachmentTitle = attachmentTitleFromComposerText(
      text,
      attachmentCount: rawPendingAttachments.length,
    );
    final pendingAttachments = attachmentTitle == null
        ? rawPendingAttachments
        : [
            for (var i = 0; i < rawPendingAttachments.length; i++)
              i == 0
                  ? rawPendingAttachments[i].copy(displayName: attachmentTitle)
                  : rawPendingAttachments[i],
          ];

    if (pendingAttachments.isNotEmpty) {
      final plannedBytes =
          pendingAttachments.fold<int>(0, (acc, a) => acc + a.size);
      final usedBytes = app.storageUsedBytes;
      final limitBytes = app.effectiveStorageLimitBytes;
      final availableBytes =
          (limitBytes - usedBytes) < 0 ? 0 : (limitBytes - usedBytes);
      if (plannedBytes > availableBytes) {
        String? folderName;
        for (final a in pendingAttachments) {
          final firstSlash = a.name.indexOf('/');
          if (firstSlash > 0) {
            folderName = a.name.substring(0, firstSlash);
            break;
          }
        }
        final choice = await NotEnoughStorageDialog.show(
          context,
          plannedBytes: plannedBytes,
          availableBytes: availableBytes,
          folderName: folderName,
        );
        if (!mounted) return;
        if (choice == StorageLimitDialogChoice.upgrade) {
          Navigator.pushNamed(context, '/storage');
        }

        return;
      }
    }

    final attachmentSummaries = pendingAttachments
        .map((a) => ChatAttachmentSummary(
              name: a.displayName ?? a.name,
              kind: a.kind,
              mimeType: a.mimeType,
              size: a.size,
            ))
        .toList(growable: false);

    setState(() {
      sending = true;
      msgs.add(_Msg(
        'user',
        text,
        attachments: attachmentSummaries.isEmpty ? null : attachmentSummaries,
      ));
      input.clear();
      attachments.clear();
    });
    _scrollToBottom();

    var uploadedFileIds = <String>[];
    final hadAttachments = pendingAttachments.isNotEmpty;
    final pinFreeZkUpload = hadAttachments && kRequirePinFreeZkFiles &&
        app.vaultHandle?.isNotEmpty == true;
    final privateV2Upload = hadAttachments &&
        (kEnableNewFileV2Upload || pinFreeZkUpload) &&
        (zk_mvk_store.ZkActiveMvk.current() != null ||
            app.vaultHandle?.isNotEmpty == true);
    var uploadCommitted = false;

    try {
      // The V2 writer uses only the active MVK. A missing MVK fails closed in
      // _uploadAttachments; never read or forward the cached PIN on this path.
      final pin = privateV2Upload ? '' : await _VaultCrypto.currentPinOrThrow();

      final uploadOutcome = await _uploadAttachments(
        client: client,
        vaultName: vaultName,
        pin: pin,
        authToken: authToken,
        pendingAttachments: pendingAttachments,
        accompanyingText: attachmentTitle == null ? text : null,
      );
      uploadedFileIds = uploadOutcome.uploadedIds;
      uploadCommitted = uploadedFileIds.isNotEmpty;

      if (hadAttachments) {
        if (!privateV2Upload) await app.refreshVaultStats();
        await _loadVaultFiles();
        if (!privateV2Upload) {
          await _reloadVaultLoginsAfterMutation();
        }
      }

      if (privateV2Upload) {
        if (!mounted) return;
        setState(() => sending = false);
        _appendAssistantMessage(uploadedFileIds.isNotEmpty
            ? 'File saved privately. Open Files to view it. Chat analysis '
              'for new private files is not available yet.'
            : 'The private file was not saved. Check the upload status and '
              'retry.');
        return;
      }

      if (text.isEmpty && uploadedFileIds.isNotEmpty) {
        if (!mounted) return;
        setState(() {
          sending = false;
        });
        return;
      }

      if (hadAttachments && attachmentTitle != null) {
        if (!mounted) return;
        setState(() {
          sending = false;
        });
        return;
      }

      if (uploadOutcome.autoNamedAny) {
        if (!mounted) return;
        setState(() {
          sending = false;
        });
        return;
      }

      setState(() {
        thinking = true;
      });
      _scrollToBottom();
      int? assistantIndex;
      String buffer = '';
      // Per-send ZK memory-proposal state. The backend emits the
      // sentinel exactly once per turn, but SSE decoding may deliver
      // it across chunks — track whether we've already fired the
      // client finalize so we do not double-POST if the sentinel is
      // re-observed after buffer growth.
      bool memoryProposalFinalized = false;
      bool memoryProposalFinalizeFailed = false;

      // 2026-07-22 atomic crypto context snapshot. This is the ONE
      // place the /chat send path samples the vault's key + KDF
      // metadata, and BOTH values come from the same immutable
      // VaultCryptoContext object. NEVER read the key and metadata
      // from separate getters — that produced the production
      // "encrypted with MVK, declared PBKDF2 metadata" ciphertext
      // whose server-side decrypt failed and mis-signed-out the
      // user. NEVER await between capturing the snapshot and
      // finishing the encrypt+request-build unless the SAME
      // snapshot object is retained.
      final ctxSnapshot = VaultCryptoRegistry.current;
      if (ctxSnapshot == null ||
          ctxSnapshot.vaultId != activeVaultId ||
          ctxSnapshot.vaultName != vaultName) {
        // No live context for the caller's vault. Do NOT force PIN
        // (that would be the pre-2026-07-22 silent-sign-out bug).
        // Surface a clear typed error and preserve the input; the
        // route guard will guide the user to /pin only when the
        // session itself is missing.
        vlog('chat.preSend.no_context', {
          'has_ctx': ctxSnapshot != null,
          'ctx_vault_id': ctxSnapshot?.vaultId,
          'ctx_vault_name': ctxSnapshot?.vaultName,
          'active_vault_id': activeVaultId,
          'active_vault_name': vaultName,
        });
        setState(() {
          sending = false;
          thinking = false;
          if (msgs.isNotEmpty && msgs.last.role == 'user') {
            msgs.removeLast();
          }
          input.text = text;
          input.selection = TextSelection.collapsed(offset: text.length);
        });
        rootScaffoldMessengerKey.currentState?.clearSnackBars();
        rootScaffoldMessengerKey.currentState?.showSnackBar(
          const SnackBar(
            content: Text(
              'Vault crypto state is out of sync. Please tap send '
              'again.',
            ),
          ),
        );
        return;
      }
      final chatRequestId =
          '${DateTime.now().microsecondsSinceEpoch}_${ctxSnapshot.generation}';
      final saltFp = cryptoFingerprintForSaltBase64(ctxSnapshot.saltBase64);
      final encryptedMessage = await encryptWithContext(
        plaintext: text,
        context: ctxSnapshot,
      );
      vlog('chat.body.diag', {
        'chat_request_id': chatRequestId,
        'vault_id': ctxSnapshot.vaultId,
        'context_generation': ctxSnapshot.generation,
        'salt_fp12_sent': saltFp,
        'iterations_sent': ctxSnapshot.iterations,
        'kdf_fields_present': true,
        'encrypted_length': encryptedMessage.length,
      });

      final hintForThisSend = _nextSelectionHint;
      _nextSelectionHint = null;
      // The kdf metadata sent to the server MUST be the same fields
      // from the same ctxSnapshot the encryption used above — no
      // separate lookups. This is the atomicity contract the
      // production incident traced back to.
      final stream = client.chatStream(
        encryptedMessage: encryptedMessage,
        vaultName: vaultName,
        pin: pin,
        authToken: authToken,
        uploadedFileIds: uploadedFileIds,
        appLocale: replyLanguageCode,
        selectionHint: hintForThisSend,
        kdfSaltUsed: ctxSnapshot.saltBase64,
        kdfIterationsUsed: ctxSnapshot.iterations,
      );

      try {
        await for (final encryptedChunk in stream) {
          try {
            final decryptedChunk = await _VaultCrypto.decrypt(encryptedChunk);
            if (!mounted) return;
            buffer += decryptedChunk;
            if (memoryProposalFinalizeFailed) {
              buffer = 'I could not confirm that memory was saved. '
                  'Check Memory before retrying.';
            }

            // ZK memory-proposal sentinel: the backend emits
            // <<VAULTAI_MEMORY_PROPOSAL>>{json}<<END>> at the head
            // of the reply for ZK vaults. Strip it from the visible
            // buffer BEFORE any downstream parse/render, and fire
            // the client-side finalize (encrypt under memoryKey,
            // compute memory_lookup_hash, POST to
            // /vault/ciphertext/vault-ai-memory) exactly once. If
            // finalize fails (network drop, tab close, crypto
            // error) the memory is not saved — the correct ZK
            // failure mode. No plaintext ever hits the DB.
            final stripped = extractAndStripMemoryProposal(
              buffer: buffer,
              alreadyFinalized: memoryProposalFinalized,
            );
            buffer = stripped.strippedBuffer;
            if (stripped.jsonPayload != null && !memoryProposalFinalized) {
              memoryProposalFinalized = true;
              final saved = await _finalizeMemoryProposalBestEffort(
                jsonPayload: stripped.jsonPayload!,
                authToken: authToken,
              );
              if (!saved) {
                memoryProposalFinalizeFailed = true;
                buffer = 'I could not confirm that memory was saved. '
                    'Check Memory before retrying.';
              }
            }

            // dart format off
            final structuredNow = _tryParseAssistantStructuredMessage(buffer);
            final _Msg replacement = structuredNow ?? _Msg('assistant', buffer);
            // dart format on
            setState(() {
              if (assistantIndex == null) {
                msgs.add(replacement);
                assistantIndex = msgs.length - 1;
                thinking = false;
              } else {
                msgs[assistantIndex!] = replacement;
              }
            });
            _scrollToBottom();
          } catch (e) {
            if (app.handleApiException(e)) return;
            if (!mounted) return;
            setState(() {
              thinking = false;
              if (assistantIndex == null) {
                msgs.add(_Msg('assistant', 'Decrypt error: $e'));
                assistantIndex = msgs.length - 1;
              } else {
                msgs[assistantIndex!] = _Msg('assistant', 'Decrypt error: $e');
              }
            });
          }
        }
      } catch (err) {
        final networkText = err.toString().toLowerCase();
        final isTransportDrop = networkText.contains('clientexception') ||
            networkText.contains('connection closed before full header') ||
            networkText.contains('connection reset') ||
            networkText.contains('socketexception');
        if (isTransportDrop) {
          if (!mounted) return;
          setState(() {
            thinking = false;
            sending = false;
            if (msgs.isNotEmpty && msgs.last.role == 'user') {
              msgs.removeLast();
            }
            input.text = text;
            input.selection = TextSelection.collapsed(offset: text.length);
          });
          rootScaffoldMessengerKey.currentState?.clearSnackBars();
          rootScaffoldMessengerKey.currentState?.showSnackBar(
            const SnackBar(
              content: Text(
                'The connection was interrupted. Your request was kept—tap send to retry.',
              ),
            ),
          );
          return;
        }
        // 2026-07-22: server 400 "Invalid PIN or corrupted data" is
        // NOT a session-expired condition and NOT an incorrect PIN
        // — it's a client-side crypto-context mismatch. Preserve
        // the user's input, drop the just-added user bubble, show
        // a typed snackbar, and keep everything else unchanged.
        // The atomic VaultCryptoContext + snapshot-once contract
        // above should prevent this from ever happening for a
        // modern client; if it does, we recover gracefully rather
        // than sign the user out.
        if (err is CryptoContextMismatchException) {
          if (!mounted) return;
          setState(() {
            thinking = false;
            sending = false;
            if (msgs.isNotEmpty && msgs.last.role == 'user') {
              msgs.removeLast();
            }
            input.text = text;
            input.selection = TextSelection.collapsed(offset: text.length);
          });
          rootScaffoldMessengerKey.currentState?.clearSnackBars();
          rootScaffoldMessengerKey.currentState?.showSnackBar(
            SnackBar(content: Text(err.message)),
          );
          return;
        }
        // 2026-07-21: 409 kdf_generation_stale is a specific,
        // recoverable state — the client's declared (salt, iter)
        // did not match the server's current DB (something rotated
        // between our unlock and this send). Re-derive the key from
        // the fresh values in the response body, put the user's
        // text back in the input so they can send again, and show
        // a clear snackbar. NEVER force PIN re-entry for this
        // exception (the session is intact) and NEVER auto-retry
        // the send (would double-post the user's message).
        if (err is KdfGenerationStaleException) {
          bool rederived = false;
          final freshSalt = err.currentPinSalt;
          final freshIter = err.currentKdfIterations;
          if (freshSalt != null &&
              freshSalt.isNotEmpty &&
              freshIter != null &&
              freshIter > 0) {
            rederived = await app.applyFreshKdfMetadata(
              pinSaltBase64: freshSalt,
              iterations: freshIter,
            );
          }
          if (!mounted) return;
          setState(() {
            thinking = false;
            sending = false;
            // Drop the just-added user message (send failed) so the
            // chat log doesn't imply the message was received.
            if (msgs.isNotEmpty && msgs.last.role == 'user') {
              msgs.removeLast();
            }
            // Put the text back in the input so the user can just
            // tap send again — no retyping.
            input.text = text;
            input.selection = TextSelection.collapsed(offset: text.length);
          });
          rootScaffoldMessengerKey.currentState?.clearSnackBars();
          if (rederived) {
            rootScaffoldMessengerKey.currentState?.showSnackBar(
              SnackBar(content: Text(err.message)),
            );
          } else {
            // Could not re-derive locally (no cached PIN, or the
            // server did not include current_pin_salt). Force a
            // fresh PIN entry with a specific, non-generic reason —
            // this is NOT the pre-2026-07-21 "unlock session
            // expired" silent bounce; the user has a clear
            // explanation.
            rootScaffoldMessengerKey.currentState?.showSnackBar(
              const SnackBar(
                content: Text(
                  'The vault was updated. Please enter your PIN '
                  'again to continue.',
                ),
              ),
            );
            rootNavigatorKey.currentState?.pushNamedAndRemoveUntil(
              '/pin',
              (_) => false,
            );
          }
          return;
        }
        // Route InvalidVaultUnlockException / VaultLockedException /
        // SessionTerminatedException / DeviceNotTrustedException
        // through the AppState handler so the vault re-locks, the
        // key cache is cleared, and the user lands on the correct
        // recovery screen. Without this, the SSE stream's outer
        // catch would paint the raw exception ("Error:
        // InvalidVaultUnlockException(message: ...)") straight into
        // the assistant bubble AND leave app.unlocked=true — the
        // 2026-07-20 dashboard-says-unlocked/chat-says-expired
        // desync symptom.
        if (app.handleApiException(err)) return;
        if (!mounted) return;
        setState(() {
          thinking = false;
          if (assistantIndex == null) {
            msgs.add(_Msg('assistant', 'Error: $err'));
            assistantIndex = msgs.length - 1;
          } else {
            msgs[assistantIndex!] = _Msg('assistant', 'Error: $err');
          }
        });
      }

      if (assistantIndex != null && buffer.isNotEmpty) {
        final structured = _tryParseAssistantStructuredMessage(buffer);
        if (structured != null && mounted) {
          setState(() {
            msgs[assistantIndex!] = structured;
          });
          // "download it" / "open it" / "view it" pronoun follow-ups
          // arrive as a vault_file card with pending_action set. Fire
          // the corresponding UI action once, on the next frame, so
          // the user's instruction actually completes without another
          // tap.
          _maybeTriggerPendingFileAction(structured);
        }
      }

      if (mounted && thinking) {
        setState(() => thinking = false);
      }

      unawaited(app.refreshVaultStats());
      unawaited(_loadVaultFiles());
      unawaited(_reloadVaultLoginsAfterMutation());

      if (!mounted) return;
      setState(() {
        sending = false;
      });
    } catch (e) {
      if (app.handleApiException(e)) return;
      if (!mounted) return;

      if (e is UploadCancelledException) {
        setState(() {
          thinking = false;
          sending = false;
        });
        return;
      }
      setState(() {
        thinking = false;
        msgs.add(_Msg(
          'assistant',
          uploadCommitted && hadAttachments
              ? 'Your file was saved. I could not complete the optional '
                  'follow-up.'
              : 'I could not complete that request. Try again.',
        ));
        sending = false;
      });
      _scrollToBottom();
    }
  }

  Widget _buildAttachmentPanel(bool isMobile) {
    if (attachments.isEmpty) return const SizedBox.shrink();
    return ChatAttachmentPanel(
      isMobile: isMobile,
      count: attachments.length,
      itemBuilder: (context, index) => _buildAttachmentRow(attachments[index]),
      onClear: sending || _sendDispatchInFlight ? null : _clearAttachments,
    );
  }

  Widget _buildAttachmentRow(_Attachment a) {
    final IconData icon;
    switch (a.kind) {
      case 'image':
        icon = Icons.image;
        break;
      case 'video':
        icon = Icons.videocam_outlined;
        break;
      case 'audio':
        icon = Icons.audiotrack;
        break;
      default:
        icon = Icons.insert_drive_file;
    }
    return InkWell(
      onTap: () => _previewLocalAttachment(a),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.03),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white10),
        ),
        child: Row(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: VaultColors.accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    a.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13,
                        color: Colors.white,
                        fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${a.kind} • ${_formatBytes(a.size)}',
                    style:
                        const TextStyle(fontSize: 11, color: VaultColors.textSecondary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.info_outline, size: 18),
          ],
        ),
      ),
    );
  }

  Widget _buildComposer(bool isMobile) {
    final vr = VaultResponsive.of(context);

    final composerBusy = sending || _sendDispatchInFlight;
    final canSend = !sending &&
        (input.text.trim().isNotEmpty || attachments.isNotEmpty) &&
        !_sendDispatchInFlight;

    Widget _attachmentIcon() => SizedBox(
          key: const Key('composer_attachment_button'),
          width: vr.composerIconButtonSize,
          height: vr.composerIconButtonSize,
          child: _buildAttachmentPlusMenu(),
        );

    Widget _micIcon() => SizedBox(
          key: const Key('composer_mic_button'),
          width: vr.composerIconButtonSize,
          height: vr.composerIconButtonSize,
          child: IconButton(
            padding: EdgeInsets.zero,
            iconSize: vr.isMobile ? 20 : 22,
            icon: Icon(_isListening ? Icons.mic : Icons.mic_none),
            color: _isListening ? VaultColors.accent : null,
            tooltip: _isListening ? 'Stop listening' : 'Speak',
            onPressed: composerBusy ? null : _toggleListening,
          ),
        );

    Widget _recordingStopIcon() => SizedBox(
          key: const Key('composer_stop_recording_button'),
          width: vr.composerIconButtonSize,
          height: vr.composerIconButtonSize,
          child: IconButton(
            padding: EdgeInsets.zero,
            iconSize: vr.isMobile ? 20 : 22,
            icon: const Icon(Icons.stop_circle),
            color: Colors.redAccent,
            tooltip: 'Stop recording',
            onPressed: composerBusy
                ? null
                : (_isVideoRecording
                    ? _toggleVideoRecording
                    : _toggleRecording),
          ),
        );

    Widget _sendButton() {
      final size = vr.composerSendButtonSize;
      final iconColor = canSend ? VaultColors.textOnAccent : Colors.white54;
      return Semantics(
        button: true,
        identifier: 'composer_send_button',
        label: composerBusy
            ? AppLocalizations.of(context).chatSending
            : AppLocalizations.of(context).chatSendButton,
        child: Material(
          key: const Key('composer_send_button'),
          color: canSend ? VaultColors.accent : VaultColors.surfaceMuted,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: canSend ? _send : null,
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(
                composerBusy ? Icons.hourglass_top : Icons.arrow_upward_rounded,
                size: vr.isMobile ? 18 : 20,
                color: iconColor,
              ),
            ),
          ),
        ),
      );
    }

    final textField = Semantics(
      container: true,
      identifier: 'chat_composer_field',
      textField: true,
      child: Focus(
        onKeyEvent: (node, event) {
          if (!isMobile &&
              event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.enter &&
              !HardwareKeyboard.instance.isShiftPressed) {
            if (canSend) _send();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: TextField(
          key: const Key('chat_composer_field'),
          controller: input,
          enabled: !composerBusy,
          decoration: InputDecoration(
            hintText: isMobile
                ? 'Ask Svaultai…'
                : AppLocalizations.of(context).chatComposerHint,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            isDense: true,
            contentPadding: EdgeInsets.symmetric(
              horizontal: 4,
              vertical: isMobile ? 8 : 10,
            ),
          ),
          minLines: vr.composerMinLines,
          maxLines: vr.composerMaxLines,
          textInputAction:
              isMobile ? TextInputAction.send : TextInputAction.newline,
          keyboardType: TextInputType.multiline,
          onSubmitted: isMobile && canSend ? (_) => _send() : null,
          onChanged: (_) {
            setState(() {});
          },
        ),
      ),
    );

    return SafeArea(
      top: false,
      bottom: true,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          isMobile ? 10 : 16,
          6,
          isMobile ? 10 : 16,
          isMobile ? 6 : 12,
        ),
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: vr.composerHorizontalPadding,
            vertical: vr.composerVerticalPadding,
          ),
          decoration: BoxDecoration(
            color: VaultColors.surfaceElevated,
            borderRadius: BorderRadius.circular(isMobile ? 22 : 20),
            border: Border.all(color: Colors.white10),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              _attachmentIcon(),
              if (_isRecording || _isVideoRecording) _recordingStopIcon(),
              _micIcon(),
              const SizedBox(width: 4),
              Expanded(child: textField),
              const SizedBox(width: 6),
              _sendButton(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildChatView(bool isMobile) {
    final app = context.watch<AppState>();
    return Column(
      children: [
        Expanded(
          child: ChatMessageList(
            key: const Key('chat_message_list'),
            messages: msgs,
            thinking: thinking,

            streaming:
                sending && msgs.isNotEmpty && msgs.last.role == 'assistant',
            isMobile: isMobile,
            padding: EdgeInsets.symmetric(
              horizontal: isMobile ? 8 : 16,
              vertical: isMobile ? 8 : 12,
            ),
            scrollController: _scrollController,
            // Typing indicator identity: the user-chosen vault
            // name (``AppState._vaultName``), which is the vault's
            // own identity — the same string the user typed to
            // sign into the vault and the same string the LLM is
            // instructed to identify as. It is a per-vault value
            // (e.g. "Brain", "My Safe", "Family Vault"), NOT a
            // hardcoded global constant.
            //
            // 2026-07-22 fix: the previous binding was
            // ``vaultName: app.displayName`` — that field is the
            // human owner's display label (e.g. "Chosen"), not
            // the vault's identity, and produced the incident
            // "Chosen is thinking..." for a user named Chosen.
            // Never re-bind this parameter to app.displayName or
            // to a hardcoded literal; the vault-name registry
            // pattern (AppState.setSession populates
            // ``_vaultName`` from the authenticated backend
            // vault_name and clears it on sign-out) is the single
            // source of truth per-session.
            vaultName: app.vaultName,
            // Per-file in-flight state, watched from AppState so the
            // whole chat rebuilds when any file starts / finishes a
            // view or download. Individual cards render their own
            // spinner / disabled buttons based on set membership.
            viewInFlightFileIds: app.viewInFlightFileIds,
            downloadInFlightFileIds: app.downloadInFlightFileIds,
            onOpenVaultFile: (msg) => _openVaultFileCard(msg),
            onDownloadVaultFile: (msg) => _downloadVaultFileCard(msg),
            onShowMoreFiles: () => _requestMoreFiles(),
            isShowMoreFilesInFlight: app.showMoreFilesInFlight,
            onCardAction: _handleChatCardAction,
            onShowRelated: _showRelatedFilesForFile,
            onLoadRelated: _fetchRelatedFilesEnvelope,
            onScanRemaining: _handleScanRemaining,
            onDeepAnswerPoll: _pollDeepAnswerJob,
            onDeepAnswerReady: _promoteDeepAnswerResult,
            isDeepScanActive: ({
              required String intent,
              required String normalizedQuery,
            }) =>
                isDeepScanActive(
              intent: intent,
              normalizedQuery: normalizedQuery,
            ),

            onSecureItemView: (itemId, title, itemType) {
              final safeTitle = title.trim();
              if (_privateZkSavedItemSession(context.read<AppState>())) {
                _openSecureItemView(safeTitle, itemType, itemId: itemId);
              } else {
                _sendQuickPrompt(
                    safeTitle.isEmpty ? 'show me' : 'show me $safeTitle');
              }
            },

            onSecureItemReveal: null,
            onSecureItemCopyUsername: (username) {
              Clipboard.setData(ClipboardData(text: username));
              _showSnack('Username copied');
            },
            onSecureItemCopyValue: (value) {
              Clipboard.setData(ClipboardData(text: value));
              _showSnack('Value copied');
            },
            onSecureItemEdit: (title, itemType) {
              _openSecureItemEditDialog(title, itemType);
            },
            onSecureItemDelete: (title, itemType) {
              _startSecureItemDeleteConfirmation(title, itemType);
            },

            onCryptoWalletAction: _handleCryptoWalletChatAction,

            onOpenVault: () {
              if (mounted) {
                setState(() => selectedSection = _DashboardSection.dashboard);
              }
            },
            onOpenAssetDetail: (asset) {
              if (!mounted) return;
              setState(() => selectedSection = _DashboardSection.cryptoVault);
            },
            onOpenSendFlow: () {
              if (!mounted) return;
              setState(() => selectedSection = _DashboardSection.cryptoVault);
            },
            onOpenSecurityPage: () {
              if (!mounted) return;
              setState(() => selectedSection = _DashboardSection.settings);
            },
            onOpenBillingPage: () {
              if (!mounted) return;
              Navigator.of(context).pushNamed(
                '/storage',
                arguments: const {'autoOpenPicker': true},
              );
            },
            onOpenStoragePage: () {
              if (!mounted) return;
              setState(() => selectedSection = _DashboardSection.files);
            },
            onOpenVaultItem: (category, id) {
              if (!mounted) return;
              switch (category) {
                case 'login':
                case 'generated_login':
                case 'id_document':
                case 'secure_item':
                  setState(() => selectedSection = _DashboardSection.logins);
                  break;
                case 'crypto':
                  setState(
                      () => selectedSection = _DashboardSection.cryptoVault);
                  break;
                case 'file':
                case 'document':
                  setState(() => selectedSection = _DashboardSection.files);
                  break;
                case 'activity':
                  setState(() => selectedSection = _DashboardSection.dashboard);
                  break;
                default:
                  setState(() => selectedSection = _DashboardSection.dashboard);
              }
            },
            onSearchVault: (query) {
              _sendQuickPrompt('search my vault for $query');
            },

            onFetchCryptoBalance: ({
              required String asset,
              required String address,
            }) async {
              return _fetchCryptoBalanceForChatCard(
                asset: asset,
                address: address,
              );
            },
            onFetchCryptoActivity: ({
              required String asset,
              required String address,
              int limit = 10,
            }) async {
              return _fetchCryptoActivityForChatCard(
                asset: asset,
                address: address,
                limit: limit,
              );
            },

            cryptoCache: CryptoChatLiveCache.instance,

            cryptoEntitled: context.watch<AppState>().isCryptoEntitled,
            onOpenCryptoUpgrade: () {
              if (!mounted) return;
              Navigator.of(context).pushNamed(
                '/storage',
                arguments: const {'autoOpenPicker': true},
              );
            },
          ),
        ),
        if (_isVideoRecording) _buildRecordingBanner(),
        _buildImportPanel(),
        _buildAttachmentPanel(isMobile),
        _buildComposer(isMobile),
      ],
    );
  }

  Widget _buildFilesSection(bool isMobile) {
    if (_fileListRefreshRequired) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Your files changed during this session. They are still saved.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                OutlinedButton(
                  key: const Key('files_changed_sign_in_button'),
                  onPressed: () async {
                    await context.read<AppState>().signOut();
                    if (!mounted) return;
                    Navigator.pushNamedAndRemoveUntil(
                      context, '/login', (route) => false,
                    );
                  },
                  child: const Text('Sign in once to refresh files'),
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (loadingFiles) {
      return const Center(
        child: CircularProgressIndicator(),
      );
    }

    if (vaultFiles.isEmpty) {
      return SingleChildScrollView(
        padding: EdgeInsets.all(isMobile ? 12 : 20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: Container(
              width: double.infinity,
              padding: EdgeInsets.all(
                  MediaQuery.of(context).size.width < 600 ? 16 : 24),
              decoration: BoxDecoration(
                color: VaultColors.surfaceElevated,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: Colors.white10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    AppLocalizations.of(context).filesTitle,
                    style: TextStyle(
                        fontSize: vrHeadline(context),
                        fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'No files uploaded yet. Upload images, PDFs, spreadsheets, and documents from chat.',
                    style: TextStyle(
                      color: VaultColors.textSecondary,
                      fontSize: 15,
                      height: 1.6,
                    ),
                  ),
                  const SizedBox(height: 14),
                  OutlinedButton.icon(
                    key: const Key('files_empty_refresh_button'),
                    onPressed: _loadVaultFiles,
                    icon: const Icon(Icons.refresh),
                    label: Text(
                      AppLocalizations.of(context).commonRefresh,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return SingleChildScrollView(
      padding: EdgeInsets.all(isMobile ? 12 : 20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1000),
          child: Semantics(
            container: true,
            identifier: 'files_list',
            child: Column(
              key: const Key('files_list'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: double.infinity,
                  padding: EdgeInsets.all(
                      MediaQuery.of(context).size.width < 600 ? 16 : 24),
                  decoration: BoxDecoration(
                    color: VaultColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: Colors.white10),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              AppLocalizations.of(context).filesTitle,
                              style: TextStyle(
                                  fontSize: vrHeadline(context),
                                  fontWeight: FontWeight.w800),
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              'Open and manage files saved in your vault.',
                              style: TextStyle(
                                color: VaultColors.textSecondary,
                                fontSize: 15,
                              ),
                            ),
                          ],
                        ),
                      ),
                      OutlinedButton.icon(
                        key: const Key('files_refresh_button'),
                        onPressed: _loadVaultFiles,
                        icon: const Icon(Icons.refresh),
                        label: Text(
                          AppLocalizations.of(context).commonRefresh,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                const ZkSemanticSearchUnavailableBanner(),
                if (_folderTreeData != null)
                  FolderBrowser(
                    treeData: _folderTreeData!,
                    isMobile: isMobile,
                    searchQuery: _folderSearchQuery,
                    onSearchChanged: (q) {
                      setState(() {
                        _folderSearchQuery = q;
                      });
                    },
                    onNavigateToPath: _navigateToFolder,
                    fileItemBuilder: (json) => _buildVaultFileCard(
                      _VaultStoredFile.fromJson(json),
                    ),
                  )
                else
                  ...vaultFiles.map(_buildVaultFileCard),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVaultFileCard(_VaultStoredFile file) {
    final label = file.savedName != null && file.savedName!.trim().isNotEmpty
        ? file.savedName!
        : file.fileName;
    final cloudChoiceAvailable = file.cloudAnalysisEligible && !file.v2Available;

    final subtitleParts = <String>[
      if (file.assetType != null && file.assetType!.isNotEmpty) file.assetType!,
      _formatBytes(file.fileSize),
      if (file.needsNaming) 'needs naming',
      if (cloudChoiceAvailable)
        file.cloudAnalysisAllowed
            ? 'OpenAI analysis on' : 'OpenAI analysis off',
      if (file.relativePath != null && file.relativePath!.isNotEmpty)
        file.relativePath!,
    ];

    return Semantics(
      container: true,
      identifier: 'files_file_card_${file.id}',
      child: Container(
        key: ValueKey('files_file_card_${file.id}'),
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: VaultColors.surfaceElevated,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white10),
        ),
        child: Row(
          children: [
            Container(
              width: 54,
              height: 54,
              decoration: BoxDecoration(
                color: VaultColors.accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(
                () {
                  if (_isVideoMime(file.contentType) ||
                      file.assetType == 'video') {
                    return Icons.videocam_outlined;
                  }
                  if (_isAudioMime(file.contentType) ||
                      file.assetType == 'audio') {
                    return Icons.audiotrack;
                  }
                  if (_isImageMime(file.contentType) ||
                      file.assetType == 'image') {
                    return Icons.image_outlined;
                  }
                  return Icons.insert_drive_file_outlined;
                }(),
                color: VaultColors.accent,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    // 2026-07-21 c2f917e follow-up: never surface
                    // vault_name in normal UI. Use display_name; fall
                    // back to the neutral 'Vault' literal.
                    'Hidden for privacy. Ask ${context.read<AppState>().displayName?.trim().isNotEmpty == true ? context.read<AppState>().displayName!.trim() : 'Vault'} in chat to retrieve this file.',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: VaultColors.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    subtitleParts.join(' • '),
                    style: const TextStyle(
                      color: VaultColors.textTertiary,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            if (cloudChoiceAvailable)
              Semantics(
                container: true,
                identifier: 'files_file_cloud_analysis_${file.id}',
                button: true,
                child: IconButton(
                  key: ValueKey('files_file_cloud_analysis_${file.id}'),
                  tooltip: file.cloudAnalysisAllowed
                      ? 'Turn off future OpenAI analysis'
                      : 'Allow OpenAI analysis for this file',
                  onPressed: sending || _pendingLocalDelete != null ||
                          _fileDeletesInFlight.contains(file.id) ||
                          _fileAnalysisChoicesInFlight.contains(file.id)
                      ? null : () => _setSavedFileCloudAnalysisChoice(file),
                  icon: Icon(file.cloudAnalysisAllowed
                      ? Icons.auto_awesome : Icons.auto_awesome_outlined),
                  color: VaultColors.accent,
                ),
              ),
            Semantics(
              container: true,
              identifier: 'files_file_rename_${file.id}',
              button: true,
              child: IconButton(
                key: ValueKey('files_file_rename_${file.id}'),
                tooltip: 'Rename',
                onPressed: (file.v2Available && !kEnableZkFileV2Rename) ||
                        (kEnableZkFileV2Rename && !kEnableZkLegacyFileRename &&
                            zk_mvk_store.ZkActiveMvk.current() != null &&
                            !file.v2Available) ||
                        sending || _pendingLocalDelete != null ||
                        _fileDeletesInFlight.contains(file.id) ||
                        _fileRenamesInFlight.contains(file.id)
                    ? null : () => _openSavedFileRename(file),
                icon: const Icon(Icons.edit_outlined),
                color: VaultColors.accent,
              ),
            ),
            Semantics(
              container: true,
              identifier: 'files_file_delete_${file.id}',
              button: true,
              child: IconButton(
                key: ValueKey('files_file_delete_${file.id}'),
                tooltip: AppLocalizations.of(context).commonDelete,
                onPressed: sending || _pendingLocalDelete != null ||
                        _fileDeletesInFlight.contains(file.id) ||
                        _fileRenamesInFlight.contains(file.id)
                    ? null : () => _startFileDeleteConfirmation(file),
                icon: const Icon(Icons.delete_outline),
                color: Colors.redAccent,
              ),
            ),
            Semantics(
              container: true,
              identifier: 'files_file_ask_${file.id}',
              button: true,
              child: Tooltip(
                message:
                    context.read<AppState>().displayName?.trim().isNotEmpty ==
                            true
                        ? 'Ask ${context.read<AppState>().displayName!.trim()}'
                        : 'Ask Vault',
                child: IconButton(
                  key: ValueKey('files_file_ask_${file.id}'),
                  onPressed: () => _askBrainAboutFile(file),
                  icon: const Icon(Icons.smart_toy_outlined),
                  color: VaultColors.accent,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDashboardHome(bool isMobile) {
    final app = context.watch<AppState>();
    final used = app.storageUsedBytes;

    final limit = app.effectiveStorageLimitBytes;
    final progress = limit == 0 ? 0.0 : min(1.0, used / limit);

    final cards = [
      _OverviewCardData(
        title: 'Logins',
        value: app.loginCount.toString(),
        icon: Icons.lock_outline,
        iconColor: VaultColors.accent,
        bgColor: VaultColors.accent.withValues(alpha: 0.12),
      ),
      _OverviewCardData(
        title: 'Files',
        value: app.fileCount.toString(),
        icon: Icons.folder_open_outlined,
        iconColor: Colors.purpleAccent,
        bgColor: Colors.purple.withValues(alpha: 0.12),
      ),
    ];

    return SingleChildScrollView(
      padding: EdgeInsets.all(isMobile ? 12 : 20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1180),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                padding: EdgeInsets.all(isMobile ? 20 : 28),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [
                      VaultColors.surfaceElevated,
                      VaultColors.canvas,
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(28),
                  border: Border.all(color: Colors.white10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: VaultColors.accent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: const Text(
                        'Vault overview',
                        style: TextStyle(
                          color: VaultColors.accent,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      // 2026-07-21 (c2f917e regression fix): greet
                      // using the user's chosen display_name. The
                      // vault_name is the login and AI identity —
                      // it must NOT be the visible greeting label.
                      // Neutral fallback when displayName is absent.
                      () {
                        final name = app.displayName?.trim() ?? '';
                        if (name.isEmpty) return 'Welcome to your vault';
                        return 'Welcome, $name';
                      }(),
                      style: TextStyle(
                        fontSize: isMobile ? 28 : 40,
                        fontWeight: FontWeight.w800,
                        height: 1.02,
                        letterSpacing: -0.8,
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'Ask naturally, upload documents, and retrieve private information from one secure workspace.',
                      style: TextStyle(
                        color: VaultColors.textSecondary,
                        fontSize: 15,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 22),
                    Builder(builder: (_) {
                      if (app.isBillingLoading) {
                        return const _BillingLoadingCard(
                          label: 'Loading storage usage…',
                        );
                      }
                      if (app.isBillingError) {
                        return _BillingErrorCard(
                          onRetry: () => app.retryBilling(),
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(999),
                            child: LinearProgressIndicator(
                              value: progress,
                              minHeight: 10,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            '${formatBytes(used)} used of ${formatBytes(limit)}',
                            style: const TextStyle(
                              color: Color(0xFFA3A3A3),
                              fontSize: 13,
                            ),
                          ),
                        ],
                      );
                    }),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              const Padding(
                padding: EdgeInsets.only(left: 4, bottom: 10),
                child: Text(
                  'Your vault stats',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: cards.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: isMobile ? 1 : 2,
                  crossAxisSpacing: 16,
                  mainAxisSpacing: 16,
                  childAspectRatio: isMobile ? 3.0 : 2.8,
                ),
                itemBuilder: (_, i) => _OverviewCard(data: cards[i]),
              ),
              const SizedBox(height: 22),
              const Padding(
                padding: EdgeInsets.only(left: 4, bottom: 10),
                child: Text(
                  'Quick actions',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => setState(
                        () => selectedSection = _DashboardSection.logins),
                    icon: const Icon(Icons.lock_outline, size: 18),
                    label: Text(
                      AppLocalizations.of(context).chatQuickSavedLogins,
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _sendQuickPrompt('What files do I have?'),
                    icon: const Icon(Icons.folder_open_outlined, size: 18),
                    label: Text(
                      AppLocalizations.of(context).chatQuickMyFiles,
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _sendQuickPrompt('Show my passport'),
                    icon: const Icon(Icons.badge_outlined, size: 18),
                    label: Text(
                      AppLocalizations.of(context).chatQuickMyPassport,
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () =>
                        _sendQuickPrompt('Describe your capabilities'),
                    icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                    label: Text(
                      AppLocalizations.of(context).chatQuickWhatCanYouDo,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSidebar() {
    final app = context.watch<AppState>();

    Widget tile(
      _DashboardSection section,
      IconData icon,
      String label, {
      bool compact = false,
      double verticalPadding = 14,
    }) {
      final selected = selectedSection == section;
      final horizontalPad = compact ? 10.0 : 14.0;
      final iconSize = compact ? 18.0 : 20.0;
      final labelFont = compact ? 13.5 : 14.0;
      final radius = compact ? 12.0 : 16.0;
      final marginBottom = compact ? 4.0 : 8.0;

      return Semantics(
        container: true,
        identifier: 'sidebar_section_${section.name}',
        button: true,
        selected: selected,
        child: InkWell(
          key: ValueKey('sidebar_section_${section.name}'),
          onTap: () {
            setState(() => selectedSection = section);
            Navigator.of(context).maybePop();
          },
          borderRadius: BorderRadius.circular(radius),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            margin: EdgeInsets.only(bottom: marginBottom),
            padding: EdgeInsets.symmetric(
              horizontal: horizontalPad,
              vertical: verticalPadding,
            ),
            decoration: BoxDecoration(
              color: selected
                  ? VaultColors.accent.withValues(alpha: 0.14)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(
                color: selected
                    ? VaultColors.accent.withValues(alpha: 0.35)
                    : Colors.white10,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: iconSize,
                  color: selected
                      ? VaultColors.accent
                      : const Color(0xFF9CA3AF),
                ),
                SizedBox(width: compact ? 10 : 12),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      color: selected ? Colors.white : const Color(0xFFC7C7C7),
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      fontSize: labelFont,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final _vr = VaultResponsive.of(context);
    final _drawerHeaderFontSize = _vr.isMobile ? 18.0 : 22.0;
    final _drawerHeaderPadding = _vr.drawerHeaderPadding;
    final _drawerBodyPadding = _vr.drawerBodyPadding;
    final _drawerTileVpad = _vr.isMobile ? 6.0 : 8.0;
    return Drawer(
      backgroundColor: VaultColors.canvas,
      width: _vr.drawerWidth,
      child: SafeArea(
        bottom: true,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            _drawerBodyPadding,
            _drawerBodyPadding,
            _drawerBodyPadding,
            _drawerBodyPadding + math.max(0, _vr.bottomSafeInset),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                padding: EdgeInsets.all(_drawerHeaderPadding),
                decoration: BoxDecoration(
                  color: VaultColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(_vr.isMobile ? 14 : 18),
                  border: Border.all(color: Colors.white10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      // Drawer header (2026-07-21 c2f917e follow-up):
                      // display the user-facing display_name only.
                      // The internal vault_name is the login/AI
                      // identity — never a normal-UI label. Falls back
                      // to the neutral 'Vault' literal when the row
                      // has no display_name captured.
                      () {
                        final name = app.displayName?.trim() ?? '';
                        return name.isEmpty ? 'Vault' : name;
                      }(),
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: _drawerHeaderFontSize,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              SizedBox(height: _vr.isMobile ? 8 : 14),
              Expanded(
                child: ListView(
                  key: const Key('vault_drawer_menu_list'),
                  padding: EdgeInsets.only(
                    bottom: math.max(0, _vr.bottomSafeInset),
                  ),
                  children: [
                    tile(_DashboardSection.dashboard, Icons.dashboard_outlined,
                        AppLocalizations.of(context).sidebarDashboard,
                        compact: _vr.isMobile,
                        verticalPadding: _drawerTileVpad),
                    tile(_DashboardSection.chat, Icons.chat_bubble_outline,
                        AppLocalizations.of(context).sidebarChat,
                        compact: _vr.isMobile,
                        verticalPadding: _drawerTileVpad),
                    tile(_DashboardSection.files, Icons.folder_open_outlined,
                        AppLocalizations.of(context).sidebarFiles,
                        compact: _vr.isMobile,
                        verticalPadding: _drawerTileVpad),
                    tile(_DashboardSection.logins, Icons.lock_outline,
                        AppLocalizations.of(context).sidebarLogins,
                        compact: _vr.isMobile,
                        verticalPadding: _drawerTileVpad),
                    tile(
                        _DashboardSection.cryptoVault,
                        Icons.account_balance_wallet_outlined,
                        AppLocalizations.of(context).sidebarCryptoVault,
                        compact: _vr.isMobile,
                        verticalPadding: _drawerTileVpad),
                    tile(
                        _DashboardSection.concierge,
                        Icons.auto_awesome_outlined,
                        AppLocalizations.of(context).sidebarConcierge,
                        compact: _vr.isMobile,
                        verticalPadding: _drawerTileVpad),
                    tile(_DashboardSection.expiry, Icons.event_busy_outlined,
                        AppLocalizations.of(context).sidebarExpiry,
                        compact: _vr.isMobile,
                        verticalPadding: _drawerTileVpad),
                    tile(_DashboardSection.memory, Icons.auto_stories_outlined,
                        AppLocalizations.of(context).sidebarMemory,
                        compact: _vr.isMobile,
                        verticalPadding: _drawerTileVpad),
                    tile(_DashboardSection.inheritance, Icons.diversity_3,
                        AppLocalizations.of(context).sidebarInheritance,
                        compact: _vr.isMobile,
                        verticalPadding: _drawerTileVpad),
                    tile(_DashboardSection.settings, Icons.settings_outlined,
                        AppLocalizations.of(context).sidebarSettings,
                        compact: _vr.isMobile,
                        verticalPadding: _drawerTileVpad),
                    SizedBox(
                      key: const Key('vault_drawer_menu_tail_sentinel'),
                      height: 8,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody(bool isMobile) {
    switch (selectedSection) {
      case _DashboardSection.dashboard:
        return _buildDashboardHome(isMobile);
      case _DashboardSection.chat:
        return _buildChatView(isMobile);
      case _DashboardSection.files:
        return _buildFilesSection(isMobile);

      case _DashboardSection.logins:
        // 2026-07-21 c2f917e follow-up: LoginsPage vaultLabel is a
        // user-visible header string ("Your Vault" / display_name).
        // Never surface the internal vault_name here.
        final vaultDisplayName =
            context.read<AppState>().displayName?.trim().isNotEmpty == true
                ? context.read<AppState>().displayName!.trim()
                : 'Vault';
        final privateZk = _privateZkSavedItemSession(context.read<AppState>());

        if (!hasLoadedSecureItems &&
            !loadingLogins &&
            secureItemsError == null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _loadVaultLogins();
          });
        }

        return LoginsPage(
          isLoading: loadingLogins,
          hasLoaded: hasLoadedSecureItems,
          error: secureItemsError,
          logins: vaultLogins,
          vaultLabel: vaultDisplayName,
          onRefresh: _loadVaultLogins,
          privateLegacyEditEnabled:
              !privateZk || kEnableKeylessLegacySavedItemEdit,
          privateLegacyDeleteEnabled:
              !privateZk || kEnableKeylessLegacySavedItemDelete,
          onAskVault: (service) async {
            await _sendQuickPrompt('Show my $service login');
          },
          onViewItem: (item) {
            _openSecureItemView(item.service, item.itemType, itemId: item.itemId);
          },
          onEditItem: (item) {
            _openSecureItemEditDialog(item.service, item.itemType, itemId: item.itemId);
          },
          onDeleteItem: (item) {
            _startSecureItemDeleteConfirmation(item.service, item.itemType, itemId: item.itemId);
          },
        );

      case _DashboardSection.cryptoVault:
        return _buildCryptoVaultSection(isMobile);

      case _DashboardSection.concierge:
        return _buildConciergeSection(isMobile);

      case _DashboardSection.expiry:
        return _buildExpirySection(isMobile);

      case _DashboardSection.memory:
        return _buildMemorySection(isMobile);

      case _DashboardSection.inheritance:
        return _buildInheritanceSection(isMobile);

      case _DashboardSection.settings:
        return _buildSettingsSection(isMobile);
    }
  }

  Widget _buildCryptoVaultSection(bool isMobile) {
    final app = context.watch<AppState>();

    final billingLoaded = app.isBillingLoaded;
    final billingErrored = app.isBillingError;
    final billingLoading = app.isBillingLoading;

    if (_cryptoBillingBannerLastState != app.billingLoadState) {
      _cryptoBillingBannerLastState = app.billingLoadState;
      _cryptoBillingBannerDismissed = false;
    }

    final isKnownNotUpgraded = billingLoaded &&
        !(app.billingBlockCount > 0 && app.billingPurchasedBytes > 0);

    Widget content;
    if (isKnownNotUpgraded) {
      content = SingleChildScrollView(
        padding: EdgeInsets.all(isMobile ? 12 : 20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  AppLocalizations.of(context).sidebarCryptoVault,
                  key: const Key('crypto_vault_page_heading'),
                  style: TextStyle(
                    fontSize: vrHeadline(context),
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 24),
                const CryptoVaultLockedCard(
                  key: Key('crypto_vault_page_card'),
                ),
              ],
            ),
          ),
        ),
      );
    } else {
      content = _buildCryptoVaultEngineContent(app, isMobile);
    }

    final showBanner =
        (billingLoading || billingErrored) && !_cryptoBillingBannerDismissed;

    if (showBanner) {
      return Stack(
        key: const Key('crypto_vault_page'),
        children: [
          Positioned.fill(child: content),
          Positioned(
            top: 8,
            left: 8,
            right: 8,
            child: Align(
              alignment: Alignment.topRight,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: _CryptoVaultBillingStatusBanner(
                  errored: billingErrored,
                  onRetry: () {
                    setState(() {
                      _cryptoBillingBannerDismissed = false;
                    });
                    app.retryBilling();
                  },
                  onDismiss: () {
                    setState(() {
                      _cryptoBillingBannerDismissed = true;
                    });
                  },
                ),
              ),
            ),
          ),
        ],
      );
    }

    return KeyedSubtree(
      key: const Key('crypto_vault_page'),
      child: content,
    );
  }

  Widget _buildCryptoVaultEngineContent(AppState app, bool isMobile) {
    final authToken = app.sessionToken;
    final walletV2 = _walletV2ClientFor(app);
    // Stage exact, owner-verified V2 copies while the older wallet screens
    // remain available. Active V2 receive/send only starts after cutover.
    final walletV2Migration = kEnableWalletV2UiMigration
        ? walletV2 ?? _walletV2ClientFor(app, migrationOnly: true)
        : null;
    final hasVaultKey = app.vaultId != null &&
        app.vaultName != null &&
        _VaultCrypto.hasKeyFor(
          vaultId: app.vaultId!,
          vaultName: app.vaultName!,
        );

    if (kCryptoWalletEngineEnabled) {
      final cryptocurrency = Builder(
        builder: (engineCtx) => CryptoWalletEnginePage(
          key: const Key('crypto_wallet_engine_page_root'),
          onSendChatPrompt: (prompt) {
            // Cryptocurrency is a pushed Assets route. Close that exact route
            // before switching the underlying dashboard to the chat response.
            if (!mounted) return;
            final route = ModalRoute.of(engineCtx);
            if (route?.settings.name == kAssetsCryptocurrencyRouteName &&
                route?.isCurrent == true) {
              Navigator.of(engineCtx).pop();
            }
            setState(() => selectedSection = _DashboardSection.chat);
            _sendQuickPrompt(prompt);
          },
          authToken: authToken,
          apiClient: _assetsApiClient,
          encryptForVault: kPrivateOnlyUnlockEnabled
              ? null : (plaintext) => _VaultCrypto.encrypt(plaintext),
          isVaultKeyAvailable: () =>
              !kPrivateOnlyUnlockEnabled && hasVaultKey,
          decryptForVault: kPrivateOnlyUnlockEnabled
              ? null : (ciphertext) => _VaultCrypto.decrypt(ciphertext),
          verifyPin: (pin) async {
            return verifyCurrentVaultPinForWallet(app, pin);
          },
          walletV2: walletV2,
          walletAccessChanges: app,
          walletV2SendEnabled: kEnableWalletV2UiSend,
          upgradeLegacyWallets: walletV2Migration != null
              ? () async {
                  final source =
                      await createLocalLegacyPasswordSourceForActiveVault(
                    app,
                    promptPin: () => _promptForActionPin(
                      engineCtx, 'Upgrade existing wallets'),
                  );
                  try {
                    final result = await WalletV2OwnerUpgrade(
                      export: source.export,
                      legacyCodec: source.codec,
                      wallet: walletV2Migration,
                      proofProvider: source.proof,
                      accessIsCurrent: source.stillCurrent,
                    ).run(prepareOnly: true);
                    return result.prepared;
                  } finally {
                    source.close();
                  }
                }
              : null,
          walletUpgradeAccessIsCurrent: walletV2Migration?.accessIsCurrent,
          finishLegacyWallets: kEnableWalletV2UiRetirement && walletV2 != null
              ? () async {
                  final source =
                      await createLocalLegacyPasswordSourceForActiveVault(
                    app,
                    promptPin: () => _promptForActionPin(
                      engineCtx, 'Finish wallet upgrade'),
                  );
                  try {
                    final result = await WalletV2OwnerUpgrade(
                      export: source.export,
                      legacyCodec: source.codec,
                      wallet: walletV2,
                      proofProvider: source.proof,
                      accessIsCurrent: source.stillCurrent,
                    ).run();
                    return result.migrated;
                  } finally {
                    source.close();
                  }
                }
              : null,
          // 2026-07-13 fix: was calling the legacy
          // /crypto/wallet/{asset}/receive endpoint which queries
          // service='ETH'. The mainnet ETH wallet is persisted with
          // service='ETH:ethereum_mainnet' (see backend
          // _service_key_for_network), so the legacy call returned
          // no_account even when the wallet existed and had a live
          // balance — the exact "No Ethereum wallet exists yet" bug
          // the user hit on Send. Balance and Receive already use
          // the network-scoped endpoint, so switching Send to the
          // same endpoint aligns all three paths on one source of
          // truth. For ERC20 tokens (USDT_ERC20/USDC_ERC20) the
          // asset is still 'ETH' because the parent Ethereum wallet
          // signs and pays gas for the ERC20 transfer — the token
          // itself is not a separate wallet.
          loadFromAddress: (network) async {
            try {
              final body = await VaultAIClient(baseUrl: backendBaseUrl)
                  .getCryptoWalletReceiveNetwork(
                network: network,
                asset: 'ETH',
                authToken: authToken ?? '',
              );
              final status = (body['wallet_engine'] ?? '').toString();
              if (status != 'receive_ready') return null;
              final addr = body['publicAddress'];
              if (addr is String && addr.isNotEmpty) return addr;
              return null;
            } catch (_) {
              return null;
            }
          },
          moneroWalletAdapter: RealMoneroWalletAdapter(),
          moneroScannerAdapter: const NullMoneroScannerAdapter(),
        ),
      );
      final sessionContext = VaultCryptoRegistry.current;
      final assetVaultId = app.vaultId;
      final assetDeviceId = apiClientDeviceId();
      bool keyAvailable() => !kPrivateOnlyUnlockEnabled &&
          mounted && sessionContext != null &&
          app.authed && app.unlocked &&
          app.sessionToken == authToken &&
          app.vaultId == assetVaultId &&
          apiClientDeviceId() == assetDeviceId &&
          identical(VaultCryptoRegistry.current, sessionContext) &&
          app.vaultId != null && app.vaultName != null &&
          _VaultCrypto.hasKeyFor(
            vaultId: app.vaultId!, vaultName: app.vaultName!,
          );
      bool walletAccessAvailable() =>
          keyAvailable() || (walletV2?.accessIsCurrent() ?? false);
      final registeredAssetClient = VaultAIClient(
        baseUrl: backendBaseUrl,
        walletResponseIsCurrent: walletAccessAvailable,
      );
      return AssetsPage(
        key: ValueKey('assets-${sessionContext?.generation}'),
        cryptocurrency: cryptocurrency,
        accessChanges: app,
        registeredAssetApiClient: registeredAssetClient,
        authToken: authToken,
        apiClient: _assetsApiClient,
        encryptForVault: kPrivateOnlyUnlockEnabled ? null : (plaintext) async {
          if (!keyAvailable()) throw StateError('Vault access changed.');
          final ciphertext = await _VaultCrypto.encrypt(plaintext);
          if (!keyAvailable()) throw StateError('Vault access changed.');
          return ciphertext;
        },
        isVaultKeyAvailable: keyAvailable,
        decryptForVault: kPrivateOnlyUnlockEnabled ? null : (ciphertext) async {
          if (!keyAvailable()) throw StateError('Vault access changed.');
          final plaintext = await _VaultCrypto.decrypt(ciphertext);
          if (!keyAvailable()) throw StateError('Vault access changed.');
          return plaintext;
        },
        verifyPin: (pin) async =>
            walletAccessAvailable() &&
            await verifyCurrentVaultPinForWallet(app, pin),
        walletV2: walletV2,
        walletV2SendEnabled: kEnableWalletV2UiSend,
        loadFromAddress: (network) async {
          if (!walletAccessAvailable()) return null;
          try {
            final body = await registeredAssetClient.getCryptoWalletReceiveNetwork(
              network: network, asset: 'ETH', authToken: authToken ?? '',
            );
            if (!walletAccessAvailable() ||
                body['wallet_engine'] != 'receive_ready') {
              return null;
            }
            final address = body['publicAddress'];
            return address is String && address.isNotEmpty ? address : null;
          } catch (_) {
            return null;
          }
        },
      );
    }

    return SingleChildScrollView(
      key: const Key('crypto_vault_engine_disabled_page'),
      padding: EdgeInsets.all(isMobile ? 12 : 20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Svaultai Assets',
                key: const Key('crypto_vault_engine_disabled_heading'),
                style: TextStyle(
                  fontSize: vrHeadline(context),
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'Wallet engine is disabled in this build.',
                key: Key('crypto_vault_engine_disabled_body'),
                style: TextStyle(color: Colors.black54, fontSize: 14),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildConciergeSection(bool isMobile) {
    final app = context.watch<AppState>();
    final token = app.sessionToken;
    final vaultName = app.vaultName;
    if (!app.unlocked || token == null || vaultName == null || vaultName.isEmpty) {
      _clearConciergeExposureBindings();
      return Center(
        child: Padding(
          padding:
              EdgeInsets.all(MediaQuery.of(context).size.width < 600 ? 16 : 24),
          child: Text(
            AppLocalizations.of(context).unlockToSeeConcierge,
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return ConciergePage(
      exposureBindings: _exposureBindingsFor(app),
      client: VaultAIClient(baseUrl: backendBaseUrl),
      authToken: token,
      vaultName: vaultName,
      isMobile: isMobile,
      onAskVaultAI: (prompt) async {
        setState(() => selectedSection = _DashboardSection.chat);
        await _sendQuickPrompt(prompt);
      },
      onOpenSecurityCenter: () =>
          Navigator.pushNamed(context, '/security-center'),
      onOpenExpiry: () => setState(
        () => selectedSection = _DashboardSection.expiry,
      ),
      onOpenInheritance: () => setState(
        () => selectedSection = _DashboardSection.inheritance,
      ),
    );
  }

  Widget _buildExpirySection(bool isMobile) {
    final app = context.watch<AppState>();
    final token = app.sessionToken;
    final vaultName = app.vaultName;
    if (token == null || vaultName == null || vaultName.isEmpty) {
      return Center(
        child: Padding(
          padding:
              EdgeInsets.all(MediaQuery.of(context).size.width < 600 ? 16 : 24),
          child: Text(
            AppLocalizations.of(context).unlockToSeeExpiry,
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return ExpiryPage(
      client: VaultAIClient(baseUrl: backendBaseUrl),
      authToken: token,
      vaultName: vaultName,
      isMobile: isMobile,
      onAskVaultAI: (prompt) async {
        setState(() => selectedSection = _DashboardSection.chat);
        await _sendQuickPrompt(prompt);
      },
    );
  }

  Future<void> _preparePrivateMemoryTitles() async {
    if (!kEnableMemoryTitleFenceActivation) return;
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultId = app.vaultId;
    final mvk = zk_mvk_store.ZkActiveMvk.current();
    if (token == null ||
        vaultId == null ||
        mvk == null ||
        app.vaultHandle?.isNotEmpty != true ||
        zk_mvk_store.ZkActiveMvk.currentVaultId() != vaultId) {
      _showSnack('Unlock your private vault before protecting Memory.');
      return;
    }
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: VaultColors.surfaceElevated,
        title: const Text('Protect Memory titles?'),
        content: const Text('SVaultAI will check every Memory record and '
            'protect new titles in this vault. No memories are deleted. '
            'Older app versions may need updating before they can add or '
            'edit Memory. A vault with older Memory records cannot switch '
            'until those records can be upgraded.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(dialogCtx, true),
              child: const Text('Protect titles')),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    final epoch = app._sessionEpoch;
    bool current() =>
        mounted &&
        app.unlocked &&
        app._sessionForeground &&
        !app.sessionVerificationBlocked &&
        app._isCurrentSession(token, epoch) &&
        app.vaultId == vaultId &&
        identical(zk_mvk_store.ZkActiveMvk.current(), mvk) &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId;
    if (!current()) return;
    try {
      await _activatePrivateMemoryTitlesForVault(
        app: app,
        token: token,
        vaultId: vaultId,
        mvk: mvk,
        current: current,
        proofPrompt: 'Verify private Memory title protection',
      );
      if (current()) _showSnack('Memory titles are protected.');
    } on _MemoryTitleActionCancelled {
      return;
    } on MemoryPrivateTitleFenceNotReadyException {
      if (mounted) {
        _showSnack('Older memories must be upgraded before protecting titles.');
      }
    } on MemoryInventoryIncompleteException {
      if (mounted) _showSnack('Memory changed. Refresh and try again.');
    } catch (e) {
      if (app.handleApiException(e)) return;
      if (mounted) _showSnack('Memory title protection is unavailable.');
    }
  }

  Widget _buildMemorySection(bool isMobile) {
    final app = context.watch<AppState>();
    final token = app.sessionToken;
    final vaultName = app.vaultName;
    if (token == null || vaultName == null || vaultName.isEmpty) {
      return Center(
        child: Padding(
          padding:
              EdgeInsets.all(MediaQuery.of(context).size.width < 600 ? 16 : 24),
          child: Text(
            AppLocalizations.of(context).unlockToSeeMemory,
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    final memoryMvk = zk_mvk_store.ZkActiveMvk.current();
    final memoryGeneration = st.SessionTermination.instance.generation;
    return MemoryPage(
      key: ValueKey(
        'memory-page-$vaultName-$_memoryRefreshGeneration',
      ),
      client: VaultAIClient(baseUrl: backendBaseUrl),
      authToken: token,
      vaultName: vaultName,
      isMobile: isMobile,
      pinProvider: _VaultCrypto.currentPinOrThrow,
      prepareOlderMemories: kEnableLegacyMemoryV2OnDemandAccess
          ? () => _prepareOlderMemoriesOnDemand(
                app: app,
                promptContext: context,
              )
          : null,
      preparePrivateTitles: kEnableMemoryTitleFenceActivation
          ? _preparePrivateMemoryTitles
          : null,
      editPreparedLegacyMemory: kEnableLegacyMemoryV2ActiveMutation
          ? (current, updated) => _mutatePreparedLegacyMemory(
                app: app,
                promptContext: context,
                current: current,
                updated: updated,
              )
          : null,
      deletePreparedLegacyMemory: kEnableLegacyMemoryV2ActiveMutation
          ? (current) => _mutatePreparedLegacyMemory(
                app: app,
                promptContext: context,
                current: current,
              )
          : null,
      onOpenMemory: (row, prompt) {
        if (!mounted ||
            app.sessionToken != token ||
            !app.unlocked ||
            memoryMvk == null ||
            !identical(zk_mvk_store.ZkActiveMvk.current(), memoryMvk) ||
            st.SessionTermination.instance.generation != memoryGeneration ||
            st.SessionTermination.instance.isTerminated) {
          return;
        }
        // The selected row is already decrypted on this device. Its stable
        // identity, not localized prompt text or a duplicate title, controls
        // recall. No memory plaintext is sent to the server/AI.
        _appendLocalVaultReply(prompt, memoryLocalReply(row));
      },
      onAskVaultAI: (prompt) async {
        setState(() => selectedSection = _DashboardSection.chat);
        await _sendQuickPrompt(prompt);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (_, constraints) {
        final isMobile = constraints.maxWidth < 980;

        return Scaffold(
          key: _scaffoldKey,
          drawer: _buildSidebar(),
          appBar: TopNavBar(
            isMobile: isMobile,
            showMenuButton: true,
            onMenuTap: () => _scaffoldKey.currentState?.openDrawer(),
            onCreateTap: _showCreateMenu,
          ),
          body: _buildBody(isMobile),
        );
      },
    );
  }
}

class _DeleteVaultSettingsTile extends StatelessWidget {
  const _DeleteVaultSettingsTile();

  Future<void> _handleTap(BuildContext context) async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    if (token == null || token.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppLocalizations.of(context).deleteVaultSignInRequired,
          ),
        ),
      );
      return;
    }
    final client = VaultAIClient(baseUrl: backendBaseUrl);
    final deleted = await showDeleteVaultDialog(
      context,
      client: client,
      authToken: token,
      zkProofForPin: (pin) async {
        final handle = app.vaultHandle;
        if (handle == null || handle.isEmpty || app.sessionToken != token) {
          throw StateError('Vault verification is unavailable.');
        }
        final proof = await ZkAuthService(_zkHttpPost).verifyPinProof(
          vaultHandle: handle,
          pin: pin,
          sessionToken: token,
        );
        if (app.sessionToken != token) {
          throw StateError('Vault session changed during verification.');
        }
        return proof.token;
      },
      onDeleted: () {},
    );

    if (deleted) {
      await app.handleVaultDeleted();
    }
  }

  @override
  Widget build(BuildContext context) {
    const dangerColor = Color(0xFFE0605C);
    return InkWell(
      key: const Key('settings_delete_vault_tile'),
      onTap: () => _handleTap(context),
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: dangerColor.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: dangerColor.withValues(alpha: 0.30),
          ),
        ),
        child: Row(
          children: const [
            Icon(Icons.delete_forever_outlined, color: dangerColor),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Delete vault',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: dangerColor,
                    ),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'Permanently delete your Svaultai vault. This '
                    'cannot be undone. Trusted device + PIN + exact '
                    'phrase required.',
                    style: TextStyle(
                      color: VaultColors.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, color: dangerColor),
          ],
        ),
      ),
    );
  }
}

// Exposed to widget tests via @visibleForTesting so the a11y +
// viewport-overflow suite in test/language_card_viewport_2026_07_17_test.dart
// can mount the card in isolation. Not part of the app's public API
// beyond that annotation.
@visibleForTesting
class LanguageCard extends StatefulWidget {
  const LanguageCard({super.key});

  @override
  State<LanguageCard> createState() => _LanguageCardState();
}

class _LanguageCardState extends State<LanguageCard> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  bool _expanded = false;
  bool _appliedInitialExpansion = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  // If the user's currently-selected locale is not in the Popular
  // shortlist, auto-expand the "All languages" section on the
  // first build so the selection is always visible without the
  // user having to discover the toggle. Fires once per mount;
  // subsequent user interactions with the toggle are respected.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_appliedInitialExpansion) return;
    _appliedInitialExpansion = true;
    final current = context.read<AppState>().appLocale;
    if (current != null && !_isPopular(current.languageCode)) {
      _expanded = true;
    }
  }

  bool _isPopular(String code) {
    for (final l in kPopularLanguages) {
      if (l.code == code) return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final app = context.watch<AppState>();
    final current = app.appLocale;
    final systemLocale = WidgetsBinding.instance.platformDispatcher.locale;
    final systemMatch = findLanguageByCode(systemLocale.languageCode);
    final systemResolvedLabel =
        systemMatch?.nativeName ?? systemLocale.languageCode.toUpperCase();

    final visibleLangs = kSupportedLanguages
        .where((info) => info.matchesQuery(_query))
        .toList(growable: false);

    LanguageInfo? currentInfo;
    if (current != null) {
      currentInfo = findLanguageByCode(current.languageCode);
    }

    return Container(
      key: const Key('settings_language_card'),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: VaultColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.language, size: 18, color: VaultColors.textSecondary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l.settingsLanguage,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            l.settingsLanguageHint,
            style: const TextStyle(
              color: VaultColors.textSecondary,
              fontSize: 13,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 14),

          InkWell(
            key: const Key('settings_language_auto'),
            onTap: () => app.setAppLocale(null),
            borderRadius: BorderRadius.circular(12),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: current == null
                    ? VaultColors.accent.withValues(alpha: 0.18)
                    : VaultColors.surfaceElevated,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: current == null
                      ? VaultColors.accent.withValues(alpha: 0.45)
                      : Colors.white12,
                ),
              ),
              child: Row(
                children: [
                  const Icon(Icons.autorenew,
                      size: 16, color: VaultColors.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l.settingsLanguageAuto,
                          style: TextStyle(
                            color: current == null
                                ? Colors.white
                                : const Color(0xFFC7C7C7),
                            fontWeight: current == null
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          l.settingsLanguageAutoResolvedTo(systemResolvedLabel),
                          style: const TextStyle(
                            color: VaultColors.textTertiary,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (current == null)
                    const Icon(Icons.check, size: 16, color: VaultColors.accent),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: VaultColors.canvas,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.white12),
            ),
            child: Row(
              children: [
                const Icon(Icons.search, size: 16, color: VaultColors.textTertiary),
                const SizedBox(width: 6),
                Expanded(
                  child: TextField(
                    key: const Key('settings_language_search'),
                    controller: _searchCtrl,
                    onChanged: (v) => setState(() => _query = v),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                    ),
                    decoration: InputDecoration(
                      isCollapsed: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 10),
                      hintText: l.settingsLanguageSearchHint,
                      hintStyle: const TextStyle(
                          color: VaultColors.textTertiary, fontSize: 12),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                  ),
                ),
                if (_query.isNotEmpty)
                  IconButton(
                    key: const Key('settings_language_search_clear'),
                    icon: const Icon(Icons.close,
                        size: 14, color: VaultColors.textTertiary),
                    onPressed: () {
                      _searchCtrl.clear();
                      setState(() => _query = '');
                    },
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // 2026-07-17 UX redesign — replace the wall of chips with a
          // sectioned selectable list (iOS/Android Settings pattern).
          // Non-search state: a small Popular list + a "Show all
          // languages" toggle. Search state: a flat filtered list
          // with no section headers, matching the ChatGPT / Notion
          // search-clears-the-navigation UX.
          if (_query.trim().isNotEmpty) ...[
            if (visibleLangs.isEmpty)
              Padding(
                key: const Key('settings_language_no_matches'),
                padding: const EdgeInsets.symmetric(vertical: 18),
                child: Center(
                  child: Text(
                    l.settingsLanguageNoMatches(_query.trim()),
                    style: const TextStyle(
                      color: VaultColors.textTertiary,
                      fontSize: 13,
                    ),
                  ),
                ),
              )
            else
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final info in visibleLangs)
                    _LanguageListRow(
                      info: info,
                      selected:
                          current != null && current.languageCode == info.code,
                      onTap: () => app.setAppLocale(Locale(info.code)),
                    ),
                ],
              ),
          ] else ...[
            _LanguageSectionHeader(label: l.settingsLanguagePopular),
            const SizedBox(height: 4),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final info in kPopularLanguages)
                  _LanguageListRow(
                    info: info,
                    selected:
                        current != null && current.languageCode == info.code,
                    onTap: () => app.setAppLocale(Locale(info.code)),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            InkWell(
              key: const Key('settings_language_show_all'),
              onTap: () => setState(() => _expanded = !_expanded),
              borderRadius: BorderRadius.circular(10),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                constraints: const BoxConstraints(minHeight: 44),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.02),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white12),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _expanded
                            ? l.settingsLanguageShowFewer
                            : l.settingsLanguageShowAll(
                                kSupportedLanguages.length -
                                    kPopularLanguages.length),
                        style: const TextStyle(
                          color: Color(0xFFC7C7C7),
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    AnimatedRotation(
                      duration: const Duration(milliseconds: 180),
                      turns: _expanded ? 0.5 : 0.0,
                      child: const Icon(
                        Icons.keyboard_arrow_down,
                        size: 20,
                        color: Color(0xFFC7C7C7),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            ClipRect(
              child: AnimatedSize(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeInOut,
                alignment: Alignment.topCenter,
                child: _expanded
                    ? Column(
                        key: const Key('settings_language_all_expanded'),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const SizedBox(height: 10),
                          _LanguageSectionHeader(
                              label: l.settingsLanguageAllLanguages),
                          const SizedBox(height: 4),
                          for (final info in kSupportedLanguages)
                            if (!_isPopular(info.code))
                              _LanguageListRow(
                                info: info,
                                selected: current != null &&
                                    current.languageCode == info.code,
                                onTap: () =>
                                    app.setAppLocale(Locale(info.code)),
                              ),
                        ],
                      )
                    : const SizedBox(width: double.infinity),
              ),
            ),
          ],

          if (currentInfo != null && !currentInfo.fullyLocalised) ...[
            const SizedBox(height: 12),
            Container(
              key: const Key('settings_language_partial_notice'),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFE0A83E).withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: const Color(0xFFE0A83E).withValues(alpha: 0.28),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.info_outline,
                      size: 14, color: Color(0xFFE0A83E)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l.settingsLanguagePartialNotice(currentInfo.englishName),
                      style: const TextStyle(
                        color: Color(0xFFE0A83E),
                        fontSize: 12,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// Small uppercase caption used above the Popular / All-Languages
// groups on the Language card. Matches the iOS/Android Settings
// language-picker treatment (dim, wide-tracked, uppercase).
class _LanguageSectionHeader extends StatelessWidget {
  final String label;
  const _LanguageSectionHeader({required this.label});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 2, left: 4),
      child: Text(
        label,
        style: const TextStyle(
          color: VaultColors.textTertiary,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.7,
        ),
      ),
    );
  }
}

// Full-width selectable language row. Replaces the previous chip
// treatment so the list scales to arbitrarily many languages
// without stretching the Settings page and keeps the 48-pt tap
// target iOS accessibility guidelines call for.
class _LanguageListRow extends StatelessWidget {
  final LanguageInfo info;
  final bool selected;
  final VoidCallback onTap;

  const _LanguageListRow({
    required this.info,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final showEnglish = info.englishName != info.nativeName;
    return Semantics(
      button: true,
      selected: selected,
      label: showEnglish
          ? '${info.nativeName}, ${info.englishName}'
          : info.nativeName,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            key: Key('settings_language_row_${info.code}'),
            onTap: onTap,
            borderRadius: BorderRadius.circular(10),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: selected
                    ? VaultColors.accent.withValues(alpha: 0.16)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: selected
                      ? VaultColors.accent.withValues(alpha: 0.45)
                      : Colors.white10,
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          info.nativeName,
                          style: TextStyle(
                            color: selected
                                ? Colors.white
                                : const Color(0xFFEAEAEA),
                            fontSize: 14,
                            fontWeight:
                                selected ? FontWeight.w700 : FontWeight.w500,
                            height: 1.2,
                          ),
                        ),
                        if (showEnglish) ...[
                          const SizedBox(height: 2),
                          Text(
                            info.englishName,
                            style: const TextStyle(
                              color: VaultColors.textTertiary,
                              fontSize: 11,
                              height: 1.2,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (selected)
                    const Padding(
                      padding: EdgeInsets.only(left: 10),
                      child: Icon(
                        Icons.check,
                        size: 18,
                        color: VaultColors.accent,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _OverviewCard extends StatelessWidget {
  final _OverviewCardData data;

  const _OverviewCard({required this.data});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: VaultColors.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Colors.white10),
      ),
      child: Row(
        children: [
          Container(
            width: 62,
            height: 62,
            decoration: BoxDecoration(
              color: data.bgColor,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Icon(
              data.icon,
              color: data.iconColor,
              size: 30,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  data.title,
                  style: const TextStyle(
                    color: Color(0xFFA3A3A3),
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  data.value,
                  style: TextStyle(
                    fontSize: vrMetric(context),
                    fontWeight: FontWeight.w800,
                    height: 1,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _VaultSwitcher extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final vaults = app.availableVaults;
    final current = app.vaultName;
    if (vaults.length <= 1 || current == null) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: VaultColors.surfaceElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white10),
      ),
      child: Row(
        children: [
          const Icon(Icons.swap_horiz, size: 18, color: VaultColors.textSecondary),
          const SizedBox(width: 8),
          Text(
            AppLocalizations.of(context).dashboardActiveVault,
            style: const TextStyle(color: VaultColors.textSecondary, fontSize: 13),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: DropdownButton<String>(
              value: current,
              isExpanded: true,
              underline: const SizedBox.shrink(),
              dropdownColor: VaultColors.surfaceElevated,
              items: vaults.map((v) {
                final name = (v['vault_name'] ?? '').toString();
                final inheritedFrom = v['inherited_from_label']?.toString();
                final label = inheritedFrom == null
                    ? name
                    : '$name  (inherited from $inheritedFrom)';
                return DropdownMenuItem<String>(
                  value: name,
                  child: Text(label, overflow: TextOverflow.ellipsis),
                );
              }).toList(),
              onChanged: (newName) {
                if (newName == null || newName == current) return;
                app.requestSwitchVault(newName, context);
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Origin snapshot for a cached crypto key: the exact (pin_salt,
/// kdf_iterations) pair the current [SecretKey] was derived from.
///
/// LEGACY — kept for back-compat with pre-2026-07-22 call sites.
/// New code MUST use [VaultCryptoContext] via [VaultCryptoRegistry].
class _KeyOrigin {
  final String saltBase64;
  final int iterations;
  const _KeyOrigin({required this.saltBase64, required this.iterations});
}

/// Immutable snapshot of the vault's crypto state at a specific
/// generation. Every derive/rotation/refresh atomically REPLACES the
/// whole object via [VaultCryptoRegistry.install]. Never mutate any
/// field, never construct one without going through the registry.
///
/// The 2026-07-22 production incident (see f8210d6 deployment
/// aftermath): the pre-fix code stored the key in one map
/// (`_keyCache`) and its (salt, iter) origin in another
/// (`_keyOrigin`), updated by different code paths at different
/// times. The three ZK login/signup paths wrote MVK into `_keyCache`
/// without touching `_keyOrigin` at all. On the /chat send path,
/// `_send()` read the origin first (returning null for the ZK
/// slot), then read the key (returning the MVK), producing a
/// ciphertext-encrypted-with-MVK that was declared as PBKDF2 salt.
/// Server matched the metadata, derived PBKDF2 K, tried to decrypt
/// MVK-ciphertext → 400 "Invalid PIN or corrupted data" → client
/// signed the user out and later showed "Incorrect PIN". Root cause
/// was that the key and its metadata were NEVER an atomic unit.
///
/// This class is that atomic unit. There is exactly one live
/// [VaultCryptoRegistry._current] per session; every writer replaces
/// the whole object under a monotonically-increasing generation
/// guard so a stale async completion cannot clobber newer state.
///
/// **/chat contract**: every send path MUST snapshot the whole
/// context ONCE with `VaultCryptoRegistry.current`, then use the
/// same snapshot for both `context.key` (encryption) and
/// `context.saltBase64` / `context.iterations` (declared metadata).
/// No await may sit between the snapshot capture and constructing
/// the request unless the same immutable snapshot is retained.
@immutable
class VaultCryptoContext {
  final String vaultId;
  final String vaultName;
  final SecretKey key;
  final String pin;
  final String saltBase64;
  final int iterations;
  final int generation;
  final String source;

  const VaultCryptoContext({
    required this.vaultId,
    required this.vaultName,
    required this.key,
    required this.pin,
    required this.saltBase64,
    required this.iterations,
    required this.generation,
    required this.source,
  });
}

/// Salt is public metadata; a digest of a PIN-derived key is not safe to log
/// because it lets an attacker check offline guesses for a short PIN.
String cryptoFingerprintForSaltBase64(String saltBase64) {
  try {
    final raw = base64Decode(saltBase64);
    return _fp12(raw);
  } catch (_) {
    return 'unavailable';
  }
}

String _fp12(Uint8List bytes) {
  final digest = sha256.convert(bytes);
  final hex = digest.toString();
  return hex.length >= 12 ? hex.substring(0, 12) : hex;
}

/// Registry of the vault's authoritative [VaultCryptoContext].
///
/// Every writer (unlock, verifyPin, ZK login, ZK signup, session
/// restore, rotation, 409-refresh, etc.) MUST:
///
///   1. Reserve an operation id via [nextOperationId] BEFORE any
///      async work.
///   2. Perform its async derivation.
///   3. Construct a [VaultCryptoContext] with
///      `generation: nextGeneration()`.
///   4. Call [install]. The install is refused if the operation id
///      was superseded by a later reservation, and it is refused if
///      the constructed generation is not strictly greater than the
///      currently-installed generation. Both guards must pass — the
///      operation id catches "started earlier but finishing later",
///      the generation catches "wrote directly without reserving."
///
/// The registry has NO getters that expose the key or PIN by pointer
/// — the only way to obtain them is via a full context snapshot,
/// which guarantees the caller can never end up with a key from one
/// generation and metadata from another.
class VaultCryptoRegistry {
  static VaultCryptoContext? _current;
  static int _generationSeq = 0;
  static int _operationSeq = 0;

  static VaultCryptoContext? get current => _current;

  /// Reserve an operation id for an in-flight derivation. The id is
  /// checked at [install] time; a later reservation invalidates the
  /// earlier one so a stale async completion cannot overwrite newer
  /// state.
  static int nextOperationId() {
    return ++_operationSeq;
  }

  /// Return the current sequence peak. install() will refuse a
  /// write whose operationId is not equal to this peak (i.e. some
  /// later reservation has taken over).
  static int currentOperationPeak() => _operationSeq;

  /// Allocate the next generation number for a new context. Called
  /// AFTER the async derivation completes, right before install.
  static int nextGeneration() {
    return ++_generationSeq;
  }

  /// Install a new context atomically. Returns true on success, false
  /// when refused (stale operation id, non-monotonic generation, or
  /// mismatched vault). NEVER partially updates state on refusal.
  static bool install({
    required int operationId,
    required VaultCryptoContext context,
  }) {
    if (kPrivateOnlyUnlockEnabled &&
        zk_mvk_store.ZkActiveMvk.current() != null &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == context.vaultId) {
      return false;
    }
    if (operationId != _operationSeq) {
      vlog('crypto.context.install.stale', {
        'reason': 'operation_id_superseded',
        'op_id': operationId,
        'peak': _operationSeq,
        'source': context.source,
      });
      return false;
    }
    final current = _current;
    if (current != null && context.generation <= current.generation) {
      vlog('crypto.context.install.stale', {
        'reason': 'generation_not_greater',
        'ctx_gen': context.generation,
        'current_gen': current.generation,
        'source': context.source,
      });
      return false;
    }
    _current = context;
    vlog('crypto.context.installed', {
      'vault_id': context.vaultId,
      'generation': context.generation,
      'prev_generation': current?.generation,
      'op_id': operationId,
      'source': context.source,
      'iterations': context.iterations,
      'salt_fp12': cryptoFingerprintForSaltBase64(context.saltBase64),
    });
    return true;
  }

  /// Clear the context — session end / vault switch / explicit
  /// invalidation. Also resets the generation counter for the next
  /// unlock cycle so the numbers stay small in logs.
  static void clear({String? reason}) {
    final prev = _current;
    _current = null;
    _generationSeq = 0;
    _operationSeq = 0;
    if (prev != null) {
      vlog('crypto.context.cleared', {
        'reason': reason ?? 'unspecified',
        'prev_generation': prev.generation,
        'prev_vault_id': prev.vaultId,
      });
    }
  }

  /// For diagnostics only.
  static Map<String, Object?> debugSnapshot() {
    final c = _current;
    return {
      'has_current': c != null,
      'vault_id': c?.vaultId,
      'vault_name': c?.vaultName,
      'generation': c?.generation,
      'iterations': c?.iterations,
      'operation_peak': _operationSeq,
      'source': c?.source,
    };
  }
}

/// PBKDF2-derive a key AND install the atomic context in one guarded
/// operation. Used by every unlock/rotate/refresh path.
///
/// - Reserves an operation id BEFORE the derive.
/// - Runs PBKDF2 (the expensive step).
/// - Constructs a [VaultCryptoContext] with a fresh generation.
/// - Installs via [VaultCryptoRegistry.install]. If the install is
///   refused (a later reservation superseded us), the returned
///   context is null and the caller MUST NOT proceed as if the key
///   were live.
///
/// Also mirrors the derived key into the legacy `_VaultCrypto`
/// caches so any code path that still reads `_keyCache` / `_pinCache`
/// / `_keyOrigin` sees a consistent view. New code should read from
/// [VaultCryptoRegistry.current] exclusively.
Future<VaultCryptoContext?> deriveAndInstallCryptoContext({
  required String vaultId,
  required String vaultName,
  required String pin,
  required String pinSaltBase64,
  required int iterations,
  required String source,
  bool Function()? canInstall,
}) async {
  if (kPrivateOnlyUnlockEnabled &&
      zk_mvk_store.ZkActiveMvk.current() != null &&
      zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId) {
    throw StateError('PIN-derived encryption is unavailable in private mode.');
  }
  final opId = VaultCryptoRegistry.nextOperationId();

  final secretKey = await _deriveVaultPbkdf2Key(
    pin: pin,
    pinSaltBase64: pinSaltBase64,
    iterations: iterations,
  );

  // A completed derive from a former session must not overwrite the current
  // context or unlock a vault after sign-out, navigation, or a new login.
  if (canInstall != null && !canInstall()) return null;
  if (kPrivateOnlyUnlockEnabled &&
      zk_mvk_store.ZkActiveMvk.current() != null &&
      zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId) {
    return null;
  }

  final gen = VaultCryptoRegistry.nextGeneration();
  final context = VaultCryptoContext(
    vaultId: vaultId,
    vaultName: vaultName,
    key: secretKey,
    pin: pin,
    saltBase64: pinSaltBase64,
    iterations: iterations,
    generation: gen,
    source: source,
  );

  final ok = VaultCryptoRegistry.install(
    operationId: opId,
    context: context,
  );
  if (!ok) {
    // Superseded — do NOT mirror into legacy caches (would clobber a
    // newer install's mirror below).
    return null;
  }

  // Legacy mirror — keep the old caches in lock-step with the
  // registry so no read path is left dangling. Deliberately after
  // the install success check so a stale derive never overwrites
  // the newer install's mirror.
  final k = _VaultCrypto._ck(vaultId, vaultName);
  _VaultCrypto._keyCache[k] = secretKey;
  _VaultCrypto._pinCache[k] = pin;
  _VaultCrypto._keyOrigin[k] = _KeyOrigin(
    saltBase64: pinSaltBase64,
    iterations: iterations,
  );
  _VaultCrypto._activeVaultId = vaultId;
  _VaultCrypto._activeVaultName = vaultName;

  return context;
}

/// Install only the keys returned by successful OPAQUE authentication.
/// A PIN is deliberately not accepted or retained by this transition.
enum ZkPrivateUnlockOrigin { login, signup, unlock, pinGate, inheritance }

@visibleForTesting
Map<String, Object?> zkPrivateUnlockCredentialStateForTesting() => {
  'pin_cache_entries': _VaultCrypto._pinCache.length,
  'legacy_key_entries': _VaultCrypto._keyCache.length,
  'has_pbkdf2_context': VaultCryptoRegistry.current != null,
};

void installZkPrivateOnlyUnlockKeys({
  required AppState app,
  required ZkPrivateUnlockOrigin origin,
  required String sessionToken,
  required String vaultId,
  required String vaultName,
  required String vaultHandle,
  required SecretKey mvk,
  required SecretKey skVault,
}) {
  if (!kPrivateOnlyUnlockEnabled) {
    throw StateError('Private-only unlock is disabled.');
  }
  if (!kZkPrivateOnlyClientReady) {
    throw StateError('Private-only vault features are incomplete.');
  }
  if (vaultId.isEmpty || vaultName.isEmpty || vaultHandle.isEmpty ||
      !app.authed || app.sessionToken != sessionToken ||
      app.vaultId != vaultId || app.vaultName != vaultName ||
      app.vaultHandle != vaultHandle) {
    throw StateError('Vault session changed during private unlock.');
  }
  PrivateZkPinTransportSession.bind(sessionToken);
  VaultCryptoRegistry.clear(reason: 'zk_private_only_unlock');
  _VaultCrypto.clearAllCachedCredentials();
  zk_mvk_store.ZkActiveMvk.clear();
  zk_sk_store.ZkActiveSkVault.clear();
  _VaultCrypto.setActiveVault(vaultId: vaultId, vaultName: vaultName);
  zk_mvk_store.ZkActiveMvk.set(
    mvk: mvk, vaultId: vaultId, vaultHandle: vaultHandle,
  );
  zk_sk_store.ZkActiveSkVault.set(skVault: skVault, vaultId: vaultId);
  vlog('crypto.private_unlock', {'origin': origin.name});
}

Future<SecretKey> _deriveVaultPbkdf2Key({
  required String pin,
  required String pinSaltBase64,
  required int iterations,
}) async {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    final keyBytes = await OpaqueClient.pbkdf2HmacSha256(
      password: pin,
      saltBase64: pinSaltBase64,
      iterations: iterations,
    );
    if (keyBytes.length != 32) {
      vlog('crypto.pbkdf2.native_bad_length', {'length': keyBytes.length});
      throw StateError('Native PBKDF2 returned an invalid key length.');
    }
    return SecretKey(keyBytes);
  }

  final algorithm = Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: iterations,
    bits: 256,
  );
  return algorithm.deriveKey(
    secretKey: SecretKey(utf8.encode(pin)),
    nonce: base64Decode(pinSaltBase64),
  );
}

/// Encrypt [plaintext] using [context.key] atomically. No implicit
/// registry lookups. The caller passes the context snapshot they
/// intend to declare in the request body, and this function uses
/// EXACTLY that key. This is what enforces the "key and metadata
/// come from the same context" contract at the crypto boundary.
Future<String> encryptWithContext({
  required String plaintext,
  required VaultCryptoContext context,
}) async {
  final algorithm = AesGcm.with256bits();
  final nonce = algorithm.newNonce();
  final secretBox = await algorithm.encrypt(
    utf8.encode(plaintext),
    secretKey: context.key,
    nonce: nonce,
  );
  final combined = <int>[
    ...nonce,
    ...secretBox.cipherText,
    ...secretBox.mac.bytes,
  ];
  return base64.encode(combined);
}

class _VaultCrypto {
  static final Map<String, SecretKey> _keyCache = {};
  static final Map<String, String> _pinCache = {};
  static final Map<String, _KeyOrigin> _keyOrigin = {};

  static String? _activeVaultId;
  static String? _activeVaultName;

  static String _ck(String vaultId, String vaultName) => '$vaultId|$vaultName';

  /// Return the (salt, iterations) that the currently-cached key for
  /// (vaultId, vaultName) was derived from, or ``null`` if no key is
  /// cached for that slot. Used by `AppState.resyncCryptoKeyIfDrifted`
  /// to decide whether the cache is authoritative or needs a fresh
  /// PBKDF2 pass against the server's current DB state.
  static _KeyOrigin? originFor({
    required String vaultId,
    required String vaultName,
  }) {
    return _keyOrigin[_ck(vaultId, vaultName)];
  }

  static void setActiveVault({
    required String vaultId,
    required String vaultName,
  }) {
    _activeVaultId = vaultId;
    _activeVaultName = vaultName;
    vlog('crypto.setActiveVault', {
      'vault_id': vaultId,
      'vaultName': vaultName,
      'hasKeyForThisSlot': _keyCache.containsKey(_ck(vaultId, vaultName)),
      'keyCacheSize': _keyCache.length,
    });
  }

  static bool hasKeyFor({
    required String vaultId,
    required String vaultName,
  }) {
    return _keyCache.containsKey(_ck(vaultId, vaultName));
  }

  static Future<void> deriveAndCacheKey({
    required String pin,
    required String vaultId,
    required String vaultName,
    required String pinSaltBase64,
    required int iterations,
  }) async {
    if (kPrivateOnlyUnlockEnabled &&
        zk_mvk_store.ZkActiveMvk.current() != null &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId) {
      throw StateError('PIN-derived encryption is unavailable in private mode.');
    }
    final algorithm = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: 256,
    );

    final secretKey = await algorithm.deriveKey(
      secretKey: SecretKey(utf8.encode(pin)),
      nonce: base64Decode(pinSaltBase64),
    );

    final k = _ck(vaultId, vaultName);
    _keyCache[k] = secretKey;
    _pinCache[k] = pin;
    _keyOrigin[k] = _KeyOrigin(
      saltBase64: pinSaltBase64,
      iterations: iterations,
    );
    _activeVaultId = vaultId;
    _activeVaultName = vaultName;
    vlog('crypto.deriveAndCacheKey.stored', {
      'vault_id': vaultId,
      'vaultName': vaultName,
      'iterations': iterations,
      'saltLen': pinSaltBase64.length,
      'keyCacheSize': _keyCache.length,
    });
  }

  static SecretKey _requireActiveKey() {
    final id = _activeVaultId;
    final v = _activeVaultName;
    if (id == null || v == null) {
      throw const InvalidVaultUnlockException();
    }
    if (kPrivateOnlyUnlockEnabled &&
        zk_mvk_store.ZkActiveMvk.current() != null &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == id) {
      throw const InvalidVaultUnlockException();
    }
    final key = _keyCache[_ck(id, v)];
    if (key == null) {
      throw const InvalidVaultUnlockException();
    }
    return key;
  }

  static Future<String> encrypt(String plaintext) async {
    final key = _requireActiveKey();
    final algorithm = AesGcm.with256bits();
    final nonce = algorithm.newNonce();
    final secretBox = await algorithm.encrypt(
      utf8.encode(plaintext),
      secretKey: key,
      nonce: nonce,
    );

    final combined = <int>[
      ...nonce,
      ...secretBox.cipherText,
      ...secretBox.mac.bytes
    ];
    return base64.encode(combined);
  }

  static Future<String> decrypt(String encryptedB64) async {
    final key = _requireActiveKey();

    final combined = base64.decode(encryptedB64);
    if (combined.length < 28) {
      throw Exception('Invalid encrypted payload');
    }

    final nonce = combined.sublist(0, 12);
    final ciphertext = combined.sublist(12, combined.length - 16);
    final mac = combined.sublist(combined.length - 16);

    final algorithm = AesGcm.with256bits();
    final secretBox = SecretBox(ciphertext, nonce: nonce, mac: Mac(mac));
    final plaintext = await algorithm.decrypt(secretBox, secretKey: key);
    return utf8.decode(plaintext);
  }

  static Future<String> currentPinOrThrow() async {
    final id = _activeVaultId;
    final v = _activeVaultName;
    if (id == null || v == null) {
      throw const InvalidVaultUnlockException();
    }
    if (kPrivateOnlyUnlockEnabled &&
        zk_mvk_store.ZkActiveMvk.current() != null &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == id) {
      throw const InvalidVaultUnlockException();
    }
    final pin = _pinCache[_ck(id, v)];
    if (pin == null) {
      throw const InvalidVaultUnlockException();
    }
    return pin;
  }

  static String? cachedPinFor({
    required String vaultId,
    required String vaultName,
  }) {
    if (vaultId.isEmpty || vaultName.isEmpty) return null;
    if (kPrivateOnlyUnlockEnabled &&
        zk_mvk_store.ZkActiveMvk.current() != null &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == vaultId) {
      return null;
    }
    return _pinCache[_ck(vaultId, vaultName)];
  }

  static Future<List<int>> currentKeyBytesOrThrow() async {
    return _requireActiveKey().extractBytes();
  }

  static void clearCache(String vaultId) {
    final prefix = '$vaultId|';
    final before = _keyCache.length;
    _keyCache.removeWhere((k, _) => k.startsWith(prefix));
    _pinCache.removeWhere((k, _) => k.startsWith(prefix));
    _keyOrigin.removeWhere((k, _) => k.startsWith(prefix));
    final wasActive = _activeVaultId == vaultId;
    if (wasActive) {
      _activeVaultId = null;
      _activeVaultName = null;
    }
    // 2026-07-22: keep the authoritative VaultCryptoContext in
    // lock-step with the legacy cache. If the leaving vault was
    // the active one, clear the registry too.
    if (VaultCryptoRegistry.current?.vaultId == vaultId) {
      VaultCryptoRegistry.clear(reason: 'clearCache');
    }
    vlog('crypto.clearCache', {
      'vault_id': vaultId,
      'removed': before - _keyCache.length,
      'remaining': _keyCache.length,
      'clearedActive': wasActive,
    });
  }

  static void clearAllCachedCredentials() {
    _keyCache.clear();
    _pinCache.clear();
    _keyOrigin.clear();
    _activeVaultId = null;
    _activeVaultName = null;
  }

  static Map<String, Object?> debugSnapshot() {
    return {
      'activeVaultId': _activeVaultId,
      'activeVaultName': _activeVaultName,
      'keyCacheSize': _keyCache.length,
      'pinCacheSize': _pinCache.length,
      'activeHasKey': _activeVaultId != null &&
          _activeVaultName != null &&
          _keyCache.containsKey(_ck(_activeVaultId!, _activeVaultName!)),
    };
  }
}

class _CryptoVaultBillingStatusBanner extends StatelessWidget {
  final bool errored;
  final VoidCallback onRetry;
  final VoidCallback? onDismiss;
  const _CryptoVaultBillingStatusBanner({
    super.key,
    required this.errored,
    required this.onRetry,
    this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final label = errored
        ? 'Subscription status is temporarily unavailable.'
        : 'Checking subscription status…';
    return Material(
      color: Colors.transparent,
      child: Container(
        key: const Key('crypto_vault_billing_status_banner'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: VaultColors.surfaceElevated.withOpacity(0.96),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0x33FFFFFF)),
          boxShadow: const [
            BoxShadow(
              color: Color(0x40000000),
              blurRadius: 8,
              offset: Offset(0, 2),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              errored ? Icons.cloud_off_outlined : Icons.hourglass_top_outlined,
              key: Key(errored
                  ? 'crypto_vault_billing_banner_error_icon'
                  : 'crypto_vault_billing_banner_loading_icon'),
              color: const Color(0xFFEFB66B),
              size: 16,
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                key: const Key('crypto_vault_billing_banner_message'),
                style: const TextStyle(
                  color: Color(0xFFDDDDDD),
                  fontSize: 12,
                ),
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              ),
            ),
            if (errored) ...[
              const SizedBox(width: 8),
              TextButton(
                key: const Key('crypto_vault_access_error_retry_button'),
                onPressed: onRetry,
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFFE6E6E6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                child: const Text('Retry'),
              ),
            ],
            if (onDismiss != null) ...[
              const SizedBox(width: 4),
              IconButton(
                key: const Key('crypto_vault_billing_banner_dismiss_button'),
                tooltip: 'Dismiss',
                onPressed: onDismiss,
                iconSize: 14,
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints.tightFor(
                  width: 22,
                  height: 22,
                ),
                icon: const Icon(
                  Icons.close_rounded,
                  color: VaultColors.textSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
