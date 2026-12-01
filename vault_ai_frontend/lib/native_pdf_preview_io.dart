import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:pdfrx/pdfrx.dart';

// Keep PDF parsing and rendering bounded on mobile devices. The AI action has
// its own, stricter 6 MB limit.
const int maxNativePdfPreviewBytes = 20 * 1024 * 1024;

bool nativePdfBytesEligible(Uint8List bytes) =>
    bytes.length >= 5 &&
    bytes.length <= maxNativePdfPreviewBytes &&
    bytes[0] == 0x25 && // %PDF-
    bytes[1] == 0x50 &&
    bytes[2] == 0x44 &&
    bytes[3] == 0x46 &&
    bytes[4] == 0x2d;

bool canPreviewNativePdf(Uint8List bytes) =>
    (Platform.isIOS || Platform.isAndroid) && nativePdfBytesEligible(bytes);

Widget buildNativePdfPreview({
  required Uint8List bytes,
  required String sourceName,
  required ValueChanged<bool> onLoadFinished,
}) {
  // PdfViewer.data -> PdfDocument.openData reads this Uint8List directly via
  // PDFium's memory/custom reader. Never use PdfViewer.file/uri: those can
  // write plaintext PDFs or fetch them over the network. Do not install a link
  // handler, so links embedded in a document cannot open external URLs.
  return PdfViewer.data(
    bytes,
    sourceName: sourceName,
    useProgressiveLoading: false,
    params: PdfViewerParams(
      onDocumentLoadFinished: (_, succeeded) {
        if (!succeeded) onLoadFinished(false);
      },
      onViewerReady: (_, __) => onLoadFinished(true),
      maxImageBytesCachedOnMemory: 32 * 1024 * 1024,
    ),
  );
}
