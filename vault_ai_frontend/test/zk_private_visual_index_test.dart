import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:vault_ai_frontend/services/vault_key_hierarchy.dart';
import 'package:vault_ai_frontend/services/zk_private_chat.dart';
import 'package:vault_ai_frontend/services/zk_private_chat_flow.dart';
import 'package:vault_ai_frontend/services/zk_private_chat_index.dart';

final _mvk = SecretKey(List<int>.filled(32, 67));

Future<String> _wrap(SecretKey key, List<int> clear) async =>
    b64urlEncode(await aesGcmWrap(key, clear));

Uint8List _image(int r, int g, int b) {
  final image = img.Image(width: 24, height: 24);
  for (var y = 0; y < 24; y++) {
    for (var x = 0; x < 24; x++) {
      image.setPixelRgb(x, y, r, g, b);
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}

Future<Map<String, Object>> _file(String id, Uint8List clear) async {
  final hierarchy = VaultKeyHierarchy(_mvk);
  final metadataKey = await hierarchy.metadataKey();
  final contentKey = await hierarchy.fileContentKey();
  final manifest = {
    'schema': 'vaultai.file.migrated.v1',
    'file_id': id,
    'file_size': clear.length,
    'content_type': 'image/png',
    'chunk_size': clear.length,
    'chunk_count': 1,
    'encrypted_metadata': {
      'file_name_ciphertext': await _wrap(metadataKey, utf8.encode('$id.png')),
      'content_type_ciphertext': await _wrap(
        metadataKey,
        utf8.encode('image/png'),
      ),
    },
  };
  return {
    'manifest': <String, Object>{
      'file_id': id,
      'crypto_version': 'client_mvk_v2',
      'manifest_ciphertext': await _wrap(
        metadataKey,
        utf8.encode(jsonEncode(manifest)),
      ),
      'total_bytes': clear.length,
      'chunk_size': clear.length,
      'chunk_count': 1,
    },
    'chunk': <String, Object>{
      'file_id': id,
      'chunk_index': 0,
      'ciphertext': await _wrap(contentKey, clear),
    },
  };
}

void main() {
  test('private flow passes only private prompts to visual index loader',
      () async {
    final prompts = <String>[];
    var generalCalls = 0;
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => true,
      loadIndex: () async => throw StateError('Prompt-aware loader expected'),
      loadIndexForPrompt: (prompt) async {
        prompts.add(prompt);
        return const ZkPrivateChatIndex(
          savedItems: [],
          files: [
            ZkLocalChatRecord(
              kind: ZkLocalChatKind.file,
              id: 'local-red',
              title: 'image.png',
              mediaKind: ZkLocalMediaKind.photo,
              visualColors: {'red'},
              visualAnalyzed: true,
            ),
          ],
          incomplete: false,
        );
      },
      sendGeneral: (_, __) async {
        generalCalls++;
        return 'general answer';
      },
    );
    final found = await flow.run('Find my red photo');
    expect(found.local.selection?.id, 'local-red');
    expect(prompts, ['Find my red photo']);
    expect(generalCalls, 0);
    await flow.run('What is encryption?');
    expect(prompts, ['Find my red photo']);
    expect(generalCalls, 1);
  });

  test(
    'pixel lookup reads verified ciphertext only for color request',
    () async {
      final fixture = {
        'one': await _file('one', _image(255, 0, 0)),
        'two': await _file('two', _image(0, 0, 255)),
      };
      final requests = <String>[];
      Future<Object?> get(String path) async {
        requests.add(path);
        if (path == '/vault/file-v2') {
          return {
            'files': [
              for (final id in fixture.keys)
                {
                  'file_id': id,
                  'verification_state': 'client_verified',
                  'lifecycle_state': 'client_v2_ready',
                },
            ],
          };
        }
        final parts = path.split('/');
        final file = fixture[parts[3]];
        if (file == null) throw StateError('Unexpected request');
        if (parts[4] == 'manifest') return file['manifest'];
        if (parts[4] == 'chunk') return file['chunk'];
        throw StateError('Unexpected request');
      }

      final ordinary = await ZkPrivateChatIndexLoader(
        mvk: _mvk,
        includeSavedItems: false,
        accessIsCurrent: () => true,
        get: get,
      ).load();
      expect(ordinary.files.every((file) => !file.visualAnalyzed), isTrue);
      expect(requests.where((path) => path.contains('/chunk/')), isEmpty);

      requests.clear();
      final colorIndex = await ZkPrivateChatIndexLoader(
        mvk: _mvk,
        includeSavedItems: false,
        visualQuery: 'Find my red photo',
        accessIsCurrent: () => true,
        get: get,
      ).load();
      expect(colorIndex.incomplete, isFalse);
      expect(colorIndex.files.every((file) => file.visualAnalyzed), isTrue);
      expect(requests.where((path) => path.contains('/chunk/')), hasLength(2));
      final resolved = ZkLocalChatRouter.resolve(
        prompt: 'Find my red photo',
        savedItems: colorIndex.savedItems,
        files: colorIndex.files,
      );
      expect(resolved.selection?.id, 'one');
      expect(resolved.maySendToGeneralAi, isFalse);
      expect(requests.any((path) => path.contains('pin')), isFalse);
    },
  );
}
