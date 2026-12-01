import 'dart:typed_data';

import 'package:flutter/widgets.dart';

bool canPreviewNativePdf(Uint8List bytes) => false;

Widget buildNativePdfPreview({
  required Uint8List bytes,
  required String sourceName,
  required ValueChanged<bool> onLoadFinished,
}) =>
    const SizedBox.shrink();
