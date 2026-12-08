import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:woolytube/database/database.dart';
import 'package:woolytube/services/chapter_playback.dart';
import 'package:woolytube/services/playback_modes.dart';
import 'package:woolytube/services/playback_service.dart';
import 'package:woolytube/services/playback_settings_store.dart';

import '../helpers/test_database.dart';
import 'playback_fakes.dart';

/// Shuffle and autoplay remembered per playlist (Settings > "Shuffle and
/// autoplay"), or the same for all playlists.
void main() {
  group('playlistModes', () {
    late AppDatabase db;

    setUp(() => db = openTestDatabase());
    tearDown(() => db.close());

    test('a playlist\'s own values win over the shared ones', () async {
      const shared = PlaybackModes(shuffle: true, autoplay: false);
      final own = await insertTestPlaylist(db, shuffle: false, autoplay: true);
      final half = await insertTestPlaylist(
        db,
        url: 'https://www.youtube.com/playlist?list=half',
        shuffle: false,
      );
      final none = await insertTestPlaylist(
        db,
        url: 'https://www.youtube.com/playlist?list=none',
      );
      expect(
        playlistModes(own, shared, perPlaylist: true),
        const PlaybackModes(shuffle: false, autoplay: true),
      );
      // What it never chose is the shared value.
      expect(
        playlistModes(half, shared, perPlaylist: true),
        const PlaybackModes(shuffle: false, autoplay: false),
      );
      expect(playlistModes(none, shared, perPlaylist: true), shared);
      expect(playlistModes(null, shared, perPlaylist: true), shared);
      // "Same for all playlists" ignores what playlists remembered.
      expect(playlistModes(own, shared, perPlaylist: false), shared);
    });

    test('defaults and copyWith', () {
      const modes = PlaybackModes();
      expect(modes.shuffle, isFalse);
      expect(modes.autoplay, isTrue);
      expect(
        modes.copyWith(shuffle: true),
        const PlaybackModes(shuffle: true, autoplay: true),
      );
      expect(modes.copyWith(autoplay: false).shuffle, isFalse);
    });
  });

  group('the player', () {
    late AppDatabase db;
    late Directory dir;
    late Playlist a;
    late Playlist b;
    late FakeAudioSession session;
    late MemoryPlaybackSettingsStore store;
    late PlaybackService playback;
    late List<Track> aTracks;
    late List<Track> bTracks;
    var nextIndex = 1;

    Future<Track> addTrack(
      Playlist playlist,
      String name, {
      String status = 'complete',
    }) async {
      final path = '${dir.path}/$name.m4a';
      await File(path).writeAsString(name);
      return insertTestTrack(
        db,
        playlistId: playlist.id,
        index: nextIndex++,
        videoId: name,
        title: name,
        status: status,
        filePath: path,
        durationSeconds: 60,
      );
    }

    Future<void> settle([int ms = 30]) =>
        Future<void>.delayed(Duration(milliseconds: ms));

    Future<PlaybackService> createPlayback() async {
      final service = PlaybackService(
        db,
        player: FakePlayer(),
        settingsStore: store,
      );
      await service.initializeAudioFocus(
        pauseOnAudioInterruption: true,
        audioSession: session,
      );
      await settle();
      return service;
    }

    Future<Playlist> row(Playlist playlist) => db.getPlaylist(playlist.id);

    setUp(() async {
      db = openTestDatabase();
      dir = await Directory.systemTemp.createTemp('woolytube-modes-');
      nextIndex = 1;
      a = await insertTestPlaylist(db, name: 'A');
      b = await insertTestPlaylist(
        db,
        url: 'https://www.youtube.com/playlist?list=b',
        name: 'B',
      );
      aTracks = [await addTrack(a, 'a0'), await addTrack(a, 'a1')];
      bTracks = [await addTrack(b, 'b0'), await addTrack(b, 'b1')];
      session = FakeAudioSession();
      store = MemoryPlaybackSettingsStore();
      playback = await createPlayback();
    });

    tearDown(() async {
      await playback.dispose();
      await session.dispose();
      await db.close();
      await dir.delete(recursive: true);
    });

    test('each playlist keeps the switches last used in it', () async {
      expect(playback.modesPerPlaylist, isTrue, reason: 'the default');
      await playback.playTrack(aTracks[0], aTracks);
      expect(playback.queuePlaylistId, a.id);
      playback.setShuffleEnabled(true);
      playback.setAutoplayEnabled(false);
      await settle();
      expect((await row(a)).shuffle, isTrue);
      expect((await row(a)).autoplay, isFalse);
      // The shared values are left alone.
      expect(store.preferences.shuffle, isNull);
      expect(store.preferences.autoplay, isNull);
      expect(playback.sharedModes, const PlaybackModes());

      // B never chose: it plays with the shared values.
      await playback.playTrack(bTracks[0], bTracks);
      expect(playback.queuePlaylistId, b.id);
      expect(playback.shuffleEnabled, isFalse);
      expect(playback.autoplayEnabled, isTrue);
      expect((await row(b)).shuffle, isNull);

      // Back in A, its own come back.
      await playback.playTrack(aTracks[1], aTracks);
      expect(playback.shuffleEnabled, isTrue);
      expect(playback.autoplayEnabled, isFalse);
    });

    test('a playlist that never chose inherits the shared values', () async {
      store.preferences = const PlaybackPreferences(
        shuffle: true,
        autoplay: false,
      );
      await playback.dispose();
      playback = await createPlayback();
      expect(
        playback.sharedModes,
        const PlaybackModes(shuffle: true, autoplay: false),
      );
      await playback.playTrack(aTracks[0], aTracks);
      expect(playback.shuffleEnabled, isTrue);
      expect(playback.autoplayEnabled, isFalse);

      // One that chose keeps its own.
      await db.updatePlaylistFields(
        b.id,
        const PlaylistsCompanion(shuffle: Value(false)),
      );
      await playback.playTrack(bTracks[0], bTracks);
      expect(playback.shuffleEnabled, isFalse);
      expect(playback.autoplayEnabled, isFalse, reason: 'still inherited');
    });

    test('a queue mixing playlists uses and saves the shared values', () async {
      await db.updatePlaylistFields(
        a.id,
        const PlaylistsCompanion(shuffle: Value(true)),
      );
      await playback.playEntries([
        QueueEntry(aTracks[0]),
        QueueEntry(bTracks[0]),
      ]);
      expect(playback.queuePlaylistId, isNull);
      expect(playback.shuffleEnabled, isFalse);

      playback.setAutoplayEnabled(false);
      await settle();
      expect(store.preferences.autoplay, isFalse);
      expect(playback.sharedModes.autoplay, isFalse);
      expect((await row(a)).autoplay, isNull);
      expect((await row(b)).autoplay, isNull);
    });

    test('search results from one playlist use that playlist', () async {
      await db.updatePlaylistFields(
        b.id,
        const PlaylistsCompanion(autoplay: Value(false)),
      );
      await playback.playEntries([QueueEntry(bTracks[1])]);
      expect(playback.queuePlaylistId, b.id);
      expect(playback.autoplayEnabled, isFalse);

      // A flip then saves to that playlist, not to the shared values.
      playback.setAutoplayEnabled(true);
      await settle();
      expect((await row(b)).autoplay, isTrue);
      expect(store.preferences.autoplay, isNull);
    });

    test('Up next from another playlist does not change the queue\'s '
        'playlist', () async {
      await playback.playTrack(aTracks[0], aTracks);
      expect(await playback.addToUpNextQueue(bTracks[0]), isTrue);
      await playback.nextFile();
      expect(playback.currentTrack!.id, bTracks[0].id);
      expect(playback.queuePlaylistId, a.id);

      playback.setShuffleEnabled(true);
      await settle();
      expect((await row(a)).shuffle, isTrue);
      expect((await row(b)).shuffle, isNull);
    });

    test('"Same for all playlists" uses and saves the shared values', () async {
      await db.updatePlaylistFields(
        a.id,
        const PlaylistsCompanion(shuffle: Value(true), autoplay: Value(false)),
      );
      await playback.playTrack(aTracks[0], aTracks);
      expect(playback.shuffleEnabled, isTrue);

      await playback.setModesPerPlaylist(false);
      expect(store.preferences.modesPerPlaylist, isFalse);
      expect(playback.shuffleEnabled, isFalse);
      expect(playback.autoplayEnabled, isTrue);
      // Shuffle off puts the rest back in playlist order.
      expect(playback.queue.map((t) => t.id), aTracks.map((t) => t.id));

      playback.setAutoplayEnabled(false);
      await settle();
      expect(store.preferences.autoplay, isFalse);
      expect((await row(a)).autoplay, isFalse, reason: 'unchanged');
      await db.updatePlaylistFields(
        a.id,
        const PlaylistsCompanion(autoplay: Value(true)),
      );

      // Like before the setting: the switch carries over to B.
      await playback.playTrack(bTracks[0], bTracks);
      expect(playback.autoplayEnabled, isFalse);
      expect((await row(b)).autoplay, isNull);
      await playback.playTrack(aTracks[0], aTracks);
      expect(playback.shuffleEnabled, isFalse);
      expect(playback.autoplayEnabled, isFalse);

      // Back to per playlist: A's own apply at once.
      await playback.setModesPerPlaylist(true);
      expect(store.preferences.modesPerPlaylist, isTrue);
      expect(playback.shuffleEnabled, isTrue);
      expect(playback.autoplayEnabled, isTrue);
    });

    test('the setting is remembered across restarts', () async {
      await playback.setModesPerPlaylist(false);
      await playback.dispose();
      playback = await createPlayback();
      expect(playback.modesPerPlaylist, isFalse);
    });

    test('a playlist page changes only its own playlist', () async {
      await playback.playTrack(aTracks[0], aTracks);
      await playback.setPlaylistShuffle(b.id, true);
      await playback.setPlaylistAutoplay(b.id, false);
      expect((await row(b)).shuffle, isTrue);
      expect((await row(b)).autoplay, isFalse);
      expect(playback.shuffleEnabled, isFalse);
      expect(playback.autoplayEnabled, isTrue);
      expect((await row(a)).shuffle, isNull);

      // The playing playlist's page is the player's own switch.
      await playback.setPlaylistShuffle(a.id, true);
      expect(playback.shuffleEnabled, isTrue);
      await settle();
      expect((await row(a)).shuffle, isTrue);

      // With "Same for all playlists" it is the player's switch everywhere.
      await playback.setModesPerPlaylist(false);
      await playback.setPlaylistAutoplay(b.id, false);
      expect(playback.autoplayEnabled, isFalse);
      await settle();
      expect(store.preferences.autoplay, isFalse);
    });

    test('the last song comes back with its playlist\'s values', () async {
      await db.updatePlaylistFields(
        a.id,
        const PlaylistsCompanion(shuffle: Value(true)),
      );
      store.preferences = PlaybackPreferences(
        shuffle: false,
        session: PlaybackSession(playlistId: a.id, trackId: aTracks[1].id),
      );
      await playback.dispose();
      playback = await createPlayback();
      expect(playback.currentTrack!.id, aTracks[1].id);
      expect(playback.queuePlaylistId, a.id);
      expect(playback.shuffleEnabled, isTrue);
      expect(playback.sharedModes.shuffle, isFalse);
    });

    test('stop goes back to the shared values', () async {
      await db.updatePlaylistFields(
        a.id,
        const PlaylistsCompanion(shuffle: Value(true)),
      );
      await playback.playTrack(aTracks[0], aTracks);
      expect(playback.shuffleEnabled, isTrue);
      await playback.stop();
      expect(playback.queuePlaylistId, isNull);
      expect(playback.shuffleEnabled, isFalse);

      // Up next started from idle uses the shared values too.
      playback.setShuffleEnabled(true);
      await settle();
      expect(store.preferences.shuffle, isTrue);
    });

    test('deleting the queue\'s playlist forgets it', () async {
      await db.updatePlaylistFields(
        a.id,
        const PlaylistsCompanion(shuffle: Value(true), autoplay: Value(false)),
      );
      await playback.playTrack(aTracks[0], aTracks);
      expect(playback.shuffleEnabled, isTrue);
      expect(playback.autoplayEnabled, isFalse);
      await playback.addToUpNextQueue(bTracks[0]);
      await playback.nextFile();
      expect(playback.currentTrack!.id, bTracks[0].id);

      await playback.playlistRemoved(a.id);
      expect(playback.currentTrack!.id, bTracks[0].id);
      expect(playback.queuePlaylistId, isNull);
      expect(
        playback.shuffleEnabled,
        isFalse,
        reason: 'the shared values, like after stop',
      );
      expect(
        playback.autoplayEnabled,
        isTrue,
        reason: 'the shared values, like after stop',
      );
      playback.setShuffleEnabled(true);
      await settle();
      expect(store.preferences.shuffle, isTrue);
      expect((await row(a)).shuffle, isTrue, reason: 'unchanged');
      expect((await row(a)).autoplay, isFalse, reason: 'unchanged');
    });

    test('a refused start keeps the queue\'s playlist and values', () async {
      await db.updatePlaylistFields(
        b.id,
        const PlaylistsCompanion(shuffle: Value(true)),
      );
      await playback.playTrack(aTracks[0], aTracks);
      final pending = await addTrack(b, 'b2', status: 'pending');
      final messages = <String>[];
      final sub = playback.messages.listen(messages.add);
      addTearDown(sub.cancel);

      await playback.playTrack(pending, [...bTracks, pending]);
      await settle();
      expect(messages.single, contains("can't be played right now"));
      expect(playback.queuePlaylistId, a.id);
      expect(playback.shuffleEnabled, isFalse);
      expect(playback.currentTrack!.id, aTracks[0].id);
    });

    test('a settings restore changes the shared values only', () async {
      await db.updatePlaylistFields(
        a.id,
        const PlaylistsCompanion(shuffle: Value(false), autoplay: Value(true)),
      );
      await playback.playTrack(aTracks[0], aTracks);
      store.preferences = const PlaybackPreferences(
        shuffle: true,
        autoplay: false,
        modesPerPlaylist: true,
      );
      await playback.applyRememberedOptions();
      await settle();
      expect(
        playback.sharedModes,
        const PlaybackModes(shuffle: true, autoplay: false),
      );
      expect(playback.shuffleEnabled, isFalse);
      expect(playback.autoplayEnabled, isTrue);
      expect((await row(a)).shuffle, isFalse);
      expect((await row(a)).autoplay, isTrue);

      // A restored "Same for all playlists" applies at once.
      store.preferences = const PlaybackPreferences(modesPerPlaylist: false);
      await playback.applyRememberedOptions();
      expect(playback.modesPerPlaylist, isFalse);
      expect(playback.shuffleEnabled, isTrue);
      expect(playback.autoplayEnabled, isFalse);
    });
  });
}
