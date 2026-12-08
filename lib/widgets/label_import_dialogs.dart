import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/label_file_import.dart';
import 'label_widgets.dart';

const _muted = Color(0xFF888888);

final _numberFormat = NumberFormat('#,##0', 'en_US');

String _count(int n, String one, String many) =>
    '${_numberFormat.format(n)} ${n == 1 ? one : many}';

/// Asks whether to import a labels file, saying what it would do: the
/// labels it makes, how many files and chapters get labels, and the
/// entries that match nothing. Returns whether to go ahead.
Future<bool> showLabelImportPreview(
  BuildContext context,
  LabelFilePlan plan,
) async {
  String line(int count, int already) {
    final text = '${_numberFormat.format(count - already)} to label';
    if (already == 0) return text;
    return '$text · ${_numberFormat.format(already)} already '
        '${already == 1 ? 'has' : 'have'} these labels';
  }

  final result = await showDialog<bool>(
    context: context,
    builder:
        (dialogContext) => AlertDialog(
          title: const Text('Import labels?'),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(
              shrinkWrap: true,
              children: [
                if (!plan.hasChanges)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: Text(
                      'Everything in this file is already labelled.',
                      key: ValueKey('label-import-nothing'),
                    ),
                  ),
                if (plan.newLabels.isNotEmpty) ...[
                  Text(
                    'New labels (${_numberFormat.format(plan.newLabels.length)})',
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    key: const ValueKey('label-import-new'),
                    spacing: 12,
                    runSpacing: 6,
                    children: [
                      for (final label in plan.newLabels)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            LabelSwatch(color: label.color, size: 14),
                            const SizedBox(width: 6),
                            Text(label.name),
                          ],
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
                if (plan.reusedLabels.isNotEmpty) ...[
                  Text(
                    'Already in your library: '
                    '${plan.reusedLabels.map((l) => l.name).join(', ')}',
                    style: const TextStyle(color: _muted),
                  ),
                  const SizedBox(height: 12),
                ],
                Text(
                  'Files: ${line(plan.files, plan.filesAlready)}',
                  key: const ValueKey('label-import-files'),
                ),
                const SizedBox(height: 4),
                Text(
                  'Chapters: ${line(plan.chapters, plan.chaptersAlready)}',
                  key: const ValueKey('label-import-chapters'),
                ),
                if (plan.skipped.isNotEmpty) _SkippedList(plan.skipped),
                const SizedBox(height: 12),
                const Text(
                  'Labels are only added. Nothing loses a label.',
                  style: TextStyle(color: _muted),
                ),
              ],
            ),
          ),
          actions: [
            if (plan.hasChanges) ...[
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                key: const ValueKey('label-import-confirm'),
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Import'),
              ),
            ] else
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Close'),
              ),
          ],
        ),
  );
  return result == true;
}

/// Says what importing a labels file did.
Future<void> showLabelImportResult(
  BuildContext context,
  LabelFileResult result,
) async {
  final labelled = [
    if (result.filesLabelled > 0) _count(result.filesLabelled, 'file', 'files'),
    if (result.chaptersLabelled > 0)
      _count(result.chaptersLabelled, 'chapter', 'chapters'),
  ];
  await showDialog<void>(
    context: context,
    builder:
        (dialogContext) => AlertDialog(
          title: const Text('Labels imported'),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(
              shrinkWrap: true,
              children: [
                if (result.labelsCreated > 0)
                  Text(
                    'Made ${_count(result.labelsCreated, 'new label', 'new labels')}.',
                    key: const ValueKey('label-import-made'),
                  ),
                if (labelled.isNotEmpty)
                  Text(
                    'Labelled ${labelled.join(' and ')}.',
                    key: const ValueKey('label-import-labelled'),
                  ),
                if (result.alreadyLabelled > 0)
                  Text(
                    '${_numberFormat.format(result.alreadyLabelled)} already '
                    'had these labels.',
                    style: const TextStyle(color: _muted),
                  ),
                if (result.labelsCreated == 0 && labelled.isEmpty)
                  const Text('Nothing new to label.'),
                if (result.skipped.isNotEmpty) _SkippedList(result.skipped),
              ],
            ),
          ),
          actions: [
            FilledButton(
              key: const ValueKey('label-import-done'),
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('OK'),
            ),
          ],
        ),
  );
}

/// One line saying what importing a labels file did, for a SnackBar.
String labelImportResultText(LabelFileResult result) {
  final parts = [
    if (result.labelsCreated > 0)
      _count(result.labelsCreated, 'new label', 'new labels'),
    if (result.filesLabelled > 0) _count(result.filesLabelled, 'file', 'files'),
    if (result.chaptersLabelled > 0)
      _count(result.chaptersLabelled, 'chapter', 'chapters'),
  ];
  final text =
      parts.isEmpty
          ? 'Imported labels: nothing new.'
          : 'Imported labels: ${parts.join(', ')}.';
  if (result.skipped.isEmpty) return text;
  return '$text ${_numberFormat.format(result.skipped.length)} not found.';
}

/// The entries of a labels file that matched nothing, folded away.
class _SkippedList extends StatelessWidget {
  const _SkippedList(this.skipped);

  final List<LabelFileSkip> skipped;

  @override
  Widget build(BuildContext context) {
    return ExpansionTile(
      key: const ValueKey('label-import-skipped'),
      tilePadding: EdgeInsets.zero,
      childrenPadding: EdgeInsets.zero,
      title: Text(
        'Not found: ${_numberFormat.format(skipped.length)} (skipped)',
        style: const TextStyle(color: Color(0xFFE57373)),
      ),
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 280),
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: skipped.length,
            itemBuilder: (context, index) {
              final skip = skipped[index];
              return ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(skip.title),
                subtitle: Text(
                  skip.playlist.isEmpty
                      ? skip.reason.text
                      : '${skip.playlist} · ${skip.reason.text}',
                  style: const TextStyle(color: _muted),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
