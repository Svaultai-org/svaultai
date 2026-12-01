/// One-shot context for a newly saved private V2 file.
///
/// Uploads can finish before private chat has created its local search flow.
/// Keep only the file card metadata in memory, bound to the active vault and
/// unlock generation. The next contextual turn must still find the file in
/// the current encrypted index before it can be shown.
library;

import 'zk_private_chat.dart';

class ZkPrivateUploadFollowup {
  static const int maxRememberedFiles = 5;
  _PendingUpload? _pending;

  void clear() => _pending = null;

  void rememberSingleV2File({
    required int sessionEpoch,
    required String vaultId,
    required Object keyIdentity,
    required ZkLocalChatRecord record,
  }) => rememberV2Files(
    sessionEpoch: sessionEpoch,
    vaultId: vaultId,
    keyIdentity: keyIdentity,
    records: [record],
  );

  /// Keep the upload order so an immediate "first one" points to the same
  /// file the user just attached. The current encrypted index rechecks every
  /// ID before the local chat flow can resolve an ordinal.
  void rememberV2Files({
    required int sessionEpoch,
    required String vaultId,
    required Object keyIdentity,
    required List<ZkLocalChatRecord> records,
  }) {
    if (vaultId.isEmpty ||
        records.isEmpty ||
        records.length > maxRememberedFiles ||
        records.any(
          (record) =>
              record.kind != ZkLocalChatKind.file ||
              record.id.isEmpty ||
              record.title.trim().isEmpty ||
              record.requiresLegacyProof,
        ) ||
        records.map((record) => record.id).toSet().length != records.length) {
      throw ArgumentError('New private file selection is unavailable');
    }
    _pending = _PendingUpload(
      sessionEpoch: sessionEpoch,
      vaultId: vaultId,
      keyIdentity: keyIdentity,
      records: List<ZkLocalChatRecord>.unmodifiable(records),
    );
  }

  /// Consumes the hint even for an unrelated prompt. A later "show it" must
  /// not silently refer to an old upload or to a different unlock session.
  ZkLocalChatRecord? takeForPrompt({
    required int sessionEpoch,
    required String vaultId,
    required Object keyIdentity,
    required String prompt,
  }) {
    final records = takeRecordsForPrompt(
      sessionEpoch: sessionEpoch,
      vaultId: vaultId,
      keyIdentity: keyIdentity,
      prompt: prompt,
    );
    return records?.length == 1 ? records!.single : null;
  }

  List<ZkLocalChatRecord>? takeRecordsForPrompt({
    required int sessionEpoch,
    required String vaultId,
    required Object keyIdentity,
    required String prompt,
  }) {
    final pending = _pending;
    _pending = null;
    if (pending == null ||
        pending.sessionEpoch != sessionEpoch ||
        pending.vaultId != vaultId ||
        !identical(pending.keyIdentity, keyIdentity) ||
        !ZkLocalChatRouter.referencesPreviousPrivateResult(prompt)) {
      return null;
    }
    return pending.records;
  }
}

class _PendingUpload {
  final int sessionEpoch;
  final String vaultId;
  final Object keyIdentity;
  final List<ZkLocalChatRecord> records;

  const _PendingUpload({
    required this.sessionEpoch,
    required this.vaultId,
    required this.keyIdentity,
    required this.records,
  });
}
