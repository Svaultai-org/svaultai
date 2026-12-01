// Build an exact approval packet only after a V2 file was decrypted locally.
// This service holds no media bytes and sends nothing to the network.

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

import 'file_v2_reader.dart';

const int maxPrivateAudioVideoBytes = 24000000;
const int maxPrivateAudioVideoQuestionBytes = 4096;
const int maxPrivateAudioVideoTranscriptBytes = 256 * 1024;

String? privateAudioVideoCanonicalMime(String? raw) {
  final mime = raw?.split(';').first.trim().toLowerCase() ?? '';
  return switch (mime) {
    'audio/mp3' => 'audio/mpeg',
    'audio/x-m4a' || 'audio/m4a' => 'audio/mp4',
    'audio/x-wav' || 'audio/wave' => 'audio/wav',
    'audio/x-flac' => 'audio/flac',
    'application/ogg' => 'audio/ogg',
    'audio/mpeg' ||
    'audio/mp4' ||
    'audio/wav' ||
    'audio/ogg' ||
    'audio/flac' ||
    'audio/webm' ||
    'video/mp4' =>
      mime,
    _ => null,
  };
}

typedef PrivateAVConfirm = Future<bool> Function(
  PrivateAudioVideoConsentPacket packet,
);
typedef PrivateAVTransport = Future<Map<String, dynamic>> Function(
  Map<String, Object> body,
);

class PrivateAudioVideoTranscript {
  final String text;
  final bool truncated;
  final String fileId;
  final String mediaKind;

  const PrivateAudioVideoTranscript({
    required this.text,
    required this.truncated,
    required this.fileId,
    required this.mediaKind,
  });
}

class PrivateAudioVideoConsentPacket {
  final String fileId;
  final String mediaKind;
  final String mimeType;
  final String question;
  final String byteSha256;
  final int sizeBytes;

  const PrivateAudioVideoConsentPacket({
    required this.fileId,
    required this.mediaKind,
    required this.mimeType,
    required this.question,
    required this.byteSha256,
    required this.sizeBytes,
  });

  String get approvalSha256 {
    // Must match vault_private_audio_video.PrivateAVPacket.approval_sha256.
    final canonical = jsonEncode(<String, Object>{
      'byte_sha256': byteSha256,
      'file_id': fileId,
      'media_kind': mediaKind,
      'mime_type': mimeType,
      'question': question,
      'size_bytes': sizeBytes,
    });
    return sha256.convert(utf8.encode(canonical)).toString();
  }

  Map<String, Object> get authorizeBody => <String, Object>{
        'file_id': fileId,
        'media_kind': mediaKind,
        'packet_sha256': approvalSha256,
      };

  Map<String, Object> uploadBody(Uint8List source, String approvalCode) {
    if (approvalCode.length != 32 ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(approvalCode) ||
        source.length != sizeBytes ||
        sha256.convert(source).toString() != byteSha256) {
      throw const FormatException('Private media or approval changed');
    }
    return <String, Object>{
      'file_id': fileId,
      'media_kind': mediaKind,
      'mime_type': mimeType,
      'question': question,
      'byte_sha256': byteSha256,
      'size_bytes': sizeBytes,
      'media_base64': base64Encode(source),
      'approval_code': approvalCode,
    };
  }
}

PrivateAudioVideoConsentPacket inspectPrivateAudioVideoDownload({
  required FileV2Download download,
  required String question,
}) {
  final manifest = download.manifest;
  final source = download.bytes;
  final fileId = manifest.fileId;
  if (!manifest.readyForUse ||
      manifest.totalBytes != source.length ||
      fileId.isEmpty ||
      fileId.length > 128 ||
      !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(fileId) ||
      source.length < 16 ||
      source.length > maxPrivateAudioVideoBytes ||
      question.isEmpty ||
      utf8.encode(question).length > maxPrivateAudioVideoQuestionBytes) {
    throw const FormatException('Private media is unavailable');
  }

  final mime = privateAudioVideoCanonicalMime(manifest.contentType) ?? '';
  final kind = switch (mime) {
    'audio/mpeg' ||
    'audio/mp4' ||
    'audio/wav' ||
    'audio/ogg' ||
    'audio/flac' ||
    'audio/webm' =>
      'audio',
    'video/mp4' => 'video',
    _ => '',
  };
  if (kind.isEmpty || !_hasExpectedSignature(source, mime)) {
    throw const FormatException('Private media format is unsupported');
  }
  return PrivateAudioVideoConsentPacket(
    fileId: fileId,
    mediaKind: kind,
    mimeType: mime,
    question: question,
    byteSha256: sha256.convert(source).toString(),
    sizeBytes: source.length,
  );
}

/// Decrypt and preview before calling this function. `confirm` must display
/// the selected file and say its bytes will be sent to OpenAI for this one
/// transcription. The decoded media buffer is cleared on every exit path.
/// Neither transport may cache requests or responses.
Future<PrivateAudioVideoTranscript?> transcribeAndClearPrivateAudioVideo({
  required FileV2Download download,
  required String question,
  required PrivateAVConfirm confirm,
  required PrivateAVTransport authorize,
  required PrivateAVTransport transcribe,
  required void Function() accessGuard,
}) async {
  final source = download.bytes;
  try {
    accessGuard();
    final packet = inspectPrivateAudioVideoDownload(
      download: download,
      question: question,
    );
    final approved = await confirm(packet);
    accessGuard();
    if (!approved) return null;

    // The authorize call contains only opaque IDs and a digest, never media.
    final authorization = await authorize(packet.authorizeBody);
    accessGuard();
    final code = authorization['code'];
    if (code is! String || !RegExp(r'^[a-f0-9]{32}$').hasMatch(code)) {
      throw const FormatException('Private media approval unavailable');
    }
    final result = await transcribe(packet.uploadBody(source, code));
    accessGuard();
    final text = result['transcript'];
    final truncated = result['truncated'];
    if (result['mode'] != 'private_audio_video' ||
        result['file_id'] != packet.fileId ||
        result['media_kind'] != packet.mediaKind ||
        result['byte_sha256'] != packet.byteSha256 ||
        text is! String ||
        text.trim().isEmpty ||
        utf8.encode(text).length > maxPrivateAudioVideoTranscriptBytes ||
        truncated is! bool) {
      throw const FormatException('Private media response changed');
    }
    return PrivateAudioVideoTranscript(
      text: text,
      truncated: truncated,
      fileId: packet.fileId,
      mediaKind: packet.mediaKind,
    );
  } finally {
    source.fillRange(0, source.length, 0);
  }
}

bool _hasExpectedSignature(Uint8List bytes, String mime) {
  switch (mime) {
    case 'audio/mpeg':
      return bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33 ||
          bytes[0] == 0xff && bytes[1] & 0xe0 == 0xe0;
    case 'audio/mp4':
    case 'video/mp4':
      return bytes[4] == 0x66 &&
          bytes[5] == 0x74 &&
          bytes[6] == 0x79 &&
          bytes[7] == 0x70;
    case 'audio/wav':
      return bytes[0] == 0x52 &&
          bytes[1] == 0x49 &&
          bytes[2] == 0x46 &&
          bytes[3] == 0x46 &&
          bytes[8] == 0x57 &&
          bytes[9] == 0x41 &&
          bytes[10] == 0x56 &&
          bytes[11] == 0x45;
    case 'audio/ogg':
      return bytes[0] == 0x4f &&
          bytes[1] == 0x67 &&
          bytes[2] == 0x67 &&
          bytes[3] == 0x53;
    case 'audio/flac':
      return bytes[0] == 0x66 &&
          bytes[1] == 0x4c &&
          bytes[2] == 0x61 &&
          bytes[3] == 0x43;
    case 'audio/webm':
      return bytes[0] == 0x1a &&
          bytes[1] == 0x45 &&
          bytes[2] == 0xdf &&
          bytes[3] == 0xa3;
    default:
      return false;
  }
}
