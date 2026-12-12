// Prepare a new file entirely on the unlocked client. Only MVK ciphertext,
// structural sizes, and a random file ID are sent to file-v2 routes.

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'file_v2_reader.dart';
import 'private_folder_path.dart';
import 'vault_key_hierarchy.dart';

class PreparedNewFileV2 {
  final String fileId;
  final int totalBytes;
  final int chunkSize;
  final int chunkCount;
  final String manifestCiphertext;
  // Eager ciphertext is retained only for small files. A larger file keeps
  // fixed random nonces and hashes, then encrypts one chunk at a time.
  final List<String> chunkCiphertexts;
  final List<Uint8List> _chunkNonces;
  final List<Uint8List> _chunkHashes;

  const PreparedNewFileV2({
    required this.fileId,
    required this.totalBytes,
    required this.chunkSize,
    required this.chunkCount,
    required this.manifestCiphertext,
    required this.chunkCiphertexts,
    List<Uint8List> chunkNonces = const [],
    List<Uint8List> chunkHashes = const [],
  }) : _chunkNonces = chunkNonces,
       _chunkHashes = chunkHashes;

  Map<String, Object> toManifestBody() => <String, Object>{
        'file_id': fileId,
        'crypto_version': 'client_mvk_v2',
        'manifest_ciphertext': manifestCiphertext,
        'total_bytes': totalBytes,
        'chunk_size': chunkSize,
        'chunk_count': chunkCount,
        'migrating_legacy': false,
      };

  Map<String, Object> chunkBody(int index) => <String, Object>{
        'file_id': fileId,
        'chunk_index': index,
        'ciphertext': chunkCiphertexts[index],
      };

  Future<Map<String, Object>> chunkBodyForBytes(
    int index, Uint8List originalBytes, SecretKey contentKey,
  ) async {
    if (index < 0 || index >= chunkCount ||
        originalBytes.length != totalBytes) {
      throw const FormatException('Private file chunk identity changed');
    }
    if (_chunkNonces.isEmpty) return chunkBody(index);
    final start = index * chunkSize;
    final end = min(start + chunkSize, totalBytes);
    final plain = Uint8List.sublistView(originalBytes, start, end);
    final hash = await Sha256().hash(plain);
    final expected = _chunkHashes[index];
    if (!_sameBytes(hash.bytes, expected)) {
      throw StateError('Private file changed during upload');
    }
    final box = await AesGcm.with256bits().encrypt(
      plain, secretKey: contentKey, nonce: _chunkNonces[index],
    );
    return <String, Object>{
      'file_id': fileId,
      'chunk_index': index,
      'ciphertext': b64urlEncode(<int>[
        1, ...box.nonce, ...box.cipherText, ...box.mac.bytes,
      ]),
    };
  }
}

bool _sameBytes(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  var difference = 0;
  for (var i = 0; i < left.length; i++) {
    difference |= left[i] ^ right[i];
  }
  return difference == 0;
}

class FileV2Writer {
  static const int maxFileBytes = FileV2Reader.maxDownloadBytes;
  // Base64 JSON remains below the backend's 1 MiB body limit while the
  // larger frame halves request count versus the original 256 KiB chunks.
  static const int defaultChunkSize = 512 * 1024;
  static const int largeChunkSize = 1024 * 1024;
  static const int lazyCiphertextThresholdBytes = 64 * 1024 * 1024;

  final SecretKey mvk;

  const FileV2Writer(this.mvk);

  static String newFileId() {
    final random = Random.secure();
    return 'v2-${b64urlEncode(Uint8List.fromList(
      List<int>.generate(20, (_) => random.nextInt(256)),
    ))}';
  }

  Future<PreparedNewFileV2> prepare({
    required String fileId,
    required String fileName,
    required Uint8List bytes,
    String? savedName,
    String? contentType,
    String? relativePath,
    String? userDescription,
    int? chunkSize,
    int lazyThresholdBytes = lazyCiphertextThresholdBytes,
  }) async {
    final selectedChunkSize = chunkSize ??
        (bytes.length > lazyCiphertextThresholdBytes
            ? largeChunkSize : defaultChunkSize);
    if (!RegExp(r'^v2-[A-Za-z0-9_-]{27}$').hasMatch(fileId) ||
        fileName.trim().isEmpty ||
        fileName.length > 255 ||
        (savedName?.length ?? 0) > 255 ||
        bytes.length > maxFileBytes ||
        selectedChunkSize <= 0 ||
        selectedChunkSize > largeChunkSize ||
        (bytes.length + selectedChunkSize - 1) ~/ selectedChunkSize > 4096 ||
        lazyThresholdBytes < 0 ||
        (contentType?.length ?? 0) > 255 ||
        (userDescription != null &&
            utf8.encode(userDescription).length > 8192)) {
      throw const FormatException('Invalid private file upload');
    }
    final hierarchy = VaultKeyHierarchy(mvk);
    final privatePath = normalizePrivateRelativePath(relativePath);
    final metadataKey = await hierarchy.metadataKey();
    final contentKey = await hierarchy.fileContentKey();
    Future<String> wrapMetadata(String value) async =>
        b64urlEncode(await aesGcmWrap(metadataKey, utf8.encode(value)));
    final encryptedMetadata = <String, String>{
      'file_name_ciphertext': await wrapMetadata(fileName),
      if (savedName != null && savedName.trim().isNotEmpty)
        'saved_name_ciphertext': await wrapMetadata(savedName),
      if (contentType != null && contentType.isNotEmpty)
        'content_type_ciphertext': await wrapMetadata(contentType),
      if (privatePath != null)
        'relative_path_ciphertext': await wrapMetadata(privatePath),
      if (userDescription != null && userDescription.trim().isNotEmpty)
        'user_description_ciphertext': await wrapMetadata(userDescription),
    };
    final chunks = <String>[];
    final nonces = <Uint8List>[];
    final hashes = <Uint8List>[];
    final lazy = bytes.length > lazyThresholdBytes;
    final random = lazy ? Random.secure() : null;
    final seenNonces = <String>{};
    for (var offset = 0; offset < bytes.length; offset += selectedChunkSize) {
      final end = min(offset + selectedChunkSize, bytes.length);
      final plain = Uint8List.sublistView(bytes, offset, end);
      if (lazy) {
        late Uint8List nonce;
        do {
          nonce = Uint8List.fromList(
            List<int>.generate(12, (_) => random!.nextInt(256)),
          );
        } while (!seenNonces.add(b64urlEncode(nonce)));
        nonces.add(nonce);
        hashes.add(Uint8List.fromList((await Sha256().hash(plain)).bytes));
      } else {
        chunks.add(b64urlEncode(await aesGcmWrap(contentKey, plain)));
      }
    }
    final count = (bytes.length + selectedChunkSize - 1) ~/ selectedChunkSize;
    final manifest = <String, Object?>{
      'schema': 'vaultai.file.migrated.v1',
      'file_id': fileId,
      'file_size': bytes.length,
      'content_type': null,
      'chunk_size': selectedChunkSize,
      'chunk_count': count,
      'encrypted_metadata': encryptedMetadata,
    };
    return PreparedNewFileV2(
      fileId: fileId,
      totalBytes: bytes.length,
      chunkSize: selectedChunkSize,
      chunkCount: count,
      manifestCiphertext: b64urlEncode(
        await aesGcmWrap(metadataKey, utf8.encode(jsonEncode(manifest))),
      ),
      chunkCiphertexts: List<String>.unmodifiable(chunks),
      chunkNonces: List<Uint8List>.unmodifiable(nonces),
      chunkHashes: List<Uint8List>.unmodifiable(hashes),
    );
  }

  Future<bool> verifyReadback({
    required PreparedNewFileV2 prepared,
    required Uint8List originalBytes,
    required FileV2Get get,
  }) async {
    try {
      final reader = FileV2Reader(mvk: mvk, get: get);
      final manifest = await reader.readManifest(prepared.fileId);
      if (originalBytes.length != prepared.totalBytes ||
          manifest.totalBytes != prepared.totalBytes ||
          manifest.chunkSize != prepared.chunkSize ||
          manifest.chunkCount != prepared.chunkCount) {
        return false;
      }
      for (var index = 0; index < prepared.chunkCount; index++) {
        final plain = await reader.readChunk(manifest, index);
        final start = index * prepared.chunkSize;
        for (var offset = 0; offset < plain.length; offset++) {
          if (plain[offset] != originalBytes[start + offset]) return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }
}
