import 'dart:convert';

/// Normalize a client-encrypted folder path before it enters a V2 manifest.
/// The server receives only the encrypted manifest and cannot validate it.
String? normalizePrivateRelativePath(String? raw, {int maxBytes = 1024}) {
  if (raw == null) return null;
  final candidate = raw.trim().replaceAll('\\', '/');
  if (candidate.isEmpty ||
      candidate.startsWith('/') ||
      RegExp(r'^[A-Za-z]:').hasMatch(candidate) ||
      candidate.contains('\u0000') ||
      candidate.contains('\r') ||
      candidate.contains('\n') ||
      utf8.encode(candidate).length > maxBytes) {
    throw const FormatException('Invalid private folder path');
  }
  final segments = <String>[];
  for (final segment in candidate.split('/')) {
    if (segment.isEmpty) continue;
    if (segment == '.' || segment == '..') {
      throw const FormatException('Invalid private folder path');
    }
    segments.add(segment);
  }
  if (segments.isEmpty) {
    throw const FormatException('Invalid private folder path');
  }
  return segments.join('/');
}
