import 'package:audio_session/audio_session.dart' show AudioSession;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:woolytube/services/audio_focus_controller.dart';
import 'package:woolytube/services/becoming_noisy_events.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late PlatformBecomingNoisyEvents events;

  setUp(() {
    events = PlatformBecomingNoisyEvents();
  });

  tearDown(() async {
    await events.dispose();
  });

  test('becomingNoisy from Android is passed on', () async {
    var seen = 0;
    final subscription = events.events.listen((_) => seen++);
    await messenger.handlePlatformMessage(
      PlatformBecomingNoisyEvents.channelName,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('becomingNoisy'),
      ),
      (_) {},
    );
    await pumpEventQueue();
    await subscription.cancel();

    expect(seen, 1);
  });

  test('unknown methods are refused', () async {
    expect(
      () => events.handlePlatformCall(const MethodCall('foo')),
      throwsA(isA<MissingPluginException>()),
    );
  });

  group('hasHeadsetOutput', () {
    tearDown(() {
      messenger.setMockMethodCallHandler(
        const MethodChannel(PlatformBecomingNoisyEvents.channelName),
        null,
      );
    });

    test('asks Android', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(
        const MethodChannel(PlatformBecomingNoisyEvents.channelName),
        (call) async {
          calls.add(call.method);
          return true;
        },
      );

      expect(await events.hasHeadsetOutput(), isTrue);
      expect(calls, ['hasHeadsetOutput']);
    });

    test('is unknown without the app\'s plugin', () async {
      expect(await events.hasHeadsetOutput(), isNull);
    });

    test('is unknown when Android fails', () async {
      messenger.setMockMethodCallHandler(
        const MethodChannel(PlatformBecomingNoisyEvents.channelName),
        (call) async => throw PlatformException(code: 'ERROR'),
      );

      expect(await events.hasHeadsetOutput(), isNull);
    });

    test('the playback session asks through the app\'s channel', () async {
      messenger.setMockMethodCallHandler(
        const MethodChannel(PlatformBecomingNoisyEvents.channelName),
        (call) async => false,
      );
      final session = PlatformPlaybackAudioSession(
        await AudioSession.instance,
        headsetOutput: events.hasHeadsetOutput,
      );

      expect(await session.hasHeadsetOutput(), isFalse);
      expect(
        await PlatformPlaybackAudioSession(
          await AudioSession.instance,
        ).hasHeadsetOutput(),
        isNull,
      );
    });
  });

  test('the playback session passes the app\'s unplug events on', () async {
    final session = PlatformPlaybackAudioSession(
      await AudioSession.instance,
      appBecomingNoisy: events.events,
    );
    var seen = 0;
    final subscription = session.becomingNoisyStream.listen((_) => seen++);
    await events.handlePlatformCall(const MethodCall('becomingNoisy'));
    await pumpEventQueue();
    await subscription.cancel();

    expect(seen, 1);
  });
}
