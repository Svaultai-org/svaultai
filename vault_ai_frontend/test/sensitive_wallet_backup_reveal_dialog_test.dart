import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/services/wallet_backup_v2_preparation.dart';
import 'package:vault_ai_frontend/ui/sensitive_wallet_backup_reveal_dialog.dart';

const _secret = WalletBackupV2RevealedSecret(
  recordId: 'synthetic-backup',
  secretType: 'seed_phrase',
  title: 'Synthetic recovery',
  value: 'synthetic secret never sent',
);

Future<void> _openReveal(
  WidgetTester tester,
  bool Function() accessIsCurrent,
) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Builder(builder: (context) => TextButton(
        onPressed: () => showDialog<void>(
          context: context,
          builder: (_) => SensitiveWalletBackupRevealDialog(
            revealed: _secret,
            accessIsCurrent: accessIsCurrent,
          ),
        ),
        child: const Text('Open backup'),
      )),
    ),
  ));
  await tester.tap(find.text('Open backup'));
  await tester.pumpAndSettle();
  expect(find.text(_secret.value), findsOneWidget);
}

void main() {
  testWidgets('owner can hide a recovery secret immediately',
      (tester) async {
    await _openReveal(tester, () => true);
    expect(find.byType(SelectableText), findsOneWidget);
    await tester.tap(find.text('Hide now'));
    await tester.pumpAndSettle();
    expect(find.text(_secret.value), findsNothing);
  });

  testWidgets('recovery secret closes after 30 seconds', (tester) async {
    await _openReveal(tester, () => true);
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(find.text(_secret.value), findsNothing);
  });

  testWidgets('backgrounding closes the recovery secret immediately',
      (tester) async {
    await _openReveal(tester, () => true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();
    expect(find.text(_secret.value), findsNothing);
  });

  testWidgets('vault access loss closes the recovery secret', (tester) async {
    var current = true;
    await _openReveal(tester, () => current);
    current = false;
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text(_secret.value), findsNothing);
  });

  testWidgets('access loss removes only the secret dialog under a lock route',
      (tester) async {
    var current = true;
    await _openReveal(tester, () => current);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push<void>(PageRouteBuilder<void>(
      opaque: false,
      pageBuilder: (_, __, ___) => const Scaffold(
        body: Center(child: Text('Vault locked')),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Vault locked'), findsOneWidget);
    current = false;
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('Vault locked'), findsOneWidget);
    expect(find.text(_secret.value), findsNothing);
    expect(find.byType(SensitiveWalletBackupRevealDialog), findsNothing);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.text('Open backup'), findsOneWidget);
    expect(find.byType(SensitiveWalletBackupRevealDialog), findsNothing);
  });

  testWidgets('timeout leaves a newer lock route in place', (tester) async {
    await _openReveal(tester, () => true);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push<void>(PageRouteBuilder<void>(
      opaque: false,
      pageBuilder: (_, __, ___) => const Scaffold(
        body: Center(child: Text('Vault locked')),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(find.text('Vault locked'), findsOneWidget);
    expect(find.byType(SensitiveWalletBackupRevealDialog), findsNothing);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.text('Open backup'), findsOneWidget);
  });
}
