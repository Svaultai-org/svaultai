import 'dart:convert';
import 'dart:typed_data';

import 'folder_picker.dart';

/// Compile-time kill switch for the headless file/folder QA injector.
///
/// Release and store builds do not set this define, so the injector is removed
/// by tree shaking. QA builds opt in with:
/// `--dart-define=SVAULTAI_QA_FILE_HOOK=true`.
const bool kEnableQaFileHook = bool.fromEnvironment(
  'SVAULTAI_QA_FILE_HOOK',
  defaultValue: false,
);

const String qaFixtureFolder = 'QA-TEST-FOLDER';

/// In-memory, synthetic fixtures. No local path is accepted or opened.
/// They enter the same attachment, MVK encryption, upload, and verification
/// pipeline as picker-selected files.
FolderPickResult buildQaFileFixtures() {
  if (!kEnableQaFileHook) {
    throw StateError('QA file hook is disabled in this build');
  }

  final fixtures = <({String name, String mime, Uint8List bytes})>[
    (
      name: 'QA-TEST-DOCUMENT.txt',
      mime: 'text/plain',
      bytes: Uint8List.fromList(
        utf8.encode(
          'QA-TEST fixture. The verification phrase is cobalt lighthouse.\n',
        ),
      ),
    ),
    (
      name: 'QA-TEST-PHOTO.png',
      mime: 'image/png',
      bytes: base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwC'
        'AAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      ),
    ),
    (name: 'QA-TEST-VIDEO.mp4', mime: 'video/mp4', bytes: _minimalMp4()),
    (name: 'QA-TEST-AUDIO.wav', mime: 'audio/wav', bytes: _silentWav()),
  ];

  return FolderPickResult(
    rootFolderName: qaFixtureFolder,
    files: [
      for (final fixture in fixtures)
        PickedFolderFile(
          name: fixture.name,
          relativePath: '$qaFixtureFolder/${fixture.name}',
          size: fixture.bytes.length,
          mimeType: fixture.mime,
          readBytes: () async => Uint8List.fromList(fixture.bytes),
        ),
    ],
  );
}

Uint8List _silentWav() {
  const sampleRate = 8000;
  const sampleCount = 800;
  const dataBytes = sampleCount * 2;
  final out = ByteData(44 + dataBytes);
  void ascii(int offset, String value) {
    for (var i = 0; i < value.length; i++) {
      out.setUint8(offset + i, value.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  out.setUint32(4, 36 + dataBytes, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  out.setUint32(16, 16, Endian.little);
  out.setUint16(20, 1, Endian.little);
  out.setUint16(22, 1, Endian.little);
  out.setUint32(24, sampleRate, Endian.little);
  out.setUint32(28, sampleRate * 2, Endian.little);
  out.setUint16(32, 2, Endian.little);
  out.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  out.setUint32(40, dataBytes, Endian.little);
  return out.buffer.asUint8List();
}

// Small ISO-BMFF fixture used to verify encrypted upload/download and the
// preview error boundary without relying on a filesystem or network asset.
Uint8List _minimalMp4() => Uint8List.fromList(<int>[
  0,
  0,
  0,
  24,
  0x66,
  0x74,
  0x79,
  0x70,
  0x69,
  0x73,
  0x6f,
  0x6d,
  0,
  0,
  2,
  0,
  0x69,
  0x73,
  0x6f,
  0x6d,
  0x69,
  0x73,
  0x6f,
  0x32,
  0,
  0,
  0,
  8,
  0x66,
  0x72,
  0x65,
  0x65,
  0,
  0,
  0,
  8,
  0x6d,
  0x64,
  0x61,
  0x74,
]);
