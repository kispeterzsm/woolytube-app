import 'package:flutter/foundation.dart';

import '../../database/database.dart';
import '../chapter_playback.dart';
import '../chapters.dart';

/// A line current this long is probably an instrumental gap (LRC drops the
/// empty lines that marked one), so the mark dims.
const lyricsRestAfterMs = 10000;

/// The lines being sung: [first]..[last] (indexes into the doc's lines)
/// share one start time.
@immutable
class LyricsCursor {
  const LyricsCursor({
    required this.first,
    required this.last,
    required this.startMs,
  });

  final int first;
  final int last;

  /// Doc time of the lines' start.
  final int startMs;

  bool covers(int index) => index >= first && index <= last;

  @override
  bool operator ==(Object other) =>
      other is LyricsCursor && other.first == first && other.last == last;

  @override
  int get hashCode => Object.hash(first, last);

  @override
  String toString() => 'LyricsCursor($first..$last @ $startMs)';
}

/// The timed lines of a doc, sorted for finding the line sung at a time.
class LyricsTimeline {
  LyricsTimeline(List<LyricsLine> lines)
    : _entries = [
        for (var i = 0; i < lines.length; i++)
          if (lines[i].startMs != null) (lines[i].startMs!, i),
      ]..sort((a, b) {
        final byTime = a.$1.compareTo(b.$1);
        return byTime != 0 ? byTime : a.$2.compareTo(b.$2);
      });

  /// (startMs, line index), by time then index.
  final List<(int, int)> _entries;

  bool get isEmpty => _entries.isEmpty;

  /// The lines sung at [docMs]; null before the first timed line or when
  /// no line has a time.
  LyricsCursor? at(int docMs) {
    // The first entry starting after docMs.
    var low = 0;
    var high = _entries.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (_entries[mid].$1 <= docMs) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    if (low == 0) return null;
    final start = _entries[low - 1].$1;
    var from = low - 1;
    while (from > 0 && _entries[from - 1].$1 == start) {
      from--;
    }
    var first = _entries[from].$2;
    var last = first;
    for (var i = from + 1; i < low; i++) {
      final index = _entries[i].$2;
      if (index < first) first = index;
      if (index > last) last = index;
    }
    return LyricsCursor(first: first, last: last, startMs: start);
  }
}

/// Where a doc's lines play: the file, the doc's start in it, and for a
/// chapter's doc the chapter's end (file time).
class LyricsSpan {
  const LyricsSpan({required this.trackId, required this.offsetMs, this.endMs});

  final int trackId;
  final int offsetMs;
  final int? endMs;

  /// The doc time of [position] in [item], or null when the player plays
  /// something else or is outside the doc.
  int? docMs(PlaybackItem? item, Duration position) {
    if (item == null || item.track.id != trackId) return null;
    final fileMs = item.startMs + position.inMilliseconds;
    if (fileMs < offsetMs) return null;
    final endMs = this.endMs;
    if (endMs != null && fileMs >= endMs) return null;
    return fileMs - offsetMs;
  }

  @override
  bool operator ==(Object other) =>
      other is LyricsSpan &&
      other.trackId == trackId &&
      other.offsetMs == offsetMs &&
      other.endMs == endMs;

  @override
  int get hashCode => Object.hash(trackId, offsetMs, endMs);
}

/// Where [doc] of [track] plays. A chapter's doc ends with its chapter; a
/// chapter that no longer exists leaves it open.
LyricsSpan lyricsSpanOf(Track track, LyricsDoc doc) {
  final chapterId = doc.chapterId;
  return LyricsSpan(
    trackId: track.id,
    offsetMs: doc.offsetMs,
    endMs:
        chapterId == null
            ? null
            : ChapterData.decode(
              track.chaptersJson,
            ).active.where((c) => c.id == chapterId).firstOrNull?.endMs,
  );
}
