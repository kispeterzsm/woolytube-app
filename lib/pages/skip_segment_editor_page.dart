import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/database.dart';
import '../providers/chapter_editor_providers.dart';
import '../providers/playback_providers.dart';
import '../providers/providers.dart';
import '../services/chapter_service.dart';
import '../services/chapters.dart';
import '../services/segment_draft.dart';
import '../services/segment_editor_store.dart';
import '../services/sponsorblock_categories.dart';
import '../services/track_title.dart';
import '../widgets/chapter_editor/editor_controls.dart';
import '../widgets/chapter_editor/editor_style.dart';
import '../widgets/chapter_editor/editor_transport.dart';
import '../widgets/chapter_editor/overview_strip.dart';
import '../widgets/chapter_editor/waveform_lens.dart';
import '../widgets/segment_mark_button.dart';

/// What the listen buttons play around a boundary. [skipped] plays up to
/// the segment, jumps over it and plays on, as playback does.
enum _Listen { before, across, after, skipped }

/// Opens the skip segment editor on [track]'s file and stores what it
/// saves. When the file is the one playing, it opens on the segment the
/// player is in (or the next one), with the editor's playhead on the
/// player's spot; [focusSegmentId] opens it on that segment instead.
///
/// Returns whether anything was saved.
Future<bool> openSkipSegmentEditor(
  BuildContext context,
  WidgetRef ref,
  Track track, {
  int? focusSegmentId,
}) async {
  final db = ref.read(databaseProvider);
  final player = ref.read(playbackServiceProvider);
  // Where the app's player is in this file, on the file's timeline (a
  // chapter playing as its own track counts from its start).
  final item = player.currentItem;
  final playingAtMs =
      item != null && item.track.id == track.id
          ? item.startMs + player.position.inMilliseconds
          : null;
  final loaded =
      player.currentTrack?.id == track.id &&
      player.sourceDuration > Duration.zero;
  // The file's own row: never a chapter shown as a track.
  final file = await db.getTrack(track.id) ?? track;
  final rows = await db.getSegmentsForTrack(file.id);
  final playlist = await db.getPlaylistOrNull(file.playlistId);
  if (!context.mounted) return false;
  final saved = await Navigator.of(context, rootNavigator: true).push<bool>(
    MaterialPageRoute(
      builder:
          (_) => SkipSegmentEditorPage(
            track: file,
            initial: rows,
            durationMs: ChapterService.knownDurationMs(
              file,
              durationMs: loaded ? player.sourceDuration.inMilliseconds : null,
            ),
            playlist: playlist,
            focusSegmentId: focusSegmentId,
            playingAtMs: playingAtMs,
            onSave: (segments, baseline) async {
              final result = await saveSegmentDraft(
                db,
                file,
                segments,
                baseline,
              );
              if (result.changed) {
                // The player picks up the new segments if it plays this
                // file; the sidecar follows the table by itself.
                try {
                  await player.refreshCurrentSegments();
                } catch (_) {}
              }
              return result;
            },
          ),
    ),
  );
  return saved == true;
}

/// Edits one file's skip segments while listening, like the chapter
/// editor: pick a segment's start or end, hear the audio around it and
/// move it by dragging the waveform, nudging or tapping "Set here" while it
/// plays. "Hear it skipped" plays it the way playback will skip it.
///
/// Segments may overlap. A SponsorBlock highlight is one spot that moves
/// as a whole. Nothing is stored until Save, which keeps the editor open;
/// leaving pops the page with whether anything was saved.
class SkipSegmentEditorPage extends ConsumerStatefulWidget {
  const SkipSegmentEditorPage({
    super.key,
    required this.track,
    required this.initial,
    this.durationMs,
    this.playlist,
    this.focusSegmentId,
    this.playingAtMs,
    required this.onSave,
  });

  final Track track;
  final List<SponsorBlockSegment> initial;

  /// The file length when known; the preview player's real length is used
  /// once the file is open.
  final int? durationMs;

  /// The file's playlist: what it does with each category, and whether
  /// SponsorBlock is on at all.
  final Playlist? playlist;

  /// The row whose segment is selected when the editor opens, e.g. the
  /// segment just marked.
  final int? focusSegmentId;

  /// Where the app's player is in this file (on the file's timeline) when
  /// it plays or paused on it.
  final int? playingAtMs;

  /// Stores [segments] over the rows they were opened (or last saved) with
  /// ([baseline], by segment key). Throws when it cannot be saved.
  final Future<SegmentSaveResult> Function(
    List<DraftSegment> segments,
    Map<String, SponsorBlockSegment> baseline,
  )
  onSave;

  /// Forgets the choices kept for the session (zoom, lead time, replay).
  @visibleForTesting
  static void resetSessionChoices() {
    _SkipSegmentEditorPageState._dragHintSeen = false;
    _SkipSegmentEditorPageState._autoReplay = true;
    _SkipSegmentEditorPageState._leadMs = 4000;
    _SkipSegmentEditorPageState._spanMs = 8000;
  }

  @override
  ConsumerState<SkipSegmentEditorPage> createState() =>
      _SkipSegmentEditorPageState();
}

/// The colour of a segment of [category].
Color _categoryColor(String category) =>
    Color(sponsorBlockCategoryColors[category] ?? 0xFF888888);

String _categoryLabel(String category) =>
    sponsorBlockCategoryLabels[category] ?? category;

/// What the picker sheet answers for Discard.
const _discard = '';

class _SkipSegmentEditorPageState extends ConsumerState<SkipSegmentEditorPage>
    with
        SingleTickerProviderStateMixin,
        EditorTransportMixin<SkipSegmentEditorPage, _Listen> {
  // Kept for the app session, apart from the chapter editor's.
  static bool _dragHintSeen = false;
  static bool _autoReplay = true;
  static int _leadMs = 4000;
  static int _spanMs = 8000;

  static const _leads = [2000, 4000, 8000];
  static const _zooms = [2000, 8000, 30000];
  static const _nudges = [-1000, -100, -10, 10, 100, 1000];

  /// The length of a segment made with Add.
  static const _addLengthMs = 5000;

  late SegmentDraft _draft;
  late List<SegmentEdge> _edges;

  /// The stored rows by segment key, as the editor opened them or last
  /// saved them.
  late Map<String, SponsorBlockSegment> _baseline;

  /// The selected boundary, by [SegmentEdge.key]; [_selectedHint] finds
  /// the closest one when the key no longer exists.
  String? _selectedKey;
  int _selectedHint = 0;

  /// Where the selected boundary is while a drag or a held nudge moves it.
  /// Committed (one undo step) when the finger lifts.
  int? _pendingMs;

  /// Where a segment marked with Start skip starts, until End skip.
  int? _markStartMs;

  int? _quietMs;
  int? _quietFor;
  bool _quietLoading = false;
  int _quietRequest = 0;

  bool _saving = false;

  /// Something was saved since the editor opened: leaving pops with true.
  bool _savedAny = false;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _draft = SegmentDraft.fromRows(
      widget.initial,
      durationMs: widget.durationMs ?? 0,
    );
    _edges = _draft.edges;
    _baseline = {for (final r in widget.initial) 'row-${r.id}': r};
    _selectInitial();
    lastMode = _Listen.across;
    initTransport(
      makePreview: ref.read(chapterPreviewPlayerFactoryProvider),
      waveforms: ref.read(waveformServiceProvider),
      path: resolveTrackMediaPath(widget.track),
      playingAtMs: widget.playingAtMs,
    );
    _refreshQuiet();
  }

  @override
  void dispose() {
    disposeTransport();
    _scroll.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------- player

  @override
  int get transportDurationMs => _draft.durationMs;

  @override
  bool get autoReplay => _autoReplay;

  @override
  Future<void> replayLastListen() {
    // Hear it skipped plays nothing for a segment playback does not skip.
    if (lastMode == _Listen.skipped) {
      final edge = _edge;
      final segment =
          edge == null ? null : _draft.segmentByKey(edge.segmentKey);
      if (segment == null || !_skips(segment)) {
        return _listen(_Listen.across, restart: true);
      }
    }
    return _listen(lastMode, restart: true);
  }

  @override
  void onPreviewDuration(Duration duration) {
    final ms = duration.inMilliseconds;
    if (!mounted || ms <= 0 || ms == _draft.durationMs) return;
    setState(() => _draft = _draft.withDuration(ms));
  }

  /// The file's length, which sets the clock format of every time shown.
  int get _fileMs => _draft.durationMs;

  String _time(int ms) => chapterTimestamp(ms, fileMs: _fileMs);

  String _preciseTime(int ms) => preciseTime(ms, fileMs: _fileMs);

  bool _skips(DraftSegment s) =>
      segmentIsSkipped(s, playlist: widget.playlist, track: widget.track);

  String? _note(DraftSegment s) =>
      segmentPlaybackNote(s, playlist: widget.playlist, track: widget.track);

  /// Plays around the selected boundary. Tapping the button that is
  /// playing stops it, unless [restart].
  Future<void> _listen(_Listen mode, {bool restart = false}) async {
    final preview = this.preview;
    final edge = _edge;
    if (preview == null || edge == null) return;
    if (!restart && activeMode == mode && playing) {
      replayTimer?.cancel();
      await preview.pause();
      return;
    }
    if (mode == _Listen.skipped) {
      final segment = _draft.segmentByKey(edge.segmentKey);
      if (segment != null) await _hearSkipped(segment, restMs: edge.ms);
      return;
    }
    final at = edge.ms;
    final lead = _leadMs;
    final (start, end) = switch (mode) {
      _Listen.before => (at - lead, at),
      _Listen.across => (at - lead, at + lead),
      _Listen.after || _Listen.skipped => (at, at + lead),
    };
    // Rests on the boundary afterwards, not where the preview stopped.
    await playRange(start, end, mode: mode, restMs: at);
  }

  /// Plays up to [segment] (and the skipped segments it overlaps or
  /// touches), jumps past them and plays on, as playback will. Nothing for
  /// a segment playback does not skip.
  Future<void> _hearSkipped(
    DraftSegment segment, {
    required int restMs,
    _Listen? mode = _Listen.skipped,
  }) {
    if (segment.point || !_skips(segment)) return Future.value();
    final range = _draft.skipRangeAround(segment.key, _skips);
    final lead = _leadMs;
    final end = min(_draft.durationMs, range.endMs + lead);
    if (range.startMs <= 0) {
      // Nothing before it: plays on from where it ends.
      return playRange(range.endMs, end, mode: mode, restMs: restMs);
    }
    return playRange(
      max(0, range.startMs - lead),
      end,
      mode: mode,
      restMs: restMs,
      jumpFromMs: range.startMs,
      jumpToMs: range.endMs,
    );
  }

  // ------------------------------------------------------------ selection

  SegmentEdge? get _edge {
    final key = _selectedKey;
    if (key != null) {
      final edge = _draft.edgeByKey(key);
      if (edge != null) return edge;
    }
    return _draft.nearestEdge(_selectedHint);
  }

  /// The start of [segmentKey]'s segment, or its spot for a highlight.
  SegmentEdge? _firstEdgeOf(String segmentKey) =>
      _draft.edgeByKey('$segmentKey|${SegmentSide.start.name}') ??
      _draft.edgeByKey('$segmentKey|${SegmentSide.point.name}');

  void _selectInitial() {
    SegmentEdge? pick;
    final focus = widget.focusSegmentId;
    if (focus != null) pick = _firstEdgeOf('row-$focus');
    // The segment the app's player is in, else the next one.
    final playingAt = widget.playingAtMs;
    if (pick == null && playingAt != null) {
      final segments = _draft.segments;
      final inside =
          segments
              .where(
                (s) =>
                    !s.point && s.startMs <= playingAt && playingAt < s.endMs,
              )
              .lastOrNull;
      final next = segments.where((s) => s.startMs > playingAt).firstOrNull;
      final segment = inside ?? next;
      pick =
          segment == null
              ? _draft.nearestEdge(playingAt)
              : _firstEdgeOf(segment.key);
    }
    pick ??= _edges.firstOrNull;
    _selectedKey = pick?.key;
    _selectedHint = pick?.ms ?? 0;
  }

  void _select(SegmentEdge edge, {bool scrollUp = false}) {
    replayTimer?.cancel();
    setState(() {
      _selectedKey = edge.key;
      _selectedHint = edge.ms;
      _pendingMs = null;
    });
    _refreshQuiet();
    if (scrollUp && _scroll.hasClients && _scroll.offset > 0) {
      unawaited(
        _scroll.animateTo(
          0,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        ),
      );
    }
  }

  void _selectSegment(DraftSegment segment) {
    final edge = _firstEdgeOf(segment.key);
    if (edge != null) _select(edge, scrollUp: true);
  }

  void _step(int by) {
    final edge = _edge;
    if (edge == null) return;
    final i = _edges.indexOf(edge) + by;
    if (i >= 0 && i < _edges.length) _select(_edges[i]);
  }

  // -------------------------------------------------------------- editing

  void _setDraft(SegmentDraft next, {SegmentEdge? select, int? selectNear}) {
    setState(() {
      _draft = next;
      _edges = next.edges;
      _pendingMs = null;
      final edge =
          select ?? (selectNear == null ? null : next.nearestEdge(selectNear));
      if (edge != null) {
        _selectedKey = edge.key;
        _selectedHint = edge.ms;
      } else {
        final current = _edge;
        if (current != null) {
          _selectedKey = current.key;
          _selectedHint = current.ms;
        }
      }
    });
    _refreshQuiet();
  }

  /// Moves the selected boundary as close to [ms] as it can go. Returns
  /// false when it could not move at all.
  ///
  /// A paused playhead moves along onto the new spot unless [parkPlayhead]
  /// is false, and a preview of the boundary comes to rest there.
  bool _moveTo(int ms, {bool replay = true, bool parkPlayhead = true}) {
    final edge = _edge;
    if (edge == null) return false;
    final from = edge.ms;
    final target = _draft.clampEdge(edge, ms);
    final next = _draft.moveEdge(edge, target);
    if (identical(next, _draft)) {
      if (_pendingMs != null) setState(() => _pendingMs = null);
      return false;
    }
    _setDraft(
      next,
      select: next.edgeByKey(edge.key) ?? next.nearestEdge(target),
    );
    followBoundary(from, target, park: parkPlayhead);
    if (replay) scheduleReplay();
    return true;
  }

  void _nudge(int deltaMs) {
    final edge = _edge;
    if (edge == null) return;
    if (!_moveTo(edge.ms + deltaMs)) {
      showMessage('This boundary cannot move further that way.');
    }
  }

  void _holdStart() {
    final edge = _edge;
    if (edge == null) return;
    replayTimer?.cancel();
    setState(() => _pendingMs = edge.ms);
  }

  void _holdStep(int deltaMs) {
    final edge = _edge;
    final pending = _pendingMs;
    if (edge == null || pending == null) return;
    final next = _draft.clampEdge(edge, pending + deltaMs);
    if (next != pending) setState(() => _pendingMs = next);
  }

  void _commitPending() {
    final pending = _pendingMs;
    if (pending == null) return;
    _moveTo(pending);
  }

  int _dragTo(int ms) {
    final edge = _edge;
    if (edge == null) return ms;
    final clamped = _draft.clampEdge(edge, ms);
    if (clamped != _pendingMs) setState(() => _pendingMs = clamped);
    return clamped;
  }

  void _dragStart() {
    replayTimer?.cancel();
    final edge = _edge;
    setState(() {
      _dragHintSeen = true;
      _pendingMs = edge?.ms;
    });
  }

  static const _clampMessage =
      'Moved as far as it can go: a segment is at least 1 second long and '
      'stays inside the file.';

  void _setHere() {
    final edge = _edge;
    final preview = this.preview;
    if (edge == null || preview == null) return;
    final tap = takeTap();
    final at = tap.ms;
    if (!EditorTransportMixin.isChosen(tap)) {
      // Lit only for a tap that just missed a preview, or a stale finger.
      setState(() {});
      if (justEnded) showMessage(EditorTransportMixin.lateTapMessage);
      return;
    }
    if (tap.playing && reactsToStart(edge.ms, at)) {
      showMessage(
        'Tap when you hear the change – use Play across to start a little '
        'before it.',
      );
      return;
    }
    final target = _draft.clampEdge(edge, at);
    HapticFeedback.selectionClick();
    // Never replays: this is "I just heard it". Playing goes on, and a
    // preview comes to rest on the new spot.
    final moved = _moveTo(target, replay: false, parkPlayhead: false);
    // The button may have stayed lit only for this finger.
    if (!moved) setState(() {});
    if ((target - at).abs() > 50) {
      showMessage(_clampMessage);
    } else if (!moved) {
      showMessage('The boundary is already here.');
    }
  }

  /// Start skip, then End skip: marks a new segment while listening.
  void _mark() {
    final tap = takeTap();
    final at = tap.ms.clamp(0, _draft.durationMs);
    final start = _markStartMs;
    // Only a spot the user picked counts: playing, or paused, sought or
    // scrubbed by them. Not the 0:00 of a file nobody played yet, nor a
    // boundary a preview rests on. A finger that went down while it played
    // still counts.
    if (!EditorTransportMixin.isChosen(tap)) {
      showMessage(
        justEnded
            ? EditorTransportMixin.lateTapMessage
            : start == null
            ? 'Play, then tap Start skip where the part to skip begins.'
            : 'Play, then tap End skip where the part to skip ends.',
      );
      return;
    }
    HapticFeedback.selectionClick();
    if (start == null) {
      setState(() => _markStartMs = at);
      return;
    }
    final from = min(start, at);
    final to = max(start, at);
    if (to - from < SegmentDraft.minSegmentMs) {
      setState(() => _markStartMs = null);
      showMessage('Too short: a skip segment is at least 1 second long.');
      return;
    }
    unawaited(_finishMark(from, to));
  }

  Future<void> _finishMark(int from, int to) async {
    final category = await _pickCategory(discard: true);
    if (!mounted || category == null) return;
    if (category == _discard) {
      setState(() => _markStartMs = null);
      return;
    }
    setState(() => _markStartMs = null);
    _addSegment(category, from, to);
  }

  void _cancelMark() => setState(() => _markStartMs = null);

  /// Add: a 5-second segment at the playhead, of a category the user picks.
  Future<void> _addAtPlayhead() async {
    final duration = _draft.durationMs;
    if (duration < SegmentDraft.minSegmentMs) return;
    final category = await _pickCategory();
    if (!mounted || category == null || category == _discard) return;
    final start = playheadMs.clamp(0, duration - SegmentDraft.minSegmentMs);
    _addSegment(category, start, min(start + _addLengthMs, duration));
  }

  void _addSegment(String category, int startMs, int endMs) {
    final segment = DraftSegment.create(
      category: category,
      startMs: startMs,
      endMs: endMs,
    );
    final next = _draft.add(segment);
    if (identical(next, _draft)) {
      showMessage(
        'A skip segment is at least 1 second long and inside the '
        'file.',
      );
      return;
    }
    _setDraft(
      next,
      select: next.edgeByKey('${segment.key}|${SegmentSide.start.name}'),
    );
    _offerUndo(
      next,
      'Added ${_categoryLabel(category)}, ${_time(startMs)} – '
      '${_time(endMs)}.',
    );
  }

  /// The category sheet. With [discard] it has Discard segment, which
  /// answers [_discard]; [selected] is checked.
  Future<String?> _pickCategory({bool discard = false, String? selected}) {
    return showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xFF2A2A2A),
      isScrollControlled: true,
      builder:
          (sheetContext) => SafeArea(
            child: FractionallySizedBox(
              heightFactor: 0.9,
              child: SegmentCategoryPicker(
                selected: selected,
                onCategorySelected:
                    (category) => Navigator.pop(sheetContext, category),
                onDiscard:
                    discard
                        ? () => Navigator.pop(sheetContext, _discard)
                        : null,
              ),
            ),
          ),
    );
  }

  Future<void> _changeCategory(DraftSegment segment) async {
    if (segment.point) return;
    final category = await _pickCategory(selected: segment.category);
    if (!mounted || category == null || category == _discard) return;
    final next = _draft.setCategory(segment.key, category);
    if (identical(next, _draft)) return;
    _setDraft(next);
  }

  void _hide(DraftSegment segment) {
    final next = _draft.hide(segment.key);
    if (identical(next, _draft)) return;
    _setDraft(next);
    _offerUndo(next, 'Hidden: it is no longer skipped.');
  }

  void _restore(DraftSegment segment) {
    final next = _draft.restore(segment.key);
    if (identical(next, _draft)) return;
    _setDraft(next);
    _offerUndo(next, 'Restored.');
  }

  void _delete(DraftSegment segment) {
    final next = _draft.remove(segment.key);
    if (identical(next, _draft)) return;
    _setDraft(next, selectNear: segment.startMs);
    _offerUndo(next, 'Deleted ${_categoryLabel(segment.category)}.');
  }

  void _undo() => _setDraft(_draft.undo());
  void _redo() => _setDraft(_draft.redo());

  /// A message with Undo, which only applies while [after] is still the
  /// latest change.
  void _offerUndo(SegmentDraft after, String text) {
    showMessage(
      text,
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () {
          if (mounted && identical(_draft, after)) _undo();
        },
      ),
    );
  }

  Future<void> _typeTime() async {
    final edge = _edge;
    if (edge == null) return;
    final ms = await showDialog<int>(
      context: context,
      builder:
          (_) => BoundaryTimeDialog(
            initialMs: edge.ms,
            fileMs: _fileMs,
            title: switch (edge.side) {
              SegmentSide.start => 'Start time',
              SegmentSide.end => 'End time',
              SegmentSide.point => 'Highlight time',
            },
          ),
    );
    if (ms == null || !mounted) return;
    final now = _edge;
    if (now == null) return;
    final target = _draft.clampEdge(now, ms);
    _moveTo(target);
    if (target != ms) {
      showMessage(
        'Moved to ${_preciseTime(target)}, as close as it can go: a segment '
        'is at least 1 second long and stays inside the file.',
      );
    }
  }

  // ---------------------------------------------------------------- quiet

  /// Looks for the quietest spot near the selected boundary, for "Snap to
  /// quiet".
  void _refreshQuiet() {
    final edge = _edge;
    final path = mediaPath;
    final service = waveforms;
    if (edge == null || path == null || service == null) {
      _quietMs = _quietFor = null;
      _quietLoading = false;
      return;
    }
    if (_quietFor == edge.ms) return;
    _quietFor = edge.ms;
    _quietMs = null;
    _quietLoading = true;
    final request = ++_quietRequest;
    service.quietestPoint(path, edge.ms).then((ms) {
      if (!mounted || request != _quietRequest) return;
      setState(() {
        _quietMs = ms;
        _quietLoading = false;
      });
    });
  }

  // ----------------------------------------------------------------- save

  Future<void> _save() async {
    if (_saving) return;
    replayTimer?.cancel();
    setState(() => _saving = true);
    try {
      unawaited(preview?.pause());
      // Editing goes on while saving; only this list counts as saved.
      final saving = _draft.segments;
      final result = await widget.onSave(saving, _baseline);
      _savedAny = _savedAny || result.changed;
      if (!mounted) return;
      // Stays open: what was saved is the new starting point, so back
      // leaves without asking until the next change.
      setState(() {
        _draft = _draft.markSaved(saving);
        _baseline = result.baseline;
      });
      showMessage(
        result.changed
            ? 'Skip segments saved.'
            : 'Already saved: nothing changed.',
      );
    } catch (error) {
      showMessage(
        'Could not save the skip segments: '
        '${error is StateError ? error.message : error}',
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _confirmDiscard() async {
    final discard = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: const Text('Discard changes?'),
            content: const Text(
              'Your changes to the skip segments are not saved.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Keep editing'),
              ),
              TextButton(
                key: const ValueKey('segments-discard'),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Discard'),
              ),
            ],
          ),
    );
    if (discard == true && mounted) Navigator.of(context).pop(_savedAny);
  }

  // ---------------------------------------------------------------- build

  /// Where [edge] was when the editor opened (or last saved); null for a
  /// segment added since.
  int? _originalOf(SegmentEdge edge) {
    final row = _baseline[edge.segmentKey];
    if (row == null) return null;
    return edge.side == SegmentSide.end ? row.endMs : row.startMs;
  }

  /// The segments as drawn: with the boundary where the finger has it.
  List<DraftSegment> _shownSegments(SegmentEdge? edge) {
    final pending = _pendingMs;
    if (pending == null || edge == null) return _draft.segments;
    return [
      for (final s in _draft.segments)
        if (s.key != edge.segmentKey)
          s
        else
          switch (edge.side) {
            SegmentSide.start => s.copyWith(startMs: pending),
            SegmentSide.end => s.copyWith(endMs: pending),
            SegmentSide.point => s.copyWith(
              startMs: pending,
              endMs: pending + s.lengthMs,
            ),
          },
    ];
  }

  List<EditorSpan> _spans(List<DraftSegment> shown) {
    final mark = _markStartMs;
    return [
      for (final s in shown)
        EditorSpan(
          startMs: s.startMs,
          endMs: s.endMs,
          color: _categoryColor(
            s.category,
          ).withValues(alpha: s.hidden ? 0.35 : 1),
          point: s.point,
        ),
      if (mark != null)
        EditorSpan(
          startMs: mark,
          endMs: mark + 1,
          color: Colors.white,
          point: true,
        ),
    ]..sort((a, b) => a.startMs.compareTo(b.startMs));
  }

  /// "SponsorBlock", "SponsorBlock, edited", "Yours" or "Hidden".
  static String _sourceName(DraftSegment s) =>
      s.hidden
          ? 'Hidden'
          : s.origin == SegmentOrigin.yours
          ? 'Yours'
          : s.edited
          ? 'SponsorBlock, edited'
          : 'SponsorBlock';

  static Color _sourceColor(DraftSegment s) =>
      s.hidden
          ? const Color(0xFF9E9E9E)
          : s.origin == SegmentOrigin.yours
          ? EditorColors.yours
          : EditorColors.youTube;

  @override
  Widget build(BuildContext context) {
    final edge = _edge;
    final edgeIndex = edge == null ? null : _edges.indexOf(edge);
    final liveMs = _pendingMs ?? edge?.ms;
    final shown = _shownSegments(edge);
    final spans = _spans(shown);
    final edgesMs = [
      for (final (i, e) in _edges.indexed)
        i == edgeIndex && liveMs != null ? liveMs : e.ms,
    ];
    final dirty = _draft.dirty;
    final canListen = preview != null && playerError == null;
    final playlist = widget.playlist;

    return PopScope(
      // Back is ignored while saving. After a save, the page pops itself
      // so the result says that something was saved.
      canPop: !dirty && !_saving && !_savedAny,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _saving) return;
        if (dirty) {
          unawaited(_confirmDiscard());
        } else {
          Navigator.of(context).pop(_savedAny);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          title: Tooltip(
            message: widget.track.displayTitle,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Skip segments',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                // Where the editor's playhead is, to the millisecond. It
                // starts where the app's player was when the editor opened.
                ValueListenableBuilder<int>(
                  valueListenable: playhead,
                  builder:
                      (context, ms, _) => Text.rich(
                        TextSpan(
                          children: [
                            const WidgetSpan(
                              alignment: PlaceholderAlignment.middle,
                              child: Padding(
                                padding: EdgeInsets.only(right: 3),
                                child: Icon(
                                  Icons.graphic_eq,
                                  size: 12,
                                  color: EditorColors.playhead,
                                ),
                              ),
                            ),
                            TextSpan(text: _preciseTime(ms)),
                          ],
                        ),
                        key: const ValueKey('editor-top-playhead'),
                        maxLines: 1,
                        style: const TextStyle(
                          fontSize: 12,
                          color: EditorColors.playhead,
                          fontFeatures: tabularFigures,
                        ),
                      ),
                ),
              ],
            ),
          ),
          actions: [
            IconButton(
              key: const ValueKey('segments-undo'),
              tooltip: 'Undo',
              onPressed: _draft.canUndo && !_saving ? _undo : null,
              icon: const Icon(Icons.undo),
            ),
            IconButton(
              key: const ValueKey('segments-redo'),
              tooltip: 'Redo',
              onPressed: _draft.canRedo && !_saving ? _redo : null,
              icon: const Icon(Icons.redo),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8, left: 4),
              child: FilledButton(
                key: const ValueKey('segments-save'),
                onPressed: dirty && !_saving ? _save : null,
                child: const Text('Save'),
              ),
            ),
          ],
          bottom:
              _saving
                  ? const PreferredSize(
                    preferredSize: Size.fromHeight(2),
                    child: LinearProgressIndicator(minHeight: 2),
                  )
                  : null,
        ),
        bottomNavigationBar: _transportBar(canListen),
        body: Column(
          children: [
            if (playerError != null)
              EditorBanner(
                text: playerError!,
                onRetry: preview == null ? null : retryOpen,
              ),
            if (playlist != null && !playlist.sponsorBlockEnabled)
              const EditorBanner(
                key: ValueKey('segments-off-banner'),
                text:
                    'Skipping is off for this playlist, so these segments are '
                    'not skipped. Turn on SponsorBlock in the playlist\'s '
                    'settings to use them.',
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: ChapterOverviewStrip(
                spans: spans,
                hatchGaps: false,
                edgesMs: edgesMs,
                durationMs: _draft.durationMs,
                selectedIndex: edgeIndex,
                playhead: playhead,
                lensSpanMs: _spanMs,
                onSelectEdge: (i) => _select(_edges[i]),
                onSeek: seekTo,
              ),
            ),
            _CategoryLegend(segments: _draft.segments),
            Expanded(
              child: ListView(
                controller: _scroll,
                padding: const EdgeInsets.only(bottom: 24),
                children: [
                  if (_draft.segments.isEmpty)
                    _EmptyState(
                      canAdd: _draft.durationMs >= 2000,
                      openFailed: playerError != null,
                      onAdd: _addAtPlayhead,
                    )
                  else if (edge != null && liveMs != null)
                    _focusCard(edge, liveMs, shown, spans, canListen),
                  ..._segmentList(edge, canListen),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The label of another segment playing at [ms] (not hidden), for what
  /// is on the other side of a boundary.
  String? _coveringLabel(String exceptKey, int ms) {
    for (final s in _draft.segments) {
      if (s.key == exceptKey || s.hidden || s.point) continue;
      if (s.startMs <= ms && ms < s.endMs) return _categoryLabel(s.category);
    }
    return null;
  }

  Widget _focusCard(
    SegmentEdge edge,
    int liveMs,
    List<DraftSegment> shown,
    List<EditorSpan> spans,
    bool canListen,
  ) {
    final segment = shown.firstWhere((s) => s.key == edge.segmentKey);
    final segmentIndex = shown.indexOf(segment);
    final original = _originalOf(edge);
    final quiet = _quietMs;
    final snapTo = quiet == null ? null : _draft.clampEdge(edge, quiet);
    final snapDelta = snapTo == null ? null : snapTo - edge.ms;
    final theme = Theme.of(context);
    final chosen = playheadChosen;
    final canSetHere = canListen && (chosen || downPending || justEnded);
    final point = segment.point;
    final label = _categoryLabel(segment.category);
    final note = _note(segment);
    final sideName = switch (edge.side) {
      SegmentSide.start => 'Start',
      SegmentSide.end => 'End',
      SegmentSide.point => 'Highlight',
    };
    final index = _edges.indexOf(edge);

    // What is on either side of the boundary.
    final segmentCaption = _skips(segment) ? 'Skipped' : 'Segment';
    final before = _coveringLabel(segment.key, liveMs - 1) ?? 'Plays';
    final after = _coveringLabel(segment.key, liveMs + 1) ?? 'Plays';
    final labels = switch (edge.side) {
      SegmentSide.start => EdgeLabels(
        leftCaption: 'Before',
        left: before,
        leftEmphasis: false,
        rightCaption: segmentCaption,
        right: label,
        rightEmphasis: true,
      ),
      SegmentSide.end => EdgeLabels(
        leftCaption: segmentCaption,
        left: label,
        leftEmphasis: true,
        rightCaption: 'After',
        right: after,
        rightEmphasis: false,
      ),
      SegmentSide.point => EdgeLabels(
        leftCaption: 'Before',
        left: before,
        leftEmphasis: false,
        rightCaption: 'After',
        right: after,
        rightEmphasis: false,
      ),
    };

    return Card(
      key: const ValueKey('segments-focus'),
      margin: const EdgeInsets.fromLTRB(8, 8, 8, 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 2, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                IconButton(
                  key: const ValueKey('segments-prev-edge'),
                  tooltip: 'Previous boundary',
                  onPressed: index > 0 ? () => _step(-1) : null,
                  icon: const Icon(Icons.chevron_left),
                ),
                Expanded(
                  child: Text(
                    'Segment ${segmentIndex + 1} of ${shown.length} · '
                    '$sideName',
                    key: const ValueKey('segments-focus-title'),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                IconButton(
                  key: const ValueKey('segments-next-edge'),
                  tooltip: 'Next boundary',
                  onPressed: index + 1 < _edges.length ? () => _step(1) : null,
                  icon: const Icon(Icons.chevron_right),
                ),
                PopupMenuButton<String>(
                  key: const ValueKey('segments-edge-menu'),
                  tooltip: 'Segment options',
                  onSelected: (value) {
                    switch (value) {
                      case 'category':
                        unawaited(_changeCategory(segment));
                      case 'reset':
                        if (original != null) _moveTo(original);
                      case 'time':
                        unawaited(_typeTime());
                      default:
                        _segmentAction(segment, value);
                    }
                  },
                  itemBuilder:
                      (_) => [
                        PopupMenuItem(
                          value: 'category',
                          enabled: !point,
                          child: const Text('Change category…'),
                        ),
                        PopupMenuItem(
                          value: 'reset',
                          enabled: original != null && original != edge.ms,
                          child: const Text('Reset to original position'),
                        ),
                        const PopupMenuItem(
                          value: 'time',
                          child: Text('Type an exact time…'),
                        ),
                        _hideDeleteItem(segment),
                      ],
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: InkWell(
                        key: const ValueKey('segments-category'),
                        borderRadius: BorderRadius.circular(8),
                        onTap: point ? null : () => _changeCategory(segment),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _Swatch(
                                color: _categoryColor(segment.category),
                                dim: segment.hidden,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (!point)
                                const Icon(
                                  Icons.arrow_drop_down,
                                  color: EditorColors.muted,
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    point ? 'Highlight' : '${_time(segment.lengthMs)} long',
                    style: const TextStyle(
                      color: EditorColors.muted,
                      fontSize: 12,
                      fontFeatures: tabularFigures,
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: EditorBadge(
                  text: _sourceName(segment),
                  color: _sourceColor(segment),
                ),
              ),
            ),
            if (note != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 2, 8, 0),
                child: Text(
                  note,
                  key: const ValueKey('segments-focus-note'),
                  style: TextStyle(
                    color: theme.colorScheme.tertiary,
                    fontSize: 12,
                  ),
                ),
              ),
            if (!point) ...[
              const SizedBox(height: 6),
              SegmentedButton<SegmentSide>(
                key: const ValueKey('segments-side'),
                showSelectedIcon: false,
                style: const ButtonStyle(visualDensity: VisualDensity.compact),
                segments: [
                  ButtonSegment(
                    value: SegmentSide.start,
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('Start ${_preciseTime(segment.startMs)}'),
                    ),
                  ),
                  ButtonSegment(
                    value: SegmentSide.end,
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('End ${_preciseTime(segment.endMs)}'),
                    ),
                  ),
                ],
                selected: {edge.side},
                onSelectionChanged: (selection) {
                  final side = selection.firstOrNull;
                  if (side == null) return;
                  final other = _draft.edgeByKey('${segment.key}|${side.name}');
                  if (other != null) _select(other);
                },
              ),
            ],
            const SizedBox(height: 8),
            labels,
            const SizedBox(height: 8),
            WaveformLens(
              waveforms: waveforms,
              path: mediaPath,
              centerMs: liveMs,
              spanMs: _spanMs,
              durationMs: _draft.durationMs,
              spans: spans,
              otherEdgesMs: [
                for (final e in _edges)
                  if (e != edge) e.ms,
              ],
              originalMs: original,
              playhead: playhead,
              showHint: !_dragHintSeen,
              hint: 'Drag the waveform to move the boundary',
              onDragStart: _dragStart,
              onDrag: _dragTo,
              onDragEnd: _commitPending,
              onSpanChanged: (span) => setState(() => _spanMs = span),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: InkWell(
                    key: const ValueKey('segments-time'),
                    borderRadius: BorderRadius.circular(8),
                    onTap: _typeTime,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _preciseTime(liveMs),
                                  style: const TextStyle(
                                    fontSize: 24,
                                    fontWeight: FontWeight.w600,
                                    color: EditorColors.boundary,
                                    fontFeatures: tabularFigures,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                const Icon(
                                  Icons.edit,
                                  size: 16,
                                  color: EditorColors.muted,
                                ),
                              ],
                            ),
                          ),
                          Text(
                            original == null
                                ? 'New segment'
                                : liveMs == original
                                ? 'Where it was'
                                : '${signedSeconds(liveMs - original)} from '
                                    'where it was',
                            key: const ValueKey('segments-moved-by'),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              color: EditorColors.muted,
                              fontFeatures: tabularFigures,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                SegmentedButton<int>(
                  key: const ValueKey('segments-zoom'),
                  showSelectedIcon: false,
                  emptySelectionAllowed: true,
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                    padding: WidgetStatePropertyAll(
                      EdgeInsets.symmetric(horizontal: 6),
                    ),
                  ),
                  segments: [
                    for (final span in _zooms)
                      ButtonSegment(
                        value: span,
                        label: Text('${span ~/ 1000} s'),
                        tooltip: 'Show ${span ~/ 1000} seconds',
                      ),
                  ],
                  selected: {if (_zooms.contains(_spanMs)) _spanMs},
                  onSelectionChanged: (selection) {
                    if (selection.isEmpty) return;
                    setState(() => _spanMs = selection.first);
                  },
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                for (final (mode, key, icon, text) in [
                  (
                    _Listen.before,
                    'segments-hear-before',
                    Icons.keyboard_tab,
                    'Hear before',
                  ),
                  (
                    _Listen.across,
                    'segments-play-across',
                    Icons.compare_arrows,
                    'Play across',
                  ),
                  (
                    _Listen.after,
                    'segments-hear-after',
                    Icons.start,
                    'Hear after',
                  ),
                ]) ...[
                  if (mode != _Listen.before) const SizedBox(width: 6),
                  Expanded(
                    child: ListenButton(
                      key: ValueKey(key),
                      icon: icon,
                      label: text,
                      active: activeMode == mode,
                      playing: activeMode == mode && playing,
                      onTap: canListen ? () => _listen(mode) : null,
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text(
                  'Lead',
                  style: TextStyle(color: EditorColors.muted, fontSize: 13),
                ),
                for (final lead in _leads)
                  ChoiceChip(
                    key: ValueKey('segments-lead-$lead'),
                    label: Text('${lead ~/ 1000} s'),
                    visualDensity: VisualDensity.compact,
                    selected: _leadMs == lead,
                    onSelected: (_) => setState(() => _leadMs = lead),
                  ),
                FilterChip(
                  key: const ValueKey('segments-loop'),
                  label: const Text('Loop'),
                  visualDensity: VisualDensity.compact,
                  selected: loop,
                  onSelected: (value) => setState(() => loop = value),
                ),
                FilterChip(
                  key: const ValueKey('segments-auto-replay'),
                  label: const Text('Replay after change'),
                  tooltip: 'Plays the last listen button again after a move',
                  visualDensity: VisualDensity.compact,
                  selected: _autoReplay,
                  onSelected: (value) => setState(() => _autoReplay = value),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                for (final (i, delta) in _nudges.indexed) ...[
                  if (i > 0) const SizedBox(width: 4),
                  Expanded(
                    child: NudgeButton(
                      key: ValueKey('segments-nudge-$delta'),
                      label: nudgeLabel(delta),
                      tooltip:
                          '${delta < 0 ? 'Earlier' : 'Later'} by '
                          '${nudgeLabel(delta.abs())}; hold to repeat',
                      onTap: () => _nudge(delta),
                      onHoldStart: _holdStart,
                      onHoldStep: () => _holdStep(delta),
                      onHoldEnd: _commitPending,
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Listener(
                    onPointerDown: (_) => captureDown(),
                    onPointerUp: (_) => releaseDown(),
                    onPointerCancel: (_) => releaseDown(),
                    child: OutlinedButton.icon(
                      key: const ValueKey('segments-set-here'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 52),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                      ),
                      onPressed: canSetHere ? _setHere : null,
                      icon: const Icon(Icons.my_location, size: 20),
                      label: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text('Set here'),
                          ),
                          Text(
                            !canListen
                                ? 'Needs the file to play'
                                : !chosen
                                ? 'Play, then tap when you hear the change'
                                : playing
                                ? 'Tap when you hear the change'
                                : 'Moves it to the playhead',
                            key: const ValueKey('segments-set-here-hint'),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    key: const ValueKey('segments-snap-quiet'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 52),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed:
                        snapTo != null && snapDelta!.abs() >= 5
                            ? () => _moveTo(snapTo)
                            : null,
                    icon: const Icon(Icons.volume_down, size: 20),
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Snap to quiet'),
                          Text(
                            snapDelta == null
                                ? (quiet == null && _quietLoading
                                    ? 'Looking…'
                                    : 'Nothing nearby')
                                : snapDelta.abs() < 5
                                ? 'Already there'
                                : signedSeconds(snapDelta, decimals: 2),
                            style: const TextStyle(
                              fontSize: 11,
                              fontFeatures: tabularFigures,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (!point) ...[
              const SizedBox(height: 8),
              _hearSkippedButton(segment, edge, canListen),
            ],
          ],
        ),
      ),
    );
  }

  Widget _hearSkippedButton(
    DraftSegment segment,
    SegmentEdge edge,
    bool canListen,
  ) {
    final active = activeMode == _Listen.skipped;
    final lit = active ? EditorColors.boundary : null;
    final skipped = _skips(segment);
    return OutlinedButton.icon(
      key: const ValueKey('segments-hear-skipped'),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 52),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        foregroundColor: lit,
        backgroundColor:
            active ? EditorColors.boundary.withValues(alpha: 0.16) : null,
        side: active ? const BorderSide(color: EditorColors.boundary) : null,
      ),
      // The note above it (or the Hidden badge) says why it is not skipped.
      onPressed: canListen && skipped ? () => _listen(_Listen.skipped) : null,
      icon: Icon(active && playing ? Icons.stop : Icons.fast_forward),
      label: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('Hear it skipped'),
          Text(
            skipped
                ? 'Plays up to it, jumps past it and plays on, like playback'
                : 'Playback does not skip this segment',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11),
          ),
        ],
      ),
    );
  }

  /// Hide, Restore or Delete, whichever applies to [segment].
  PopupMenuItem<String> _hideDeleteItem(DraftSegment segment) =>
      segment.hidden
          ? const PopupMenuItem(
            value: 'restore',
            child: Text('Restore this segment'),
          )
          : segment.canHide
          ? const PopupMenuItem(value: 'hide', child: Text('Hide this segment'))
          : const PopupMenuItem(
            value: 'delete',
            child: Text('Delete this segment'),
          );

  void _segmentAction(DraftSegment segment, String action) {
    switch (action) {
      case 'category':
        unawaited(_changeCategory(segment));
      case 'hide':
        _hide(segment);
      case 'restore':
        _restore(segment);
      case 'delete':
        _delete(segment);
    }
  }

  List<Widget> _segmentList(SegmentEdge? edge, bool canListen) {
    final segments = _draft.segments;
    if (segments.isEmpty) return const [];
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 4, 4),
        child: Row(
          children: [
            Text(
              'Segments (${segments.length})',
              style: const TextStyle(
                color: Color(0xFF2196F3),
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                'Tap one to adjust it',
                textAlign: TextAlign.end,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: EditorColors.muted, fontSize: 12),
              ),
            ),
            Tooltip(
              message: 'Add a 5-second segment at the playhead',
              child: TextButton.icon(
                key: const ValueKey('segments-add'),
                onPressed:
                    _draft.durationMs >= SegmentDraft.minSegmentMs
                        ? _addAtPlayhead
                        : null,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Add'),
              ),
            ),
          ],
        ),
      ),
      for (final (i, s) in segments.indexed) _segmentRow(i, s, edge, canListen),
    ];
  }

  Widget _segmentRow(
    int index,
    DraftSegment s,
    SegmentEdge? edge,
    bool canListen,
  ) {
    final selected = edge != null && edge.segmentKey == s.key;
    final color = _categoryColor(
      s.category,
    ).withValues(alpha: s.hidden ? 0.35 : 1);
    final theme = Theme.of(context);
    final note = _note(s);
    final muted = s.hidden || note != null;
    // Playback does not jump over it: the play button just plays from it.
    final playThrough = s.point || !_skips(s);
    return Material(
      color: selected ? const Color(0xFF2A2A2A) : Colors.transparent,
      child: InkWell(
        key: ValueKey('segments-row-${s.key}'),
        onTap: () => _selectSegment(s),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 0, 6),
          child: Row(
            children: [
              Container(
                width: 4,
                height: 44,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              SizedBox(
                width: 30,
                child: ValueListenableBuilder<int>(
                  valueListenable: playhead,
                  builder: (context, ms, _) {
                    final here =
                        playing &&
                        ms >= s.startMs &&
                        ms < max(s.endMs, s.startMs + 1);
                    return here
                        ? const Icon(
                          Icons.graphic_eq,
                          size: 16,
                          color: EditorColors.playhead,
                        )
                        : Text(
                          '${index + 1}',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: EditorColors.muted),
                        );
                  },
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _categoryLabel(s.category),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: selected ? FontWeight.w600 : null,
                        color: muted ? EditorColors.muted : null,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      s.point
                          ? _time(s.startMs)
                          : '${_time(s.startMs)} – ${_time(s.endMs)} · '
                              '${_time(s.lengthMs)}',
                      style: const TextStyle(
                        color: EditorColors.muted,
                        fontSize: 13,
                        fontFeatures: tabularFigures,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        EditorBadge(
                          text: _sourceName(s),
                          color: _sourceColor(s),
                        ),
                        if (s.origin == SegmentOrigin.yours && s.edited)
                          const EditorBadge(
                            text: 'edited',
                            color: Color(0xFF9E9E9E),
                          ),
                      ],
                    ),
                    if (note != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          note,
                          key: ValueKey('segments-row-note-${s.key}'),
                          style: TextStyle(
                            color: theme.colorScheme.tertiary,
                            fontSize: 12,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              // Plays without a listen mode: the focus card's buttons are
              // about the selected boundary.
              IconButton(
                key: ValueKey('segments-row-play-${s.key}'),
                tooltip: playThrough ? 'Play from here' : 'Hear it skipped',
                onPressed:
                    !canListen
                        ? null
                        : playThrough
                        ? () => playRange(
                          s.startMs,
                          s.startMs + _leadMs * 2,
                          restMs: s.startMs,
                        )
                        : () => _hearSkipped(s, restMs: s.startMs, mode: null),
                icon: Icon(
                  playThrough ? Icons.play_circle_outline : Icons.fast_forward,
                ),
              ),
              PopupMenuButton<String>(
                key: ValueKey('segments-row-menu-${s.key}'),
                tooltip: 'Segment actions',
                onSelected: (value) => _segmentAction(s, value),
                itemBuilder:
                    (_) => [
                      PopupMenuItem(
                        value: 'category',
                        enabled: !s.point,
                        child: const Text('Change category…'),
                      ),
                      _hideDeleteItem(s),
                    ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _transportBar(bool canListen) {
    final markStart = _markStartMs;
    return Material(
      color: EditorColors.panel,
      elevation: 8,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 8, 6),
          child: Row(
            children: [
              IconButton(
                key: const ValueKey('segments-back-5'),
                tooltip: 'Back 5 seconds',
                onPressed: canListen ? () => seekTo(playheadMs - 5000) : null,
                icon: const Icon(Icons.replay_5),
              ),
              IconButton.filled(
                key: const ValueKey('segments-play-pause'),
                tooltip: playing ? 'Pause' : 'Play from here',
                iconSize: 30,
                onPressed: canListen ? togglePlay : null,
                icon: Icon(playing ? Icons.pause : Icons.play_arrow),
              ),
              IconButton(
                key: const ValueKey('segments-forward-5'),
                tooltip: 'Forward 5 seconds',
                onPressed: canListen ? () => seekTo(playheadMs + 5000) : null,
                icon: const Icon(Icons.forward_5),
              ),
              const SizedBox(width: 4),
              Expanded(
                flex: 2,
                child: ValueListenableBuilder<int>(
                  valueListenable: playhead,
                  builder:
                      (context, ms, _) => Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              _preciseTime(ms),
                              key: const ValueKey('segments-position'),
                              style: const TextStyle(
                                fontSize: 15,
                                fontFeatures: tabularFigures,
                              ),
                            ),
                          ),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              _draft.durationMs > 0
                                  ? 'of ${_time(_fileMs)}'
                                  : 'Loading…',
                              style: const TextStyle(
                                fontSize: 11,
                                color: EditorColors.muted,
                              ),
                            ),
                          ),
                        ],
                      ),
                ),
              ),
              if (markStart != null)
                IconButton(
                  key: const ValueKey('segments-mark-cancel'),
                  tooltip: 'Cancel this segment',
                  onPressed: _cancelMark,
                  icon: const Icon(Icons.close),
                ),
              // Shrinks its label on narrow phones instead of overflowing.
              Flexible(
                flex: 3,
                child: Listener(
                  onPointerDown: (_) => captureDown(),
                  onPointerUp: (_) => releaseDown(),
                  onPointerCancel: (_) => releaseDown(),
                  child: FilledButton.tonalIcon(
                    key: const ValueKey('segments-mark'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                    ),
                    onPressed:
                        canListen && _draft.durationMs >= 2000 ? _mark : null,
                    icon: Icon(
                      markStart == null
                          ? Icons.bookmark_add_outlined
                          : Icons.bookmark,
                      size: 20,
                    ),
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child:
                          markStart == null
                              ? const Text('Start skip')
                              : Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('End skip'),
                                  Text(
                                    'from ${_preciseTime(markStart)}',
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontFeatures: tabularFigures,
                                    ),
                                  ),
                                ],
                              ),
                    ),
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

class _Swatch extends StatelessWidget {
  const _Swatch({required this.color, this.dim = false});

  final Color color;
  final bool dim;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 14,
      height: 14,
      decoration: BoxDecoration(
        color: color.withValues(alpha: dim ? 0.35 : 1),
        borderRadius: BorderRadius.circular(2),
        border: Border.all(color: const Color(0xFF555555)),
      ),
    );
  }
}

/// Which colour means which category, for the categories in the list.
class _CategoryLegend extends StatelessWidget {
  const _CategoryLegend({required this.segments});

  final List<DraftSegment> segments;

  @override
  Widget build(BuildContext context) {
    final present = {for (final s in segments) s.category};
    final categories = [
      for (final c in sponsorBlockCategories)
        if (present.contains(c)) c,
      for (final c in present)
        if (!sponsorBlockCategories.contains(c)) c,
    ];
    const muted = Color(0xFF777777);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 22),
        child: Wrap(
          spacing: 12,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final c in categories)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: _categoryColor(c),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    _categoryLabel(c),
                    style: const TextStyle(
                      color: EditorColors.muted,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            const Text.rich(
              TextSpan(
                children: [
                  WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Padding(
                      padding: EdgeInsets.only(right: 4),
                      child: Icon(Icons.touch_app, size: 14, color: muted),
                    ),
                  ),
                  TextSpan(text: 'Tap a boundary · drag to scrub'),
                ],
              ),
              key: ValueKey('segments-legend-hint'),
              style: TextStyle(color: muted, fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.canAdd,
    required this.openFailed,
    required this.onAdd,
  });

  /// The file's length is known (and long enough for a segment).
  final bool canAdd;

  /// The file could not be opened (see the banner above).
  final bool openFailed;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.fromLTRB(8, 12, 8, 4),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            const Icon(Icons.bookmarks, size: 40, color: EditorColors.muted),
            const SizedBox(height: 8),
            Text(
              'No skip segments yet',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            const Text(
              'Play the file and tap Start skip where a part to skip begins, '
              'then End skip where it ends.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFFCCCCCC)),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const ValueKey('segments-add-first'),
              onPressed: canAdd ? onAdd : null,
              icon: const Icon(Icons.add),
              label: const Text('Add one at the playhead'),
            ),
            if (!canAdd)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  openFailed
                      ? 'The file could not be opened, so its length is '
                          'unknown.'
                      : 'Opening the file…',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: EditorColors.muted,
                    fontSize: 12,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
