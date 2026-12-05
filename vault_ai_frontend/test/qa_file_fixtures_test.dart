import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/services/qa_file_fixtures.dart';

void main() {
  test('QA file hook is fail-closed in ordinary builds', () {
    expect(kEnableQaFileHook, isFalse);
    expect(buildQaFileFixtures, throwsStateError);
  });
}
