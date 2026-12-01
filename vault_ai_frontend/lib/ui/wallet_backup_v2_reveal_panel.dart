import 'dart:async';

import 'package:flutter/material.dart';

import '../services/wallet_backup_v2_preparation.dart';
import 'crypto_wallet_engine_design.dart';

/// Read-only access to one owner-verified, locally decrypted wallet backup.
/// Nothing in this panel writes to the server or copies a secret to clipboard.
class WalletBackupV2RevealPanel extends StatefulWidget {
  final WalletBackupV2Reader reader;
  final Listenable accessChanges;

  const WalletBackupV2RevealPanel({
    super.key,
    required this.reader,
    required this.accessChanges,
  });

  @override
  State<WalletBackupV2RevealPanel> createState() =>
      _WalletBackupV2RevealPanelState();
}

class _WalletBackupV2RevealPanelState extends State<WalletBackupV2RevealPanel>
    with WidgetsBindingObserver {
  static const _pageSize = 20;
  static const _revealDuration = Duration(seconds: 30);
  List<WalletBackupV2Summary> _backups = const [];
  WalletBackupV2RevealedSecret? _revealed;
  Timer? _hideTimer;
  bool _busy = false;
  bool _loaded = false;
  bool _failed = false;
  int _page = 0;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.accessChanges.addListener(_onAccessChanged);
  }

  @override
  void didUpdateWidget(covariant WalletBackupV2RevealPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.accessChanges, widget.accessChanges)) {
      oldWidget.accessChanges.removeListener(_onAccessChanged);
      widget.accessChanges.addListener(_onAccessChanged);
    }
    if (!identical(oldWidget.reader, widget.reader)) _clearAll();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _hideSecret();
  }

  void _onAccessChanged() {
    if (!widget.reader.accessIsCurrent()) {
      _clearAll();
    } else {
      _hideSecret();
    }
  }

  void _hideSecret() {
    _hideTimer?.cancel();
    _hideTimer = null;
    if (_revealed != null && mounted) {
      setState(() => _revealed = null);
    } else {
      _revealed = null;
    }
  }

  void _clearAll() {
    _generation++;
    _hideTimer?.cancel();
    _hideTimer = null;
    if (mounted) {
      setState(() {
        _revealed = null;
        _backups = const [];
        _busy = false;
        _loaded = false;
        _failed = false;
        _page = 0;
      });
    } else {
      _revealed = null;
      _backups = const [];
    }
  }

  Future<void> _load() async {
    if (_busy || !widget.reader.accessIsCurrent()) return;
    _hideSecret();
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final backups = await widget.reader.listBackups();
      if (!mounted ||
          generation != _generation ||
          !widget.reader.accessIsCurrent()) {
        return;
      }
      setState(() {
        _backups = backups;
        _loaded = true;
        _page = 0;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() => _failed = true);
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _reveal(WalletBackupV2Summary backup) async {
    if (_busy || !widget.reader.accessIsCurrent()) return;
    _hideSecret();
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      // The reader asks for a fresh OPAQUE owner proof, fetches ciphertext,
      // and decrypts exactly this record locally.
      final secret = await widget.reader.revealOne(backup.recordId);
      if (!mounted ||
          generation != _generation ||
          !widget.reader.accessIsCurrent() ||
          !_backups.any((item) =>
              item.recordId == secret.recordId &&
              item.secretType == secret.secretType)) {
        return;
      }
      setState(() => _revealed = secret);
      _hideTimer = Timer(_revealDuration, _hideSecret);
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() => _failed = true);
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  void dispose() {
    widget.accessChanges.removeListener(_onAccessChanged);
    WidgetsBinding.instance.removeObserver(this);
    _generation++;
    _hideTimer?.cancel();
    _revealed = null;
    super.dispose();
  }

  String _label(String type) => switch (type) {
        'seed_phrase' => 'Seed phrase',
        'private_key' => 'Private key',
        'recovery_phrase' => 'Recovery phrase',
        _ => 'Wallet backup',
      };

  @override
  Widget build(BuildContext context) {
    final current = widget.reader.accessIsCurrent();
    final start = _page * _pageSize;
    final visible = _backups.skip(start).take(_pageSize).toList();
    return Container(
      key: const Key('wallet_backup_v2_reveal_panel'),
      padding: const EdgeInsets.all(16),
      decoration: walletDarkCard(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Encrypted wallet backups',
              style: TextStyle(
                  color: kWalletTextPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          const Text(
              'View one saved recovery secret after confirming your PIN. '
              'It stays on this device and hides after 30 seconds.',
              style: kWalletBodyStyle),
          const SizedBox(height: 12),
          OutlinedButton(
            key: const Key('wallet_backup_v2_load'),
            onPressed: current && !_busy ? _load : null,
            child: Text(_loaded ? 'Refresh backups' : 'Show backups'),
          ),
          if (_failed) ...[
            const SizedBox(height: 8),
            const Text(
                'Could not open the backup. Try again while your vault is unlocked.',
                key: Key('wallet_backup_v2_error'),
                style: TextStyle(color: kWalletTextPrimary)),
          ],
          if (_loaded && _backups.isEmpty)
            const Text('No encrypted wallet backups are available.',
                key: Key('wallet_backup_v2_empty'), style: kWalletBodyStyle),
          for (var i = 0; i < visible.length; i++)
            ListTile(
              key: Key('wallet_backup_v2_row_${start + i}'),
              contentPadding: EdgeInsets.zero,
              title: Text('${_label(visible[i].secretType)} ${start + i + 1}',
                  style: const TextStyle(color: kWalletTextPrimary)),
              trailing: TextButton(
                key: Key('wallet_backup_v2_reveal_${start + i}'),
                onPressed: current && !_busy ? () => _reveal(visible[i]) : null,
                child: const Text('Reveal'),
              ),
            ),
          if (_backups.length > _pageSize)
            Row(children: [
              TextButton(
                  onPressed: _page > 0 ? () => setState(() => _page--) : null,
                  child: const Text('Previous')),
              Text(
                  '${_page + 1} / ${(_backups.length + _pageSize - 1) ~/ _pageSize}',
                  style: const TextStyle(color: kWalletTextPrimary)),
              TextButton(
                  onPressed: start + _pageSize < _backups.length
                      ? () => setState(() => _page++)
                      : null,
                  child: const Text('Next')),
            ]),
          if (_revealed != null && current) ...[
            const Divider(),
            Text(_revealed!.title,
                key: const Key('wallet_backup_v2_revealed_title'),
                style: const TextStyle(
                    color: kWalletTextPrimary, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text(_revealed!.value,
                key: const Key('wallet_backup_v2_revealed_value'),
                style: const TextStyle(color: kWalletTextPrimary)),
            TextButton(
              key: const Key('wallet_backup_v2_hide'),
              onPressed: _hideSecret,
              child: const Text('Hide now'),
            ),
          ],
        ],
      ),
    );
  }
}
