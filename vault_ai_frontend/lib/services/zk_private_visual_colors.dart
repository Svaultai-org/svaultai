/// Bounded, local pixel-color lookup for verified private JPEG/PNG files.
///
/// This deliberately recognizes broad colors only. It must not be described
/// as object, person, clothing, or scene recognition.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:image/image.dart' as img;

Set<String>? _analyzeVisualColors((Uint8List, String?) input) =>
    ZkPrivateVisualColors.analyze(input.$1, mimeType: input.$2);

class ZkVisualColorQuery {
  static final RegExp _word = RegExp(r'[a-z0-9]+');
  static const Set<String> _colors = {
    'red',
    'orange',
    'yellow',
    'green',
    'blue',
    'purple',
    'pink',
    'brown',
    'black',
    'white',
    'gray',
  };
  static const Set<String> _otherWords = {
    'a',
    'an',
    'and',
    'color',
    'colored',
    'colour',
    'coloured',
    'find',
    'for',
    'from',
    'image',
    'in',
    'is',
    'look',
    'me',
    'mine',
    'mostly',
    'my',
    'of',
    'open',
    'photo',
    'photos',
    'picture',
    'pictures',
    'predominantly',
    'search',
    'show',
    'the',
    'this',
    'to',
    'vault',
    'with',
  };

  final Set<String> colors;
  const ZkVisualColorQuery._(this.colors);

  /// Accept only a color-only image request. A phrase such as "red shirt" or
  /// "beach at sunset" needs object/scene understanding and is not handled.
  static ZkVisualColorQuery? tryParse(String prompt) {
    final words = _word
        .allMatches(prompt.toLowerCase())
        .map((match) => match.group(0)!)
        .toList(growable: false);
    if (!words.any(
      (word) => const {
        'photo',
        'photos',
        'picture',
        'pictures',
        'image',
      }.contains(word),
    )) {
      return null;
    }
    final colors = <String>{};
    for (final word in words) {
      final normalized = word == 'grey' ? 'gray' : word;
      if (_colors.contains(normalized)) {
        colors.add(normalized);
      } else if (!_otherWords.contains(word)) {
        return null;
      }
    }
    return colors.isEmpty
        ? null
        : ZkVisualColorQuery._(Set.unmodifiable(colors));
  }
}

class ZkPrivateVisualColors {
  static const int maxEncodedBytes = 2 * 1024 * 1024;
  static const int maxDecodedPixels = 4 * 1024 * 1024;
  static const int maxSampledPixels = 4096;

  /// Decode on a worker isolate on native devices so large supported photos
  /// do not block the chat UI. Flutter's compute handles web separately.
  static Future<Set<String>?> analyzeOffUi(
    Uint8List bytes, {
    required String? mimeType,
  }) =>
      compute(_analyzeVisualColors, (bytes, mimeType));

  /// Returns null for formats or sizes that cannot be analyzed within the
  /// limits. The caller owns and clears [bytes] after this returns.
  static Set<String>? analyze(Uint8List bytes, {required String? mimeType}) {
    if (bytes.isEmpty || bytes.length > maxEncodedBytes) return null;
    final mime = (mimeType ?? '').toLowerCase();
    final img.Decoder decoder;
    if (mime == 'image/jpeg' || mime == 'image/jpg') {
      decoder = img.JpegDecoder();
    } else if (mime == 'image/png') {
      decoder = img.PngDecoder();
    } else {
      return null;
    }
    try {
      final info = decoder.startDecode(bytes);
      if (info == null ||
          info.width < 1 ||
          info.height < 1 ||
          info.width > maxDecodedPixels ~/ info.height) {
        return null;
      }
      final picture = decoder.decodeFrame(0);
      if (picture == null) return null;
      final stride = math.max(
        1,
        math.sqrt((picture.width * picture.height) / maxSampledPixels).ceil(),
      );
      final counts = <String, int>{};
      var sampled = 0;
      for (var y = 0; y < picture.height; y += stride) {
        for (var x = 0; x < picture.width; x += stride) {
          final pixel = picture.getPixel(x, y);
          if (pixel.aNormalized < 0.5) continue;
          final color = _colorName(
            (pixel.rNormalized * 255).round(),
            (pixel.gNormalized * 255).round(),
            (pixel.bNormalized * 255).round(),
          );
          counts[color] = (counts[color] ?? 0) + 1;
          sampled++;
        }
      }
      if (sampled == 0) return const {};
      final minimum = math.max(4, (sampled * 0.20).ceil());
      return Set.unmodifiable(
        counts.entries
            .where((entry) => entry.value >= minimum)
            .map((entry) => entry.key),
      );
    } catch (_) {
      return null;
    }
  }

  static String _colorName(int r, int g, int b) {
    final high = math.max(r, math.max(g, b));
    final low = math.min(r, math.min(g, b));
    final difference = high - low;
    if (high < 50) return 'black';
    if (low > 215 && difference < 35) return 'white';
    if (difference < 30) return 'gray';

    double hue;
    if (high == r) {
      hue = (g - b) / difference;
    } else if (high == g) {
      hue = 2 + (b - r) / difference;
    } else {
      hue = 4 + (r - g) / difference;
    }
    hue = (hue * 60 + 360) % 360;
    if (hue < 15 || hue >= 345) return 'red';
    if (hue < 45) return high < 170 ? 'brown' : 'orange';
    if (hue < 70) return 'yellow';
    if (hue < 165) return 'green';
    if (hue < 255) return 'blue';
    if (hue < 295) return 'purple';
    return 'pink';
  }
}
