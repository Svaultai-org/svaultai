/// PIN-free chat routing for locally unlocked ZK vaults.
///
/// Locally decrypted titles, annotations and bounded text content may be
/// searched in memory. Decrypted vault content, vault keys and PINs are never
/// copied into the general AI request body.
/// The caller must pass a `general` result to the general-chat API and render
/// local results in the vault UI without a network request.
library;

import 'zk_private_visual_colors.dart';

enum ZkLocalChatKind { savedItem, file }

enum ZkLocalMediaKind { photo, video, audio, document, other }

enum ZkLocalChatDisposition {
  general,
  found,
  ambiguous,
  related,
  notFound,
  needsPrivateIndex,
  unsupportedAction,
}

enum ZkLocalChatAction { none, readText, findText, findTextAcrossDocuments }

class ZkLocalChatRecord {
  final ZkLocalChatKind kind;
  final String id;
  final String title;
  final String searchText;
  /// Client-decrypted V2 content that may be shown for this exact file.
  /// Search metadata and proof-only legacy names never populate this field.
  final String? readableText;
  final String? mimeType;
  final ZkLocalMediaKind mediaKind;

  /// Pixel-derived broad colors from a bounded, local JPEG/PNG scan. Empty
  /// means either no prominent color or that the pixels were not analyzed.
  final Set<String> visualColors;
  final bool visualAnalyzed;

  /// Older files open with a fresh local proof and must never use the V2 card.
  final bool requiresLegacyProof;

  const ZkLocalChatRecord({
    required this.kind,
    required this.id,
    required this.title,
    this.searchText = '',
    this.readableText,
    this.mimeType,
    this.mediaKind = ZkLocalMediaKind.other,
    this.visualColors = const {},
    this.visualAnalyzed = false,
    this.requiresLegacyProof = false,
  });
}

class ZkLocalChatResult {
  final ZkLocalChatDisposition disposition;
  final List<ZkLocalChatRecord> matches;
  final ZkLocalChatRecord? selection;
  final ZkLocalChatAction action;
  final String? textQuery;

  const ZkLocalChatResult(
    this.disposition, {
    this.matches = const [],
    this.selection,
    this.action = ZkLocalChatAction.none,
    this.textQuery,
  });

  bool get maySendToGeneralAi => disposition == ZkLocalChatDisposition.general;
  bool get mayOfferProviderEvidence => action == ZkLocalChatAction.none;
}

String? localFileTextExcerpt(
  ZkLocalChatRecord record, {
  int maxCharacters = 1600,
}) {
  if (record.kind != ZkLocalChatKind.file || maxCharacters < 1) return null;
  final text = record.readableText?.trim();
  if (text == null || text.isEmpty) return null;
  final runes = text.runes;
  if (runes.length <= maxCharacters) return text;
  return '${String.fromCharCodes(runes.take(maxCharacters))}\n\nExcerpt shown.';
}

/// Returns only a short passage around an exact match in client-decrypted V2
/// text. A saved name, annotation, or proof-only legacy record is not treated
/// as document content.
String? localFileTextMatchExcerpt(
  ZkLocalChatRecord record,
  String query, {
  int contextCharacters = 180,
}) {
  final needle = query.trim();
  final text = record.readableText;
  if (record.kind != ZkLocalChatKind.file ||
      text == null ||
      text.isEmpty ||
      needle.isEmpty ||
      needle.length > 120 ||
      contextCharacters < 0 ||
      contextCharacters > 500) {
    return null;
  }
  final match = RegExp(RegExp.escape(needle), caseSensitive: false)
      .firstMatch(text);
  if (match == null) return null;
  final start = (match.start - contextCharacters).clamp(0, text.length);
  final end = (match.end + contextCharacters).clamp(0, text.length);
  return '${start > 0 ? '…' : ''}${text.substring(start, end).trim()}'
      '${end < text.length ? '…' : ''}';
}

class ZkChatDispatchResult {
  final ZkLocalChatResult local;
  final String? generalReply;

  const ZkChatDispatchResult({required this.local, this.generalReply});
}

class ZkLocalChatRouter {
  static final RegExp _word = RegExp(r'[a-z0-9]+');
  static final RegExp _privateCue = RegExp(
    r'\b(vault|saved|stored|uploaded)\b',
    caseSensitive: false,
  );
  static final RegExp _myCue = RegExp(r'\b(my|mine)\b', caseSensitive: false);
  static final RegExp _lookupCue = RegExp(
    r'\b(find|show|open|locate|retrieve|search|where)\b',
    caseSensitive: false,
  );
  static final RegExp _assetCue = RegExp(
    r'\b(file|document|photo|picture|image|video|clip|recording|audio|voice|login|password|credential|code)\b',
    caseSensitive: false,
  );
  static final RegExp _mediaCue = RegExp(
    r'\b(photo|picture|image|video|clip|recording|audio|voice)\b',
    caseSensitive: false,
  );
  static final RegExp _photoCue = RegExp(
    r'\b(photo|picture|image|screenshot)\b',
    caseSensitive: false,
  );
  static final RegExp _videoCue = RegExp(
    r'\b(video|clip|movie)\b',
    caseSensitive: false,
  );
  static final RegExp _audioCue = RegExp(
    r'\b(audio|voice|recording|sound)\b',
    caseSensitive: false,
  );
  static final RegExp _mutationCue = RegExp(
    r'\b(save|remember|store|upload|delete|remove|rename|change|edit|share)\b',
    caseSensitive: false,
  );
  static final RegExp _followUp = RegExp(
    r'^(?:please\s+)?(?:show|open|view|play|display|where\s+is)\s+(?:me\s+)?(?:it|that|this|the\s+one)\??$',
    caseSensitive: false,
  );
  static final RegExp _readTextFollowUp = RegExp(
    r'^(?:please\s+)?(?:read\s+(?:it|that|this|the\s+file)|'
    r'what\s+does\s+(?:it|that|this)\s+say|'
    r'what\s+is\s+written\s+in\s+(?:it|that|this))[?.!]*$',
    caseSensitive: false,
  );
  static final RegExp _readSavedRecordingTextFollowUp = RegExp(
    r'^(?:please\s+)?(?:(?:read|show)\s+(?:me\s+)?(?:the\s+)?'
    r'(?:saved\s+)?transcript|what\s+did\s+i\s+say\s+in\s+'
    r'(?:it|that|this|the\s+recording))[?.!]*$',
    caseSensitive: false,
  );
  static final RegExp _findTextInSelection = RegExp(
    r'^(?:find|search\s+for)\s+(.{1,120}?)\s+in\s+'
    r'(?:it|that|this|the\s+file)[?.!]*$',
    caseSensitive: false,
  );
  static final RegExp _findTextInSelectedAudio = RegExp(
    r'^(?:find|search\s+for)\s+(.{1,120}?)\s+in\s+'
    r'(?:the\s+)?(?:recording|audio|voice\s+memo)[?.!]*$',
    caseSensitive: false,
  );
  static final RegExp _findRecordingWithSavedText = RegExp(
    r'^(?:please\s+)?(?:find|show|locate|search\s+for)\s+(?:me\s+)?'
    r'(?:(?:my|the|a)\s+)?'
    r'(?:audio\s+recording|voice\s+recording|recording|audio|voice\s+memo)\s+'
    r'(?:(?:where|in\s+which)\s+i\s+(?:said|say)|of\s+me\s+saying|saying)\s+'
    r'(.{1,120}?)[?.!]*$',
    caseSensitive: false,
  );
  static final RegExp _findDocumentWithSavedText = RegExp(
    r'^(?:please\s+)?(?:(?:find|show|locate)\s+(?:me\s+)?'
    r'(?:(?:my|the|a)\s+)?(?:document|file|text\s+file|note)\s+'
    r'(?:(?:that|which)\s+)?(?:contain(?:s|ing)?|mention(?:s|ing)?|say(?:s|ing)?)|'
    r'which\s+(?:document|file|note)\s+(?:contain(?:s|ing)?|mention(?:s|ing)?|say(?:s|ing)?)|'
    r'search\s+(?:my|the)\s+documents?\s+for)\s+'
    r'(.{1,120}?)[?.!]*$',
    caseSensitive: false,
  );
  static final RegExp _askAboutSelectedText = RegExp(
    r'^what\s+does\s+(?:it|that|this)\s+say\s+about\s+'
    r'(.{1,120}?)[?.!]*$',
    caseSensitive: false,
  );
  static final RegExp _contextReference = RegExp(
    r'\b(it|its|that|this|these|those|one|ones|same)\b',
    caseSensitive: false,
  );
  static final RegExp _relatedCue = RegExp(
    r'\b(related|similar)\s+(?:files?|photos?|pictures?|documents?|ones?)\b|\bmore\s+like\s+(?:this|that|it)\b',
    caseSensitive: false,
  );
  static final RegExp _ordinalFollowUp = RegExp(
    r'\b(first|second|third|fourth|fifth|last)\s+(?:one|file|photo|picture|document|result)\b',
    caseSensitive: false,
  );

  /// A reference after a private turn stays in the local vault flow. Its
  /// meaning may depend on the prior private result, even without "my vault".
  static bool referencesPreviousPrivateResult(String prompt) =>
      _contextReference.hasMatch(prompt) ||
      _readTextFollowUp.hasMatch(prompt.trim()) ||
      _readSavedRecordingTextFollowUp.hasMatch(prompt.trim()) ||
      _findTextInSelection.hasMatch(prompt.trim()) ||
      _findTextInSelectedAudio.hasMatch(prompt.trim()) ||
      _askAboutSelectedText.hasMatch(prompt.trim()) ||
      _relatedCue.hasMatch(prompt) ||
      _ordinalFollowUp.hasMatch(prompt);

  /// A spoken-content request needs saved, client-decrypted audio text. A
  /// matching filename or user description is not evidence of spoken words.
  static bool searchesSavedRecordingText(String prompt) =>
      _findRecordingWithSavedText.hasMatch(prompt.trim());

  /// Cross-document content search requires verified client-decrypted V2
  /// text; a saved title or description is never evidence of its contents.
  static bool searchesSavedDocumentText(String prompt) =>
      _findDocumentWithSavedText.hasMatch(prompt.trim());
  static const Set<String> _stop = {
    'a',
    'an',
    'and',
    'at',
    'by',
    'file',
    'find',
    'for',
    'from',
    'i',
    'image',
    'picture',
    'photo',
    'in',
    'is',
    'it',
    'locate',
    'login',
    'me',
    'my',
    'of',
    'on',
    'open',
    'or',
    'please',
    'recording',
    'retrieve',
    'search',
    'show',
    'the',
    'this',
    'to',
    'vault',
    'video',
    'voice',
    'audio',
    'clip',
    'what',
    'where',
    'with',
  };

  static String _normalizeTerm(String term) {
    if (term.endsWith('ies') && term.length > 4) {
      return '${term.substring(0, term.length - 3)}y';
    }
    if (term.endsWith('s') && !term.endsWith('ss') && term.length > 3) {
      return term.substring(0, term.length - 1);
    }
    return term;
  }

  static Set<String> _terms(String text) => _word
      .allMatches(text.toLowerCase())
      .map((match) => _normalizeTerm(match.group(0)!))
      .where((term) => term.length > 1 && !_stop.contains(term))
      .toSet();

  static ZkLocalMediaKind? _requestedMedia(String query) {
    if (_videoCue.hasMatch(query)) return ZkLocalMediaKind.video;
    if (_photoCue.hasMatch(query)) return ZkLocalMediaKind.photo;
    if (_audioCue.hasMatch(query)) return ZkLocalMediaKind.audio;
    return null;
  }

  static ZkLocalChatResult resolve({
    required String prompt,
    required List<ZkLocalChatRecord> savedItems,
    required List<ZkLocalChatRecord> files,
    ZkLocalChatRecord? previousSelection,
    List<ZkLocalChatRecord> previousMatches = const [],
    bool forcePrivate = false,
  }) {
    final query = prompt.trim();
    final records = [...savedItems, ...files];
    final ordinal = _ordinalFollowUp.firstMatch(query);
    if (ordinal != null) {
      final candidates = previousMatches
          .where(
            (candidate) => records.any(
              (record) =>
                  record.kind == candidate.kind && record.id == candidate.id,
            ),
          )
          .toList();
      final word = ordinal.group(1)!.toLowerCase();
      final at = word == 'last'
          ? candidates.length - 1
          : const {
              'first': 0,
              'second': 1,
              'third': 2,
              'fourth': 3,
              'fifth': 4,
            }[word]!;
      if (at < 0 || at >= candidates.length) {
        return const ZkLocalChatResult(ZkLocalChatDisposition.notFound);
      }
      return ZkLocalChatResult(
        ZkLocalChatDisposition.found,
        matches: [candidates[at]],
        selection: candidates[at],
      );
    }
    if (_relatedCue.hasMatch(query)) {
      final previous = previousSelection;
      if (previous == null ||
          previous.kind != ZkLocalChatKind.file ||
          !files.any((file) => file.id == previous.id)) {
        return const ZkLocalChatResult(ZkLocalChatDisposition.notFound);
      }
      return ZkLocalChatResult(
        ZkLocalChatDisposition.related,
        matches: ZkLocalFileRelations.related(previous, files),
        selection: previous,
      );
    }
    final readSavedRecordingText =
        _readSavedRecordingTextFollowUp.hasMatch(query);
    if (_readTextFollowUp.hasMatch(query) || readSavedRecordingText) {
      final previous = previousSelection;
      final current = previous == null || previous.kind != ZkLocalChatKind.file
          ? <ZkLocalChatRecord>[]
          : files.where((file) => file.id == previous.id).toList();
      if (current.length != 1) {
        return const ZkLocalChatResult(ZkLocalChatDisposition.notFound);
      }
      if (readSavedRecordingText &&
          current.single.mediaKind != ZkLocalMediaKind.audio) {
        return const ZkLocalChatResult(ZkLocalChatDisposition.notFound);
      }
      return ZkLocalChatResult(
        ZkLocalChatDisposition.found,
        matches: [current.single],
        selection: current.single,
        action: ZkLocalChatAction.readText,
      );
    }
    final audioSearch = _findTextInSelectedAudio.firstMatch(query);
    final textSearch = _findTextInSelection.firstMatch(query) ??
        audioSearch ??
        _askAboutSelectedText.firstMatch(query);
    if (textSearch != null) {
      final previous = previousSelection;
      final current = previous == null || previous.kind != ZkLocalChatKind.file
          ? <ZkLocalChatRecord>[]
          : files.where((file) => file.id == previous.id).toList();
      if (current.length != 1) {
        return const ZkLocalChatResult(ZkLocalChatDisposition.notFound);
      }
      if (audioSearch != null &&
          current.single.mediaKind != ZkLocalMediaKind.audio) {
        return const ZkLocalChatResult(ZkLocalChatDisposition.notFound);
      }
      return ZkLocalChatResult(
        ZkLocalChatDisposition.found,
        matches: [current.single],
        selection: current.single,
        action: ZkLocalChatAction.findText,
        textQuery: textSearch.group(1)!.trim(),
      );
    }
    if (_followUp.hasMatch(query)) {
      final previous = previousSelection;
      if (previous == null ||
          !records.any(
            (record) =>
                record.kind == previous.kind && record.id == previous.id,
          )) {
        return const ZkLocalChatResult(ZkLocalChatDisposition.notFound);
      }
      return ZkLocalChatResult(
        ZkLocalChatDisposition.found,
        matches: [previous],
        selection: previous,
      );
    }
    final spokenSearch = _findRecordingWithSavedText.firstMatch(query);
    if (spokenSearch != null) {
      final phrase = spokenSearch.group(1)!.trim();
      final matching = files
          .where((file) {
            if (file.kind != ZkLocalChatKind.file ||
                file.mediaKind != ZkLocalMediaKind.audio ||
                file.requiresLegacyProof ||
                file.readableText == null) {
              return false;
            }
            return localFileTextMatchExcerpt(
                  file,
                  phrase,
                  contextCharacters: 0,
                ) !=
                null;
          })
          .toList(growable: false);
      if (matching.isEmpty) {
        return ZkLocalChatResult(
          ZkLocalChatDisposition.notFound,
          action: ZkLocalChatAction.findText,
          textQuery: phrase,
        );
      }
      return ZkLocalChatResult(
        matching.length == 1
            ? ZkLocalChatDisposition.found
            : ZkLocalChatDisposition.ambiguous,
        matches: matching,
        selection: matching.length == 1 ? matching.single : null,
        action: ZkLocalChatAction.findText,
        textQuery: phrase,
      );
    }
    final documentSearch = _findDocumentWithSavedText.firstMatch(query);
    if (documentSearch != null) {
      final phrase = documentSearch.group(1)!.trim();
      final matching = files
          .where((file) {
            if (file.kind != ZkLocalChatKind.file ||
                file.mediaKind != ZkLocalMediaKind.document ||
                file.requiresLegacyProof ||
                file.readableText == null) {
              return false;
            }
            return localFileTextMatchExcerpt(
                  file,
                  phrase,
                  contextCharacters: 0,
                ) !=
                null;
          })
          .toList(growable: false);
      return ZkLocalChatResult(
        matching.isEmpty
            ? ZkLocalChatDisposition.notFound
            : matching.length == 1
                ? ZkLocalChatDisposition.found
                : ZkLocalChatDisposition.ambiguous,
        matches: matching,
        selection: matching.length == 1 ? matching.single : null,
        action: ZkLocalChatAction.findTextAcrossDocuments,
        textQuery: phrase,
      );
    }
    final hasMy = _myCue.hasMatch(query);
    final hasAsset = _assetCue.hasMatch(query);
    final hasLookup = _lookupCue.hasMatch(query);
    final isHowTo = query.toLowerCase().startsWith('how ');
    if (_mutationCue.hasMatch(query) && !isHowTo) {
      return const ZkLocalChatResult(ZkLocalChatDisposition.unsupportedAction);
    }
    final isPrivate =
        forcePrivate ||
        _privateCue.hasMatch(query) ||
        (hasLookup && (hasMy || hasAsset)) ||
        (hasMy && !isHowTo);
    if (!isPrivate) {
      return const ZkLocalChatResult(ZkLocalChatDisposition.general);
    }

    final queryTerms = _terms(query);
    final mediaKind = _requestedMedia(query);
    final visualQuery = ZkVisualColorQuery.tryParse(query);
    final scored = <(ZkLocalChatRecord, int)>[];
    for (final record in [...savedItems, ...files]) {
      if (mediaKind != null && record.mediaKind != mediaKind) continue;
      if (visualQuery != null) {
        // A pixel-color request must be supported by actual decoded pixels.
        // File names and descriptions alone cannot verify an image's color.
        if (record.kind == ZkLocalChatKind.file &&
            record.visualAnalyzed &&
            record.visualColors.containsAll(visualQuery.colors)) {
          scored.add((record, visualQuery.colors.length));
        }
        continue;
      }
      final titleScore = _terms(record.title).intersection(queryTerms).length;
      final contentScore = _terms(
        record.searchText,
      ).intersection(queryTerms).length;
      final score = titleScore * 4 + contentScore * 2;
      if (score > 0 || (queryTerms.isEmpty && mediaKind != null)) {
        scored.add((record, score));
      }
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    if (scored.isEmpty) {
      return ZkLocalChatResult(
        _mediaCue.hasMatch(query)
            ? ZkLocalChatDisposition.needsPrivateIndex
            : ZkLocalChatDisposition.notFound,
      );
    }
    final topScore = scored.first.$2;
    final top = scored
        .where((entry) => entry.$2 == topScore)
        .map((entry) => entry.$1)
        .toList(growable: false);
    if (top.length > 1) {
      return ZkLocalChatResult(ZkLocalChatDisposition.ambiguous, matches: top);
    }
    return ZkLocalChatResult(
      ZkLocalChatDisposition.found,
      matches: top,
      selection: top.single,
    );
  }

  /// A private lookup never invokes [sendGeneral]. The caller renders the
  /// local record id with its own vault UI; only general turns use the API.
  static Future<ZkChatDispatchResult> dispatch({
    required String prompt,
    required List<ZkLocalChatRecord> savedItems,
    required List<ZkLocalChatRecord> files,
    required Future<String> Function(String) sendGeneral,
    ZkLocalChatRecord? previousSelection,
  }) async {
    final local = resolve(
      prompt: prompt,
      savedItems: savedItems,
      files: files,
      previousSelection: previousSelection,
    );
    if (!local.maySendToGeneralAi) {
      return ZkChatDispatchResult(local: local);
    }
    final reply = await sendGeneral(prompt);
    return ZkChatDispatchResult(local: local, generalReply: reply);
  }
}

/// Conservative local title matches. These are not semantic relationships or
/// media-content matches; callers must describe them as similar saved names.
class ZkLocalFileRelations {
  static final RegExp _words = RegExp(r'[a-z0-9]{4,}');
  static const _ignored = <String>{
    'file',
    'photo',
    'image',
    'video',
    'audio',
    'document',
    'copy',
    'final',
    'jpeg',
    'webp',
    'heic',
    'm4a',
    'mp4',
  };

  static Set<String> _titleTerms(String title) => _words
      .allMatches(title.toLowerCase())
      .map((match) => match.group(0)!)
      .where((word) => !_ignored.contains(word))
      .toSet();

  static List<ZkLocalChatRecord> related(
    ZkLocalChatRecord anchor,
    List<ZkLocalChatRecord> files,
  ) {
    if (anchor.kind != ZkLocalChatKind.file) return const [];
    final anchorTerms = _titleTerms(anchor.title);
    if (anchorTerms.isEmpty) return const [];
    final scored = <(ZkLocalChatRecord, int)>[];
    for (final file in files) {
      if (file.id == anchor.id || file.kind != ZkLocalChatKind.file) continue;
      final count = anchorTerms.intersection(_titleTerms(file.title)).length;
      if (count > 0) scored.add((file, count));
    }
    scored.sort((a, b) {
      final byScore = b.$2.compareTo(a.$2);
      return byScore != 0 ? byScore : a.$1.title.compareTo(b.$1.title);
    });
    return scored.take(6).map((entry) => entry.$1).toList();
  }

  static Map<String, dynamic> envelope({
    required ZkLocalChatRecord anchor,
    required List<ZkLocalChatRecord> matches,
    required bool incomplete,
  }) {
    if (anchor.kind != ZkLocalChatKind.file) {
      throw ArgumentError('Related-file anchor must be a file');
    }
    return <String, dynamic>{
      'anchor': <String, dynamic>{
        'file_id': anchor.id,
        'file_name': anchor.title,
        'mime_type': anchor.mimeType ?? '',
      },
      'relationships': <Map<String, dynamic>>[
        for (final file in matches)
          <String, dynamic>{
            'file': <String, dynamic>{
              'file_id': file.id,
              'file_name': file.title,
              'mime_type': file.mimeType ?? '',
              if (file.requiresLegacyProof)
                'pin_free_chat_file': true
              else
                'zk_private_chat_v2': true,
            },
            'relationship_type': 'similar_saved_name',
            'confidence_label': 'weak',
            'reasons': <String>['Similar saved name'],
          },
      ],
      'message': matches.isEmpty
          ? 'No files with similar saved names were found locally.'
          : 'These files have similar saved names. Their contents were not compared.',
      'is_complete': !incomplete,
    };
  }
}

class ZkGeneralChatTurn {
  final String role;
  final String content;

  const ZkGeneralChatTurn({required this.role, required this.content});
}

Map<String, dynamic> buildZkGeneralChatBody({
  required String message,
  List<ZkGeneralChatTurn> history = const [],
}) {
  if (message.trim().isEmpty || message.length > 4000 || history.length > 12) {
    throw ArgumentError('General chat message or history exceeds its limit');
  }
  return <String, dynamic>{
    'message': message,
    'history': [
      for (final turn in history)
        if ((turn.role == 'user' || turn.role == 'assistant') &&
            turn.content.trim().isNotEmpty &&
            turn.content.length <= 4000)
          <String, String>{'role': turn.role, 'content': turn.content}
        else
          throw ArgumentError('Invalid general chat history turn'),
    ],
  };
}

/// Inventory requests are always answered locally, without reading file bodies.
bool isPrivateFileListRequest(String prompt) => RegExp(
  r'^(?:please\s+)?(?:(?:list|show|display)(?:\s+me)?(?:\s+all)?(?:\s+of)?(?:\s+my)?(?:\s+(?:saved|uploaded|vault))?\s+files(?:\s+in\s+my\s+vault)?|what\s+files\s+(?:do\s+i\s+have|are\s+in\s+my\s+vault))[?.!]*$',
  caseSensitive: false,
).hasMatch(prompt.trim());

/// Locally rank verified file text. Titles and user labels are deliberately
/// excluded: they cannot establish what the document itself says.
List<ZkLocalChatRecord> privateTextMatches(
  String query, Iterable<ZkLocalChatRecord> files,
) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty || q.length > 120) return const [];
  const concepts = [
    {'invoice','invoices','bill','bills','billing'},
    {'receipt','receipts','purchase','purchases'},
    {'flight','flights','airfare','airline'},
    {'rental','rent','lease','tenancy'},
    {'agreement','contract','contracts'},
    {'expiry','expires','expiration','expire'},
    {'insurance','insured','insurer'},
    {'color','colour'}, {'favorite','favourite'},
    {'salary','payroll','payslip','wages'},
    {'car','auto','vehicle','automobile'},
    {'doctor','physician','medical'},
  ];
  final words = RegExp(r'[\p{L}\p{N}]+', unicode: true);
  final terms = words.allMatches(q).map((m) => m[0]!).toSet()
    ..removeAll({'a','an','the','my','of','for','in','about','and','is','to'});
  final ranked = <(int,ZkLocalChatRecord)>[];
  for (final f in files) {
    if (f.kind != ZkLocalChatKind.file || f.requiresLegacyProof ||
        f.readableText == null) {
      continue;
    }
    final text = f.readableText!.toLowerCase();
    if (text.contains(q)) {
      ranked.add((0,f));
    } else if (terms.isNotEmpty) {
      final tokens = words.allMatches(text).map((m) => m[0]!).toSet();
      if (terms.every((t) => tokens.contains(t) ||
          concepts.any((g) => g.contains(t) && g.any(tokens.contains)))) {
        ranked.add((tokens.containsAll(terms) ? 1 : 2,f));
      }
    }
  }
  ranked.sort((a,b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) :
      a.$2.title.compareTo(b.$2.title));
  return ranked.map((pair) => pair.$2).toList();
}
