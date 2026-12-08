import '../database/database.dart';
import 'segment_draft.dart';

/// Whether a save wrote anything, and the stored rows by segment key to
/// compare the next save with.
typedef SegmentSaveResult =
    ({bool changed, Map<String, SponsorBlockSegment> baseline});

/// Stores the skip segment editor's [segments] for [track] in one
/// transaction: rows whose segment was deleted go, changed ones are updated
/// and new ones inserted. [baseline] is what the editor opened (or last
/// saved) with, by segment key.
///
/// A SponsorBlock check while the editor was open replaces SponsorBlock's
/// rows with new ids; such a row is found again by its uuid, so a hide or
/// an edit lands on the row that is there now. Rows the editor never had
/// (one marked in the player meanwhile) are left alone.
///
/// Segments the user left as they were are not written, so a SponsorBlock
/// check meanwhile keeps its new times and removals; a segment the user
/// changed is written over the row there now, or stored again if that row
/// is gone.
Future<SegmentSaveResult> saveSegmentDraft(
  AppDatabase db,
  Track track,
  List<DraftSegment> segments,
  Map<String, SponsorBlockSegment> baseline,
) {
  return db.transaction(() async {
    final current = await db.getSegmentsForTrack(track.id);
    final byId = {for (final r in current) r.id: r};
    final byUuid = <String, SponsorBlockSegment>{};
    for (final r in current) {
      final uuid = r.uuid;
      if (uuid != null) byUuid.putIfAbsent(uuid, () => r);
    }
    final resolved = <String, SponsorBlockSegment>{};
    final taken = <int>{};
    for (final entry in baseline.entries) {
      final old = entry.value;
      var row = byId[old.id];
      // An id that now belongs to another segment does not count.
      if (row != null && old.uuid != null && row.uuid != old.uuid) row = null;
      final uuid = old.uuid;
      if (row == null && uuid != null) row = byUuid[uuid];
      if (row == null || taken.contains(row.id)) continue;
      taken.add(row.id);
      resolved[entry.key] = row;
    }

    final changes = segmentChanges(segments, resolved, track, opened: baseline);

    /// The rows to compare the next save with, by segment key.
    Map<String, SponsorBlockSegment> nextBaseline(
      Map<int, SponsorBlockSegment> rows,
      Map<String, int> insertedIds,
    ) {
      final next = <String, SponsorBlockSegment>{};
      for (final s in segments) {
        // Not written: compared with the editor's copy again next time, so
        // a later save does not write its old times over a newer check.
        if (changes.untouched.contains(s.key)) {
          next[s.key] = baseline[s.key]!;
          continue;
        }
        final id = insertedIds[s.key] ?? resolved[s.key]?.id;
        final row = id == null ? null : rows[id];
        if (row != null) next[s.key] = row;
      }
      return next;
    }

    if (changes.isEmpty) {
      return (changed: false, baseline: nextBaseline(byId, const {}));
    }
    for (final id in changes.deleteIds) {
      await db.deleteSegment(id);
    }
    for (final entry in changes.updates.entries) {
      final row = entry.value;
      await db.updateSegment(
        entry.key,
        source: row.source.value,
        category: row.category.value,
        startMs: row.startMs.value,
        endMs: row.endMs.value,
      );
    }
    final insertedIds = <String, int>{};
    for (final (key, row) in changes.inserts) {
      insertedIds[key] = await db.insertSegment(row);
    }

    final after = {
      for (final r in await db.getSegmentsForTrack(track.id)) r.id: r,
    };
    return (changed: true, baseline: nextBaseline(after, insertedIds));
  });
}
