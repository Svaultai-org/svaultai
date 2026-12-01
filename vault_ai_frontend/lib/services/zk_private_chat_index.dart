/// Ephemeral, client-decrypted search index for an unlocked ZK vault.
///
/// The server returns only MVK ciphertext and structural file IDs. This class
/// decrypts on the client, keeps search material in memory for one lookup,
/// and never sends private terms, file bytes, or the MVK to general chat.

library;

import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import 'file_v2_reader.dart';
import 'vault_key_hierarchy.dart';
import 'zk_private_chat.dart';
import 'zk_private_visual_colors.dart';

typedef ZkPrivateChatGet = Future<Object?> Function(String path);

class ZkPrivateChatIndex {
  final List<ZkLocalChatRecord> savedItems;
  final List<ZkLocalChatRecord> files;
  final bool incomplete;
  final int totalListedFiles;
  final int contentIndexedFiles;

  const ZkPrivateChatIndex({
    required this.savedItems,
    required this.files,
    required this.incomplete,
    this.totalListedFiles = 0,
    this.contentIndexedFiles = 0,
  });
}

class ZkPrivateChatIndexLoader {
  static const int maxSavedItems = 500;
  static const int maxFiles = 100;
  static const int maxTextFiles = 16;
  static const int maxTextFileBytes = 128 * 1024;
  static const int maxTotalTextBytes = 512 * 1024;
  static const int maxVisualFiles = 8;
  static const int maxTotalVisualBytes = 8 * 1024 * 1024;

  final SecretKey mvk;
  final ZkPrivateChatGet get;
  final bool Function() accessIsCurrent;
  final bool includeSavedItems;
  final int fileLimit;
  final int textFileLimit;
  final int textFileByteLimit;
  final int extractedTextByteLimit;
  final int totalTextByteLimit;
  final bool allowPartialFileListing;
  final bool paginateFiles;
  final String? visualQuery;

  /// Locally decrypted, proof-readable file metadata from this same session.
  /// It is never sent to a general AI request.
  final Future<List<ZkLocalChatRecord>> Function()? loadAdditionalFiles;

  const ZkPrivateChatIndexLoader({
    required this.mvk,
    required this.get,
    required this.accessIsCurrent,
    this.includeSavedItems = true,
    this.fileLimit = maxFiles,
    this.textFileLimit = maxTextFiles,
    this.textFileByteLimit = maxTextFileBytes,
    this.extractedTextByteLimit = maxTotalTextBytes,
    this.totalTextByteLimit = maxTotalTextBytes,
    this.allowPartialFileListing = false,
    this.paginateFiles = false,
    this.visualQuery,
    this.loadAdditionalFiles,
  });

  void _checkAccess() {
    if (!accessIsCurrent()) {
      throw StateError('Vault access changed during private search');
    }
  }

  Future<Object?> _get(String path) async {
    _checkAccess();
    final result = await get(path);
    _checkAccess();
    return result;
  }

  Future<ZkPrivateChatIndex> load() async {
    _checkAccess();
    var incomplete = false;
    final savedItems = <ZkLocalChatRecord>[];
    if (includeSavedItems) {
      final metadataKey = await VaultKeyHierarchy(mvk).metadataKey();
      _checkAccess();

      Future<String> decryptRequired(Object? encoded) async {
        if (encoded is! String || encoded.isEmpty) {
          throw const FormatException('Missing private item ciphertext');
        }
        final clear = await aesGcmUnwrap(metadataKey, b64urlDecode(encoded));
        _checkAccess();
        return utf8.decode(clear);
      }

      final itemResponse = await _get('/vault/ciphertext/vault-items');
      if (itemResponse is! List || itemResponse.length > maxSavedItems) {
        throw const FormatException('Private saved-item index is unavailable');
      }
      for (final raw in itemResponse) {
        _checkAccess();
        if (raw is! Map) {
          incomplete = true;
          continue;
        }
        try {
          final id = raw['item_id'];
          if (id is! int || id <= 0) {
            throw const FormatException('Invalid item ID');
          }
          final service = await decryptRequired(raw['service_ciphertext']);
          final type = await decryptRequired(raw['item_type_ciphertext']);
          final payload = jsonDecode(
            await decryptRequired(raw['payload_ciphertext']),
          );
          if (payload is! Map) {
            throw const FormatException('Invalid private item');
          }
          final notes =
              payload['notes'] is String ? payload['notes'] as String : '';
          final fields = payload['fields'];
          final extra = <String>[];
          if (fields is Map) {
            const searchable = {
              'username',
              'email',
              'url',
              'website',
              'account_name',
              'label',
              'description',
            };
            for (final entry in fields.entries) {
              if (!searchable.contains(entry.key.toString().toLowerCase())) {
                continue;
              }
              final value = entry.value;
              if (value is String) extra.add(value);
            }
          }
          final searchText = '$type $notes ${extra.join(' ')}';
          savedItems.add(
            ZkLocalChatRecord(
              kind: ZkLocalChatKind.savedItem,
              id: id.toString(),
              title: service.trim().isEmpty ? type : service,
              searchText: searchText.length > 8192
                  ? searchText.substring(0, 8192)
                  : searchText,
            ),
          );
        } catch (_) {
          incomplete = true;
        }
      }
    }

    if (fileLimit < 1 ||
        (paginateFiles && fileLimit > maxFiles) ||
        textFileLimit < 0 ||
        textFileByteLimit < 0 ||
        extractedTextByteLimit < 0 ||
        totalTextByteLimit < 0) {
      throw ArgumentError('Invalid private file scan limits');
    }
    var totalListedFiles = 0;
    Stream<Object?> fileRows() async* {
      if (!paginateFiles) {
        final listing = await _get('/vault/file-v2');
        if (listing is! Map || listing['files'] is! List) {
          throw const FormatException('Private file index is unavailable');
        }
        final rows = listing['files'] as List;
        totalListedFiles = rows.length;
        if (rows.length > fileLimit && !allowPartialFileListing) {
          throw const FormatException('Private file index exceeds safe limit');
        }
        if (rows.length > fileLimit) incomplete = true;
        for (final row in rows.take(fileLimit)) {
          yield row;
        }
        return;
      }

      String? cursor;
      final seenCursors = <String>{};
      do {
        final path = cursor == null
            ? '/vault/file-v2?limit=$fileLimit'
            : '/vault/file-v2?limit=$fileLimit&cursor=$cursor';
        final listing = await _get(path);
        if (listing is! Map || listing['files'] is! List) {
          throw const FormatException('Private file index is unavailable');
        }
        final rows = listing['files'] as List;
        if (!listing.containsKey('next_cursor')) {
          // An older server ignores the new query arguments. Preserve the
          // previous bounded behavior until that server is upgraded.
          totalListedFiles = rows.length;
          if (rows.length > fileLimit && !allowPartialFileListing) {
            throw const FormatException('Private file index exceeds safe limit');
          }
          if (rows.length > fileLimit) incomplete = true;
          for (final row in rows.take(fileLimit)) {
            yield row;
          }
          return;
        }
        if (rows.length > fileLimit) {
          throw const FormatException('Private file page exceeds safe limit');
        }
        final next = listing['next_cursor'];
        if (next != null &&
            (next is! String ||
                next.isEmpty ||
                next.length > 512 ||
                !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(next) ||
                rows.isEmpty ||
                !seenCursors.add(next))) {
          throw const FormatException('Invalid private file page cursor');
        }
        totalListedFiles += rows.length;
        for (final row in rows) {
          yield row;
        }
        if (next == null) return;
        cursor = next;
      } while (true);
    }

    final reader = FileV2Reader(
      mvk: mvk,
      get: (path) async {
        final result = await _get(path);
        if (result is! Map) {
          throw const FormatException('Invalid private file response');
        }
        return Map<String, dynamic>.from(result);
      },
    );
    final files = <ZkLocalChatRecord>[];
    var textFiles = 0;
    var textBytes = 0;
    var contentIndexedFiles = 0;
    final searchPixels = visualQuery != null &&
        ZkVisualColorQuery.tryParse(visualQuery!) != null;
    final searchSavedAudioText =
        visualQuery != null &&
        ZkLocalChatRouter.searchesSavedRecordingText(visualQuery!);
    final searchSavedDocumentText =
        visualQuery != null &&
        ZkLocalChatRouter.searchesSavedDocumentText(visualQuery!);
    var visualFiles = 0;
    var visualBytes = 0;
    await for (final row in fileRows()) {
      _checkAccess();
      if (row is! Map || row['file_id'] is! String) {
        incomplete = true;
        continue;
      }
      // Only verified records have a guaranteed PIN-free file viewer path.
      // A staged record must never become a card that can fall back to a
      // legacy raw-PIN download when tapped.
      if (row['verification_state'] != 'client_verified' ||
          (row['lifecycle_state'] != 'legacy_migration_retired' &&
              row['lifecycle_state'] != 'client_v2_ready')) {
        incomplete = true;
        continue;
      }
      try {
        final manifest = await reader.readManifest(row['file_id'] as String);
        _checkAccess();
        var content = '';
        var fullTextRead = false;
        final isText = _isTextFile(manifest.contentType, manifest.displayName);
        if (isText &&
            manifest.totalBytes <= textFileByteLimit &&
            textFiles < textFileLimit &&
            textBytes + manifest.totalBytes <= totalTextByteLimit) {
          final download = await reader.download(manifest.fileId);
          try {
            _checkAccess();
            content = utf8.decode(download.bytes);
          } finally {
            download.bytes.fillRange(0, download.bytes.length, 0);
          }
          fullTextRead = true;
          textFiles++;
          textBytes += manifest.totalBytes;
        } else if (isText) {
          incomplete = true;
        }
        // A retired legacy file may carry its old OCR, document text, or
        // transcript inside the client-encrypted V2 manifest. Search that
        // text only on this device when full text was not already read.
        final extracted = manifest.extractedText;
        if (!fullTextRead && extracted != null && extracted.isNotEmpty) {
          final extractedBytes = utf8.encode(extracted).length;
          if (extractedBytes <= extractedTextByteLimit &&
              textFiles < textFileLimit &&
              textBytes + extractedBytes <= totalTextByteLimit) {
            content = extracted;
            textFiles++;
            textBytes += extractedBytes;
            fullTextRead = true;
          } else {
            incomplete = true;
          }
        }
        // A speech-content question cannot be answered from the recording's
        // name or description. Report this scan as partial when its saved
        // text is missing, even though metadata can still be displayed.
        if (searchSavedAudioText &&
            mediaKindFor(manifest.contentType, manifest.displayName) ==
                ZkLocalMediaKind.audio &&
            !fullTextRead) {
          incomplete = true;
        }
        if (searchSavedDocumentText &&
            mediaKindFor(manifest.contentType, manifest.displayName) ==
                ZkLocalMediaKind.document &&
            !fullTextRead) {
          incomplete = true;
        }
        final description = manifest.userDescription ?? '';
        if (fullTextRead || description.isNotEmpty) contentIndexedFiles++;
        Set<String> visualColors = const {};
        var visualAnalyzed = false;
        if (searchPixels &&
            mediaKindFor(manifest.contentType, manifest.displayName) ==
                ZkLocalMediaKind.photo) {
          if (visualFiles >= maxVisualFiles ||
              manifest.totalBytes > ZkPrivateVisualColors.maxEncodedBytes ||
              visualBytes + manifest.totalBytes > maxTotalVisualBytes) {
            incomplete = true;
          } else {
            visualFiles++;
            visualBytes += manifest.totalBytes;
            try {
              final downloaded = await reader.download(manifest.fileId);
              try {
                _checkAccess();
                final found = await ZkPrivateVisualColors.analyzeOffUi(
                  downloaded.bytes,
                  mimeType: manifest.contentType,
                );
                _checkAccess();
                if (found == null) {
                  incomplete = true;
                } else {
                  visualColors = found;
                  visualAnalyzed = true;
                }
              } finally {
                downloaded.bytes.fillRange(0, downloaded.bytes.length, 0);
              }
            } catch (_) {
              _checkAccess();
              incomplete = true;
            }
          }
        }
        files.add(
          ZkLocalChatRecord(
            kind: ZkLocalChatKind.file,
            id: manifest.fileId,
            title: manifest.displayName,
            searchText: description.isEmpty ? content : '$description $content',
            readableText: fullTextRead ? content : null,
            mimeType: manifest.contentType,
            mediaKind: mediaKindFor(manifest.contentType, manifest.displayName),
            visualColors: visualColors,
            visualAnalyzed: visualAnalyzed,
          ),
        );
      } catch (_) {
        incomplete = true;
      }
    }
    if (loadAdditionalFiles != null) {
      final additional = await loadAdditionalFiles!();
      _checkAccess();
      if (additional.length > 500) {
        throw const FormatException('Private file metadata exceeds safe limit');
      }
      final knownIds = files.map((file) => file.id).toSet();
      final additionalIds = <String>{};
      for (final file in additional) {
        if (file.kind != ZkLocalChatKind.file ||
            file.id.isEmpty ||
            !additionalIds.add(file.id)) {
          throw const FormatException('Private file metadata is invalid');
        }
        if (knownIds.add(file.id)) {
          files.add(file);
          if (searchSavedAudioText &&
              file.mediaKind == ZkLocalMediaKind.audio) {
            // Proof-readable older metadata has no verified V2 saved-text
            // source, even if its filename resembles the requested phrase.
            incomplete = true;
          }
          if (searchSavedDocumentText &&
              file.mediaKind == ZkLocalMediaKind.document) {
            // A proof-readable older title is not verified document text.
            incomplete = true;
          }
          if (searchPixels && file.mediaKind == ZkLocalMediaKind.photo) {
            // Proof-readable legacy metadata does not provide a verified V2
            // byte path for the bounded pixel scanner.
            incomplete = true;
          }
        }
      }
    }
    _checkAccess();
    return ZkPrivateChatIndex(
      savedItems: savedItems,
      files: files,
      incomplete: incomplete,
      totalListedFiles:
          totalListedFiles > files.length ? totalListedFiles : files.length,
      contentIndexedFiles: contentIndexedFiles,
    );
  }

  static bool _isTextFile(String? mime, String name) {
    final lowerMime = (mime ?? '').toLowerCase();
    final lowerName = name.toLowerCase();
    return lowerMime.startsWith('text/') ||
        lowerMime == 'application/json' ||
        lowerMime == 'application/csv' ||
        lowerName.endsWith('.txt') ||
        lowerName.endsWith('.md') ||
        lowerName.endsWith('.json') ||
        lowerName.endsWith('.csv');
  }

  static ZkLocalMediaKind mediaKindFor(String? mime, String name) {
    final lowerMime = (mime ?? '').toLowerCase();
    final lowerName = name.toLowerCase();
    if (lowerMime.startsWith('image/') ||
        RegExp(r'\.(jpg|jpeg|png|heic|webp|gif)$').hasMatch(lowerName)) {
      return ZkLocalMediaKind.photo;
    }
    if (lowerMime.startsWith('video/') ||
        RegExp(r'\.(mp4|mov|m4v|webm)$').hasMatch(lowerName)) {
      return ZkLocalMediaKind.video;
    }
    if (lowerMime.startsWith('audio/') ||
        RegExp(r'\.(m4a|mp3|wav|aac|ogg)$').hasMatch(lowerName)) {
      return ZkLocalMediaKind.audio;
    }
    if (lowerMime == 'application/pdf' ||
        lowerMime == 'application/json' ||
        lowerMime == 'application/csv' ||
        lowerMime == 'application/msword' ||
        lowerMime == 'application/rtf' ||
        lowerMime == 'application/vnd.ms-excel' ||
        lowerMime == 'application/vnd.ms-powerpoint' ||
        lowerMime.startsWith(
            'application/vnd.openxmlformats-officedocument.') ||
        lowerMime.startsWith('application/vnd.oasis.opendocument.') ||
        lowerMime.startsWith('text/') ||
        RegExp(r'\.(pdf|txt|md|json|csv|rtf|odt|ods|odp|doc|docx|xls|xlsx|ppt|pptx)$')
            .hasMatch(lowerName)) {
      return ZkLocalMediaKind.document;
    }
    return ZkLocalMediaKind.other;
  }
}
