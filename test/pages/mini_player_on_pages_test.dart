import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:woolytube/database/database.dart';
import 'package:woolytube/pages/chapters_page.dart';
import 'package:woolytube/pages/lyrics_page.dart';
import 'package:woolytube/pages/playlist_detail_page.dart';
import 'package:woolytube/pages/skip_segment_editor_page.dart';
import 'package:woolytube/providers/chapter_editor_providers.dart';
import 'package:woolytube/providers/playback_providers.dart';
import 'package:woolytube/providers/providers.dart';
import 'package:woolytube/services/app_settings_service.dart';
import 'package:woolytube/services/chapter_service.dart';
import 'package:woolytube/services/download_network_policy.dart';
import 'package:woolytube/services/ytdlp_service.dart';
import 'package:woolytube/widgets/mini_player.dart';

import '../helpers/player_shell_harness.dart';
import 'chapter_editor_fakes.dart';
import 'lyrics_fakes.dart';

final _miniBar = find.byKey(const ValueKey('mini-player-bar'));

Finder _key(String key) => find.byKey(ValueKey(key));

/// The real shell, with what the lyrics and chapters pages need.
Future<PlayerShellHarness> _pump(
  WidgetTester tester, {
  Widget? home,
  bool video = false,
  List<Override> overrides = const [],
}) async {
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  return pumpPlayerShell(
    tester,
    home: home,
    video: video,
    withLibrary: true,
    overrides: overrides,
    overridesFor:
        (harness) => [
          lyricsServiceProvider.overrideWithValue(
            FakeLyricsService(harness.db),
          ),
          chapterServiceProvider.overrideWithValue(_Chapters(harness.db)),
          downloadNetworkPolicyProvider.overrideWithValue(
            DownloadNetworkPolicy(
              AppSettingsService(),
              checkConnectivity: () async => [ConnectivityResult.wifi],
            ),
          ),
        ],
  );
}

/// Drift's stream queries leave a timer behind; unmount first.
Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

/// The mini bar is on screen, not covered, and its controls work.
Future<void> _expectMiniPlayerUsable(
  WidgetTester tester,
  PlayerShellHarness harness,
) async {
  expect(_miniBar.hitTestable(), findsOneWidget);
  final toggles = harness.playback.toggleCalls;
  await tester.tap(
    find.descendant(of: _miniBar, matching: find.byTooltip('Pause')),
  );
  await tester.pump();
  expect(harness.playback.toggleCalls, toggles + 1);

  // Paused, the bar stays and offers Play.
  harness.playing.add(false);
  await tester.pump();
  expect(
    find.descendant(of: _miniBar, matching: find.byTooltip('Play')),
    findsOneWidget,
  );
  expect(_miniBar.hitTestable(), findsOneWidget);
  harness.playing.add(true);
  await tester.pump();
}

Future<void> _openMore(WidgetTester tester) async {
  await tester.tap(_key('player-more-button'));
  await tester.pumpAndSettle();
  expect(_key('player-more-list'), findsOneWidget);
}

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Lyrics from the player\'s More keeps the mini player usable, '
      'and back opens the panel again', (tester) async {
    final harness = await _pump(tester);
    final shell = harness.shellState(tester);
    shell.expand();
    await tester.pumpAndSettle();

    await _openMore(tester);
    await tester.tap(_key('player-more-lyrics'));
    await tester.pumpAndSettle();
    expect(find.byType(LyricsPage), findsOneWidget);
    expect(shell.expansion.value, 0);
    // In the page navigator, not over the whole shell.
    expect(harness.pagesKey.currentState!.canPop(), isTrue);
    await _expectMiniPlayerUsable(tester, harness);

    await _back(tester);
    expect(find.byType(LyricsPage), findsNothing);
    expect(shell.expansion.value, 1);
    await _unmount(tester);
  });

  testWidgets('Chapters from the panel keeps the mini player usable', (
    tester,
  ) async {
    final harness = await _pump(tester);
    final shell = harness.shellState(tester);
    shell.expand();
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Chapters'));
    await tester.pumpAndSettle();
    expect(find.byType(ChaptersPage), findsOneWidget);
    expect(shell.expansion.value, 0);
    expect(harness.pagesKey.currentState!.canPop(), isTrue);
    await _expectMiniPlayerUsable(tester, harness);

    await _back(tester);
    expect(find.byType(ChaptersPage), findsNothing);
    expect(shell.expansion.value, 1);
    await _unmount(tester);
  });

  testWidgets('Chapters from full-screen video leaves full screen, keeps the '
      'video in the mini bar, and back returns to full screen', (tester) async {
    final harness = await _pump(tester, video: true);
    final shell = harness.shellState(tester);
    expect(videoFullscreenNotifier.value, isTrue);

    await tester.tap(find.byTooltip('Chapters'));
    await tester.pumpAndSettle();
    expect(find.byType(ChaptersPage), findsOneWidget);
    expect(shell.expansion.value, 0);
    expect(videoFullscreenNotifier.value, isFalse);
    expect(find.byKey(const ValueKey('test-video-surface')), findsOneWidget);
    await _expectMiniPlayerUsable(tester, harness);

    await _back(tester);
    expect(find.byType(ChaptersPage), findsNothing);
    expect(shell.expansion.value, 1);
    expect(videoFullscreenNotifier.value, isTrue);
    await _unmount(tester);
  });

  testWidgets('Other settings → Lyrics… and Chapters… from the player keep '
      'the mini player usable', (tester) async {
    final harness = await _pump(tester);
    final shell = harness.shellState(tester);

    for (final (tile, page) in [
      ('track-actions-lyrics', LyricsPage),
      ('track-actions-chapters', ChaptersPage),
    ]) {
      shell.expand();
      await tester.pumpAndSettle();
      await _openMore(tester);
      await tester.tap(_key('player-more-other-settings'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        _key(tile),
        200,
        scrollable: find.descendant(
          of: _key('track-actions-list'),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.tap(_key(tile));
      await tester.pumpAndSettle();
      expect(find.byType(page), findsOneWidget, reason: tile);
      expect(shell.expansion.value, 0, reason: tile);
      await _expectMiniPlayerUsable(tester, harness);

      await _back(tester);
      expect(find.byType(page), findsNothing, reason: tile);
      expect(shell.expansion.value, 1, reason: tile);
      shell.collapse();
      await tester.pumpAndSettle();
    }
    await _unmount(tester);
  });

  testWidgets('a page opened from a page keeps the mini player, and back '
      'leaves the player closed', (tester) async {
    final harness = await _pump(
      tester,
      home: Consumer(
        builder:
            (context, ref, _) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed:
                      () => showTrackActionsSheet(
                        context,
                        ref,
                        ref.read(currentTrackProvider).valueOrNull!,
                      ),
                  child: const Text('Options'),
                ),
              ),
            ),
      ),
    );
    final shell = harness.shellState(tester);

    await tester.tap(find.text('Options'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      _key('track-actions-lyrics'),
      200,
      scrollable: find.descendant(
        of: _key('track-actions-list'),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(_key('track-actions-lyrics'));
    await tester.pumpAndSettle();
    expect(find.byType(LyricsPage), findsOneWidget);
    await _expectMiniPlayerUsable(tester, harness);

    await _back(tester);
    expect(find.byType(LyricsPage), findsNothing);
    expect(find.text('Options'), findsOneWidget);
    expect(shell.expansion.value, 0);
    await _unmount(tester);
  });

  testWidgets('the bar stays while paused and leaves only when playback '
      'stops', (tester) async {
    final harness = await _pump(tester);
    expect(_miniBar.hitTestable(), findsOneWidget);

    harness.playing.add(false);
    await tester.pumpAndSettle();
    expect(_miniBar.hitTestable(), findsOneWidget);
    expect(
      find.descendant(of: _miniBar, matching: find.byTooltip('Play')),
      findsOneWidget,
    );

    await harness.playback.stop();
    await tester.pumpAndSettle();
    expect(find.byType(MiniPlayerBar), findsNothing);
    await _unmount(tester);
  });

  testWidgets('the skip segment editor covers the player on purpose', (
    tester,
  ) async {
    final previews = FakePreviewFactory();
    final harness = await _pump(
      tester,
      overrides: [
        chapterPreviewPlayerFactoryProvider.overrideWithValue(previews.call),
        waveformServiceProvider.overrideWithValue(fakeWaveforms()),
      ],
    );
    // The editor plays the file itself, so it must be on disk.
    final dir = Directory.systemTemp.createTempSync('woolytube-mini-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final media = File('${dir.path}/song.m4a')..writeAsBytesSync([1, 2, 3]);
    final db = harness.db;
    await (db.update(db.tracks)..where(
      (t) => t.id.equals(harness.audioTrack.id),
    )).write(TracksCompanion(filePath: Value(media.path)));
    harness.track.add(harness.audioTrack.copyWith(filePath: Value(media.path)));
    final shell = harness.shellState(tester);
    shell.expand();
    await tester.pumpAndSettle();

    await _openMore(tester);
    await tester.tap(_key('player-more-edit-segments'));
    await tester.pumpAndSettle();
    expect(find.byType(SkipSegmentEditorPage), findsOneWidget);
    // Its own transport sits where the mini bar would be.
    expect(_miniBar.hitTestable(), findsNothing);
    await _unmount(tester);
  });
}

class _Chapters extends ChapterService {
  _Chapters(AppDatabase db) : super(db, YtDlpService());

  @override
  Future<void> persist(int playlistId) async {}
}
