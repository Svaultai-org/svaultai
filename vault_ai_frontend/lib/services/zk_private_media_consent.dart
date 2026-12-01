/// Exact, per-file consent for locally decrypted image/PDF analysis.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

class PrivateMediaApprovalDeclined implements Exception {
  const PrivateMediaApprovalDeclined();
}

class ZkPrivateMediaPacket {
  final String fileId;
  final String fileName; // Local preview only; never included in API requests.
  final String mediaKind;
  final String mimeType;
  final String question;
  final Uint8List _bytes;
  late final String byteSha256 = sha256.convert(_bytes).toString();
  late final String packetSha256 = sha256
      .convert(utf8.encode(jsonEncode({
        'byte_sha256': byteSha256,
        'file_id': fileId,
        'media_kind': mediaKind,
        'mime_type': mimeType,
        'question': question,
        'size_bytes': _bytes.length,
      })))
      .toString();

  ZkPrivateMediaPacket({
    required this.fileId,
    required this.fileName,
    required this.mediaKind,
    required this.mimeType,
    required this.question,
    required Uint8List bytes,
  }) : _bytes = Uint8List.fromList(bytes) {
    if (fileId.isEmpty ||
        fileId.length > 128 ||
        !RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(fileId) ||
        question.trim().isEmpty ||
        question.length > 500 ||
        question.contains('\r') ||
        question.contains('\n') ||
        bytes.isEmpty ||
        bytes.length > 6 * 1024 * 1024 ||
        !((mediaKind == 'image' &&
                {'image/jpeg', 'image/png', 'image/webp'}.contains(mimeType)) ||
            (mediaKind == 'pdf' && mimeType == 'application/pdf'))) {
      throw const FormatException('Private media is unavailable for analysis');
    }
  }

  int get sizeBytes => _bytes.length;
  Uint8List get bytes => Uint8List.fromList(_bytes);
}

/// The review must run before authorization; neither call happens on decline.
Future<String> sendApprovedPrivateMedia({
  required ZkPrivateMediaPacket packet,
  required Future<bool> Function(ZkPrivateMediaPacket) review,
  required Future<String> Function() freshProof,
  required Future<String> Function(
          String fileId, String mediaKind, String packetSha256,
          String zkProofToken)
      authorize,
  required Future<String> Function(ZkPrivateMediaPacket packet, String code)
      transmit,
  required void Function() accessGuard,
}) async {
  accessGuard();
  final approved = await review(packet);
  accessGuard();
  if (!approved) throw const PrivateMediaApprovalDeclined();
  final proof = await freshProof();
  accessGuard();
  if (proof.isEmpty) {
    throw const FormatException('Fresh vault verification is required');
  }
  final code = await authorize(
    packet.fileId,
    packet.mediaKind,
    packet.packetSha256,
    proof,
  );
  accessGuard();
  if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(code)) {
    throw const FormatException('Invalid private media approval');
  }
  final answer = await transmit(packet, code);
  accessGuard();
  return answer;
}
