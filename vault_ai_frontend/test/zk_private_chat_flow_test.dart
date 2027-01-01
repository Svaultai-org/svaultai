import 'package:flutter_test/flutter_test.dart';
import 'package:vault_ai_frontend/main.dart' show kEnableZkPrivateChat;
import 'package:vault_ai_frontend/services/zk_private_chat.dart';
import 'package:vault_ai_frontend/services/zk_private_chat_flow.dart';
import 'package:vault_ai_frontend/services/zk_private_chat_index.dart';

void main() {
  test('last file follows the full seven-file display order after refresh', () async {
    final files = List.generate(7, (i) => ZkLocalChatRecord(
      kind: ZkLocalChatKind.file, id: 'id-$i', title: 'doc-$i.txt',
    ));
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => true,
      loadIndex: () async => ZkPrivateChatIndex(
        savedItems: [], files: files.reversed.toList(), incomplete: false,
      ),
      sendGeneral: (_, __) async => throw StateError('must remain local'),
    );
    flow.rememberLocalMatches(files);
    final reply = await flow.run('show the last one');
    expect(reply.local.selection?.id, 'id-6');
  });

  test('flagged ZK chat routes by MVK before any legacy key requirement', () {
    expect(
      resolveZkChatEntryRoute(
        privateChatEnabled: true,
        hasZkHandle: true,
        hasMvk: true,
        mvkMatchesVault: true,
      ),
      ZkChatEntryRoute.privateChat,
    );
    expect(
      resolveZkChatEntryRoute(
        privateChatEnabled: true,
        hasZkHandle: true,
        hasMvk: false,
        mvkMatchesVault: false,
      ),
      ZkChatEntryRoute.unavailable,
    );
    expect(
      resolveZkChatEntryRoute(
        privateChatEnabled: true,
        hasZkHandle: true,
        hasMvk: true,
        mvkMatchesVault: false,
      ),
      ZkChatEntryRoute.unavailable,
    );
    expect(
      resolveZkChatEntryRoute(
        privateChatEnabled: false,
        hasZkHandle: true,
        hasMvk: false,
        mvkMatchesVault: false,
      ),
      ZkChatEntryRoute.legacy,
    );
  });

  test('private chat UI dispatch stays off in an ordinary build', () {
    expect(kEnableZkPrivateChat, isFalse);
  }, skip: kEnableZkPrivateChat);

  test('private media search and follow-up never call general AI', () async {
    var indexLoads = 0;
    var generalCalls = 0;
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => true,
      loadIndex: () async {
        indexLoads++;
        return const ZkPrivateChatIndex(
          savedItems: [],
          files: [
            ZkLocalChatRecord(
              kind: ZkLocalChatKind.file,
              id: 'video-1',
              title: 'standing-at-the-beach.mp4',
              mediaKind: ZkLocalMediaKind.video,
            ),
          ],
          incomplete: false,
        );
      },
      sendGeneral: (_, __) async {
        generalCalls++;
        return 'general reply';
      },
    );
    final found = await flow.run('Find my video standing at the beach');
    expect(found.local.selection?.id, 'video-1');
    final followUp = await flow.run('play it');
    expect(followUp.local.selection?.id, 'video-1');
    expect(indexLoads, 2);
    expect(generalCalls, 0);
    flow.clear();
    final afterClear = await flow.run('play it');
    expect(afterClear.local.selection, isNull);
    expect(generalCalls, 0);
  });

  test('proof-bound exact file selection survives show and related follow-ups',
      () async {
    var generalCalls = 0;
    const front = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'legacy-front',
      title: 'passport front.jpg',
      mediaKind: ZkLocalMediaKind.photo,
      requiresLegacyProof: true,
    );
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => true,
      loadIndex: () async => const ZkPrivateChatIndex(
        savedItems: [],
        files: [
          front,
          ZkLocalChatRecord(
            kind: ZkLocalChatKind.file,
            id: 'legacy-back',
            title: 'passport back.jpg',
            mediaKind: ZkLocalMediaKind.photo,
            requiresLegacyProof: true,
          ),
        ],
        incomplete: false,
      ),
      sendGeneral: (_, __) async {
        generalCalls++;
        return 'unexpected general answer';
      },
    );
    flow.rememberLocalSelection(front);
    expect(flow.shouldUsePreviousPrivateResult('show it'), isTrue);
    final show = await flow.run('show it');
    expect(show.local.selection?.id, front.id);
    expect(show.local.selection?.requiresLegacyProof, isTrue);
    final related = await flow.run('show related files');
    expect(related.local.selection?.id, front.id);
    expect(related.local.matches.single.id, 'legacy-back');
    final envelope = ZkLocalFileRelations.envelope(
      anchor: front,
      matches: related.local.matches,
      incomplete: false,
    );
    final relation = (envelope['relationships'] as List).single as Map;
    final file = relation['file'] as Map;
    expect(file['pin_free_chat_file'], isTrue);
    expect(file.containsKey('zk_private_chat_v2'), isFalse);
    expect(generalCalls, 0);
  });

  test('ambiguous proof-bound filename choices support an ordinal follow-up',
      () async {
    var generalCalls = 0;
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => true,
      loadIndex: () async => const ZkPrivateChatIndex(
        savedItems: [],
        files: [
          ZkLocalChatRecord(
            kind: ZkLocalChatKind.file,
            id: 'first',
            title: 'family passport front.jpg',
            requiresLegacyProof: true,
          ),
          ZkLocalChatRecord(
            kind: ZkLocalChatKind.file,
            id: 'second',
            title: 'family passport back.jpg',
            requiresLegacyProof: true,
          ),
        ],
        incomplete: false,
      ),
      sendGeneral: (_, __) async {
        generalCalls++;
        return 'unexpected general answer';
      },
    );
    flow.rememberLocalMatches(const [
      ZkLocalChatRecord(
        kind: ZkLocalChatKind.file,
        id: 'first',
        title: 'family passport front.jpg',
        requiresLegacyProof: true,
      ),
      ZkLocalChatRecord(
        kind: ZkLocalChatKind.file,
        id: 'second',
        title: 'family passport back.jpg',
        requiresLegacyProof: true,
      ),
    ]);
    expect(flow.shouldUsePreviousPrivateResult('show the second one'), isTrue);
    final selected = await flow.run('show the second one');
    expect(selected.local.selection?.id, 'second');
    expect(selected.local.selection?.requiresLegacyProof, isTrue);
    expect(generalCalls, 0);
  });

  test('follow-up opens the current file transport after owner migration',
      () async {
    var generalCalls = 0;
    const previous = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'file-1',
      title: 'old passport.jpg',
      requiresLegacyProof: true,
    );
    const current = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'file-1',
      title: 'passport front.jpg',
      requiresLegacyProof: false,
    );
    var files = <ZkLocalChatRecord>[current];
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => true,
      loadIndex: () async => ZkPrivateChatIndex(
        savedItems: const [],
        files: files,
        incomplete: false,
      ),
      sendGeneral: (_, __) async {
        generalCalls++;
        return 'unexpected general reply';
      },
    );
    flow.rememberLocalSelection(previous);
    final shown = await flow.run('show it');
    expect(shown.local.selection?.title, 'passport front.jpg');
    expect(shown.local.selection?.requiresLegacyProof, isFalse);
    files = [];
    final removed = await flow.run('show it');
    expect(removed.local.disposition, ZkLocalChatDisposition.notFound);
    expect(removed.local.selection, isNull);
    expect(generalCalls, 0);
  });

  test('selected text follow-up uses only the fresh local V2 excerpt',
      () async {
    const stale = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'journal',
      title: 'old-name.txt',
      readableText: 'STALE PRIVATE TEXT',
    );
    var current = const <ZkLocalChatRecord>[
      ZkLocalChatRecord(
        kind: ZkLocalChatKind.file,
        id: 'journal',
        title: 'journal.txt',
        readableText: 'CURRENT PRIVATE TEXT',
      ),
    ];
    var generalCalls = 0;
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => true,
      loadIndex: () async => ZkPrivateChatIndex(
        savedItems: const [], files: current, incomplete: false,
      ),
      sendGeneral: (_, __) async {
        generalCalls++;
        return 'unexpected network reply';
      },
    );
    flow.rememberLocalSelection(stale);
    final read = await flow.run('what does it say?');
    expect(read.local.action, ZkLocalChatAction.readText);
    expect(read.local.selection?.title, 'journal.txt');
    expect(localFileTextExcerpt(read.local.selection!), 'CURRENT PRIVATE TEXT');
    expect(read.local.mayOfferProviderEvidence, isFalse);
    current = const [
      ZkLocalChatRecord(
        kind: ZkLocalChatKind.file,
        id: 'journal',
        title: 'journal.txt',
        searchText: 'filename and path only',
        requiresLegacyProof: true,
      ),
    ];
    final legacy = await flow.run('read it');
    expect(legacy.local.action, ZkLocalChatAction.readText);
    expect(localFileTextExcerpt(legacy.local.selection!), isNull);
    current = const [];
    final removed = await flow.run('what is written in it?');
    expect(removed.local.disposition, ZkLocalChatDisposition.notFound);
    expect(generalCalls, 0);
  });

  test('phrase follow-up uses fresh V2 text and fails closed when removed',
      () async {
    const stale = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'agreement',
      title: 'old-agreement.txt',
      readableText: 'The STALE cancellation policy.',
    );
    var current = const <ZkLocalChatRecord>[
      ZkLocalChatRecord(
        kind: ZkLocalChatKind.file,
        id: 'agreement',
        title: 'agreement.txt',
        readableText: 'The CURRENT cancellation policy.',
      ),
    ];
    var generalCalls = 0;
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => true,
      loadIndex: () async => ZkPrivateChatIndex(
        savedItems: const [], files: current, incomplete: false,
      ),
      sendGeneral: (_, __) async {
        generalCalls++;
        return 'unexpected network reply';
      },
    );
    flow.rememberLocalSelection(stale);
    final found = await flow.run('what does it say about cancellation?');
    expect(found.local.action, ZkLocalChatAction.findText);
    expect(found.local.selection?.title, 'agreement.txt');
    expect(localFileTextMatchExcerpt(
        found.local.selection!, found.local.textQuery!),
        contains('CURRENT'));
    expect(localFileTextMatchExcerpt(
        found.local.selection!, found.local.textQuery!),
        isNot(contains('STALE')));
    expect(found.local.mayOfferProviderEvidence, isFalse);
    current = const [];
    final removed = await flow.run('find cancellation in it');
    expect(removed.local.disposition, ZkLocalChatDisposition.notFound);
    expect(generalCalls, 0);
  });

  test('selected recording follow-up refreshes saved text without AI',
      () async {
    const stale = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'voice',
      title: 'old-voice.m4a',
      mediaKind: ZkLocalMediaKind.audio,
      readableText: 'STALE words',
    );
    const current = ZkLocalChatRecord(
      kind: ZkLocalChatKind.file,
      id: 'voice',
      title: 'voice.m4a',
      mediaKind: ZkLocalMediaKind.audio,
      readableText: 'CURRENT words about launch',
    );
    var generalCalls = 0;
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => true,
      loadIndex: () async => const ZkPrivateChatIndex(
        savedItems: [], files: [current], incomplete: false,
      ),
      sendGeneral: (_, __) async {
        generalCalls++;
        return 'unexpected network reply';
      },
    );
    flow.rememberLocalSelection(stale);
    expect(flow.shouldUsePreviousPrivateResult('read the transcript'), isTrue);
    final read = await flow.run('read the transcript');
    expect(read.local.action, ZkLocalChatAction.readText);
    expect(localFileTextExcerpt(read.local.selection!),
        'CURRENT words about launch');
    final found = await flow.run('find launch in the recording');
    expect(found.local.action, ZkLocalChatAction.findText);
    expect(localFileTextMatchExcerpt(
        found.local.selection!, found.local.textQuery!),
        contains('CURRENT'));
    expect(found.local.mayOfferProviderEvidence, isFalse);
    expect(generalCalls, 0);
  });

  test(
    'spoken-content lookup rebuilds audio index and binds follow-up to ID',
    () async {
      var current = const <ZkLocalChatRecord>[
        ZkLocalChatRecord(
          kind: ZkLocalChatKind.file,
          id: 'voice-1',
          title: 'first-name.m4a',
          mediaKind: ZkLocalMediaKind.audio,
          readableText: 'Launch complete at noon.',
        ),
      ];
      var indexLoads = 0;
      var generalCalls = 0;
      final flow = ZkPrivateChatFlow(
        accessIsCurrent: () => true,
        loadIndex: () async {
          indexLoads++;
          return ZkPrivateChatIndex(
            savedItems: const [],
            files: current,
            incomplete: false,
          );
        },
        sendGeneral: (_, __) async {
          generalCalls++;
          return 'unexpected network reply';
        },
      );
      final found = await flow.run(
        'find my recording where I said launch complete',
      );
      expect(found.local.selection?.id, 'voice-1');
      expect(found.local.action, ZkLocalChatAction.findText);
      expect(found.local.mayOfferProviderEvidence, isFalse);
      current = const [
        ZkLocalChatRecord(
          kind: ZkLocalChatKind.file,
          id: 'voice-1',
          title: 'renamed.m4a',
          mediaKind: ZkLocalMediaKind.audio,
          readableText: 'Launch complete at noon.',
        ),
      ];
      final shown = await flow.run('play it');
      expect(shown.local.selection?.title, 'renamed.m4a');
      current = const [];
      final removed = await flow.run('play it');
      expect(removed.local.disposition, ZkLocalChatDisposition.notFound);
      expect(removed.local.selection, isNull);
      expect(indexLoads, 3);
      expect(generalCalls, 0);
    },
  );

  test('ordinal follow-up refreshes proof mode for each listed choice',
      () async {
    var generalCalls = 0;
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => true,
      loadIndex: () async => const ZkPrivateChatIndex(
        savedItems: [],
        files: [
          ZkLocalChatRecord(
            kind: ZkLocalChatKind.file,
            id: 'first',
            title: 'first current.jpg',
          ),
          ZkLocalChatRecord(
            kind: ZkLocalChatKind.file,
            id: 'second',
            title: 'second current.jpg',
          ),
        ],
        incomplete: false,
      ),
      sendGeneral: (_, __) async {
        generalCalls++;
        return 'unexpected general reply';
      },
    );
    flow.rememberLocalMatches(const [
      ZkLocalChatRecord(
        kind: ZkLocalChatKind.file,
        id: 'first',
        title: 'first old.jpg',
        requiresLegacyProof: true,
      ),
      ZkLocalChatRecord(
        kind: ZkLocalChatKind.file,
        id: 'second',
        title: 'second old.jpg',
        requiresLegacyProof: true,
      ),
    ]);
    final shown = await flow.run('show the second one');
    expect(shown.local.selection?.id, 'second');
    expect(shown.local.selection?.title, 'second current.jpg');
    expect(shown.local.selection?.requiresLegacyProof, isFalse);
    expect(generalCalls, 0);
  });

  test('deleted numbered choice cannot shift another file into its place',
      () async {
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => true,
      loadIndex: () async => const ZkPrivateChatIndex(
        savedItems: [],
        files: [
          ZkLocalChatRecord(
            kind: ZkLocalChatKind.file,
            id: 'third',
            title: 'third.jpg',
          ),
        ],
        incomplete: false,
      ),
      sendGeneral: (_, __) async => 'unexpected general reply',
    );
    flow.rememberLocalMatches(const [
      ZkLocalChatRecord(
          kind: ZkLocalChatKind.file, id: 'first', title: 'first.jpg'),
      ZkLocalChatRecord(
          kind: ZkLocalChatKind.file, id: 'second', title: 'second.jpg'),
      ZkLocalChatRecord(
          kind: ZkLocalChatKind.file, id: 'third', title: 'third.jpg'),
    ]);
    final shown = await flow.run('show the first one');
    expect(shown.local.disposition, ZkLocalChatDisposition.notFound);
    expect(shown.local.selection, isNull);
  });

  test('offered filename lookup stays local after a name miss', () async {
    var generalCalls = 0;
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => true,
      loadIndex: () async => const ZkPrivateChatIndex(
        savedItems: [],
        files: [
          ZkLocalChatRecord(
            kind: ZkLocalChatKind.file,
            id: 'text-1',
            title: 'journal.txt',
            searchText: 'beach afternoon',
          ),
        ],
        incomplete: false,
      ),
      sendGeneral: (_, __) async {
        generalCalls++;
        return 'unexpected general reply';
      },
    );
    final found = await flow.run('open beach', forcePrivate: true);
    expect(found.local.selection?.id, 'text-1');
    final missing = await flow.run('open absent', forcePrivate: true);
    expect(missing.local.disposition, ZkLocalChatDisposition.notFound);
    expect(generalCalls, 0);
  });

  test(
    'contextual follow-up after private lookup cannot reach general AI',
    () async {
      var generalCalls = 0;
      final flow = ZkPrivateChatFlow(
        accessIsCurrent: () => true,
        loadIndex: () async => const ZkPrivateChatIndex(
          savedItems: [],
          files: [
            ZkLocalChatRecord(
              kind: ZkLocalChatKind.file,
              id: 'photo-red',
              title: 'red coat photo.jpg',
              mediaKind: ZkLocalMediaKind.photo,
            ),
          ],
          incomplete: false,
        ),
        sendGeneral: (_, __) async {
          generalCalls++;
          return 'unexpected general reply';
        },
      );
      final found = await flow.run('Find my red coat photo');
      expect(found.local.selection?.id, 'photo-red');
      final followUp = await flow.run('What about that one?');
      expect(followUp.local.disposition, isNot(ZkLocalChatDisposition.general));
      expect(generalCalls, 0);
      final unrelated = await flow.run('What is encryption?');
      expect(unrelated.local.disposition, ZkLocalChatDisposition.general);
      expect(generalCalls, 1);
    },
  );

  test(
    'ambiguous second-result follow-up stays local and selects exact ID',
    () async {
      var generalCalls = 0;
      final flow = ZkPrivateChatFlow(
        accessIsCurrent: () => true,
        loadIndex: () async => const ZkPrivateChatIndex(
          savedItems: [],
          files: [
            ZkLocalChatRecord(
              kind: ZkLocalChatKind.file,
              id: 'one',
              title: 'beach sunrise.jpg',
              mediaKind: ZkLocalMediaKind.photo,
            ),
            ZkLocalChatRecord(
              kind: ZkLocalChatKind.file,
              id: 'two',
              title: 'beach sunset.jpg',
              mediaKind: ZkLocalMediaKind.photo,
            ),
          ],
          incomplete: false,
        ),
        sendGeneral: (_, __) async {
          generalCalls++;
          return 'should not be called';
        },
      );
      final initial = await flow.run('Find my beach photo');
      expect(initial.local.disposition, ZkLocalChatDisposition.ambiguous);
      final selected = await flow.run('show the second one');
      expect(selected.local.selection?.id, 'two');
      expect(generalCalls, 0);
      flow.clear();
      final stale = await flow.run('show the second one');
      expect(stale.local.disposition, ZkLocalChatDisposition.notFound);
      expect(generalCalls, 0);
    },
  );

  test(
    'related-file follow-up uses selected local file, never general AI',
    () async {
      var generalCalls = 0;
      final flow = ZkPrivateChatFlow(
        accessIsCurrent: () => true,
        loadIndex: () async => const ZkPrivateChatIndex(
          savedItems: [],
          files: [
            ZkLocalChatRecord(
              kind: ZkLocalChatKind.file,
              id: 'front',
              title: 'passport front.jpg',
              searchText: 'PRIVATE SENTINEL',
              mediaKind: ZkLocalMediaKind.photo,
            ),
            ZkLocalChatRecord(
              kind: ZkLocalChatKind.file,
              id: 'back',
              title: 'passport back.jpg',
              mediaKind: ZkLocalMediaKind.photo,
            ),
            ZkLocalChatRecord(
              kind: ZkLocalChatKind.file,
              id: 'other',
              title: 'beach.jpg',
              mediaKind: ZkLocalMediaKind.photo,
            ),
          ],
          incomplete: false,
        ),
        sendGeneral: (_, __) async {
          generalCalls++;
          return 'should not be called';
        },
      );
      final selected = await flow.run('Find my passport front photo');
      expect(selected.local.selection?.id, 'front');
      final related = await flow.run('show related files');
      expect(related.local.disposition, ZkLocalChatDisposition.related);
      expect(related.local.selection?.id, 'front');
      expect(related.local.matches.map((e) => e.id), ['back']);
      final envelope = ZkLocalFileRelations.envelope(
        anchor: related.local.selection!,
        matches: related.local.matches,
        incomplete: false,
      );
      expect(envelope.toString(), isNot(contains('PRIVATE SENTINEL')));
      expect(envelope['is_complete'], true);
      expect(generalCalls, 0);
    },
  );

  test('general AI history excludes every private turn', () async {
    final received = <List<ZkGeneralChatTurn>>[];
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => true,
      loadIndex: () async => const ZkPrivateChatIndex(
        savedItems: [],
        files: [],
        incomplete: false,
      ),
      sendGeneral: (prompt, history) async {
        received.add(history);
        return 'Answer about $prompt';
      },
    );
    await flow.run('What is encryption?');
    await flow.run('Find my passport file');
    await flow.run('How does encryption work?');
    expect(received, hasLength(2));
    expect(received.first, isEmpty);
    expect(received.last.map((turn) => turn.content).toList(), [
      'What is encryption?',
      'Answer about What is encryption?',
    ]);
  });

  test('ambiguous or sensitive prompts never leave full private chat',
      () async {
    final sent = <String>[];
    var localLoads = 0;
    final flow = ZkPrivateChatFlow(
      vaultName: 'Synthetic Brain',
      accessIsCurrent: () => true,
      loadIndex: () async {
        localLoads++;
        return const ZkPrivateChatIndex(
          savedItems: [],
          files: [],
          incomplete: false,
        );
      },
      sendGeneral: (prompt, _) async {
        sent.add(prompt);
        return 'general answer';
      },
    );
    for (final prompt in [
      'What is Synthetic Brain?',
      'How do I change my password?',
      'Explain contact@example.com',
      'What is the recovery phrase purple comet river?',
    ]) {
      final turn = await flow.run(prompt);
      expect(turn.local.disposition, isNot(ZkLocalChatDisposition.general),
          reason: prompt);
    }
    expect(localLoads, 4);
    expect(sent, isEmpty);
    final general = await flow.run('What is encryption?');
    expect(general.local.disposition, ZkLocalChatDisposition.general);
    expect(sent, ['What is encryption?']);
  });

  test('mutation stops before index and network requests', () async {
    var requests = 0;
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => true,
      loadIndex: () async {
        requests++;
        return const ZkPrivateChatIndex(
          savedItems: [],
          files: [],
          incomplete: false,
        );
      },
      sendGeneral: (_, __) async {
        requests++;
        return 'should not be sent';
      },
    );
    final result = await flow.run('Delete my beach video');
    expect(result.local.disposition, ZkLocalChatDisposition.unsupportedAction);
    expect(requests, 0);
  });

  test('lock during a general response discards the reply', () async {
    var current = true;
    final flow = ZkPrivateChatFlow(
      accessIsCurrent: () => current,
      loadIndex: () async => const ZkPrivateChatIndex(
        savedItems: [],
        files: [],
        incomplete: false,
      ),
      sendGeneral: (_, __) async {
        current = false;
        return 'late reply';
      },
    );
    await expectLater(flow.run('What is encryption?'), throwsStateError);
  });
}
