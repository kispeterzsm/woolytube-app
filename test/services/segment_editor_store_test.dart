import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:woolytube/database/database.dart';
import 'package:woolytube/services/segment_draft.dart';
import 'package:woolytube/services/segment_editor_store.dart';

import '../helpers/test_database.dart';

void main() {
  late AppDatabase db;
  late Track track;

  setUp(() async {
    db = openTestDatabase();
    final playlist = await insertTestPlaylist(db);
    track = await insertTestTrack(
      db,
      playlistId: playlist.id,
      status: 'complete',
      filePath: '/music/a.m4a',
    );
  });

  tearDown(() => db.close());

  SponsorBlockSegmentsCompanion remote(
    String uuid,
    int start,
    int end, {
    String category = 'sponsor',
  }) => SponsorBlockSegmentsCompanion.insert(
    trackId: track.id,
    videoId: track.videoId,
    source: 'sponsorblock',
    uuid: Value(uuid),
    category: category,
    startMs: start,
    endMs: end,
    createdAt: DateTime(2024),
  );

  Future<(SegmentDraft, Map<String, SponsorBlockSegment>)> open() async {
    final rows = await db.getSegmentsForTrack(track.id);
    return (
      SegmentDraft.fromRows(rows, durationMs: 120000),
      {for (final r in rows) 'row-${r.id}': r},
    );
  }

  SegmentEdge edge(SegmentDraft d, String key, SegmentSide side) =>
      d.edgeByKey('$key|${side.name}')!;

  test(
    'one save deletes, updates and inserts, and returns the new rows',
    () async {
      await db.replaceRemoteSponsorBlockSegments(track.id, [
        remote('a', 10000, 20000),
        remote('b', 30000, 40000),
      ]);
      final localId = await db.insertLocalSegment(
        SponsorBlockSegmentsCompanion.insert(
          trackId: track.id,
          videoId: track.videoId,
          source: 'local',
          category: 'intro',
          startMs: 0,
          endMs: 5000,
          createdAt: DateTime(2024),
        ),
      );
      final (draft, baseline) = await open();
      final a = draft.segments.firstWhere((s) => s.loaded?.uuid == 'a');
      final b = draft.segments.firstWhere((s) => s.loaded?.uuid == 'b');
      final added = DraftSegment.create(
        category: 'outro',
        startMs: 100000,
        endMs: 110000,
      );
      final next = draft
          .moveEdge(edge(draft, a.key, SegmentSide.start), 9000)
          .hide(b.key)
          .remove('row-$localId')
          .add(added);

      final result = await saveSegmentDraft(db, track, next.segments, baseline);
      expect(result.changed, isTrue);
      final rows = await db.getSegmentsForTrack(track.id);
      expect(rows, hasLength(3));
      final byUuid = {for (final r in rows) r.uuid: r};
      expect(byUuid['a']!.source, 'override');
      expect(byUuid['a']!.startMs, 9000);
      expect(byUuid['b']!.source, 'hidden');
      final inserted = rows.singleWhere((r) => r.source == 'local');
      expect(inserted.category, 'outro');
      expect(inserted.actionType, 'skip');
      expect(result.baseline[added.key]!.id, inserted.id);
      expect(result.baseline[a.key]!.source, 'override');
      expect(result.baseline.containsKey('row-$localId'), isFalse);

      final again = await saveSegmentDraft(
        db,
        track,
        next.segments,
        result.baseline,
      );
      expect(again.changed, isFalse);
    },
  );

  test('a SponsorBlock check while editing: hide finds the row by uuid '
      'and stays hidden', () async {
    await db.replaceRemoteSponsorBlockSegments(track.id, [
      remote('a', 10000, 20000),
    ]);
    final (draft, baseline) = await open();
    final key = draft.segments.single.key;
    // A check while the editor is open gives the row a new id.
    await db.replaceRemoteSponsorBlockSegments(track.id, [
      remote('a', 10000, 20000),
      remote('c', 50000, 60000),
    ]);
    final oldId = baseline[key]!.id;
    expect(
      (await db.getSegmentsForTrack(track.id)).map((r) => r.id),
      isNot(contains(oldId)),
    );

    final result = await saveSegmentDraft(
      db,
      track,
      draft.hide(key).segments,
      baseline,
    );
    expect(result.changed, isTrue);
    var rows = await db.getSegmentsForTrack(track.id);
    expect(rows, hasLength(2), reason: 'the new segment is left alone');
    expect(rows.singleWhere((r) => r.uuid == 'a').source, 'hidden');
    expect(result.baseline[key]!.uuid, 'a');

    // The next check keeps it hidden.
    await db.replaceRemoteSponsorBlockSegments(track.id, [
      remote('a', 10000, 20000),
      remote('c', 50000, 60000),
    ]);
    rows = await db.getSegmentsForTrack(track.id);
    expect(rows.where((r) => r.uuid == 'a').single.source, 'hidden');
  });

  test(
    'a SponsorBlock check while editing is kept for segments left alone',
    () async {
      await db.replaceRemoteSponsorBlockSegments(track.id, [
        remote('a', 10000, 20000),
        remote('b', 30000, 40000),
        remote('d', 60000, 70000),
      ]);
      final (draft, baseline) = await open();
      // A check while the editor is open moves a and removes b.
      await db.replaceRemoteSponsorBlockSegments(track.id, [
        remote('a', 12000, 22000),
        remote('d', 60000, 70000),
      ]);
      final d = draft.segments.firstWhere((s) => s.loaded?.uuid == 'd');
      final next = draft
          .moveEdge(edge(draft, d.key, SegmentSide.end), 75000)
          .add(
            DraftSegment.create(
              category: 'outro',
              startMs: 100000,
              endMs: 110000,
            ),
          );

      final result = await saveSegmentDraft(db, track, next.segments, baseline);
      expect(result.changed, isTrue);
      var rows = await db.getSegmentsForTrack(track.id);
      expect(rows, hasLength(3));
      final byUuid = {for (final r in rows) r.uuid: r};
      expect(byUuid['a']!.source, 'sponsorblock');
      expect(byUuid['a']!.startMs, 12000);
      expect(byUuid['a']!.endMs, 22000);
      expect(byUuid.containsKey('b'), isFalse, reason: 'not stored again');
      expect(byUuid['d']!.source, 'override');
      expect(byUuid['d']!.endMs, 75000);
      expect(rows.where((r) => r.source == 'local').single.category, 'outro');

      // A second save still leaves the check's times alone.
      final again = await saveSegmentDraft(
        db,
        track,
        next.segments,
        result.baseline,
      );
      expect(again.changed, isFalse);
      rows = await db.getSegmentsForTrack(track.id);
      final a = rows.singleWhere((r) => r.uuid == 'a');
      expect((a.startMs, a.endMs), (12000, 22000));
    },
  );

  test('a row gone meanwhile is stored again', () async {
    await db.replaceRemoteSponsorBlockSegments(track.id, [
      remote('a', 10000, 20000),
    ]);
    final (draft, baseline) = await open();
    final key = draft.segments.single.key;
    await db.replaceRemoteSponsorBlockSegments(track.id, []);
    final moved = draft.moveEdge(edge(draft, key, SegmentSide.end), 22000);
    final result = await saveSegmentDraft(db, track, moved.segments, baseline);
    expect(result.changed, isTrue);
    final saved = (await db.getSegmentsForTrack(track.id)).single;
    expect(saved.uuid, 'a');
    expect(saved.source, 'override');
    expect(saved.endMs, 22000);
    expect(result.baseline[key]!.id, saved.id);
  });
}
