/// Owner-visible private search packets. Building these never calls the API.
/// The server receives only a SHA-256 digest and V2 file IDs before Approve.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'zk_private_chat.dart';
import 'zk_private_credential_scan.dart';

class ZkPrivateProviderEvidence {
  final String kind;
  final String previewJson;
  final String digest;
  final List<String> sourceFileIds;

  const ZkPrivateProviderEvidence._({
    required this.kind,
    required this.previewJson,
    required this.digest,
    required this.sourceFileIds,
  });

  Map<String, dynamic> get approval => <String, dynamic>{
        'mode': 'private',
        'kind': kind,
        'preview_json': previewJson,
        'digest': digest,
        'source_file_ids': sourceFileIds,
      };

  static ZkPrivateProviderEvidence? _build(
    String kind,
    Map<String, dynamic> packet,
    List<String> fileIds,
  ) {
    final preview = jsonEncode(packet);
    if (utf8.encode(preview).length > 16000 ||
        (kind != 'private_memory' && fileIds.isEmpty) ||
        fileIds.length > 32) {
      return null;
    }
    return ZkPrivateProviderEvidence._(
      kind: kind,
      previewJson: preview,
      digest: sha256.convert(utf8.encode(preview)).toString(),
      sourceFileIds: List<String>.unmodifiable(fileIds),
    );
  }

  static ZkPrivateProviderEvidence? forFiles({
    required String question,
    required List<ZkLocalChatRecord> matches,
    required bool incomplete,
  }) {
    final allFiles = matches
        .where((r) => r.kind == ZkLocalChatKind.file)
        .toList(growable: false);
    final files = allFiles.take(12).toList(growable: false);
    if (files.isEmpty) return null;
    return _build(
        'private_files',
        <String, dynamic>{
          'kind': 'private_files',
          'user_question':
              question.length > 500 ? question.substring(0, 500) : question,
          'matches': <Map<String, dynamic>>[
            for (final file in files)
              <String, dynamic>{
                'file_name': file.title.length > 240
                    ? file.title.substring(0, 240)
                    : file.title,
                'media_kind': file.mediaKind.name,
                if (file.searchText.trim().isNotEmpty)
                  'excerpt': file.searchText.length > 350
                      ? file.searchText.substring(0, 350)
                      : file.searchText,
              },
          ],
          'listed_match_count': allFiles.length,
          'scan_incomplete': incomplete,
        },
        files.map((f) => f.id).toSet().toList(growable: false));
  }

  static ZkPrivateProviderEvidence? forCredentials({
    required String question,
    required ZkPrivateCredentialScanResult scan,
  }) {
    final files = scan.matches.take(12).toList(growable: false);
    if (files.isEmpty) return null;
    return _build(
        'private_credentials',
        <String, dynamic>{
          'kind': 'private_credentials',
          'user_question':
              question.length > 500 ? question.substring(0, 500) : question,
          'possible_file_names': <String>[
            for (final file in files)
              file.title.length > 240
                  ? file.title.substring(0, 240)
                  : file.title,
          ],
          'possible_file_count': scan.matches.length,
          'ready_files_checked': scan.readyFilesChecked,
          'text_files_checked': scan.textFilesChecked,
          'listed_files': scan.listedFiles,
          'scan_incomplete':
              scan.incomplete || scan.textFilesChecked < scan.readyFilesChecked,
        },
        files.map((f) => f.id).toSet().toList(growable: false));
  }

  static ZkPrivateProviderEvidence? forMemory({
    required String question,
    required String localReply,
  }) {
    if (localReply.trim().isEmpty) return null;
    return _build('private_memory', <String, dynamic>{
      'kind': 'private_memory',
      'user_question':
          question.length > 500 ? question.substring(0, 500) : question,
      'local_result':
          localReply.length > 6000 ? localReply.substring(0, 6000) : localReply,
    }, const <String>[]);
  }
}
