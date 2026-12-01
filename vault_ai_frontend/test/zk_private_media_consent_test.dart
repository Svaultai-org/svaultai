import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/services/zk_private_media_consent.dart';

ZkPrivateMediaPacket _packet({
  String question = 'What is shown?',
  List<int> bytes = const [115, 121, 110, 116, 104, 101, 116, 105, 99],
}) =>
    ZkPrivateMediaPacket(
      fileId: 'file-1',
      fileName: 'Synthetic image.png',
      mediaKind: 'image',
      mimeType: 'image/png',
      question: question,
      bytes: Uint8List.fromList(bytes),
    );

void main() {
  test('canonical packet digest matches Python and binds question and bytes',
      () {
    final packet = _packet();
    expect(packet.packetSha256,
        '2bce863ee6a972917b6c21f8b336a430a6100b7a80e99b2a19af9872dd5d67db');
    expect(
        _packet(question: 'Changed').packetSha256, isNot(packet.packetSha256));
    expect(_packet(bytes: [1]).packetSha256, isNot(packet.packetSha256));
    final copy = packet.bytes;
    copy[0] = 0;
    expect(packet.packetSha256,
        '2bce863ee6a972917b6c21f8b336a430a6100b7a80e99b2a19af9872dd5d67db');
  });

  test('decline never authorizes or transmits', () async {
    var authorizations = 0;
    var transmissions = 0;
    await expectLater(
      sendApprovedPrivateMedia(
        packet: _packet(),
        review: (_) async => false,
        freshProof: () async {
          fail('Decline must not request OPAQUE proof');
        },
        authorize: (_, __, ___, ____) async {
          authorizations++;
          return 'a' * 32;
        },
        transmit: (_, __) async {
          transmissions++;
          return 'answer';
        },
        accessGuard: () {},
      ),
      throwsA(isA<PrivateMediaApprovalDeclined>()),
    );
    expect(authorizations, 0);
    expect(transmissions, 0);
  });

  test('session change after approval prevents media transmission', () async {
    var current = true;
    var transmitted = false;
    await expectLater(
      sendApprovedPrivateMedia(
        packet: _packet(),
        review: (_) async => true,
        freshProof: () async => 'opaque-proof-1',
        authorize: (_, __, ___, ____) async {
          current = false;
          return 'a' * 32;
        },
        transmit: (_, __) async {
          transmitted = true;
          return 'answer';
        },
        accessGuard: () {
          if (!current) throw StateError('session changed');
        },
      ),
      throwsStateError,
    );
    expect(transmitted, false);
  });

  test('fresh proof follows consent and reaches only authorization', () async {
    final calls = <String>[];
    final result = await sendApprovedPrivateMedia(
      packet: _packet(),
      review: (_) async {
        calls.add('review');
        return true;
      },
      freshProof: () async {
        calls.add('proof');
        return 'opaque-proof-1';
      },
      authorize: (id, kind, digest, proof) async {
        calls.add('authorize');
        expect(proof, 'opaque-proof-1');
        return 'a' * 32;
      },
      transmit: (_, __) async {
        calls.add('transmit');
        return 'answer';
      },
      accessGuard: () {},
    );
    expect(result, 'answer');
    expect(calls, ['review', 'proof', 'authorize', 'transmit']);
  });
}
