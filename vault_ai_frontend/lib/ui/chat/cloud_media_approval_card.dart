import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'chat_models.dart';

/// Shows the exact media target before any image bytes leave the vault.
class CloudMediaApprovalCard extends StatefulWidget {
  final ChatMessage message;
  final VoidCallback? onOpenFile;
  final FutureOr<void> Function()? onApprove;

  const CloudMediaApprovalCard({
    super.key,
    required this.message,
    this.onOpenFile,
    this.onApprove,
  });

  @override
  State<CloudMediaApprovalCard> createState() => _CloudMediaApprovalCardState();
}

class _CloudMediaApprovalCardState extends State<CloudMediaApprovalCard> {
  bool _submitted = false;
  bool _dismissed = false;

  @override
  Widget build(BuildContext context) {
    final payload = widget.message.payload ?? const <String, dynamic>{};
    final digest = payload['media_sha256']?.toString() ?? '';
    final question = payload['question']?.toString() ?? '';
    final searchQuery = payload['search_query']?.toString() ?? '';
    final isPdf = payload['kind'] == 'pdf';
    final pageCount = payload['page_count'];
    final pageHashes = payload['page_sha256'];
    final thumbnail = payload['thumbnail_jpeg_base64']?.toString() ?? '';
    final pageThumbnails = payload['page_thumbnails_jpeg_base64'];
    final size = payload['size_bytes'];
    final theme = Theme.of(context);
    Widget? preview;
    if (thumbnail.isNotEmpty && thumbnail.length <= 200000) {
      try {
        preview = ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Image.memory(
            base64Decode(thumbnail),
            height: 200,
            width: 300,
            fit: BoxFit.contain,
            errorBuilder: (_, __, ___) => const SizedBox.shrink(),
          ),
        );
      } catch (_) {
        preview = null;
      }
    }
    return Card(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 460,
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: SingleChildScrollView(child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Review before sending to OpenAI',
                  style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              Text(widget.message.fileName ??
                  (isPdf ? 'Selected PDF' : 'Selected image')),
              if (preview != null) ...[
                const SizedBox(height: 12),
                preview,
              ],
              if (isPdf && pageThumbnails is List)
                ...pageThumbnails.asMap().entries.map((entry) {
                  final encoded = entry.value?.toString() ?? '';
                  if (encoded.isEmpty || encoded.length > 200000) {
                    return const SizedBox.shrink();
                  }
                  try {
                    return Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Page ${entry.key + 1} preview'),
                          Image.memory(
                            base64Decode(encoded),
                            height: 200, width: 300,
                            fit: BoxFit.contain,
                            errorBuilder: (_, __, ___) =>
                                const SizedBox.shrink(),
                          ),
                        ],
                      ),
                    );
                  } catch (_) {
                    return const SizedBox.shrink();
                  }
                }),
              const SizedBox(height: 12),
              if (searchQuery.isNotEmpty) ...[
                Text('Vault search: $searchQuery'),
                const SizedBox(height: 8),
              ],
              Text('Question: $question'),
              const SizedBox(height: 8),
              Text(isPdf
                  ? 'Rendered pages: ${pageCount ?? '?'}; '
                    '${size ?? '?'} bytes total'
                  : 'Normalized image: ${size ?? '?'} bytes'),
              const SizedBox(height: 4),
              SelectableText(
                  isPdf ? 'Source PDF SHA-256: $digest' : 'SHA-256: $digest',
                  style: theme.textTheme.bodySmall),
              if (isPdf && pageHashes is List)
                ...pageHashes.asMap().entries.map((entry) =>
                    SelectableText(
                      'Page ${entry.key + 1} SHA-256: ${entry.value}',
                      style: theme.textTheme.bodySmall,
                    )),
              const SizedBox(height: 12),
              Text(_submitted
                  ? 'Approval submitted. The result will appear in chat.'
                  : 'View the full file before approving. The previews '
                    'are smaller for display. Approving sends the '
                    'normalized image or the listed rendered PDF pages, '
                    'plus the question above, to OpenAI once. The hashes '
                    'bind the exact bytes. Nothing has been sent yet. '
                    'Approval expires in five minutes. '
                    '${searchQuery.isNotEmpty ? 'The search will resume with this approved result; other media may still need approval.' : ''}'),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (widget.onOpenFile != null)
                    OutlinedButton(
                      onPressed: widget.onOpenFile,
                      child: const Text('View file'),
                    ),
                  FilledButton(
                    onPressed: _submitted || _dismissed ||
                            widget.onApprove == null
                        ? null
                        : () async {
                            setState(() => _submitted = true);
                            try {
                              await widget.onApprove?.call();
                            } catch (_) {
                              if (mounted) setState(() => _submitted = false);
                            }
                          },
                    child: Text(isPdf
                        ? 'Send these pages once' : 'Send this image once'),
                  ),
                  TextButton(
                    onPressed: _submitted || _dismissed
                        ? null
                        : () => setState(() => _dismissed = true),
                    child: const Text('Keep private'),
                  ),
                ],
              ),
              if (_dismissed) const Text('Nothing was sent.'),
            ],
          ),
        )),
      ),
    );
  }
}
