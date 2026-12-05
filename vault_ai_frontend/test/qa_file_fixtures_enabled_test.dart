@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/services/qa_file_fixtures.dart';

void main() {
  test(
    'enabled hook provides four bounded in-memory fixtures in one folder',
    () async {
      if (!kEnableQaFileHook) return;
      final result = buildQaFileFixtures();
      expect(result.rootFolderName, qaFixtureFolder);
      expect(result.files.map((f) => f.name), <String>[
        'QA-TEST-DOCUMENT.txt',
        'QA-TEST-PHOTO.png',
        'QA-TEST-VIDEO.mp4',
        'QA-TEST-AUDIO.wav',
      ]);
      for (final file in result.files) {
        expect(file.relativePath, '$qaFixtureFolder/${file.name}');
        expect(file.relativePath, isNot(contains('..')));
        final bytes = await file.readBytes();
        expect(bytes, isNotEmpty);
        expect(bytes.length, file.size);
        expect(file.size, lessThan(4096));
      }
    },
  );
}
