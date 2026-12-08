import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/database.dart';
import '../providers/playback_providers.dart';
import '../services/chapter_playback.dart';
import '../services/lyrics/lyrics_cursor.dart';

/// The mark behind the line being sung: the app's accent at 0.2, as the
/// timing sheet used before.
const lyricsBandColor = Color(0x332196F3);

/// The mark while a line has lasted [lyricsRestAfterMs] (probably a gap).
const lyricsBandRestingColor = Color(0x142196F3);
const lyricsBandRadius = Radius.circular(8);

/// Space between the mark and the list's sides.
const lyricsBandInset = 8.0;

/// How long a manual scroll stops the list from following the song, as on
/// the playlist page.
const _userScrollGrace = Duration(seconds: 4);
const _glideDuration = Duration(milliseconds: 300);

/// Builds one line; [current] is true while it is being sung.
typedef TimedLyricsLineBuilder =
    Widget Function(BuildContext context, int index, bool current);

/// The lines of a lyrics doc, with one mark that glides to the line being
/// sung while the player plays [span]. With [follow], the list keeps that
/// line a third of the way down until the user scrolls it by hand; a
/// "Current line" button brings it back.
///
/// A position tick rebuilds nothing: a line change rebuilds the visible
/// lines' builders and repaints the mark.
class TimedLyricsList extends ConsumerStatefulWidget {
  const TimedLyricsList({
    super.key,
    required this.listKey,
    required this.lines,
    required this.span,
    required this.lineBuilder,
    this.header = const [],
    this.padding = EdgeInsets.zero,
    this.bottomInset = 0,
    this.follow = true,
  });

  /// Put on the inner [ListView].
  final Key listKey;
  final List<LyricsLine> lines;

  /// Where the lines play; null for lines without times (no mark).
  final LyricsSpan? span;
  final TimedLyricsLineBuilder lineBuilder;

  /// Rows above the lines, scrolled with them.
  final List<Widget> header;
  final EdgeInsets padding;

  /// The height covered at the bottom (the player overlay).
  final double bottomInset;

  /// Scroll to the line being sung.
  final bool follow;

  @override
  ConsumerState<TimedLyricsList> createState() => _TimedLyricsListState();
}

class _TimedLyricsListState extends ConsumerState<TimedLyricsList>
    with TickerProviderStateMixin {
  final _scroll = ScrollController();
  final _cursor = ValueNotifier<LyricsCursor?>(null);

  /// Where the mark glides from; null = it snaps.
  LyricsCursor? _from;
  late final AnimationController _glide;

  /// 0..1 to the dimmed mark of a long line.
  late final AnimationController _rest;
  bool _resting = false;

  /// One key per line index, to measure the built rows.
  final _rowKeys = <int, GlobalKey>{};
  final _hostKey = GlobalKey();
  late LyricsTimeline _timeline = LyricsTimeline(widget.lines);
  int? _lastDocMs;

  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<PlaybackItem?>? _itemSub;

  /// The user scrolled by hand recently: don't follow.
  bool _held = false;
  Timer? _holdTimer;
  final _showFollow = ValueNotifier<bool>(false);
  int _followTries = 0;

  @override
  void initState() {
    super.initState();
    _glide = AnimationController(
      vsync: this,
      duration: _glideDuration,
      value: 1,
    );
    _rest = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
    );
    if (widget.span != null) _listen();
  }

  void _listen() {
    final player = ref.read(playbackServiceProvider);
    _positionSub = player.positionStream.listen(
      (position) => _update(widget.span?.docMs(player.currentItem, position)),
    );
    _itemSub = player.currentItemStream.listen(
      (item) => _update(widget.span?.docMs(item, player.position)),
    );
  }

  void _stopListening() {
    _positionSub?.cancel();
    _itemSub?.cancel();
    _positionSub = null;
    _itemSub = null;
  }

  /// Places the mark for the player at [docMs] (null = not in this doc).
  void _update(int? docMs) {
    if (!mounted) return;
    final next = docMs == null ? null : _timeline.at(docMs);
    final last = _lastDocMs;
    final seeked =
        last == null ||
        docMs == null ||
        docMs < last - 250 ||
        docMs > last + 1500;
    _lastDocMs = docMs;
    final resting = next != null && docMs! - next.startMs >= lyricsRestAfterMs;
    if (resting != _resting) {
      _resting = resting;
      if (resting) {
        _rest.forward();
      } else {
        _rest.reverse();
      }
    }
    final previous = _cursor.value;
    if (next == previous) return;
    _from = seeked || previous == null || next == null ? null : previous;
    _cursor.value = next;
    if (_from == null) {
      _glide.value = 1;
    } else {
      _glide.forward(from: 0);
    }
    if (next != null && widget.follow && !_held) {
      final jump = previous == null || seeked;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _followTries = 0;
        _followCurrent(jump: jump);
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateShowFollow());
  }

  /// Places the mark again at once, for new lines or a new span.
  void _replace() {
    final span = widget.span;
    _lastDocMs = null;
    if (span == null) {
      _update(null);
      return;
    }
    final player = ref.read(playbackServiceProvider);
    _update(span.docMs(player.currentItem, player.position));
  }

  @override
  void didUpdateWidget(TimedLyricsList oldWidget) {
    super.didUpdateWidget(oldWidget);
    final linesChanged = !identical(widget.lines, oldWidget.lines);
    if (linesChanged) {
      _timeline = LyricsTimeline(widget.lines);
      _rowKeys.removeWhere((index, _) => index >= widget.lines.length);
    }
    if ((widget.span == null) != (oldWidget.span == null)) {
      if (widget.span == null) {
        _stopListening();
      } else {
        _listen();
      }
    }
    if (linesChanged || widget.span != oldWidget.span) _replace();
    if (widget.bottomInset != oldWidget.bottomInset &&
        widget.follow &&
        !_held) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _followCurrent(jump: false),
      );
    }
  }

  @override
  void dispose() {
    _stopListening();
    _holdTimer?.cancel();
    _scroll.dispose();
    _cursor.dispose();
    _glide.dispose();
    _rest.dispose();
    _showFollow.dispose();
    super.dispose();
  }

  /// The built row of line [index], or null.
  RenderBox? _rowBox(int index) {
    final box = _rowKeys[index]?.currentContext?.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize ? box : null;
  }

  /// Where [cursor]'s built rows are in the list's box; null when none is
  /// built.
  Rect? _rangeRect(LyricsCursor cursor) {
    final host = _hostKey.currentContext?.findRenderObject();
    if (host is! RenderBox || !host.attached || !host.hasSize) return null;
    Rect? range;
    for (var i = cursor.first; i <= cursor.last; i++) {
      final row = _rowBox(i);
      if (row == null) continue;
      final top = row.localToGlobal(Offset.zero, ancestor: host).dy;
      final rect = Rect.fromLTWH(0, top, row.size.width, row.size.height);
      range = range == null ? rect : range.expandToInclude(rect);
    }
    return range;
  }

  /// The scroll offset that puts the top of [row] at the top of the list.
  double _offsetOf(RenderBox row) =>
      RenderAbstractViewport.of(row).getOffsetToReveal(row, 0).offset;

  /// Scrolls so the line being sung sits a third of the way down the part
  /// of the list the player overlay leaves free.
  void _followCurrent({required bool jump}) {
    final cursor = _cursor.value;
    if (!mounted || cursor == null || !_scroll.hasClients) return;
    final position = _scroll.position;
    final visible = max(0.0, position.viewportDimension - widget.bottomInset);
    final row = _rowBox(cursor.first);
    if (row == null) {
      // Not built: jump near it by the height of the built rows, then
      // measure again once it is built.
      if (_followTries >= 3) {
        _updateShowFollow();
        return;
      }
      _followTries++;
      final estimate = _estimateOffset(cursor.first, position);
      _scroll.jumpTo(
        (estimate - visible / 3).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _followCurrent(jump: true),
      );
      return;
    }
    _followTries = 0;
    final target = (_offsetOf(row) - visible / 3).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    final delta = (target - position.pixels).abs();
    if (delta < 1) {
      _updateShowFollow();
      return;
    }
    if (jump || delta > 2 * position.viewportDimension) {
      // Animating that far would build every row in between.
      _scroll.jumpTo(target);
    } else {
      _scroll.animateTo(
        target,
        duration: _glideDuration,
        curve: Curves.easeOut,
      );
    }
  }

  /// The scroll offset of line [index]'s top, guessed from the built row
  /// nearest to it.
  double _estimateOffset(int index, ScrollPosition position) {
    RenderBox? nearest;
    var nearestIndex = 0;
    var heights = 0.0;
    var built = 0;
    for (final entry in _rowKeys.entries) {
      final box = _rowBox(entry.key);
      if (box == null) continue;
      heights += box.size.height;
      built++;
      if (nearest == null ||
          (entry.key - index).abs() < (nearestIndex - index).abs()) {
        nearest = box;
        nearestIndex = entry.key;
      }
    }
    // Only the header is built: the lines are further down.
    if (nearest == null) return position.pixels + position.viewportDimension;
    return _offsetOf(nearest) + (index - nearestIndex) * (heights / built);
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if ((notification is UserScrollNotification &&
            notification.direction != ScrollDirection.idle) ||
        (notification is ScrollUpdateNotification &&
            notification.dragDetails != null)) {
      _hold();
    } else if (notification is ScrollEndNotification && _held) {
      _hold();
    }
    if (notification is ScrollUpdateNotification ||
        notification is ScrollEndNotification) {
      _updateShowFollow();
    }
    return false;
  }

  /// Stops following until the user leaves the list alone for a while.
  /// Following resumes at the next line change.
  void _hold() {
    _held = true;
    _holdTimer?.cancel();
    _holdTimer = Timer(_userScrollGrace, () => _held = false);
  }

  void _followNow() {
    _holdTimer?.cancel();
    _held = false;
    _followTries = 0;
    _followCurrent(jump: false);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateShowFollow());
  }

  /// Shows "Current line" while the line being sung is out of view.
  void _updateShowFollow() {
    if (!mounted) return;
    final cursor = _cursor.value;
    var show = false;
    if (widget.follow && cursor != null && _scroll.hasClients) {
      final position = _scroll.position;
      final visible = position.viewportDimension - widget.bottomInset;
      final first = _rowBox(cursor.first);
      final last = _rowBox(cursor.last);
      if (first == null || last == null) {
        show = true;
      } else {
        // From the scroll offsets, which are right even before the next
        // layout after a jump.
        final top = _offsetOf(first) - position.pixels;
        final bottom = _offsetOf(last) + last.size.height - position.pixels;
        show = bottom <= 0 || top >= visible;
      }
    }
    if (_showFollow.value != show) _showFollow.value = show;
  }

  @override
  Widget build(BuildContext context) {
    final header = widget.header;
    final lines = widget.lines;
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: Stack(
        children: [
          Positioned.fill(
            child: RepaintBoundary(
              child: CustomPaint(
                key: const ValueKey('lyrics-band'),
                painter:
                    widget.span == null
                        ? null
                        : LyricsBandPainter(
                          cursor: _cursor,
                          from: () => _from,
                          glide: _glide,
                          rest: _rest,
                          scroll: _scroll,
                          rectOf: _rangeRect,
                        ),
                child: KeyedSubtree(
                  key: _hostKey,
                  child: ListView.builder(
                    key: widget.listKey,
                    controller: _scroll,
                    padding: widget.padding,
                    itemCount: header.length + lines.length,
                    itemBuilder: (context, i) {
                      if (i < header.length) return header[i];
                      final index = i - header.length;
                      return KeyedSubtree(
                        key: _rowKeys.putIfAbsent(index, GlobalKey.new),
                        child: ValueListenableBuilder<LyricsCursor?>(
                          valueListenable: _cursor,
                          builder:
                              (context, cursor, _) => widget.lineBuilder(
                                context,
                                index,
                                cursor?.covers(index) ?? false,
                              ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
          if (widget.follow)
            Positioned(
              right: 16,
              bottom: widget.bottomInset + 16,
              child: ValueListenableBuilder<bool>(
                valueListenable: _showFollow,
                builder:
                    (context, show, _) =>
                        show
                            ? FilledButton.tonalIcon(
                              key: const ValueKey('lyrics-follow'),
                              onPressed: _followNow,
                              icon: const Icon(Icons.graphic_eq),
                              label: const Text('Current line'),
                            )
                            : const SizedBox.shrink(),
              ),
            ),
        ],
      ),
    );
  }
}

/// Paints the mark behind the lines being sung, gliding from the lines
/// before. Reads the rows' places while painting, so the mark stays on
/// them while the list scrolls or a line re-wraps.
class LyricsBandPainter extends CustomPainter {
  LyricsBandPainter({
    required this.cursor,
    required this.from,
    required this.glide,
    required this.rest,
    required Listenable scroll,
    required this.rectOf,
  }) : super(repaint: Listenable.merge([cursor, glide, rest, scroll]));

  final ValueListenable<LyricsCursor?> cursor;

  /// The lines the mark glides from; null = no glide.
  final LyricsCursor? Function() from;

  /// 0..1 from the old lines to the new.
  final Animation<double> glide;

  /// 0..1 to the dimmed colour.
  final Animation<double> rest;

  /// Where a cursor's built rows are, in this painter's box.
  final Rect? Function(LyricsCursor cursor) rectOf;

  @override
  void paint(Canvas canvas, Size size) {
    final to = cursor.value;
    final toRect = to == null ? null : rectOf(to);
    if (toRect == null) return;
    var rect = toRect;
    final from = this.from();
    if (from != null && glide.value < 1) {
      final fromRect = rectOf(from);
      if (fromRect != null) {
        rect =
            Rect.lerp(
              fromRect,
              toRect,
              Curves.easeInOutCubic.transform(glide.value),
            )!;
      }
    }
    final color = switch (rest.value) {
      <= 0 => lyricsBandColor,
      >= 1 => lyricsBandRestingColor,
      final t => Color.lerp(lyricsBandColor, lyricsBandRestingColor, t)!,
    };
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(
          lyricsBandInset,
          rect.top,
          size.width - lyricsBandInset,
          rect.bottom,
        ),
        lyricsBandRadius,
      ),
      Paint()..color = color,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(LyricsBandPainter oldDelegate) => true;
}
