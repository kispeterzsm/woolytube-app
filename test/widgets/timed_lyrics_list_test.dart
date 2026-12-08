import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rxdart/rxdart.dart';
import 'package:woolytube/database/database.dart';
import 'package:woolytube/providers/playback_providers.dart';
import 'package:woolytube/services/chapter_playback.dart';
import 'package:woolytube/services/lyrics/lyrics_cursor.dart';
import 'package:woolytube/services/playback_service.dart';
import 'package:woolytube/widgets/timed_lyrics_list.dart';

import '../helpers/test_database.dart';

/// Line i starts at (i + 1) * 4 s; every 7th line wraps to three rows.
final _lines = [
  for (var i = 0; i < 150; i++)
    LyricsLine(
      id: i + 1,
      docId: 1,
      lineNo: i,
      startMs: _startOf(i),
      lineText:
          i % 7 == 3
              ? 'A long line $i that wraps over a few rows of the narrow list'
              : 'Line $i',
      searchText: '',
    ),
];

int _startOf(int line) => (line + 1) * 4000;

const _listKey = ValueKey('timed-list');

void main() {
  late AppDatabase db;
  late _Player player;
  late Track track;

  setUp(() {
    db = openTestDatabase();
    player = _Player();
  });

  tearDown(() async {
    await player.close();
    await db.close();
  });

  Future<void> addTrack() async {
    final playlist = await insertTestPlaylist(db);
    track = await insertTestTrack(db, playlistId: playlist.id);
  }

  /// The player reaches line [line] the way playback does: a tick just
  /// before it, then one just after.
  Future<void> sing(WidgetTester tester, int line) async {
    player.at = Duration(milliseconds: _startOf(line) - 100);
    await tester.pump();
    player.at = Duration(milliseconds: _startOf(line) + 100);
    await tester.pumpAndSettle();
  }

  Future<void> pumpList(
    WidgetTester tester, {
    required int line,
    bool follow = true,
    double bottomInset = 0,
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    player.item = PlaybackItem(track);
    player.at = Duration(milliseconds: _startOf(line) + 100);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [playbackServiceProvider.overrideWithValue(player)],
        child: MaterialApp(
          home: Scaffold(
            body: TimedLyricsList(
              listKey: _listKey,
              lines: _lines,
              span: LyricsSpan(trackId: track.id, offsetMs: 0),
              follow: follow,
              bottomInset: bottomInset,
              lineBuilder:
                  (context, i, current) => Padding(
                    key: ValueKey('row-$i'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 6,
                    ),
                    child: Text(
                      _lines[i].lineText,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight:
                            current ? FontWeight.w600 : FontWeight.normal,
                      ),
                    ),
                  ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  double topOf(WidgetTester tester, int line) =>
      tester.getTopLeft(find.byKey(ValueKey('row-$line'))).dy;

  double offsetOf(WidgetTester tester) =>
      tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byKey(_listKey),
              matching: find.byType(Scrollable),
            ),
          )
          .position
          .pixels;

  final followButton = find.byKey(const ValueKey('lyrics-follow'));

  /// Ends the hold timer and the subscriptions.
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  }

  testWidgets('opens on the line being sung, a third of the way down', (
    tester,
  ) async {
    await addTrack();
    await pumpList(tester, line: 40);

    expect(topOf(tester, 40), closeTo(800 / 3, 2));
    expect(followButton, findsNothing);
    await unmount(tester);
  });

  testWidgets('follows as lines advance', (tester) async {
    await addTrack();
    await pumpList(tester, line: 40);

    await sing(tester, 41);
    expect(topOf(tester, 41), closeTo(800 / 3, 2));
    await sing(tester, 42);
    expect(topOf(tester, 42), closeTo(800 / 3, 2));
    await unmount(tester);
  });

  testWidgets('a manual scroll stops following; Current line brings it '
      'back', (tester) async {
    await addTrack();
    await pumpList(tester, line: 40);

    await tester.dragFrom(const Offset(200, 100), const Offset(0, 600));
    await tester.pumpAndSettle();
    final scrolled = offsetOf(tester);
    await sing(tester, 42);
    expect(offsetOf(tester), scrolled);
    expect(followButton, findsOneWidget);

    await tester.tap(followButton);
    await tester.pumpAndSettle();
    expect(topOf(tester, 42), closeTo(800 / 3, 2));
    expect(followButton, findsNothing);
    await unmount(tester);
  });

  testWidgets('following resumes a few seconds after a manual scroll', (
    tester,
  ) async {
    await addTrack();
    await pumpList(tester, line: 40);

    await tester.dragFrom(const Offset(200, 100), const Offset(0, 600));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    await sing(tester, 42);
    expect(topOf(tester, 42), closeTo(800 / 3, 2));
    expect(followButton, findsNothing);
    await unmount(tester);
  });

  testWidgets('follow: false never scrolls', (tester) async {
    await addTrack();
    await pumpList(tester, line: 40, follow: false);

    expect(offsetOf(tester), 0);
    await sing(tester, 41);
    player.at = Duration(milliseconds: _startOf(120));
    await tester.pumpAndSettle();
    expect(offsetOf(tester), 0);
    expect(followButton, findsNothing);
    await unmount(tester);
  });

  testWidgets('a seek far down jumps there', (tester) async {
    await addTrack();
    await pumpList(tester, line: 5);
    expect(find.byKey(const ValueKey('row-120')), findsNothing);

    player.at = Duration(milliseconds: _startOf(120) + 500);
    await tester.pumpAndSettle();
    expect(topOf(tester, 120), closeTo(800 / 3, 2));

    // And back up.
    player.at = Duration(milliseconds: _startOf(10) + 500);
    await tester.pumpAndSettle();
    expect(topOf(tester, 10), closeTo(800 / 3, 2));
    await unmount(tester);
  });

  testWidgets('bottomInset is left out of the visible area', (tester) async {
    await addTrack();
    await pumpList(tester, line: 40, bottomInset: 300);

    expect(topOf(tester, 40), closeTo((800 - 300) / 3, 2));

    // The button sits above the inset.
    await tester.dragFrom(const Offset(200, 100), const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(followButton, findsOneWidget);
    expect(tester.getBottomLeft(followButton).dy, 800 - 300 - 16);
    await unmount(tester);
  });
}

/// The player's position and item, as replaying streams.
class _Player implements PlaybackService {
  final _items = BehaviorSubject<PlaybackItem?>.seeded(null);
  final _positions = BehaviorSubject<Duration>.seeded(Duration.zero);

  PlaybackItem? get item => _items.value;
  set item(PlaybackItem? value) => _items.add(value);

  /// The position in the current item.
  Duration get at => _positions.value;
  set at(Duration value) => _positions.add(value);

  Future<void> close() async {
    await _items.close();
    await _positions.close();
  }

  @override
  PlaybackItem? get currentItem => item;
  @override
  Stream<PlaybackItem?> get currentItemStream => _items.stream;
  @override
  Duration get position => at;
  @override
  Stream<Duration> get positionStream => _positions.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
