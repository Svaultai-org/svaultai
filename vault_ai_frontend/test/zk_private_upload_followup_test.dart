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
}
