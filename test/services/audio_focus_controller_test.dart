import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:woolytube/services/audio_focus_controller.dart';
import 'package:woolytube/services/call_state_monitor.dart';

import 'playback_fakes.dart';

void main() {
  late FakeAudioSession session;
  late bool isPlaying;
  late int pauseCount;
  late int resumeCount;
  late AudioFocusController controller;

  AudioFocusController build({
    Duration resumeAfterCallDelay = const Duration(seconds: 1),
  }) => AudioFocusController(
    session: session,
    pausePlayback: () async {
      pauseCount++;
      isPlaying = false;
    },
    // Like PlaybackService.resume, which asks for focus first.
    resumePlayback: () async {
      if (!await controller.requestFocus()) return;
      resumeCount++;
      isPlaying = true;
    },
    isPlaying: () => isPlaying,
    resumeAfterCallDelay: resumeAfterCallDelay,
  );

  setUp(() {
    session = FakeAudioSession();
    isPlaying = false;
    pauseCount = 0;
    resumeCount = 0;
    controller = build();
  });

  tearDown(() async {
    await controller.dispose();
    await session.dispose();
  });

  test('permanent focus loss pauses, abandons focus, never resumes', () async {
    await controller.initialize(enabled: true);
    isPlaying = true;

    expect(await controller.requestFocus(), isTrue);
    session.interrupt(begin: true, type: AudioInterruptionType.unknown);
    await pumpEventQueue();

    expect(session.activeChanges, [true, false]);
    expect(pauseCount, 1);

    session.interrupt(begin: false, type: AudioInterruptionType.pause);
    await pumpEventQueue();
    expect(resumeCount, 0);
  });

  test('transient loss pauses, keeps focus, and resumes on end', () async {
    await controller.initialize(enabled: true);
    isPlaying = true;
    await controller.requestFocus();

    session.interrupt(begin: true, type: AudioInterruptionType.pause);
    await pumpEventQueue();
    expect(pauseCount, 1);
    expect(session.activeChanges, [true], reason: 'focus must be kept');

    session.interrupt(begin: false, type: AudioInterruptionType.pause);
    await pumpEventQueue();
    expect(resumeCount, 1);
    expect(isPlaying, isTrue);
  });

  test('transient loss while paused does not resume on end', () async {
    await controller.initialize(enabled: true);
    isPlaying = false;
    await controller.requestFocus();

    session.interrupt(begin: true, type: AudioInterruptionType.pause);
    session.interrupt(begin: false, type: AudioInterruptionType.pause);
    await pumpEventQueue();

    expect(pauseCount, 0);
    expect(resumeCount, 0);
  });

  test(
    'a manual focus request during a call cancels the auto-resume',
    () async {
      await controller.initialize(enabled: true);
      isPlaying = true;
      await controller.requestFocus();

      session.interrupt(begin: true, type: AudioInterruptionType.pause);
      await pumpEventQueue();
      expect(pauseCount, 1);

      // The user pressed play again while the call was still active.
      await controller.requestFocus();
      isPlaying = true;
      session.interrupt(begin: false, type: AudioInterruptionType.pause);
      await pumpEventQueue();

      expect(resumeCount, 0);
    },
  );

  test('duck events never pause playback', () async {
    await controller.initialize(enabled: true);
    isPlaying = true;
    await controller.requestFocus();

    session.interrupt(begin: true, type: AudioInterruptionType.duck);
    session.interrupt(begin: false, type: AudioInterruptionType.duck);
    await pumpEventQueue();

    expect(pauseCount, 0);
    expect(resumeCount, 0);
    expect(session.activeChanges, [true]);
  });

  test('disabled option allows playback without taking focus', () async {
    await controller.initialize(enabled: false);
    isPlaying = true;

    expect(await controller.requestFocus(), isTrue);
    session.interrupt(begin: true, type: AudioInterruptionType.unknown);
    session.interrupt(begin: true, type: AudioInterruptionType.pause);
    await pumpEventQueue();

    expect(session.activeChanges, isEmpty);
    expect(pauseCount, 0);
  });

  test('becoming noisy pauses even when the option is disabled', () async {
    await controller.initialize(enabled: false);
    isPlaying = true;

    session.becomeNoisy();
    await pumpEventQueue();

    expect(pauseCount, 1);
    expect(isPlaying, isFalse);
  });

  test('becoming noisy pauses, abandons focus, and cancels resume', () async {
    await controller.initialize(enabled: true);
    isPlaying = true;
    await controller.requestFocus();

    session.interrupt(begin: true, type: AudioInterruptionType.pause);
    await pumpEventQueue();
    session.becomeNoisy();
    await pumpEventQueue();
    session.interrupt(begin: false, type: AudioInterruptionType.pause);
    await pumpEventQueue();

    expect(pauseCount, 2);
    expect(resumeCount, 0);
    expect(session.activeChanges, [true, false]);
  });

  test('changing the option applies while playback is active', () async {
    await controller.initialize(enabled: false);
    isPlaying = true;

    await controller.setEnabled(true);
    await controller.setEnabled(false);

    expect(session.activeChanges, [true, false]);
  });

  test('Play during a transient loss asks Android again', () async {
    await controller.initialize(enabled: true);
    isPlaying = true;
    await controller.requestFocus();
    session.interrupt(begin: true, type: AudioInterruptionType.pause);
    await pumpEventQueue();

    expect(await controller.requestFocus(), isTrue);
    expect(session.activeChanges, [true, false, true]);

    // Granted afresh: the next request needs no new question.
    expect(await controller.requestFocus(), isTrue);
    expect(session.activeChanges, [true, false, true]);
  });

  test('Play refused during a call does not play and asks again', () async {
    await controller.initialize(enabled: true);
    isPlaying = true;
    await controller.requestFocus();
    session.interrupt(begin: true, type: AudioInterruptionType.pause);
    await pumpEventQueue();

    session.grantFocus = false;
    expect(await controller.requestFocus(), isFalse);
    // The refused request is dropped so the next one reaches Android.
    expect(session.activeChanges, [true, false, false]);
    expect(await controller.requestFocus(), isFalse);

    session.grantFocus = true;
    expect(await controller.requestFocus(), isTrue);
    expect(session.activeChanges.last, isTrue);
  });

  group('pause while the phone rings', () {
    setUp(() async {
      await controller.dispose();
      controller = build(resumeAfterCallDelay: Duration.zero);
    });

    Future<void> call(PhoneCallState state) async {
      await controller.handleCallState(state);
      await pumpEventQueue();
    }

    Future<void> focus({required bool begin}) async {
      session.interrupt(begin: begin, type: AudioInterruptionType.pause);
      await pumpEventQueue();
    }

    Future<void> startPlaying() async {
      await controller.initialize(enabled: true);
      isPlaying = true;
      await controller.requestFocus();
    }

    test('a missed or declined call pauses, keeps focus, resumes', () async {
      await startPlaying();

      await call(PhoneCallState.ringing);
      expect(pauseCount, 1);
      expect(isPlaying, isFalse);
      expect(session.activeChanges, [true], reason: 'focus is kept');

      await call(PhoneCallState.idle);
      expect(resumeCount, 1);
      expect(isPlaying, isTrue);
      expect(session.activeChanges, [true]);
    });

    test('ringing while paused neither pauses nor resumes', () async {
      await controller.initialize(enabled: true);

      await call(PhoneCallState.ringing);
      await call(PhoneCallState.idle);

      expect(pauseCount, 0);
      expect(resumeCount, 0);
    });

    test('an answered call resumes on the focus return after idle', () async {
      await startPlaying();

      await call(PhoneCallState.ringing);
      await call(PhoneCallState.offhook);
      await focus(begin: true);
      await call(PhoneCallState.idle);
      expect(resumeCount, 0, reason: 'the call still holds focus');

      await focus(begin: false);
      expect(resumeCount, 1);
      expect(pauseCount, 1);
    });

    test(
      'an answered call whose focus returns first resumes on idle',
      () async {
        await startPlaying();

        await call(PhoneCallState.ringing);
        await call(PhoneCallState.offhook);
        await focus(begin: true);
        await focus(begin: false);
        expect(resumeCount, 0);

        await call(PhoneCallState.idle);
        expect(resumeCount, 1);
      },
    );

    test('an audible ring that takes focus first resumes once', () async {
      await startPlaying();

      await focus(begin: true);
      await call(PhoneCallState.ringing);
      await call(PhoneCallState.idle);
      await focus(begin: false);

      expect(pauseCount, 1);
      expect(resumeCount, 1);
    });

    test('an audible ring reported first resumes once, in any order', () async {
      await startPlaying();

      await call(PhoneCallState.ringing);
      await focus(begin: true);
      await focus(begin: false);
      await call(PhoneCallState.idle);

      expect(pauseCount, 1);
      expect(resumeCount, 1);
    });

    test('pausing during the ring keeps playback paused', () async {
      await startPlaying();

      await call(PhoneCallState.ringing);
      await controller.abandonFocus();
      await call(PhoneCallState.idle);

      expect(resumeCount, 0);
      expect(isPlaying, isFalse);
    });

    test('playing during the ring adds no resume', () async {
      await startPlaying();

      await call(PhoneCallState.ringing);
      await controller.requestFocus();
      isPlaying = true;
      await call(PhoneCallState.idle);

      expect(resumeCount, 0);
    });

    test('a permanent focus loss during the ring cancels the resume', () async {
      await startPlaying();

      await call(PhoneCallState.ringing);
      session.interrupt(begin: true, type: AudioInterruptionType.unknown);
      await pumpEventQueue();
      await call(PhoneCallState.idle);

      expect(resumeCount, 0);
    });

    test('works without the pause for other apps option', () async {
      await controller.initialize(enabled: false);
      isPlaying = true;
      await controller.requestFocus();

      await call(PhoneCallState.ringing);
      expect(pauseCount, 1);
      await call(PhoneCallState.idle);

      expect(resumeCount, 1);
      expect(session.activeChanges, isEmpty);
    });

    test('an outgoing call is left to audio focus', () async {
      await startPlaying();

      await call(PhoneCallState.offhook);
      await call(PhoneCallState.idle);

      expect(pauseCount, 0);
      expect(resumeCount, 0);
    });

    test('a repeated ringing report keeps the pending resume', () async {
      await startPlaying();

      await call(PhoneCallState.ringing);
      await call(PhoneCallState.ringing);
      await call(PhoneCallState.idle);

      expect(pauseCount, 1);
      expect(resumeCount, 1);
    });

    test('a second call ringing during a call changes nothing', () async {
      await startPlaying();

      await call(PhoneCallState.ringing);
      await call(PhoneCallState.offhook);
      await call(PhoneCallState.ringing);
      await call(PhoneCallState.idle);

      expect(pauseCount, 1);
      expect(resumeCount, 1);
    });

    test('turning the setting off cancels the resume', () async {
      await startPlaying();

      await call(PhoneCallState.ringing);
      controller.cancelCallResume();
      await call(PhoneCallState.idle);

      expect(resumeCount, 0);
    });

    test('unplugging headphones during the ring cancels the resume', () async {
      await startPlaying();

      await call(PhoneCallState.ringing);
      session.becomeNoisy();
      await pumpEventQueue();
      await call(PhoneCallState.idle);

      expect(resumeCount, 0);
    });

    test('unplugging during the ring cancels the resume without the pause for '
        'other apps option', () async {
      await controller.initialize(enabled: false);
      isPlaying = true;
      await controller.requestFocus();

      await call(PhoneCallState.ringing);
      session.becomeNoisy();
      await pumpEventQueue();
      await call(PhoneCallState.idle);

      expect(resumeCount, 0);
      expect(pauseCount, 2, reason: 'the ring and the unplug');
      expect(isPlaying, isFalse);
      expect(session.activeChanges, isEmpty);
    });

    group('headphones and a ring that holds no focus', () {
      // A vibrate or silent ring with the pause for other apps option off:
      // nothing plays and nobody holds focus, so Android sends no
      // becoming-noisy event when the headphones go.
      Future<void> startPlayingWithoutFocus() async {
        await controller.initialize(enabled: false);
        isPlaying = true;
        await controller.requestFocus();
      }

      test('headphones gone at the end cancel the resume', () async {
        await startPlayingWithoutFocus();
        session.headsetOutput = true;

        await call(PhoneCallState.ringing);
        session.headsetOutput = false;
        await call(PhoneCallState.idle);

        expect(pauseCount, 1);
        expect(resumeCount, 0);
        expect(isPlaying, isFalse);
      });

      test('headphones still there resume', () async {
        await startPlayingWithoutFocus();
        session.headsetOutput = true;

        await call(PhoneCallState.ringing);
        await call(PhoneCallState.idle);

        expect(resumeCount, 1);
        expect(isPlaying, isTrue);
      });

      test('no headphones at the ring resume as before', () async {
        await startPlayingWithoutFocus();
        session.headsetOutput = false;

        await call(PhoneCallState.ringing);
        session.headsetOutput = true;
        await call(PhoneCallState.idle);

        expect(resumeCount, 1);
      });

      test('outputs Android cannot tell resume as before', () async {
        await startPlayingWithoutFocus();
        session.headsetOutput = true;

        await call(PhoneCallState.ringing);
        session.headsetOutput = null;
        await call(PhoneCallState.idle);
        expect(resumeCount, 1);

        session.headsetOutput = null;
        await call(PhoneCallState.ringing);
        session.headsetOutput = false;
        await call(PhoneCallState.idle);
        expect(resumeCount, 2);
      });

      test(
        'a ring while the outputs are checked waits for that call',
        () async {
          await startPlayingWithoutFocus();
          session.headsetOutput = true;

          await call(PhoneCallState.ringing);
          final gate = session.headsetOutputGate = Completer<void>();
          final idle = controller.handleCallState(PhoneCallState.idle);
          await pumpEventQueue();
          await call(PhoneCallState.ringing);
          gate.complete();
          await idle;
          await pumpEventQueue();
          expect(resumeCount, 0, reason: 'the second call is still ringing');

          session.headsetOutputGate = null;
          await call(PhoneCallState.idle);
          expect(resumeCount, 1);
          expect(pauseCount, 1);
        },
      );

      test(
        'pausing while the outputs are checked keeps playback paused',
        () async {
          await startPlayingWithoutFocus();
          session.headsetOutput = true;

          await call(PhoneCallState.ringing);
          final gate = session.headsetOutputGate = Completer<void>();
          final idle = controller.handleCallState(PhoneCallState.idle);
          await pumpEventQueue();
          // The user pauses before the check is done.
          await controller.abandonFocus();
          gate.complete();
          await idle;
          await pumpEventQueue();

          expect(resumeCount, 0);
          expect(isPlaying, isFalse);
        },
      );
    });

    test('a Play refused during the call keeps the resume', () async {
      await startPlaying();

      await call(PhoneCallState.ringing);
      await call(PhoneCallState.offhook);
      await focus(begin: true);
      session.grantFocus = false;
      expect(await controller.requestFocus(), isFalse);
      session.grantFocus = true;
      await call(PhoneCallState.idle);

      expect(resumeCount, 1);
      expect(isPlaying, isTrue);
    });

    test(
      'a Play refused during an outgoing call still resumes after it',
      () async {
        await startPlaying();

        await call(PhoneCallState.offhook);
        await focus(begin: true);
        expect(pauseCount, 1);
        session.grantFocus = false;
        expect(await controller.requestFocus(), isFalse);
        session.grantFocus = true;
        await call(PhoneCallState.idle);

        expect(resumeCount, 1);
        expect(isPlaying, isTrue);
      },
    );

    test('pausing after a refused Play keeps playback paused', () async {
      await startPlaying();

      await call(PhoneCallState.ringing);
      await call(PhoneCallState.offhook);
      await focus(begin: true);
      session.grantFocus = false;
      expect(await controller.requestFocus(), isFalse);
      session.grantFocus = true;
      await controller.abandonFocus();
      await call(PhoneCallState.idle);

      expect(resumeCount, 0);
      expect(isPlaying, isFalse);
    });
  });

  test('the resume after a call waits a moment and a new ring stops it', () {
    fakeAsync((async) {
      controller.initialize(enabled: true);
      isPlaying = true;
      controller.requestFocus();
      async.flushMicrotasks();

      controller.handleCallState(PhoneCallState.ringing);
      async.flushMicrotasks();
      controller.handleCallState(PhoneCallState.idle);
      async.elapse(const Duration(milliseconds: 900));
      expect(resumeCount, 0);
      async.elapse(const Duration(milliseconds: 200));
      expect(resumeCount, 1);

      controller.handleCallState(PhoneCallState.ringing);
      async.flushMicrotasks();
      expect(pauseCount, 2);
      controller.handleCallState(PhoneCallState.idle);
      async.elapse(const Duration(milliseconds: 500));
      // Rings again before the resume: waits for that call to end.
      controller.handleCallState(PhoneCallState.ringing);
      async.elapse(const Duration(seconds: 2));
      expect(resumeCount, 1);
      expect(pauseCount, 2);

      controller.handleCallState(PhoneCallState.idle);
      async.elapse(const Duration(seconds: 1));
      expect(resumeCount, 2);
    });
  });

  test('headphones gone during the delay cancel the resume', () {
    fakeAsync((async) {
      controller.initialize(enabled: false);
      isPlaying = true;
      session.headsetOutput = true;
      controller.requestFocus();
      async.flushMicrotasks();

      controller.handleCallState(PhoneCallState.ringing);
      async.flushMicrotasks();
      controller.handleCallState(PhoneCallState.idle);
      async.elapse(const Duration(milliseconds: 500));
      session.headsetOutput = false;
      async.elapse(const Duration(seconds: 1));

      expect(resumeCount, 0);
      expect(isPlaying, isFalse);
    });
  });

  test('the headphones at the first ring count after a second ring', () {
    fakeAsync((async) {
      controller.initialize(enabled: false);
      isPlaying = true;
      session.headsetOutput = true;
      controller.requestFocus();
      async.flushMicrotasks();

      controller.handleCallState(PhoneCallState.ringing);
      async.flushMicrotasks();
      controller.handleCallState(PhoneCallState.idle);
      async.elapse(const Duration(milliseconds: 500));
      controller.handleCallState(PhoneCallState.ringing);
      async.flushMicrotasks();
      session.headsetOutput = false;
      controller.handleCallState(PhoneCallState.idle);
      async.elapse(const Duration(seconds: 2));

      expect(resumeCount, 0);
      expect(pauseCount, 1);
    });
  });

  test('a focus loss during the delay hands the resume to focus', () {
    fakeAsync((async) {
      controller.initialize(enabled: true);
      isPlaying = true;
      controller.requestFocus();
      async.flushMicrotasks();

      controller.handleCallState(PhoneCallState.ringing);
      async.flushMicrotasks();
      controller.handleCallState(PhoneCallState.idle);
      async.elapse(const Duration(milliseconds: 300));
      session.interrupt(begin: true, type: AudioInterruptionType.pause);
      async.elapse(const Duration(seconds: 2));
      expect(resumeCount, 0);

      session.interrupt(begin: false, type: AudioInterruptionType.pause);
      async.flushMicrotasks();
      expect(resumeCount, 1);
    });
  });
}
