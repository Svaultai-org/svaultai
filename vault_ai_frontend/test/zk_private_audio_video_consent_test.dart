import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/services/file_v2_reader.dart';
import 'package:vault_ai_frontend/services/zk_private_audio_video_consent.dart';

FileV2Download syntheticDownload(Uint8List bytes,
    {String mime = 'audio/mpeg'}) {
  return FileV2Download(
    manifest: FileV2Manifest(
      fileId: 'synthetic-file-1',
      totalBytes: bytes.length,
      chunkSize: 1024,
      chunkCount: 1,
      fileName: 'private-name.mp3',
      savedName: null,
      contentType: mime,
      assetType: null,
      detectedType: null,
      detectedService: null,
      retired: false,
      readyForUse: true,
    ),
    bytes: bytes,
  );
}

void main() {
  test('common recording MIME aliases canonicalize before approval', () {
    expect(privateAudioVideoCanonicalMime('audio/x-m4a; codecs=mp4a.40.2'),
        'audio/mp4');
    expect(privateAudioVideoCanonicalMime('audio/mp3'), 'audio/mpeg');
    expect(privateAudioVideoCanonicalMime('application/ogg'), 'audio/ogg');
    expect(privateAudioVideoCanonicalMime('video/quicktime'), isNull);
  });

  test('audio packet matches server canonical digest and contains no name', () {
    final bytes =
        Uint8List.fromList(<int>[0x49, 0x44, 0x33, ...List<int>.filled(20, 0)]);
    final packet = inspectPrivateAudioVideoDownload(
      download: syntheticDownload(bytes),
      question: 'What is said?',
    );
    expect(packet.approvalSha256,
        '8851cc84c59ca9b76e3c5e6834bb34724d65b551c31fb6e461444e0d8077ab4a');
    final unicodePacket = inspectPrivateAudioVideoDownload(
      download: syntheticDownload(bytes),
      question: 'Find café 🎵',
    );
    expect(unicodePacket.approvalSha256,
        '0624c6f144bc595a1ebda926c434096efe84ca24c28d787358fa1c0ebc924d00');
    expect(packet.authorizeBody.keys,
        containsAll(<String>['file_id', 'media_kind', 'packet_sha256']));
    expect(packet.authorizeBody.values, isNot(contains('private-name.mp3')));
    final upload = packet.uploadBody(bytes, 'a' * 32);
    expect(upload.keys, isNot(contains('file_name')));
    expect(upload.keys, isNot(contains('pin')));
  });

  test('changed bytes cannot use a one-use approval code', () {
    final bytes =
        Uint8List.fromList(<int>[0x49, 0x44, 0x33, ...List<int>.filled(20, 0)]);
    final packet = inspectPrivateAudioVideoDownload(
      download: syntheticDownload(bytes),
      question: 'What is said?',
    );
    bytes[19] = 1;
    expect(() => packet.uploadBody(bytes, 'a' * 32), throwsFormatException);
  });

  test('unsupported or mislabelled media fails before upload', () {
    final bytes =
        Uint8List.fromList(<int>[0x49, 0x44, 0x33, ...List<int>.filled(20, 0)]);
    expect(
      () => inspectPrivateAudioVideoDownload(
        download: syntheticDownload(bytes, mime: 'video/mp4'),
        question: 'What is said?',
      ),
      throwsFormatException,
    );
  });

  test('declining consent sends no request and clears decrypted bytes',
      () async {
    final bytes =
        Uint8List.fromList(<int>[0x49, 0x44, 0x33, ...List<int>.filled(20, 0)]);
    var networkCalls = 0;
    final result = await transcribeAndClearPrivateAudioVideo(
      download: syntheticDownload(bytes),
      question: 'What is said?',
      confirm: (_) async => false,
      accessGuard: () {},
      authorize: (_) async {
        networkCalls++;
        return <String, dynamic>{};
      },
      transcribe: (_) async {
        networkCalls++;
        return <String, dynamic>{};
      },
    );
    expect(result, isNull);
    expect(networkCalls, 0);
    expect(bytes.every((byte) => byte == 0), isTrue);
  });

  test('approved upload binds exact bytes and clears them after reply',
      () async {
    final bytes =
        Uint8List.fromList(<int>[0x49, 0x44, 0x33, ...List<int>.filled(20, 0)]);
    final originalDigest = inspectPrivateAudioVideoDownload(
      download: syntheticDownload(bytes),
      question: 'What is said?',
    ).byteSha256;
    var authorized = false;
    final result = await transcribeAndClearPrivateAudioVideo(
      download: syntheticDownload(bytes),
      question: 'What is said?',
      confirm: (_) async => true,
      accessGuard: () {},
      authorize: (body) async {
        expect(body.keys, isNot(contains('media_base64')));
        authorized = true;
        return <String, dynamic>{'code': 'a' * 32};
      },
      transcribe: (body) async {
        expect(authorized, isTrue);
        expect(body['byte_sha256'], originalDigest);
        expect(body.keys, isNot(contains('pin')));
        return <String, dynamic>{
          'mode': 'private_audio_video',
          'file_id': 'synthetic-file-1',
          'media_kind': 'audio',
          'byte_sha256': originalDigest,
          'transcript': 'synthetic spoken words',
          'truncated': false,
        };
      },
    );
    expect(result!.text, 'synthetic spoken words');
    expect(bytes.every((byte) => byte == 0), isTrue);
  });

  test('session change after consent prevents authorization', () async {
    final bytes =
        Uint8List.fromList(<int>[0x49, 0x44, 0x33, ...List<int>.filled(20, 0)]);
    var current = true;
    var sent = 0;
    await expectLater(
      transcribeAndClearPrivateAudioVideo(
        download: syntheticDownload(bytes),
        question: 'What is said?',
        confirm: (_) async {
          current = false;
          return true;
        },
        accessGuard: () {
          if (!current) throw StateError('session changed');
        },
        authorize: (_) async {
          sent++;
          return <String, dynamic>{'code': 'a' * 32};
        },
        transcribe: (_) async {
          sent++;
          return <String, dynamic>{};
        },
      ),
      throwsStateError,
    );
    expect(sent, 0);
    expect(bytes.every((byte) => byte == 0), isTrue);
  });
}
