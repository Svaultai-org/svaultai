import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:crypto/crypto.dart';
import 'package:vault_ai_frontend/api_client.dart';
import 'package:vault_ai_frontend/services/zk_private_chat.dart';
import 'package:vault_ai_frontend/services/zk_private_credential_scan.dart';
import 'package:vault_ai_frontend/services/zk_private_provider_evidence.dart';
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

  testWidgets('private review displays exactly what its action approves',
      (tester) async {
    final review = ZkPrivateProviderEvidence.forFiles(
      question: 'Find my saved note',
      matches: const [
        ZkLocalChatRecord(
          kind: ZkLocalChatKind.file,
          id: 'synthetic-v2-file',
          title: 'note.txt',
          searchText: 'synthetic local excerpt',
        )
      ],
      incomplete: false,
    )!;
    Map<String, dynamic>? submitted;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ProviderEvidenceApprovalPanel(
          approval: review.approval,
          onApprove: (value) async => submitted = value,
        ),
      ),
    ));
    expect(find.textContaining('synthetic local excerpt'), findsOneWidget);
    expect(find.textContaining('SHA-256:'), findsOneWidget);
    await tester.tap(find.text('Approve this data once'));
    await tester.pumpAndSettle();
    expect(submitted?['preview_json'], review.previewJson);
    expect(submitted?['digest'], review.digest);
    expect(submitted?['source_file_ids'], ['synthetic-v2-file']);
  });

  test('private transport sends digest first and exact JSON only after it',
      () async {
    final privatePreview =
        '{"kind":"private_memory","local_result":"private QA"}';
    final digest = sha256.convert(utf8.encode(privatePreview)).toString();
    final requests = <http.Request>[];
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.example',
      httpClient: MockClient((request) async {
        requests.add(request);
        if (request.url.path == '/ai/evidence/authorize-private') {
          expect(request.body, isNot(contains('private QA')));
          return http.Response('{"code":"$code"}', 200);
        }
        return http.Response('{"answer":"Grounded private reply"}', 200);
      }),
    );
    final answer = await client.approvePrivateSearchEvidence(
      authToken: 'synthetic-session',
      kind: 'private_memory',
      digest: digest,
      sourceFileIds: const [],
      previewJson: privatePreview,
      accessIsCurrent: () => true,
    );
    expect(answer, 'Grounded private reply');
    expect(requests.map((r) => r.url.path).toList(), [
      '/ai/evidence/authorize-private',
      '/ai/evidence/approve-private',
    ]);
    final firstBody = jsonDecode(requests[0].body) as Map;
    expect(firstBody.keys, containsAll(['kind', 'digest', 'source_file_ids']));
    expect(firstBody.containsKey('preview_json'), isFalse);
    final secondBody = jsonDecode(requests[1].body) as Map;
    expect(secondBody['preview_json'], privatePreview);
    expect(secondBody.containsKey('pin'), isFalse);
    expect(secondBody.containsKey('vault_name'), isFalse);
  });

  test('private transport stops before plaintext when access changes',
      () async {
    var current = true;
    final requests = <http.Request>[];
    final client = VaultAIClient(
      baseUrl: 'https://synthetic.example',
      httpClient: MockClient((request) async {
        requests.add(request);
        current = false;
        return http.Response('{"code":"$code"}', 200);
      }),
    );
    final privatePreview = '{"kind":"private_memory","local_result":"QA"}';
    await expectLater(
      client.approvePrivateSearchEvidence(
        authToken: 'synthetic-session',
        kind: 'private_memory',
        digest: sha256.convert(utf8.encode(privatePreview)).toString(),
        sourceFileIds: const [],
        previewJson: privatePreview,
        accessIsCurrent: () => current,
      ),
      throwsStateError,
    );
    expect(requests.length, 1);
    expect(requests.single.body, isNot(contains('local_result')));
  });

  test('private credential packet excludes raw local credential text', () {
    const file = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'synthetic-credential-v2',
      title: 'logins.txt',
      searchText: 'password = should-not-leave-device',
    );
    final scan = ZkPrivateCredentialScanResult(
      matches: const [file],
      readyFilesChecked: 1,
      textFilesChecked: 1,
      listedFiles: 1,
      incomplete: false,
    );
    final review = ZkPrivateProviderEvidence.forCredentials(
      question: 'Scan my vault for logins',
      scan: scan,
    )!;
    expect(review.previewJson, contains('logins.txt'));
    expect(review.previewJson, isNot(contains('should-not-leave-device')));
  });
}
