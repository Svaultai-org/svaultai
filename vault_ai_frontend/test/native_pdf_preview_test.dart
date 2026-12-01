import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:vault_ai_frontend/native_pdf_preview_io.dart';

void main() {
  test('native preview accepts only bounded PDF bytes', () {
    final valid = Uint8List.fromList('%PDF-1.7\n'.codeUnits);
    expect(nativePdfBytesEligible(valid), isTrue);
    expect(
        nativePdfBytesEligible(Uint8List.fromList('hello'.codeUnits)), isFalse);
    expect(
        nativePdfBytesEligible(Uint8List.fromList('%PDF'.codeUnits)), isFalse);
    expect(
      nativePdfBytesEligible(Uint8List(maxNativePdfPreviewBytes + 1)
        ..setRange(0, 5, '%PDF-'.codeUnits)),
      isFalse,
    );
  });

  test('native viewer receives the exact selected in-memory PDF bytes', () {
    final selectedBytes = Uint8List.fromList('%PDF-1.7\n'.codeUnits);
    final viewer = buildNativePdfPreview(
      bytes: selectedBytes,
      sourceName: 'selected-file-preview',
      onLoadFinished: (_) {},
    );
    expect(viewer, isA<PdfViewer>());
    final ref = (viewer as PdfViewer).documentRef;
    expect(ref, isA<PdfDocumentRefData>());
    expect(identical((ref as PdfDocumentRefData).data, selectedBytes), isTrue);
  });
}
