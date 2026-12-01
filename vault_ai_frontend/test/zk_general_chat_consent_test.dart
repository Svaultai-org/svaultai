import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/services/zk_general_chat_consent.dart';
import 'package:vault_ai_frontend/services/zk_private_chat.dart';

void main() {
  const history = [
    ZkGeneralChatTurn(role: 'user', content: 'What is encryption?'),
    ZkGeneralChatTurn(role: 'assistant', content: 'It protects data.'),
  ];
  const code = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

  test('cancel leaves text local and never authorizes or transmits', () async {
    var authorized = false;
    var transmitted = false;
    final packet = ZkGeneralChatPacket(
      message: 'Explain it again.',
      history: history,
    );
    await expectLater(
      sendApprovedGeneralChat(
        packet: packet,
        review: (shown) async {
          expect(shown.message, 'Explain it again.');
          expect(shown.history.map((turn) => turn.content), [
            'What is encryption?',
            'It protects data.',
          ]);
          return false;
        },
        authorize: (_) async {
          authorized = true;
          return code;
        },
        transmit: (_, __, ___) async {
          transmitted = true;
          return 'No';
        },
        accessGuard: () {},
      ),
      throwsA(isA<GeneralChatApprovalDeclined>()),
    );
    expect(authorized, isFalse);
    expect(transmitted, isFalse);
  });

  test('exact packet digest includes the current prompt and all history', () {
    final packet = ZkGeneralChatPacket(
      message: 'Hi 🌍',
      history: const [
        ZkGeneralChatTurn(role: 'user', content: 'Explain encryption.'),
      ],
    );
    expect(
      packet.digest,
      '5eb3cca63c4a6803d4e55928b9a69abcf2bbe16bc14509e85754b5de5e974661',
    );
    expect(
      ZkGeneralChatPacket(message: 'Hi 🌍', history: const []).digest,
      isNot(packet.digest),
    );
    expect(
      ZkGeneralChatPacket(message: 'Hi world', history: packet.history).digest,
      isNot(packet.digest),
    );
  });

  test(
    'approved general follow-up transmits only the previewed packet',
    () async {
      final packet = ZkGeneralChatPacket(
        message: 'Explain it again.',
        history: history,
      );
      var reviewed = false;
      var authorized = false;
      final answer = await sendApprovedGeneralChat(
        packet: packet,
        review: (shown) async {
          expect(shown, same(packet));
          reviewed = true;
          return true;
        },
        authorize: (digest) async {
          expect(reviewed, isTrue);
          expect(digest, packet.digest);
          authorized = true;
          return code;
        },
        transmit: (message, sentHistory, ticket) async {
          expect(authorized, isTrue);
          expect(message, packet.message);
          expect(sentHistory, packet.history);
          expect(ticket, code);
          return 'More detail.';
        },
        accessGuard: () {},
      );
      expect(answer, 'More detail.');
    },
  );

  test('vault lock after review stops authorization', () async {
    var current = true;
    var authorized = false;
    final packet = ZkGeneralChatPacket(
      message: 'What is encryption?',
      history: const [],
    );
    await expectLater(
      sendApprovedGeneralChat(
        packet: packet,
        review: (_) async {
          current = false;
          return true;
        },
        authorize: (_) async {
          authorized = true;
          return code;
        },
        transmit: (_, __, ___) async => 'No',
        accessGuard: () {
          if (!current) throw StateError('Vault locked');
        },
      ),
      throwsStateError,
    );
    expect(authorized, isFalse);
  });
}
