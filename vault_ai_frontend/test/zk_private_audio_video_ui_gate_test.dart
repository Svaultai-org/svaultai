import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/main.dart' show kEnableZkPrivateAudioVideo;

void main() {
  test('private recording transcription UI stays off in ordinary builds', () {
    expect(kEnableZkPrivateAudioVideo, isFalse);
  }, skip: kEnableZkPrivateAudioVideo);
}
