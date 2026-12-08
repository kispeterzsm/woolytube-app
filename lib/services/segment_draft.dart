import 'dart:math';

import 'package:drift/drift.dart' show Value;

import '../database/database.dart';
import 'sponsorblock_categories.dart';

/// Where a skip segment came from: SponsorBlock, or marked by the user
/// (stored as source 'local').
enum SegmentOrigin { sponsorBlock, yours }

/// Which end of a segment a boundary is. A highlight has one spot, a point.
enum SegmentSide { start, end, point }

/// One skip segment while it is being edited. Values are never changed in
/// place; every edit makes a new copy.
class DraftSegment {
  /// Stays the same while the segment is edited: `row-<id>` for a stored
  /// row, [newKey] for one added in the editor.
  final String key;
  final String category;
  final int startMs;
  final int endMs;

  /// A SponsorBlock segment the user hid: it is not skipped, and the next
  /// SponsorBlock check does not bring it back.
  final bool hidden;
  final SegmentOrigin origin;

  /// The row as the editor opened it (its uuid, action type, votes, …);
  /// null for a segment added in the editor.
  final SponsorBlockSegment? loaded;

  const DraftSegment({
    required this.key,
    required this.category,
    required this.startMs,
    required this.endMs,
    this.hidden = false,
    this.origin = SegmentOrigin.yours,
    this.loaded,
  });

  factory DraftSegment.fromRow(SponsorBlockSegment row) => DraftSegment(
    key: 'row-${row.id}',
    category: row.category,
    startMs: row.startMs,
    endMs: row.endMs,
    hidden: row.source == 'hidden',
    origin:
        row.source == 'local'
            ? SegmentOrigin.yours
            : SegmentOrigin.sponsorBlock,
    loaded: row,
  );

  /// A new segment of the user's own.
  factory DraftSegment.create({
    required String category,
    required int startMs,
    required int endMs,
  }) => DraftSegment(
    key: newKey(),
    category: category,
    startMs: startMs,
    endMs: endMs,
  );

  static int _keyCounter = 0;

  /// A new, unique key.
  static String newKey() =>
      'new-${DateTime.now().microsecondsSinceEpoch}-${_keyCounter++}';

  /// A SponsorBlock highlight: one spot to jump to, stored with a 1 ms
  /// length. It moves as a whole and is never skipped.
  bool get point => loaded?.actionType == 'poi';

  int get lengthMs => endMs - startMs;

  /// Delete hides it (so SponsorBlock does not bring it back) rather than
  /// removing it: a SponsorBlock segment with an id.
  bool get canHide =>
      origin == SegmentOrigin.sponsorBlock && loaded?.uuid != null;

  /// Its times or category differ from SponsorBlock's (or from the row as
  /// it was stored, for the user's own).
  bool get edited {
    final row = loaded;
    return row != null &&
        (row.source == 'override' ||
            startMs != row.startMs ||
            endMs != row.endMs ||
            category != row.category);
  }

  /// The source to store: 'local', 'hidden', 'override' or 'sponsorblock'.
  String get storedSource =>
      origin == SegmentOrigin.yours
          ? 'local'
          : hidden
          ? 'hidden'
          : edited
          ? 'override'
          : 'sponsorblock';

  /// The action type to store: SponsorBlock's, or 'skip'.
  String get actionType => loaded?.actionType ?? 'skip';

  DraftSegment copyWith({
    String? category,
    int? startMs,
    int? endMs,
    bool? hidden,
  }) => DraftSegment(
    key: key,
    category: category ?? this.category,
    startMs: startMs ?? this.startMs,
    endMs: endMs ?? this.endMs,
    hidden: hidden ?? this.hidden,
    origin: origin,
    loaded: loaded,
  );

  bool _sameAs(DraftSegment other) =>
      key == other.key &&
      category == other.category &&
      startMs == other.startMs &&
      endMs == other.endMs &&
      hidden == other.hidden;

  @override
  String toString() =>
      'DraftSegment($key, $category, $startMs-$endMs'
      '${hidden ? ', hidden' : ''})';
}

/// A boundary the user can move: a segment's start or end, or a
/// highlight's spot.
class SegmentEdge {
  final String segmentKey;
  final SegmentSide side;
  final int ms;

  const SegmentEdge({
    required this.segmentKey,
    required this.side,
    required this.ms,
  });

  /// Stays the same while the edge is moved, so a selection can follow it.
  String get key => '$segmentKey|${side.name}';

  @override
  bool operator ==(Object other) =>
      other is SegmentEdge &&
      other.segmentKey == segmentKey &&
      other.side == side &&
      other.ms == ms;

  @override
  int get hashCode => Object.hash(segmentKey, side, ms);

  @override
  String toString() => 'SegmentEdge($segmentKey, ${side.name}, $ms)';
}

/// One file's skip segments while the editor is open, with undo and redo.
/// Every change returns a new draft; a change that is not allowed returns
/// the same draft.
///
/// Segments may overlap (SponsorBlock's often do): other segments never
/// limit where a boundary can go.
class SegmentDraft {
  /// No segment can be made shorter than this (one that already is can
  /// only grow).
  static const minSegmentMs = 1000;

  static const _maxHistory = 200;

  /// Sorted by start, then end, then key.
  final List<DraftSegment> segments;

  /// The file length. Never shorter than the last segment's end.
  final int durationMs;

  final List<List<DraftSegment>> _past;
  final List<List<DraftSegment>> _future;
  final List<DraftSegment> _initial;

  SegmentDraft(List<DraftSegment> segments, {required int durationMs})
    : this._(
        _sorted(segments),
        durationMs: durationMs,
        past: const [],
        future: const [],
        initial: null,
      );

  factory SegmentDraft.fromRows(
    List<SponsorBlockSegment> rows, {
    required int durationMs,
  }) => SegmentDraft([
    for (final r in rows) DraftSegment.fromRow(r),
  ], durationMs: durationMs);

  SegmentDraft._(
    List<DraftSegment> segments, {
    required int durationMs,
    required List<List<DraftSegment>> past,
    required List<List<DraftSegment>> future,
    required List<DraftSegment>? initial,
  }) : segments = List.unmodifiable(segments),
       durationMs = max(
         max(durationMs, 0),
         segments.isEmpty ? 0 : segments.map((s) => s.endMs).reduce(max),
       ),
       _past = past,
       _future = future,
       _initial = initial ?? List.unmodifiable(segments);

  static List<DraftSegment> _sorted(List<DraftSegment> segments) =>
      [...segments]..sort((a, b) {
        final byStart = a.startMs.compareTo(b.startMs);
        if (byStart != 0) return byStart;
        final byEnd = a.endMs.compareTo(b.endMs);
        if (byEnd != 0) return byEnd;
        return a.key.compareTo(b.key);
      });

  /// The list differs from the one the editor started with (or last saved).
  bool get dirty {
    if (segments.length != _initial.length) return true;
    for (var i = 0; i < segments.length; i++) {
      if (!segments[i]._sameAs(_initial[i])) return true;
    }
    return false;
  }

  bool get canUndo => _past.isNotEmpty;
  bool get canRedo => _future.isNotEmpty;

  SegmentDraft undo() {
    if (!canUndo) return this;
    return SegmentDraft._(
      _past.last,
      durationMs: durationMs,
      past: _past.sublist(0, _past.length - 1),
      future: [segments, ..._future],
      initial: _initial,
    );
  }

  SegmentDraft redo() {
    if (!canRedo) return this;
    return SegmentDraft._(
      _future.first,
      durationMs: durationMs,
      past: [..._past, segments],
      future: _future.sublist(1),
      initial: _initial,
    );
  }

  /// The same draft after [saved] (by default its segments as they are)
  /// was saved: not [dirty] while its segments are that list. Undo and
  /// redo keep their steps.
  SegmentDraft markSaved([List<DraftSegment>? saved]) => SegmentDraft._(
    segments,
    durationMs: durationMs,
    past: _past,
    future: _future,
    initial: saved == null ? segments : List.unmodifiable(_sorted(saved)),
  );

  /// The same draft with a corrected file length. Not an undoable change.
  SegmentDraft withDuration(int durationMs) => SegmentDraft._(
    segments,
    durationMs: durationMs,
    past: _past,
    future: _future,
    initial: _initial,
  );

  SegmentDraft _change(List<DraftSegment> next) {
    final past = [..._past, segments];
    if (past.length > _maxHistory) past.removeAt(0);
    return SegmentDraft._(
      _sorted(next),
      durationMs: durationMs,
      past: past,
      future: const [],
      initial: _initial,
    );
  }

  SegmentDraft _replace(DraftSegment segment) =>
      _change([for (final s in segments) s.key == segment.key ? segment : s]);

  /// Every boundary, in time order (then in segment order): a start and
  /// an end per segment, one point per highlight.
  List<SegmentEdge> get edges {
    final result = <(SegmentEdge, int, int)>[];
    for (final (i, s) in segments.indexed) {
      if (s.point) {
        result.add((
          SegmentEdge(
            segmentKey: s.key,
            side: SegmentSide.point,
            ms: s.startMs,
          ),
          i,
          0,
        ));
      } else {
        result.add((
          SegmentEdge(
            segmentKey: s.key,
            side: SegmentSide.start,
            ms: s.startMs,
          ),
          i,
          0,
        ));
        result.add((
          SegmentEdge(segmentKey: s.key, side: SegmentSide.end, ms: s.endMs),
          i,
          1,
        ));
      }
    }
    result.sort((a, b) {
      final byMs = a.$1.ms.compareTo(b.$1.ms);
      if (byMs != 0) return byMs;
      final bySegment = a.$2.compareTo(b.$2);
      if (bySegment != 0) return bySegment;
      return a.$3.compareTo(b.$3);
    });
    return [for (final (e, _, _) in result) e];
  }

  /// The edge with this [SegmentEdge.key] as the draft stands now.
  SegmentEdge? edgeByKey(String key) {
    for (final e in edges) {
      if (e.key == key) return e;
    }
    return null;
  }

  /// The edge closest to [ms], or null when there are no segments.
  SegmentEdge? nearestEdge(int ms) {
    SegmentEdge? best;
    for (final e in edges) {
      if (best == null || (e.ms - ms).abs() < (best.ms - ms).abs()) best = e;
    }
    return best;
  }

  DraftSegment? segmentByKey(String key) {
    for (final s in segments) {
      if (s.key == key) return s;
    }
    return null;
  }

  /// The closest position to [ms] that [edge] can move to: inside the file
  /// and leaving its segment at least [minSegmentMs] long. A segment that
  /// is already shorter can grow but never shrink. Other segments never
  /// limit it: segments may overlap.
  int clampEdge(SegmentEdge edge, int ms) {
    final s = segmentByKey(edge.segmentKey);
    if (s == null) return edge.ms;
    switch (edge.side) {
      case SegmentSide.point:
        return ms.clamp(0, max(0, durationMs - max(1, s.lengthMs)));
      case SegmentSide.start:
        var hi = min(s.endMs - minSegmentMs, durationMs);
        // Too short already: it may stay, and only move earlier.
        if (hi < s.startMs) hi = s.startMs;
        return ms.clamp(0, hi);
      case SegmentSide.end:
        var lo = s.startMs + minSegmentMs;
        if (lo > s.endMs) lo = s.endMs;
        return ms.clamp(lo, max(lo, durationMs));
    }
  }

  /// Moves [edge] to [ms] (clamped). A point moves as a whole and keeps
  /// its stored length.
  SegmentDraft moveEdge(SegmentEdge edge, int ms) {
    final s = segmentByKey(edge.segmentKey);
    if (s == null) return this;
    final target = clampEdge(edge, ms);
    switch (edge.side) {
      case SegmentSide.point:
        if (target == s.startMs) return this;
        return _replace(
          s.copyWith(startMs: target, endMs: target + s.lengthMs),
        );
      case SegmentSide.start:
        if (target == s.startMs) return this;
        return _replace(s.copyWith(startMs: target));
      case SegmentSide.end:
        if (target == s.endMs) return this;
        return _replace(s.copyWith(endMs: target));
    }
  }

  /// Adds [segment]; nothing happens when it is shorter than
  /// [minSegmentMs] or not inside the file.
  SegmentDraft add(DraftSegment segment) {
    if (segment.lengthMs < minSegmentMs ||
        segment.startMs < 0 ||
        segment.endMs > durationMs ||
        segmentByKey(segment.key) != null) {
      return this;
    }
    return _change([...segments, segment]);
  }

  /// Changes a segment's category. A highlight's cannot change.
  SegmentDraft setCategory(String key, String category) {
    final s = segmentByKey(key);
    if (s == null || s.point || s.category == category) return this;
    return _replace(s.copyWith(category: category));
  }

  /// Hides a SponsorBlock segment (see [DraftSegment.canHide]).
  SegmentDraft hide(String key) {
    final s = segmentByKey(key);
    if (s == null || !s.canHide || s.hidden) return this;
    return _replace(s.copyWith(hidden: true));
  }

  SegmentDraft restore(String key) {
    final s = segmentByKey(key);
    if (s == null || !s.hidden) return this;
    return _replace(s.copyWith(hidden: false));
  }

  /// Removes a segment that cannot be hidden: the user's own, or a
  /// SponsorBlock one without an id.
  SegmentDraft remove(String key) {
    final s = segmentByKey(key);
    if (s == null || s.canHide) return this;
    return _change([
      for (final other in segments)
        if (other.key != key) other,
    ]);
  }

  /// The stretch playback would jump over around [key]: this segment
  /// merged with the overlapping or touching ones for which [skips] is
  /// true. Hidden segments and highlights never count.
  ({int startMs, int endMs}) skipRangeAround(
    String key,
    bool Function(DraftSegment segment) skips,
  ) {
    final s = segmentByKey(key);
    if (s == null) return (startMs: 0, endMs: 0);
    var start = s.startMs;
    var end = s.endMs;
    final others = [
      for (final o in segments)
        if (o.key != key && !o.hidden && !o.point && skips(o)) o,
    ];
    var grew = true;
    while (grew) {
      grew = false;
      for (final o in others) {
        if (o.startMs > end || o.endMs < start) continue;
        if (o.startMs < start) {
          start = o.startMs;
          grew = true;
        }
        if (o.endMs > end) {
          end = o.endMs;
          grew = true;
        }
      }
    }
    return (startMs: start, endMs: end);
  }
}

/// The writes that store a draft's segments over the rows it was opened
/// (or last saved) with.
class SegmentChanges {
  final List<int> deleteIds;

  /// Per row id: the new source, category, start and end.
  final Map<int, SponsorBlockSegmentsCompanion> updates;

  /// New rows, by the segment's key.
  final List<(String key, SponsorBlockSegmentsCompanion row)> inserts;

  /// Segments still as the editor opened (or last saved) them: nothing is
  /// written for them.
  final Set<String> untouched;

  const SegmentChanges({
    required this.deleteIds,
    required this.updates,
    required this.inserts,
    this.untouched = const {},
  });

  bool get isEmpty => deleteIds.isEmpty && updates.isEmpty && inserts.isEmpty;
}

/// Whether [row] already stores [s] as the draft has it.
bool _storedAs(DraftSegment s, SponsorBlockSegment row) =>
    row.source == s.storedSource &&
    row.category == s.category &&
    row.startMs == s.startMs &&
    row.endMs == s.endMs;

/// What to write to store [segments], given the stored rows by segment
/// key ([baseline]): rows whose segment is gone are deleted, changed ones
/// updated and new ones inserted.
///
/// [opened] is the rows as the editor opened or last saved them. A segment
/// still as it was there is not written: a SponsorBlock check while the
/// editor was open may have moved or removed its row, and the editor's old
/// copy must not undo that.
SegmentChanges segmentChanges(
  List<DraftSegment> segments,
  Map<String, SponsorBlockSegment> baseline,
  Track track, {
  Map<String, SponsorBlockSegment>? opened,
}) {
  final keys = {for (final s in segments) s.key};
  final deleteIds = [
    for (final entry in baseline.entries)
      if (!keys.contains(entry.key)) entry.value.id,
  ];
  final updates = <int, SponsorBlockSegmentsCompanion>{};
  final inserts = <(String, SponsorBlockSegmentsCompanion)>[];
  final untouched = <String>{};
  for (final s in segments) {
    final was = opened?[s.key];
    if (was != null && _storedAs(s, was)) {
      untouched.add(s.key);
      continue;
    }
    final row = baseline[s.key];
    final source = s.storedSource;
    if (row == null) {
      final loaded = s.loaded;
      inserts.add((
        s.key,
        SponsorBlockSegmentsCompanion.insert(
          trackId: track.id,
          videoId: track.videoId,
          source: source,
          uuid: Value(loaded?.uuid),
          category: s.category,
          actionType: Value(s.actionType),
          startMs: s.startMs,
          endMs: s.endMs,
          votes: Value(loaded?.votes),
          locked: Value(loaded?.locked),
          description: Value(loaded?.description),
          createdAt: loaded?.createdAt ?? DateTime.now(),
        ),
      ));
    } else if (!_storedAs(s, row)) {
      updates[row.id] = SponsorBlockSegmentsCompanion(
        source: Value(source),
        category: Value(s.category),
        startMs: Value(s.startMs),
        endMs: Value(s.endMs),
      );
    }
  }
  return SegmentChanges(
    deleteIds: deleteIds,
    updates: updates,
    inserts: inserts,
    untouched: untouched,
  );
}

/// What the playlist does with each category.
Map<String, SponsorBlockCategoryAction> _actionsFor(Playlist? playlist) =>
    playlist == null
        ? defaultSponsorBlockCategoryActions()
        : decodeSponsorBlockCategoryActions(
          playlist.sponsorBlockCategoryActions,
          legacyCategories: playlist.sponsorBlockCategories,
        );

/// SponsorBlock's times are for the YouTube video, and are not used with
/// the user's own replacement file (edited ones are).
bool _unusedOnFile(DraftSegment s, Track track) =>
    track.isLocalReplacement && s.storedSource == 'sponsorblock';

/// Whether playback skips [s] as the draft has it, with the playlist's
/// category actions. Whether SponsorBlock is on for the whole playlist is
/// not part of it (the editor says so once, in a banner).
bool segmentIsSkipped(
  DraftSegment s, {
  required Playlist? playlist,
  required Track track,
}) {
  if (s.hidden || s.point || s.actionType != 'skip') return false;
  if (!isSponsorBlockCategory(s.category) || _unusedOnFile(s, track)) {
    return false;
  }
  return _actionsFor(playlist)[s.category] ==
      SponsorBlockCategoryAction.autoSkip;
}

/// Why playback does not skip [s], or null when it does (or it is hidden,
/// which its badge already says).
String? segmentPlaybackNote(
  DraftSegment s, {
  required Playlist? playlist,
  required Track track,
}) {
  if (s.hidden) return null;
  if (_unusedOnFile(s, track)) {
    return 'Not used: SponsorBlock times are for the YouTube video, not your '
        'own file';
  }
  if (!isSponsorBlockCategory(s.category)) {
    return 'Not skipped: the category “${s.category}” is not known';
  }
  final label = sponsorBlockCategoryLabels[s.category] ?? s.category;
  final action =
      _actionsFor(playlist)[s.category] ?? SponsorBlockCategoryAction.disabled;
  if (s.point) {
    return action == SponsorBlockCategoryAction.disabled
        ? 'Not shown: “$label” is set to Ignore in this playlist'
        : null;
  }
  if (action == SponsorBlockCategoryAction.disabled) {
    return 'Not skipped: “$label” is set to Ignore in this playlist';
  }
  if (action == SponsorBlockCategoryAction.showInSeekbar) {
    return 'Shown on the progress bar, not skipped';
  }
  if (s.actionType != 'skip') {
    return 'Not skipped: SponsorBlock marks it as “${s.actionType}”';
  }
  return null;
}
