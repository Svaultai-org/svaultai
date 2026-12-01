import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:vault_ai_frontend/ui/chat/chat_models.dart';
import 'package:vault_ai_frontend/ui/chat/cloud_media_approval_card.dart';

void main() {
  testWidgets('image preview stays private until approval tap', (tester) async {
    var approvals = 0;
    final message = ChatMessage(
      'assistant', 'Review this image',
      kind: ChatMessage.kCloudMediaApproval,
      fileId: 'file-1', fileName: 'private.png',
      payload: {
        'kind': 'image',
        'question': 'Is this my card?',
        'search_query': 'find my card',
        'media_sha256': 'a' * 64,
        'size_bytes': 42,
      },
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: CloudMediaApprovalCard(
        message: message,
        onApprove: () => approvals++,
      )),
    ));
    expect(find.text('private.png'), findsOneWidget);
    expect(find.text('Question: Is this my card?'), findsOneWidget);
    expect(find.text('Vault search: find my card'), findsOneWidget);
    expect(find.textContaining('SHA-256: '), findsOneWidget);
    expect(approvals, 0);
    await tester.ensureVisible(find.text('Send this image once'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send this image once'));
    await tester.pump();
    expect(approvals, 1);
    expect(find.text('Approval submitted. The result will appear in chat.'),
        findsOneWidget);
  });

  testWidgets('PDF preview lists each rendered page digest', (tester) async {
    final message = ChatMessage(
      'assistant', 'Review these PDF pages',
      kind: ChatMessage.kCloudMediaApproval,
      fileId: 'file-2', fileName: 'private.pdf',
      payload: {
        'kind': 'pdf',
        'question': 'Find my ID',
        'media_sha256': 'b' * 64,
        'page_sha256': ['c' * 64, 'd' * 64],
        'page_count': 2,
        'size_bytes': 128,
      },
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: CloudMediaApprovalCard(message: message)),
    ));
    expect(find.text('private.pdf'), findsOneWidget);
    expect(find.textContaining('Page 1 SHA-256'), findsOneWidget);
    expect(find.textContaining('Page 2 SHA-256'), findsOneWidget);
    expect(find.text('Send these pages once'), findsOneWidget);
  });
}
