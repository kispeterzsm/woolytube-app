// Runs the real title parser, LRCLIB client and matcher over the tracks of
// a playlist sidecar and prints what each lookup decided.
//
//   dart run tool/lyrics_eval.dart <woolytube_meta.json> [--limit N]
//       [--seed S] [--videos id,id] [--describe] [--info DIR] [--chapters]
//       [--ytmusic] [--cache FILE] [--json FILE]
//
// --limit N     look up N tracks (default 40), a random sample when --seed
//               is given, otherwise the first N
// --videos      only these video ids
// --describe    also read each video's YouTube page for its channel and
//               description, like the info.json kept on the phone
// --info DIR    the playlist's .woolytube_info folder (copied off the
//               phone): each track's kept info.json is read like the app
//               does, and its .lyrics.json is shown next to the result
// --chapters    look up the chapters of tracks that play as chapters (as
//               the app does) instead of the whole file
// --ytmusic     when LRCLIB has nothing for a whole file, ask YouTube Music
//               like the app does
// --cache FILE  keeps LRCLIB answers in FILE, so runs comparing two
//               versions of the parser only send the requests that differ
// --json FILE   also writes one JSON line per lookup to FILE
//
// Uses the live network at about one request per second.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:woolytube/services/lyrics/lrclib_client.dart';
import 'package:woolytube/services/lyrics/lyrics_matcher.dart';
import 'package:woolytube/services/lyrics/title_parser.dart';
import 'package:woolytube/services/lyrics/ytmusic_lyrics_client.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty || args.first.startsWith('-')) {
    stderr.writeln(
      'usage: dart run tool/lyrics_eval.dart <woolytube_meta.json> '
      '[--limit N] [--seed S] [--videos id,id] [--describe] [--info DIR] '
      '[--chapters] [--ytmusic] [--cache FILE] [--json FILE]',
    );
    exitCode = 64;
    return;
  }
  var limit = 40;
  int? seed;
  Set<String>? videos;
  var describe = false;
  String? infoDir;
  var chapters = false;
  var ytmusic = false;
  String? cachePath;
  String? jsonPath;
  for (var i = 1; i < args.length; i++) {
    switch (args[i]) {
      case '--limit':
        limit = int.parse(args[++i]);
      case '--seed':
        seed = int.parse(args[++i]);
      case '--videos':
        videos = args[++i].split(',').map((v) => v.trim()).toSet();
      case '--describe':
        describe = true;
      case '--info':
        infoDir = args[++i];
      case '--chapters':
        chapters = true;
      case '--ytmusic':
        ytmusic = true;
      case '--cache':
        cachePath = args[++i];
      case '--json':
        jsonPath = args[++i];
      default:
        stderr.writeln('unknown option ${args[i]}');
        exitCode = 64;
        return;
    }
  }

  final sidecar =
      jsonDecode(await File(args.first).readAsString()) as Map<String, dynamic>;
  final playChapters =
      (sidecar['playlist'] as Map?)?['playChapters'] as bool? ?? true;
  final tracks = [
    for (final t in (sidecar['tracks'] as List).cast<Map<String, dynamic>>())
      if (t['title'] is String && t['videoId'] is String)
        if (videos == null || videos.contains(t['videoId'])) t,
  ];
  // What to look up, like the app's slots: the whole file, or each chapter.
  var slots = [
    for (final track in tracks)
      ...chapters ? _slotsOf(track, playChapters) : [_Slot.whole(track)],
  ];
  if (seed != null) slots.shuffle(Random(seed));
  slots = slots.take(limit).toList();

  final http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  final client = _CachedLrclibClient(
    cachePath == null ? null : File(cachePath),
    http: http,
    userAgent: lyricsUserAgent('eval'),
  );
  await client.load();
  final matcher = LyricsMatcher(client);
  final ytm = ytmusic ? YtMusicLyricsClient(http: http) : null;
  final json = jsonPath == null ? null : File(jsonPath).openWrite();

  var found = 0;
  var synced = 0;
  var instrumental = 0;
  var missed = 0;
  var failed = 0;
  var fromYtMusic = 0;
  final watch = Stopwatch()..start();
  for (final (i, slot) in slots.indexed) {
    final videoId = slot.videoId;
    final duration = slot.durationSeconds;
    VideoMeta? meta;
    final kept = infoDir == null ? null : await _readKept(infoDir, videoId);
    if (!slot.isChapter) {
      if (kept?.info case final info?) meta = VideoMeta.fromInfo(info);
      if (describe && meta == null) {
        meta = await _watchPageMeta(http, videoId);
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
    final query =
        slot.isChapter
            ? parseChapterTitle(slot.title, parentTitle: slot.parentTitle)
            : parseSongTitle(slot.title, meta: meta);
    final line = StringBuffer(
      '${'${i + 1}'.padLeft(3)} ${_cut(slot.title, 58).padRight(58)} '
      '[${query.artist ?? '-'} | ${query.title}'
      '${query.nightcore ? ' | nc' : ''}'
      '${query.alternatives.isEmpty ? '' : ' | alt ${query.alternatives.first}'}] ',
    );
    final entry = <String, Object?>{
      'videoId': videoId,
      'chapterId': slot.chapterId,
      'raw': slot.title,
      'duration': duration,
      'artist': query.artist,
      'title': query.title,
      'nightcore': query.nightcore,
      'alternatives': [for (final (a, t) in query.alternatives) '$a - $t'],
    };
    try {
      final result = await matcher.match(
        query,
        durationSeconds: duration,
        chapter: slot.isChapter,
      );
      final record = result.record;
      if (result.found && record != null) {
        found++;
        if (result.synced) synced++;
        // When the record's last synced line starts (after the time
        // scale), against the file's length.
        final span = syncedSpanOf(record);
        final last =
            span == null
                ? ''
                : ', last line ${(span.lastMs * result.timeScale / 1000).round()}s';
        line.write(
          '-> ${record.artistName} - ${record.trackName} #${record.id} '
          '(${result.step}, ${result.synced ? 'synced' : 'plain'}'
          '${result.timeScale == 1.0 ? '' : ', x${result.timeScale.toStringAsFixed(2)}'}'
          ', ${record.duration?.round()}s vs ${duration?.round()}s$last)',
        );
        entry.addAll({
          'status': 'found',
          'source': 'lrclib',
          'id': record.id,
          'matched': '${record.artistName} - ${record.trackName}',
          'step': result.step,
          'synced': result.synced,
          'recordDuration': record.duration,
        });
      } else if (result.status == 'instrumental') {
        instrumental++;
        line.write(
          '-> INSTRUMENTAL ${record?.artistName} - ${record?.trackName}',
        );
        entry.addAll({
          'status': 'instrumental',
          'source': 'lrclib',
          'id': record?.id,
          'matched': '${record?.artistName} - ${record?.trackName}',
          'step': result.step,
        });
      } else {
        final lyrics =
            ytm == null || slot.isChapter
                ? null
                : await ytm.lyricsFor(videoId).catchError((Object e) {
                  stderr.writeln('YouTube Music failed for $videoId: $e');
                  return null;
                });
        if (lyrics != null) {
          fromYtMusic++;
          line.write('-> YTMUSIC (${result.reason})');
          entry.addAll({'status': 'found', 'source': 'ytmusic'});
        } else {
          missed++;
          line.write('-> MISS (${result.reason})');
          entry.addAll({'status': 'none', 'reason': result.reason});
        }
      }
    } on LrclibException catch (e) {
      failed++;
      line.write('-> ERROR $e');
      entry.addAll({'status': 'error', 'error': '$e'});
    }
    final phone = kept?.lyricsFor(slot.chapterId);
    if (phone != null) {
      line.write(
        '  {phone: ${phone['status']}'
        '${phone['source'] == null ? '' : ' ${phone['source']}'}'
        '${phone['matchedArtist'] == null ? '' : ' ${phone['matchedArtist']} - ${phone['matchedTitle']}'}'
        '${phone['pinned'] == true ? ' pinned' : ''}}',
      );
      entry['phone'] = {
        for (final key in [
          'status',
          'source',
          'sourceRef',
          'matchedArtist',
          'matchedTitle',
          'pinned',
        ])
          if (phone[key] != null) key: phone[key],
      };
    }
    stdout.writeln(line);
    json?.writeln(jsonEncode(entry));
  }
  await client.save();
  await json?.close();
  http.close(force: true);
  final total = slots.length;
  String pct(int n) => total == 0 ? '0' : (100 * n / total).toStringAsFixed(1);
  stdout.writeln(
    '\n$total ${chapters ? 'slots' : 'tracks'}: found $found '
    '(${pct(found)}%, $synced synced), '
    '${ytm == null ? '' : 'YouTube Music $fromYtMusic, '}'
    'instrumental $instrumental, missed $missed, errors $failed; '
    '${client.requestCount} LRCLIB requests '
    '(${client.cacheHits} from the cache) in ${watch.elapsed.inSeconds}s',
  );
}

String _cut(String text, int length) =>
    text.length <= length ? text : '${text.substring(0, length - 1)}…';

/// One lookup: a whole file or one of its chapters.
class _Slot {
  final String videoId;
  final String? chapterId;
  final String title;
  final String? parentTitle;
  final double? durationSeconds;

  _Slot(
    this.videoId,
    this.chapterId,
    this.title,
    this.parentTitle,
    this.durationSeconds,
  );

  _Slot.whole(Map<String, dynamic> track)
    : videoId = track['videoId'] as String,
      chapterId = null,
      title = track['title'] as String,
      parentTitle = null,
      durationSeconds = (track['durationSeconds'] as num?)?.toDouble();

  bool get isChapter => chapterId != null;
}

/// The app's slots of [track]: its active chapters when it plays as
/// chapters, otherwise the whole file.
List<_Slot> _slotsOf(Map<String, dynamic> track, bool playChapters) {
  final data = track['chapters'];
  if (!(track['chaptersEnabled'] as bool? ?? playChapters) ||
      data is! Map ||
      data['valid'] == false) {
    return [_Slot.whole(track)];
  }
  final active = (data['custom'] ?? data['downloaded']) as List?;
  if (active == null || active.isEmpty) return [_Slot.whole(track)];
  return [
    for (final chapter in active.cast<Map<String, dynamic>>())
      _Slot(
        track['videoId'] as String,
        chapter['id'] as String,
        chapter['title'] as String,
        track['title'] as String,
        ((chapter['endMs'] as num) - (chapter['startMs'] as num)) / 1000,
      ),
  ];
}

/// A track's kept info.json and lyrics file.
class _Kept {
  final Map<String, dynamic>? info;
  final Map<String, dynamic>? lyrics;

  _Kept(this.info, this.lyrics);

  /// The stored lyrics doc of the file (null) or a chapter.
  Map<String, dynamic>? lyricsFor(String? chapterId) {
    final docs = lyrics?['docs'];
    if (docs is! List) return null;
    for (final doc in docs.cast<Map<String, dynamic>>()) {
      if (doc['kind'] == 'lyrics' && doc['chapterId'] == chapterId) return doc;
    }
    return null;
  }
}

Future<_Kept?> _readKept(String dir, String videoId) async {
  final safe = videoId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  Future<Map<String, dynamic>?> read(String name) async {
    final file = File('$dir/$safe.$name.json');
    if (!await file.exists()) return null;
    try {
      final json = jsonDecode(await file.readAsString());
      return json is Map<String, dynamic> ? json : null;
    } catch (_) {
      return null;
    }
  }

  return _Kept(await read('info'), await read('lyrics'));
}

/// An [LrclibClient] that keeps answers in a file between runs.
class _CachedLrclibClient extends LrclibClient {
  _CachedLrclibClient(this.file, {super.http, super.userAgent});

  final File? file;
  var _answers = <String, Object?>{};
  int cacheHits = 0;

  Future<void> load() async {
    final file = this.file;
    if (file == null || !await file.exists()) return;
    _answers =
        (jsonDecode(await file.readAsString()) as Map).cast<String, Object?>();
  }

  Future<void> save() async {
    await file?.writeAsString(jsonEncode(_answers));
  }

  @override
  Future<LrclibRecord?> get({
    required String artist,
    required String track,
    String? album,
    num? durationSeconds,
    bool Function()? stop,
  }) async {
    final key = jsonEncode([
      'get',
      artist,
      track,
      album,
      durationSeconds?.round(),
    ]);
    if (_answers.containsKey(key)) {
      cacheHits++;
      return LrclibRecord.fromJson(_answers[key]);
    }
    final record = await super.get(
      artist: artist,
      track: track,
      album: album,
      durationSeconds: durationSeconds,
      stop: stop,
    );
    _answers[key] = record == null ? null : _recordJson(record);
    return record;
  }

  @override
  Future<List<LrclibRecord>> search({
    String? trackName,
    String? artistName,
    String? q,
    bool Function()? stop,
  }) async {
    final key = jsonEncode(['search', trackName, artistName, q]);
    if (_answers[key] case final List<Object?> cached) {
      cacheHits++;
      return [
        for (final item in cached)
          if (LrclibRecord.fromJson(item) case final record?) record,
      ];
    }
    final records = await super.search(
      trackName: trackName,
      artistName: artistName,
      q: q,
      stop: stop,
    );
    _answers[key] = [for (final record in records) _recordJson(record)];
    return records;
  }

  static Map<String, Object?> _recordJson(LrclibRecord record) => {
    'id': record.id,
    'trackName': record.trackName,
    'artistName': record.artistName,
    'albumName': record.albumName,
    'duration': record.duration,
    'instrumental': record.instrumental,
    'plainLyrics': record.plainLyrics,
    'syncedLyrics': record.syncedLyrics,
  };
}

final _channel = RegExp(r'"ownerChannelName":"((?:[^"\\]|\\.)*)"');
final _description = RegExp(r'"shortDescription":"((?:[^"\\]|\\.)*)"');

/// The channel and description from a video's YouTube page, standing in for
/// the info.json the app keeps.
Future<VideoMeta?> _watchPageMeta(HttpClient http, String videoId) async {
  try {
    final request = await http.getUrl(
      Uri.parse('https://www.youtube.com/watch?v=$videoId&hl=en'),
    );
    request.headers
      ..set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/130.0 Safari/537.36',
      )
      ..set(HttpHeaders.acceptLanguageHeader, 'en-US')
      ..set(HttpHeaders.cookieHeader, 'CONSENT=YES+1');
    final response = await request.close();
    final html = await response.transform(utf8.decoder).join();
    String? read(RegExp pattern) {
      final match = pattern.firstMatch(html);
      return match == null ? null : jsonDecode('"${match[1]}"') as String;
    }

    return VideoMeta(uploader: read(_channel), description: read(_description));
  } catch (e) {
    stderr.writeln('could not read the page of $videoId: $e');
    return null;
  }
}
