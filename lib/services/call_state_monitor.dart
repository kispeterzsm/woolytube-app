import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// What the phone's calls are doing, as Android reports it.
enum PhoneCallState { idle, ringing, offhook }

/// Whether watching the calls could start.
enum CallMonitorStart { started, noPermission, unavailable }

/// Where call states come from; a fake in tests.
abstract interface class PhoneCallStates {
  /// Every state Android reports, starting with the current one once
  /// watching has started.
  Stream<PhoneCallState> get states;

  Future<CallMonitorStart> start();

  Future<void> stop();

  Future<void> dispose();
}

/// The phone's call states, from CallStateMonitor in the app's Android code
/// (for "Pause while the phone rings"). Only regular phone calls are seen,
/// not calls in apps such as WhatsApp.
class PlatformPhoneCallStates implements PhoneCallStates {
  static const channelName = 'com.woolytube/call_state';

  final MethodChannel _channel;
  final _states = StreamController<PhoneCallState>.broadcast();

  PlatformPhoneCallStates({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(channelName) {
    _channel.setMethodCallHandler(handlePlatformCall);
  }

  @override
  Stream<PhoneCallState> get states => _states.stream;

  @visibleForTesting
  Future<dynamic> handlePlatformCall(MethodCall call) async {
    switch (call.method) {
      case 'callStateChanged':
        final state = switch (call.arguments) {
          'idle' => PhoneCallState.idle,
          'ringing' => PhoneCallState.ringing,
          'offhook' => PhoneCallState.offhook,
          _ => null,
        };
        if (state != null && !_states.isClosed) _states.add(state);
        return null;
      default:
        throw MissingPluginException(
          'Unknown call state method ${call.method}',
        );
    }
  }

  @override
  Future<CallMonitorStart> start() async {
    try {
      final result = await _channel.invokeMethod<String>('start');
      return switch (result) {
        'started' => CallMonitorStart.started,
        'noPermission' => CallMonitorStart.noPermission,
        _ => CallMonitorStart.unavailable,
      };
    } on MissingPluginException {
      // Host tests, or an engine started by the media service without the
      // app's own plugin: tried again when the app comes to the front.
      return CallMonitorStart.unavailable;
    } on PlatformException catch (error) {
      debugPrint('Could not watch the call state: $error');
      return CallMonitorStart.unavailable;
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } on MissingPluginException {
      // Nothing was watching.
    } on PlatformException catch (error) {
      debugPrint('Could not stop watching the call state: $error');
    }
  }

  @override
  Future<void> dispose() async {
    _channel.setMethodCallHandler(null);
    await _states.close();
  }
}
