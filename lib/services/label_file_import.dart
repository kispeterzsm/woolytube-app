import 'dart:convert';

import '../database/database.dart';
import 'chapters.dart';
import 'label_service.dart';
import 'labels.dart';

/// The `format` of a labels file ("Import labels from file").
const labelFileFormat = 'woolytube-labels';

/// The newest labels file version this app reads.
const labelFileVersion = 1;

/// The biggest file taken as a labels file. A real one is well under 1 MB.
const labelFileMaxBytes = 20 * 1024 * 1024;

/// How far (in ms) a chapter may start from where the file says, when it
/// is found by its start and title because its id changed.
const _chapterStartToleranceMs = 500;

/// A labels file that cannot be imported at all, with a message for the
/// owner.
class LabelFileException implements Exception {
  const LabelFileException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A label a labels file lists.
class LabelFileLabel {
  const LabelFileLabel({required this.name, required this.color});

  /// Trimmed.
  final String name;

  /// ARGB.
  final int color;
}

/// One entry of a labels file: labels for a file, or for one chapter of
/// it.
class LabelFileItem {
  const LabelFileItem({
    required this.index,
    required this.playlist,
    required this.videoId,
    this.trackTitle,
    this.chapterId,
    this.chapterStartMs,
    this.chapterTitle,
    required this.labels,
  });

  /// Where it is in the file's `items` (from 0).
  final int index;

  /// The playlist's name.
  final String playlist;
  final String videoId;
  final String? trackTitle;

  /// The chapter's id (`MediaChapter.id`); null for a file entry, or when
  /// only the start and title say which chapter it is.
  final String? chapterId;
  final int? chapterStartMs;
  final String? chapterTitle;

  /// Label names as written.
  final List<String> labels;

  bool get isChapter => chapterId != null || chapterStartMs != null;

  String get displayTitle => chapterTitle ?? trackTitle ?? videoId;
}

/// Why an entry of a labels file was skipped.
enum LabelFileMiss {
  incomplete('Incomplete entry'),
  playlist('No playlist with this name'),
  file('Not in this playlist'),
  chapter('Chapter not found: the chapters changed'),
  ambiguousChapter('Several chapters match');

  const LabelFileMiss(this.text);

  /// For the owner.
  final String text;
}

/// An entry of a labels file that labels nothing.
class LabelFileSkip {
  const LabelFileSkip({
    required this.playlist,
    required this.title,
    required this.reason,
  });

  final String playlist;
  final String title;
  final LabelFileMiss reason;
}

/// A labels file (`format: woolytube-labels`): labels by name with their
/// colors, and the files and chapters that get them. It has no uids, so
/// it can be written by hand or by another tool.
class LabelFile {
  const LabelFile({
    required this.labels,
    required this.items,
    this.incomplete = const [],
  });

  /// Each name once (case ignored), in the file's order.
  final List<LabelFileLabel> labels;

  /// The complete entries, in the file's order.
  final List<LabelFileItem> items;

  /// Entries missing something they need; they are skipped.
  final List<LabelFileSkip> incomplete;

  /// Reads a labels file. Throws [LabelFileException] when the file as a
  /// whole cannot be used; a single bad entry only goes to [incomplete].
  static LabelFile parse(String text) {
    final Object? json;
    try {
      json = jsonDecode(text.startsWith('﻿') ? text.substring(1) : text);
    } on FormatException {
      throw const LabelFileException(
        'This is not a labels file: it could not be read.',
      );
    }
    if (json is! Map) {
      throw const LabelFileException(
        'This is not a labels file: it could not be read.',
      );
    }
    if (json['format'] != labelFileFormat) {
      throw const LabelFileException('This is not a WoolyTube labels file.');
    }
    final version = json['version'];
    if (version is! int || version < 1) {
      throw const LabelFileException('This is not a WoolyTube labels file.');
    }
    if (version > labelFileVersion) {
      throw LabelFileException(
        'This labels file needs a newer WoolyTube (file version $version).',
      );
    }
    final rawLabels = json['labels'];
    final rawItems = json['items'];
    if (rawLabels is! List) {
      throw const LabelFileException(
        'This labels file is damaged: "labels" is missing.',
      );
    }
    if (rawItems is! List) {
      throw const LabelFileException(
        'This labels file is damaged: "items" is missing.',
      );
    }

    final labels = <LabelFileLabel>[];
    final keys = <String>{};
    for (var i = 0; i < rawLabels.length; i++) {
      final entry = rawLabels[i];
      final name = entry is Map ? entry['name'] : null;
      final trimmed = name is String ? name.trim() : '';
      if (trimmed.isEmpty) {
        throw LabelFileException('Label ${i + 1} in the file has no name.');
      }
      if (trimmed.length > LabelService.maxNameLength) {
        throw LabelFileException(
          'The label "$trimmed" is longer than '
          '${LabelService.maxNameLength} characters.',
        );
      }
      // The first of two labels with the same name wins.
      if (!keys.add(labelNameKey(trimmed))) continue;
      labels.add(
        LabelFileLabel(
          name: trimmed,
          color: parseLabelColor((entry as Map)['color']) ?? defaultLabelColor,
        ),
      );
    }

    final items = <LabelFileItem>[];
    final incomplete = <LabelFileSkip>[];
    for (var i = 0; i < rawItems.length; i++) {
      final entry = rawItems[i];
      final item = _item(i, entry);
      if (item == null) {
        String? text(Object? key) {
          if (entry is! Map) return null;
          final value = entry[key];
          return value is String && value.trim().isNotEmpty ? value : null;
        }

        incomplete.add(
          LabelFileSkip(
            playlist: text('playlist') ?? '',
            title: text('trackTitle') ?? text('videoId') ?? '(entry ${i + 1})',
            reason: LabelFileMiss.incomplete,
          ),
        );
        continue;
      }
      for (final name in item.labels) {
        if (!keys.contains(labelNameKey(name))) {
          throw LabelFileException(
            'Entry ${i + 1} uses the label "$name", which the file does not '
            'list.',
          );
        }
      }
      items.add(item);
    }
    return LabelFile(labels: labels, items: items, incomplete: incomplete);
  }

  /// Entry [index], or null when it lacks something it needs.
  static LabelFileItem? _item(int index, Object? entry) {
    if (entry is! Map) return null;
    final playlist = entry['playlist'];
    final videoId = entry['videoId'];
    final labels = entry['labels'];
    if (playlist is! String || playlist.trim().isEmpty) return null;
    if (videoId is! String || videoId.trim().isEmpty) return null;
    if (labels is! List ||
        labels.isEmpty ||
        labels.any((l) => l is! String || l.trim().isEmpty)) {
      return null;
    }
    final chapterId = entry['chapterId'];
    final chapterStart = entry['chapterStart'];
    final chapterTitle = entry['chapterTitle'];
    final trackTitle = entry['trackTitle'];
    final id = chapterId is String && chapterId.isNotEmpty ? chapterId : null;
    final isChapter =
        chapterId != null || chapterStart != null || chapterTitle != null;
    if (isChapter &&
        id == null &&
        (chapterStart is! num || chapterTitle is! String)) {
      return null;
    }
    return LabelFileItem(
      index: index,
      playlist: playlist,
      videoId: videoId,
      trackTitle: trackTitle is String ? trackTitle : null,
      chapterId: id,
      chapterStartMs:
          chapterStart is num ? (chapterStart * 1000).round() : null,
      chapterTitle: chapterTitle is String ? chapterTitle : null,
      labels: List.unmodifiable(labels.cast<String>()),
    );
  }
}

/// The playlists a labels file means by [name]: those with exactly that
/// name, else those whose name differs only in case and surrounding
/// spaces. Several are all meant: each has the named file.
List<Playlist> labelFilePlaylists(String name, Iterable<Playlist> playlists) {
  final exact = [
    for (final playlist in playlists)
      if (playlist.name == name) playlist,
  ];
  if (exact.isNotEmpty) return exact;
  final key = name.trim().toLowerCase();
  return [
    for (final playlist in playlists)
      if (playlist.name.trim().toLowerCase() == key) playlist,
  ];
}

/// What importing a labels file would do.
class LabelFilePlan {
  const LabelFilePlan({
    this.newLabels = const [],
    this.reusedLabels = const [],
    this.fileTargets = const {},
    this.chapterTargets = const {},
    this.files = 0,
    this.filesAlready = 0,
    this.chapters = 0,
    this.chaptersAlready = 0,
    this.skipped = const [],
  });

  /// Labels to make, in the file's order.
  final List<LabelFileLabel> newLabels;

  /// Labels in use here that the file names (case ignored); their names
  /// and colors stay as they are.
  final List<Label> reusedLabels;

  /// Label name keys ([labelNameKey]) to put on each file, by track id.
  final Map<int, Set<String>> fileTargets;

  /// Label name keys to put on each chapter, by track id, then by the id
  /// the chapter has here.
  final Map<int, Map<String, Set<String>>> chapterTargets;

  /// How many files and chapters the file labels, and how many of them
  /// already carry every one of their labels.
  final int files;
  final int filesAlready;
  final int chapters;
  final int chaptersAlready;

  /// Entries that label nothing: the incomplete ones first, then the
  /// others in the file's order.
  final List<LabelFileSkip> skipped;

  bool get hasChanges =>
      newLabels.isNotEmpty ||
      files > filesAlready ||
      chapters > chaptersAlready;
}

/// What importing a labels file did.
class LabelFileResult {
  const LabelFileResult({
    this.labelsCreated = 0,
    this.filesLabelled = 0,
    this.chaptersLabelled = 0,
    this.alreadyLabelled = 0,
    this.skipped = const [],
  });

  final int labelsCreated;

  /// Files and chapters that got at least one label.
  final int filesLabelled;
  final int chaptersLabelled;

  /// Files and chapters that already had all their labels.
  final int alreadyLabelled;
  final List<LabelFileSkip> skipped;
}

/// Matches [file] with the library: [playlists], the tracks of (at least)
/// the playlists the file names in [tracksByPlaylist], and the [labels] in
/// use in the owner's order.
///
/// A file entry labels every track with its videoId in the named
/// playlists. A chapter entry labels the chapter the track currently shows
/// with its id; when the id is gone (the chapters were fetched again,
/// recognized again or edited), the one chapter that starts within half a
/// second of it and has the same title. Several such chapters, or none,
/// skip the entry: it is never guessed.
LabelFilePlan planLabelFile(
  LabelFile file, {
  required List<Playlist> playlists,
  required Map<int, List<Track>> tracksByPlaylist,
  required List<Label> labels,
}) {
  final existing = <String, Label>{};
  for (final label in labels) {
    existing.putIfAbsent(labelNameKey(label.name), () => label);
  }
  final newLabels = <LabelFileLabel>[];
  final reusedLabels = <Label>[];
  for (final label in file.labels) {
    final here = existing[labelNameKey(label.name)];
    if (here != null) {
      reusedLabels.add(here);
    } else {
      newLabels.add(label);
    }
  }

  final fileTargets = <int, Set<String>>{};
  final chapterTargets = <int, Map<String, Set<String>>>{};
  final tracksById = <int, Track>{};
  final chapterData = <int, ChapterData>{};
  final playlistsByName = <String, List<Playlist>>{};
  final skipped = [...file.incomplete];

  for (final item in file.items) {
    void skip(LabelFileMiss reason) => skipped.add(
      LabelFileSkip(
        playlist: item.playlist,
        title: item.displayTitle,
        reason: reason,
      ),
    );

    final matched = playlistsByName.putIfAbsent(
      item.playlist,
      () => labelFilePlaylists(item.playlist, playlists),
    );
    if (matched.isEmpty) {
      skip(LabelFileMiss.playlist);
      continue;
    }
    final tracks = [
      for (final playlist in matched)
        for (final track in tracksByPlaylist[playlist.id] ?? const <Track>[])
          if (track.videoId == item.videoId) track,
    ];
    if (tracks.isEmpty) {
      skip(LabelFileMiss.file);
      continue;
    }
    final keys = {for (final name in item.labels) labelNameKey(name)};
    if (!item.isChapter) {
      for (final track in tracks) {
        tracksById[track.id] = track;
        fileTargets.putIfAbsent(track.id, () => {}).addAll(keys);
      }
      continue;
    }

    LabelFileMiss? miss;
    var found = false;
    for (final track in tracks) {
      final data = chapterData.putIfAbsent(
        track.id,
        () => ChapterData.decode(track.chaptersJson),
      );
      final active = data.active;
      String? chapterId;
      if (item.chapterId != null &&
          active.any((chapter) => chapter.id == item.chapterId)) {
        chapterId = item.chapterId;
      } else if (item.chapterStartMs != null && item.chapterTitle != null) {
        final title = _normTitle(item.chapterTitle!);
        final candidates = [
          for (final chapter in active)
            if ((chapter.startMs - item.chapterStartMs!).abs() <=
                    _chapterStartToleranceMs &&
                _normTitle(chapter.title) == title)
              chapter,
        ];
        if (candidates.length == 1) {
          chapterId = candidates.single.id;
        } else if (candidates.length > 1) {
          miss = LabelFileMiss.ambiguousChapter;
        }
      }
      if (chapterId == null) {
        miss ??= LabelFileMiss.chapter;
        continue;
      }
      found = true;
      tracksById[track.id] = track;
      chapterTargets
          .putIfAbsent(track.id, () => {})
          .putIfAbsent(chapterId, () => {})
          .addAll(keys);
    }
    if (!found) skip(miss ?? LabelFileMiss.chapter);
  }

  /// Whether [carried] already has every label of [keys].
  bool carries(List<String> carried, Set<String> keys) => keys.every((key) {
    final label = existing[key];
    return label != null && carried.contains(label.uid);
  });

  var filesAlready = 0;
  for (final entry in fileTargets.entries) {
    final track = tracksById[entry.key]!;
    if (carries(decodeLabelUids(track.labelUids), entry.value)) {
      filesAlready++;
    }
  }
  var chapters = 0;
  var chaptersAlready = 0;
  for (final entry in chapterTargets.entries) {
    final data = chapterData[entry.key]!;
    for (final chapter in entry.value.entries) {
      chapters++;
      if (carries(data.labelsOf(chapter.key), chapter.value)) {
        chaptersAlready++;
      }
    }
  }

  return LabelFilePlan(
    newLabels: newLabels,
    reusedLabels: reusedLabels,
    fileTargets: fileTargets,
    chapterTargets: chapterTargets,
    files: fileTargets.length,
    filesAlready: filesAlready,
    chapters: chapters,
    chaptersAlready: chaptersAlready,
    skipped: skipped,
  );
}

/// A chapter title as compared with the file's: case and runs of spaces do
/// not matter.
String _normTitle(String title) =>
    title.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
