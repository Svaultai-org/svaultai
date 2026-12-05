import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import 'file_v2_reader.dart';
import 'private_folder_path.dart';
import 'vault_key_hierarchy.dart';

typedef FileV2PathPost = Future<Map<String, dynamic>> Function(
  String path,
  Map<String, dynamic> body,
);

class FileV2PathChange {
  final String fileId;
  final String? relativePath;

  const FileV2PathChange({required this.fileId, this.relativePath});
}

class FileV2PathUpdater {
  final SecretKey mvk;
  final FileV2Get get;
  final FileV2PathPost post;

  const FileV2PathUpdater({
    required this.mvk,
    required this.get,
    required this.post,
  });

  Future<List<FileV2Manifest>> update({
    required List<FileV2PathChange> changes,
    required String zkProofToken,
  }) async {
    if (changes.isEmpty ||
        changes.length > 256 ||
        zkProofToken.isEmpty ||
        changes.map((e) => e.fileId).toSet().length != changes.length) {
      throw const FormatException('Invalid private path update');
    }
    final reader = FileV2Reader(mvk: mvk, get: get);
    final key = await VaultKeyHierarchy(mvk).metadataKey();
    final before = <FileV2Manifest>[];
    final updates = <Map<String, dynamic>>[];
    for (final change in changes) {
      final current =
          await reader.readManifest(change.fileId, requireReady: true);
      before.add(current);
      final normalized =
          normalizePrivateRelativePath(change.relativePath, maxBytes: 4096);
      updates.add({
        'file_id': change.fileId,
        'expected_path_version': current.pathVersion,
        'relative_path_ciphertext': normalized == null
            ? null
            : b64urlEncode(await aesGcmWrap(key, utf8.encode(normalized))),
      });
    }
    final response = await post('/vault/file-v2/paths', {
      'zk_proof_token': zkProofToken,
      'updates': updates,
    });
    final versions = response['updated'];
    if (versions is! Map || versions.length != changes.length) {
      throw const FormatException('Invalid private path update response');
    }
    final after = <FileV2Manifest>[];
    for (var i = 0; i < changes.length; i++) {
      final updated =
          await reader.readManifest(changes[i].fileId, requireReady: true);
      if (updated.pathVersion != before[i].pathVersion + 1 ||
          updated.relativePath !=
              normalizePrivateRelativePath(changes[i].relativePath,
                  maxBytes: 4096)) {
        throw const FormatException('Private path readback mismatch');
      }
      after.add(updated);
    }
    return after;
  }
}
