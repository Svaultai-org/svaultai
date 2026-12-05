import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/services/file_v2_path_updater.dart';
import 'package:vault_ai_frontend/services/file_v2_writer.dart';
import 'package:vault_ai_frontend/services/vault_key_hierarchy.dart';
import 'package:vault_ai_frontend/services/file_v2_reader.dart';

void main() {
  final mvk = SecretKey(List<int>.filled(32, 71));

  test('path update sends only ciphertext and verifies decrypted readback',
      () async {
    final fileId = FileV2Writer.newFileId();
    final prepared = await FileV2Writer(mvk).prepare(
      fileId: fileId, fileName: 'QA-TEST.txt',
      bytes: Uint8List.fromList([1, 2, 3]),
    );
    final manifest = <String, dynamic>{
      ...prepared.toManifestBody(),
      'lifecycle_state': 'client_v2_ready',
      'verification_state': 'client_verified',
      'saved_name_override_ciphertext': null,
      'name_version': 0,
      'relative_path_override_ciphertext': null,
      'path_version': 0,
    };
    late Map<String, dynamic> sent;
    final updater = FileV2PathUpdater(
      mvk: mvk,
      get: (_) async => Map<String, dynamic>.from(manifest),
      post: (path, body) async {
        expect(path, '/vault/file-v2/paths');
        sent = Map<String, dynamic>.from(body);
        expect(sent.keys, isNot(contains('pin')));
        expect(jsonEncode(sent), isNot(contains('Private/Photos')));
        final update = (sent['updates'] as List).single as Map;
        final key = await VaultKeyHierarchy(mvk).metadataKey();
        final clear = await aesGcmUnwrap(key,
            b64urlDecode(update['relative_path_ciphertext'] as String));
        expect(utf8.decode(clear), 'Private/Photos/QA-TEST.txt');
        manifest['relative_path_override_ciphertext'] =
            update['relative_path_ciphertext'];
        manifest['path_version'] = 1;
        return {'updated': {fileId: 1}};
      },
    );
    final result = await updater.update(
      changes: [FileV2PathChange(
        fileId: fileId, relativePath: 'Private/Photos/QA-TEST.txt')],
      zkProofToken: 'one-time-proof',
    );
    expect(result.single.relativePath, 'Private/Photos/QA-TEST.txt');
    expect(result.single.pathVersion, 1);
  });

  test('root move uses a versioned null override', () async {
    final fileId = FileV2Writer.newFileId();
    final prepared = await FileV2Writer(mvk).prepare(
      fileId: fileId, fileName: 'QA-TEST.txt',
      relativePath: 'Folder/QA-TEST.txt',
      bytes: Uint8List.fromList([4]),
    );
    final manifest = <String, dynamic>{
      ...prepared.toManifestBody(), 'lifecycle_state': 'client_v2_ready',
      'verification_state': 'client_verified',
      'saved_name_override_ciphertext': null, 'name_version': 0,
      'relative_path_override_ciphertext': null, 'path_version': 0,
    };
    final updater = FileV2PathUpdater(
      mvk: mvk,
      get: (_) async => Map<String, dynamic>.from(manifest),
      post: (_, body) async {
        final update = (body['updates'] as List).single as Map;
        expect(update['relative_path_ciphertext'], isNull);
        manifest['path_version'] = 1;
        return {'updated': {fileId: 1}};
      },
    );
    final result = await updater.update(changes: [
      FileV2PathChange(fileId: fileId),
    ], zkProofToken: 'one-time-proof');
    expect(result.single.relativePath, isNull);
  });
}
