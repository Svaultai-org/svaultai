/// Per-turn approval for the exact general conversation sent to OpenAI.
/// The authorization request contains only a digest, never the conversation.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;

import 'zk_private_chat.dart';

class GeneralChatApprovalDeclined implements Exception {
  const GeneralChatApprovalDeclined();
}

class ZkGeneralChatPacket {
  final String message;
  final List<ZkGeneralChatTurn> history;

  ZkGeneralChatPacket({
    required this.message,
    required List<ZkGeneralChatTurn> history,
  }) : history = List<ZkGeneralChatTurn>.unmodifiable(history) {
    // Validate before showing a preview; no hidden fields or omitted turns.
    buildZkGeneralChatBody(message: message, history: this.history);
  }

  /// Match Python json.dumps(sort_keys=True, separators=(',', ':'),
  /// ensure_ascii=False) for the two-field general chat payload.
  String get digest {
    final canonical = <String, dynamic>{
      'history': [
        for (final turn in history)
          <String, String>{'content': turn.content, 'role': turn.role},
      ],
      'message': message,
    };
    return sha256.convert(utf8.encode(jsonEncode(canonical))).toString();
  }
}

/// A rejected dialog performs no authorization or provider request. Check
/// access after each await so locking or switching vaults aborts the send.
Future<String> sendApprovedGeneralChat({
  required ZkGeneralChatPacket packet,
  required Future<bool> Function(ZkGeneralChatPacket) review,
  required Future<String> Function(String digest) authorize,
  required Future<String> Function(
    String message,
    List<ZkGeneralChatTurn> history,
    String code,
  )
  transmit,
  required void Function() accessGuard,
}) async {
  accessGuard();
  final approved = await review(packet);
  accessGuard();
  if (!approved) throw const GeneralChatApprovalDeclined();
  final code = await authorize(packet.digest);
  accessGuard();
  if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(code)) {
    throw const FormatException('Invalid general chat approval');
  }
  final reply = await transmit(packet.message, packet.history, code);
  accessGuard();
  return reply;
}
