import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rxdart/rxdart.dart';
import 'package:woolytube/database/database.dart';
import 'package:woolytube/pages/lyrics_page.dart';
import 'package:woolytube/providers/playback_providers.dart';
import 'package:woolytube/providers/providers.dart';
import 'package:woolytube/services/app_settings_service.dart';
import 'package:woolytube/services/chapter_playback.dart';
import 'package:woolytube/services/chapters.dart';
import 'package:woolytube/services/download_network_policy.dart';
import 'package:woolytube/services/lyrics/lyrics_models.dart';
import 'package:woolytube/services/playback_service.dart';
import 'package:woolytube/widgets/timed_lyrics_list.dart';

import '../helpers/real_fonts.dart';
import '../helpers/test_database.dart';
import 'lyrics_fakes.dart';

void main() {
  late AppDatabase db;
  late FakeLyricsService lyrics;
  late _Player player;

  setUp(() {
    db = openTestDatabase();
    lyrics = FakeLyricsService(db);
    player = _Player();
  });

  tearDown(() async {
    await player.close();
    await db.close();
  });

  const mix = ChapterData(
    downloaded: [
      MediaChapter(id: 'a', title: 'Intro', startMs: 0, endMs: 60000),
      MediaChapter(
        id: 'b',
        title: 'Hey Brother',
        startMs: 60000,
        endMs: 240000,
      ),
    ],
    durationMs: 240000,
  );

  Future<Track> addTrack({
    String? lyricsMode = 'lyrics',
    ChapterData? chapters,
  }) async {
    final playlist = await insertTestPlaylist(db, lyricsMode: lyricsMode);
    return insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 1,
      title: 'Avicii - Hey Brother',
      status: 'complete',
      filePath: '/music/hey.m4a',
      durationSeconds: 240,
      chaptersJson: chapters?.encode(),
    );
  }

  LyricsDocDraft found(
    int trackId, {
    String? chapterId,
    int offsetMs = 0,
    bool pinned = false,
    LyricsMode kind = LyricsMode.lyrics,
    bool synced = true,
    List<LyricsLineDraft> lines = const [
      LyricsLineDraft('Hey brother', startMs: 5000),
      LyricsLineDraft('There\'s an endless road to rediscover', startMs: 9500),
    ],
  }) => LyricsDocDraft(
    trackId: trackId,
    chapterId: chapterId,
    offsetMs: offsetMs,
    kind: kind,
    status: LyricsStatus.found,
    source: LyricsSource.lrclib,
    sourceRef: '42',
    matchedArtist: 'Avicii',
    matchedTitle: 'Hey Brother',
    synced: synced,
    pinned: pinned,
    checkedAt: DateTime(2026, 11, 8),
    lines: lines,
  );

  const threeLines = [
    LyricsLineDraft('Hey brother', startMs: 5000),
    LyricsLineDraft('There\'s an endless road to rediscover', startMs: 9500),
    LyricsLineDraft('Hey sister', startMs: 14000),
  ];

  Future<void> pumpPage(
    WidgetTester tester,
    Track track, {
    String? chapterId,
  }) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          lyricsServiceProvider.overrideWithValue(lyrics),
          playbackServiceProvider.overrideWithValue(player),
          downloadNetworkPolicyProvider.overrideWithValue(
            DownloadNetworkPolicy(
              AppSettingsService(),
              checkConnectivity: () async => [ConnectivityResult.wifi],
            ),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: LyricsPage(track: track, chapterId: chapterId),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The mark behind the line being sung and its colour, in the band's
  /// box; null when nothing is marked.
  (Rect, Color)? bandOf(WidgetTester tester) {
    final box = tester.renderObject<RenderBox>(
      find.byKey(const ValueKey('lyrics-band')),
    );
    final canvas = TestRecordingCanvas();
    final context = TestRecordingPaintingContext(canvas);
    box.paint(context, Offset.zero);
    context.dispose();
    for (final call in canvas.invocations) {
      final invocation = call.invocation;
      if (invocation.memberName != #drawRRect) continue;
      final paint = invocation.positionalArguments[1] as Paint;
      if (paint.color.toARGB32() & 0xFFFFFF != 0x2196F3) continue;
      final rrect = invocation.positionalArguments[0] as RRect;
      expect(rrect.tlRadius, lyricsBandRadius);
      return (rrect.outerRect, paint.color);
    }
    return null;
  }

  /// The rows of lines [lineNos], in the band's box.
  Rect rowsRect(WidgetTester tester, List<int> lineNos) {
    final origin = tester.getTopLeft(find.byKey(const ValueKey('lyrics-band')));
    return lineNos
        .map(
          (n) => tester
              .getRect(find.byKey(ValueKey('lyrics-line-$n')))
              .shift(-origin),
        )
        .reduce((a, b) => a.expandToInclude(b));
  }

  void expectBandOn(
    WidgetTester tester,
    List<int> lineNos, {
    Color color = lyricsBandColor,
  }) {
    final band = bandOf(tester);
    expect(band, isNotNull, reason: 'no line is marked');
    final rows = rowsRect(tester, lineNos);
    final width =
        tester.getSize(find.byKey(const ValueKey('lyrics-band'))).width;
    expect(
      band!.$1,
      rectMoreOrLessEquals(
        Rect.fromLTRB(
          lyricsBandInset,
          rows.top,
          width - lyricsBandInset,
          rows.bottom,
        ),
      ),
    );
    expect(band.$2.toARGB32(), color.toARGB32());
  }

  FontWeight? weightOf(WidgetTester tester, String text) =>
      tester.widget<Text>(find.text(text)).style?.fontWeight;

  /// Drift's stream queries leave a timer behind; unmount first.
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('nothing fetched yet: Fetch now fetches and shows the lines', (
    tester,
  ) async {
    final track = await addTrack();
    lyrics.fetched = (t) => found(t.id);
    await pumpPage(tester, track);

    expect(find.text('Not fetched yet'), findsOneWidget);
    expect(find.byKey(const ValueKey('lyrics-refetch')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('lyrics-fetch-now')));
    await tester.pumpAndSettle();

    expect(lyrics.calls, ['fetch ${track.id}']);
    expect(find.text('Avicii – Hey Brother'), findsOneWidget);
    expect(find.textContaining('LRCLIB'), findsOneWidget);
    expect(find.textContaining('Found automatically'), findsOneWidget);
    expect(find.text('Hey brother'), findsOneWidget);
    expect(find.text('0:05'), findsOneWidget);
    expect(find.text('Wrong song?'), findsOneWidget);
    expect(find.byKey(const ValueKey('lyrics-fetch-now')), findsNothing);
    await unmount(tester);
  });

  testWidgets('tapping a timed line plays the file from there', (tester) async {
    final track = await addTrack();
    await db.replaceLyricsDoc(found(track.id, pinned: true));
    await pumpPage(tester, track);
    expect(find.textContaining('Chosen by you'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('lyrics-line-1')));
    await tester.pumpAndSettle();
    expect(player.played, [(track.id, null, true)]);
    // A fresh start begins at the line, no seek needed.
    expect(player.startAts, [const Duration(milliseconds: 9500)]);
    expect(player.seeks, isEmpty);
    expectBandOn(tester, [1]);

    // Now this file plays: only a seek.
    await tester.tap(find.byKey(const ValueKey('lyrics-line-0')));
    await tester.pumpAndSettle();
    expect(player.played, hasLength(1));
    expect(player.seeks.last, const Duration(milliseconds: 5000));
    expectBandOn(tester, [0]);
    await unmount(tester);
  });

  testWidgets('a mix shows one chapter at a time; its lines play inside the '
      'chapter', (tester) async {
    final track = await addTrack(chapters: mix);
    await db.replaceLyricsDoc(found(track.id, chapterId: 'b', offsetMs: 60000));
    await pumpPage(tester, track, chapterId: 'b');

    expect(find.text('2. Hey Brother'), findsOneWidget);
    expect(find.text('Hey brother'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('lyrics-line-0')));
    await tester.pumpAndSettle();
    expect(player.played, [(track.id, 'b', false)]);
    // File time: the chapter starts at 1:00, the line 5 s into it.
    expect(player.startAts, [const Duration(milliseconds: 65000)]);

    await tester.tap(find.byKey(const ValueKey('lyrics-chapter-selector')));
    await tester.pumpAndSettle();
    expect(find.text('0:00 · Not fetched yet'), findsOneWidget);
    expect(find.text('1:00 · Synced lyrics'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('lyrics-unit-a')));
    await tester.pumpAndSettle();
    expect(find.text('1. Intro'), findsOneWidget);
    expect(find.text('Not fetched yet'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('lyrics-mark-none')));
    await tester.pumpAndSettle();
    expect(lyrics.calls, ['none ${track.id} a']);
    expect(find.text('No lyrics here'), findsWidgets);
    expect(find.byKey(const ValueKey('lyrics-mark-none')), findsNothing);
    await unmount(tester);
  });

  testWidgets('Refetch automatically asks the service again', (tester) async {
    final track = await addTrack();
    await db.replaceLyricsDoc(found(track.id, pinned: true));
    await pumpPage(tester, track);

    await tester.tap(find.byKey(const ValueKey('lyrics-refetch')));
    await tester.pumpAndSettle();
    expect(lyrics.calls, ['refetch ${track.id} null']);
    await unmount(tester);
  });

  testWidgets('Timing off? syncs the lines to a tap while it plays', (
    tester,
  ) async {
    final track = await addTrack();
    await db.replaceLyricsDoc(found(track.id));
    await pumpPage(tester, track);

    await tester.tap(find.byKey(const ValueKey('lyrics-timing')));
    await tester.pumpAndSettle();
    expect(find.text('Times as found'), findsOneWidget);

    // Nothing plays yet: a tap only says what to do.
    await tester.tap(find.byKey(const ValueKey('lyrics-timing-line-0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('lyrics-timing-message')), findsOneWidget);
    expect(lyrics.calls, isEmpty);

    // Play starts the file a little before the first line.
    await tester.tap(find.byKey(const ValueKey('lyrics-timing-play')));
    await tester.pumpAndSettle();
    expect(player.played, [(track.id, null, true)]);
    expect(player.startAts, [Duration.zero]);

    // "Hey brother" (at 5.0 s) is heard at 7.25 s: every line moves by
    // 2 s (the tap comes a moment after the line starts).
    player.at = const Duration(milliseconds: 7250);
    await tester.tap(find.byKey(const ValueKey('lyrics-timing-line-0')));
    await tester.pumpAndSettle();
    expect(lyrics.calls, ['shift ${track.id} null 2000']);
    expect(find.text('Moved +2.0 s'), findsOneWidget);
    // The sheet marks the line being sung by the new times.
    FontWeight? sheetWeight(int lineNo) =>
        tester
            .widget<Text>(
              find
                  .descendant(
                    of: find.byKey(ValueKey('lyrics-timing-line-$lineNo')),
                    matching: find.byType(Text),
                  )
                  .last,
            )
            .style
            ?.fontWeight;
    expect(sheetWeight(0), FontWeight.w600);
    expect(sheetWeight(1), FontWeight.normal);
    final doc = (await db.lyricsDocFor(track.id, null))!;
    expect((await db.lyricsLinesForDoc(doc.id)).map((l) => l.startMs), [
      7000,
      11500,
    ]);

    await tester.tap(find.byKey(const ValueKey('lyrics-timing-earlier')));
    await tester.pumpAndSettle();
    expect(lyrics.calls.last, 'shift ${track.id} null 1500');

    await tester.tap(find.byKey(const ValueKey('lyrics-timing-reset')));
    await tester.pumpAndSettle();
    expect(lyrics.calls.last, 'shift ${track.id} null 0');
    expect(find.text('Times as found'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('lyrics-timing-off')));
    await tester.pumpAndSettle();
    expect(lyrics.calls.last, 'untimed ${track.id} null');
    expect(find.byKey(const ValueKey('lyrics-timing-lines')), findsNothing);
    await unmount(tester);
  });

  testWidgets('the picker shows each record against the file', (tester) async {
    final track = await addTrack();
    await db.replaceLyricsDoc(found(track.id));
    lyrics.candidates = const [
      LyricsCandidate(
        id: 7,
        artist: 'Avicii',
        title: 'Hey Brother',
        album: 'True',
        durationSeconds: 255,
        synced: true,
        instrumental: false,
        plainPreview: 'Hey brother',
        localSeconds: 240,
        timingFits: false,
      ),
      LyricsCandidate(
        id: 9,
        artist: 'Avicii',
        title: 'Hey Brother',
        durationSeconds: 241,
        synced: true,
        instrumental: false,
        plainPreview: 'Hey brother',
        localSeconds: 240,
        timingFits: true,
      ),
    ];
    await pumpPage(tester, track);

    await tester.tap(find.byKey(const ValueKey('lyrics-wrong-song')));
    await tester.pumpAndSettle();
    expect(lyrics.candidateSlots, [(track.id, null)]);
    expect(find.text('4:15 · your file 4:00 · True'), findsOneWidget);
    expect(find.text('4:01 · your file 4:00'), findsOneWidget);
    expect(find.text('Timing off'), findsOneWidget);
    expect(find.text('Synced · fits'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('Wrong song? searches with the parsed title and stores the '
      'chosen record', (tester) async {
    final track = await addTrack();
    await db.replaceLyricsDoc(found(track.id));
    lyrics.candidates = const [
      LyricsCandidate(
        id: 7,
        artist: 'Avicii',
        title: 'Hey Brother',
        album: 'True',
        durationSeconds: 255,
        synced: true,
        instrumental: false,
        plainPreview: 'Hey brother\nThere\'s an endless road',
      ),
      LyricsCandidate(
        id: 8,
        artist: 'Avicii',
        title: 'Hey Brother (Instrumental)',
        synced: false,
        instrumental: true,
        plainPreview: '',
      ),
    ];
    await pumpPage(tester, track);

    await tester.tap(find.byKey(const ValueKey('lyrics-wrong-song')));
    await tester.pumpAndSettle();
    expect(lyrics.queries, ['Avicii Hey Brother']);
    expect(find.text('Avicii – Hey Brother'), findsWidgets);
    expect(find.text('Synced'), findsOneWidget);
    expect(find.text('Instrumental'), findsOneWidget);
    expect(find.text('4:15 · True'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('lyrics-candidate-7-preview')));
    await tester.pumpAndSettle();
    expect(find.textContaining('endless road'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('lyrics-candidate-7-choose')));
    await tester.pumpAndSettle();
    expect(lyrics.calls, ['pick ${track.id} null lrclib 7']);
    expect(find.byKey(const ValueKey('lyrics-picker-query')), findsNothing);
    expect(find.text('Lyrics saved'), findsOneWidget);
    expect(find.text('Picked line'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('a failed pick keeps the picker open and says why', (
    tester,
  ) async {
    final track = await addTrack();
    lyrics.candidates = const [
      LyricsCandidate(
        id: 7,
        artist: 'Avicii',
        title: 'Hey Brother',
        synced: true,
        instrumental: false,
        plainPreview: 'Hey brother',
      ),
    ];
    lyrics.applyError = StateError('LRCLIB is not answering.');
    await pumpPage(tester, track);

    await tester.tap(find.byKey(const ValueKey('lyrics-wrong-song')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('lyrics-candidate-7')));
    await tester.pumpAndSettle();
    expect(
      find.text('Could not use it: LRCLIB is not answering.'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('lyrics-picker-query')), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('a lyric video link is used for its captions', (tester) async {
    final track = await addTrack();
    await pumpPage(tester, track);

    await tester.tap(find.byKey(const ValueKey('lyrics-wrong-song')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('lyrics-picker-tab-youtube')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('lyrics-picker-link')),
      'https://www.youtube.com/playlist?list=PL123',
    );
    await tester.tap(find.byKey(const ValueKey('lyrics-picker-link-use')));
    await tester.pumpAndSettle();
    expect(
      find.text('Paste a link to one YouTube video, not a playlist'),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const ValueKey('lyrics-picker-link')),
      'https://youtu.be/6Cp6mKbRTQY?si=abc',
    );
    await tester.tap(find.byKey(const ValueKey('lyrics-picker-link-use')));
    await tester.pumpAndSettle();
    expect(lyrics.calls, ['pick ${track.id} null yt_subs 6Cp6mKbRTQY']);
    await unmount(tester);
  });

  testWidgets('transcript mode offers only captions from YouTube', (
    tester,
  ) async {
    final track = await addTrack(lyricsMode: 'transcript', chapters: mix);
    await db.replaceLyricsDoc(found(track.id, kind: LyricsMode.transcript));
    await pumpPage(tester, track, chapterId: 'b');

    expect(find.text('Transcript'), findsWidgets);
    // A transcript covers the whole file, so there is nothing to choose.
    expect(find.byKey(const ValueKey('lyrics-chapter-selector')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('lyrics-wrong-song')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('lyrics-picker-tabs')), findsNothing);
    expect(find.byKey(const ValueKey('lyrics-picker-query')), findsNothing);
    expect(find.byKey(const ValueKey('lyrics-picker-link')), findsOneWidget);
    expect(lyrics.queries, isEmpty);

    await unmount(tester);
  });

  testWidgets('a whole-file transcript line plays in the chapter it falls in', (
    tester,
  ) async {
    final track = await addTrack(lyricsMode: 'transcript', chapters: mix);
    await db.replaceLyricsDoc(
      LyricsDocDraft(
        trackId: track.id,
        kind: LyricsMode.transcript,
        status: LyricsStatus.found,
        source: LyricsSource.ytAuto,
        sourceRef: 'en-orig',
        synced: true,
        lang: 'en',
        checkedAt: DateTime(2026, 11, 8),
        lines: const [LyricsLineDraft('So today we talk', startMs: 65000)],
      ),
    );
    await pumpPage(tester, track);
    expect(
      find.textContaining('YouTube automatic captions · en'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('lyrics-line-0')));
    await tester.pumpAndSettle();
    expect(player.played, [(track.id, 'b', false)]);
    expect(player.startAts, [const Duration(milliseconds: 65000)]);
    await unmount(tester);
  });

  testWidgets('a track that cannot be fetched says why and offers no '
      'fetch', (tester) async {
    final playlist = await insertTestPlaylist(db, lyricsMode: 'lyrics');
    final track = await insertTestTrack(
      db,
      playlistId: playlist.id,
      title: 'Not downloaded',
    );
    await pumpPage(tester, track);

    expect(find.byKey(const ValueKey('lyrics-blocked-notice')), findsOneWidget);
    expect(find.text('Download the track first.'), findsOneWidget);
    expect(find.byKey(const ValueKey('lyrics-fetch-now')), findsNothing);
    await unmount(tester);
  });

  testWidgets('with lyrics off the page says where to turn them on', (
    tester,
  ) async {
    final track = await addTrack(lyricsMode: null);
    await pumpPage(tester, track);

    expect(find.byKey(const ValueKey('lyrics-off-notice')), findsOneWidget);
    expect(find.byKey(const ValueKey('lyrics-fetch-now')), findsNothing);
    expect(find.byKey(const ValueKey('lyrics-wrong-song')), findsNothing);
    await unmount(tester);
  });

  testWidgets('the line being sung is marked, and the mark glides to the '
      'next line', (tester) async {
    final track = await addTrack();
    await db.replaceLyricsDoc(found(track.id, lines: threeLines));
    player.item = PlaybackItem(track);
    player.at = const Duration(milliseconds: 6000);
    await pumpPage(tester, track);

    expectBandOn(tester, [0]);
    expect(weightOf(tester, 'Hey brother'), FontWeight.w600);
    final road = 'There\'s an endless road to rediscover';
    expect(weightOf(tester, road), FontWeight.normal);

    // Playback ticks past the next line's start.
    player.at = const Duration(milliseconds: 9400);
    await tester.pump();
    player.at = const Duration(milliseconds: 9600);
    await tester.pump();
    // The glide starts at the next frame.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final top = bandOf(tester)!.$1.top;
    expect(top, greaterThan(rowsRect(tester, [0]).top));
    expect(top, lessThan(rowsRect(tester, [1]).top));

    await tester.pumpAndSettle();
    expectBandOn(tester, [1]);
    expect(weightOf(tester, 'Hey brother'), FontWeight.normal);
    expect(weightOf(tester, road), FontWeight.w600);

    // Paused: no ticks, the mark stays.
    await tester.pump(const Duration(seconds: 5));
    expectBandOn(tester, [1]);
    await unmount(tester);
  });

  testWidgets('a seek moves the mark at once', (tester) async {
    final track = await addTrack();
    await db.replaceLyricsDoc(found(track.id, lines: threeLines));
    player.item = PlaybackItem(track);
    player.at = const Duration(milliseconds: 6000);
    await pumpPage(tester, track);
    expectBandOn(tester, [0]);

    player.at = const Duration(milliseconds: 14500);
    await tester.pump();
    expectBandOn(tester, [2]);
    await unmount(tester);
  });

  testWidgets('lines with the same time are marked together', (tester) async {
    final track = await addTrack();
    await db.replaceLyricsDoc(
      found(
        track.id,
        lines: const [
          LyricsLineDraft('Hey brother', startMs: 5000),
          LyricsLineDraft('Oh', startMs: 9500),
          LyricsLineDraft('Hey sister', startMs: 9500),
          LyricsLineDraft('Know the water\'s sweet', startMs: 14000),
        ],
      ),
    );
    player.item = PlaybackItem(track);
    player.at = const Duration(milliseconds: 10000);
    await pumpPage(tester, track);

    expectBandOn(tester, [1, 2]);
    expect(weightOf(tester, 'Oh'), FontWeight.w600);
    expect(weightOf(tester, 'Hey sister'), FontWeight.w600);
    expect(weightOf(tester, 'Hey brother'), FontWeight.normal);
    await unmount(tester);
  });

  testWidgets('a long gap dims the mark', (tester) async {
    final track = await addTrack();
    await db.replaceLyricsDoc(
      found(
        track.id,
        lines: const [
          LyricsLineDraft('Hey brother', startMs: 5000),
          LyricsLineDraft('Oh', startMs: 9500),
          LyricsLineDraft('Hey sister', startMs: 30000),
        ],
      ),
    );
    player.item = PlaybackItem(track);
    player.at = const Duration(milliseconds: 9500 + 5000);
    await pumpPage(tester, track);
    expectBandOn(tester, [1]);

    player.at = const Duration(milliseconds: 9500 + 11000);
    await tester.pumpAndSettle();
    expectBandOn(tester, [1], color: lyricsBandRestingColor);

    player.at = const Duration(milliseconds: 30000);
    await tester.pumpAndSettle();
    expectBandOn(tester, [2]);
    await unmount(tester);
  });

  testWidgets('nothing is marked while another track plays, before the '
      'first line, or for untimed lyrics', (tester) async {
    final track = await addTrack();
    final other = await insertTestTrack(
      db,
      playlistId: track.playlistId,
      index: 2,
      title: 'Other',
    );
    await db.replaceLyricsDoc(found(track.id, lines: threeLines));
    player.item = PlaybackItem(other);
    player.at = const Duration(milliseconds: 6000);
    await pumpPage(tester, track);
    expect(bandOf(tester), isNull);
    expect(weightOf(tester, 'Hey brother'), FontWeight.normal);
    expect(find.byKey(const ValueKey('lyrics-follow')), findsNothing);

    player.item = PlaybackItem(track);
    player.at = const Duration(milliseconds: 1000);
    await tester.pumpAndSettle();
    expect(bandOf(tester), isNull);

    player.at = const Duration(milliseconds: 6000);
    await tester.pumpAndSettle();
    expectBandOn(tester, [0]);

    // "Use without timing" keeps the times but drops the mark.
    await db.replaceLyricsDoc(
      found(track.id, lines: threeLines, synced: false),
    );
    await tester.pumpAndSettle();
    expect(find.text('Hey sister'), findsOneWidget);
    expect(bandOf(tester), isNull);
    expect(weightOf(tester, 'Hey brother'), FontWeight.normal);
    await unmount(tester);
  });

  testWidgets("a chapter's lyrics are marked only while that chapter plays", (
    tester,
  ) async {
    final track = await addTrack(chapters: mix);
    await db.replaceLyricsDoc(
      found(track.id, chapterId: 'b', offsetMs: 60000, lines: threeLines),
    );
    player.item = PlaybackItem(track, mix.downloaded[1]);
    player.at = const Duration(milliseconds: 6000);
    await pumpPage(tester, track, chapterId: 'b');
    expectBandOn(tester, [0]);

    // The whole file plays, still in the intro.
    player.item = PlaybackItem(track);
    player.at = const Duration(milliseconds: 30000);
    await tester.pumpAndSettle();
    expect(find.text('2. Hey Brother'), findsOneWidget);
    expect(bandOf(tester), isNull);

    // On into the chapter.
    player.at = const Duration(milliseconds: 60000 + 10000);
    await tester.pumpAndSettle();
    expectBandOn(tester, [1]);
    await unmount(tester);
  });

  testWidgets('the page moves to the chapter that starts playing, unless '
      'another was picked by hand', (tester) async {
    const three = ChapterData(
      downloaded: [
        MediaChapter(id: 'a', title: 'Intro', startMs: 0, endMs: 60000),
        MediaChapter(
          id: 'b',
          title: 'Hey Brother',
          startMs: 60000,
          endMs: 120000,
        ),
        MediaChapter(
          id: 'c',
          title: 'Wake Me Up',
          startMs: 120000,
          endMs: 240000,
        ),
      ],
      durationMs: 240000,
    );
    final track = await addTrack(chapters: three);
    for (final chapter in three.downloaded) {
      await db.replaceLyricsDoc(
        found(
          track.id,
          chapterId: chapter.id,
          offsetMs: chapter.startMs,
          lines: [LyricsLineDraft('${chapter.title} line', startMs: 1000)],
        ),
      );
    }
    await pumpPage(tester, track, chapterId: 'b');
    expect(find.text('2. Hey Brother'), findsOneWidget);

    player.item = PlaybackItem(track, three.downloaded[1]);
    await tester.pumpAndSettle();
    expect(find.text('2. Hey Brother'), findsOneWidget);
    player.item = PlaybackItem(track, three.downloaded[2]);
    await tester.pumpAndSettle();
    expect(find.text('3. Wake Me Up'), findsOneWidget);
    expect(find.text('Wake Me Up line'), findsOneWidget);

    // Picked by hand: the page stays there.
    await tester.tap(find.byKey(const ValueKey('lyrics-chapter-selector')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('lyrics-unit-a')));
    await tester.pumpAndSettle();
    expect(find.text('1. Intro'), findsOneWidget);
    player.item = PlaybackItem(track, three.downloaded[1]);
    await tester.pumpAndSettle();
    expect(find.text('1. Intro'), findsOneWidget);

    // Once the picked chapter plays, the page follows again.
    player.item = PlaybackItem(track, three.downloaded[0]);
    await tester.pumpAndSettle();
    player.item = PlaybackItem(track, three.downloaded[1]);
    await tester.pumpAndSettle();
    expect(find.text('2. Hey Brother'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('a page opened on another chapter than the one playing '
      'stays there', (tester) async {
    final track = await addTrack(chapters: mix);
    await db.replaceLyricsDoc(found(track.id, chapterId: 'b', offsetMs: 60000));
    player.item = PlaybackItem(track, mix.downloaded[0]);
    await pumpPage(tester, track, chapterId: 'b');
    expect(find.text('2. Hey Brother'), findsOneWidget);

    player.item = PlaybackItem(track);
    await tester.pumpAndSettle();
    player.item = PlaybackItem(track, mix.downloaded[0]);
    await tester.pumpAndSettle();
    expect(find.text('2. Hey Brother'), findsOneWidget);
    await unmount(tester);
  });

  test('menu labels follow the playlist mode', () {
    expect(lyricsMenuTitle(null), 'Lyrics…');
    expect(lyricsMenuTitle('transcript'), 'Transcript…');
    expect(lyricsMenuSubtitle(null), contains('playlist settings'));
    expect(lyricsTimestamp(65000), '1:05');
    expect(lyricsTimestamp(3725000), '1:02:05');
  });

  // Last in the file: Roboto stays loaded for the rest of the run.
  group('with the phone font on a 411 dp screen', () {
    setUpAll(loadRoboto);

    testWidgets('the length and album of a candidate are not cut', (
      tester,
    ) async {
      final track = await addTrack();
      await db.replaceLyricsDoc(found(track.id));
      lyrics.candidates = const [
        LyricsCandidate(
          id: 7,
          artist: 'Avicii',
          title: 'Hey Brother',
          album: 'Stories (Deluxe Edition, Remastered)',
          durationSeconds: 255,
          synced: true,
          instrumental: false,
          plainPreview: 'Hey brother',
          localSeconds: 240,
          timingFits: true,
        ),
      ];
      await pumpPage(tester, track);
      usePhoneScreen(tester);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('lyrics-wrong-song')));
      await tester.pumpAndSettle();
      expect(
        find.text(
          '4:15 · your file 4:00 · Stories (Deluxe Edition, Remastered)',
        ),
        findsOneWidget,
      );
      expectNotCut(
        tester,
        find.byKey(const ValueKey('lyrics-candidate-7-details')),
      );
      await unmount(tester);
    });
  });
}

/// Records plays and seeks. playTrack is answered in [noSuchMethod] so a
/// new optional parameter does not break this fake.
class _Player implements PlaybackService {
  final _items = BehaviorSubject<PlaybackItem?>.seeded(null);
  final _positions = BehaviorSubject<Duration>.seeded(Duration.zero);

  PlaybackItem? get item => _items.value;
  set item(PlaybackItem? value) => _items.add(value);

  Future<void> close() async {
    await _items.close();
    await _positions.close();
  }

  bool playing = false;
  final played = <(int, String?, bool)>[];
  final seeks = <Duration>[];
  final startAts = <Duration?>[];

  @override
  PlaybackItem? get currentItem => item;
  @override
  Stream<PlaybackItem?> get currentItemStream => _items.stream;
  @override
  bool get isPlaying => playing;

  @override
  Future<void> seekTo(Duration position) async {
    seeks.add(position);
    at = position;
  }

  /// What the player reports as its position in the current item.
  Duration get at => _positions.value;
  set at(Duration value) => _positions.add(value);

  @override
  Duration get position => at;

  @override
  Stream<Duration> get positionStream => _positions.stream;

  @override
  Stream<bool> get isPlayingStream => Stream.value(playing);

  @override
  Future<void> pause() async => playing = false;

  @override
  Future<void> resume() async => playing = true;

  @override
  Future<bool> playChapterOfCurrentFile(int trackId, String chapterId) async {
    final current = item;
    if (current == null) return false;
    final chapter =
        ChapterData.decode(
          current.track.chaptersJson,
        ).active.where((c) => c.id == chapterId).firstOrNull;
    if (chapter == null) return false;
    item = PlaybackItem(current.track, chapter);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #playTrack) {
      final track = invocation.positionalArguments.first as Track;
      final chapterId = invocation.namedArguments[#chapterId] as String?;
      final whole = invocation.namedArguments[#whole] as bool? ?? false;
      played.add((track.id, chapterId, whole));
      final startAt = invocation.namedArguments[#startAt] as Duration?;
      startAts.add(startAt);
      final chapter =
          chapterId == null
              ? null
              : ChapterData.decode(
                track.chaptersJson,
              ).active.firstWhere((c) => c.id == chapterId);
      at = Duration(
        milliseconds: (startAt?.inMilliseconds ?? 0) - (chapter?.startMs ?? 0),
      );
      item = PlaybackItem(track, chapter);
      playing = true;
      return Future<void>.value();
    }
    return super.noSuchMethod(invocation);
  }
}
