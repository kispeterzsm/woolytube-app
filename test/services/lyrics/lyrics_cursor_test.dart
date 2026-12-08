import 'package:flutter_test/flutter_test.dart';
import 'package:woolytube/database/database.dart';
import 'package:woolytube/services/chapter_playback.dart';
import 'package:woolytube/services/chapters.dart';
import 'package:woolytube/services/lyrics/lyrics_cursor.dart';

import '../../helpers/test_database.dart';

List<LyricsLine> _lines(List<int?> starts) => [
  for (var i = 0; i < starts.length; i++)
    LyricsLine(
      id: i + 1,
      docId: 1,
      lineNo: i,
      startMs: starts[i],
      lineText: 'line $i',
      searchText: 'line $i',
    ),
];

LyricsDoc _doc({String? chapterId, int offsetMs = 0}) => LyricsDoc(
  id: 1,
  trackId: 1,
  chapterId: chapterId,
  offsetMs: offsetMs,
  kind: 'lyrics',
  status: 'found',
  timeScale: 1,
  synced: true,
  pinned: false,
  shiftMs: 0,
  timingOff: false,
  checkedAt: DateTime(2026, 12, 1),
  attempts: 0,
);

void main() {
  group('LyricsTimeline.at', () {
    final timeline = LyricsTimeline(_lines([5000, 9500, 14000]));

    test('nothing before the first line', () {
      expect(timeline.at(0), isNull);
      expect(timeline.at(4999), isNull);
    });

    test('a line from its start until the next one', () {
      expect(
        timeline.at(5000),
        const LyricsCursor(first: 0, last: 0, startMs: 5000),
      );
      expect(timeline.at(9499)!.first, 0);
      expect(timeline.at(9500)!.first, 1);
      expect(timeline.at(12000)!.startMs, 9500);
    });

    test('the last line stays after it', () {
      final cursor = timeline.at(600000)!;
      expect((cursor.first, cursor.last), (2, 2));
    });

    test('lines with the same time are sung together', () {
      final tied = LyricsTimeline(_lines([5000, 9500, 9500, 9500, 14000]));
      final cursor = tied.at(10000)!;
      expect((cursor.first, cursor.last), (1, 3));
      expect(cursor.covers(0), isFalse);
      expect(cursor.covers(2), isTrue);
      expect(cursor.covers(4), isFalse);
      expect(tied.at(14000)!.first, 4);
    });

    test('ties stay in line order even when out of time order', () {
      final tied = LyricsTimeline(_lines([9500, 5000, 9500]));
      expect(tied.at(6000)!.first, 1);
      final cursor = tied.at(9500)!;
      expect((cursor.first, cursor.last), (0, 2));
    });

    test('lines without a time are skipped', () {
      final mixed = LyricsTimeline(_lines([null, 5000, null, 9500]));
      expect(mixed.at(7000)!.first, 1);
      expect(mixed.at(9600)!.first, 3);
    });

    test('a timing shift can start lines before the doc', () {
      final shifted = LyricsTimeline(_lines([-3000, -500, 2000]));
      expect(shifted.at(-4000), isNull);
      expect(shifted.at(-1000)!.first, 0);
      expect(shifted.at(0)!.first, 1);
    });

    test('no timed line, no cursor', () {
      final plain = LyricsTimeline(_lines([null, null]));
      expect(plain.isEmpty, isTrue);
      expect(plain.at(5000), isNull);
      expect(LyricsTimeline(const []).at(0), isNull);
    });
  });

  group('LyricsSpan', () {
    late AppDatabase db;
    late Track track;
    late Track other;
    const mix = ChapterData(
      downloaded: [
        MediaChapter(id: 'a', title: 'Intro', startMs: 0, endMs: 60000),
        MediaChapter(id: 'b', title: 'Song', startMs: 60000, endMs: 240000),
      ],
      durationMs: 240000,
    );

    setUp(() async {
      db = openTestDatabase();
      final playlist = await insertTestPlaylist(db);
      track = await insertTestTrack(
        db,
        playlistId: playlist.id,
        index: 1,
        chaptersJson: mix.encode(),
      );
      other = await insertTestTrack(db, playlistId: playlist.id, index: 2);
    });

    tearDown(() => db.close());

    const at6s = Duration(milliseconds: 6000);

    test('another file or nothing playing is not in the doc', () {
      final span = LyricsSpan(trackId: track.id, offsetMs: 0);
      expect(span.docMs(null, at6s), isNull);
      expect(span.docMs(PlaybackItem(other), at6s), isNull);
    });

    test('the whole file: the position is the doc time', () {
      final span = LyricsSpan(trackId: track.id, offsetMs: 0);
      expect(span.docMs(PlaybackItem(track), at6s), 6000);
      // A chapter of the file: its start is added.
      final b = mix.downloaded[1];
      expect(span.docMs(PlaybackItem(track, b), at6s), 66000);
    });

    test("a chapter's doc while its chapter plays", () {
      final span = lyricsSpanOf(track, _doc(chapterId: 'b', offsetMs: 60000));
      expect(span.endMs, 240000);
      final b = mix.downloaded[1];
      expect(span.docMs(PlaybackItem(track, b), at6s), 6000);
    });

    test("a chapter's doc is not in another chapter", () {
      final span = lyricsSpanOf(track, _doc(chapterId: 'b', offsetMs: 60000));
      final a = mix.downloaded[0];
      expect(span.docMs(PlaybackItem(track, a), at6s), isNull);
    });

    test("a chapter's doc ends with its chapter in whole-file playback", () {
      final span = lyricsSpanOf(track, _doc(chapterId: 'a'));
      expect(span.endMs, 60000);
      expect(span.docMs(PlaybackItem(track), at6s), 6000);
      expect(
        span.docMs(PlaybackItem(track), const Duration(milliseconds: 60000)),
        isNull,
      );
    });

    test('a chapter that is gone leaves the doc open', () {
      final span = lyricsSpanOf(track, _doc(chapterId: 'gone', offsetMs: 500));
      expect(span.endMs, isNull);
      expect(span.docMs(PlaybackItem(track), at6s), 5500);
      expect(span.docMs(PlaybackItem(track), Duration.zero), isNull);
    });

    test('spans with the same values are equal', () {
      expect(
        lyricsSpanOf(track, _doc(chapterId: 'b', offsetMs: 60000)),
        LyricsSpan(trackId: track.id, offsetMs: 60000, endMs: 240000),
      );
    });
  });
}
