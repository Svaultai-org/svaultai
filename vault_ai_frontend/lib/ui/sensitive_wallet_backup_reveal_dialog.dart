import 'dart:async';

import 'package:flutter/material.dart';

import '../services/wallet_backup_v2_preparation.dart';

/// A single recovery secret is visible only briefly in the active vault.
class SensitiveWalletBackupRevealDialog extends StatefulWidget {
  final WalletBackupV2RevealedSecret revealed;
  final bool Function() accessIsCurrent;

  const SensitiveWalletBackupRevealDialog({
    super.key,
    required this.revealed,
    required this.accessIsCurrent,
  });

  @override
  State<SensitiveWalletBackupRevealDialog> createState() =>
      _SensitiveWalletBackupRevealDialogState();
}

class _SensitiveWalletBackupRevealDialogState
    extends State<SensitiveWalletBackupRevealDialog> with WidgetsBindingObserver {
  static const _revealDuration = Duration(seconds: 30);
  Timer? _accessTimer;
  Timer? _hideTimer;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _hideTimer = Timer(_revealDuration, _hide);
    _accessTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!widget.accessIsCurrent()) _hide();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _hide();
  }

  void _hide() {
    if (!mounted || _closing) return;
    setState(() => _closing = true);
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _accessTimer?.cancel();
    _hideTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_closing || !widget.accessIsCurrent()) return const SizedBox.shrink();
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
          onPressed: _hide,
          child: const Text('Hide now'),
        ),
      ],
    );
  }
}
