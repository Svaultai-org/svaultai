import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:vault_ai_frontend/services/zk_private_chat.dart';
import 'package:vault_ai_frontend/services/zk_private_visual_colors.dart';

Uint8List _png(int r, int g, int b) {
  final image = img.Image(width: 32, height: 32);
  for (var y = 0; y < 32; y++) {
    for (var x = 0; x < 32; x++) {
      image.setPixelRgb(x, y, r, g, b);
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}

void main() {
  test('accepts only image color requests, not object or scene claims', () {
    expect(ZkVisualColorQuery.tryParse('Find my red photo')?.colors, {'red'});
    expect(
      ZkVisualColorQuery.tryParse('Show the black and white picture')?.colors,
      {'black', 'white'},
    );
    expect(ZkVisualColorQuery.tryParse('Find my photo in red clothes'), isNull);
    expect(ZkVisualColorQuery.tryParse('Find my video at the beach'), isNull);
  });

  test('classifies bounded local pixels and rejects unsupported media', () {
    expect(
      ZkPrivateVisualColors.analyze(_png(255, 0, 0), mimeType: 'image/png'),
      {'red'},
    );
    expect(
      ZkPrivateVisualColors.analyze(_png(0, 0, 0), mimeType: 'image/png'),
      {'black'},
    );
    final jpegImage = img.Image(width: 32, height: 32);
    for (var y = 0; y < 32; y++) {
      for (var x = 0; x < 32; x++) {
        jpegImage.setPixelRgb(x, y, 255, 0, 0);
      }
    }
    expect(
      ZkPrivateVisualColors.analyze(
        Uint8List.fromList(img.encodeJpg(jpegImage)),
        mimeType: 'image/jpeg',
      ),
      {'red'},
    );
    expect(
      ZkPrivateVisualColors.analyze(_png(255, 0, 0), mimeType: 'image/heic'),
      isNull,
    );
    expect(
      ZkPrivateVisualColors.analyze(
        Uint8List(ZkPrivateVisualColors.maxEncodedBytes + 1),
        mimeType: 'image/png',
      ),
      isNull,
    );
  });

  test('worker analysis returns the same bounded pixel colors', () async {
    final photo = _png(255, 0, 0);
    expect(
      await ZkPrivateVisualColors.analyzeOffUi(
        photo,
        mimeType: 'image/png',
      ),
      {'red'},
    );
  });

  test('color lookup uses analyzed pixels, not a misleading file name', () {
    const files = [
      ZkLocalChatRecord(
        kind: ZkLocalChatKind.file,
        id: 'red-pixels',
        title: 'blue.jpg',
        mediaKind: ZkLocalMediaKind.photo,
        visualAnalyzed: true,
        visualColors: {'red'},
      ),
      ZkLocalChatRecord(
        kind: ZkLocalChatKind.file,
        id: 'blue-pixels',
        title: 'red.jpg',
        mediaKind: ZkLocalMediaKind.photo,
        visualAnalyzed: true,
        visualColors: {'blue'},
      ),
    ];
    final result = ZkLocalChatRouter.resolve(
      prompt: 'Find my red photo',
      savedItems: const [],
      files: files,
    );
    expect(result.selection?.id, 'red-pixels');
    expect(result.maySendToGeneralAi, isFalse);
  });
}
