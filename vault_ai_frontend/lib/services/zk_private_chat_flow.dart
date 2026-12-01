/// One unlocked ZK vault's PIN-free chat state. Construct a fresh instance on
/// each vault/session/MVK change; private turns are never put in AI history.

library;

import 'zk_private_chat.dart';
import 'zk_private_chat_index.dart';
import 'zk_general_chat_bridge.dart';

enum ZkChatEntryRoute { privateChat, unavailable, legacy }

/// Decide before touching the legacy PIN-derived crypto context. A confirmed
/// ZK session must fail closed if its MVK disappeared or belongs to a different
/// vault, rather than silently falling into the raw-PIN chat pipeline.
ZkChatEntryRoute resolveZkChatEntryRoute({
  required bool privateChatEnabled,
  required bool hasZkHandle,
  required bool hasMvk,
  required bool mvkMatchesVault,
}) {
  if (!privateChatEnabled) return ZkChatEntryRoute.legacy;
  if (!hasZkHandle && !hasMvk) return ZkChatEntryRoute.legacy;
  if (!hasMvk || !mvkMatchesVault) return ZkChatEntryRoute.unavailable;
  return ZkChatEntryRoute.privateChat;
}

class ZkPrivateChatTurn {
  final ZkLocalChatResult local;
  final String? generalReply;
  final bool indexIncomplete;

  const ZkPrivateChatTurn({
    required this.local,
    this.generalReply,
    this.indexIncomplete = false,
  });
}

class ZkPrivateChatFlow {
  final Future<ZkPrivateChatIndex> Function() loadIndex;
  final Future<ZkPrivateChatIndex> Function(String prompt)? loadIndexForPrompt;
  final Future<String> Function(String, List<ZkGeneralChatTurn>) sendGeneral;
  final bool Function() accessIsCurrent;
  final String? vaultName;
  final List<ZkGeneralChatTurn> _generalHistory = [];
  ZkLocalChatRecord? _selection;
  List<ZkLocalChatRecord> _previousMatches = const [];
  bool _lastTurnWasPrivate = false;

  ZkPrivateChatFlow({
    required this.loadIndex,
    this.loadIndexForPrompt,
    required this.sendGeneral,
    required this.accessIsCurrent,
    this.vaultName,
  });

  void clear() {
    _selection = null;
    _previousMatches = const [];
    _lastTurnWasPrivate = false;
    _generalHistory.clear();
  }

  /// Keep a proof-bound filename lookup in the same private conversation so
  /// "show it" and "related files" can resolve the selected file locally.
  void rememberLocalSelection(ZkLocalChatRecord record) {
    _checkAccess();
    if (record.kind != ZkLocalChatKind.file || record.id.isEmpty) {
      throw ArgumentError('Private file selection is unavailable');
    }
    _selection = record;
    _previousMatches = const [];
    _lastTurnWasPrivate = true;
  }

  void rememberLocalMatches(List<ZkLocalChatRecord> records) {
    _checkAccess();
    if (records.length < 2 ||
        records.any(
          (record) => record.kind != ZkLocalChatKind.file || record.id.isEmpty,
        ) ||
        records.map((record) => record.id).toSet().length != records.length) {
      throw ArgumentError('Private file choices are unavailable');
    }
    _selection = null;
    _previousMatches = List<ZkLocalChatRecord>.unmodifiable(records);
    _lastTurnWasPrivate = true;
  }

  bool shouldUsePreviousPrivateResult(String prompt) =>
      _lastTurnWasPrivate &&
      ZkLocalChatRouter.referencesPreviousPrivateResult(prompt);

  void _checkAccess() {
    if (!accessIsCurrent()) {
      throw StateError('Vault access changed during private chat');
    }
  }

  Future<ZkPrivateChatTurn> run(
    String prompt, {
    bool forcePrivate = false,
  }) async {
    _checkAccess();
    final keepPrivateContext =
        _lastTurnWasPrivate &&
        ZkLocalChatRouter.referencesPreviousPrivateResult(prompt);
    // The broad local router recognizes vault lookups; it is not an egress
    // policy for arbitrary user text. Only clearly general prompts may leave
    // the device. Ambiguous prompts still get a local index lookup.
    final effectiveForcePrivate =
        forcePrivate ||
        keepPrivateContext ||
        !isClearlyGeneralChatPrompt(prompt, vaultName: vaultName);
    final preliminary = ZkLocalChatRouter.resolve(
      prompt: prompt,
      savedItems: const [],
      files: const [],
      previousSelection: _selection,
      previousMatches: _previousMatches,
      forcePrivate: effectiveForcePrivate,
    );
    if (preliminary.disposition == ZkLocalChatDisposition.unsupportedAction) {
      return ZkPrivateChatTurn(local: preliminary);
    }
    if (preliminary.maySendToGeneralAi) {
      final reply = await sendGeneral(
        prompt,
        List<ZkGeneralChatTurn>.unmodifiable(_generalHistory),
      );
      _checkAccess();
      _generalHistory.add(ZkGeneralChatTurn(role: 'user', content: prompt));
      _generalHistory.add(ZkGeneralChatTurn(role: 'assistant', content: reply));
      _lastTurnWasPrivate = false;
      _selection = null;
      _previousMatches = const [];
      while (_generalHistory.length > 10) {
        _generalHistory.removeAt(0);
      }
      return ZkPrivateChatTurn(local: preliminary, generalReply: reply);
    }

    final index = await (loadIndexForPrompt?.call(prompt) ?? loadIndex());
    _checkAccess();
    // A file can be renamed or move from proof-readable legacy storage to
    // V2 between turns. Resolve references against this lookup's decrypted
    // records, so a follow-up cannot reuse an old title or viewer transport.
    final currentRecords = [...index.savedItems, ...index.files];
    ZkLocalChatRecord? currentVersion(ZkLocalChatRecord? previous) {
      if (previous == null) return null;
      for (final record in currentRecords) {
        if (record.kind == previous.kind && record.id == previous.id) {
          return record;
        }
      }
      return null;
    }

    final refreshedMatches = _previousMatches.map(currentVersion).toList();
    // Keep numbered choices tied to their original positions. If one entry
    // disappeared, make the user search again instead of shifting ordinals.
    final safePreviousMatches = refreshedMatches.contains(null)
        ? <ZkLocalChatRecord>[]
        : refreshedMatches.cast<ZkLocalChatRecord>();
    final result = ZkLocalChatRouter.resolve(
      prompt: prompt,
      savedItems: index.savedItems,
      files: index.files,
      previousSelection: currentVersion(_selection),
      previousMatches: safePreviousMatches,
      forcePrivate: effectiveForcePrivate,
    );
    _lastTurnWasPrivate = true;
    _selection =
        result.disposition == ZkLocalChatDisposition.found ||
            result.disposition == ZkLocalChatDisposition.related
        ? result.selection
        : null;
    _previousMatches = result.disposition == ZkLocalChatDisposition.ambiguous
        ? List<ZkLocalChatRecord>.unmodifiable(result.matches)
        : const [];
    return ZkPrivateChatTurn(local: result, indexIncomplete: index.incomplete);
  }
}
