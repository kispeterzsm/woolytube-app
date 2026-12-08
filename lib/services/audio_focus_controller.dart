import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:rxdart/rxdart.dart';

import 'becoming_noisy_events.dart';
import 'call_state_monitor.dart';

export 'package:audio_session/audio_session.dart'
    show AudioInterruptionEvent, AudioInterruptionType;

/// The small portion of [AudioSession] used by [AudioFocusController].
///
/// Keeping this behind an interface makes the focus policy testable without
/// Android platform channels.
abstract interface class PlaybackAudioSession {
  /// Raw focus interruptions: begin/end plus how the platform wants us to
  /// react (pause for a transient loss, duck, or an indefinite loss).
  Stream<AudioInterruptionEvent> get interruptionEventStream;

  /// Fires when the output route disappears, such as a headphone unplug or a
  /// Bluetooth disconnect, whether or not audio focus is held.
  Stream<void> get becomingNoisyStream;

  /// Whether headphones or another output whose loss counts as becoming
  /// noisy is connected; null when it cannot be told.
  Future<bool?> hasHeadsetOutput();

  Future<void> configureForMediaPlayback();

  Future<bool> setActive(bool active);
}

class PlatformPlaybackAudioSession implements PlaybackAudioSession {
  /// [appBecomingNoisy] adds the app's own unplug events, which also arrive
  /// without audio focus. While focus is held both sources report an unplug;
  /// pausing twice is harmless. [headsetOutput] answers [hasHeadsetOutput].
  PlatformPlaybackAudioSession(
    AudioSession session, {
    Stream<void>? appBecomingNoisy,
    Future<bool?> Function()? headsetOutput,
  }) : _session = session,
       _headsetOutput = headsetOutput,
       becomingNoisyStream =
           appBecomingNoisy == null
               ? session.becomingNoisyEventStream
               : Rx.merge([session.becomingNoisyEventStream, appBecomingNoisy]);

  final AudioSession _session;
  final Future<bool?> Function()? _headsetOutput;

  static Future<PlatformPlaybackAudioSession> create() async {
    final appRoute = PlatformBecomingNoisyEvents();
    return PlatformPlaybackAudioSession(
      await AudioSession.instance,
      appBecomingNoisy: appRoute.events,
      headsetOutput: appRoute.hasHeadsetOutput,
    );
  }

  @override
  Stream<AudioInterruptionEvent> get interruptionEventStream =>
      _session.interruptionEventStream;

  @override
  final Stream<void> becomingNoisyStream;

  @override
  Future<bool?> hasHeadsetOutput() async => await _headsetOutput?.call();

  @override
  Future<void> configureForMediaPlayback() {
    // Android lowers the volume itself during a duck, so a notification or a
    // navigation prompt must not stop playback.
    return _session.configure(
      const AudioSessionConfiguration.music().copyWith(
        androidWillPauseWhenDucked: false,
      ),
    );
  }

  @override
  Future<bool> setActive(bool active) => _session.setActive(active);
}

/// Owns platform audio focus while WoolyTube is playing.
///
/// Policy:
/// * A transient loss (phone call, assistant) pauses and resumes when the
///   interruption ends, provided playback was running when it began. Focus is
///   kept during the loss, otherwise the end event would never arrive.
/// * A duck is left to the platform's volume reduction and never pauses.
/// * A permanent loss pauses for good and abandons focus.
/// * Becoming noisy (headphones unplugged) always pauses, even when the
///   "pause for other apps" option is disabled.
/// * While the phone rings (opt-in, see [handleCallState]), playback pauses
///   even when Android takes no focus (vibrate/silent). When every call has
///   ended it resumes, unless the user paused, played or skipped meanwhile
///   (a Play or skip Android refused during the call does not count);
///   while the call still holds focus it waits for focus to come back.
///   Headphones that were connected at the ring and are gone at its end
///   cancel the resume, since Android sends no becoming-noisy event while
///   nothing plays and no app holds focus (a vibrate or silent ring).
/// * An explicit request during a transient loss asks Android again, so
///   Play cannot start music over a call.
class AudioFocusController {
  /// [resumeAfterCallDelay] gives Android time to end the call's audio
  /// before playback resumes after a missed or declined call.
  AudioFocusController({
    required PlaybackAudioSession session,
    required Future<void> Function() pausePlayback,
    required Future<void> Function() resumePlayback,
    required bool Function() isPlaying,
    this.resumeAfterCallDelay = const Duration(seconds: 1),
    void Function(String message)? log,
  }) : _session = session,
       _pausePlayback = pausePlayback,
       _resumePlayback = resumePlayback,
       _isPlaying = isPlaying,
       _log = log;

  final PlaybackAudioSession _session;
  final Future<void> Function() _pausePlayback;
  final Future<void> Function() _resumePlayback;
  final bool Function() _isPlaying;
  final void Function(String message)? _log;
  final Duration resumeAfterCallDelay;

  StreamSubscription<AudioInterruptionEvent>? _interruptionSubscription;
  StreamSubscription<void>? _noisySubscription;
  bool _enabled = true;
  bool _hasFocus = false;
  bool _resumeAfterInterruption = false;

  /// A transient loss began and has not ended; focus is still held.
  bool _transientLoss = false;

  /// The phone's ringing paused playback, which resumes when every call has
  /// ended.
  bool _resumeAfterCall = false;

  /// Resumes playback a moment after a call that held no focus ended.
  Timer? _callResumeTimer;

  /// The resume after a call that held no focus, from the call's end until
  /// playback resumes: while [_callResumeTimer] waits and while the outputs
  /// are checked. Cancelling or handing it over clears it, so a check that
  /// finishes afterwards resumes nothing.
  Object? _callResume;

  /// Whether headphones were connected when the ring paused playback; null
  /// when it is not known.
  Future<bool?>? _headsetAtRing;
  PhoneCallState _callState = PhoneCallState.idle;

  bool get enabled => _enabled;

  Future<void> initialize({required bool enabled}) async {
    _enabled = enabled;
    await _session.configureForMediaPlayback();
    _interruptionSubscription = _session.interruptionEventStream.listen((
      event,
    ) {
      if (!_enabled) return;
      unawaited(_handleInterruption(event));
    });
    _noisySubscription = _session.becomingNoisyStream.listen((_) {
      unawaited(_pauseForNoisyRoute());
    });
  }

  Future<void> _handleInterruption(AudioInterruptionEvent event) async {
    if (event.begin) {
      switch (event.type) {
        case AudioInterruptionType.duck:
          return;
        case AudioInterruptionType.pause:
          _transientLoss = true;
          if (_takeCallResume()) {
            // A call ended and playback was about to resume: the focus
            // return takes over.
            _resumeAfterInterruption = true;
          } else {
            _resumeAfterInterruption = _isPlaying();
          }
          if (_isPlaying()) await _pausePlayback();
        case AudioInterruptionType.unknown:
          _resumeAfterInterruption = false;
          _transientLoss = false;
          _cancelCallResume();
          await _pausePlayback();
          await abandonFocus();
      }
      return;
    }
    switch (event.type) {
      case AudioInterruptionType.duck:
      case AudioInterruptionType.unknown:
        return;
      case AudioInterruptionType.pause:
        _transientLoss = false;
        if (!_resumeAfterInterruption) return;
        _resumeAfterInterruption = false;
        await _resumePlayback();
    }
  }

  /// Reacts to the phone's calls for "Pause while the phone rings". Works
  /// whether or not the "pause for other apps" option is on.
  Future<void> handleCallState(PhoneCallState state) async {
    final previous = _callState;
    _callState = state;
    switch (state) {
      case PhoneCallState.ringing:
        // A second call ringing during a call changes nothing.
        if (previous != PhoneCallState.idle) return;
        if (_takeCallResume()) {
          // Rings again before the last call's resume: wait for this one.
          // The headphones seen at the first ring still count.
          _resumeAfterCall = true;
          return;
        }
        // Never cleared here: a repeated report must keep a pending resume.
        if (!_isPlaying()) return;
        _resumeAfterCall = true;
        // Asked while the music still plays on them.
        _headsetAtRing = _session.hasHeadsetOutput();
        _log?.call('Phone ringing: paused');
        await _pausePlayback();
      case PhoneCallState.offhook:
        // An answered call keeps the pending resume. An outgoing call is
        // left to audio focus.
        if (_takeCallResume()) _resumeAfterCall = true;
      case PhoneCallState.idle:
        if (!_resumeAfterCall) return;
        _resumeAfterCall = false;
        if (_transientLoss) {
          // The call still holds focus; its return resumes. Focus is held,
          // so Android reports an unplug meanwhile.
          _log?.call('Call over: resuming when the call gives audio back');
          _headsetAtRing = null;
          _resumeAfterInterruption = true;
          return;
        }
        _log?.call('Call over: resuming');
        final resume = _callResume = Object();
        if (resumeAfterCallDelay == Duration.zero) {
          await _resumeAfterCallUnlessUnplugged(resume);
          return;
        }
        _callResumeTimer = Timer(resumeAfterCallDelay, () {
          _callResumeTimer = null;
          unawaited(_resumeAfterCallUnlessUnplugged(resume));
        });
    }
  }

  /// Resumes after a call that held no focus, unless the headphones
  /// connected at the ring are gone: Android sends no becoming-noisy event
  /// while nothing plays and no app holds focus, so the music would come
  /// back from the loudspeaker.
  Future<void> _resumeAfterCallUnlessUnplugged(Object resume) async {
    final headsetAtRing = await _headsetAtRing;
    final unplugged =
        headsetAtRing == true && await _session.hasHeadsetOutput() == false;
    // Cancelled or handed over while Android was asked.
    if (!identical(_callResume, resume)) return;
    _callResume = null;
    _headsetAtRing = null;
    if (unplugged) {
      _log?.call('Call over: headphones gone, not resuming');
      return;
    }
    await _resumePlayback();
  }

  /// Ends a pending resume after a call; returns whether there was one, so
  /// the caller can hand it over.
  bool _takeCallResume() {
    final pending = _callResume != null;
    _callResumeTimer?.cancel();
    _callResumeTimer = null;
    _callResume = null;
    return pending;
  }

  /// For when call watching stops: no resume after the current call, and
  /// the next report starts afresh.
  void cancelCallResume() {
    _cancelCallResume();
    _callState = PhoneCallState.idle;
  }

  void _cancelCallResume() {
    _resumeAfterCall = false;
    _headsetAtRing = null;
    _takeCallResume();
  }

  Future<void> _pauseForNoisyRoute() async {
    _resumeAfterInterruption = false;
    _cancelCallResume();
    await _pausePlayback();
    await abandonFocus();
  }

  Future<void> setEnabled(bool enabled) async {
    _enabled = enabled;
    if (!enabled) {
      await abandonFocus();
    } else if (_isPlaying()) {
      if (!await requestFocus()) await _pausePlayback();
    }
  }

  Future<bool> requestFocus() async {
    // An explicit request means playback is taking charge again, so a stale
    // interruption must not resume it later on its own. A request Android
    // refuses while a call is up takes charge of nothing (see below).
    final resumeAfterCall =
        _resumeAfterCall ||
        (_resumeAfterInterruption && _callState != PhoneCallState.idle);
    final headsetAtRing = _headsetAtRing;
    _resumeAfterInterruption = false;
    _cancelCallResume();
    if (!_enabled) return true;
    if (_hasFocus && !_transientLoss) return true;
    if (_hasFocus) {
      // Focus was kept through a call or an assistant. An explicit Play must
      // ask again: Android refuses while a call holds focus.
      _hasFocus = false;
      _transientLoss = false;
      await _session.setActive(false);
    }
    _hasFocus = await _session.setActive(true);
    if (!_hasFocus) {
      // audio_session keeps a refused request and would report the next one
      // as granted without asking Android; dropping it makes the next Play
      // ask again.
      await _session.setActive(false);
      // Refused while a call is up: playback still comes back when every
      // call has ended, as it would have without this Play. Focus was given
      // up, so the call's focus return will not arrive; the call state
      // resumes instead.
      _resumeAfterCall = resumeAfterCall;
      if (resumeAfterCall) _headsetAtRing = headsetAtRing;
    }
    return _hasFocus;
  }

  Future<void> abandonFocus() async {
    _resumeAfterInterruption = false;
    _transientLoss = false;
    _cancelCallResume();
    if (!_hasFocus) return;
    _hasFocus = false;
    await _session.setActive(false);
  }

  Future<void> dispose() async {
    _cancelCallResume();
    await _interruptionSubscription?.cancel();
    await _noisySubscription?.cancel();
    await abandonFocus();
  }
}
