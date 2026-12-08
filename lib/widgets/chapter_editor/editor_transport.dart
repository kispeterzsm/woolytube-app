import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../services/chapter_preview_player.dart';
import '../../services/waveform_service.dart';

/// The playhead and the player's state at one moment.
typedef EditorTapState = ({int ms, bool playing, bool parked, bool known});

/// The preview transport of an editor page (the chapter editor, the skip
/// segment editor): the preview player and its playhead, playing ranges
/// around a boundary, and the timing of taps on Set here and the like,
/// which must count where the playhead was when the finger touched.
///
/// [M] is the page's kind of listen button ("Hear end", "Play across", …).
/// The page calls [initTransport] from initState and [disposeTransport]
/// from dispose, and implements the hooks at the bottom.
mixin EditorTransportMixin<W extends StatefulWidget, M extends Object>
    on State<W>, TickerProvider {
  /// A "Set here" this soon after playback started on the boundary ("Hear
  /// start", "Play" from a resting playhead, "Play its start") is a
  /// reaction to the music starting, not to the change.
  static const reactionGuardMs = 600;

  /// How long after a preview stopped by itself a tap still gets told it
  /// came too late, instead of being ignored.
  static const lateTapMs = 700;

  static const lateTapMessage =
      'Too late – the preview had already stopped. Tap while it plays; Play '
      'across plays on past the boundary.';

  @protected
  String? mediaPath;
  @protected
  ChapterPreviewPlayer? preview;
  @protected
  WaveformService? waveforms;
  @protected
  String? playerError;
  final _subscriptions = <StreamSubscription<Object?>>[];

  /// The preview playhead, smooth while playing. Only the widgets that draw
  /// it listen, so the page does not rebuild every frame.
  @protected
  final playhead = ValueNotifier<int>(0);
  late final Ticker _ticker;
  @protected
  bool playing = false;
  @protected
  bool playheadKnown = false;

  /// Where the playhead was put (the app player's spot on opening, or a
  /// seek) while the preview is not there yet: until its file is open,
  /// which can take seconds, the preview's position reads 0.
  @protected
  int? seekPendingMs;

  /// The playhead, and the player's state, when a finger went down on Set
  /// here or Split here. A tap counts when the finger lifts, 60–120 ms after
  /// it touched, by when a preview may already have stopped.
  EditorTapState? _down;
  int _downAt = 0;
  final _clock = Stopwatch()..start();

  /// Where playback last started: a preview's start, a resume or a seek.
  @protected
  int? playFromMs;

  /// A preview stopped by itself less than [lateTapMs] ago.
  bool _endedRecently = false;
  Timer? _endedTimer;

  @protected
  late M lastMode;
  @protected
  M? requestedMode;
  @protected
  M? activeMode;
  @protected
  int rangeRequests = 0;
  @protected
  bool loop = false;
  @protected
  Timer? replayTimer;

  // ----------------------------------------------------------------- hooks

  /// The file's length as the page knows it, for clamping seeks.
  @protected
  int get transportDurationMs;

  /// The preview player reported the file's real length.
  @protected
  void onPreviewDuration(Duration duration);

  /// Whether a change replays the last listen mode ([scheduleReplay]).
  @protected
  bool get autoReplay;

  /// Plays [lastMode] again, from its start.
  @protected
  Future<void> replayLastListen();

  // -------------------------------------------------------------- lifecycle

  /// Sets up the preview player for [path] (null when the file is
  /// missing). With [playingAtMs] the playhead starts there.
  @protected
  void initTransport({
    required ChapterPreviewPlayer Function(String path) makePreview,
    required WaveformService waveforms,
    required String? path,
    int? playingAtMs,
  }) {
    _ticker = createTicker((_) => setPlayhead(preview?.positionMs ?? 0));
    this.waveforms = waveforms;
    mediaPath = path;
    if (path == null) {
      playerError = 'The file is missing, so it cannot be played here.';
    } else {
      final preview = this.preview = makePreview(path);
      _listenTo(preview);
      unawaited(openPreview());
      final playingAt = playingAtMs;
      if (playingAt != null) {
        // The playhead starts where the app's player is: Play goes on from
        // there, and Set here moves the boundary there. A failed open is
        // shown by openPreview.
        setPlayhead(playingAt);
        playheadKnown = true;
        seekPendingMs = playingAt;
        unawaited(seekToPending());
      }
    }
  }

  @protected
  void disposeTransport() {
    replayTimer?.cancel();
    _endedTimer?.cancel();
    _ticker.dispose();
    for (final s in _subscriptions) {
      unawaited(s.cancel());
    }
    final preview = this.preview;
    this.preview = null;
    if (preview != null) unawaited(preview.dispose());
    playhead.dispose();
  }

  // ---------------------------------------------------------------- player

  void _listenTo(ChapterPreviewPlayer preview) {
    _subscriptions.addAll([
      preview.playingStream.listen((playing) {
        if (!mounted) return;
        _endedTimer?.cancel();
        _endedRecently = false;
        if (playing) {
          playheadKnown = true;
          // Playing, the preview is open and where it plays from.
          seekPendingMs = null;
          if (!_ticker.isActive) unawaited(_ticker.start());
        } else {
          _ticker.stop();
          setPlayhead(preview.positionMs);
          if (preview.parked) {
            // A preview stopped by itself. Keep Set here lit a moment so a
            // tap that just missed it is told so, then rebuild without it.
            _endedRecently = true;
            _endedTimer = Timer(const Duration(milliseconds: lateTapMs), () {
              if (mounted) setState(() => _endedRecently = false);
            });
          }
        }
        setState(() => this.playing = playing);
      }),
      preview.positionMsStream.listen((_) {
        if (!playing && mounted) {
          setPlayhead(seekPendingMs ?? preview.positionMs);
        }
      }),
      preview.durationStream.listen(onPreviewDuration),
      preview.activeRangeStream.listen((range) {
        if (!mounted) return;
        // A new preview first clears the old range; keep the button lit.
        if (range == null && rangeRequests > 0) return;
        setState(() => activeMode = range == null ? null : requestedMode);
      }),
    ]);
  }

  @protected
  Future<void> openPreview() async {
    final preview = this.preview;
    if (preview == null) return;
    try {
      await preview.ensureOpen();
    } on StateError catch (e) {
      if (!mounted) return;
      setState(
        () =>
            playerError =
                e.message == 'Could not open the file'
                    ? 'Could not open the file, so listening is not '
                        'available.'
                    : e.message,
      );
      return;
    }
    if (!mounted) return;
    onPreviewDuration(preview.duration);
  }

  @protected
  Future<void> retryOpen() async {
    setState(() => playerError = null);
    await openPreview();
    if (mounted && playerError == null) await seekToPending();
  }

  /// Moves the preview to [seekPendingMs]. A failed open is shown by
  /// [openPreview], and Retry seeks again.
  @protected
  Future<void> seekToPending() async {
    final preview = this.preview;
    final at = seekPendingMs;
    if (preview == null || at == null) return;
    try {
      await preview.seek(at);
    } catch (_) {
      return;
    }
    if (mounted) seekLanded(preview);
  }

  /// Forgets [seekPendingMs] once the preview is there. It stays when the
  /// seek failed or another command overtook it before the file opened.
  @protected
  void seekLanded(ChapterPreviewPlayer preview) {
    final at = seekPendingMs;
    if (at == null) return;
    final length = preview.duration.inMilliseconds;
    final target = length > 0 ? min(at, length) : at;
    if ((preview.positionMs - target).abs() <= 5) seekPendingMs = null;
  }

  @protected
  void setPlayhead(int ms) => playhead.value = ms;

  @protected
  int get playheadMs => seekPendingMs ?? preview?.positionMs ?? playhead.value;

  @protected
  EditorTapState get tapStateNow => (
    ms: playheadMs,
    playing: playing,
    parked: preview?.parked ?? false,
    known: playheadKnown,
  );

  @protected
  void captureDown() {
    _down = tapStateNow;
    _downAt = _clock.elapsedMilliseconds;
  }

  /// The finger lifted or left without a tap: forget it once the tap (if
  /// any) has been handled, so Set here does not stay lit for it.
  @protected
  void releaseDown() {
    scheduleMicrotask(() {
      if (mounted && _down != null) setState(() => _down = null);
    });
  }

  bool get _downFresh => _clock.elapsedMilliseconds - _downAt < 1000;

  /// The playhead and the player's state when the finger touched, if that
  /// was just now; else as they are now.
  @protected
  EditorTapState takeTap() {
    final down = _down;
    _down = null;
    return down != null && _downFresh ? down : tapStateNow;
  }

  /// Whether the playhead was somewhere the user put it: playing, or paused
  /// by them, by a seek or a scrub. Not after a preview ended, when it
  /// rests on the boundary.
  static bool isChosen(EditorTapState tap) =>
      tap.playing || (tap.known && !tap.parked);

  @protected
  bool get playheadChosen => isChosen(tapStateNow);

  /// A finger is on Set here since a moment when the playhead was chosen;
  /// the button stays lit for it even if the preview stops before it lifts.
  @protected
  bool get downPending {
    final down = _down;
    return down != null && isChosen(down) && _downFresh;
  }

  /// A preview stopped by itself just now.
  @protected
  bool get justEnded => _endedRecently && (preview?.parked ?? false);

  /// Whether a tap at [at] during playback came too soon after playback
  /// started on the boundary at [edgeMs] to be a reaction to the change.
  @protected
  bool reactsToStart(int edgeMs, int at) {
    final from = playFromMs;
    return from != null &&
        (edgeMs - from).abs() <= 50 &&
        at >= from &&
        at - from < reactionGuardMs;
  }

  /// Runs a preview command, showing why it failed.
  @protected
  Future<void> guard(Future<void> Function() action) async {
    try {
      await action();
    } on StateError catch (e) {
      showMessage(
        e.message == 'Could not open the file'
            ? 'Could not open the file to play it.'
            : e.message,
      );
    }
  }

  /// Plays [startMs] to [endMs] as [mode] (lit while it plays), resting
  /// on [restMs]; [jumpFromMs] and [jumpToMs] jump over a stretch on the
  /// way (see [ChapterPreviewPlayer.playRange]).
  @protected
  Future<void> playRange(
    int startMs,
    int endMs, {
    M? mode,
    int? restMs,
    int? jumpFromMs,
    int? jumpToMs,
  }) async {
    final preview = this.preview;
    if (preview == null) return;
    replayTimer?.cancel();
    requestedMode = mode;
    if (mode != null) lastMode = mode;
    playheadKnown = true;
    playFromMs = max(0, startMs);
    seekPendingMs = null;
    setState(() => activeMode = mode);
    rangeRequests++;
    try {
      await guard(
        () => preview.playRange(
          max(0, startMs),
          endMs: endMs,
          loop: mode != null && loop,
          restMs: restMs,
          jumpFromMs: jumpFromMs,
          jumpToMs: jumpToMs,
        ),
      );
    } finally {
      rangeRequests--;
    }
    if (mounted && preview.activeRange == null && !playing) {
      setState(() => activeMode = null);
    }
  }

  /// After a change, plays the last listen mode again so the new position
  /// can be heard right away.
  @protected
  void scheduleReplay() {
    if (!autoReplay || preview == null || playerError != null) return;
    replayTimer?.cancel();
    replayTimer = Timer(const Duration(milliseconds: 180), () {
      if (mounted) unawaited(replayLastListen());
    });
  }

  @protected
  Future<void> togglePlay() async {
    final preview = this.preview;
    if (preview == null) return;
    replayTimer?.cancel();
    if (playing) {
      await preview.pause();
      return;
    }
    requestedMode = null;
    playheadKnown = true;
    final pending = seekPendingMs;
    if (pending != null) {
      // The preview is not where the playhead is yet (its file is still
      // opening): Play goes on from the playhead, not from 0.
      await guard(() => preview.seek(pending));
      if (!mounted) return;
      seekLanded(preview);
      if (seekPendingMs != null) return;
    }
    playFromMs = preview.positionMs;
    await guard(preview.play);
  }

  @protected
  Future<void> seekTo(int ms) async {
    final preview = this.preview;
    if (preview == null) return;
    replayTimer?.cancel();
    requestedMode = null;
    final target = max(0, min(ms, transportDurationMs));
    playFromMs = target;
    seekPendingMs = target;
    setState(() => playheadKnown = true);
    setPlayhead(target);
    await guard(() => preview.seek(target));
    if (mounted) seekLanded(preview);
  }

  /// Keeps the playhead with a boundary that moved from [from] to [to]: a
  /// preview resting on [from] rests on [to] instead, and with [park] a
  /// paused playhead moves there (so a later Set here cannot undo the
  /// move).
  @protected
  void followBoundary(int from, int to, {required bool park}) {
    final preview = this.preview;
    if (preview == null || playerError != null) return;
    if (preview.activeRange != null) {
      if (preview.restMs == from) preview.moveRest(to);
      return;
    }
    if (!park || playing || rangeRequests > 0) return;
    setPlayhead(to);
    seekPendingMs = to;
    unawaited(
      guard(() => preview.seek(to, park: true)).then((_) {
        if (mounted) seekLanded(preview);
      }),
    );
  }

  @protected
  void showMessage(String text, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          action: action,
          duration: const Duration(seconds: 3),
        ),
      );
  }
}
