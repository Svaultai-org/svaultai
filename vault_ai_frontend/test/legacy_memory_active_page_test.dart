import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/api_client.dart';
import 'package:vault_ai_frontend/l10n/app_localizations.dart';
import 'package:vault_ai_frontend/ui/dashboards/memory_page.dart';

class _PreparedMemoryClient extends VaultAIClient {
  _PreparedMemoryClient() : super(baseUrl: 'https://synthetic.invalid');

  int unavailableCount = 0;
  final rows = <Map<String, dynamic>>[{
    'id': 'memory-migrated-42',
    'legacy_memory_id': 42,
    'owner_verified': true,
    'source_snapshot': List<String>.filled(43, 'S').join(),
    'title': 'Synthetic prepared memory',
    'value': 'Synthetic secret value',
    'memory_type': 'note',
    'updated_at': '2026-11-09T00:00:00Z',
  }];

  @override
  Future<Map<String, dynamic>> listZkMemories({
    required String authToken,
    int limit = 200,
  }) async => {
    'items': rows,
    'counts': {'note': rows.length},
    'unavailable_count': unavailableCount,
  };

  @override
  Future<void> upsertZkMemory({
    required String authToken,
    required Map<String, dynamic> data,
    String? memoryId,
  }) async => throw StateError('native V2 edit must not handle prepared source');

  @override
  Future<void> deleteZkMemory({
    required String authToken,
    required String memoryId,
  }) async => throw StateError('native V2 delete must not handle prepared source');
}

class _NativeMemoryClient extends VaultAIClient {
  _NativeMemoryClient() : super(baseUrl: 'https://synthetic.invalid');

  bool deleted = false;

  @override
  Future<Map<String, dynamic>> listZkMemories({
    required String authToken,
    int limit = 200,
  }) async => {
    'items': deleted ? <Map<String, dynamic>>[] : <Map<String, dynamic>>[{
      'id': 'native-memory-1',
      'title': 'Synthetic native memory',
      'value': 'Synthetic only',
      'memory_type': 'note',
      'updated_at': '2026-11-09T00:00:00Z',
    }],
    'counts': {'note': deleted ? 0 : 1},
    'unavailable_count': 0,
  };

  @override
  Future<void> deleteZkMemory({
    required String authToken,
    required String memoryId,
  }) async {
    expect(authToken, 'synthetic-token');
    expect(memoryId, 'native-memory-1');
    deleted = true;
  }
}

void main() {
  testWidgets('native V2 Memory deletes without a PIN provider',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final client = _NativeMemoryClient();
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: MemoryPage(
        client: client,
        authToken: 'synthetic-token',
        vaultName: 'synthetic-vault',
        isMobile: false,
      )),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(client.deleted, isTrue);
    expect(find.text('Synthetic native memory'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('older Memory recovery is owner initiated and refreshes rows',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final client = _PreparedMemoryClient()
      ..rows.clear()
      ..unavailableCount = 1;
    var prepared = 0;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: MemoryPage(
        client: client,
        authToken: 'synthetic-token',
        vaultName: 'synthetic-vault',
        isMobile: false,
        prepareOlderMemories: () async {
          prepared++;
          client.unavailableCount = 0;
          client.rows.add({
            'id': 'memory-migrated-42',
            'legacy_memory_id': 42,
            'source_snapshot': List<String>.filled(43, 'S').join(),
            'title': 'Recovered synthetic memory',
            'value': 'Synthetic only',
            'memory_type': 'note',
            'updated_at': '2026-11-09T00:00:00Z',
          });
        },
      )),
    ));
    await tester.pumpAndSettle();
    expect(prepared, 0);
    expect(find.byKey(const Key('memory_row_upgrade_memory-migrated-42')),
        findsNothing);
    expect(find.byKey(const Key('memory_open_older')), findsOneWidget);
    await tester.tap(find.byKey(const Key('memory_open_older')));
    await tester.pumpAndSettle();
    expect(prepared, 1);
    expect(find.text('Recovered synthetic memory'), findsWidgets);
    expect(find.byKey(const Key('memory_row_upgrade_memory-migrated-42')),
        findsNothing);
    expect(find.byKey(const Key('memory_open_older')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('prepared Memory edit and delete use owner callbacks',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final client = _PreparedMemoryClient();
    var edited = 0;
    var deleted = 0;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: MemoryPage(
        client: client,
        authToken: 'synthetic-token',
        vaultName: 'synthetic-vault',
        isMobile: false,
        editPreparedLegacyMemory: (current, updated) async {
          expect(current['legacy_memory_id'], 42);
          expect(updated['value'], 'Synthetic edited value');
          edited++;
          client.rows[0] = {...current, ...updated};
        },
        deletePreparedLegacyMemory: (current) async {
          expect(current['legacy_memory_id'], 42);
          deleted++;
          client.rows.clear();
        },
      )),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Edit'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('memory_dialog_value')), 'Synthetic edited value',
    );
    await tester.tap(find.byKey(const Key('memory_dialog_save')));
    await tester.pumpAndSettle();
    expect(edited, 1);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(deleted, 1);
    expect(client.rows, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('promotion requires a visible owner action and confirmation',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final client = _PreparedMemoryClient();
    var promotions = 0;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: MemoryPage(
        client: client,
        authToken: 'synthetic-token',
        vaultName: 'synthetic-vault',
        isMobile: false,
        promotePreparedLegacyMemory: (current) async {
          expect(current['legacy_memory_id'], 42);
          promotions++;
          client.rows[0] = {
            ...current,
            'legacy_memory_id': null,
          };
        },
      )),
    ));
    await tester.pumpAndSettle();
    final upgrade = find.byKey(const Key('memory_row_upgrade_memory-migrated-42'));
    expect(upgrade, findsOneWidget);
    await tester.tap(upgrade);
    await tester.pumpAndSettle();
    expect(promotions, 0);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(promotions, 0);
    await tester.tap(upgrade);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Upgrade'));
    await tester.pumpAndSettle();
    expect(promotions, 1);
    expect(upgrade, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('unconfirmed prepared Memory cannot display Upgrade',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final client = _PreparedMemoryClient();
    client.rows[0]['owner_verified'] = false;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: MemoryPage(
        client: client,
        authToken: 'synthetic-token',
        vaultName: 'synthetic-vault',
        isMobile: false,
        promotePreparedLegacyMemory: (_) async => fail('unverified promotion'),
      )),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('memory_row_upgrade_memory-migrated-42')),
        findsNothing);
    expect(tester.takeException(), isNull);
  });
}
