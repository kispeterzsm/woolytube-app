import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:woolytube/services/call_state_monitor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(PlatformPhoneCallStates.channelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late PlatformPhoneCallStates states;
  late List<MethodCall> calls;

  setUp(() {
    calls = [];
    states = PlatformPhoneCallStates();
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await states.dispose();
  });

  void answerStart(Object? result) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return result;
    });
  }

  test('start reports what the phone said', () async {
    answerStart('started');
    expect(await states.start(), CallMonitorStart.started);
    answerStart('noPermission');
    expect(await states.start(), CallMonitorStart.noPermission);
    answerStart('unavailable');
    expect(await states.start(), CallMonitorStart.unavailable);
    expect(calls.map((call) => call.method), ['start', 'start', 'start']);
  });

  test('without the Android side, calls cannot be watched', () async {
    expect(await states.start(), CallMonitorStart.unavailable);
    await states.stop();
  });

  test('a failing Android side cannot watch calls', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'boom');
    });
    expect(await states.start(), CallMonitorStart.unavailable);
  });

  test('stop reaches the Android side', () async {
    answerStart(null);
    await states.stop();
    expect(calls.single.method, 'stop');
  });

  test('call states from Android are passed on, unknown ones not', () async {
    final seen = <PhoneCallState>[];
    final subscription = states.states.listen(seen.add);
    for (final state in ['ringing', 'offhook', 'busy', 'idle']) {
      await states.handlePlatformCall(MethodCall('callStateChanged', state));
    }
    await pumpEventQueue();
    await subscription.cancel();

    expect(seen, [
      PhoneCallState.ringing,
      PhoneCallState.offhook,
      PhoneCallState.idle,
    ]);
  });

  test('call states arrive through the channel', () async {
    final seen = <PhoneCallState>[];
    final subscription = states.states.listen(seen.add);
    await messenger.handlePlatformMessage(
      PlatformPhoneCallStates.channelName,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('callStateChanged', 'ringing'),
      ),
      (_) {},
    );
    await pumpEventQueue();
    await subscription.cancel();

    expect(seen, [PhoneCallState.ringing]);
  });
}
