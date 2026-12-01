import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vault_ai_frontend/api_client.dart';
import 'package:vault_ai_frontend/ui/chat/chat_cards.dart';

void main() {
  const code = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const preview = '{"file_name":"one.txt","snippet":"private QA"}';

  testWidgets('approval card shows exact packet and sends only displayed data',
      (tester) async {
    Map<String, dynamic>? submitted;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ProviderEvidenceApprovalPanel(
          approval: const <String, dynamic>{
            'code': code,
            'preview_json': preview,
          },
          onApprove: (value) async {
            submitted = value;
          },
        ),
      ),
    ));
    expect(find.textContaining('private QA'), findsOneWidget);
    await tester.tap(find.text('Approve this data once'));
    await tester.pumpAndSettle();
    expect(submitted, <String, dynamic>{
      'code': code,
      'packet': jsonDecode(preview),
    });
    expect(find.text('Approved'), findsOneWidget);
    await tester.tap(find.text('Approved'));
    await tester.pumpAndSettle();
    expect(submitted?['packet'], jsonDecode(preview));
  });

  testWidgets('malformed preview cannot be approved', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: ProviderEvidenceApprovalPanel(
          approval: <String, dynamic>{
            'code': code,
            'preview_json': 'not-json',
          },
        ),
      ),
    ));
    expect(find.text('Approve this data once'), findsNothing);
  });

  test('approval transport has bearer and exact packet, no PIN or vault name',
      () async {
    http.Request? seen;
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.example',
      httpClient: MockClient((request) async {
        seen = request;
        return http.Response('{"answer":"A grounded reply"}', 200);
      }),
    );
    final answer = await client.approveProviderSearchEvidence(
      authToken: 'synthetic-session',
      code: code,
      packet: (jsonDecode(preview) as Map).cast<String, dynamic>(),
    );
    expect(answer, 'A grounded reply');
    expect(seen?.url.path, '/ai/evidence/approve');
    expect(seen?.headers['Authorization'], 'Bearer synthetic-session');
    final body = jsonDecode(seen!.body) as Map<String, dynamic>;
    expect(body.keys, containsAll(<String>['code', 'packet']));
    expect(body.containsKey('pin'), isFalse);
    expect(body.containsKey('vault_name'), isFalse);
    expect(body['packet'], jsonDecode(preview));
  });
}
