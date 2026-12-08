import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:woolytube/database/database.dart';
import 'package:woolytube/pages/skip_segment_editor_page.dart';
import 'package:woolytube/providers/chapter_editor_providers.dart';
import 'package:woolytube/services/chapters.dart';
import 'package:woolytube/services/segment_draft.dart';
import 'package:woolytube/services/segment_editor_store.dart';
import 'package:woolytube/services/waveform_service.dart';
import 'package:woolytube/widgets/segment_mark_button.dart';

import '../helpers/test_database.dart';
import 'chapter_editor_fakes.dart';

SponsorBlockSegment _row(
  int id, {
  String source = 'sponsorblock',
  String category = 'sponsor',
  String actionType = 'skip',
  required int start,
  required int end,
}) => SponsorBlockSegment(
  id: id,
  trackId: 1,
  videoId: 'video-1',
  source: source,
  uuid: source == 'local' ? null : 'uuid-$id',
  category: category,
  actionType: actionType,
  startMs: start,
  endMs: end,
  createdAt: DateTime(2024),
);

/// A SponsorBlock sponsor, an overlapping one of the user's own, and a
/// highlight.
final _rows = [
  _row(1, start: 30000, end: 40000),
  _row(2, source: 'local', category: 'intro', start: 35000, end: 50000),
  _row(
    3,
    category: 'poi_highlight',
    actionType: 'poi',
    start: 90000,
    end: 90001,
  ),
];

void main() {
  late Directory dir;
  late Track track;
  late Playlist playlist;
  late Playlist ignoring;
  late Playlist off;
  late FakePreviewFactory previews;
  late WaveformService waveforms;
  var saves = <List<DraftSegment>>[];
  bool? popped;
  var nextId = 100;

  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('woolytube-segments-');
    final media = File('${dir.path}/song.mp3')..writeAsBytesSync([1, 2, 3]);
    final db = openTestDatabase();
    playlist = await insertTestPlaylist(db);
    ignoring = await insertTestPlaylist(
      db,
      url: 'ignoring',
      sponsorBlockCategoryActions: '{"sponsor":"disabled"}',
    );
    off = await insertTestPlaylist(db, url: 'off', sponsorBlockEnabled: false);
    track = await insertTestTrack(
      db,
      playlistId: playlist.id,
      title: 'Song',
      status: 'complete',
      filePath: media.path,
      durationSeconds: 180,
    );
    await db.close();
  });

  tearDownAll(() => dir.deleteSync(recursive: true));

  setUp(() {
    SkipSegmentEditorPage.resetSessionChoices();
    previews = FakePreviewFactory();
    waveforms = fakeWaveforms();
    saves = [];
    popped = null;
  });

  /// Stores like the real save would: the new baseline has the segments
  /// as saved, new ones with new ids.
  Future<SegmentSaveResult> fakeSave(
    List<DraftSegment> segments,
    Map<String, SponsorBlockSegment> baseline,
  ) async {
    saves.add(segments);
    final changed = !segmentChanges(segments, baseline, track).isEmpty;
    return (
      changed: changed,
      baseline: {
        for (final s in segments)
          s.key:
              baseline[s.key]?.copyWith(
                source: s.storedSource,
                category: s.category,
                startMs: s.startMs,
                endMs: s.endMs,
              ) ??
              _row(
                nextId++,
                source: s.storedSource,
                category: s.category,
                start: s.startMs,
                end: s.endMs,
              ),
      },
    );
  }

  Future<void> pumpEditor(
    WidgetTester tester, {
    List<SponsorBlockSegment>? initial,
    int? durationMs = 180000,
    Playlist? inPlaylist,
    int? focusSegmentId,
    int? playingAtMs,
    Size size = const Size(400, 1800),
    Future<SegmentSaveResult> Function(
      List<DraftSegment>,
      Map<String, SponsorBlockSegment>,
    )?
    onSave,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chapterPreviewPlayerFactoryProvider.overrideWithValue(previews.call),
          waveformServiceProvider.overrideWithValue(waveforms),
        ],
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: Builder(
            builder:
                (context) => TextButton(
                  onPressed: () async {
                    popped = await Navigator.of(context).push<bool>(
                      MaterialPageRoute(
                        builder:
                            (_) => SkipSegmentEditorPage(
                              track: track,
                              initial: initial ?? _rows,
                              durationMs: durationMs,
                              playlist: inPlaylist ?? playlist,
                              focusSegmentId: focusSegmentId,
                              playingAtMs: playingAtMs,
                              onSave: onSave ?? fakeSave,
                            ),
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  String timeShown(WidgetTester tester) =>
      tester
          .widget<Text>(
            find
                .descendant(
                  of: find.byKey(const ValueKey('segments-time')),
                  matching: find.byType(Text),
                )
                .first,
          )
          .data!;

  String focusTitle(WidgetTester tester) =>
      tester
          .widget<Text>(find.byKey(const ValueKey('segments-focus-title')))
          .data!;

  String topPlayhead(WidgetTester tester) => tester
      .widget<Text>(find.byKey(const ValueKey('editor-top-playhead')))
      .textSpan!
      .toPlainText(includePlaceholders: false);

  bool saveEnabled(WidgetTester tester) =>
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('segments-save')))
          .onPressed !=
      null;

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pump();
  }

  Future<void> finishPreview(WidgetTester tester) async {
    previews.last.finish();
    await tester.pumpAndSettle();
  }

  /// Picks [value] in the menu behind [menuKey].
  Future<void> menu(WidgetTester tester, String menuKey, String value) async {
    await tapKey(tester, menuKey);
    await tester.pumpAndSettle();
    await tester.tap(find.text(value).last);
    await tester.pumpAndSettle();
  }

  Finder inFocus(String text) => find.descendant(
    of: find.byKey(const ValueKey('segments-focus')),
    matching: find.text(text),
  );

  group('opens on', () {
    testWidgets('the first segment\'s start', (tester) async {
      await pumpEditor(tester);
      expect(focusTitle(tester), 'Segment 1 of 3 · Start');
      expect(timeShown(tester), '0:30.000');
      expect(inFocus('Sponsor'), findsWidgets);
      expect(inFocus('SponsorBlock'), findsOneWidget);
      // Boundaries step in time order, across overlapping segments.
      await tapKey(tester, 'segments-next-edge');
      expect(focusTitle(tester), 'Segment 2 of 3 · Start');
      expect(timeShown(tester), '0:35.000');
      await tapKey(tester, 'segments-next-edge');
      expect(focusTitle(tester), 'Segment 1 of 3 · End');
      expect(timeShown(tester), '0:40.000');
    });

    testWidgets('the segment the player is in, at its exact spot', (
      tester,
    ) async {
      await pumpEditor(tester, playingAtMs: 45321);
      expect(focusTitle(tester), 'Segment 2 of 3 · Start');
      expect(timeShown(tester), '0:35.000');
      expect(topPlayhead(tester), '0:45.321');
      expect(previews.last.seeks, [45321]);
    });

    testWidgets('the next segment when the player is between them', (
      tester,
    ) async {
      await pumpEditor(tester, playingAtMs: 60000);
      expect(focusTitle(tester), 'Segment 3 of 3 · Highlight');
    });

    testWidgets('the segment it was opened for', (tester) async {
      await pumpEditor(tester, focusSegmentId: 2);
      expect(focusTitle(tester), 'Segment 2 of 3 · Start');
      expect(inFocus('Yours'), findsOneWidget);
    });
  });

  testWidgets('nudge, Save keeps the editor open, back then leaves', (
    tester,
  ) async {
    await pumpEditor(tester);
    expect(saveEnabled(tester), isFalse);
    await tapKey(tester, 'segments-nudge-100');
    expect(timeShown(tester), '0:30.100');
    expect(find.text('+0.100 s from where it was'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 200));
    // Replay after change plays across the new spot.
    expect(previews.last.ranges.last.startMs, 26100);
    await finishPreview(tester);
    expect(saveEnabled(tester), isTrue);
    expect(inFocus('SponsorBlock, edited'), findsOneWidget);

    await tapKey(tester, 'segments-save');
    await tester.pumpAndSettle();
    expect(saves, hasLength(1));
    final saved = saves.single.firstWhere((s) => s.key == 'row-1');
    expect(saved.startMs, 30100);
    expect(saved.storedSource, 'override');
    expect(find.byType(SkipSegmentEditorPage), findsOneWidget);
    expect(find.text('Skip segments saved.'), findsOneWidget);
    expect(saveEnabled(tester), isFalse);
    expect(find.text('Where it was'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Discard changes?'), findsNothing);
    expect(find.byType(SkipSegmentEditorPage), findsNothing);
    expect(popped, isTrue);
  });

  testWidgets('dragging the waveform moves the boundary; the Start/End '
      'toggle edits the end', (tester) async {
    await pumpEditor(tester);
    final lens = find.byKey(const ValueKey('editor-waveform'));
    final width = tester.getSize(lens).width;
    await tester.drag(lens, const Offset(-100, 0));
    await tester.pump();
    final expected = 30000 + (100 * 8000 / width).round();
    final shown = parseChapterTimestamp(timeShown(tester))!;
    expect((shown - expected).abs(), lessThanOrEqualTo(2));
    await tester.pump(const Duration(milliseconds: 200));
    await finishPreview(tester);

    await tester.tap(find.textContaining('End 0:40.000'));
    await tester.pumpAndSettle();
    expect(focusTitle(tester), 'Segment 1 of 3 · End');
    await tapKey(tester, 'segments-nudge-1000');
    expect(timeShown(tester), '0:41.000');
    await tester.pump(const Duration(milliseconds: 200));
    await finishPreview(tester);
    expect(find.textContaining('End 0:41.000'), findsOneWidget);
    // An overlapping segment never stops a boundary.
    await tapKey(tester, 'segments-time');
    await tester.pumpAndSettle();
    expect(find.text('End time'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('editor-time-field')),
      '0:55',
    );
    await tester.tap(find.text('Move'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(timeShown(tester), '0:55.000');
    await finishPreview(tester);
  });

  testWidgets('Start skip, End skip and a category make a segment; Undo, '
      'Discard and too short', (tester) async {
    await pumpEditor(tester, initial: const []);
    expect(find.text('No skip segments yet'), findsOneWidget);
    final preview = previews.last;

    Future<void> playTo(int ms) async {
      if (!preview.isPlaying) await tapKey(tester, 'segments-play-pause');
      preview.position = ms;
      await tester.pump();
    }

    Future<void> pauseAt(int ms) async {
      await tapKey(tester, 'segments-play-pause');
      preview.position = ms;
      await tester.pumpAndSettle();
    }

    await playTo(10000);
    await tapKey(tester, 'segments-mark');
    expect(find.text('End skip'), findsOneWidget);
    expect(find.text('from 0:10.000'), findsOneWidget);
    await pauseAt(15000);
    await tapKey(tester, 'segments-mark');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('segment-category-sponsor')));
    await tester.pumpAndSettle();
    expect(find.text('Segments (1)'), findsOneWidget);
    expect(focusTitle(tester), 'Segment 1 of 1 · Start');
    expect(timeShown(tester), '0:10.000');
    expect(find.text('Added Sponsor, 0:10 – 0:15.'), findsOneWidget);
    expect(find.text('Start skip'), findsOneWidget);
    expect(find.text('New segment'), findsOneWidget);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('No skip segments yet'), findsOneWidget);

    // Discard forgets the start.
    await playTo(20000);
    await tapKey(tester, 'segments-mark');
    await pauseAt(25000);
    await tapKey(tester, 'segments-mark');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('discard-segment')));
    await tester.pumpAndSettle();
    expect(find.text('No skip segments yet'), findsOneWidget);
    expect(find.text('Start skip'), findsOneWidget);

    // Too short.
    await playTo(30000);
    await tapKey(tester, 'segments-mark');
    await pauseAt(30500);
    await tapKey(tester, 'segments-mark');
    await tester.pumpAndSettle();
    expect(
      find.text('Too short: a skip segment is at least 1 second long.'),
      findsOneWidget,
    );
    expect(find.text('Start skip'), findsOneWidget);

    // Cancel while marking.
    await playTo(40000);
    await tapKey(tester, 'segments-mark');
    await tapKey(tester, 'segments-mark-cancel');
    expect(find.text('Start skip'), findsOneWidget);
    await pauseAt(41000);
  });

  testWidgets('delete one of your own with Undo; hide and restore a '
      'SponsorBlock one', (tester) async {
    await pumpEditor(tester);
    await menu(tester, 'segments-row-menu-row-2', 'Delete this segment');
    expect(find.text('Deleted Intro.'), findsOneWidget);
    expect(find.byKey(const ValueKey('segments-row-row-2')), findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('segments-row-row-2')), findsOneWidget);

    await menu(tester, 'segments-row-menu-row-1', 'Hide this segment');
    expect(find.text('Hidden: it is no longer skipped.'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('segments-row-row-1')),
        matching: find.text('Hidden'),
      ),
      findsOneWidget,
    );
    await menu(tester, 'segments-row-menu-row-1', 'Restore this segment');
    expect(find.text('Restored.'), findsOneWidget);
    expect(saveEnabled(tester), isFalse, reason: 'back as it was');
    await menu(tester, 'segments-row-menu-row-1', 'Hide this segment');
    await tapKey(tester, 'segments-save');
    await tester.pumpAndSettle();
    expect(
      saves.single.firstWhere((s) => s.key == 'row-1').storedSource,
      'hidden',
    );
  });

  testWidgets('change the category through the menu and the picker', (
    tester,
  ) async {
    await pumpEditor(tester);
    await menu(tester, 'segments-edge-menu', 'Change category…');
    // The current one is checked; there is no Discard.
    expect(
      find.descendant(
        of: find.byType(SegmentCategoryPicker),
        matching: find.byIcon(Icons.check),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('discard-segment')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('segment-category-outro')));
    await tester.pumpAndSettle();
    expect(inFocus('Outro and credits'), findsWidgets);
    expect(saveEnabled(tester), isTrue);
  });

  testWidgets('Hear it skipped jumps over the segment and what it overlaps', (
    tester,
  ) async {
    await pumpEditor(tester);
    await tapKey(tester, 'segments-hear-skipped');
    final preview = previews.last;
    // The sponsor at 0:30–0:40 overlaps the intro up to 0:50.
    expect(preview.ranges.last, (startMs: 26000, endMs: 54000, loop: false));
    expect(preview.jumps.last, (30000, 50000));
    expect(preview.rests.last, 30000);
    // A tap while it plays stops it.
    await tapKey(tester, 'segments-hear-skipped');
    expect(preview.isPlaying, isFalse);
    await tester.pumpAndSettle();

    // A segment at the very start plays on from its end.
    await tester.pumpWidget(const SizedBox());
    await pumpEditor(tester, initial: [_row(5, start: 0, end: 8000)]);
    await tapKey(tester, 'segments-hear-skipped');
    expect(previews.last.ranges.last.startMs, 8000);
    expect(previews.last.jumps.last, (null, null));
    await finishPreview(tester);
  });

  testWidgets('Hear it skipped is only for segments playback skips', (
    tester,
  ) async {
    OutlinedButton hearSkipped() => tester.widget<OutlinedButton>(
      find.byKey(const ValueKey('segments-hear-skipped')),
    );

    await pumpEditor(tester, inPlaylist: ignoring);
    expect(hearSkipped().onPressed, isNull);
    expect(find.text('Playback does not skip this segment'), findsOneWidget);
    // The row's button plays through it instead of jumping over it.
    await tapKey(tester, 'segments-row-play-row-1');
    expect(previews.last.ranges.last, (
      startMs: 30000,
      endMs: 38000,
      loop: false,
    ));
    expect(previews.last.jumps.last, (null, null));
    await finishPreview(tester);

    // A hidden segment is not skipped either; a replay after a change
    // plays across the boundary instead.
    await tester.pumpWidget(const SizedBox());
    await pumpEditor(tester);
    await tapKey(tester, 'segments-hear-skipped');
    await finishPreview(tester);
    await menu(tester, 'segments-row-menu-row-1', 'Hide this segment');
    expect(hearSkipped().onPressed, isNull);
    await tapKey(tester, 'segments-nudge-1000');
    await tester.pump(const Duration(milliseconds: 200));
    expect(previews.last.ranges.last, (
      startMs: 27000,
      endMs: 35000,
      loop: false,
    ));
    expect(previews.last.jumps.last, (null, null));
    await finishPreview(tester);
  });

  testWidgets('Start skip needs a spot the user chose', (tester) async {
    await pumpEditor(tester, initial: const []);
    await tapKey(tester, 'segments-mark');
    await tester.pumpAndSettle();
    expect(find.text('Start skip'), findsOneWidget);
    expect(find.text('End skip'), findsNothing);
    expect(
      find.text('Play, then tap Start skip where the part to skip begins.'),
      findsOneWidget,
    );

    // Where the player was playing counts.
    await tester.pumpWidget(const SizedBox());
    await pumpEditor(tester, initial: const [], playingAtMs: 60000);
    await tapKey(tester, 'segments-mark');
    expect(find.text('End skip'), findsOneWidget);
    expect(find.text('from 1:00.000'), findsOneWidget);
    await tapKey(tester, 'segments-mark-cancel');
    expect(find.text('Start skip'), findsOneWidget);
  });

  testWidgets("a row's play button does not light the focus card", (
    tester,
  ) async {
    await pumpEditor(tester);
    expect(focusTitle(tester), 'Segment 1 of 3 · Start');
    final preview = previews.last;
    await tapKey(tester, 'segments-row-play-row-2');
    // The intro overlaps the sponsor from 0:30.
    expect(preview.jumps.last, (30000, 50000));
    expect(preview.rests.last, 35000);
    expect(preview.isPlaying, isTrue);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('segments-hear-skipped')),
        matching: find.byIcon(Icons.stop),
      ),
      findsNothing,
    );

    // A replay after a change keeps the listen mode the user picked.
    await tapKey(tester, 'segments-nudge-1000');
    await tester.pump(const Duration(milliseconds: 200));
    expect(preview.ranges.last, (startMs: 27000, endMs: 35000, loop: false));
    expect(preview.jumps.last, (null, null));
    await finishPreview(tester);

    // The card's button then plays the selected segment, not stops.
    await tapKey(tester, 'segments-row-play-row-2');
    await tapKey(tester, 'segments-hear-skipped');
    expect(preview.isPlaying, isTrue);
    expect(preview.rests.last, 31000);
    expect(preview.jumps.last, (31000, 50000));
    await finishPreview(tester);
  });

  testWidgets('a highlight has no Start/End and keeps its length', (
    tester,
  ) async {
    await pumpEditor(tester, focusSegmentId: 3);
    expect(focusTitle(tester), 'Segment 3 of 3 · Highlight');
    expect(find.byKey(const ValueKey('segments-side')), findsNothing);
    expect(find.byKey(const ValueKey('segments-hear-skipped')), findsNothing);
    await tapKey(tester, 'segments-nudge-1000');
    await tester.pump(const Duration(milliseconds: 200));
    await finishPreview(tester);
    await tapKey(tester, 'segments-save');
    await tester.pumpAndSettle();
    final saved = saves.single.firstWhere((s) => s.key == 'row-3');
    expect(saved.startMs, 91000);
    expect(saved.endMs, 91001);
  });

  testWidgets('the empty state adds a segment at the playhead', (tester) async {
    await pumpEditor(tester, initial: const [], playingAtMs: 20000);
    await tapKey(tester, 'segments-add-first');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('segment-category-intro')));
    await tester.pumpAndSettle();
    expect(find.text('Segments (1)'), findsOneWidget);
    expect(find.text('0:20 – 0:25 · 0:05'), findsOneWidget);
    expect(inFocus('Yours'), findsOneWidget);
  });

  testWidgets('notes on segments that are not skipped', (tester) async {
    await pumpEditor(tester, inPlaylist: ignoring);
    expect(
      find.byKey(const ValueKey('segments-row-note-row-1')),
      findsOneWidget,
    );
    expect(
      find.text('Not skipped: “Sponsor” is set to Ignore in this playlist'),
      findsWidgets,
    );
    expect(find.byKey(const ValueKey('segments-off-banner')), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await pumpEditor(tester, inPlaylist: off);
    expect(find.byKey(const ValueKey('segments-off-banner')), findsOneWidget);
  });

  testWidgets('leaving with changes asks first', (tester) async {
    await pumpEditor(tester);
    await tapKey(tester, 'segments-nudge-1000');
    await tester.pump(const Duration(milliseconds: 200));
    await finishPreview(tester);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Discard changes?'), findsOneWidget);
    expect(
      find.text('Your changes to the skip segments are not saved.'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('segments-discard')));
    await tester.pumpAndSettle();
    expect(find.byType(SkipSegmentEditorPage), findsNothing);
    expect(popped, isFalse);
    expect(saves, isEmpty);
    expect(previews.last.disposed, isTrue);
  });

  testWidgets('a failed save says why and keeps the changes', (tester) async {
    await pumpEditor(
      tester,
      onSave:
          (segments, baseline) async => throw StateError('Database is locked'),
    );
    await tapKey(tester, 'segments-nudge-1000');
    await tester.pump(const Duration(milliseconds: 200));
    await finishPreview(tester);
    await tapKey(tester, 'segments-save');
    await tester.pumpAndSettle();
    expect(
      find.text('Could not save the skip segments: Database is locked'),
      findsOneWidget,
    );
    expect(saveEnabled(tester), isTrue);
    expect(find.byType(SkipSegmentEditorPage), findsOneWidget);
  });

  testWidgets('fits a 320 dp wide phone', (tester) async {
    await pumpEditor(tester, size: const Size(320, 640));
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(ListView).last, const Offset(0, -2000));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
