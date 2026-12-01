import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/services/vault_key_hierarchy.dart';
import 'package:vault_ai_frontend/services/zk_private_chat.dart';
import 'package:vault_ai_frontend/services/zk_private_chat_flow.dart';
import 'package:vault_ai_frontend/services/zk_private_chat_index.dart';

final _mvk = SecretKey(List<int>.filled(32, 47));

Future<String> _wrap(SecretKey key, String value) async =>
    b64urlEncode(await aesGcmWrap(key, utf8.encode(value)));

Future<Map<String, dynamic>> _manifest(
  String id,
  String name, {
  String mime = 'application/pdf',
  String? savedText,
  String? description,
}) async {
  final key = await VaultKeyHierarchy(_mvk).metadataKey();
  final body = {
    'schema': savedText == null
        ? 'vaultai.file.migrated.v1'
        : 'vaultai.file.migrated.v2',
    'file_id': id,
    'file_size': 0,
    'content_type': mime,
    'chunk_size': 1,
    'chunk_count': 0,
    'encrypted_metadata': {
      'file_name_ciphertext': await _wrap(key, name),
      'content_type_ciphertext': await _wrap(key, mime),
      if (description != null)
        'user_description_ciphertext': await _wrap(key, description),
    },
    if (savedText != null)
      'legacy_extra': {
        'relative_path': null,
        'extracted_text': savedText,
      },
  };
  return {
    'file_id': id,
    'crypto_version': 'client_mvk_v2',
    'manifest_ciphertext': await _wrap(key, jsonEncode(body)),
    if (savedText != null) 'migration_metadata_version': 2,
    'total_bytes': 0,
    'chunk_size': 1,
    'chunk_count': 0,
  };
}

void main() {
  test('cross-document phrase search never treats metadata as content', () {
    const first = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'ready-document',
      title: 'terms.pdf',
      mediaKind: ZkLocalMediaKind.document,
      readableText: 'Cancellation requires thirty days notice.',
    );
    const second = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'other-document',
      title: 'notes.md',
      mediaKind: ZkLocalMediaKind.document,
      readableText: 'The cancellation requires written notice.',
    );
    const metadataOnly = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'metadata-only',
      title: 'cancellation requires.pdf',
      searchText: 'cancellation requires',
      mediaKind: ZkLocalMediaKind.document,
    );
    const legacy = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'legacy-document',
      title: 'old.pdf',
      mediaKind: ZkLocalMediaKind.document,
      readableText: 'Cancellation requires a signature.',
      requiresLegacyProof: true,
    );
    const audio = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'audio',
      title: 'meeting.m4a',
      mediaKind: ZkLocalMediaKind.audio,
      readableText: 'Cancellation requires a vote.',
    );
    final files = [metadataOnly, legacy, audio, first, second];
    for (final prompt in [
      'find my document that mentions cancellation requires',
      'show me a file containing cancellation requires',
      'which file contains cancellation requires?',
      'search my documents for cancellation requires',
    ]) {
      expect(ZkLocalChatRouter.searchesSavedDocumentText(prompt), isTrue,
          reason: prompt);
      final result = ZkLocalChatRouter.resolve(
        prompt: prompt,
        savedItems: const [],
        files: files,
      );
      expect(result.disposition, ZkLocalChatDisposition.ambiguous,
          reason: prompt);
      expect(result.matches.map((file) => file.id),
          ['ready-document', 'other-document']);
      expect(result.action, ZkLocalChatAction.findTextAcrossDocuments);
      expect(result.textQuery, 'cancellation requires');
      expect(result.maySendToGeneralAi, isFalse);
      expect(result.mayOfferProviderEvidence, isFalse);
    }
    final one = ZkLocalChatRouter.resolve(
      prompt: 'find a document that says thirty days notice',
      savedItems: const [],
      files: files,
    );
    expect(one.selection?.id, first.id);
    expect(localFileTextMatchExcerpt(one.selection!, one.textQuery!),
        contains('thirty days notice'));
    final miss = ZkLocalChatRouter.resolve(
      prompt: 'which document mentions private phrase',
      savedItems: const [],
      files: files,
    );
    expect(miss.disposition, ZkLocalChatDisposition.notFound);
    expect(miss.maySendToGeneralAi, isFalse);
    expect(
        ZkLocalChatRouter.searchesSavedDocumentText(
            'How do I search documents?'),
        isFalse);
    expect(ZkLocalChatRouter.searchesSavedDocumentText('Find my document'),
        isFalse);
  });

  test('cross-document choices keep stable IDs for an ordinal follow-up',
      () async {
    const first = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'first',
      title: 'first.pdf',
      mediaKind: ZkLocalMediaKind.document,
      readableText: 'Cancellation requires notice.',
    );
    const second = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'second',
      title: 'second.pdf',
      mediaKind: ZkLocalMediaKind.document,
      readableText: 'Cancellation requires approval.',
    );
    var generalCalls = 0;
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => true,
      loadIndex: () async => const ZkPrivateChatIndex(
        savedItems: [],
        files: [first, second],
        incomplete: false,
      ),
      sendGeneral: (_, __) async {
        generalCalls++;
        return 'General reply';
      },
    );
    final found =
        await flow.run('find my document that mentions cancellation requires');
    expect(found.local.disposition, ZkLocalChatDisposition.ambiguous);
    final chosen = await flow.run('second one');
    expect(chosen.local.selection?.id, 'second');
    expect(chosen.local.maySendToGeneralAi, isFalse);
    expect(generalCalls, 0);
  });

  test('incomplete verified document index reports missing saved text',
      () async {
    final manifests = <String, Map<String, dynamic>>{
      'document-with-text': await _manifest(
        'document-with-text',
        'terms.pdf',
        savedText: 'Cancellation requires written notice.',
      ),
      'document-without-text': await _manifest(
        'document-without-text',
        'cancellation.pdf',
        description: 'Cancellation requires written notice',
      ),
      'office-without-text': await _manifest(
        'office-without-text',
        'contract.docx',
        mime:
            'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      ),
    };
    final requested = <String>[];
    final index = await ZkPrivateChatIndexLoader(
      mvk: _mvk,
      includeSavedItems: false,
      visualQuery: 'find my document that mentions cancellation requires',
      accessIsCurrent: () => true,
      loadAdditionalFiles: () async => const [
        ZkLocalChatRecord(
          kind: ZkLocalChatKind.file,
          id: 'older-document',
          title: 'older cancellation.pdf',
          mediaKind: ZkLocalMediaKind.document,
          requiresLegacyProof: true,
        ),
      ],
      get: (path) async {
        requested.add(path);
        if (path == '/vault/file-v2') {
          return {
            'files': [
              for (final id in manifests.keys)
                {
                  'file_id': id,
                  'verification_state': 'client_verified',
                  'lifecycle_state': 'legacy_migration_retired',
                },
            ],
          };
        }
        if (path.endsWith('/manifest')) {
          return manifests[path.split('/')[3]];
        }
        fail('Unexpected private GET: $path');
      },
    ).load();
    expect(index.incomplete, isTrue);
    final match = ZkLocalChatRouter.resolve(
      prompt: 'find my document that mentions cancellation requires',
      savedItems: index.savedItems,
      files: index.files,
    );
    expect(match.selection?.id, 'document-with-text');
    expect(match.action, ZkLocalChatAction.findTextAcrossDocuments);
    expect(match.mayOfferProviderEvidence, isFalse);
    expect(
        index.files
            .singleWhere((file) => file.id == 'document-without-text')
            .readableText,
        isNull);
    expect(requested.join(' '), isNot(contains('cancellation requires')));
    expect(requested.every((path) => !path.contains('/chunk/')), isTrue);
    expect(
        ZkPrivateChatIndexLoader.mediaKindFor(
            'application/json', 'account.json'),
        ZkLocalMediaKind.document);
    expect(
        ZkPrivateChatIndexLoader.mediaKindFor(
            'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
            'contract.docx'),
        ZkLocalMediaKind.document);
  });
}
