import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../pages/skip_segment_editor_page.dart';
import '../player/player_widgets.dart';
import '../providers/playback_providers.dart';
import '../services/sponsorblock_service.dart';

/// Starts a skip segment, or ends the one being marked. Used by the video
/// player's controls; the audio panel reaches the same actions through More.
class SegmentMarkButton extends ConsumerWidget {
  final Color activeColor;
  final Color inactiveColor;
  final double iconSize;
  final bool showLabel;
  final VoidCallback? onAction;

  const SegmentMarkButton({
    super.key,
    this.activeColor = const Color(0xFF2196F3),
    this.inactiveColor = const Color(0xFF888888),
    this.iconSize = 22,
    this.showLabel = false,
    this.onAction,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pending =
        ref.watch(pendingSegmentMarkStartProvider).valueOrNull != null;
    return PlayerActionButton(
      icon: pending ? Icons.bookmark : Icons.bookmark_add_outlined,
      label: pending ? 'End segment' : 'Add skip segment',
      tooltip:
          pending
              ? 'End segment: mark where the part to skip ends'
              : 'Add skip segment: mark where the part to skip starts',
      toggled: pending,
      showLabel: showLabel,
      activeColor: activeColor,
      inactiveColor: inactiveColor,
      iconSize: iconSize,
      onPressed: () async {
        if (pending) {
          await finishSkipSegment(context, ref);
        } else {
          await startSkipSegment(context, ref);
        }
        // The picker may outlive the video view (it opens on the root
        // navigator); a view that is gone has nothing to keep open.
        if (context.mounted) onAction?.call();
      },
    );
  }
}

/// Marks the current position as the start of a skip segment. The pending
/// mark (see [pendingSegmentMarkStartProvider]) is the confirmation.
Future<void> startSkipSegment(BuildContext context, WidgetRef ref) async {
  final result = await ref
      .read(playbackServiceProvider)
      .markLocalSegmentBoundary('sponsor');
  // The active bookmark immediately confirms the start. In particular,
  // avoid a SnackBar here because it covers the video controls and makes
  // it impossible to finish very short segments promptly.
  if (context.mounted && result.error != null) {
    _showSegmentMessage(context, result.error!);
  }
}

/// Ends the pending skip segment at the current position: asks for its
/// category (or to discard it) and saves it.
Future<void> finishSkipSegment(BuildContext context, WidgetRef ref) async {
  final svc = ref.read(playbackServiceProvider);
  // The file being marked (its own row, not a chapter shown as a track),
  // for Fine-tune; read before the picker, which the track may change
  // under.
  final track = svc.currentItem?.track ?? svc.currentTrack;
  final category = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: const Color(0xFF2A2A2A),
    isScrollControlled: true,
    builder:
        (context) => SafeArea(
          child: FractionallySizedBox(
            heightFactor: 0.9,
            child: SegmentCategoryPicker(
              onCategorySelected:
                  (category) => Navigator.pop(context, category),
              onDiscard: () {
                svc.cancelLocalSegmentMark();
                Navigator.pop(context);
              },
            ),
          ),
        ),
  );
  if (category == null) return;

  final result = await svc.markLocalSegmentBoundary(category);
  if (!context.mounted) return;
  final error = result.error;
  if (error != null) {
    _showSegmentMessage(context, error);
    return;
  }
  _showSegmentMessage(
    context,
    'Segment saved as ${sponsorBlockCategoryLabels[category] ?? category}',
    // Opens the full editor on the segment just marked, to fine-tune it.
    action:
        track == null || track.filePath == null
            ? null
            : SnackBarAction(
              label: 'Fine-tune',
              onPressed: () {
                if (!context.mounted) return;
                unawaited(
                  openSkipSegmentEditor(
                    context,
                    ref,
                    track,
                    focusSegmentId: result.segmentId,
                  ),
                );
              },
            ),
  );
}

void _showSegmentMessage(
  BuildContext context,
  String message, {
  SnackBarAction? action,
}) {
  ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message), action: action));
}

/// Scrollable category selector shared by the audio and video segment marker.
///
/// A fixed-height sheet keeps every SponsorBlock type reachable in landscape
/// video playback, where a full list of tiles does not fit onscreen.
class SegmentCategoryPicker extends StatelessWidget {
  final ValueChanged<String> onCategorySelected;

  /// Shows a Discard button ([discardLabel]) when set.
  final VoidCallback? onDiscard;
  final String title;

  /// The category picked now, which gets a check mark.
  final String? selected;
  final String discardLabel;

  const SegmentCategoryPicker({
    super.key,
    required this.onCategorySelected,
    this.onDiscard,
    this.title = 'Segment category',
    this.selected,
    this.discardLabel = 'Discard segment',
  });

  @override
  Widget build(BuildContext context) {
    final onDiscard = this.onDiscard;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            title,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const Divider(height: 1, color: Color(0xFF444444)),
        Expanded(
          child: ListView.builder(
            padding: EdgeInsets.zero,
            itemCount: sponsorBlockCategories.length,
            itemBuilder: (context, index) {
              final category = sponsorBlockCategories[index];
              return ListTile(
                key: ValueKey('segment-category-$category'),
                leading: Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: Color(
                      sponsorBlockCategoryColors[category] ?? 0xFF888888,
                    ),
                    borderRadius: BorderRadius.circular(2),
                    border: Border.all(color: const Color(0xFF555555)),
                  ),
                ),
                title: Text(
                  sponsorBlockCategoryLabels[category] ?? category,
                  style: const TextStyle(color: Colors.white),
                ),
                trailing:
                    category == selected
                        ? const Icon(Icons.check, color: Color(0xFF2196F3))
                        : null,
                selected: category == selected,
                onTap: () => onCategorySelected(category),
              );
            },
          ),
        ),
        if (onDiscard != null) ...[
          const Divider(height: 1, color: Color(0xFF444444)),
          TextButton(
            key: const ValueKey('discard-segment'),
            style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
            onPressed: onDiscard,
            child: Text(discardLabel),
          ),
        ],
      ],
    );
  }
}
