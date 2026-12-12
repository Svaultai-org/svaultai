import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/services/file_v2_reader.dart';
import 'package:vault_ai_frontend/services/file_v2_writer.dart';
import 'package:vault_ai_frontend/services/vault_key_hierarchy.dart';

void main() {
  final mvk = SecretKey(List<int>.filled(32, 47));
  final writer = FileV2Writer(mvk);

  test('new private file is encrypted, read back and verified before publish',
      () async {
    final id = FileV2Writer.newFileId();
    final bytes = Uint8List.fromList(utf8.encode('synthetic private bytes'));
    final prepared = await writer.prepare(
      fileId: id,
      fileName: 'private-note.txt',
      contentType: 'text/plain',
      userDescription: 'My garden notes from Sunday',
      bytes: bytes,
      chunkSize: 7,
    );
    expect(prepared.toManifestBody()['migrating_legacy'], false);
    expect(prepared.toManifestBody().toString(), isNot(contains('private-note')));
    expect(prepared.toManifestBody().toString(),
        isNot(contains('My garden notes from Sunday')));
    expect(prepared.toManifestBody().toString(), isNot(contains('synthetic private bytes')));
    expect(prepared.chunkCiphertexts.join(''), isNot(contains('synthetic private bytes')));

    Future<Map<String, dynamic>> get(String path) async {
      if (path.endsWith('/manifest')) {
        return <String, dynamic>{
          ...prepared.toManifestBody(),
          'lifecycle_state': 'file_v2_written',
          'verification_state': 'not_verified',
        };
      }
      final index = int.parse(path.split('/').last);
      return <String, dynamic>{
        ...prepared.chunkBody(index),
      };
    }

    expect(await writer.verifyReadback(
      prepared: prepared,
      originalBytes: bytes,
      get: get,
    ), isTrue);
    final opened = await FileV2Reader(mvk: mvk, get: get).download(id);
    expect(opened.manifest.displayName, 'private-note.txt');
    expect(opened.manifest.contentType, 'text/plain');
    expect(opened.manifest.userDescription, 'My garden notes from Sunday');
    expect(opened.bytes, bytes);
    expect(await writer.verifyReadback(
      prepared: prepared,
      originalBytes: Uint8List.fromList(utf8.encode('different')),
      get: get,
    ), isFalse);
  });

  test('oversized private description is rejected before upload', () async {
    await expectLater(
      writer.prepare(
        fileId: FileV2Writer.newFileId(),
        fileName: 'notes.txt',
        userDescription: 'x' * 8193,
        bytes: Uint8List(0),
      ),
      throwsFormatException,
    );
  });

  test('corrupt server readback blocks publish',
      () async {
    final id = FileV2Writer.newFileId();
    final bytes = Uint8List.fromList([1, 2, 3]);
    final prepared = await writer.prepare(
      fileId: id,
      fileName: 'tiny.bin',
      bytes: bytes,
    );
    expect(await writer.verifyReadback(
      prepared: prepared,
      originalBytes: bytes,
      get: (path) async => <String, dynamic>{
        'file_id': id,
        'crypto_version': 'client_mvk_v2',
        'manifest_ciphertext': 'invalid',
        'total_bytes': 3,
        'chunk_size': FileV2Writer.defaultChunkSize,
        'chunk_count': 1,
      },
    ), isFalse);
  });

  test('large-file mode keeps only nonces and hashes and retries exactly',
      () async {
    final id = FileV2Writer.newFileId();
    final bytes = Uint8List.fromList(
      List<int>.generate(3073, (index) => index & 255),
    );
    final prepared = await writer.prepare(
      fileId: id,
      fileName: 'large.bin',
      bytes: bytes,
      chunkSize: 1024,
      lazyThresholdBytes: 1024,
    );
    expect(prepared.chunkCount, 4);
    expect(prepared.chunkCiphertexts, isEmpty);
    final contentKey = await VaultKeyHierarchy(mvk).fileContentKey();
    final first = await prepared.chunkBodyForBytes(0, bytes, contentKey);
    expect(await prepared.chunkBodyForBytes(0, bytes, contentKey), first);
    Future<Map<String, dynamic>> get(String path) async =>
        path.endsWith('/manifest')
            ? <String, dynamic>{
                ...prepared.toManifestBody(),
                'lifecycle_state': 'file_v2_written',
                'verification_state': 'not_verified',
              }
            : await prepared.chunkBodyForBytes(
                int.parse(path.split('/').last), bytes, contentKey,
              );
    expect(await writer.verifyReadback(
      prepared: prepared, originalBytes: bytes, get: get,
    ), isTrue);
    final opened = await FileV2Reader(mvk: mvk, get: get).download(id);
    expect(opened.bytes, bytes);

    final changed = Uint8List.fromList(bytes);
    changed[0] ^= 1;
    await expectLater(
      prepared.chunkBodyForBytes(0, changed, contentKey),
      throwsStateError,
    );
  });

  test('one MiB upload uses two body-limit-safe chunks', () async {
    final prepared = await writer.prepare(
      fileId: FileV2Writer.newFileId(),
      fileName: 'one-mib.bin',
      bytes: Uint8List(1024 * 1024),
    );
    expect(prepared.chunkSize, 512 * 1024);
    expect(prepared.chunkCount, 2);
  });

  test('a file above the old 64 MiB cap uses bounded 1 MiB chunks',
      () async {
    final bytes = Uint8List(65 * 1024 * 1024);
    bytes[0] = 17;
    bytes[bytes.length - 1] = 29;
    final prepared = await writer.prepare(
      fileId: FileV2Writer.newFileId(),
      fileName: 'large-qa.bin',
      bytes: bytes,
    );
    expect(prepared.chunkSize, 1024 * 1024);
    expect(prepared.chunkCount, 65);
    expect(prepared.chunkCiphertexts, isEmpty);
    final key = await VaultKeyHierarchy(mvk).fileContentKey();
    final first = await prepared.chunkBodyForBytes(0, bytes, key);
    final last = await prepared.chunkBodyForBytes(64, bytes, key);
    expect(first['ciphertext'], isA<String>());
    expect(last['ciphertext'], isA<String>());
    expect(prepared.toManifestBody()['chunk_count'], 65);
  });

  test('new folder path is encrypted and restored only on the client',
      () async {
    final id = FileV2Writer.newFileId();
    final bytes = Uint8List.fromList(<int>[1, 2, 3]);
    final prepared = await writer.prepare(
      fileId: id,
      fileName: 'photo.jpg',
      relativePath: r'Family\Trips\photo.jpg',
      bytes: bytes,
    );
    expect(prepared.toManifestBody().toString(), isNot(contains('Family')));
    expect(prepared.toManifestBody().toString(), isNot(contains('photo.jpg')));
    Future<Map<String, dynamic>> get(String path) async =>
        path.endsWith('/manifest')
            ? <String, dynamic>{
                ...prepared.toManifestBody(),
                'lifecycle_state': 'client_v2_ready',
                'verification_state': 'client_verified',
              }
            : prepared.chunkBody(int.parse(path.split('/').last));
    final opened = await FileV2Reader(mvk: mvk, get: get).download(id);
    expect(opened.manifest.relativePath, 'Family/Trips/photo.jpg');
    expect(opened.bytes, bytes);

    await expectLater(writer.prepare(
      fileId: FileV2Writer.newFileId(),
      fileName: 'photo.jpg',
      relativePath: '../photo.jpg',
      bytes: bytes,
    ), throwsFormatException);
  });
}
