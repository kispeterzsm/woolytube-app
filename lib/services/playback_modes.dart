import 'package:flutter/foundation.dart' show immutable;

import '../database/database.dart';

/// Shuffle and autoplay together: the two switches each playlist can
/// remember for itself (Settings > "Shuffle and autoplay").
@immutable
class PlaybackModes {
  final bool shuffle;
  final bool autoplay;

  const PlaybackModes({this.shuffle = false, this.autoplay = true});

  PlaybackModes copyWith({bool? shuffle, bool? autoplay}) => PlaybackModes(
    shuffle: shuffle ?? this.shuffle,
    autoplay: autoplay ?? this.autoplay,
  );

  @override
  bool operator ==(Object other) =>
      other is PlaybackModes &&
      other.shuffle == shuffle &&
      other.autoplay == autoplay;

  @override
  int get hashCode => Object.hash(shuffle, autoplay);

  @override
  String toString() => 'PlaybackModes(shuffle: $shuffle, autoplay: $autoplay)';
}

/// The modes [playlist] plays with: its own remembered ones where it has
/// them, else [shared]. With [perPlaylist] off every playlist uses [shared].
PlaybackModes playlistModes(
  Playlist? playlist,
  PlaybackModes shared, {
  required bool perPlaylist,
}) =>
    !perPlaylist || playlist == null
        ? shared
        : PlaybackModes(
          shuffle: playlist.shuffle ?? shared.shuffle,
          autoplay: playlist.autoplay ?? shared.autoplay,
        );
