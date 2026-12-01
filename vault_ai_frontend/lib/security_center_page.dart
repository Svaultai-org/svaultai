import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'ui/tokens.dart';
import 'package:provider/provider.dart';

import 'api_client.dart';
import 'l10n/app_localizations.dart';
import 'services/app_release_controller.dart' as release;
import 'ui/responsive.dart';
import 'main.dart' show AppState, backendBaseUrl,
    kEnableWalletBackupV2Preparation, kEnableWalletBackupV2Read,
    createLocalLegacyPasswordSourceForActiveVault,
    prepareSensitiveWalletBackupsForOwner,
    promptForSensitiveWalletBackupPin,
    promptForSensitiveWalletBackupReadPin, walletBackupV2ReaderFor,
    promptForLocalSecurityCheckPin;
import 'services/zk_active_mvk.dart' as zk_mvk_store;
import 'services/zk_local_password_analysis.dart';
import 'services/wallet_backup_v2_preparation.dart';

// OPAQUE vaults analyze passwords locally. Older ciphertext is exported under
// a one-use proof and decrypted on the owner device.
bool useLocalZkPasswordAnalysis({
  required bool hasZkHandle,
  required bool hasMvk,
  bool signedPasswordAnalysisOffered = false,
}) =>
    hasZkHandle || hasMvk || signedPasswordAnalysisOffered;

class SecurityCenterPage extends StatefulWidget {
  const SecurityCenterPage({super.key});

  @override
  State<SecurityCenterPage> createState() => _SecurityCenterPageState();
}

class _SecurityCenterPageState extends State<SecurityCenterPage> {
  late final VaultAIClient _client;
  Timer? _refreshTimer;
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _summary;
  ZkLocalPasswordAnalysis? _localPasswordAnalysis;
  String? _localPasswordError;
  String? _localAnalysisToken;
  String? _localAnalysisVaultId;

  
  bool _analyzing = false;
  bool _preparingSensitiveBackups = false;
  bool _viewingSensitiveBackups = false;
  String? _sensitiveBackupStatus;

  Future<void> _viewSensitiveWalletBackups() async {
    if (!kEnableWalletBackupV2Read || _viewingSensitiveBackups) return;
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultId = app.vaultId;
    final reader = walletBackupV2ReaderFor(
      app,
      promptPin: () {
        if (!mounted || app.sessionToken != token || app.vaultId != vaultId) {
          throw StateError('Vault access changed');
        }
        return promptForSensitiveWalletBackupReadPin(context);
      },
    );
    if (reader == null) {
      setState(() => _sensitiveBackupStatus =
          'Unlock your vault to view prepared copies.');
      return;
    }
    setState(() {
      _viewingSensitiveBackups = true;
      _sensitiveBackupStatus = null;
    });
    try {
      final summaries = await reader.listBackups();
      if (!mounted || !reader.accessIsCurrent()) return;
      if (summaries.isEmpty) {
        setState(() => _sensitiveBackupStatus =
            'There are no prepared wallet secrets to view.');
        return;
      }
      final selected = await showDialog<WalletBackupV2Summary>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Prepared wallet secrets'),
          content: SizedBox(
            width: 420,
            height: 360,
            child: ListView.builder(
              itemCount: summaries.length,
              itemBuilder: (_, index) {
                final summary = summaries[index];
                return ListTile(
                  key: Key('security_wallet_backup_choice_$index'),
                  title: Text(_walletSecretTypeLabel(summary.secretType)),
                  subtitle: Text('Saved copy ${index + 1}'),
                  onTap: () => Navigator.of(dialogContext).pop(summary),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Close'),
            ),
          ],
        ),
      );
      if (selected == null || !mounted || !reader.accessIsCurrent()) return;
      final revealed = await reader.revealOne(selected.recordId);
      if (!mounted || !reader.accessIsCurrent()) return;
      await showDialog<void>(
        context: context,
        builder: (_) => _SensitiveWalletBackupRevealDialog(
          revealed: revealed,
          accessIsCurrent: reader.accessIsCurrent,
        ),
      );
    } catch (_) {
      if (mounted && app.sessionToken == token && app.vaultId == vaultId) {
        setState(() => _sensitiveBackupStatus =
            'Could not view that saved copy. Your records remain available.');
      }
    } finally {
      if (mounted) setState(() => _viewingSensitiveBackups = false);
    }
  }

  String _walletSecretTypeLabel(String type) => switch (type) {
    'seed_phrase' => 'Seed phrase',
    'private_key' => 'Private key',
    'recovery_phrase' => 'Recovery phrase',
    _ => 'Wallet secret',
  };

  Future<void> _prepareSensitiveWalletBackups() async {
    if (!kEnableWalletBackupV2Preparation || _preparingSensitiveBackups) return;
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultId = app.vaultId;
    setState(() {
      _preparingSensitiveBackups = true;
      _sensitiveBackupStatus = null;
    });
    try {
      final result = await prepareSensitiveWalletBackupsForOwner(
        app,
        promptPin: () {
          if (!mounted || app.sessionToken != token || app.vaultId != vaultId) {
            throw StateError('Vault access changed');
          }
          return promptForSensitiveWalletBackupPin(context);
        },
      );
      if (!mounted || app.sessionToken != token || app.vaultId != vaultId) {
        return;
      }
      setState(() => _sensitiveBackupStatus = result.deferredUnreadable > 0
          ? 'Verified ${result.verified} of ${result.inspected} older wallet backups. '
              '${result.deferredUnreadable} could not be read; their encrypted originals remain saved. '
              'Upgrade is incomplete.'
          : result.verified == 0
              ? 'No older saved wallet secrets need preparation.'
              : 'Checked ${result.verified} private cop${result.verified == 1 ? 'y' : 'ies'}. '
                  'Your original records remain saved.');
    } catch (_) {
      if (mounted && app.sessionToken == token && app.vaultId == vaultId) {
        setState(() => _sensitiveBackupStatus =
            'Preparation paused. Your saved records remain available.');
      }
    } finally {
      if (mounted) setState(() => _preparingSensitiveBackups = false);
    }
  }

  Widget _sensitiveWalletBackupSection() => _card(
    'SAVED WALLET SECRETS',
    Column(
      key: const Key('security_sensitive_wallet_backup_preparation'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (kEnableWalletBackupV2Preparation)
          const Text(
            'Prepare private copies of saved seed phrases, private keys, and '
            'recovery phrases. Each copy is checked on this device. Your '
            'original records stay saved; no funds move.',
            style: TextStyle(color: VaultColors.textSecondary, fontSize: 13),
          ),
        if (kEnableWalletBackupV2Read)
          const Text(
            'View one prepared copy after verifying your PIN. The secret '
            'is opened only on this device.',
            style: TextStyle(color: VaultColors.textSecondary, fontSize: 13),
          ),
        if (_sensitiveBackupStatus != null) ...[
          const SizedBox(height: 8),
          Text(_sensitiveBackupStatus!,
              key: const Key('security_sensitive_wallet_backup_status'),
              style: const TextStyle(color: VaultColors.textSecondary)),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (kEnableWalletBackupV2Preparation)
              OutlinedButton(
                key: const Key('security_prepare_sensitive_wallet_backups'),
                onPressed: _preparingSensitiveBackups
                    ? null : _prepareSensitiveWalletBackups,
                child: Text(_preparingSensitiveBackups
                    ? 'Preparing…' : 'Prepare saved wallet secrets'),
              ),
            if (kEnableWalletBackupV2Read)
              OutlinedButton(
                key: const Key('security_view_sensitive_wallet_backups'),
                onPressed: _viewingSensitiveBackups
                    ? null : _viewSensitiveWalletBackups,
                child: Text(_viewingSensitiveBackups
                    ? 'Opening…' : 'View prepared copies'),
              ),
          ],
        ),
      ],
    ),
  );

  bool get _useLocalZkAnalysis {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    return useLocalZkPasswordAnalysis(
      hasZkHandle: app.vaultHandle?.isNotEmpty == true,
      hasMvk: zk_mvk_store.ZkActiveMvk.current() != null,
      signedPasswordAnalysisOffered: token != null &&
          signedPasswordAnalysisOfferedForToken(token),
    );
  }

  @override
  void initState() {
    super.initState();
    _client = VaultAIClient(baseUrl: backendBaseUrl);
    _refresh();
    _refreshTimer = Timer.periodic(const Duration(seconds: 30), (_) => _refresh());
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultId = app.vaultId;
    if (token == null) return;
    try {
      final data = await _client.getSecurityCenterSummary(
        authToken: token,
      );
      if (!mounted || app.sessionToken != token || app.vaultId != vaultId) {
        return;
      }
      setState(() {
        _summary = data;
        _loading = false;
        _error = null;
        if (_localAnalysisToken != token || _localAnalysisVaultId != vaultId) {
          _localPasswordAnalysis = null;
          _localPasswordError = null;
        }
      });
    } catch (e) {
      if (!mounted || app.sessionToken != token || app.vaultId != vaultId) {
        return;
      }
      setState(() {
        _loading = false;
        _error = 'Could not load Security Center: $e';
      });
    }
  }

  
  Color _scoreColor(String band) {
    switch (band) {
      case 'strong':
        return VaultColors.severityOk;
      case 'moderate':
        return const Color(0xFFFFA726);
      default:
        return const Color(0xFFE57373);
    }
  }

  Color _priorityColor(String priority) {
    switch (priority) {
      case 'high':
        return const Color(0xFFE57373);
      case 'moderate':
        return const Color(0xFFFFA726);
      default:
        return VaultColors.severityOk;
    }
  }

  String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }
    return '$bytes B';
  }

  Widget _card(String title, Widget body, {Widget? trailing}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: VaultColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.2,
                    color: VaultColors.textSecondary,
                  ),
                ),
              ),
              if (trailing != null) trailing,
            ],
          ),
          const SizedBox(height: 10),
          body,
        ],
      ),
    );
  }

  
  Widget _scoreHeader(Map<String, dynamic> s) {
    final score = (s['score'] ?? 0) as int;
    final band = (s['score_band'] ?? 'weak') as String;
    final c = _scoreColor(band);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: VaultColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white10),
      ),
      child: Row(
        children: [
          Container(
            width: 96,
            height: 96,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: c, width: 4),
            ),
            child: Text(
              '$score',
              style: TextStyle(
                fontSize: vrMetric(context),
                fontWeight: FontWeight.w800,
                color: c,
              ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'SECURITY SCORE',
                  style: TextStyle(
                    fontSize: 12,
                    letterSpacing: 1.4,
                    color: VaultColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  band.toUpperCase(),
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: c,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Read-only overview of your vault health.',
                  style: TextStyle(fontSize: 12, color: Color(0xFF8C8C8C)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _devicesSection(Map<String, dynamic> s) {
    final d = (s['devices'] ?? const {}) as Map;
    final trusted = (d['trusted'] ?? 0) as int;
    final pending = (d['pending'] ?? 0) as int;
    final revoked = (d['revoked'] ?? 0) as int;
    final inactive = (d['inactive_trusted'] ?? 0) as int;
    final pendingSelf = (d['pending_self_approval'] ?? 0) as int;
    return _card(
      'DEVICES',
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 6,
            children: [
              _dot('$trusted trusted', VaultColors.severityOk),
              _dot('$pending pending', const Color(0xFFFFA726)),
              _dot('$revoked revoked', const Color(0xFFE57373)),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            inactive == 0
                ? 'No inactive trusted devices.'
                : '$inactive inactive trusted device${inactive == 1 ? '' : 's'} (>90 days).',
            style: const TextStyle(color: VaultColors.textSecondary, fontSize: 13),
          ),
          if (pendingSelf > 0) ...[
            const SizedBox(height: 4),
            Text(
              'Pending self-approval cooldown in progress.',
              style: TextStyle(color: _priorityColor('high'), fontSize: 13),
            ),
          ],
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton(
              onPressed: () => Navigator.pushNamed(context, '/devices'),
              child: Text(
                AppLocalizations.of(context).securityManageDevices,
              ),
            ),
          ),
        ],
      ),
    );
  }

  
  Future<bool> _confirmAnalyzeWarning() async {
    final localOnly = _useLocalZkAnalysis;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: VaultColors.surface,
        title: Text(
          AppLocalizations.of(context).securityAnalyzePasswordsTitle,
        ),
        content: Text(
          localOnly
              ? 'SVaultAI will check your saved login passwords on this '
                  'device. Passwords and the check results stay on this device.'
              : 'Svaultai will temporarily decrypt your saved logins on this '
                  'device to compute password health. Passwords are never '
                  'shown or stored on the server. Hashes are user-salted and '
                  'used only to detect reused passwords inside your own vault.',
          style: const TextStyle(height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(AppLocalizations.of(context).commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(AppLocalizations.of(context).commonContinue),
          ),
        ],
      ),
    );
    return ok == true;
  }

  
  Future<({String vaultName, String pin})?> _promptVaultAndPin() async {
    final vaultCtl = TextEditingController();
    final pinCtl = TextEditingController();
    final result = await showDialog<({String vaultName, String pin})>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: VaultColors.surface,
        title: Text(AppLocalizations.of(context).securityEnterVaultPin),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: vaultCtl,
              autofillHints: kIsWeb ? null : const <String>[],
              decoration: const InputDecoration(labelText: 'Vault name'),
              autofocus: true,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: pinCtl,
              autofillHints: kIsWeb ? null : const <String>[],
              decoration: const InputDecoration(labelText: 'PIN'),
              obscureText: true,
              keyboardType: TextInputType.number,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: Text(AppLocalizations.of(context).commonCancel),
          ),
          FilledButton(
            onPressed: () {
              final v = vaultCtl.text.trim();
              final p = pinCtl.text.trim();
              if (v.isEmpty || p.isEmpty) return;
              pinCtl.clear();
              Navigator.pop(ctx, (vaultName: v, pin: p));
            },
            child: Text(AppLocalizations.of(context).securityAnalyzeButton),
          ),
        ],
      ),
    );
    pinCtl.clear();
    return result;
  }

  
  Future<bool> _showAnalyzeResult(Map<String, dynamic> r) async {
    final analyzed = (r['analyzed_count'] ?? 0) as int;
    final weak = (r['weak'] ?? 0) as int;
    final reused = (r['reused'] ?? 0) as int;
    final failed = (r['failed_count'] ?? 0) as int;
    final hasMore = (r['has_more'] ?? false) as bool;

    final lines = <String>[
      'Analyzed $analyzed password${analyzed == 1 ? '' : 's'}.',
      'Found $weak weak and $reused reused.',
    ];
    if (failed > 0) {
      lines.add('$failed item${failed == 1 ? '' : 's'} could not be read.');
    }

    final cont = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: VaultColors.surface,
        title: const Text('Done'),
        content: Text(lines.join('\n'), style: const TextStyle(height: 1.4)),
        actions: [
          if (hasMore)
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(AppLocalizations.of(context).securityAnalyzeMore),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    return cont == true;
  }

  Future<void> _runAnalyzePasswords() async {
    if (_analyzing) return;
    if (_useLocalZkAnalysis) {
      await _runLocalZkAnalyzePasswords();
      return;
    }
    final messenger = ScaffoldMessenger.of(context);

    
    if (!await _confirmAnalyzeWarning()) return;

    
    int? cursor;
    setState(() => _analyzing = true);
    try {
      while (true) {
        final creds = await _promptVaultAndPin();
        if (creds == null) break;
        if (!mounted) return;
        final token = context.read<AppState>().sessionToken;
        if (token == null) {
          messenger.showSnackBar(
            SnackBar(
              content: Text(
                AppLocalizations.of(context).errorSessionExpired,
              ),
            ),
          );
          return;
        }
        Map<String, dynamic> result;
        try {
          result = await _client.analyzePasswords(
            authToken: token,
            vaultName: creds.vaultName,
            pin: creds.pin,
            cursor: cursor,
          );
        } catch (e) {
          if (!mounted) return;
          messenger.showSnackBar(
            SnackBar(content: Text('Analyze failed: $e')),
          );
          return;
        }
        if (!mounted) return;
        final wantsMore = await _showAnalyzeResult(result);
        if (!wantsMore) break;
        cursor = result['next_cursor'] as int?;
        if (cursor == null) break;
      }
    } finally {
      if (mounted) setState(() => _analyzing = false);
      
      await _refresh();
    }
  }

  Future<void> _runLocalZkAnalyzePasswords() async {
    if (!await _confirmAnalyzeWarning() || !mounted) return;
    final app = context.read<AppState>();
    final token = app.sessionToken;
    final vaultId = app.vaultId;
    final mvk = zk_mvk_store.ZkActiveMvk.current();
    if (token == null || vaultId == null || mvk == null) {
      setState(() {
        _localPasswordAnalysis = null;
        _localPasswordError = 'Unlock this vault to check its passwords.';
      });
      return;
    }
    bool stillCurrent() =>
        mounted &&
        app.authed && app.unlocked && !app.sessionVerificationBlocked &&
        app.sessionToken == token &&
        app.vaultId == vaultId &&
        identical(zk_mvk_store.ZkActiveMvk.current(), mvk);

    setState(() {
      _analyzing = true;
      _localPasswordAnalysis = null;
      _localPasswordError = null;
      _localAnalysisToken = token;
      _localAnalysisVaultId = vaultId;
    });
    try {
      final mixed = app.vaultHandle?.isNotEmpty == true;
      final result = !mixed
          ? await loadAndAnalyzeZkPasswords(
              fetchMetadata: () =>
                  _client.listZkItemMetadataRaw(authToken: token),
              fetchV2Items: () =>
                  _client.listZkVaultItemsOnly(authToken: token),
              stillCurrent: stillCurrent,
            )
          : await loadAndAnalyzeMixedZkPasswords(
              fetchMetadata: () =>
                  _client.listZkItemMetadataRaw(authToken: token),
              fetchV2Items: () =>
                  _client.listZkVaultItemsOnly(authToken: token),
              createLegacySource: () async {
                final source = await createLocalLegacyPasswordSourceForActiveVault(
                  app,
                  promptPin: () {
                    if (!mounted) throw StateError('Vault session changed');
                    return promptForLocalSecurityCheckPin(context);
                  },
                );
                if (!source.stillCurrent()) {
                  source.close();
                  throw StateError('Vault session changed');
                }
                return (
                  export: source.export,
                  codec: source.codec,
                  stillCurrent: source.stillCurrent,
                  close: source.close,
                );
              },
              stillCurrent: stillCurrent,
            );
      if (!stillCurrent()) return;
      setState(() {
        _localPasswordAnalysis = result;
        _localPasswordError = null;
        _localAnalysisToken = token;
        _localAnalysisVaultId = vaultId;
      });
    } on ZkPasswordAnalysisIncomplete {
      if (!stillCurrent()) return;
      setState(() {
        _localPasswordAnalysis = null;
        _localPasswordError =
            'Some saved items still need a private format update before '
            'this check can finish.';
      });
    } catch (_) {
      if (!stillCurrent()) return;
      setState(() {
        _localPasswordAnalysis = null;
        _localPasswordError = 'Could not complete the check. Try again.';
      });
    } finally {
      if (mounted) setState(() => _analyzing = false);
    }
  }

  Widget _localZkPasswordSection() {
    final app = context.read<AppState>();
    final sameVault = app.unlocked &&
        _localAnalysisToken == app.sessionToken &&
        _localAnalysisVaultId == app.vaultId;
    final result = sameVault ? _localPasswordAnalysis : null;
    final error = sameVault ? _localPasswordError : null;
    return _card(
      'PASSWORD HEALTH',
      Column(
        key: const Key('zk_local_password_analysis'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (error != null)
            Text(error,
                style: const TextStyle(color: Color(0xFFFFA726), fontSize: 13))
          else if (result == null)
            const Text(
              'Check your saved login passwords on this device.',
              style: TextStyle(color: VaultColors.textSecondary, fontSize: 13),
            )
          else ...[
            Text(
              '${result.strong} strong   ·   ${result.moderate} moderate   ·   '
              '${result.weak} weak',
              style: const TextStyle(color: VaultColors.textSecondary, fontSize: 13),
            ),
            const SizedBox(height: 6),
            Text(
              '${result.reusedGroups} reused group${result.reusedGroups == 1 ? '' : 's'}'
              '${result.skippedCount == 0 ? '' : '   ·   ${result.skippedCount} without a password'}',
              style: const TextStyle(color: VaultColors.textSecondary, fontSize: 13),
            ),
          ],
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton.icon(
              onPressed: _analyzing ? null : _runAnalyzePasswords,
              icon: _analyzing
                  ? const SizedBox(width: 14, height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.fact_check_outlined, size: 18),
              label: Text(_analyzing ? 'Analyzing...' : 'Analyze all passwords'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _passwordSection(Map<String, dynamic> s) {
    final p = (s['passwords'] ?? const {}) as Map;
    final weak = (p['weak'] ?? 0) as int;
    final moderate = (p['moderate'] ?? 0) as int;
    final strong = (p['strong'] ?? 0) as int;
    final reused = (p['reused'] ?? 0) as int;
    final generated = (p['generated_by_vaultai'] ?? 0) as int;
    final unanalyzed = (p['unanalyzed_count'] ?? 0) as int;
    final total = strong + moderate + weak;
    Widget bar() {
      if (total == 0) {
        return const Text(
          'No passwords analyzed yet.',
          style: TextStyle(color: VaultColors.textSecondary, fontSize: 13),
        );
      }
      return ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: SizedBox(
          height: 10,
          child: Row(
            children: [
              Expanded(
                flex: strong,
                child: Container(color: VaultColors.severityOk),
              ),
              Expanded(
                flex: moderate,
                child: Container(color: const Color(0xFFFFA726)),
              ),
              Expanded(
                flex: weak,
                child: Container(color: const Color(0xFFE57373)),
              ),
            ],
          ),
        ),
      );
    }

    return _card(
      'PASSWORD HEALTH',
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          bar(),
          const SizedBox(height: 10),
          Text(
            '$strong strong   ·   $moderate moderate   ·   $weak weak',
            style: const TextStyle(color: VaultColors.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: 6),
          Text(
            '$generated generated by Svaultai   ·   $reused reused group${reused == 1 ? '' : 's'}',
            style: const TextStyle(color: VaultColors.textSecondary, fontSize: 13),
          ),
          if (unanalyzed > 0) ...[
            const SizedBox(height: 6),
            Text(
              '$unanalyzed not yet analyzed (will score on save/view)',
              style: const TextStyle(color: Color(0xFF8C8C8C), fontSize: 12),
            ),
          ],
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton.icon(
              onPressed: _analyzing ? null : _runAnalyzePasswords,
              icon: _analyzing
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.fact_check_outlined, size: 18),
              label: Text(_analyzing
                  ? 'Analyzing...'
                  : 'Analyze all passwords'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _vaultSection(Map<String, dynamic> s) {
    final v = (s['vault'] ?? const {}) as Map;
    final items = (v['total_items'] ?? 0) as int;
    final files = (v['total_files'] ?? 0) as int;
    final raw = (v['tag_counts'] ?? const {}) as Map;
    final counts = raw.map<String, int>(
      (k, val) => MapEntry(k.toString(), (val ?? 0) as int),
    );
    final top = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final shown = top.take(5).toList();
    final maxCount = shown.isEmpty
        ? 1
        : shown.map((e) => e.value).reduce((a, b) => a > b ? a : b);
    return _card(
      'VAULT INTELLIGENCE',
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$items items   ·   $files files',
            style: const TextStyle(color: VaultColors.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: 10),
          if (shown.isEmpty)
            const Text(
              'No tagged items yet.',
              style: TextStyle(color: Color(0xFF8C8C8C), fontSize: 12),
            )
          else
            ...shown.map((e) {
              final ratio = (e.value / maxCount).clamp(0.0, 1.0);
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    SizedBox(
                      width: 90,
                      child: Text(
                        e.key,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: ratio,
                          minHeight: 6,
                          backgroundColor: Colors.white10,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 24,
                      child: Text(
                        '${e.value}',
                        textAlign: TextAlign.right,
                        style: const TextStyle(
                            fontSize: 12, color: VaultColors.textSecondary),
                      ),
                    ),
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _storageSection(Map<String, dynamic> s) {
    final st = (s['storage'] ?? const {}) as Map;
    final enc = (s['encryption'] ?? const {}) as Map;
    final used = (st['used_bytes'] ?? 0) as int;
    final limit = (st['limit_bytes'] ?? 0) as int;
    final pending = (st['pending_bytes'] ?? 0) as int;
    final kdfIter = (enc['kdf_iterations'] ?? 0) as int;
    final kdfStrength = (enc['kdf_strength'] ?? 'legacy') as String;
    final kdfBadgeColor = kdfStrength == 'modern'
        ? VaultColors.severityOk
        : const Color(0xFFFFA726);
    final chunked = (enc['chunked_upload_enabled'] ?? false) as bool;
    final semantic = (enc['semantic_search_enabled'] ?? false) as bool;
    final ratio = limit > 0 ? (used / limit).clamp(0.0, 1.0) : 0.0;
    return _card(
      'STORAGE & ENCRYPTION',
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: ratio,
                    minHeight: 8,
                    backgroundColor: Colors.white10,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Text(
                '${_formatBytes(used)} / ${_formatBytes(limit)}',
                style:
                    const TextStyle(color: VaultColors.textSecondary, fontSize: 12),
              ),
            ],
          ),
          if (pending > 0) ...[
            const SizedBox(height: 4),
            Text(
              '${_formatBytes(pending)} in-flight upload',
              style:
                  const TextStyle(color: Color(0xFF8C8C8C), fontSize: 12),
            ),
          ],
          const SizedBox(height: 12),
          _kvRow('Encryption', 'AES-256-GCM'),
          _kvRow(
            'Key derivation',
            'PBKDF2 ${kdfIter.toString()}',
            badge: kdfStrength,
            badgeColor: kdfBadgeColor,
          ),
          _kvRow('Chunked file protection', chunked ? 'Active' : 'Inactive'),
          // For ZK vaults, semantic search is *unavailable regardless
          // of the toggle* because the backend refuses to index
          // encrypted content into an embeddings vector store. The
          // client-finalized semantic flow is not yet shipped —
          // until it is, ZK users get filename search only. Reflect
          // this honestly instead of implying indexing succeeded.
          if (zk_mvk_store.ZkActiveMvk.current() != null)
            _kvRow(
              'Semantic search',
              'Unavailable (private vault)',
              badge: 'zk',
              badgeColor: const Color(0xFF3B82F6),
            )
          else
            _kvRow(
                'Semantic search', semantic ? 'Enabled' : 'Disabled'),
          if (zk_mvk_store.ZkActiveMvk.current() != null)
            Padding(
              key: const Key('zk_semantic_search_unavailable_note'),
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Semantic content search is unavailable for this '
                'private vault. Filename search still works.',
                style: const TextStyle(
                  color: Color(0xFF90CAF9),
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _inheritanceSection(Map<String, dynamic> s) {
    final inh = (s['inheritance'] ?? const {}) as Map;
    final configured = (inh['configured'] ?? false) as bool;
    final frozen = (inh['frozen'] ?? false) as bool;
    return _card(
      'RECOVERY & INHERITANCE',
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            configured
                ? 'Inheritance configured.'
                : 'Inheritance not configured.',
            style: TextStyle(
              color: configured
                  ? VaultColors.severityOk
                  : VaultColors.textSecondary,
              fontSize: 13,
            ),
          ),
          if (frozen) ...[
            const SizedBox(height: 4),
            const Text(
              'Vault is in a soft-freeze window.',
              style: TextStyle(color: Color(0xFFFFA726), fontSize: 13),
            ),
          ],
        ],
      ),
    );
  }

  Widget _recommendationsSection(Map<String, dynamic> s) {
    final recs = (s['recommendations'] as List?) ?? const [];
    if (recs.isEmpty) {
      return _card(
        'RECOMMENDATIONS',
        const Text(
          'No recommendations - you are looking solid.',
          style: TextStyle(color: VaultColors.textSecondary, fontSize: 13),
        ),
      );
    }
    return _card(
      'RECOMMENDATIONS',
      Column(
        children: recs.map<Widget>((r) {
          final m = Map<String, dynamic>.from(r as Map);
          final pri = (m['priority'] ?? 'low').toString();
          final msg = (m['message'] ?? '').toString();
          final route = m['route'] as String?;
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: _priorityColor(pri),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    msg,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                if (route != null) ...[
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: () => Navigator.pushNamed(context, route),
                    child: const Text('Open'),
                  ),
                ],
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _dot(String label, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(label, style: const TextStyle(fontSize: 13)),
      ],
    );
  }

  Widget _kvRow(String k, String v, {String? badge, Color? badgeColor}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          SizedBox(
            width: 160,
            child: Text(
              k,
              style:
                  const TextStyle(color: VaultColors.textSecondary, fontSize: 12),
            ),
          ),
          Expanded(child: Text(v, style: const TextStyle(fontSize: 13))),
          if (badge != null)
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: (badgeColor ?? Colors.white24).withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                badge,
                style: TextStyle(
                  fontSize: 11,
                  color: badgeColor ?? Colors.white70,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final localZkAnalysis = _useLocalZkAnalysis;
    final app = context.read<AppState>();
    final canUseSensitiveBackups =
        (kEnableWalletBackupV2Preparation || kEnableWalletBackupV2Read) &&
        app.vaultHandle?.isNotEmpty == true &&
        zk_mvk_store.ZkActiveMvk.currentVaultId() == app.vaultId;
    return Scaffold(
      backgroundColor: VaultColors.canvas,
      appBar: AppBar(
        backgroundColor: VaultColors.canvas,
        title: Text(AppLocalizations.of(context).securityCenterTitle),
        actions: [
          IconButton(
            tooltip: AppLocalizations.of(context).commonRefresh,
            icon: const Icon(Icons.refresh),
            onPressed: _refresh,
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                      ? Text(
                          _error!,
                          style: const TextStyle(color: Color(0xFFE57373)),
                        )
                      : RefreshIndicator(
                          onRefresh: _refresh,
                          child: ListView(
                            children: [
                              if (localZkAnalysis)
                                _card(
                                  'SECURITY OVERVIEW',
                                  const Text(
                                    'Password checks run on this device. '
                                    'Other vault status appears below.',
                                    style: TextStyle(
                                      color: VaultColors.textSecondary,
                                      fontSize: 13,
                                    ),
                                  ),
                                )
                              else
                                _scoreHeader(_summary!),
                              _devicesSection(_summary!),
                              if (localZkAnalysis)
                                _localZkPasswordSection()
                              else
                                _passwordSection(_summary!),
                              _vaultSection(_summary!),
                              _storageSection(_summary!),
                              if (canUseSensitiveBackups)
                                _sensitiveWalletBackupSection(),
                              _inheritanceSection(_summary!),
                              if (!localZkAnalysis)
                                _recommendationsSection(_summary!),
                              _buildDiagnosticsSection(),
                            ],
                          ),
                        ),
            ),
          ),
        ),
      ),
    );
  }

  // 2026-07-14 (Round 11 — release wiring): the running-release
  // diagnostic. Support uses this to confirm which bundle a user's
  // browser is actually running when a stale-cache complaint comes
  // in.
  Widget _buildDiagnosticsSection() {
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Row(
        children: [
          const Icon(Icons.info_outline, size: 16,
              color: VaultColors.textTertiary),
          const SizedBox(width: 8),
          Text(
            release.kAppReleaseDisplayLabel,
            key: const Key('vaultai_running_release_label'),
            style: const TextStyle(
              color: VaultColors.textTertiary,
              fontSize: 12,
              fontFamily: 'monospace',
            ),
          ),
        ],
      ),
    );
  }
}

class _SensitiveWalletBackupRevealDialog extends StatefulWidget {
  final WalletBackupV2RevealedSecret revealed;
  final bool Function() accessIsCurrent;

  const _SensitiveWalletBackupRevealDialog({
    required this.revealed,
    required this.accessIsCurrent,
  });

  @override
  State<_SensitiveWalletBackupRevealDialog> createState() =>
      _SensitiveWalletBackupRevealDialogState();
}

class _SensitiveWalletBackupRevealDialogState
    extends State<_SensitiveWalletBackupRevealDialog> {
  Timer? _accessTimer;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _accessTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (mounted && !_closing && !widget.accessIsCurrent()) {
        _closing = true;
        Navigator.of(context).pop();
      }
    });
  }

  @override
  void dispose() {
    _accessTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.accessIsCurrent()) return const SizedBox.shrink();
    return AlertDialog(
      title: Text(widget.revealed.title),
      content: SingleChildScrollView(
        child: SelectableText(
          widget.revealed.value,
          key: const Key('security_wallet_backup_revealed_secret'),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }
}
