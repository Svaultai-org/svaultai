import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/services/vault_key_hierarchy.dart';
import 'package:vault_ai_frontend/services/zk_private_chat.dart';
import 'package:vault_ai_frontend/services/zk_private_chat_index.dart';

final SecretKey _mvk = SecretKey(List<int>.filled(32, 37));

Future<String> _wrap(SecretKey key, String value) async =>
    b64urlEncode(await aesGcmWrap(key, utf8.encode(value)));

Future<Map<String, dynamic>> _fileManifest({
  required String id,
  required String name,
  required String mime,
  required int size,
  String? extractedText,
  String? userDescription,
}) async {
  final key = await VaultKeyHierarchy(_mvk).metadataKey();
  final metadata = <String, String>{
    'file_name_ciphertext': await _wrap(key, name),
    'content_type_ciphertext': await _wrap(key, mime),
    if (userDescription != null)
      'user_description_ciphertext': await _wrap(key, userDescription),
  };
  final body = <String, dynamic>{
    'schema': extractedText == null
        ? 'vaultai.file.migrated.v1'
        : 'vaultai.file.migrated.v2',
    'file_id': id,
    'file_size': size,
    'content_type': mime,
    'chunk_size': size == 0 ? 1 : size,
    'chunk_count': size == 0 ? 0 : 1,
    'encrypted_metadata': metadata,
    if (extractedText != null)
      'legacy_extra': {
        'relative_path': null,
        'extracted_text': extractedText,
      },
  };
  return <String, dynamic>{
    'file_id': id,
    'crypto_version': 'client_mvk_v2',
    'manifest_ciphertext': await _wrap(key, jsonEncode(body)),
    if (extractedText != null) 'migration_metadata_version': 2,
    'total_bytes': size,
    'chunk_size': body['chunk_size'],
    'chunk_count': body['chunk_count'],
  };
}

Future<Map<String, Object?>> _fixture() async {
  final metadataKey = await VaultKeyHierarchy(_mvk).metadataKey();
  final contentKey = await VaultKeyHierarchy(_mvk).fileContentKey();
  const text = 'A quiet walk along the beach at sunset.';
  final files = <String, Map<String, dynamic>>{
    'photo-1': await _fileManifest(
      id: 'photo-1',
      name: 'red-cloth-black-shoes.jpg',
      mime: 'image/jpeg',
      size: 0,
    ),
    'video-1': await _fileManifest(
      id: 'video-1',
      name: 'standing-at-the-beach.mp4',
      mime: 'video/mp4',
      size: 0,
    ),
    'audio-1': await _fileManifest(
      id: 'audio-1',
      name: 'my-voice-saying-hello.m4a',
      mime: 'audio/mp4',
      size: 0,
    ),
    'text-1': await _fileManifest(
      id: 'text-1',
      name: 'travel-notes.txt',
      mime: 'text/plain',
      size: utf8.encode(text).length,
    ),
  };
  final items = <Map<String, dynamic>>[
    <String, dynamic>{
      'item_id': 7,
      'item_type_ciphertext': await _wrap(metadataKey, 'login'),
      'service_ciphertext': await _wrap(metadataKey, 'GitHub account'),
      'payload_ciphertext': await _wrap(
          metadataKey,
          jsonEncode({
            'notes': 'Work account for code hosting',
            'fields': {
              'username': 'synthetic-user',
              'password': 'synthetic-password-must-not-index',
            },
          })),
    },
  ];
  return {
    'files': files,
    'items': items,
    'textChunk': b64urlEncode(await aesGcmWrap(contentKey, utf8.encode(text))),
  };
}

void main() {
  test('MVK decrypts media labels and bounded text only on client', () async {
    final fixture = await _fixture();
    final files = fixture['files'] as Map<String, Map<String, dynamic>>;
    final requested = <String>[];
    final loader = ZkPrivateChatIndexLoader(
      mvk: _mvk,
      accessIsCurrent: () => true,
      get: (path) async {
        requested.add(path);
        if (path == '/vault/ciphertext/vault-items') return fixture['items'];
        if (path == '/vault/file-v2') {
          return {
            'files': [
              for (final id in files.keys)
                {
                  'file_id': id,
                  'verification_state': 'client_verified',
                  'lifecycle_state': id == 'text-1'
                      ? 'client_v2_ready'
                      : 'legacy_migration_retired'
                },
              {
                'file_id': 'staged-1',
                'verification_state': 'pending',
                'lifecycle_state': 'active'
              },
            ]
          };
        }
        if (path.endsWith('/manifest')) {
          return files[path.split('/')[3]];
        }
        if (path == '/vault/file-v2/text-1/chunk/0') {
          return {
            'file_id': 'text-1',
            'chunk_index': 0,
            'ciphertext': fixture['textChunk']
          };
        }
        fail('Unexpected private GET: $path');
      },
    );
    final index = await loader.load();
    expect(index.incomplete, isTrue); // Staged record was omitted.
    expect(index.savedItems, hasLength(1));
    expect(index.files, hasLength(4));
    expect(index.files.any((record) => record.id == 'staged-1'), isFalse);
    final textFile = index.files.singleWhere((record) => record.id == 'text-1');
    expect(textFile.readableText, 'A quiet walk along the beach at sunset.');
    expect(localFileTextExcerpt(textFile), textFile.readableText);
    expect(index.files.singleWhere((record) => record.id == 'photo-1')
        .readableText, isNull);
    expect(requested.any((path) => path.contains('/staged-1/')), isFalse);
    expect(index.savedItems.single.searchText,
        isNot(contains('synthetic-password-must-not-index')));
    expect(requested.where((path) => path.contains('/chunk/')),
        ['/vault/file-v2/text-1/chunk/0']);
    expect(requested.any((path) => path.contains('pin')), isFalse);

    final photo = ZkLocalChatRouter.resolve(
      prompt: 'Find the photo of me in red cloth and black shoes',
      savedItems: index.savedItems,
      files: index.files,
    );
    expect(photo.selection?.id, 'photo-1');
    expect(photo.maySendToGeneralAi, isFalse);

    final video = ZkLocalChatRouter.resolve(
      prompt: 'Find my video standing at the beach',
      savedItems: index.savedItems,
      files: index.files,
    );
    expect(video.selection?.id, 'video-1');

    final audio = ZkLocalChatRouter.resolve(
      prompt: 'Find the audio recording named hello',
      savedItems: index.savedItems,
      files: index.files,
    );
    expect(audio.selection?.id, 'audio-1');

    final document = ZkLocalChatRouter.resolve(
      prompt: 'Find my notes about a quiet walk at sunset',
      savedItems: index.savedItems,
      files: index.files,
    );
    expect(document.selection?.id, 'text-1');

    final followUp = ZkLocalChatRouter.resolve(
      prompt: 'play it',
      savedItems: index.savedItems,
      files: index.files,
      previousSelection: audio.selection,
    );
    expect(followUp.selection?.id, 'audio-1');
  });

  test('retired V2 extras support local content lookup across media', () async {
    final files = <String, Map<String, dynamic>>{
      'photo-1': await _fileManifest(
        id: 'photo-1',
        name: 'image.jpg',
        mime: 'image/jpeg',
        size: 0,
        extractedText: 'red cloth and black shoes',
      ),
      'video-1': await _fileManifest(
        id: 'video-1',
        name: 'clip.mp4',
        mime: 'video/mp4',
        size: 0,
        extractedText: 'standing at the beach at sunset',
      ),
      'audio-1': await _fileManifest(
        id: 'audio-1',
        name: 'voice.m4a',
        mime: 'audio/mp4',
        size: 0,
        extractedText: 'launch complete at noon',
      ),
      'document-1': await _fileManifest(
        id: 'document-1',
        name: 'notes.pdf',
        mime: 'application/pdf',
        size: 0,
        extractedText: 'rainforest butterflies',
      ),
    };
    final requested = <String>[];
    final loader = ZkPrivateChatIndexLoader(
      mvk: _mvk,
      accessIsCurrent: () => true,
      get: (path) async {
        requested.add(path);
        if (path == '/vault/ciphertext/vault-items') return [];
        if (path == '/vault/file-v2') {
          return {
            'files': [
              for (final id in files.keys)
                {
                  'file_id': id,
                  'verification_state': 'client_verified',
                  'lifecycle_state': 'legacy_migration_retired',
                },
            ],
          };
        }
        if (path.endsWith('/manifest')) {
          return files[path.split('/')[3]];
        }
        fail('Unexpected private GET: $path');
      },
    );
    final index = await loader.load();
    expect(index.incomplete, isFalse);
    expect(requested.every((path) => !path.contains('/chunk/')), isTrue);
    expect(requested.join(' '), isNot(contains('red cloth')));
    for (final (prompt, id) in [
      ('Find my photo wearing red cloth and black shoes', 'photo-1'),
      ('Find my video standing at the beach', 'video-1'),
      ('Find my recording saying launch complete', 'audio-1'),
      ('Find my document about rainforest butterflies', 'document-1'),
    ]) {
      final result = ZkLocalChatRouter.resolve(
        prompt: prompt,
        savedItems: index.savedItems,
        files: index.files,
      );
      expect(result.selection?.id, id, reason: prompt);
      expect(result.maySendToGeneralAi, isFalse);
    }
    final savedRecording = index.files.singleWhere((file) => file.id == 'audio-1');
    final transcript = ZkLocalChatRouter.resolve(
      prompt: 'what did I say in the recording?',
      savedItems: index.savedItems,
      files: index.files,
      previousSelection: savedRecording,
    );
    expect(transcript.action, ZkLocalChatAction.readText);
    expect(localFileTextExcerpt(transcript.selection!),
        'launch complete at noon');
    expect(transcript.mayOfferProviderEvidence, isFalse);
  });

  test(
    'speech lookup marks audio without saved V2 text as incomplete',
    () async {
      final manifests = <String, Map<String, dynamic>>{
        'audio-with-text': await _fileManifest(
          id: 'audio-with-text',
          name: 'untitled.m4a',
          mime: 'audio/mp4',
          size: 0,
          extractedText: 'launch complete at noon',
        ),
        'audio-without-text': await _fileManifest(
          id: 'audio-without-text',
          name: 'launch complete.m4a',
          mime: 'audio/mp4',
          size: 0,
          userDescription: 'launch complete',
        ),
      };
      final requested = <String>[];
      final index = await ZkPrivateChatIndexLoader(
        mvk: _mvk,
        includeSavedItems: false,
        visualQuery: 'find my recording where I said launch complete',
        accessIsCurrent: () => true,
        loadAdditionalFiles: () async => const [
          ZkLocalChatRecord(
            kind: ZkLocalChatKind.file,
            id: 'older-audio',
            title: 'launch complete older.m4a',
            mediaKind: ZkLocalMediaKind.audio,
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
      expect(index.files, hasLength(3));
      expect(
        index.files
            .singleWhere((file) => file.id == 'audio-without-text')
            .readableText,
        isNull,
      );
      final result = ZkLocalChatRouter.resolve(
        prompt: 'find my recording where I said launch complete',
        savedItems: index.savedItems,
        files: index.files,
      );
      expect(result.selection?.id, 'audio-with-text');
      expect(result.mayOfferProviderEvidence, isFalse);
      expect(requested.every((path) => !path.contains('/chunk/')), isTrue);
      expect(requested.join(' '), isNot(contains('launch complete')));
      expect(requested.join(' '), isNot(contains('older-audio')));
    },
  );

  test('user-written private file description is searchable on device',
      () async {
    final file = await _fileManifest(
      id: 'new-photo',
      name: 'image.jpg',
      mime: 'image/jpeg',
      size: 0,
      userDescription: 'red cloth and black shoes at the beach',
    );
    final requests = <String>[];
    final index = await ZkPrivateChatIndexLoader(
      mvk: _mvk,
      includeSavedItems: false,
      accessIsCurrent: () => true,
      get: (path) async {
        requests.add(path);
        if (path == '/vault/file-v2') {
          return {
            'files': [
              {
                'file_id': 'new-photo',
                'verification_state': 'client_verified',
                'lifecycle_state': 'client_v2_ready',
              },
            ],
          };
        }
        if (path == '/vault/file-v2/new-photo/manifest') return file;
        fail('Unexpected private GET: $path');
      },
    ).load();
    final found = ZkLocalChatRouter.resolve(
      prompt: 'Find my photo with red cloth and black shoes',
      savedItems: index.savedItems,
      files: index.files,
    );
    expect(found.selection?.id, 'new-photo');
    expect(found.maySendToGeneralAi, isFalse);
    expect(index.files.single.readableText, isNull);
    expect(index.contentIndexedFiles, 1);
    expect(requests.join(' '), isNot(contains('red cloth')));
  });

  test('private search stops if the vault locks during a fetch', () async {
    var current = true;
    final loader = ZkPrivateChatIndexLoader(
      mvk: _mvk,
      accessIsCurrent: () => current,
      get: (_) async {
        current = false;
        return const <Map<String, dynamic>>[];
      },
    );
    await expectLater(loader.load(), throwsStateError);
  });

  test('proof-readable legacy metadata joins V2 index without a general call',
      () async {
    final ready = await _fileManifest(
      id: 'ready-v2',
      name: 'passport front.jpg',
      mime: 'image/jpeg',
      size: 0,
    );
    final requested = <String>[];
    final loader = ZkPrivateChatIndexLoader(
      mvk: _mvk,
      includeSavedItems: false,
      accessIsCurrent: () => true,
      loadAdditionalFiles: () async => const [
        ZkLocalChatRecord(
          kind: ZkLocalChatKind.file,
          id: 'ready-v2',
          title: 'stale duplicate name',
        ),
        ZkLocalChatRecord(
          kind: ZkLocalChatKind.file,
          id: 'legacy-back',
          title: 'passport back.jpg',
          mimeType: 'image/jpeg',
          mediaKind: ZkLocalMediaKind.photo,
          requiresLegacyProof: true,
        ),
      ],
      get: (path) async {
        requested.add(path);
        if (path == '/vault/file-v2') {
          return {
            'files': [
              {
                'file_id': 'ready-v2',
                'verification_state': 'client_verified',
                'lifecycle_state': 'client_v2_ready',
              },
            ],
          };
        }
        if (path == '/vault/file-v2/ready-v2/manifest') return ready;
        fail('Unexpected private GET: $path');
      },
    );
    final index = await loader.load();
    expect(index.files, hasLength(2));
    expect(index.files.first.title, 'passport front.jpg');
    expect(index.files.last.requiresLegacyProof, isTrue);
    expect(requested.any((path) => path.contains('legacy-back')), isFalse);
    final found = ZkLocalChatRouter.resolve(
      prompt: 'Find my passport back photo',
      savedItems: index.savedItems,
      files: index.files,
    );
    expect(found.selection?.id, 'legacy-back');
    expect(found.maySendToGeneralAi, isFalse);
  });

  test('description not present in encrypted metadata is not invented', () {
    const photo = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'photo-1',
      title: 'holiday.jpg',
      mediaKind: ZkLocalMediaKind.photo,
    );
    final result = ZkLocalChatRouter.resolve(
      prompt: 'Find my photo wearing a red coat',
      savedItems: const [],
      files: const [photo],
    );
    expect(result.disposition, ZkLocalChatDisposition.needsPrivateIndex);
    expect(result.maySendToGeneralAi, isFalse);
  });

  test('paged private search indexes V2 metadata beyond the first page',
      () async {
    final manifests = <String, Map<String, dynamic>>{
      for (var i = 1; i <= 5; i++)
        'photo-$i': await _fileManifest(
          id: 'photo-$i',
          name: 'private-photo-$i.jpg',
          mime: 'image/jpeg',
          size: 0,
        ),
    };
    final requested = <String>[];
    Map<String, Object?> page(List<String> ids, String? next) => {
          'files': [
            for (final id in ids)
              {
                'file_id': id,
                'verification_state': 'client_verified',
                'lifecycle_state': 'client_v2_ready',
              },
          ],
          'next_cursor': next,
        };
    final index = await ZkPrivateChatIndexLoader(
      mvk: _mvk,
      includeSavedItems: false,
      fileLimit: 2,
      paginateFiles: true,
      accessIsCurrent: () => true,
      get: (path) async {
        requested.add(path);
        if (path == '/vault/file-v2?limit=2') {
          return page(['photo-1', 'photo-2'], 'page1');
        }
        if (path == '/vault/file-v2?limit=2&cursor=page1') {
          return page(['photo-3', 'photo-4'], 'page2');
        }
        if (path == '/vault/file-v2?limit=2&cursor=page2') {
          return page(['photo-5'], null);
        }
        if (path.endsWith('/manifest')) {
          return manifests[path.split('/')[3]];
        }
        fail('Unexpected private GET: $path');
      },
    ).load();
    expect(index.files, hasLength(5));
    expect(index.files.last.title, 'private-photo-5.jpg');
    expect(index.totalListedFiles, 5);
    expect(index.incomplete, isFalse);
    expect(requested.where((path) => path.contains('?limit=')), hasLength(3));
    expect(requested.any((path) => path.contains('/chunk/')), isFalse);
    expect(requested.join(' '), isNot(contains('private-photo-5')));
  });

  test('paged search retains the bounded older-server fallback', () async {
    final manifest = await _fileManifest(
      id: 'photo-1',
      name: 'first.jpg',
      mime: 'image/jpeg',
      size: 0,
    );
    final index = await ZkPrivateChatIndexLoader(
      mvk: _mvk,
      includeSavedItems: false,
      fileLimit: 1,
      paginateFiles: true,
      allowPartialFileListing: true,
      accessIsCurrent: () => true,
      get: (path) async {
        if (path == '/vault/file-v2?limit=1') {
          return {
            'files': [
              for (final id in ['photo-1', 'photo-2'])
                {
                  'file_id': id,
                  'verification_state': 'client_verified',
                  'lifecycle_state': 'client_v2_ready',
                },
            ],
          };
        }
        if (path == '/vault/file-v2/photo-1/manifest') return manifest;
        fail('Unexpected private GET: $path');
      },
    ).load();
    expect(index.files.single.id, 'photo-1');
    expect(index.totalListedFiles, 2);
    expect(index.incomplete, isTrue);
  });

  test('paged search rejects a repeating cursor', () async {
    final manifest = await _fileManifest(
      id: 'photo-1',
      name: 'first.jpg',
      mime: 'image/jpeg',
      size: 0,
    );
    var pageRequests = 0;
    final load = ZkPrivateChatIndexLoader(
      mvk: _mvk,
      includeSavedItems: false,
      fileLimit: 1,
      paginateFiles: true,
      accessIsCurrent: () => true,
      get: (path) async {
        if (path.startsWith('/vault/file-v2?')) {
          pageRequests++;
          return {
            'files': [
              {
                'file_id': 'photo-1',
                'verification_state': 'client_verified',
                'lifecycle_state': 'client_v2_ready',
              },
            ],
            'next_cursor': 'repeat',
          };
        }
        if (path == '/vault/file-v2/photo-1/manifest') return manifest;
        fail('Unexpected private GET: $path');
      },
    ).load();
    await expectLater(load, throwsFormatException);
    expect(pageRequests, 2);
  });
}
