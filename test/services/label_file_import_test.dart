import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:woolytube/database/database.dart';
import 'package:woolytube/services/chapters.dart';
import 'package:woolytube/services/label_file_import.dart';
import 'package:woolytube/services/label_service.dart';
import 'package:woolytube/services/labels.dart';

import '../helpers/test_database.dart';

const _deletedUid = '99999999-2222-4333-8444-555555555555';

/// A labels file with [labels] (name, color) and [items].
String labelFile(
  List<(String, String)> labels,
  List<Object?> items, {
  Object? version = 1,
}) => jsonEncode({
  'format': labelFileFormat,
  'version': version,
  'labels': [
    for (final (name, color) in labels) {'name': name, 'color': color},
  ],
  'items': items,
});

Map<String, Object?> fileItem(
  String playlist,
  String videoId,
  List<String> labels,
) => {
  'playlist': playlist,
  'videoId': videoId,
  'trackTitle': 'Title of $videoId',
  'labels': labels,
};

Map<String, Object?> chapterItem(
  String playlist,
  String videoId,
  List<String> labels, {
  String? id,
  required double start,
  required String title,
}) => {
  'playlist': playlist,
  'videoId': videoId,
  if (id != null) 'chapterId': id,
  'chapterStart': start,
  'chapterTitle': title,
  'trackTitle': 'Title of $videoId',
  'labels': labels,
};

MediaChapter chapter(String id, String title, int startMs, {int? endMs}) =>
    MediaChapter(
      id: id,
      title: title,
      startMs: startMs,
      endMs: endMs ?? startMs + 1000,
    );

void main() {
  late AppDatabase db;
  late LabelService labels;
  late DateTime now;

  setUp(() {
    db = openTestDatabase();
    now = DateTime.utc(2026, 12, 8, 12);
    labels = LabelService(db, clock: () => now);
  });

  tearDown(() => db.close());

  Future<Track> fresh(Track track) async => (await db.getTrack(track.id))!;

  Future<Map<String, String>> uidsByName() async => {
    for (final label in await labels.labels()) label.name: label.uid,
  };

  Future<LabelFileResult> import(String text) =>
      labels.importLabelFile(LabelFile.parse(text));

  group('reading the file', () {
    void rejects(String text, Matcher message) => expect(
      () => LabelFile.parse(text),
      throwsA(
        isA<LabelFileException>().having((e) => e.message, 'message', message),
      ),
    );

    test('refuses what is not a labels file of this version', () {
      rejects(
        'not json',
        equals(
          'This is not a labels file: it could not be '
          'read.',
        ),
      );
      rejects('[1, 2]', contains('could not be read'));
      rejects(
        jsonEncode({
          'format': 'other',
          'version': 1,
          'labels': [],
          'items': [],
        }),
        equals('This is not a WoolyTube labels file.'),
      );
      rejects(
        labelFile([], [], version: 2),
        equals('This labels file needs a newer WoolyTube (file version 2).'),
      );
      rejects(
        labelFile([], [], version: '1'),
        equals('This is not a WoolyTube labels file.'),
      );
      rejects(
        labelFile([], [], version: 0),
        equals('This is not a WoolyTube labels file.'),
      );
      rejects(
        jsonEncode({'format': labelFileFormat, 'version': 1, 'labels': []}),
        equals('This labels file is damaged: "items" is missing.'),
      );
      rejects(
        jsonEncode({'format': labelFileFormat, 'version': 1, 'items': []}),
        equals('This labels file is damaged: "labels" is missing.'),
      );
    });

    test('refuses bad labels and entries with labels it does not list', () {
      rejects(
        labelFile([('Rock', '#e57373'), ('  ', '#e57373')], []),
        equals('Label 2 in the file has no name.'),
      );
      rejects(
        labelFile([('x' * 41, '#e57373')], []),
        equals('The label "${'x' * 41}" is longer than 40 characters.'),
      );
      expect(
        LabelFile.parse(labelFile([('x' * 40, '#e57373')], [])).labels,
        hasLength(1),
      );
      rejects(
        labelFile(
          [('Rock', '#e57373')],
          [
            fileItem('Mix', 'a', ['Rock']),
            fileItem('Mix', 'b', ['Rock', 'Jazz']),
          ],
        ),
        equals('Entry 2 uses the label "Jazz", which the file does not list.'),
      );
    });

    test('reads a file with a byte order mark, bad colors and repeated '
        'names', () {
      final file = LabelFile.parse(
        '﻿${labelFile([('Rock', 'red'), (' Jazz ', '#1e88e5'), ('rock', '#ffffff')], [
          fileItem('Mix', 'a', ['ROCK', 'jazz']),
        ])}',
      );
      expect(file.labels.map((l) => l.name), ['Rock', 'Jazz']);
      expect(file.labels.first.color, defaultLabelColor);
      expect(file.labels.last.color, 0xff1e88e5);
      expect(file.items.single.labels, ['ROCK', 'jazz']);
      expect(file.items.single.isChapter, isFalse);
      expect(LabelFile.parse(labelFile([], [])).items, isEmpty);
    });

    test('incomplete entries are skipped, not refused', () {
      final file = LabelFile.parse(
        labelFile(
          [('Rock', '#e57373')],
          [
            'not an entry',
            {
              'videoId': 'a',
              'labels': ['Rock'],
            },
            {
              'playlist': 'Mix',
              'trackTitle': 'Song',
              'labels': ['Rock'],
            },
            {'playlist': 'Mix', 'videoId': 'a', 'labels': <String>[]},
            {
              'playlist': 'Mix',
              'videoId': 'a',
              'labels': [1],
            },
            {
              'playlist': 'Mix',
              'videoId': 'a',
              'chapterTitle': 'Intro',
              'labels': ['Rock'],
            },
            chapterItem('Mix', 'b', ['Rock'], start: 12.3456, title: 'Intro'),
          ],
        ),
      );
      expect(file.incomplete.map((s) => (s.playlist, s.title, s.reason)), [
        ('', '(entry 1)', LabelFileMiss.incomplete),
        ('', 'a', LabelFileMiss.incomplete),
        ('Mix', 'Song', LabelFileMiss.incomplete),
        ('Mix', 'a', LabelFileMiss.incomplete),
        ('Mix', 'a', LabelFileMiss.incomplete),
        ('Mix', 'a', LabelFileMiss.incomplete),
      ]);
      final item = file.items.single;
      expect(item.index, 6);
      expect(item.isChapter, isTrue);
      expect(item.chapterId, isNull);
      expect(item.chapterStartMs, 12346);
      expect(item.displayTitle, 'Intro');
    });
  });

  group('labels', () {
    test('a label of the same name is used as it is; new ones go to the end '
        'in the file order with their colors', () async {
      final nightcore = await labels.create('nightcore', 0xff123456);
      final playlist = await insertTestPlaylist(db, name: 'Mix');
      final song = await insertTestTrack(db, playlistId: playlist.id);
      final result = await import(
        labelFile(
          [
            ('Synthwave', '#9575cd'),
            ('Nightcore', '#f06292'),
            ('EDM', '#4dd0e1'),
          ],
          [
            fileItem('Mix', 'video-1', ['Nightcore', 'EDM', 'Synthwave']),
          ],
        ),
      );
      expect(result.labelsCreated, 2);
      final all = await labels.labels();
      expect(all.map((l) => (l.name, l.color)), [
        ('nightcore', 0xff123456),
        ('Synthwave', 0xff9575cd),
        ('EDM', 0xff4dd0e1),
      ]);
      expect(all.first.uid, nightcore.uid);
      expect(all.first.updatedAt, nightcore.updatedAt);
      expect(all.last.createdAt.isAtSameMomentAs(now), isTrue);
      // The file gets them in the file entry's order.
      expect(decodeLabelUids((await fresh(song)).labelUids), [
        nightcore.uid,
        all[2].uid,
        all[1].uid,
      ]);
    });

    test('a deleted label of the same name is not restored', () async {
      final old = await labels.create('Rock', 0xff000001);
      await labels.delete(old.uid);
      await import(labelFile([('Rock', '#e57373')], []));
      final rock = (await labels.labels()).single;
      expect(rock.uid, isNot(old.uid));
      expect(rock.color, 0xffe57373);
      expect((await db.getLabel(old.uid))!.deletedAt, isNotNull);
    });

    test('labels are made even when none of their entries match', () async {
      final result = await import(
        labelFile(
          [('Rock', '#e57373')],
          [
            fileItem('Nowhere', 'a', ['Rock']),
          ],
        ),
      );
      expect(result.labelsCreated, 1);
      expect(result.skipped.single.reason, LabelFileMiss.playlist);
      expect((await labels.labels()).single.name, 'Rock');
    });
  });

  group('file entries', () {
    test('labels are added after the ones the file has; a deleted label\'s '
        'uid stays and nothing else changes', () async {
      final keep = await labels.create('Keep', 0xff000001);
      final playlist = await insertTestPlaylist(db, name: 'Mix');
      final song = await insertTestTrack(
        db,
        playlistId: playlist.id,
        filePath: '/music/song.m4a',
        durationSeconds: 200,
        labelUids: jsonEncode([keep.uid, _deletedUid]),
      );
      final result = await import(
        labelFile(
          [('Rock', '#e57373'), ('Keep', '#ffffff')],
          [
            fileItem('Mix', 'video-1', ['Rock', 'Keep']),
          ],
        ),
      );
      expect(result.filesLabelled, 1);
      final rock = (await uidsByName())['Rock']!;
      final after = await fresh(song);
      expect(decodeLabelUids(after.labelUids), [keep.uid, _deletedUid, rock]);
      expect(after, song.copyWith(labelUids: Value(after.labelUids)));
    });

    test('a videoId twice in a playlist labels both files', () async {
      final playlist = await insertTestPlaylist(db, name: 'Mix');
      final one = await insertTestTrack(db, playlistId: playlist.id);
      final two = await insertTestTrack(db, playlistId: playlist.id, index: 2);
      final plan = await labels.previewLabelFile(
        LabelFile.parse(
          labelFile(
            [('Rock', '#e57373')],
            [
              fileItem('Mix', 'video-1', ['Rock']),
            ],
          ),
        ),
      );
      expect(plan.files, 2);
      expect(plan.fileTargets.keys, unorderedEquals([one.id, two.id]));
    });

    test('a playlist is found by its exact name first, then ignoring case '
        'and spaces; unknown ones are skipped', () async {
      final exact = await insertTestPlaylist(db, name: 'Mix', url: 'u1');
      final other = await insertTestPlaylist(db, name: 'mix ', url: 'u2');
      final loose = await insertTestPlaylist(db, name: ' Chill', url: 'u3');
      final inExact = await insertTestTrack(db, playlistId: exact.id);
      final inOther = await insertTestTrack(db, playlistId: other.id);
      final inLoose = await insertTestTrack(db, playlistId: loose.id);
      final result = await import(
        labelFile(
          [('Rock', '#e57373')],
          [
            fileItem('Mix', 'video-1', ['Rock']),
            fileItem('CHILL', 'video-1', ['Rock']),
            fileItem('Nowhere', 'video-1', ['Rock']),
            fileItem('Mix', 'video-9', ['Rock']),
          ],
        ),
      );
      final rock = (await uidsByName())['Rock']!;
      expect(decodeLabelUids((await fresh(inExact)).labelUids), [rock]);
      expect((await fresh(inOther)).labelUids, isNull);
      expect(decodeLabelUids((await fresh(inLoose)).labelUids), [rock]);
      expect(result.filesLabelled, 2);
      expect(result.skipped.map((s) => (s.playlist, s.reason)), [
        ('Nowhere', LabelFileMiss.playlist),
        ('Mix', LabelFileMiss.file),
      ]);
      expect(result.skipped.last.title, 'Title of video-9');
    });
  });

  group('chapter entries', () {
    late Playlist playlist;

    setUp(() async {
      playlist = await insertTestPlaylist(db, name: 'Mix');
    });

    var index = 0;

    Future<Track> mix(ChapterData data, {String videoId = 'mix'}) =>
        insertTestTrack(
          db,
          playlistId: playlist.id,
          index: ++index,
          videoId: videoId,
          chaptersJson: data.encode(),
        );

    test('found by id in the chapters the file shows', () async {
      final custom = await mix(
        ChapterData(
          downloaded: [chapter('youtube-0-0', 'Old', 0)],
          custom: [
            chapter('local-1', 'One', 0),
            chapter('local-2', 'Two', 60000),
          ],
          skippedChapterIds: const {'local-1'},
          chapterLabels: const {
            'local-1': [_deletedUid],
          },
        ),
      );
      final downloaded = await mix(
        ChapterData(downloaded: [chapter('youtube-0-0', 'Intro', 0)]),
        videoId: 'yt',
      );
      final result = await import(
        labelFile(
          [('Rock', '#e57373')],
          [
            chapterItem(
              'Mix',
              'mix',
              ['Rock'],
              id: 'local-1',
              start: 99,
              title: 'x',
            ),
            chapterItem(
              'Mix',
              'yt',
              ['Rock'],
              id: 'youtube-0-0',
              start: 0,
              title: 'x',
            ),
          ],
        ),
      );
      expect(result.chaptersLabelled, 2);
      final rock = (await uidsByName())['Rock']!;
      final data = ChapterData.decode((await fresh(custom)).chaptersJson);
      expect(data.chapterLabels, {
        'local-1': [_deletedUid, rock],
      });
      expect(data.skippedChapterIds, {'local-1'});
      expect(data.custom!.map((c) => c.id), ['local-1', 'local-2']);
      expect(data.downloaded.single.title, 'Old');
      expect(
        ChapterData.decode(
          (await fresh(downloaded)).chaptersJson,
        ).labelsOf('youtube-0-0'),
        [rock],
      );
    });

    test('an id the file no longer shows is found by start and title, '
        'within half a second', () async {
      final track = await mix(
        ChapterData(
          downloaded: [chapter('youtube-0-0', 'Intro', 0)],
          custom: [
            chapter('local-1', 'Intro', 0),
            chapter('local-2', 'The  Song', 60000),
            chapter('local-3', 'Outro', 120000),
          ],
        ),
      );
      final result = await import(
        labelFile(
          [('Rock', '#e57373')],
          [
            // Only in the downloaded chapters, which the file does not show.
            chapterItem(
              'Mix',
              'mix',
              ['Rock'],
              id: 'youtube-0-0',
              start: 0.4,
              title: 'intro',
            ),
            chapterItem(
              'Mix',
              'mix',
              ['Rock'],
              id: 'gone',
              start: 60.5,
              title: ' the song ',
            ),
            chapterItem('Mix', 'mix', ['Rock'], start: 120.501, title: 'Outro'),
          ],
        ),
      );
      final rock = (await uidsByName())['Rock']!;
      final data = ChapterData.decode((await fresh(track)).chaptersJson);
      expect(data.chapterLabels, {
        'local-1': [rock],
        'local-2': [rock],
      });
      expect(result.chaptersLabelled, 2);
      expect(result.skipped.single.reason, LabelFileMiss.chapter);
      expect(result.skipped.single.title, 'Outro');
    });

    test('several chapters that fit are not guessed between', () async {
      final track = await mix(
        ChapterData(
          custom: [
            chapter('a', 'Drop', 10000, endMs: 10400),
            chapter('b', 'drop', 10400),
          ],
        ),
      );
      final result = await import(
        labelFile(
          [('Rock', '#e57373')],
          [
            chapterItem(
              'Mix',
              'mix',
              ['Rock'],
              id: 'gone',
              start: 10.2,
              title: 'Drop',
            ),
          ],
        ),
      );
      expect(result.skipped.single.reason, LabelFileMiss.ambiguousChapter);
      expect(result.chaptersLabelled, 0);
      expect(
        ChapterData.decode((await fresh(track)).chaptersJson).chapterLabels,
        isEmpty,
      );
    });

    test('chapters marked as not valid are not labelled', () async {
      await mix(
        ChapterData(downloaded: [chapter('a', 'One', 0)], valid: false),
      );
      final result = await import(
        labelFile(
          [('Rock', '#e57373')],
          [
            chapterItem(
              'Mix',
              'mix',
              ['Rock'],
              id: 'a',
              start: 0,
              title: 'One',
            ),
          ],
        ),
      );
      expect(result.skipped.single.reason, LabelFileMiss.chapter);
    });

    test('the import matches again: a chapter changed after the preview is '
        'found again or skipped, never written to the old id', () async {
      final track = await mix(
        ChapterData(
          custom: [chapter('a', 'One', 0), chapter('b', 'Two', 60000)],
        ),
      );
      final file = LabelFile.parse(
        labelFile(
          [('Rock', '#e57373')],
          [
            chapterItem(
              'Mix',
              'mix',
              ['Rock'],
              id: 'a',
              start: 0,
              title: 'One',
            ),
            chapterItem(
              'Mix',
              'mix',
              ['Rock'],
              id: 'b',
              start: 60,
              title: 'Two',
            ),
          ],
        ),
      );
      final plan = await labels.previewLabelFile(file);
      expect(plan.chapters, 2);
      expect(plan.skipped, isEmpty);
      // Song recognition renamed one and replaced the other.
      await db.writeTrackChapters(
        track.id,
        ChapterData(
          custom: [chapter('r-0', 'One', 0), chapter('r-1', 'Other', 60000)],
        ),
      );
      final result = await labels.importLabelFile(file);
      final rock = (await uidsByName())['Rock']!;
      expect(
        ChapterData.decode((await fresh(track)).chaptersJson).chapterLabels,
        {
          'r-0': [rock],
        },
      );
      expect(result.chaptersLabelled, 1);
      expect(result.skipped.single.reason, LabelFileMiss.chapter);
    });
  });

  group('counts, repeats and the transaction', () {
    late Playlist playlist;
    late List<Track> files;
    late Track mix;
    late String text;

    setUp(() async {
      playlist = await insertTestPlaylist(db, name: 'Mix');
      files = [
        for (var i = 1; i <= 3; i++)
          await insertTestTrack(
            db,
            playlistId: playlist.id,
            index: i,
            videoId: 'v$i',
          ),
      ];
      mix = await insertTestTrack(
        db,
        playlistId: playlist.id,
        index: 4,
        videoId: 'mix',
        chaptersJson:
            ChapterData(
              downloaded: [chapter('a', 'One', 0), chapter('b', 'Two', 60000)],
            ).encode(),
      );
      text = labelFile(
        [('Rock', '#e57373'), ('Pop', '#ffb74d')],
        [
          fileItem('Mix', 'v1', ['Rock']),
          fileItem('Mix', 'v2', ['Rock', 'Pop']),
          fileItem('Mix', 'v3', ['Pop']),
          // The same file twice: one file to label.
          fileItem('Mix', 'v3', ['Rock']),
          chapterItem('Mix', 'mix', ['Rock'], id: 'a', start: 0, title: 'One'),
          chapterItem('Mix', 'mix', ['Pop'], id: 'b', start: 60, title: 'Two'),
        ],
      );
    });

    test('files and chapters that have every label count as already '
        'labelled', () async {
      final rock = await labels.create('Rock', 0xffe57373);
      final pop = await labels.create('Pop', 0xffffb74d);
      await labels.setTrackLabel(files[0].id, rock.uid, true);
      await labels.setTrackLabel(files[1].id, rock.uid, true);
      await labels.setChapterLabel(mix.id, 'a', rock.uid, true);
      final plan = await labels.previewLabelFile(LabelFile.parse(text));
      expect(
        (plan.files, plan.filesAlready, plan.chapters, plan.chaptersAlready),
        (3, 1, 2, 1),
      );
      expect(plan.fileTargets[files[2].id], {'rock', 'pop'});
      expect(plan.hasChanges, isTrue);
      final result = await import(text);
      expect(
        (
          result.labelsCreated,
          result.filesLabelled,
          result.chaptersLabelled,
          result.alreadyLabelled,
        ),
        (0, 2, 1, 2),
      );
      expect(decodeLabelUids((await fresh(files[2])).labelUids), [
        pop.uid,
        rock.uid,
      ]);
    });

    test('importing the same file again changes nothing', () async {
      final first = await import(text);
      expect(
        (first.labelsCreated, first.filesLabelled, first.chaptersLabelled),
        (2, 3, 2),
      );
      final before = await db.getTracksForPlaylist(playlist.id);
      final again = await import(text);
      expect(
        (
          again.labelsCreated,
          again.filesLabelled,
          again.chaptersLabelled,
          again.alreadyLabelled,
        ),
        (0, 0, 0, 5),
      );
      expect(await db.getTracksForPlaylist(playlist.id), before);
      expect(await labels.labels(), hasLength(2));
      final plan = await labels.previewLabelFile(LabelFile.parse(text));
      expect(plan.hasChanges, isFalse);
    });

    test('everything is written in one transaction', () async {
      var updates = 0;
      final subscription = db
          .tableUpdates(TableUpdateQuery.onAllTables([db.tracks, db.labels]))
          .listen((_) => updates++);
      await import(text);
      await pumpEventQueue();
      expect(updates, 1);
      await subscription.cancel();
    });
  });
}
