import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vault_ai_frontend/api_client.dart';
import 'package:vault_ai_frontend/services/zk_private_chat.dart';

void main() {
  const recoveryFile = ZkLocalChatRecord(
    kind: ZkLocalChatKind.file,
    id: 'synthetic-file-1',
    title: 'github-recovery-codes.txt',
  );
  const login = ZkLocalChatRecord(
    kind: ZkLocalChatKind.savedItem,
    id: 'synthetic-item-1',
    title: 'GitHub login',
  );

  test('vault file lookup stays local and selects the best title match', () {
    final result = ZkLocalChatRouter.resolve(
      prompt: 'Find my GitHub recovery codes',
      savedItems: const [login],
      files: const [recoveryFile],
    );
    expect(result.disposition, ZkLocalChatDisposition.found);
    expect(result.selection?.id, recoveryFile.id);
    expect(result.maySendToGeneralAi, isFalse);
  });

  test('follow-up show it keeps the selected local file', () {
    final result = ZkLocalChatRouter.resolve(
      prompt: 'show it',
      savedItems: const [login],
      files: const [recoveryFile],
      previousSelection: recoveryFile,
    );
    expect(result.selection, same(recoveryFile));
    expect(result.maySendToGeneralAi, isFalse);
  });

  test('selected-file text stays local and is Unicode bounded', () {
    const file = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'synthetic-text',
      title: 'journal.txt',
      readableText: '🗝️secret note',
    );
    for (final prompt in [
      'read it',
      'what does it say?',
      'what is written in this?',
    ]) {
      final result = ZkLocalChatRouter.resolve(
        prompt: prompt,
        savedItems: const [],
        files: const [file],
        previousSelection: file,
      );
      expect(result.selection?.id, file.id);
      expect(result.action, ZkLocalChatAction.readText);
      expect(result.maySendToGeneralAi, isFalse);
      expect(result.mayOfferProviderEvidence, isFalse);
    }
    expect(localFileTextExcerpt(file, maxCharacters: 3),
        '🗝️s\n\nExcerpt shown.');
    final unbound = ZkLocalChatRouter.resolve(
      prompt: 'read it', savedItems: const [], files: const [file],
    );
    expect(unbound.disposition, ZkLocalChatDisposition.notFound);
    expect(unbound.maySendToGeneralAi, isFalse);
    expect(localFileTextExcerpt(recoveryFile), isNull);
    expect(localFileTextExcerpt(login), isNull);
  });

  test('selected-file phrase lookup returns only bounded client text', () {
    const file = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'synthetic-agreement',
      title: 'agreement.txt',
      searchText: 'metadata with cancellation',
      readableText: 'Private introduction. Cancellation requires notice. '
          'Private conclusion.',
    );
    for (final prompt in [
      'what does it say about cancellation?',
      'find cancellation in it',
      'search for cancellation in the file',
    ]) {
      final result = ZkLocalChatRouter.resolve(
        prompt: prompt,
        savedItems: const [],
        files: const [file],
        previousSelection: file,
      );
      expect(result.selection, same(file));
      expect(result.action, ZkLocalChatAction.findText);
      expect(result.textQuery, 'cancellation');
      expect(result.maySendToGeneralAi, isFalse);
      expect(result.mayOfferProviderEvidence, isFalse);
      expect(
        localFileTextMatchExcerpt(result.selection!, result.textQuery!,
            contextCharacters: 8),
        contains('Cancellation require'),
      );
      expect(localFileTextMatchExcerpt(result.selection!, result.textQuery!,
          contextCharacters: 8)!.length, lessThan(50));
    }
    expect(localFileTextMatchExcerpt(file, 'no matching phrase'), isNull);
    expect(localFileTextMatchExcerpt(file, 'cancellation',
        contextCharacters: 501), isNull);
    expect(
      ZkLocalChatRouter.resolve(
        prompt: 'find cancellation in it',
        savedItems: const [],
        files: const [file],
      ).disposition,
      ZkLocalChatDisposition.notFound,
    );
  });

  test('phrase lookup never treats legacy metadata as readable file text', () {
    const legacy = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'synthetic-legacy',
      title: 'older-agreement.txt',
      searchText: 'Cancellation requires notice',
      requiresLegacyProof: true,
    );
    final result = ZkLocalChatRouter.resolve(
      prompt: 'what does it say about cancellation?',
      savedItems: const [],
      files: const [legacy],
      previousSelection: legacy,
    );
    expect(result.action, ZkLocalChatAction.findText);
    expect(result.maySendToGeneralAi, isFalse);
    expect(result.mayOfferProviderEvidence, isFalse);
    expect(localFileTextMatchExcerpt(result.selection!, result.textQuery!),
        isNull);
  });

  test('selected recording uses only saved local text for spoken follow-ups',
      () {
    const audio = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'synthetic-audio',
      title: 'voice.m4a',
      mediaKind: ZkLocalMediaKind.audio,
      readableText: 'The launch is complete at noon.',
    );
    for (final prompt in [
      'read the transcript',
      'show me the saved transcript',
      'what did I say in it?',
      'what did I say in the recording?',
    ]) {
      final result = ZkLocalChatRouter.resolve(
        prompt: prompt,
        savedItems: const [],
        files: const [audio],
        previousSelection: audio,
      );
      expect(result.action, ZkLocalChatAction.readText, reason: prompt);
      expect(localFileTextExcerpt(result.selection!),
          'The launch is complete at noon.');
      expect(result.maySendToGeneralAi, isFalse);
      expect(result.mayOfferProviderEvidence, isFalse);
    }
    final found = ZkLocalChatRouter.resolve(
      prompt: 'find launch is complete in the recording',
      savedItems: const [],
      files: const [audio],
      previousSelection: audio,
    );
    expect(found.action, ZkLocalChatAction.findText);
    expect(found.textQuery, 'launch is complete');
    expect(localFileTextMatchExcerpt(found.selection!, found.textQuery!),
        contains('launch is complete'));
    expect(found.mayOfferProviderEvidence, isFalse);
    expect(
      ZkLocalChatRouter.resolve(
        prompt: 'read the transcript',
        savedItems: const [],
        files: const [audio],
      ).disposition,
      ZkLocalChatDisposition.notFound,
    );
  });

  test('recording wording cannot read a video or missing saved text', () {
    const video = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'synthetic-video',
      title: 'clip.mp4',
      mediaKind: ZkLocalMediaKind.video,
      readableText: 'OCR from a sign',
    );
    const audioWithoutText = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'synthetic-empty-audio',
      title: 'other.m4a',
      mediaKind: ZkLocalMediaKind.audio,
      searchText: 'Saved filename and notes',
    );
    for (final prompt in [
      'what did I say in the recording?',
      'find OCR in the recording',
    ]) {
      final result = ZkLocalChatRouter.resolve(
        prompt: prompt,
        savedItems: const [],
        files: const [video],
        previousSelection: video,
      );
      expect(result.disposition, ZkLocalChatDisposition.notFound);
      expect(result.maySendToGeneralAi, isFalse);
    }
    final missing = ZkLocalChatRouter.resolve(
      prompt: 'read the transcript',
      savedItems: const [],
      files: const [audioWithoutText],
      previousSelection: audioWithoutText,
    );
    expect(missing.action, ZkLocalChatAction.readText);
    expect(localFileTextExcerpt(missing.selection!), isNull);
    expect(missing.mayOfferProviderEvidence, isFalse);
  });

  test('spoken-content lookup uses saved V2 audio text, not metadata', () {
    const matched = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'v2-audio-match',
      title: 'untitled.m4a',
      mediaKind: ZkLocalMediaKind.audio,
      readableText: 'At noon I said the vault is ready.',
    );
    const metadataOnly = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'v2-audio-metadata',
      title: 'vault is ready.m4a',
      searchText: 'vault is ready',
      mediaKind: ZkLocalMediaKind.audio,
    );
    const legacy = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'legacy-audio',
      title: 'legacy.m4a',
      mediaKind: ZkLocalMediaKind.audio,
      readableText: 'vault is ready',
      requiresLegacyProof: true,
    );
    const video = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'video',
      title: 'beach.mp4',
      mediaKind: ZkLocalMediaKind.video,
      readableText: 'vault is ready',
    );
    for (final prompt in [
      'find my recording where I said vault is ready',
      'find me a recording of me saying vault is ready',
      'Find the audio recording of me saying vault is ready',
    ]) {
      expect(ZkLocalChatRouter.searchesSavedRecordingText(prompt), isTrue);
      final result = ZkLocalChatRouter.resolve(
        prompt: prompt,
        savedItems: const [],
        files: const [metadataOnly, legacy, video, matched],
      );
      expect(result.selection?.id, matched.id, reason: prompt);
      expect(result.textQuery, 'vault is ready');
      expect(result.action, ZkLocalChatAction.findText);
      expect(result.maySendToGeneralAi, isFalse);
      expect(result.mayOfferProviderEvidence, isFalse);
    }
  });

  test('spoken-content miss and multiple matches stay private', () {
    const first = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'first-audio',
      title: 'first.m4a',
      mediaKind: ZkLocalMediaKind.audio,
      readableText: 'The launch is complete.',
    );
    const second = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'second-audio',
      title: 'second.m4a',
      mediaKind: ZkLocalMediaKind.audio,
      readableText: 'I said the launch is complete yesterday.',
    );
    final several = ZkLocalChatRouter.resolve(
      prompt: 'find my recording where I said launch is complete',
      savedItems: const [],
      files: const [first, second],
    );
    expect(several.disposition, ZkLocalChatDisposition.ambiguous);
    expect(several.matches.map((file) => file.id), [
      'first-audio',
      'second-audio',
    ]);
    expect(several.mayOfferProviderEvidence, isFalse);
    final missed = ZkLocalChatRouter.resolve(
      prompt: 'find my recording where I said private phrase',
      savedItems: const [],
      files: const [first, second],
    );
    expect(missed.disposition, ZkLocalChatDisposition.notFound);
    expect(missed.maySendToGeneralAi, isFalse);
    expect(missed.mayOfferProviderEvidence, isFalse);
  });

  test('private miss does not fall through to general AI', () {
    final result = ZkLocalChatRouter.resolve(
      prompt: 'Where is my passport?',
      savedItems: const [login],
      files: const [recoveryFile],
    );
    expect(result.disposition, ZkLocalChatDisposition.notFound);
    expect(result.maySendToGeneralAi, isFalse);
  });

  test('unindexed visual description reports the missing private index', () {
    final result = ZkLocalChatRouter.resolve(
      prompt: 'Find a photo of me in red cloth and black shoes',
      savedItems: const [],
      files: const [recoveryFile],
    );
    expect(result.disposition, ZkLocalChatDisposition.needsPrivateIndex);
    expect(result.maySendToGeneralAi, isFalse);
  });

  test('two equally matching local records stay ambiguous', () {
    const other = ZkLocalChatRecord(
      kind: ZkLocalChatKind.savedItem,
      id: 'synthetic-item-2',
      title: 'GitHub recovery login',
    );
    final result = ZkLocalChatRouter.resolve(
      prompt: 'Find my GitHub recovery',
      savedItems: const [other],
      files: const [recoveryFile],
    );
    expect(result.disposition, ZkLocalChatDisposition.ambiguous);
    expect(result.matches.length, 2);
    expect(result.maySendToGeneralAi, isFalse);
  });

  test('general follow-up can use the separate AI route', () {
    final result = ZkLocalChatRouter.resolve(
      prompt: 'How does two-factor authentication work?',
      savedItems: const [login],
      files: const [recoveryFile],
    );
    expect(result.disposition, ZkLocalChatDisposition.general);
    expect(result.maySendToGeneralAi, isTrue);
  });

  test('general how-to question is not mistaken for vault lookup', () {
    final result = ZkLocalChatRouter.resolve(
      prompt: 'How do I change my password?',
      savedItems: const [login],
      files: const [recoveryFile],
    );
    expect(result.disposition, ZkLocalChatDisposition.general);
  });

  test('unbound show-it follow-up does not reach general AI', () {
    final result = ZkLocalChatRouter.resolve(
      prompt: 'show it',
      savedItems: const [login],
      files: const [recoveryFile],
    );
    expect(result.disposition, ZkLocalChatDisposition.notFound);
    expect(result.maySendToGeneralAi, isFalse);
  });

  test('general chat wire body contains only user text and bounded history',
      () {
    final body = buildZkGeneralChatBody(
      message: 'Could you explain that again?',
      history: const [
        ZkGeneralChatTurn(role: 'user', content: 'What is 2FA?'),
        ZkGeneralChatTurn(role: 'assistant', content: 'A second login check.'),
      ],
    );
    expect(body.keys.toSet(), {'message', 'history'});
    expect(body.toString(), isNot(contains('synthetic-file-1')));
    expect(body.toString(), isNot(contains('synthetic-item-1')));
    expect(body.toString(), isNot(contains('pin')));
    expect(body.toString(), isNot(contains('vault_key')));
  });

  test('general chat transport sends no PIN or vault record to server',
      () async {
    var requests = 0;
    final mock = MockClient((request) async {
      requests++;
      expect(request.method, 'POST');
      expect(request.headers['Authorization'], 'Bearer synthetic-token');
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (request.url.path == '/chat/zk/general/authorize') {
        expect(body.keys.toSet(), {'digest'});
        return http.Response('{"code":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}', 200);
      }
      expect(request.url.path, '/chat/zk/general');
      expect(body.keys.toSet(), {'message', 'history', 'approval_code'});
      expect(body['approval_code'], 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa');
      expect(request.body, isNot(contains('synthetic-file-1')));
      expect(request.body, isNot(contains('synthetic-item-1')));
      expect(request.body, isNot(contains('"pin"')));
      return http.Response(
          '{"reply":"A general answer","mode":"general"}', 200);
    });
    final client = VaultAIClient(
      baseUrl: 'https://example.invalid',
      httpClient: mock,
    );
    final code = await client.authorizeZkGeneralChat(
      authToken: 'synthetic-token',
      digest: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    );
    final reply = await client.zkGeneralChat(
      authToken: 'synthetic-token',
      message: 'How does two-factor authentication work?',
      approvalCode: code,
    );
    expect(reply, 'A general answer');
    expect(requests, 2);
  });

  test('private index transport sends only bearer-scoped ciphertext GETs',
      () async {
    var requests = 0;
    final mock = MockClient((request) async {
      requests++;
      expect(request.method, 'GET');
      expect(request.url.path, '/vault/file-v2/synthetic-file-1/manifest');
      expect(request.url.query, isEmpty);
      expect(request.body, isEmpty);
      expect(request.headers['Authorization'], 'Bearer synthetic-token');
      expect(request.toString(), isNot(contains('synthetic-pin')));
      return http.Response('{"file_id":"synthetic-file-1"}', 200);
    });
    final client = VaultAIClient(
      baseUrl: 'https://example.invalid', httpClient: mock,
    );
    final result = await client.zkPrivateChatCiphertextGet(
      authToken: 'synthetic-token',
      path: '/vault/file-v2/synthetic-file-1/manifest',
    );
    expect((result as Map)['file_id'], 'synthetic-file-1');
    await expectLater(
      client.zkPrivateChatCiphertextGet(
        authToken: 'synthetic-token', path: '/auth/login',
      ),
      throwsArgumentError,
    );
    expect(requests, 1);
  });

  test('private index transport permits only bounded V2 page cursors',
      () async {
    var requests = 0;
    final mock = MockClient((request) async {
      requests++;
      expect(request.method, 'GET');
      expect(request.url.path, '/vault/file-v2');
      expect(request.url.queryParameters, {'limit': '100', 'cursor': 'abc_123'});
      expect(request.body, isEmpty);
      expect(request.headers['Authorization'], 'Bearer synthetic-token');
      return http.Response('{"files":[],"next_cursor":null}', 200);
    });
    final client = VaultAIClient(
      baseUrl: 'https://example.invalid', httpClient: mock,
    );
    final page = await client.zkPrivateChatCiphertextGet(
      authToken: 'synthetic-token',
      path: '/vault/file-v2?limit=100&cursor=abc_123',
    );
    expect((page as Map)['files'], isEmpty);
    await expectLater(
      client.zkPrivateChatCiphertextGet(
        authToken: 'synthetic-token',
        path: '/vault/file-v2?limit=101&cursor=abc_123',
      ),
      throwsArgumentError,
    );
    await expectLater(
      client.zkPrivateChatCiphertextGet(
        authToken: 'synthetic-token',
        path: '/vault/file-v2?limit=100&cursor=abc%26pin%3D123456',
      ),
      throwsArgumentError,
    );
    expect(requests, 1);
  });

  test('dispatch never sends saved-item or file lookup to general AI',
      () async {
    var sent = 0;
    Future<String> sendGeneral(String message) async {
      sent++;
      return 'general answer';
    }

    final local = await ZkLocalChatRouter.dispatch(
      prompt: 'Find my GitHub recovery codes',
      savedItems: const [login],
      files: const [recoveryFile],
      sendGeneral: sendGeneral,
    );
    expect(local.local.selection?.id, recoveryFile.id);
    expect(local.generalReply, isNull);
    expect(sent, 0);

    final general = await ZkLocalChatRouter.dispatch(
      prompt: 'How does two-factor authentication work?',
      savedItems: const [login],
      files: const [recoveryFile],
      sendGeneral: sendGeneral,
    );
    expect(general.generalReply, 'general answer');
    expect(sent, 1);
  });
}
