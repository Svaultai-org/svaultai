import 'dart:typed_data';
import 'package:vault_ai_frontend/api_client.dart' show PrivateUploadWriteQueue;
import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/services/upload_queue.dart';
import 'package:vault_ai_frontend/services/zk_private_chat.dart';

void main() {
  test('overlapping uploads serialize writes and release on failure', () async {
    final queue = PrivateUploadWriteQueue();
    final calls = <int>[];
    final a = queue.run<void>(() async {
      calls.add(1);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      calls.add(2);
      throw StateError('simulated failure');
    });
    final b = queue.run(() async => calls.add(3));
    await expectLater(a, throwsStateError);
    await b;
    expect(calls, [1, 2, 3]);
  });
  test('file inventory intent excludes actions and named lookups', () {
    for (final s in [
      'List my files',
      'What files do I have?',
      'Show me all my uploaded files.',
      'list files'
    ]) {
      expect(isPrivateFileListRequest(s), isTrue, reason: s);
    }
    for (final s in [
      'delete my files',
      'list my saved logins',
      'find my file blue.png',
      'list my files then send them'
    ]) {
      expect(isPrivateFileListRequest(s), isFalse, reason: s);
    }
  });
  test(
      'content ranks phrases before related topics without metadata or login matches',
      () {
    final files = [
      for (final i in [0, 1, 2, 3, 4])
        ZkLocalChatRecord(
            kind: i == 3 ? ZkLocalChatKind.savedItem : ZkLocalChatKind.file,
            id: '$i',
            title: 'car insurance',
            requiresLegacyProof: i == 4,
            readableText: [
              'vehicle insurance',
              'car insurance',
              'car',
              'car insurance',
              'car insurance'
            ][i]),
    ];
    expect(privateTextMatches('car insurance', files).map((f) => f.id),
        ['1', '0']);
    expect(privateTextMatches('', files), isEmpty);
  });
  test('small uploads overlap but large ones always run alone', () async {
    var running = 0, peak = 0;
    final starts = <int>[];
    final c = UploadQueueController(
        maxConcurrency: 3,
        parallelByteLimit: 4,
        action: (j, b, p) async {
          starts.add(j.size);
          running++;
          if (j.size > 4) expect(running, 1);
          if (running > peak) peak = running;
          await Future<void>.delayed(const Duration(milliseconds: 10));
          if (j.size > 4) expect(running, 1);
          running--;
          return UploadResult(fileId: j.id);
        });
    var id = 0;
    c.enqueueAll([
      for (final n in [2, 2, 2, 8, 1])
        UploadJob(
            id: '${id++}',
            name: '$id.txt',
            kind: 'file',
            size: n,
            readBytes: () async => Uint8List(n))
    ]);
    expect(await c.waitForIdle(), hasLength(5));
    expect(peak, 3);
    expect(starts, [2, 2, 2, 8, 1]);
    c.dispose();
  });
}
