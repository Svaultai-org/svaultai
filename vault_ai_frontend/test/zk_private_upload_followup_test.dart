import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/services/zk_private_chat.dart';
import 'package:vault_ai_frontend/services/zk_private_chat_flow.dart';
import 'package:vault_ai_frontend/services/zk_private_chat_index.dart';
import 'package:vault_ai_frontend/services/zk_private_upload_followup.dart';

void main() {
  const uploaded = ZkLocalChatRecord(
    kind: ZkLocalChatKind.file,
    id: 'synthetic-v2-upload',
    title: 'synthetic receipt.pdf',
    mimeType: 'application/pdf',
    mediaKind: ZkLocalMediaKind.document,
  );
  const secondUpload = ZkLocalChatRecord(
    kind: ZkLocalChatKind.file,
    id: 'synthetic-v2-photo',
    title: 'synthetic beach.png',
    mimeType: 'image/png',
    mediaKind: ZkLocalMediaKind.photo,
  );

  test(
    'first private follow-up resolves a freshly uploaded V2 file locally',
    () async {
      final key = Object();
      final pending = ZkPrivateUploadFollowup();
      pending.rememberSingleV2File(
        sessionEpoch: 7,
        vaultId: 'synthetic-vault',
        keyIdentity: key,
        record: uploaded,
      );
      var generalCalls = 0;
      final flow = ZkPrivateChatFlow(
        accessIsCurrent: () => true,
        loadIndex: () async => const ZkPrivateChatIndex(
          savedItems: [],
          files: [uploaded],
          incomplete: false,
        ),
        sendGeneral: (_, __) async {
          generalCalls++;
          return 'unexpected provider reply';
        },
      );
      final record = pending.takeForPrompt(
        sessionEpoch: 7,
        vaultId: 'synthetic-vault',
        keyIdentity: key,
        prompt: 'show it',
      );
      expect(record, same(uploaded));
      flow.rememberLocalSelection(record!);
      final turn = await flow.run('show it');
      expect(turn.local.disposition, ZkLocalChatDisposition.found);
      expect(turn.local.selection?.id, uploaded.id);
      expect(turn.local.maySendToGeneralAi, isFalse);
      expect(generalCalls, 0);
      expect(
        pending.takeForPrompt(
          sessionEpoch: 7,
          vaultId: 'synthetic-vault',
          keyIdentity: key,
          prompt: 'show it',
        ),
        isNull,
      );
    },
  );

  test('pending upload cannot cross vault, unlock, or unrelated turn', () {
    final key = Object();
    final pending = ZkPrivateUploadFollowup();
    void remember() => pending.rememberSingleV2File(
      sessionEpoch: 7,
      vaultId: 'synthetic-vault',
      keyIdentity: key,
      record: uploaded,
    );
    ZkLocalChatRecord? take({
      int epoch = 7,
      String vault = 'synthetic-vault',
      Object? identity,
      String prompt = 'show it',
    }) => pending.takeForPrompt(
      sessionEpoch: epoch,
      vaultId: vault,
      keyIdentity: identity ?? key,
      prompt: prompt,
    );

    remember();
    expect(take(epoch: 8), isNull);
    remember();
    expect(take(vault: 'different-vault'), isNull);
    remember();
    expect(take(identity: Object()), isNull);
    remember();
    expect(take(prompt: 'Find my passport'), isNull);
    expect(take(), isNull);
  });

  test('only a new V2 file card can be remembered', () {
    final pending = ZkPrivateUploadFollowup();
    expect(
      () => pending.rememberSingleV2File(
        sessionEpoch: 7,
        vaultId: 'synthetic-vault',
        keyIdentity: Object(),
        record: const ZkLocalChatRecord(
          kind: ZkLocalChatKind.file,
          id: 'legacy-file',
          title: 'old document',
          requiresLegacyProof: true,
        ),
      ),
      throwsArgumentError,
    );
  });

  test('two recent uploads preserve local ordinal follow-up', () async {
    final key = Object();
    final pending = ZkPrivateUploadFollowup();
    pending.rememberV2Files(
      sessionEpoch: 7,
      vaultId: 'synthetic-vault',
      keyIdentity: key,
      records: [uploaded, secondUpload],
    );
    var generalCalls = 0;
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => true,
      loadIndex: () async => const ZkPrivateChatIndex(
        savedItems: [],
        files: [uploaded, secondUpload],
        incomplete: false,
      ),
      sendGeneral: (_, __) async {
        generalCalls++;
        return 'unexpected provider reply';
      },
    );
    final records = pending.takeRecordsForPrompt(
      sessionEpoch: 7,
      vaultId: 'synthetic-vault',
      keyIdentity: key,
      prompt: 'show the second one',
    );
    expect(records?.map((record) => record.id).toList(), [
      uploaded.id,
      secondUpload.id,
    ]);
    flow.rememberLocalMatches(records!);
    final turn = await flow.run('show the second one');
    expect(turn.local.disposition, ZkLocalChatDisposition.found);
    expect(turn.local.selection?.id, secondUpload.id);
    expect(turn.local.maySendToGeneralAi, isFalse);
    expect(generalCalls, 0);
    expect(
      pending.takeRecordsForPrompt(
        sessionEpoch: 7,
        vaultId: 'synthetic-vault',
        keyIdentity: key,
        prompt: 'show the first one',
      ),
      isNull,
    );
  });

  test('missing first upload never shifts the second ordinal', () async {
    final key = Object();
    final pending = ZkPrivateUploadFollowup();
    pending.rememberV2Files(
      sessionEpoch: 7,
      vaultId: 'synthetic-vault',
      keyIdentity: key,
      records: [uploaded, secondUpload],
    );
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => true,
      loadIndex: () async => const ZkPrivateChatIndex(
        savedItems: [],
        files: [secondUpload],
        incomplete: false,
      ),
      sendGeneral: (_, __) async => 'unexpected provider reply',
    );
    final records = pending.takeRecordsForPrompt(
      sessionEpoch: 7,
      vaultId: 'synthetic-vault',
      keyIdentity: key,
      prompt: 'show the second one',
    );
    flow.rememberLocalMatches(records!);
    final turn = await flow.run('show the second one');
    expect(turn.local.disposition, ZkLocalChatDisposition.notFound);
    expect(turn.local.selection, isNull);
  });

  test('batch hint rejects duplicates, oversized lists and stale session', () {
    final key = Object();
    final pending = ZkPrivateUploadFollowup();
    void remember(List<ZkLocalChatRecord> records) => pending.rememberV2Files(
      sessionEpoch: 7,
      vaultId: 'synthetic-vault',
      keyIdentity: key,
      records: records,
    );
    expect(() => remember([uploaded, uploaded]), throwsArgumentError);
    expect(
      () => remember(
        List.filled(ZkPrivateUploadFollowup.maxRememberedFiles + 1, uploaded),
      ),
      throwsArgumentError,
    );
    remember([uploaded, secondUpload]);
    expect(
      pending.takeRecordsForPrompt(
        sessionEpoch: 8,
        vaultId: 'synthetic-vault',
        keyIdentity: key,
        prompt: 'show the first one',
      ),
      isNull,
    );
  });
}
