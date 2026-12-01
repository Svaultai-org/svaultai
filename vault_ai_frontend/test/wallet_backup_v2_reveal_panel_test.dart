import 'dart:async';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/services/wallet_backup_v2_preparation.dart';
import 'package:vault_ai_frontend/ui/crypto_wallet_engine_security_page.dart';
import 'package:vault_ai_frontend/ui/crypto_wallet_engine_page.dart';

class _Reader extends WalletBackupV2Reader {
  int lists = 0;
  int reveals = 0;
  Completer<WalletBackupV2RevealedSecret>? pending;

  _Reader(bool Function() current)
      : super(
          mvk: SecretKey(List<int>.filled(32, 1)),
          vaultId: 'synthetic-test-vault',
          get: (_) async => <String, dynamic>{},
          verifyOwner: () async {},
          accessIsCurrent: current,
        );

  @override
  Future<List<WalletBackupV2Summary>> listBackups() async {
    lists++;
    return const [
      WalletBackupV2Summary(
          recordId: 'synthetic-id', secretType: 'seed_phrase'),
    ];
  }

  @override
  Future<WalletBackupV2RevealedSecret> revealOne(String recordId) async {
    reveals++;
    expect(recordId, 'synthetic-id');
    if (pending != null) return pending!.future;
    return const WalletBackupV2RevealedSecret(
      recordId: 'synthetic-id',
      secretType: 'seed_phrase',
      title: 'Synthetic backup',
      value: 'synthetic secret never sent',
    );
  }
}

void main() {
  testWidgets('wallet Security route reaches the backup reader panel',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final changes = ChangeNotifier();
    final reader = _Reader(() => true);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CryptoWalletEnginePage(
          walletBackupReader: reader,
          walletAccessChanges: changes,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final security =
        find.byKey(const Key('crypto_wallet_engine_security_open_btn'));
    await tester.ensureVisible(security);
    await tester.tap(security);
    await tester.pumpAndSettle();
    expect(
        find.byKey(const Key('wallet_backup_v2_reveal_panel')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    changes.dispose();
  });

  testWidgets(
      'security page reveals one backup only on explicit request and hides it',
      (tester) async {
    var current = true;
    final changes = ChangeNotifier();
    final reader = _Reader(() => current);
    await tester.pumpWidget(MaterialApp(
      home: CryptoWalletEngineSecurityPage(
        walletBackupReader: reader,
        walletAccessChanges: changes,
      ),
    ));
    expect(
        find.byKey(const Key('wallet_backup_v2_reveal_panel')), findsOneWidget);
    expect(reader.lists, 0);
    expect(reader.reveals, 0);
    await tester.ensureVisible(find.byKey(const Key('wallet_backup_v2_load')));
    await tester.tap(find.byKey(const Key('wallet_backup_v2_load')));
    await tester.pump();
    expect(reader.lists, 1);
    expect(reader.reveals, 0);
    expect(find.text('synthetic secret never sent'), findsNothing);
    await tester
        .ensureVisible(find.byKey(const Key('wallet_backup_v2_reveal_0')));
    await tester.tap(find.byKey(const Key('wallet_backup_v2_reveal_0')));
    await tester.pump();
    expect(reader.reveals, 1);
    expect(find.text('synthetic secret never sent'), findsOneWidget);
    await tester.pump(const Duration(seconds: 31));
    expect(find.text('synthetic secret never sent'), findsNothing);
    current = false;
    changes.notifyListeners();
    await tester.pump();
    expect(find.byKey(const Key('wallet_backup_v2_row_0')), findsNothing);
    expect(
        tester
            .widget<OutlinedButton>(
                find.byKey(const Key('wallet_backup_v2_load')))
            .onPressed,
        isNull);
    changes.dispose();
  });

  testWidgets('a session change discards a pending reveal result',
      (tester) async {
    var current = true;
    final changes = ChangeNotifier();
    final reader = _Reader(() => current);
    reader.pending = Completer<WalletBackupV2RevealedSecret>();
    await tester.pumpWidget(MaterialApp(
      home: CryptoWalletEngineSecurityPage(
        walletBackupReader: reader,
        walletAccessChanges: changes,
      ),
    ));
    await tester.ensureVisible(find.byKey(const Key('wallet_backup_v2_load')));
    await tester.tap(find.byKey(const Key('wallet_backup_v2_load')));
    await tester.pump();
    await tester
        .ensureVisible(find.byKey(const Key('wallet_backup_v2_reveal_0')));
    await tester.tap(find.byKey(const Key('wallet_backup_v2_reveal_0')));
    await tester.pump();
    current = false;
    changes.notifyListeners();
    reader.pending!.complete(const WalletBackupV2RevealedSecret(
      recordId: 'synthetic-id',
      secretType: 'seed_phrase',
      title: 'Synthetic backup',
      value: 'must stay hidden',
    ));
    await tester.pump();
    expect(find.text('must stay hidden'), findsNothing);
    changes.dispose();
  });
}
