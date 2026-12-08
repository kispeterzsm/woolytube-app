import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:woolytube/database/database.dart';
import 'package:woolytube/services/audio_focus_controller.dart';
import 'package:woolytube/services/call_state_monitor.dart';
import 'package:woolytube/services/chapter_playback.dart';
import 'package:woolytube/services/chapters.dart';
import 'package:woolytube/services/playback_service.dart';

import '../helpers/test_database.dart';
import 'playback_fakes.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = openTestDatabase();
  });

  tearDown(() async {
    await db.close();
  });

  test('automatic playback filters always-skipped tracks', () async {
    final playlist = await insertTestPlaylist(db);
    final playable = await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 1,
      videoId: 'playable',
      status: 'complete',
      filePath: '/tmp/playable.m4a',
    );
    final skipped = await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 2,
      videoId: 'skip-me',
      status: 'complete',
      filePath: '/tmp/skip-me.m4a',
      alwaysSkip: true,
    );
    final pending = await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 3,
      videoId: 'pending',
    );

    final automatic = playableTracksForPlayback([playable, skipped, pending]);

    expect(automatic.map((track) => track.id), [playable.id]);
    expect(isTrackAutomaticallyPlayable(skipped), isFalse);
  });

  test('a direct tap may play its own always-skipped track', () async {
    final playlist = await insertTestPlaylist(db);
    final selected = await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 1,
      videoId: 'selected',
      status: 'complete',
      filePath: '/tmp/selected.m4a',
      alwaysSkip: true,
    );
    final otherSkipped = await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 2,
      videoId: 'other-skipped',
      status: 'complete',
      filePath: '/tmp/other-skipped.m4a',
      alwaysSkip: true,
    );
    final playable = await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 3,
      videoId: 'playable',
      status: 'complete',
      filePath: '/tmp/playable.m4a',
    );

    final direct = playableTracksForPlayback([
      selected,
      otherSkipped,
      playable,
    ], directlySelectedTrackId: selected.id);

    expect(direct.map((track) => track.id), [selected.id, playable.id]);
  });

  group('PlaybackService', () {
    late Directory dir;
    late Playlist playlist;
    late FakePlayer player;
    late FakeAudioSession session;
    late FakePhoneCallStates calls;
    late PlaybackService playback;
    late List<String> messages;
    var nextIndex = 1;

    Future<Track> addTrack(
      String name, {
      bool fileExists = true,
      String extension = 'm4a',
      ChapterData? chapters,
    }) async {
      final path = '${dir.path}/$name.$extension';
      if (fileExists) await File(path).writeAsString(name);
      final track = await insertTestTrack(
        db,
        playlistId: playlist.id,
        index: nextIndex++,
        videoId: name,
        title: name,
        status: 'complete',
        filePath: path,
        durationSeconds: 60,
      );
      if (chapters != null) await db.writeTrackChapters(track.id, chapters);
      return (await db.getTrack(track.id))!;
    }

    const threeChapters = ChapterData(
      downloaded: [
        MediaChapter(id: 'one', title: 'First song', startMs: 0, endMs: 20000),
        MediaChapter(
          id: 'two',
          title: 'Second song',
          startMs: 20000,
          endMs: 40000,
        ),
        MediaChapter(
          id: 'three',
          title: 'Third song',
          startMs: 40000,
          endMs: 60000,
        ),
      ],
    );

    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 30));

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('woolytube-playback-');
      playlist = await insertTestPlaylist(db);
      nextIndex = 1;
      player = FakePlayer();
      session = FakeAudioSession();
      calls = FakePhoneCallStates();
      messages = [];
      playback = PlaybackService(db, player: player, callStates: calls);
      playback.messages.listen(messages.add);
      await playback.initializeAudioFocus(
        pauseOnAudioInterruption: true,
        audioSession: session,
        resumeAfterCallDelay: Duration.zero,
      );
    });

    tearDown(() async {
      await playback.dispose();
      await session.dispose();
      await dir.delete(recursive: true);
    });

    test('a tapped track with a missing file keeps current playback', () async {
      final playing = await addTrack('playing');
      final missing = await addTrack('missing', fileExists: false);
      await playback.playTrack(playing, [playing, missing]);
      await playback.playTrack(missing, [playing, missing]);
      await settle();

      expect(playback.currentTrack!.id, playing.id);
      expect(playback.queue.map((t) => t.id), [playing.id, missing.id]);
      expect(playback.queueIndex, 0);
      expect(player.opened, hasLength(1));
      expect(player.state.playing, isTrue);
      expect(messages, ['File not found: missing']);
    });

    test('playing a list without playable tracks is a no-op', () async {
      final playing = await addTrack('playing');
      final pending = await insertTestTrack(
        db,
        playlistId: playlist.id,
        index: 50,
        videoId: 'pending',
      );
      await playback.playTrack(playing, [playing]);
      await playback.playAll([pending]);
      await settle();

      expect(playback.currentTrack!.id, playing.id);
      expect(playback.queue.map((t) => t.id), [playing.id]);
      expect(player.state.playing, isTrue);
      expect(messages, ['Nothing to play']);
    });

    test('automatic advancement skips missing files and says so', () async {
      final first = await addTrack('first');
      final missing = await addTrack('missing', fileExists: false);
      final third = await addTrack('third');
      await playback.playAll([first, missing, third]);
      await playback.next();
      await settle();

      expect(playback.currentTrack!.id, third.id);
      expect(player.opened, hasLength(2));
      expect(messages, ['Skipped "missing": file not found']);
    });

    test('a queued track whose file a sync renamed still plays', () async {
      final first = await addTrack('first');
      final second = await addTrack('second');
      await db.markTrackDownloaded(
        second.id,
        filePath: second.filePath!,
        thumbnailPath: null,
      );
      final queued = (await db.getTrack(second.id))!;
      await playback.playAll([first, queued]);

      // A sync placed a new video above it: the same recording under a new
      // number. Its download time stays the same.
      final renamed = '${dir.path}/00003_second.m4a';
      await File(queued.filePath!).rename(renamed);
      await db.updateTrackFields(queued.id, filePath: renamed);
      expect((await db.getTrack(queued.id))!.downloadedAt, queued.downloadedAt);

      await playback.next();
      await settle();

      expect(playback.currentTrack!.id, queued.id);
      expect(player.opened, hasLength(2));
      expect(player.opened.last.uri, endsWith('00003_second.m4a'));
      expect(messages, isEmpty);
    });

    test('denied audio focus leaves everything untouched', () async {
      final track = await addTrack('track');
      session.grantFocus = false;
      await playback.playTrack(track, [track]);
      await settle();

      expect(playback.currentTrack, isNull);
      expect(playback.queue, isEmpty);
      expect(player.opened, isEmpty);
      expect(messages, ['Another app is using audio']);

      session.grantFocus = true;
      await playback.playTrack(track, [track]);
      expect(playback.currentTrack!.id, track.id);
      // The refused request was dropped, so this one asked Android again.
      expect(session.activeChanges, [false, true]);
    });

    test('the phone ringing pauses and a missed call resumes', () async {
      final track = await addTrack('track');
      final log = <String>[];
      playback.diagnosticLog = log.add;
      expect(
        await playback.setPauseWhileRinging(true),
        CallMonitorStart.started,
      );
      expect(playback.watchingCalls, isTrue);
      await playback.playTrack(track, [track]);
      expect(player.state.playing, isTrue);

      calls.emit(PhoneCallState.ringing);
      await settle();
      expect(player.state.playing, isFalse);
      expect(session.activeChanges, [true], reason: 'focus is kept');

      calls.emit(PhoneCallState.idle);
      await settle();
      expect(player.state.playing, isTrue);
      expect(log, contains('Phone call state: ringing'));
      expect(log, contains('Phone ringing: paused'));
    });

    test('turning ringing off stops watching and the resume', () async {
      final track = await addTrack('track');
      await playback.setPauseWhileRinging(true);
      await playback.playTrack(track, [track]);
      calls.emit(PhoneCallState.ringing);
      await settle();

      expect(await playback.setPauseWhileRinging(false), isNull);
      expect(calls.stopCount, 1);
      expect(playback.watchingCalls, isFalse);
      calls.emit(PhoneCallState.idle);
      await settle();
      expect(player.state.playing, isFalse);
    });

    test('call watching is tried again once it may start', () async {
      calls.startResult = CallMonitorStart.noPermission;
      expect(
        await playback.setPauseWhileRinging(true),
        CallMonitorStart.noPermission,
      );
      expect(playback.watchingCalls, isFalse);

      calls.startResult = CallMonitorStart.started;
      await playback.retryCallMonitor();
      expect(playback.watchingCalls, isTrue);
      expect(calls.startCount, 2);

      // Already watching: nothing more to do.
      await playback.retryCallMonitor();
      expect(calls.startCount, 2);
    });

    test('ringing is ignored while the setting is off', () async {
      final track = await addTrack('track');
      await playback.playTrack(track, [track]);
      await playback.retryCallMonitor();
      calls.emit(PhoneCallState.ringing);
      await settle();

      expect(calls.startCount, 0);
      expect(player.state.playing, isTrue);
    });

    test('resume after stop neither takes focus nor plays', () async {
      final track = await addTrack('track');
      await playback.playTrack(track, [track]);
      await playback.stop();
      session.activeChanges.clear();

      await playback.resume();
      await playback.togglePlayPause();

      expect(player.plays, 0);
      expect(session.activeChanges, isEmpty);
      expect(playback.currentTrack, isNull);
    });

    test('transient focus loss pauses and resumes the player', () async {
      final track = await addTrack('track');
      await playback.playTrack(track, [track]);
      expect(player.state.playing, isTrue);

      session.interrupt(begin: true, type: AudioInterruptionType.pause);
      await settle();
      expect(player.state.playing, isFalse);
      expect(session.activeChanges, [true], reason: 'focus is kept');

      session.interrupt(begin: false, type: AudioInterruptionType.pause);
      await settle();
      expect(player.state.playing, isTrue);
      expect(player.plays, 1);
    });

    test('skipping re-arms after a near-end segment pauses playback', () async {
      final track = await addTrack('track');
      for (final range in const [(5000, 8000), (56000, 60000)]) {
        await db.insertSegment(
          SponsorBlockSegmentsCompanion.insert(
            trackId: track.id,
            videoId: track.videoId,
            source: 'local',
            category: 'sponsor',
            startMs: range.$1,
            endMs: range.$2,
            createdAt: DateTime.now(),
          ),
        );
      }
      playback.setAutoplayEnabled(false);
      await playback.playTrack(track, [track]);

      player.tick(const Duration(seconds: 57));
      await settle();
      expect(player.state.playing, isFalse);
      expect(player.seeks, isEmpty);

      await playback.seekTo(Duration.zero);
      await playback.resume();
      player.tick(const Duration(seconds: 6));
      await settle();
      expect(player.seeks.last, const Duration(milliseconds: 8250));
    });

    test('a sleep timer that fires mid-load still pauses', () async {
      final track = await addTrack('track');
      playback.startSleepTimer(const Duration(milliseconds: 20));
      player.openGate = Completer<void>();
      final loading = playback.playTrack(track, [track]);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(playback.sleepTimerRemaining, isNull);

      player.openGate!.complete();
      player.openGate = null;
      await loading;
      await settle();

      expect(player.opened, hasLength(1));
      expect(player.state.playing, isFalse);
    });

    test('completion followed by an immediate next advances once', () async {
      final track = await addTrack('album', chapters: threeChapters);
      await playback.playTrack(track, [track]);

      player.finish();
      await playback.next();
      await settle();

      expect(playback.currentTrack!.title, 'Second song');
      expect(player.opened, hasLength(2));
    });

    test('previous at the first item restarts it', () async {
      final track = await addTrack('album', chapters: threeChapters);
      await playback.playTrack(track, [track], chapterId: 'one');
      player.tick(const Duration(seconds: 1));
      expect(playback.position, const Duration(seconds: 1));

      await playback.previous();

      expect(playback.currentTrack!.title, 'First song');
      expect(player.seeks.last, Duration.zero);
      expect(playback.position, Duration.zero);
      expect(player.opened, hasLength(1));
    });

    test('startAt in a whole file opens the file there', () async {
      final track = await addTrack('song');
      await playback.playTrack(track, [
        track,
      ], startAt: const Duration(seconds: 12));

      expect(player.opened.single.start, const Duration(seconds: 12));
      expect(playback.position, const Duration(seconds: 12));
    });

    test(
      'startAt picks the chapter that holds it when none is given',
      () async {
        final track = await addTrack('album', chapters: threeChapters);
        await playback.playTrack(track, [
          track,
        ], startAt: const Duration(seconds: 45));

        expect(playback.currentTrack!.title, 'Third song');
        expect(player.opened.single.start, const Duration(seconds: 45));
        // The position is relative to the chapter.
        expect(playback.position, const Duration(seconds: 5));
      },
    );

    test('startAt before the given chapter starts at the chapter', () async {
      final track = await addTrack('album', chapters: threeChapters);
      await playback.playTrack(
        track,
        [track],
        chapterId: 'two',
        startAt: const Duration(seconds: 18),
      );

      expect(playback.currentTrack!.title, 'Second song');
      expect(player.opened.single.start, const Duration(seconds: 20));
      expect(playback.position, Duration.zero);
    });

    test('startAt inside the given chapter is kept', () async {
      final track = await addTrack('album', chapters: threeChapters);
      await playback.playTrack(
        track,
        [track],
        chapterId: 'two',
        startAt: const Duration(seconds: 33),
      );

      expect(player.opened.single.start, const Duration(seconds: 33));
      expect(playback.position, const Duration(seconds: 13));
    });

    group('search results', () {
      Future<ChapterData> skipping(String id) async => ChapterData(
        downloaded: threeChapters.downloaded,
        skippedChapterIds: {id},
      );

      test('Play all plays whole files and only the chapters found, and '
          'keeps Up next', () async {
        final song = await addTrack('song');
        final mix = await addTrack('mix', chapters: await skipping('three'));
        final skipped = await addTrack('skipped');
        await db.updateTrackAlwaysSkip(skipped.id, true);
        final waiting = await addTrack('waiting');
        expect(await playback.addToUpNextQueue(waiting), isTrue);

        await playback.playEntries([
          QueueEntry(song),
          QueueEntry(mix, const {'three', 'one'}),
          QueueEntry((await db.getTrack(skipped.id))!),
        ]);
        await settle();

        expect(playback.currentTrack!.id, song.id);
        // Up next still plays after the current file; then the mix in
        // timeline order, without "three" (marked Always skip).
        expect(playback.queue.map((t) => t.title), [
          'song',
          'waiting',
          'First song',
        ]);
        expect(playback.upNextQueue.map((t) => t.id), [waiting.id]);
      });

      test('a file listed whole anywhere plays whole', () async {
        final mix = await addTrack('mix', chapters: threeChapters);
        await playback.playEntries([
          QueueEntry(mix, const {'two'}),
          QueueEntry(mix),
        ]);
        await settle();
        expect(playback.queue.map((t) => t.title), [
          'First song',
          'Second song',
          'Third song',
        ]);
      });

      test('the chapters found stay the only ones after the file\'s chapters '
          'or the playlist settings change', () async {
        final song = await addTrack('song');
        final mix = await addTrack('mix', chapters: threeChapters);
        await playback.playEntries([
          QueueEntry(song),
          QueueEntry(mix, const {'one', 'two'}),
        ]);
        await settle();
        expect(playback.queue.map((t) => t.title), [
          'song',
          'First song',
          'Second song',
        ]);

        // Marking a found chapter Always skip drops it; the other chapters
        // of the file do not come back.
        await db.writeTrackChapters(mix.id, await skipping('two'));
        await playback.trackChaptersChanged(mix);
        expect(playback.currentTrack!.id, song.id);
        expect(playback.queue.map((t) => t.title), ['song', 'First song']);

        await db.writeTrackChapters(mix.id, threeChapters);
        await playback.playlistSettingsChanged(playlist.id);
        expect(playback.queue.map((t) => t.title), [
          'song',
          'First song',
          'Second song',
        ]);
      });

      test('Add to Up next adds one entry per file, in order', () async {
        final playing = await addTrack('playing');
        final song = await addTrack('song');
        final mix = await addTrack('mix', chapters: threeChapters);
        final pending = await insertTestTrack(
          db,
          playlistId: playlist.id,
          index: 90,
          videoId: 'pending',
        );
        await playback.playTrack(playing, [playing]);
        await settle();

        final added = await playback.enqueueEntries([
          QueueEntry(song),
          QueueEntry(pending),
          QueueEntry(mix, const {'two'}),
        ]);
        expect(added, 2);
        expect(playback.upNextQueue.map((t) => t.title), [
          'song',
          'Second song',
        ]);
        expect(playback.currentTrack!.id, playing.id);

        expect(
          await playback.enqueueEntries([QueueEntry(playing)], first: true),
          1,
        );
        expect(playback.upNextQueue.first.id, playing.id);
      });
    });

    test('previous from a tapped chapter plays the chapter above', () async {
      final track = await addTrack('album', chapters: threeChapters);
      await playback.playTrack(track, [track], chapterId: 'two');
      player.tick(const Duration(seconds: 21));

      await playback.previous();

      expect(playback.currentTrack!.title, 'First song');
      expect(player.opened.last.start, Duration.zero);
    });

    test(
      'advancing uses the current chapter bounds and skips removed ones',
      () async {
        final track = await addTrack('album', chapters: threeChapters);
        await playback.playTrack(track, [track]);

        await db.writeTrackChapters(
          track.id,
          threeChapters.withCustom(const [
            MediaChapter(
              id: 'one',
              title: 'First song',
              startMs: 0,
              endMs: 20000,
            ),
            MediaChapter(
              id: 'two',
              title: 'Second song',
              startMs: 20000,
              endMs: 30000,
            ),
            MediaChapter(
              id: 'three',
              title: 'Third song',
              startMs: 30000,
              endMs: 60000,
            ),
          ]),
        );
        await playback.next();
        expect(playback.currentTrack!.title, 'Second song');
        expect(player.opened.last.end, const Duration(seconds: 30));
        expect(playback.duration, const Duration(seconds: 10));

        await db.writeTrackChapters(
          track.id,
          threeChapters.withCustom(const [
            MediaChapter(
              id: 'one',
              title: 'First song',
              startMs: 0,
              endMs: 20000,
            ),
            MediaChapter(
              id: 'two',
              title: 'Second song',
              startMs: 20000,
              endMs: 30000,
            ),
          ]),
        );
        await playback.next();
        expect(playback.currentTrack!.title, 'Second song');
        expect(player.opened, hasLength(2));
      },
    );

    test(
      'video detection follows the loaded file and clears on stop',
      () async {
        final video = await addTrack('clip', extension: 'mp4');
        final audio = await addTrack('song');
        final seen = <bool>[];
        final subscription = playback.isVideoContentStream.listen(seen.add);
        addTearDown(subscription.cancel);

        await playback.playTrack(video, [video, audio]);
        expect(playback.isVideoContent, isTrue);
        await playback.next();
        expect(playback.isVideoContent, isFalse);
        await playback.stop();
        await settle();

        expect(playback.isVideoContent, isFalse);
        expect(seen, [false, true, false]);
      },
    );
  });
}
