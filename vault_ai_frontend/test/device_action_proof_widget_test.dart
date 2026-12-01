import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:vault_ai_frontend/api_client.dart';
import 'package:vault_ai_frontend/devices_page.dart';
import 'package:vault_ai_frontend/l10n/app_localizations.dart';
import 'package:vault_ai_frontend/main.dart'
    show AppState, requestZkDeviceActionProof;

AppState _app() => AppState()
  ..sessionToken = 'synthetic-session'
  ..vaultId = 'synthetic-vault'
  ..vaultHandle = 'synthetic-handle';

Widget _page(
  AppState app,
  MockClient httpClient, {
  DeviceActionProofRequester? proofRequester,
}) =>
    ChangeNotifierProvider<AppState>.value(
      value: app,
      child: MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: DevicesPage(
          client: VaultAIClient(
            baseUrl: 'https://synthetic.invalid',
            httpClient: httpClient,
          ),
          proofRequester: proofRequester ?? requestZkDeviceActionProof,
        ),
      ),
    );

MockClient _client(
  List<http.Request> actionRequests, {
  bool currentDevice = false,
}) =>
    MockClient((request) async {
      if (request.url.path == '/devices/me') {
        return http.Response(
          jsonEncode({
            'devices': [
              {
                'device_id': 'pending-1',
                'status': 'pending',
                'label': 'New browser',
              },
              {
                'device_id': 'trusted-1',
                'status': 'trusted',
                'label': 'Old browser',
                'is_current': currentDevice,
              },
            ],
          }),
          200,
        );
      }
      actionRequests.add(request);
      if (request.url.path == '/devices/approve') {
        return http.Response('{}', 200);
      }
      if (request.url.path == '/devices/revoke') {
        return http.Response('{"caller_revoked":false}', 200);
      }
      return http.Response('not found', 404);
    });

void main() {
  testWidgets('approve and revoke send a fresh proof, never a PIN',
      (tester) async {
    final app = _app();
    final requests = <http.Request>[];
    final titles = <String>[];
    var counter = 0;
    await tester.pumpWidget(_page(
      app,
      _client(requests),
      proofRequester: (context, state, token, title) async {
        expect(identical(state, app), isTrue);
        expect(token, 'synthetic-session');
        titles.add(title);
        return 'opaque-proof-${++counter}';
      },
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Approve'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Revoke'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Revoke').last);
    await tester.pumpAndSettle();

    expect(titles, [
      'Verify PIN to approve device',
      'Verify PIN to revoke device',
    ]);
    expect(requests.map((request) => request.url.path), [
      '/devices/approve',
      '/devices/revoke',
    ]);
    expect(jsonDecode(requests[0].body), {
      'device_id': 'pending-1',
      'zk_proof_token': 'opaque-proof-1',
    });
    expect(jsonDecode(requests[1].body), {
      'device_id': 'trusted-1',
      'zk_proof_token': 'opaque-proof-2',
    });
    expect(requests.every((request) => !request.body.contains('pin')), isTrue);
    app.dispose();
  });

  testWidgets('cancelled proof never sends an approval', (tester) async {
    final app = _app();
    final requests = <http.Request>[];
    await tester.pumpWidget(_page(app, _client(requests)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Approve'));
    await tester.pumpAndSettle();
    expect(find.text('Verify PIN to approve device'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    expect(find.text('Approve'), findsOneWidget);
    app.dispose();
  });

  testWidgets('a vault switch while proof is pending blocks the action',
      (tester) async {
    final app = _app();
    final requests = <http.Request>[];
    final proof = Completer<String?>();
    await tester.pumpWidget(_page(
      app,
      _client(requests),
      proofRequester: (context, state, token, title) => proof.future,
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Approve'));
    await tester.pump();
    app.vaultId = 'replacement-vault';
    proof.complete('opaque-proof-for-old-vault');
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    app.dispose();
  });
}
