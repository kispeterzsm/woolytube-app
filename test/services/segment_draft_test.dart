import 'package:flutter_test/flutter_test.dart';
import 'package:woolytube/database/database.dart';
import 'package:woolytube/services/segment_draft.dart';

import '../helpers/test_database.dart';

var _nextId = 1;

/// A stored segment row.
SponsorBlockSegment row({
  int? id,
  String source = 'sponsorblock',
  String? uuid = 'uuid',
  String category = 'sponsor',
  String actionType = 'skip',
  required int start,
  required int end,
}) => SponsorBlockSegment(
  id: id ?? _nextId++,
  trackId: 1,
  videoId: 'video-1',
  source: source,
  uuid: source == 'local' ? null : uuid,
  category: category,
  actionType: actionType,
  startMs: start,
  endMs: end,
  votes: 3,
  locked: false,
  description: null,
  createdAt: DateTime(2024),
);

SegmentEdge edgeOf(SegmentDraft d, String key, SegmentSide side) =>
    d.edgeByKey('$key|${side.name}')!;

void main() {
  late AppDatabase db;
  late Track track;
  late Playlist playlist;

  setUp(() async {
    db = openTestDatabase();
    playlist = await insertTestPlaylist(db);
    track = await insertTestTrack(db, playlistId: playlist.id);
  });

  tearDown(() => db.close());

  group('SegmentDraft', () {
    test('fromRows sorts, keeps overlaps and finds highlights', () {
      final d = SegmentDraft.fromRows([
        row(id: 3, start: 50000, end: 60000),
        row(id: 1, start: 10000, end: 30000),
        row(id: 2, start: 20000, end: 40000, category: 'selfpromo'),
        row(
          id: 4,
          start: 70000,
          end: 70001,
          category: 'poi_highlight',
          actionType: 'poi',
        ),
      ], durationMs: 0);
      expect(
        [for (final s in d.segments) s.key],
        ['row-1', 'row-2', 'row-3', 'row-4'],
      );
      expect(d.segments[3].point, isTrue);
      expect(d.segments[0].point, isFalse);
      expect(d.durationMs, 70001, reason: 'never shorter than the last end');
      expect(d.dirty, isFalse);
    });

    test('origin, hidden and canHide come from the row', () {
      final d = SegmentDraft.fromRows([
        row(id: 1, start: 0, end: 2000, source: 'local'),
        row(id: 2, start: 3000, end: 5000, source: 'hidden'),
        row(id: 3, start: 6000, end: 8000, uuid: null),
        row(id: 4, start: 9000, end: 11000, source: 'override'),
      ], durationMs: 20000);
      final [local, hidden, noUuid, override] = d.segments;
      expect(local.origin, SegmentOrigin.yours);
      expect(local.canHide, isFalse);
      expect(hidden.hidden, isTrue);
      expect(hidden.canHide, isTrue);
      expect(noUuid.origin, SegmentOrigin.sponsorBlock);
      expect(noUuid.canHide, isFalse);
      expect(override.edited, isTrue);
      expect(override.storedSource, 'override');
      expect(local.storedSource, 'local');
      expect(hidden.storedSource, 'hidden');
      expect(noUuid.storedSource, 'sponsorblock');
    });

    test('edges: two per range, one per point, in time order', () {
      final d = SegmentDraft.fromRows([
        row(id: 1, start: 10000, end: 30000),
        row(id: 2, start: 20000, end: 40000),
        row(
          id: 3,
          start: 25000,
          end: 25001,
          category: 'poi_highlight',
          actionType: 'poi',
        ),
      ], durationMs: 60000);
      expect(
        [for (final e in d.edges) e.key],
        ['row-1|start', 'row-2|start', 'row-3|point', 'row-1|end', 'row-2|end'],
      );
      final moved = d.moveEdge(edgeOf(d, 'row-1', SegmentSide.end), 15000);
      expect(moved.edgeByKey('row-1|end')!.ms, 15000);
      expect(moved.nearestEdge(14000)!.key, 'row-1|end');
      expect(d.nearestEdge(0)!.key, 'row-1|start');
      expect(SegmentDraft([], durationMs: 0).nearestEdge(0), isNull);
    });

    test('clampEdge keeps 1 s and the file, not other segments', () {
      final d = SegmentDraft.fromRows([
        row(id: 1, start: 10000, end: 20000),
        row(id: 2, start: 15000, end: 30000),
      ], durationMs: 60000);
      final start = edgeOf(d, 'row-1', SegmentSide.start);
      final end = edgeOf(d, 'row-1', SegmentSide.end);
      expect(d.clampEdge(start, 25000), 19000);
      expect(d.clampEdge(start, -500), 0);
      expect(d.clampEdge(end, 5000), 11000);
      expect(d.clampEdge(end, 90000), 60000);
      // The overlapping segment does not stop it.
      expect(d.clampEdge(end, 35000), 35000);
      expect(d.clampEdge(edgeOf(d, 'row-2', SegmentSide.start), 2000), 2000);
    });

    test('a segment under 1 s can grow but never shrink', () {
      final d = SegmentDraft.fromRows([
        row(id: 1, start: 10000, end: 10500),
      ], durationMs: 60000);
      final start = edgeOf(d, 'row-1', SegmentSide.start);
      final end = edgeOf(d, 'row-1', SegmentSide.end);
      expect(d.clampEdge(start, 9000), 9000, reason: 'longer is fine');
      expect(
        d.clampEdge(start, 10200),
        10000,
        reason: 'a later request does not move it earlier, nor shrink it',
      );
      expect(d.clampEdge(end, 10200), 10500);
      expect(d.clampEdge(end, 12000), 12000);
      expect(identical(d.moveEdge(start, 10300), d), isTrue);
    });

    test('a point moves as a whole and keeps its length', () {
      final d = SegmentDraft.fromRows([
        row(
          id: 1,
          start: 30000,
          end: 30001,
          category: 'poi_highlight',
          actionType: 'poi',
        ),
      ], durationMs: 60000);
      final point = edgeOf(d, 'row-1', SegmentSide.point);
      final moved = d.moveEdge(point, 31234);
      expect(moved.segments.single.startMs, 31234);
      expect(moved.segments.single.endMs, 31235);
      expect(moved.clampEdge(point, 70000), 59999);
      expect(moved.dirty, isTrue);
      expect(identical(d.setCategory('row-1', 'sponsor'), d), isTrue);
    });

    test('add, setCategory, hide, restore and remove', () {
      final d = SegmentDraft.fromRows([
        row(id: 1, start: 10000, end: 20000),
        row(id: 2, start: 30000, end: 40000, source: 'local'),
      ], durationMs: 60000);
      final added = d.add(
        DraftSegment.create(category: 'intro', startMs: 0, endMs: 5000),
      );
      expect(added.segments.first.category, 'intro');
      expect(added.segments.first.origin, SegmentOrigin.yours);
      expect(
        identical(
          d.add(DraftSegment.create(category: 'intro', startMs: 0, endMs: 900)),
          d,
        ),
        isTrue,
        reason: 'too short',
      );
      expect(
        identical(
          d.add(
            DraftSegment.create(
              category: 'intro',
              startMs: 59000,
              endMs: 61000,
            ),
          ),
          d,
        ),
        isTrue,
        reason: 'past the end of the file',
      );

      final recategorised = d.setCategory('row-2', 'outro');
      expect(recategorised.segmentByKey('row-2')!.category, 'outro');

      final hidden = d.hide('row-1');
      expect(hidden.segmentByKey('row-1')!.hidden, isTrue);
      expect(identical(d.hide('row-2'), d), isTrue, reason: 'yours deletes');
      expect(hidden.restore('row-1').segmentByKey('row-1')!.hidden, isFalse);
      expect(identical(d.restore('row-1'), d), isTrue);

      expect(
        identical(d.remove('row-1'), d),
        isTrue,
        reason: 'a SponsorBlock segment is hidden, not removed',
      );
      expect(d.remove('row-2').segments, hasLength(1));
    });

    test('undo, redo, dirty, markSaved and withDuration', () {
      final d = SegmentDraft.fromRows([
        row(id: 1, start: 10000, end: 20000),
      ], durationMs: 60000);
      final moved = d.moveEdge(edgeOf(d, 'row-1', SegmentSide.end), 25000);
      expect(moved.dirty, isTrue);
      expect(moved.canUndo, isTrue);
      final undone = moved.undo();
      expect(undone.dirty, isFalse);
      expect(undone.canRedo, isTrue);
      expect(undone.redo().segments.single.endMs, 25000);

      final saved = moved.markSaved();
      expect(saved.dirty, isFalse);
      expect(saved.canUndo, isTrue);
      expect(saved.undo().dirty, isTrue, reason: 'away from what was saved');

      final longer = moved.withDuration(90000);
      expect(longer.durationMs, 90000);
      expect(longer.canUndo, isTrue);
      expect(longer.dirty, isTrue);
    });

    test('skipRangeAround merges overlapping and touching skipped ones', () {
      final d = SegmentDraft.fromRows([
        row(id: 1, start: 10000, end: 20000),
        row(id: 2, start: 18000, end: 25000),
        row(id: 3, start: 25000, end: 27000),
        row(id: 4, start: 26000, end: 40000, source: 'hidden'),
        row(id: 5, start: 5000, end: 10000, category: 'filler'),
        row(id: 6, start: 50000, end: 55000),
      ], durationMs: 60000);
      bool skips(DraftSegment s) => s.category == 'sponsor';
      expect(d.skipRangeAround('row-1', skips), (startMs: 10000, endMs: 27000));
      expect(d.skipRangeAround('row-6', skips), (startMs: 50000, endMs: 55000));
      // The segment itself counts even when it would not be skipped.
      expect(d.skipRangeAround('row-5', skips), (startMs: 5000, endMs: 27000));
    });
  });

  group('segmentChanges', () {
    Map<String, SponsorBlockSegment> baselineOf(List<SponsorBlockSegment> r) =>
        {for (final x in r) 'row-${x.id}': x};

    test('an unchanged draft writes nothing', () {
      final rows = [
        row(id: 1, start: 0, end: 2000),
        row(id: 2, start: 3000, end: 5000, source: 'override'),
        row(id: 3, start: 6000, end: 8000, source: 'hidden'),
        row(id: 4, start: 9000, end: 11000, source: 'local'),
      ];
      final d = SegmentDraft.fromRows(rows, durationMs: 20000);
      expect(segmentChanges(d.segments, baselineOf(rows), track).isEmpty, true);
    });

    test('with opened, a segment left as opened writes nothing even when '
        'its row moved', () {
      final r = row(id: 1, start: 10000, end: 20000);
      final d = SegmentDraft.fromRows([r], durationMs: 60000);
      // A SponsorBlock check moved the row while the editor was open.
      final current = r.copyWith(startMs: 12000, endMs: 22000);
      final changes = segmentChanges(
        d.segments,
        {'row-1': current},
        track,
        opened: {'row-1': r},
      );
      expect(changes.isEmpty, isTrue);
      expect(changes.untouched, {'row-1'});

      final moved = d.moveEdge(edgeOf(d, 'row-1', SegmentSide.end), 25000);
      final update =
          segmentChanges(
            moved.segments,
            {'row-1': current},
            track,
            opened: {'row-1': r},
          ).updates[1]!;
      expect(update.startMs.value, 10000);
      expect(update.endMs.value, 25000);
      expect(update.source.value, 'override');
    });

    test('a moved SponsorBlock segment becomes an override', () {
      final rows = [row(id: 1, start: 10000, end: 20000)];
      final d = SegmentDraft.fromRows(rows, durationMs: 60000);
      final moved = d.moveEdge(edgeOf(d, 'row-1', SegmentSide.start), 9000);
      final changes = segmentChanges(moved.segments, baselineOf(rows), track);
      final update = changes.updates[1]!;
      expect(update.source.value, 'override');
      expect(update.startMs.value, 9000);
      expect(update.endMs.value, 20000);
      expect(changes.deleteIds, isEmpty);
      expect(changes.inserts, isEmpty);
    });

    test('hide, restore and restore after a move', () {
      final sb = [row(id: 1, start: 10000, end: 20000)];
      final d = SegmentDraft.fromRows(sb, durationMs: 60000);
      expect(
        segmentChanges(
          d.hide('row-1').segments,
          baselineOf(sb),
          track,
        ).updates[1]!.source.value,
        'hidden',
      );

      final hiddenRows = [
        row(id: 1, start: 10000, end: 20000, source: 'hidden'),
      ];
      final h = SegmentDraft.fromRows(hiddenRows, durationMs: 60000);
      expect(
        segmentChanges(
          h.restore('row-1').segments,
          baselineOf(hiddenRows),
          track,
        ).updates[1]!.source.value,
        'sponsorblock',
      );
      final movedBack = h
          .restore('row-1')
          .moveEdge(edgeOf(h, 'row-1', SegmentSide.end), 22000);
      expect(
        segmentChanges(
          movedBack.segments,
          baselineOf(hiddenRows),
          track,
        ).updates[1]!.source.value,
        'override',
      );
    });

    test('the user\'s own segments stay local; removed ones are deleted', () {
      final rows = [
        row(id: 1, start: 10000, end: 20000, source: 'local'),
        row(id: 2, start: 30000, end: 40000, source: 'local'),
      ];
      final d = SegmentDraft.fromRows(rows, durationMs: 60000);
      final next = d
          .moveEdge(edgeOf(d, 'row-1', SegmentSide.end), 25000)
          .remove('row-2');
      final changes = segmentChanges(next.segments, baselineOf(rows), track);
      expect(changes.updates[1]!.source.value, 'local');
      expect(changes.updates[1]!.endMs.value, 25000);
      expect(changes.deleteIds, [2]);
    });

    test('a new segment is inserted as local skip for the track', () {
      final d = SegmentDraft(
        [],
        durationMs: 60000,
      ).add(DraftSegment.create(category: 'intro', startMs: 0, endMs: 5000));
      final changes = segmentChanges(d.segments, const {}, track);
      final (key, insert) = changes.inserts.single;
      expect(key, d.segments.single.key);
      expect(insert.source.value, 'local');
      expect(insert.actionType.value, 'skip');
      expect(insert.videoId.value, track.videoId);
      expect(insert.trackId.value, track.id);
      expect(insert.uuid.value, isNull);
    });

    test('undoing an add after a save deletes the saved row', () {
      final added = SegmentDraft(
        [],
        durationMs: 60000,
      ).add(DraftSegment.create(category: 'intro', startMs: 0, endMs: 5000));
      final key = added.segments.single.key;
      final saved = added.markSaved();
      final baseline = {
        key: row(
          id: 77,
          source: 'local',
          category: 'intro',
          start: 0,
          end: 5000,
        ),
      };
      expect(segmentChanges(saved.segments, baseline, track).isEmpty, isTrue);
      final undone = saved.undo();
      expect(undone.dirty, isTrue);
      expect(segmentChanges(undone.segments, baseline, track).deleteIds, [77]);
    });
  });

  group('playback notes', () {
    DraftSegment seg({
      String category = 'sponsor',
      String source = 'sponsorblock',
      String actionType = 'skip',
    }) => DraftSegment.fromRow(
      row(
        start: 0,
        end: 5000,
        category: category,
        source: source,
        actionType: actionType,
      ),
    );

    test('a skipped segment has no note', () {
      expect(
        segmentPlaybackNote(seg(), playlist: playlist, track: track),
        null,
      );
      expect(segmentIsSkipped(seg(), playlist: playlist, track: track), true);
    });

    test('Ignore and Show in this playlist', () async {
      final custom = await insertTestPlaylist(
        db,
        url: 'custom',
        sponsorBlockCategoryActions:
            '{"sponsor":"disabled","selfpromo":"showInSeekbar"}',
      );
      expect(
        segmentPlaybackNote(seg(), playlist: custom, track: track),
        'Not skipped: “Sponsor” is set to Ignore in this playlist',
      );
      expect(segmentIsSkipped(seg(), playlist: custom, track: track), false);
      expect(
        segmentPlaybackNote(
          seg(category: 'selfpromo'),
          playlist: custom,
          track: track,
        ),
        'Shown on the progress bar, not skipped',
      );
    });

    test('SponsorBlock times on the user\'s own file', () async {
      final own = await insertTestTrack(
        db,
        playlistId: playlist.id,
        videoId: 'own',
        index: 2,
        isLocalReplacement: true,
      );
      expect(
        segmentPlaybackNote(seg(), playlist: playlist, track: own),
        'Not used: SponsorBlock times are for the YouTube video, not your own '
        'file',
      );
      expect(segmentIsSkipped(seg(), playlist: playlist, track: own), false);
      // The user's own segments (and edited ones) are used.
      final local = seg(source: 'local');
      expect(segmentPlaybackNote(local, playlist: playlist, track: own), null);
      expect(segmentIsSkipped(local, playlist: playlist, track: own), true);
    });

    test('hidden segments and highlights', () {
      expect(
        segmentPlaybackNote(
          seg(source: 'hidden'),
          playlist: playlist,
          track: track,
        ),
        isNull,
        reason: 'its badge says Hidden',
      );
      expect(
        segmentIsSkipped(
          seg(source: 'hidden'),
          playlist: playlist,
          track: track,
        ),
        false,
      );
      final highlight = seg(category: 'poi_highlight', actionType: 'poi');
      expect(
        segmentIsSkipped(highlight, playlist: playlist, track: track),
        false,
      );
      expect(
        segmentPlaybackNote(highlight, playlist: playlist, track: track),
        'Not shown: “Highlight” is set to Ignore in this playlist',
      );
    });
  });
}
