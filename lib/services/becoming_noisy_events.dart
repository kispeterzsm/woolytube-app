import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// ACTION_AUDIO_BECOMING_NOISY (headphones unplugged, Bluetooth gone) from
/// WoolyTubeAppPlugin in the app's Android code. audio_session only reports
/// it while it holds audio focus, which it never does with "Pause when other
/// apps play sound" off.
///
/// Android drops the broadcast too while nothing plays and no app holds
/// focus, as during a vibrate or silent ring, so [hasHeadsetOutput] lets the
/// resume after a call check the outputs itself.
class PlatformBecomingNoisyEvents {
  static const channelName = 'com.woolytube/audio_route';

  final MethodChannel _channel;
  final _events = StreamController<void>.broadcast();

  PlatformBecomingNoisyEvents({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(channelName) {
    _channel.setMethodCallHandler(handlePlatformCall);
  }

  /// One event per unplug. Host tests, or an engine started by the media
  /// service without the app's own plugin, never send any.
  Stream<void> get events => _events.stream;

  @visibleForTesting
  Future<dynamic> handlePlatformCall(MethodCall call) async {
    if (call.method != 'becomingNoisy') {
      throw MissingPluginException('Unknown audio route method ${call.method}');
    }
    if (!_events.isClosed) _events.add(null);
    return null;
  }

  /// Whether headphones, Bluetooth audio or another output whose loss
  /// Android reports as becoming noisy is connected. Null when it cannot be
  /// told, such as in host tests.
  Future<bool?> hasHeadsetOutput() async {
    try {
      return await _channel.invokeMethod<bool>('hasHeadsetOutput');
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('Could not read the audio outputs: $error');
      return null;
    }
  }

  Future<void> dispose() async {
    _channel.setMethodCallHandler(null);
    await _events.close();
  }
}
