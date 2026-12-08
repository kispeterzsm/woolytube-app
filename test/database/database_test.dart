import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:woolytube/database/database.dart';
import 'package:woolytube/services/sponsorblock_categories.dart';

import '../helpers/test_database.dart';

void main() {
  group('labels', () {
    test('an existing database gets the table and the column on upgrade, '
        'and label changes count for the playlists using them', () async {
      final dir = await Directory.systemTemp.createTemp('woolytube-db20-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/library.sqlite');
      final fresh = AppDatabase.forTesting(NativeDatabase(file));
      final playlist = await insertTestPlaylist(
        fresh,
        name: 'Mix',
        shuffleChapters: true,
      );
      const chapters =
          '{"downloaded":[],"custom":[{"id":"a","title":"A","startMs":0,'
          '"endMs":1000}],"valid":true,"shuffleChapters":false}';
      final track = await insertTestTrack(
        fresh,
        playlistId: playlist.id,
        title: 'Kept',
        chaptersJson: chapters,
      );
      // Make it look like a version 20 database.
      await removePlaylistModesSchema(fresh);
      await removeLabelSchema(fresh);
      await fresh.customStatement('PRAGMA user_version = 20');
      await fresh.close();

      final upgraded = AppDatabase.forTesting(NativeDatabase(file));
      addTearDown(upgraded.close);
      final kept = (await upgraded.getTrack(track.id))!;
      expect(kept.title, 'Kept');
      expect(kept.chaptersJson, chapters);
      expect(kept.labelUids, isNull);
      expect((await upgraded.getPlaylist(playlist.id)).shuffleChapters, isTrue);
      expect(await upgraded.getLabels(), isEmpty);

      const uid = '0f0e2c1a-6c1b-4d7e-9a43-2b1c5d6e7f80';
      await upgraded.insertLabel(
        LabelsCompanion.insert(
          uid: uid,
          name: 'Rock',
          color: 0xffe53935,
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
        ),
      );
      // A file's labels are a track column: the track trigger counts them.
      var revision = await upgraded.playlistRevision(playlist.id);
      await upgraded.setTrackLabelUids(track.id, '["$uid"]');
      expect(await upgraded.playlistRevision(playlist.id), revision + 1);
      revision += 1;
      // A renamed label changes the metadata file of the playlist using it.
      await upgraded.updateLabelFields(
        uid,
        const LabelsCompanion(name: Value('Hard rock')),
      );
      expect(await upgraded.playlistRevision(playlist.id), revision + 1);
      // Its place in the list of labels does not.
      await upgraded.setLabelOrder([uid]);
      await upgraded.updateLabelFields(
        uid,
        const LabelsCompanion(sortOrder: Value(5)),
      );
      expect(await upgraded.playlistRevision(playlist.id), revision + 1);

      // Two labels in use never share a name; a deleted one frees it.
      Future<void> insertRock(String uid) => upgraded.insertLabel(
        LabelsCompanion.insert(
          uid: uid,
          name: 'HARD ROCK',
          color: 0,
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
        ),
      );
      await expectLater(
        insertRock('11111111-2222-4333-8444-555555555555'),
        throwsA(isA<SqliteException>()),
      );
      await upgraded.updateLabelFields(
        uid,
        LabelsCompanion(deletedAt: Value(DateTime(2026, 2))),
      );
      await insertRock('11111111-2222-4333-8444-555555555555');
      expect((await upgraded.getLabels()).single.name, 'HARD ROCK');
      expect(await upgraded.getLabels(includeDeleted: true), hasLength(2));
    });
  });

  group('playlist shuffle and autoplay', () {
    test('an existing database gets the columns, unset, on upgrade', () async {
      final dir = await Directory.systemTemp.createTemp('woolytube-db21-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/library.sqlite');
      final fresh = AppDatabase.forTesting(NativeDatabase(file));
      final playlist = await insertTestPlaylist(
        fresh,
        name: 'Mix',
        shuffleChapters: true,
      );
      // Make it look like a version 21 database.
      await removePlaylistModesSchema(fresh);
      final trigger = (await fresh
              .customSelect(
                'SELECT sql FROM sqlite_master '
                "WHERE name = 'trg_rev_playlists_update'",
              )
              .getSingle())
          .read<String>('sql');
      expect(trigger, isNot(contains('"autoplay"')));
      expect(trigger, contains('"shuffle_chapters"'));
      await fresh.customStatement('PRAGMA user_version = 21');
      await fresh.close();

      final upgraded = AppDatabase.forTesting(NativeDatabase(file));
      addTearDown(upgraded.close);
      final mix = await upgraded.getPlaylist(playlist.id);
      // Unset: the playlist uses the shared values, as before the upgrade.
      expect(mix.shuffle, isNull);
      expect(mix.autoplay, isNull);
      expect(mix.name, 'Mix');
      expect(mix.shuffleChapters, isTrue);

      // The metadata file follows a change of either column.
      var revision = await upgraded.playlistRevision(playlist.id);
      await upgraded.updatePlaylistFields(
        playlist.id,
        const PlaylistsCompanion(shuffle: Value(true)),
      );
      expect(await upgraded.playlistRevision(playlist.id), revision + 1);
      revision++;
      await upgraded.updatePlaylistFields(
        playlist.id,
        const PlaylistsCompanion(autoplay: Value(false)),
      );
      expect(await upgraded.playlistRevision(playlist.id), revision + 1);
      final saved = await upgraded.getPlaylist(playlist.id);
      expect(saved.shuffle, isTrue);
      expect(saved.autoplay, isFalse);
    });
  });

  group('playlist shuffle chapters', () {
    test('an existing database gets the column, off, on upgrade', () async {
      final dir = await Directory.systemTemp.createTemp('woolytube-db19-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/library.sqlite');
      final fresh = AppDatabase.forTesting(NativeDatabase(file));
      final playlist = await insertTestPlaylist(
        fresh,
        name: 'Mix',
        downloadSubtitles: true,
      );
      const chapters =
          '{"downloaded":[],"custom":null,"valid":true,'
          '"shuffleChapters":true}';
      final track = await insertTestTrack(
        fresh,
        playlistId: playlist.id,
        chaptersJson: chapters,
      );
      // Make it look like a version 19 database: no shuffle_chapters, and
      // the playlist trigger made without it.
      await removePlaylistModesSchema(fresh);
      final trigger = (await fresh
              .customSelect(
                'SELECT sql FROM sqlite_master '
                "WHERE name = 'trg_rev_playlists_update'",
              )
              .getSingle())
          .read<String>('sql');
      expect(trigger, contains('"shuffle_chapters"'));
      await fresh.customStatement('DROP TRIGGER trg_rev_playlists_update');
      await fresh.customStatement(
        'ALTER TABLE playlists DROP COLUMN shuffle_chapters',
      );
      await fresh.customStatement(
        trigger.replaceAll(', "shuffle_chapters"', ''),
      );
      await removeLabelSchema(fresh);
      await fresh.customStatement('PRAGMA user_version = 19');
      await fresh.close();

      final upgraded = AppDatabase.forTesting(NativeDatabase(file));
      addTearDown(upgraded.close);
      final mix = await upgraded.getPlaylist(playlist.id);
      expect(mix.shuffleChapters, isFalse);
      expect(mix.name, 'Mix');
      expect(mix.downloadSubtitles, isTrue);
      // The file's own choice is left exactly as it was.
      expect((await upgraded.getTrack(track.id))!.chaptersJson, chapters);

      // The metadata file follows a change of the new column.
      final revision = await upgraded.playlistRevision(playlist.id);
      await upgraded.updatePlaylistFields(
        playlist.id,
        const PlaylistsCompanion(shuffleChapters: Value(true)),
      );
      expect(await upgraded.playlistRevision(playlist.id), revision + 1);
      expect((await upgraded.getPlaylist(playlist.id)).shuffleChapters, isTrue);
    });
  });

  group('playlist subtitles', () {
    test('an existing database gets the columns, off, on upgrade', () async {
      final dir = await Directory.systemTemp.createTemp('woolytube-db18-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/library.sqlite');
      final fresh = AppDatabase.forTesting(NativeDatabase(file));
      final video = await insertTestPlaylist(fresh, name: 'Talks');
      final audio = await insertTestPlaylist(
        fresh,
        url: 'https://www.youtube.com/playlist?list=songs',
        name: 'Songs',
        audioOnly: true,
      );
      // Make it look like a version 18 database: no subtitle columns (nor
      // version 20's shuffle_chapters), and the playlist trigger made
      // without them.
      await removePlaylistModesSchema(fresh);
      final trigger = (await fresh
              .customSelect(
                'SELECT sql FROM sqlite_master '
                "WHERE name = 'trg_rev_playlists_update'",
              )
              .getSingle())
          .read<String>('sql');
      await fresh.customStatement('DROP TRIGGER trg_rev_playlists_update');
      for (final column in [
        'download_subtitles',
        'subtitle_languages',
        'shuffle_chapters',
      ]) {
        await fresh.customStatement(
          'ALTER TABLE playlists DROP COLUMN $column',
        );
      }
      final oldTrigger = trigger
          .replaceAll(', "download_subtitles"', '')
          .replaceAll(', "subtitle_languages"', '')
          .replaceAll(', "shuffle_chapters"', '');
      expect(oldTrigger, isNot(contains('subtitle')));
      expect(oldTrigger, isNot(contains('shuffle')));
      await fresh.customStatement(oldTrigger);
      await removeLabelSchema(fresh);
      await fresh.customStatement('PRAGMA user_version = 18');
      await fresh.close();

      final upgraded = AppDatabase.forTesting(NativeDatabase(file));
      addTearDown(upgraded.close);
      final talks = await upgraded.getPlaylist(video.id);
      expect(talks.downloadSubtitles, isFalse);
      expect(talks.subtitleLanguages, isNull);
      expect(talks.name, 'Talks');
      expect((await upgraded.getPlaylist(audio.id)).audioOnly, isTrue);

      // The metadata files follow a change of either column.
      var revision = await upgraded.playlistRevision(video.id);
      await upgraded.updatePlaylistFields(
        video.id,
        const PlaylistsCompanion(downloadSubtitles: Value(true)),
      );
      expect(await upgraded.playlistRevision(video.id), revision + 1);
      revision++;
      await upgraded.updatePlaylistFields(
        video.id,
        const PlaylistsCompanion(subtitleLanguages: Value('en,hu')),
      );
      expect(await upgraded.playlistRevision(video.id), revision + 1);
    });

    test('turning subtitles on for every video playlist', () async {
      final db = openTestDatabase();
      addTearDown(db.close);
      final off = await insertTestPlaylist(db, name: 'Off');
      final own = await insertTestPlaylist(
        db,
        url: 'https://www.youtube.com/playlist?list=own',
        name: 'Own',
        downloadSubtitles: true,
        subtitleLanguages: 'de',
      );
      final audio = await insertTestPlaylist(
        db,
        url: 'https://www.youtube.com/playlist?list=songs',
        name: 'Songs',
        audioOnly: true,
      );

      expect(await db.enableSubtitlesForVideoPlaylists('en,hu'), 1);

      final turnedOn = await db.getPlaylist(off.id);
      expect(turnedOn.downloadSubtitles, isTrue);
      expect(turnedOn.subtitleLanguages, 'en,hu');
      // A playlist that already had them keeps its languages.
      expect((await db.getPlaylist(own.id)).subtitleLanguages, 'de');
      expect((await db.getPlaylist(audio.id)).downloadSubtitles, isFalse);
      expect(await db.enableSubtitlesForVideoPlaylists('en,hu'), 0);
    });
  });

  group('loudness measurements', () {
    test('an existing database gets the table on upgrade', () async {
      final dir = await Directory.systemTemp.createTemp('woolytube-db17-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/library.sqlite');
      final fresh = AppDatabase.forTesting(NativeDatabase(file));
      final playlist = await insertTestPlaylist(fresh);
      final track = await insertTestTrack(
        fresh,
        playlistId: playlist.id,
        status: 'complete',
        filePath: '/music/a.m4a',
      );
      // Make it look like a version 17 (release 1.5.2) database.
      await removePlaylistModesSchema(fresh);
      await fresh.customStatement('DROP TABLE loudness_measurements');
      // Versions 19 and 20 added playlist columns (and remade the trigger).
      await fresh.customStatement('DROP TRIGGER trg_rev_playlists_update');
      for (final column in [
        'download_subtitles',
        'subtitle_languages',
        'shuffle_chapters',
      ]) {
        await fresh.customStatement(
          'ALTER TABLE playlists DROP COLUMN $column',
        );
      }
      await removeLabelSchema(fresh);
      await fresh.customStatement('PRAGMA user_version = 17');
      await fresh.close();

      final upgraded = AppDatabase.forTesting(NativeDatabase(file));
      addTearDown(upgraded.close);
      expect(await upgraded.getLoudnessMeasurement(track.id), isNull);
      await upgraded.saveLoudnessMeasurement(
        LoudnessMeasurementsCompanion.insert(
          trackId: Value(track.id),
          filePath: '/music/a.m4a',
          fileSize: 10,
          fileModifiedMs: 20,
          integratedLufs: const Value(-9.5),
          measuredAt: DateTime(2026),
        ),
      );
      final row = await upgraded.getLoudnessMeasurement(track.id);
      expect(row?.integratedLufs, -9.5);
      expect(row?.cabinLufs, isNull);
      expect((await upgraded.getAllTracks()).single.id, track.id);
    });

    test('a newer measurement replaces the old one', () async {
      final db = openTestDatabase();
      addTearDown(db.close);
      final playlist = await insertTestPlaylist(db);
      final track = await insertTestTrack(db, playlistId: playlist.id);
      for (final lufs in [-10.0, -12.0]) {
        await db.saveLoudnessMeasurement(
          LoudnessMeasurementsCompanion.insert(
            trackId: Value(track.id),
            filePath: '/music/a.m4a',
            fileSize: 10,
            fileModifiedMs: lufs.toInt(),
            integratedLufs: Value(lufs),
            measuredAt: DateTime(2026),
          ),
        );
      }
      final all = await db.getLoudnessMeasurements();
      expect(all.keys, [track.id]);
      expect(all[track.id]!.integratedLufs, -12);
    });

    test('measurements go with their playlist', () async {
      final db = openTestDatabase();
      addTearDown(db.close);
      final playlist = await insertTestPlaylist(db);
      final track = await insertTestTrack(db, playlistId: playlist.id);
      await db.saveLoudnessMeasurement(
        LoudnessMeasurementsCompanion.insert(
          trackId: Value(track.id),
          filePath: '/music/a.m4a',
          fileSize: 10,
          fileModifiedMs: 20,
          measuredAt: DateTime(2026),
        ),
      );
      await db.deletePlaylist(playlist.id);
      expect(await db.getLoudnessMeasurements(), isEmpty);
    });
  });

  late AppDatabase db;

  setUp(() {
    db = openTestDatabase();
  });

  tearDown(() async {
    await db.close();
  });

  test('orders tracks and returns only pending work', () async {
    final playlist = await insertTestPlaylist(db);
    await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 2,
      videoId: 'pending',
      status: 'pending',
    );
    await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 1,
      videoId: 'complete',
      status: 'complete',
    );
    await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 4,
      videoId: 'unavailable',
      status: 'unavailable',
    );
    await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 3,
      videoId: 'error',
      status: 'error',
    );

    final allTracks = await db.getTracksForPlaylist(playlist.id);
    expect(allTracks.map((track) => track.videoId), [
      'complete',
      'pending',
      'error',
      'unavailable',
    ]);

    final pendingTracks = await db.getPendingTracks(playlist.id);
    expect(pendingTracks.map((track) => track.videoId), ['pending', 'error']);
    expect(await db.getDownloadedTrackCount(playlist.id), 1);
    expect(await db.getTotalTrackCount(playlist.id), 4);
  });

  test('returns and watches tracks from every playlist', () async {
    final firstPlaylist = await insertTestPlaylist(
      db,
      url: 'https://example.com/first',
      name: 'First',
    );
    final secondPlaylist = await insertTestPlaylist(
      db,
      url: 'https://example.com/second',
      name: 'Second',
    );
    await insertTestTrack(
      db,
      playlistId: secondPlaylist.id,
      index: 1,
      videoId: 'second-1',
    );
    await insertTestTrack(
      db,
      playlistId: firstPlaylist.id,
      index: 2,
      videoId: 'first-2',
    );
    await insertTestTrack(
      db,
      playlistId: firstPlaylist.id,
      index: 1,
      videoId: 'first-1',
    );

    final allTracks = await db.getAllTracks();
    expect(allTracks.map((track) => track.videoId), [
      'first-1',
      'first-2',
      'second-1',
    ]);

    final watchedTracks = await db.watchAllTracks().first;
    expect(
      watchedTracks.map((track) => track.videoId),
      allTracks.map((track) => track.videoId),
    );
  });

  test('keeps track status metadata consistent', () async {
    final playlist = await insertTestPlaylist(db);
    final track = await insertTestTrack(db, playlistId: playlist.id);

    await db.updateTrackStatus(track.id, 'error', error: 'network failed');
    var updated = (await db.getTracksForPlaylist(playlist.id)).single;
    expect(updated.status, 'error');
    expect(updated.lastError, 'network failed');
    expect(updated.downloadedAt, isNull);

    await db.updateTrackStatus(
      track.id,
      'complete',
      filePath: '/tmp/song.m4a',
      isLocalReplacement: true,
    );
    updated = (await db.getTracksForPlaylist(playlist.id)).single;
    expect(updated.status, 'complete');
    expect(updated.filePath, '/tmp/song.m4a');
    expect(updated.isLocalReplacement, isTrue);
    expect(updated.lastError, isNull);
    expect(updated.downloadedAt, isNotNull);

    await db.resetTrackForRedownload(track.id);
    updated = (await db.getTracksForPlaylist(playlist.id)).single;
    expect(updated.status, 'pending');
    expect(updated.filePath, isNull);
    expect(updated.isLocalReplacement, isFalse);
    expect(updated.downloadedAt, isNull);
    expect(updated.lastError, isNull);

    await db.updateTrackStatus(track.id, 'downloading');
    await db.resetInterruptedTrack(track.id);
    updated = (await db.getTracksForPlaylist(playlist.id)).single;
    expect(updated.status, 'pending');
    expect(updated.filePath, isNull);
    expect(updated.downloadedAt, isNull);
  });

  test('persists an always-skip preference for a track', () async {
    final playlist = await insertTestPlaylist(db);
    final track = await insertTestTrack(db, playlistId: playlist.id);

    expect(track.alwaysSkip, isFalse);
    await db.updateTrackAlwaysSkip(track.id, true);
    expect((await db.getTrack(track.id))!.alwaysSkip, isTrue);

    await db.updateTrackAlwaysSkip(track.id, false);
    expect((await db.getTrack(track.id))!.alwaysSkip, isFalse);
  });

  test('finds only playlists that are due for automatic update', () async {
    final now = DateTime.now();
    final neverUpdated = await insertTestPlaylist(
      db,
      url: 'https://example.com/never',
      name: 'Never Updated',
      lastUpdated: null,
    );
    final expired = await insertTestPlaylist(
      db,
      url: 'https://example.com/expired',
      name: 'Expired',
      lastUpdated: now.subtract(const Duration(hours: 25)),
    );
    final hourly = await insertTestPlaylist(
      db,
      url: 'https://example.com/hourly',
      name: 'Hourly',
      updateFrequencyHours: 1,
      lastUpdated: now.subtract(const Duration(minutes: 61)),
    );
    await insertTestPlaylist(
      db,
      url: 'https://example.com/fresh',
      name: 'Fresh',
      lastUpdated: now.subtract(const Duration(hours: 2)),
    );
    // The worker runs about hourly: a stamp 58 minutes old must not wait
    // for the run after next.
    final hourlyAlmost = await insertTestPlaylist(
      db,
      url: 'https://example.com/hourly-almost',
      name: 'Hourly Almost',
      updateFrequencyHours: 1,
      lastUpdated: now.subtract(const Duration(minutes: 58)),
    );
    await insertTestPlaylist(
      db,
      url: 'https://example.com/hourly-fresh',
      name: 'Hourly Fresh',
      updateFrequencyHours: 1,
      lastUpdated: now.subtract(const Duration(minutes: 30)),
    );
    await insertTestPlaylist(
      db,
      url: 'https://example.com/manual',
      name: 'Manual',
      autoUpdate: false,
      lastUpdated: null,
    );

    final due = await db.getPlaylistsDueForUpdate(now: now);
    expect(due.map((playlist) => playlist.id), [
      neverUpdated.id,
      expired.id,
      hourly.id,
      hourlyAlmost.id,
    ]);

    // The playlist tried longest ago comes first, so one that never
    // finishes cannot starve the others.
    await db.markPlaylistUpdateAttempt(neverUpdated.id, now);
    await db.markPlaylistUpdateAttempt(
      expired.id,
      now.subtract(const Duration(hours: 1)),
    );
    final rotated = await db.getPlaylistsDueForUpdate(now: now);
    expect(rotated.map((playlist) => playlist.id), [
      hourly.id,
      hourlyAlmost.id,
      expired.id,
      neverUpdated.id,
    ]);
  });

  test('the temporary playlist is never due for an update', () async {
    final temporary = await insertTestPlaylist(
      db,
      url: 'woolytube:temporary',
      name: 'Temporary',
      isTemporary: true,
    );
    final regular = await insertTestPlaylist(db, url: 'https://example.com/a');
    final due = await db.getPlaylistsDueForUpdate(now: DateTime(2025));
    expect(due.map((playlist) => playlist.id), [regular.id]);
    expect((await db.getTemporaryPlaylist())?.id, temporary.id);
  });

  test('deleteTracks removes the tracks with their segments', () async {
    final playlist = await insertTestPlaylist(db);
    final gone = await insertTestTrack(db, playlistId: playlist.id, index: 1);
    final kept = await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 2,
      videoId: 'kept',
    );
    for (final track in [gone, kept]) {
      await db.insertSegment(
        SponsorBlockSegmentsCompanion.insert(
          trackId: track.id,
          videoId: track.videoId,
          source: 'local',
          category: 'sponsor',
          startMs: 0,
          endMs: 10,
          createdAt: DateTime(2024),
        ),
      );
    }

    await db.deleteTracks([gone.id]);
    expect(await db.getTrack(gone.id), isNull);
    expect(await db.getSegmentsForTrack(gone.id), isEmpty);
    expect(await db.getTrack(kept.id), isNotNull);
    expect(await db.getSegmentsForTrack(kept.id), hasLength(1));
  });

  test('finds a playlist with the video downloaded as video', () async {
    final audio = await insertTestPlaylist(
      db,
      url: 'https://example.com/audio',
      audioOnly: true,
    );
    await insertTestTrack(
      db,
      playlistId: audio.id,
      videoId: 'v',
      status: 'complete',
      filePath: '/x/00001_v.m4a',
    );
    expect(await db.playlistWithVideoCopy('v'), isNull);
    final video = await insertTestPlaylist(db, url: 'https://example.com/b');
    await insertTestTrack(db, playlistId: video.id, videoId: 'v');
    expect(await db.playlistWithVideoCopy('v'), isNull);
    final done = await insertTestPlaylist(db, url: 'https://example.com/c');
    await insertTestTrack(
      db,
      playlistId: done.id,
      videoId: 'v',
      status: 'complete',
      filePath: '/x/00001_v.mp4',
    );
    expect((await db.playlistWithVideoCopy('v'))?.id, done.id);
  });

  test('counts tracks per playlist and only emits changed counts', () async {
    final playlist = await insertTestPlaylist(db);
    final complete = await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 1,
      videoId: 'a',
      status: 'complete',
      filePath: '/x/00001_a.m4a',
    );
    await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 2,
      videoId: 'b',
      status: 'unavailable',
      unavailableReason: removedFromYouTubeReason,
    );
    await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 3,
      videoId: 'c',
      status: 'error',
    );
    await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 4,
      videoId: 'd',
      status: 'complete',
      filePath: '/x/00004_d.m4a',
      unavailableReason: 'private',
    );
    await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 5,
      videoId: 'e',
      status: 'complete',
      filePath: '/x/00005_e.m4a',
      isLocalReplacement: true,
      replaceRequested: true,
      lastError: 'Video unavailable',
    );

    final emitted = <Map<int, PlaylistCounts>>[];
    final sub = db.watchPlaylistTrackCounts().listen(emitted.add);
    addTearDown(sub.cancel);
    await pumpEventQueue();
    expect(
      emitted.single[playlist.id],
      const PlaylistCounts(
        total: 5,
        downloaded: 3,
        unavailable: 1,
        failed: 1,
        removedKept: 1,
        noYouTubeCopy: 1,
      ),
    );

    // A write that changes no count does not emit.
    await db.updateTrackAlwaysSkip(complete.id, true);
    await pumpEventQueue();
    expect(emitted, hasLength(1));
  });

  test('track streams skip results identical to the previous one', () async {
    final playlist = await insertTestPlaylist(db);
    final other = await insertTestPlaylist(
      db,
      url: 'https://www.youtube.com/playlist?list=other',
      name: 'Other',
    );
    await insertTestTrack(db, playlistId: playlist.id);
    final elsewhere = await insertTestTrack(
      db,
      playlistId: other.id,
      videoId: 'elsewhere',
    );

    final emitted = <List<Track>>[];
    final sub = db.watchTracksForPlaylist(playlist.id).listen(emitted.add);
    addTearDown(sub.cancel);
    await pumpEventQueue();
    expect(emitted, hasLength(1));

    await db.updateTrackAlwaysSkip(elsewhere.id, true);
    await pumpEventQueue();
    expect(emitted, hasLength(1));
  });

  test('raises a playlist revision on every change to it', () async {
    final playlist = await insertTestPlaylist(db);
    final other = await insertTestPlaylist(
      db,
      url: 'https://www.youtube.com/playlist?list=other',
      name: 'Other',
    );
    final start = await db.playlistRevision(playlist.id);
    final track = await insertTestTrack(db, playlistId: playlist.id);
    final afterInsert = await db.playlistRevision(playlist.id);
    expect(afterInsert, greaterThan(start));

    await db.updateTrackAlwaysSkip(track.id, true);
    final afterUpdate = await db.playlistRevision(playlist.id);
    expect(afterUpdate, greaterThan(afterInsert));

    await db.insertSegment(
      SponsorBlockSegmentsCompanion.insert(
        trackId: track.id,
        videoId: track.videoId,
        source: 'local',
        category: 'sponsor',
        startMs: 0,
        endMs: 10,
        createdAt: DateTime(2024),
      ),
    );
    final afterSegment = await db.playlistRevision(playlist.id);
    expect(afterSegment, greaterThan(afterUpdate));

    await db.updatePlaylistFields(
      playlist.id,
      const PlaylistsCompanion(name: Value('Renamed')),
    );
    final afterRename = await db.playlistRevision(playlist.id);
    expect(afterRename, greaterThan(afterSegment));

    // The update-attempt stamp is not part of the metadata file.
    await db.markPlaylistUpdateAttempt(playlist.id, DateTime(2024));
    expect(await db.playlistRevision(playlist.id), afterRename);

    final otherBefore = await db.playlistRevision(other.id);
    await db.updateTrackAlwaysSkip(track.id, false);
    expect(await db.playlistRevision(other.id), otherBefore);

    await db.deletePlaylist(playlist.id);
    expect((await db.playlistRevisions()).containsKey(playlist.id), isFalse);
  });

  test('lists playlists in the home order, ties by id', () async {
    final a = await insertTestPlaylist(db, url: 'a', sortOrder: 2);
    final b = await insertTestPlaylist(db, url: 'b', sortOrder: 0);
    final c = await insertTestPlaylist(db, url: 'c', sortOrder: 2);
    final d = await insertTestPlaylist(db, url: 'd', sortOrder: 1);

    final expected = [b.id, d.id, a.id, c.id];
    expect((await db.getAllPlaylists()).map((p) => p.id), expected);
    expect((await db.watchAllPlaylists().first).map((p) => p.id), expected);
  });

  test('a new playlist goes to the end of the home order', () async {
    final first = await insertTestPlaylist(db, url: 'first');
    final second = await insertTestPlaylist(db, url: 'second');
    expect(first.sortOrder, 0);
    expect(second.sortOrder, 1);

    await db.setPlaylistOrder([second.id, first.id]);
    final third = await insertTestPlaylist(db, url: 'third');

    expect(third.sortOrder, 2);
    expect((await db.getAllPlaylists()).map((p) => p.id), [
      second.id,
      first.id,
      third.id,
    ]);
  });

  test('saving the home order writes only moved playlists and leaves '
      'their revisions alone', () async {
    final ids = [
      for (final url in ['a', 'b', 'c', 'd'])
        (await insertTestPlaylist(db, url: url)).id,
    ];
    await db.customStatement(
      'CREATE TEMP TABLE order_writes (playlist_id INTEGER)',
    );
    await db.customStatement(
      'CREATE TEMP TRIGGER count_order_writes AFTER UPDATE OF sort_order '
      'ON playlists BEGIN '
      'INSERT INTO order_writes VALUES (NEW.id); END',
    );
    final revisions = await db.playlistRevisions();

    // Move the last one before the second.
    await db.setPlaylistOrder([ids[0], ids[3], ids[1], ids[2]]);

    expect((await db.getAllPlaylists()).map((p) => p.id), [
      ids[0],
      ids[3],
      ids[1],
      ids[2],
    ]);
    final written =
        await db.customSelect('SELECT playlist_id FROM order_writes').get();
    expect(written.map((row) => row.read<int>('playlist_id')).toSet(), {
      ids[1],
      ids[2],
      ids[3],
    });
    expect(await db.playlistRevisions(), revisions);

    // Other changes to a playlist still count.
    await db.updatePlaylistFields(
      ids[0],
      const PlaylistsCompanion(videoQuality: Value(720)),
    );
    expect(await db.playlistRevision(ids[0]), greaterThan(revisions[ids[0]]!));
  });

  test('a track removed from YouTube leaves the queue until retried', () async {
    final playlist = await insertTestPlaylist(db);
    final pending = await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 1,
      videoId: 'gone',
      status: 'error',
    );
    final downloaded = await insertTestTrack(
      db,
      playlistId: playlist.id,
      index: 2,
      videoId: 'kept',
      status: 'complete',
      filePath: '/x/00002_kept.m4a',
      downloadedAt: DateTime(2024),
    );

    await db.markTrackRemovedFromYouTube(pending.id, 'removed');
    await db.markTrackRemovedFromYouTube(downloaded.id, 'removed');
    expect(await db.getPendingTracks(playlist.id), isEmpty);
    final gone = (await db.getTrack(pending.id))!;
    expect(gone.status, 'unavailable');
    expect(gone.unavailableReason, removedFromYouTubeReason);
    final kept = (await db.getTrack(downloaded.id))!;
    expect(kept.status, 'complete');
    expect(kept.unavailableReason, removedFromYouTubeReason);

    await db.clearRemovedFromYouTube(pending.id);
    await db.clearRemovedFromYouTube(downloaded.id);
    expect((await db.getPendingTracks(playlist.id)).map((t) => t.id), [
      pending.id,
    ]);
    expect((await db.getTrack(downloaded.id))!.status, 'complete');
    expect((await db.getTrack(downloaded.id))!.unavailableReason, isNull);
  });

  test('relinking a file keeps its download time', () async {
    final playlist = await insertTestPlaylist(db);
    final track = await insertTestTrack(
      db,
      playlistId: playlist.id,
      status: 'pending',
      downloadedAt: DateTime(2024, 3, 1),
    );
    await db.updateTrackStatus(
      track.id,
      'complete',
      filePath: '/x/a.m4a',
      keepDownloadedAt: true,
    );
    expect((await db.getTrack(track.id))!.downloadedAt, DateTime(2024, 3, 1));
  });

  test('deleting a playlist removes its tracks and segments', () async {
    final playlist = await insertTestPlaylist(db);
    final other = await insertTestPlaylist(
      db,
      url: 'https://www.youtube.com/playlist?list=other',
      name: 'Other',
    );
    final track = await insertTestTrack(db, playlistId: playlist.id);
    final kept = await insertTestTrack(
      db,
      playlistId: other.id,
      videoId: 'video-2',
    );
    await db.insertSegment(
      SponsorBlockSegmentsCompanion.insert(
        trackId: track.id,
        videoId: track.videoId,
        source: 'local',
        category: 'intro',
        startMs: 0,
        endMs: 1000,
        createdAt: DateTime(2024),
      ),
    );

    await db.deletePlaylist(playlist.id);

    expect(await db.getTrack(track.id), isNull);
    expect(await db.getSegmentsForTrack(track.id), isEmpty);
    expect(await db.getAllTracks(), [kept]);
    expect((await db.getAllPlaylists()).map((p) => p.id), [other.id]);
  });

  test('replaces SponsorBlock segments for a track', () async {
    final playlist = await insertTestPlaylist(db);
    final track = await insertTestTrack(db, playlistId: playlist.id);

    await db.replaceSponsorBlockSegments(track.id, [
      SponsorBlockSegmentsCompanion.insert(
        trackId: track.id,
        videoId: track.videoId,
        source: 'sponsorblock',
        category: 'sponsor',
        startMs: 5000,
        endMs: 7000,
        votes: const Value(3),
        createdAt: DateTime(2024),
      ),
      SponsorBlockSegmentsCompanion.insert(
        trackId: track.id,
        videoId: track.videoId,
        source: 'local',
        category: 'intro',
        startMs: 1000,
        endMs: 2000,
        createdAt: DateTime(2024),
      ),
    ]);

    var segments = await db.getSegmentsForTrack(track.id);
    expect(segments.map((segment) => segment.startMs), [1000, 5000]);

    await db.replaceSponsorBlockSegments(track.id, [
      SponsorBlockSegmentsCompanion.insert(
        trackId: track.id,
        videoId: track.videoId,
        source: 'sponsorblock',
        category: 'outro',
        startMs: 9000,
        endMs: 12000,
        createdAt: DateTime(2024),
      ),
    ]);

    segments = await db.getSegmentsForTrack(track.id);
    expect(segments, hasLength(1));
    expect(segments.single.category, 'outro');
  });

  test('remote SponsorBlock refresh preserves local overrides', () async {
    final playlist = await insertTestPlaylist(db);
    final track = await insertTestTrack(db, playlistId: playlist.id);

    await db.replaceSponsorBlockSegments(track.id, [
      SponsorBlockSegmentsCompanion.insert(
        trackId: track.id,
        videoId: track.videoId,
        source: 'sponsorblock',
        uuid: const Value('remote-1'),
        category: 'sponsor',
        startMs: 1000,
        endMs: 2000,
        createdAt: DateTime(2024),
      ),
      SponsorBlockSegmentsCompanion.insert(
        trackId: track.id,
        videoId: track.videoId,
        source: 'local',
        category: 'intro',
        startMs: 3000,
        endMs: 4000,
        createdAt: DateTime(2024),
      ),
      SponsorBlockSegmentsCompanion.insert(
        trackId: track.id,
        videoId: track.videoId,
        source: 'override',
        uuid: const Value('remote-2'),
        category: 'preview',
        startMs: 5000,
        endMs: 6000,
        createdAt: DateTime(2024),
      ),
      SponsorBlockSegmentsCompanion.insert(
        trackId: track.id,
        videoId: track.videoId,
        source: 'hidden',
        uuid: const Value('remote-3'),
        category: 'outro',
        startMs: 7000,
        endMs: 8000,
        createdAt: DateTime(2024),
      ),
    ]);

    await db.replaceRemoteSponsorBlockSegments(track.id, [
      SponsorBlockSegmentsCompanion.insert(
        trackId: track.id,
        videoId: track.videoId,
        source: 'sponsorblock',
        uuid: const Value('remote-1'),
        category: 'selfpromo',
        startMs: 10000,
        endMs: 12000,
        createdAt: DateTime(2025),
      ),
      SponsorBlockSegmentsCompanion.insert(
        trackId: track.id,
        videoId: track.videoId,
        source: 'sponsorblock',
        uuid: const Value('remote-2'),
        category: 'interaction',
        startMs: 13000,
        endMs: 14000,
        createdAt: DateTime(2025),
      ),
      SponsorBlockSegmentsCompanion.insert(
        trackId: track.id,
        videoId: track.videoId,
        source: 'sponsorblock',
        uuid: const Value('remote-3'),
        category: 'hook',
        startMs: 15000,
        endMs: 16000,
        createdAt: DateTime(2025),
      ),
      SponsorBlockSegmentsCompanion.insert(
        trackId: track.id,
        videoId: track.videoId,
        source: 'sponsorblock',
        uuid: const Value('remote-4'),
        category: 'music_offtopic',
        startMs: 17000,
        endMs: 18000,
        createdAt: DateTime(2025),
      ),
    ]);

    final byUuid = {
      for (final segment in await db.getSegmentsForTrack(track.id))
        segment.uuid ?? 'local': segment,
    };

    expect(byUuid['local']!.source, 'local');
    expect(byUuid['remote-1']!.source, 'sponsorblock');
    expect(byUuid['remote-1']!.category, 'selfpromo');
    expect(byUuid['remote-2']!.source, 'override');
    expect(byUuid['remote-2']!.category, 'preview');
    expect(byUuid['remote-3']!.source, 'hidden');
    expect(byUuid['remote-3']!.category, 'outro');
    expect(byUuid['remote-4']!.source, 'sponsorblock');
    expect(byUuid['remote-4']!.category, 'music_offtopic');
  });

  test('two tracks of one playlist cannot share an index', () async {
    final playlist = await insertTestPlaylist(db);
    final other = await insertTestPlaylist(
      db,
      url: 'https://www.youtube.com/playlist?list=other',
      name: 'Other',
    );
    await insertTestTrack(db, playlistId: playlist.id, index: 1);

    await expectLater(
      insertTestTrack(
        db,
        playlistId: playlist.id,
        index: 1,
        videoId: 'video-2',
      ),
      throwsA(isA<Exception>()),
    );
    // The same index in another playlist is fine.
    await insertTestTrack(db, playlistId: other.id, index: 1, videoId: 'v');
    expect(await db.getTotalTrackCount(playlist.id), 1);
  });

  test('partial playlist updates leave other columns untouched', () async {
    final playlist = await insertTestPlaylist(db, name: 'Original');
    final stamp = DateTime(2025, 3, 4, 5, 6);

    await db.updatePlaylistFields(
      playlist.id,
      const PlaylistsCompanion(autoUpdate: Value(false)),
    );
    await db.markPlaylistUpdated(playlist.id, stamp);

    final updated = await db.getPlaylist(playlist.id);
    expect(updated.name, 'Original');
    expect(updated.autoUpdate, isFalse);
    expect(updated.lastUpdated, stamp);
    expect(updated.outputPath, playlist.outputPath);
  });

  test('removing remote segments keeps local and curated ones', () async {
    final playlist = await insertTestPlaylist(db);
    final track = await insertTestTrack(db, playlistId: playlist.id);
    await db.replaceSponsorBlockSegments(track.id, [
      for (final source in ['sponsorblock', 'local', 'override', 'hidden'])
        SponsorBlockSegmentsCompanion.insert(
          trackId: track.id,
          videoId: track.videoId,
          source: source,
          category: 'sponsor',
          startMs: 1000,
          endMs: 2000,
          createdAt: DateTime(2024),
        ),
    ]);

    await db.deleteRemoteSegmentsForTrack(track.id);

    expect(
      (await db.getSegmentsForTrack(track.id)).map((s) => s.source).toSet(),
      {'local', 'override', 'hidden'},
    );
  });

  test('upgrading removes tracks left behind by deleted playlists', () async {
    final migrated = _openSchema10(
      [_v10Track(10, 1, 'kept', 'pending', null)],
      orphans: [
        _v10Track(20, 1, 'orphan-a', 'error', null),
        _v10Track(21, 2, 'orphan-b', 'complete', '/tmp/gone/00002_B.mp4'),
      ],
    );
    addTearDown(migrated.close);

    final tracks = await migrated.getAllTracks();
    expect(tracks.map((track) => track.videoId), ['kept']);
    final segments =
        await migrated
            .customSelect('SELECT COUNT(*) AS n FROM sponsor_block_segments')
            .getSingle();
    expect(segments.read<int>('n'), 0);
    final revisions =
        await migrated
            .customSelect('SELECT playlist_id FROM playlist_revisions')
            .get();
    expect(
      revisions.map((row) => row.read<int>('playlist_id')),
      isNot(contains(6)),
    );
  });

  // Updated: the repair now keeps the row that owns the file instead of the
  // lowest id, so the appended rows follow that order too.
  test('upgrading from schema 10 repairs duplicate indices before adding the '
      'unique index', () async {
    final migrated = _openSchema10([
      _v10Track(10, 5, 'kept', 'complete', '/tmp/list/00005_Kept.mp4'),
      _v10Track(
        11,
        5,
        'shared-file',
        'complete',
        '/tmp/list/00005_Kept.mp4',
        localReplacement: true,
      ),
      _v10Track(12, 5, 'own-file', 'complete', '/tmp/list/00005_Own.mp4'),
      _v10Track(13, 9, 'max', 'pending', null),
      _v10Track(14, 2, 'dup2a', 'pending', null),
      _v10Track(15, 2, 'dup2b', 'pending', null),
    ]);
    addTearDown(migrated.close);

    final tracks = await migrated.getTracksForPlaylist(1);
    final byVideoId = {for (final track in tracks) track.videoId: track};
    expect(tracks.map((track) => track.index).toSet(), hasLength(6));
    // Without any sign of ownership the lowest id keeps the index.
    expect(byVideoId['dup2a']!.index, 2);
    expect(byVideoId['dup2b']!.index, 10);
    // 'kept' and 'own-file' are named like their files, 'shared-file' is
    // not: it is appended last and gives up the file it shares.
    expect(byVideoId['kept']!.index, 5);
    expect(byVideoId['kept']!.status, 'complete');
    expect(byVideoId['kept']!.filePath, '/tmp/list/00005_Kept.mp4');
    expect(byVideoId['own-file']!.index, 11);
    expect(byVideoId['own-file']!.status, 'complete');
    expect(byVideoId['own-file']!.filePath, '/tmp/list/00005_Own.mp4');
    expect(byVideoId['shared-file']!.index, 12);
    expect(byVideoId['shared-file']!.status, 'pending');
    expect(byVideoId['shared-file']!.filePath, isNull);
    expect(byVideoId['shared-file']!.thumbnailPath, isNull);
    expect(byVideoId['shared-file']!.downloadedAt, isNull);
    expect(byVideoId['shared-file']!.isLocalReplacement, isFalse);
    expect(byVideoId['max']!.index, 9);
    expect(tracks.every((track) => !track.replaceRequested), isTrue);

    final indexes =
        await migrated
            .customSelect(
              "SELECT name FROM sqlite_master WHERE type = 'index' "
              "AND tbl_name = 'tracks'",
            )
            .get();
    expect(
      indexes.map((row) => row.read<String>('name')),
      contains('idx_tracks_pl_index_unique'),
    );
    await expectLater(
      insertTestTrack(migrated, playlistId: 1, index: 5, videoId: 'clash'),
      throwsA(isA<Exception>()),
    );
  });

  test('the duplicate-index repair keeps the row that got the shared file '
      'first', () async {
    // v1.3.0 moved a failing track onto a downloaded track's number and
    // the next run let it adopt that file. The adopter has the lower id but
    // was stamped later.
    final migrated = _openSchema10([
      _v10Track(
        20,
        41,
        'adopter',
        'complete',
        '/tmp/list/00041_Song.m4a',
        title: 'Adopter',
        downloadedAt: 1700005000,
      ),
      _v10Track(
        21,
        41,
        'owner',
        'complete',
        '/tmp/list/00041_Song.m4a',
        title: 'Owner',
        downloadedAt: 1700000000,
      ),
      _v10Track(22, 50, 'max', 'pending', null),
    ]);
    addTearDown(migrated.close);

    final byVideoId = {
      for (final track in await migrated.getTracksForPlaylist(1))
        track.videoId: track,
    };
    expect(byVideoId['owner']!.index, 41);
    expect(byVideoId['owner']!.status, 'complete');
    expect(byVideoId['owner']!.filePath, '/tmp/list/00041_Song.m4a');
    expect(byVideoId['adopter']!.index, 51);
    expect(byVideoId['adopter']!.status, 'pending');
    expect(byVideoId['adopter']!.filePath, isNull);
    expect(byVideoId['adopter']!.downloadedAt, isNull);
    expect(byVideoId['adopter']!.thumbnailPath, isNull);
  });

  test('an upgraded library keeps its data and counts changes', () async {
    final migrated = _openSchema10([
      _v10Track(40, 1, 'kept', 'complete', '/tmp/list/00001_Kept.m4a'),
    ]);
    addTearDown(migrated.close);

    final track = (await migrated.getTracksForPlaylist(1)).single;
    expect(track.filePath, '/tmp/list/00001_Kept.m4a');
    expect(track.videoQuality, isNull);
    expect(track.downloadedMaxHeight, isNull);
    final playlist = await migrated.getPlaylist(1);
    expect(playlist.lastUpdateAttempt, isNull);
    // The home order starts as the order by id.
    expect(playlist.sortOrder, 1);
    expect(playlist.videoQuality, isNull);
    expect(playlist.isTemporary, isFalse);
    final before = await migrated.playlistRevision(1);
    await migrated.updateTrackAlwaysSkip(track.id, true);
    final afterTrack = await migrated.playlistRevision(1);
    expect(afterTrack, greaterThan(before));

    // The recreated playlist trigger ignores only the home order.
    await migrated.setPlaylistOrder([1]);
    expect((await migrated.getPlaylist(1)).sortOrder, 0);
    expect(await migrated.playlistRevision(1), afterTrack);
    await migrated.updatePlaylistFields(
      1,
      const PlaylistsCompanion(name: Value('Renamed')),
    );
    expect(await migrated.playlistRevision(1), greaterThan(afterTrack));
  });

  test('the duplicate-index repair lets the title decide a tie', () async {
    final migrated = _openSchema10([
      _v10Track(
        30,
        3,
        'other',
        'complete',
        '/tmp/list/00003_Real Song.m4a',
        title: 'Other Song',
      ),
      _v10Track(
        31,
        3,
        'real',
        'complete',
        '/tmp/list/00003_Real Song.m4a',
        title: 'Real Song',
      ),
    ]);
    addTearDown(migrated.close);

    final byVideoId = {
      for (final track in await migrated.getTracksForPlaylist(1))
        track.videoId: track,
    };
    expect(byVideoId['real']!.index, 3);
    expect(byVideoId['real']!.filePath, '/tmp/list/00003_Real Song.m4a');
    expect(byVideoId['other']!.index, 4);
    expect(byVideoId['other']!.status, 'pending');
    expect(byVideoId['other']!.filePath, isNull);
  });

  test('matches titles with the file names they produced', () {
    expect(titleMatchesFileName('Café Olé', '/x/00001_Cafe Ole.m4a'), isTrue);
    expect(titleMatchesFileName('Real Song', '/x/00003_Real Song.m4a'), isTrue);
    expect(
      titleMatchesFileName('Other Song', '/x/00003_Real Song.m4a'),
      isFalse,
    );
  });

  test('two connections to the library file share it through WAL', () async {
    final dir = await Directory.systemTemp.createTemp('woolytube_wal');
    final file = File('${dir.path}/library.sqlite');
    // Two databases on one file is the point here (app and worker engine).
    final warned = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    addTearDown(
      () => driftRuntimeOptions.dontWarnAboutMultipleDatabases = warned,
    );
    final app = AppDatabase.forTesting(
      NativeDatabase(file, setup: (raw) => configureConnection(raw.execute)),
    );
    final worker = AppDatabase.forTesting(
      NativeDatabase(file, setup: (raw) => configureConnection(raw.execute)),
    );
    try {
      final mode = await app.customSelect('PRAGMA journal_mode').getSingle();
      expect(mode.read<String>('journal_mode'), 'wal');
      final timeout =
          await worker.customSelect('PRAGMA busy_timeout').getSingle();
      expect(timeout.data.values.single, 5000);

      expect(await app.refreshIfChangedExternally(), isFalse);
      expect(await app.refreshIfChangedExternally(), isFalse);
      await insertTestPlaylist(worker);
      expect(await app.refreshIfChangedExternally(), isTrue);
      expect(await app.getAllPlaylists(), hasLength(1));
      expect(await app.refreshIfChangedExternally(), isFalse);
    } finally {
      await app.close();
      await worker.close();
      await dir.delete(recursive: true);
    }
  });
}

/// A track row in the schema-10 table.
typedef _V10Row = List<Object?>;

_V10Row _v10Track(
  int id,
  int index,
  String videoId,
  String status,
  String? filePath, {
  String? title,
  bool localReplacement = false,
  int downloadedAt = 1700000000,
}) => [
  id,
  index,
  videoId,
  title ?? videoId,
  status,
  filePath,
  filePath == null ? null : '/tmp/list/thumb_$id.jpg',
  filePath == null ? null : downloadedAt,
  localReplacement ? 1 : 0,
];

/// A database as an app with schema 10 left it, opened by the current app.
/// [orphans] go into playlist 6, which does not exist, as older app
/// versions left them behind after deleting a playlist.
AppDatabase _openSchema10(
  List<_V10Row> tracks, {
  List<_V10Row> orphans = const [],
}) => AppDatabase.forTesting(
  NativeDatabase.memory(
    setup: (raw) {
      for (final statement in _schemaV10) {
        raw.execute(statement);
      }
      raw.execute(
        "INSERT INTO playlists (id, url, name, created_at, output_path) "
        "VALUES (1, 'https://example.com/list', 'List', 0, '/tmp/list')",
      );
      for (final (playlistId, rows) in [(1, tracks), (6, orphans)]) {
        for (final row in rows) {
          raw.execute(
            'INSERT INTO tracks (id, playlist_id, "index", video_id, '
            'title, status, file_path, thumbnail_path, downloaded_at, '
            'is_local_replacement) VALUES (?, $playlistId, ?, ?, ?, ?, ?, ?, '
            '?, ?)',
            row,
          );
        }
      }
      for (final row in orphans) {
        raw.execute(
          'INSERT INTO sponsor_block_segments (track_id, video_id, source, '
          "category, start_ms, end_ms, created_at) VALUES (?, ?, 'remote', "
          "'sponsor', 0, 1000, 0)",
          [row[0], row[2]],
        );
      }
      raw.execute('PRAGMA user_version = 10');
    },
  ),
);

/// The on-device schema as created by app versions up to schema 10.
final _schemaV10 = [
  '''CREATE TABLE playlists (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    url TEXT NOT NULL,
    name TEXT NOT NULL,
    thumbnail_url TEXT,
    thumbnail_path TEXT,
    audio_only INTEGER NOT NULL DEFAULT 0,
    auto_update INTEGER NOT NULL DEFAULT 1,
    update_frequency_hours INTEGER NOT NULL DEFAULT 24,
    include_thumbnails INTEGER NOT NULL DEFAULT 1,
    sponsor_block_enabled INTEGER NOT NULL DEFAULT 1,
    sponsor_block_categories TEXT NOT NULL
      DEFAULT '["sponsor","selfpromo","music_offtopic"]',
    sponsor_block_category_actions TEXT NOT NULL
      DEFAULT '$defaultSponsorBlockCategoryActionsJson',
    last_updated INTEGER,
    created_at INTEGER NOT NULL,
    output_path TEXT NOT NULL,
    play_chapters INTEGER
  )''',
  '''CREATE TABLE tracks (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    playlist_id INTEGER NOT NULL REFERENCES playlists (id),
    "index" INTEGER NOT NULL,
    video_id TEXT NOT NULL,
    title TEXT NOT NULL,
    thumbnail_url TEXT,
    thumbnail_path TEXT,
    file_path TEXT,
    duration_seconds INTEGER,
    status TEXT NOT NULL DEFAULT 'pending',
    unavailable_reason TEXT,
    is_local_replacement INTEGER NOT NULL DEFAULT 0,
    always_skip INTEGER NOT NULL DEFAULT 0,
    downloaded_at INTEGER,
    sponsor_block_checked_at INTEGER,
    last_error TEXT,
    chapters_json TEXT,
    chapters_enabled INTEGER
  )''',
  '''CREATE TABLE sponsor_block_segments (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    track_id INTEGER NOT NULL REFERENCES tracks (id) ON DELETE CASCADE,
    video_id TEXT NOT NULL,
    source TEXT NOT NULL,
    uuid TEXT,
    category TEXT NOT NULL,
    action_type TEXT NOT NULL DEFAULT 'skip',
    start_ms INTEGER NOT NULL,
    end_ms INTEGER NOT NULL,
    votes INTEGER,
    locked INTEGER,
    description TEXT,
    created_at INTEGER NOT NULL
  )''',
  'CREATE INDEX idx_tracks_pl_status ON tracks (playlist_id, status)',
  'CREATE INDEX idx_tracks_pl_index ON tracks (playlist_id, "index")',
];
