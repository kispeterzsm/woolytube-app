import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:woolytube/database/database.dart';
import 'package:woolytube/services/sponsorblock_categories.dart';

AppDatabase openTestDatabase() {
  return AppDatabase.forTesting(NativeDatabase.memory());
}

Future<Playlist> insertTestPlaylist(
  AppDatabase db, {
  String url = 'https://www.youtube.com/playlist?list=test',
  String name = 'Test Playlist',
  String? thumbnailUrl,
  String? thumbnailPath,
  bool audioOnly = false,
  bool autoUpdate = true,
  int updateFrequencyHours = 24,
  bool includeThumbnails = true,
  bool sponsorBlockEnabled = true,
  String sponsorBlockCategories = '["sponsor","selfpromo","music_offtopic"]',
  String sponsorBlockCategoryActions = defaultSponsorBlockCategoryActionsJson,
  DateTime? lastUpdated,
  DateTime? createdAt,
  bool? playChapters,
  String outputPath = '/tmp/woolytube-test',
  int? sortOrder,
  int? videoQuality,
  bool isTemporary = false,
  String? lyricsMode,
  bool downloadSubtitles = false,
  String? subtitleLanguages,
  bool shuffleChapters = false,
  bool? shuffle,
  bool? autoplay,
}) async {
  final id = await db.insertPlaylist(
    PlaylistsCompanion.insert(
      url: url,
      name: name,
      thumbnailUrl: Value(thumbnailUrl),
      thumbnailPath: Value(thumbnailPath),
      audioOnly: Value(audioOnly),
      autoUpdate: Value(autoUpdate),
      updateFrequencyHours: Value(updateFrequencyHours),
      includeThumbnails: Value(includeThumbnails),
      sponsorBlockEnabled: Value(sponsorBlockEnabled),
      sponsorBlockCategories: Value(sponsorBlockCategories),
      sponsorBlockCategoryActions: Value(sponsorBlockCategoryActions),
      lastUpdated: Value(lastUpdated),
      createdAt: createdAt ?? DateTime(2024),
      playChapters: Value(playChapters),
      outputPath: outputPath,
      sortOrder: sortOrder == null ? const Value.absent() : Value(sortOrder),
      videoQuality: Value(videoQuality),
      isTemporary: Value(isTemporary),
      lyricsMode: Value(lyricsMode),
      downloadSubtitles: Value(downloadSubtitles),
      subtitleLanguages: Value(subtitleLanguages),
      shuffleChapters: Value(shuffleChapters),
      shuffle: Value(shuffle),
      autoplay: Value(autoplay),
    ),
  );
  return db.getPlaylist(id);
}

Future<Track> insertTestTrack(
  AppDatabase db, {
  required int playlistId,
  int index = 1,
  String videoId = 'video-1',
  String title = 'Track 1',
  String? thumbnailUrl,
  String? thumbnailPath,
  String? filePath,
  int? durationSeconds,
  String status = 'pending',
  String? unavailableReason,
  bool isLocalReplacement = false,
  bool alwaysSkip = false,
  DateTime? downloadedAt,
  DateTime? sponsorBlockCheckedAt,
  String? lastError,
  bool replaceRequested = false,
  String? chaptersJson,
  bool? chaptersEnabled,
  int? videoQuality,
  int? downloadedMaxHeight,
  String? labelUids,
}) async {
  final id = await db.insertTrack(
    TracksCompanion.insert(
      playlistId: playlistId,
      index: index,
      videoId: videoId,
      title: title,
      thumbnailUrl: Value(thumbnailUrl),
      thumbnailPath: Value(thumbnailPath),
      filePath: Value(filePath),
      durationSeconds: Value(durationSeconds),
      status: Value(status),
      unavailableReason: Value(unavailableReason),
      isLocalReplacement: Value(isLocalReplacement),
      alwaysSkip: Value(alwaysSkip),
      downloadedAt: Value(downloadedAt),
      sponsorBlockCheckedAt: Value(sponsorBlockCheckedAt),
      lastError: Value(lastError),
      replaceRequested: Value(replaceRequested),
      chaptersJson: Value(chaptersJson),
      chaptersEnabled: Value(chaptersEnabled),
      videoQuality: Value(videoQuality),
      downloadedMaxHeight: Value(downloadedMaxHeight),
      labelUids: Value(labelUids),
    ),
  );
  return (await db.getTracksForPlaylist(
    playlistId,
  )).singleWhere((track) => track.id == id);
}

/// Removes what schema 21 added (the labels table with its index and
/// triggers, and `tracks.label_uids`), so a current database looks like an
/// older one. Call it before dropping columns the label triggers read.
Future<void> removeLabelSchema(AppDatabase db) async {
  await db.customStatement('DROP TABLE labels');
  await db.customStatement('ALTER TABLE tracks DROP COLUMN label_uids');
}

/// Removes what schema 22 added (`playlists.shuffle` and
/// `playlists.autoplay`), with the playlist trigger remade without them, so
/// a current database looks like an older one. Call it first: older
/// schemas' steps drop columns and the trigger after it.
Future<void> removePlaylistModesSchema(AppDatabase db) async {
  final trigger = (await db
          .customSelect(
            'SELECT sql FROM sqlite_master '
            "WHERE name = 'trg_rev_playlists_update'",
          )
          .getSingle())
      .read<String>('sql');
  await db.customStatement('DROP TRIGGER trg_rev_playlists_update');
  await db.customStatement('ALTER TABLE playlists DROP COLUMN shuffle');
  await db.customStatement('ALTER TABLE playlists DROP COLUMN autoplay');
  await db.customStatement(trigger.replaceAll(', "shuffle", "autoplay"', ''));
}
