import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/chapters.dart';
import 'editor_style.dart';

/// A note across the top of an editor (the file could not be opened, …),
/// with Retry when [onRetry] is given.
class EditorBanner extends StatelessWidget {
  const EditorBanner({super.key, required this.text, this.onRetry});

  final String text;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: const Color(0xFF3A2E1E),
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      child: Row(
        children: [
          const Icon(Icons.info_outline, size: 18, color: Color(0xFFFFB74D)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(color: Color(0xFFDDDDDD), fontSize: 13),
            ),
          ),
          if (onRetry != null)
            TextButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      ),
    );
  }
}

/// What is on either side of the selected boundary: a caption over a
/// title on each side. An emphasised side names a chapter or segment; the
/// other reads as a plain description ("Start of the file", "Plays").
class EdgeLabels extends StatelessWidget {
  const EdgeLabels({
    super.key,
    required this.leftCaption,
    required this.left,
    required this.leftEmphasis,
    required this.rightCaption,
    required this.right,
    required this.rightEmphasis,
  });

  final String leftCaption;
  final String left;
  final bool leftEmphasis;
  final String rightCaption;
  final String right;
  final bool rightEmphasis;

  @override
  Widget build(BuildContext context) {
    Widget side(String caption, String title, bool emphasis, TextAlign align) =>
        Column(
          crossAxisAlignment:
              align == TextAlign.end
                  ? CrossAxisAlignment.end
                  : CrossAxisAlignment.start,
          children: [
            Text(
              caption,
              style: const TextStyle(color: EditorColors.muted, fontSize: 11),
            ),
            Text(
              title,
              textAlign: align,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: emphasis ? FontWeight.w500 : null,
                color: emphasis ? Colors.white : EditorColors.muted,
                fontStyle: emphasis ? null : FontStyle.italic,
              ),
            ),
          ],
        );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: side(leftCaption, left, leftEmphasis, TextAlign.end)),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Icon(
              Icons.vertical_align_center,
              size: 20,
              color: EditorColors.boundary,
            ),
          ),
          Expanded(
            child: side(rightCaption, right, rightEmphasis, TextAlign.start),
          ),
        ],
      ),
    );
  }
}

/// A small rounded tag in [color], such as where a chapter came from.
class EditorBadge extends StatelessWidget {
  const EditorBadge({super.key, required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: Color.lerp(color, Colors.white, 0.4),
          fontSize: 11,
        ),
      ),
    );
  }
}

/// A big listen button: icon over label, lit while it plays.
class ListenButton extends StatelessWidget {
  const ListenButton({
    super.key,
    required this.icon,
    required this.label,
    required this.active,
    required this.playing,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final bool playing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final foreground =
        !enabled
            ? const Color(0xFF666666)
            : active
            ? EditorColors.boundary
            : Colors.white;
    return Material(
      color:
          active
              ? EditorColors.boundary.withValues(alpha: 0.16)
              : EditorColors.track,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: active ? EditorColors.boundary : Colors.transparent,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 62,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(playing ? Icons.stop : icon, color: foreground),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    style: TextStyle(color: foreground, fontSize: 13),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "−1 s", "+0.1 s" or "+10 ms": a nudge step.
String nudgeLabel(int ms) {
  final sign = ms < 0 ? '−' : '+';
  final abs = ms.abs();
  return abs >= 1000
      ? '$sign${abs ~/ 1000} s'
      : abs >= 100
      ? '$sign${abs / 1000} s'
      : '$sign$abs ms';
}

/// A nudge button: a tap moves once, holding it keeps moving.
class NudgeButton extends StatefulWidget {
  const NudgeButton({
    super.key,
    required this.label,
    required this.tooltip,
    required this.onTap,
    required this.onHoldStart,
    required this.onHoldStep,
    required this.onHoldEnd,
  });

  final String label;
  final String tooltip;
  final VoidCallback onTap;
  final VoidCallback onHoldStart;
  final VoidCallback onHoldStep;
  final VoidCallback onHoldEnd;

  @override
  State<NudgeButton> createState() => _NudgeButtonState();
}

class _NudgeButtonState extends State<NudgeButton> {
  Timer? _repeat;

  @override
  void dispose() {
    _repeat?.cancel();
    super.dispose();
  }

  void _start() {
    widget.onHoldStart();
    widget.onHoldStep();
    _repeat = Timer.periodic(
      const Duration(milliseconds: 90),
      (_) => widget.onHoldStep(),
    );
  }

  void _stop() {
    if (_repeat == null) return;
    _repeat?.cancel();
    _repeat = null;
    widget.onHoldEnd();
  }

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      excludeFromSemantics: true,
      child: GestureDetector(
        onLongPressStart: (_) => _start(),
        onLongPressEnd: (_) => _stop(),
        onLongPressCancel: _stop,
        child: Material(
          color: EditorColors.track,
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            child: SizedBox(
              height: 46,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      widget.label,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        fontFeatures: tabularFigures,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Asks for an exact time. Pops with it in milliseconds, or null.
class BoundaryTimeDialog extends StatefulWidget {
  const BoundaryTimeDialog({
    super.key,
    required this.initialMs,
    required this.fileMs,
    this.title = 'Boundary time',
  });

  final int initialMs;

  /// The file's length, for the format of the time.
  final int fileMs;
  final String title;

  @override
  State<BoundaryTimeDialog> createState() => _BoundaryTimeDialogState();
}

class _BoundaryTimeDialogState extends State<BoundaryTimeDialog> {
  late final _controller = TextEditingController(
    text: preciseTime(widget.initialMs, fileMs: widget.fileMs),
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final ms = parseChapterTimestamp(_controller.text);
    if (ms == null) {
      setState(() => _error = 'Use minutes:seconds, like 3:25.250');
      return;
    }
    Navigator.pop(context, ms);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      key: const ValueKey('editor-time-field'),
      controller: _controller,
      autofocus: true,
      keyboardType: TextInputType.datetime,
      onSubmitted: (_) => _submit(),
      decoration: InputDecoration(
        labelText: 'Time (m:ss.mmm or h:mm:ss.mmm)',
        errorText: _error,
        errorMaxLines: 2,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Move')),
    ],
  );
}
