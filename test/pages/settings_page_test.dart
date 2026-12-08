import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:woolytube/pages/debug_log_page.dart';
import 'package:woolytube/pages/settings_page.dart';
import 'package:woolytube/providers/lifecycle_provider.dart';
import 'package:woolytube/providers/playback_providers.dart';
import 'package:woolytube/providers/providers.dart';
import 'package:woolytube/services/app_settings_service.dart';
import 'package:woolytube/services/call_state_monitor.dart';
import 'package:woolytube/services/library_export_service.dart';
import 'package:woolytube/services/phone_permission.dart';
import 'package:woolytube/services/playback_service.dart';
import 'package:woolytube/widgets/settings_section_header.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const backgroundChannel = MethodChannel('com.woolytube/background');

  setUp(() {
    // Saving some settings reschedules the background update.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(backgroundChannel, (call) async => null);
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'WoolyTube',
      packageName: 'com.woolytube',
      version: '1.4.2',
      buildNumber: '1',
      buildSignature: '',
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(backgroundChannel, null);
  });

  Future<void> pumpSettings(
    WidgetTester tester, {
    List<Override> overrides = const [],
  }) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides,
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('sections run update, downloads, backup, sound, playback', (
    tester,
  ) async {
    await pumpSettings(tester);
    double top(Finder finder) => tester.getTopLeft(finder).dy;
    final headers = [
      'Update',
      'Downloads and updates',
      'Backup and restore',
      'Sound',
      'Playback',
      'Troubleshooting',
    ];
    final tops = [
      for (final header in headers)
        top(find.widgetWithText(SettingsSectionHeader, header)),
    ];
    expect(tops, orderedEquals([...tops]..sort()));

    // The app update comes first, before any section of settings.
    expect(
      top(find.byKey(const ValueKey('app-update'))),
      lessThan(top(find.text('Downloads and updates'))),
    );
    // Each row stays under its own header.
    expect(
      top(find.text('Update playlists on mobile data')),
      inExclusiveRange(tops[1], tops[2]),
    );
    expect(
      top(find.text('Downloader (yt-dlp)')),
      inExclusiveRange(tops[1], tops[2]),
    );
    expect(
      top(find.byKey(const ValueKey('restore-settings'))),
      inExclusiveRange(tops[2], tops[3]),
    );
    expect(
      top(find.text('Pause when other apps play sound')),
      inExclusiveRange(tops[4], tops[5]),
    );
    expect(top(find.byKey(const ValueKey('debug-log'))), greaterThan(tops[5]));
  });

  testWidgets('Labels sit under Library, between downloads and backup', (
    tester,
  ) async {
    await pumpSettings(tester);
    double top(Finder finder) => tester.getTopLeft(finder).dy;
    final library = top(find.widgetWithText(SettingsSectionHeader, 'Library'));
    expect(
      library,
      greaterThan(
        top(
          find.widgetWithText(SettingsSectionHeader, 'Downloads and updates'),
        ),
      ),
    );
    expect(
      top(find.byKey(const ValueKey('settings-labels'))),
      inExclusiveRange(
        library,
        top(find.widgetWithText(SettingsSectionHeader, 'Backup and restore')),
      ),
    );
  });

  testWidgets('subtitles are a playlist setting, not an app setting', (
    tester,
  ) async {
    await pumpSettings(tester);
    expect(find.text('Download subtitles'), findsNothing);
    expect(find.text('Subtitle languages'), findsNothing);
  });

  testWidgets('shows the app version and opens the debug log', (tester) async {
    await pumpSettings(tester);
    expect(find.text('WoolyTube 1.4.2'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('debug-log')));
    await tester.pumpAndSettle();
    expect(find.byType(DebugLogPage), findsOneWidget);
  });

  testWidgets('Shuffle and autoplay are per playlist or the same for all', (
    tester,
  ) async {
    final player = _Player();
    await pumpSettings(
      tester,
      overrides: [playbackServiceProvider.overrideWithValue(player)],
    );
    double top(Finder finder) => tester.getTopLeft(finder).dy;
    final row = find.byKey(const ValueKey('playback-modes-scope'));
    expect(find.text('Shuffle and autoplay'), findsOneWidget);
    // Under Playback, after the pause setting.
    expect(
      top(row),
      inExclusiveRange(
        top(find.text('Pause when other apps play sound')),
        top(find.widgetWithText(SettingsSectionHeader, 'Troubleshooting')),
      ),
    );
    SegmentedButton<bool> button() => tester.widget<SegmentedButton<bool>>(
      find.descendant(of: row, matching: find.byType(SegmentedButton<bool>)),
    );
    expect(button().selected, {true});
    expect(find.textContaining('Remember per playlist'), findsOneWidget);
    // Tapping one search result uses (and saves) its playlist's own;
    // only songs from several playlists use the shared ones.
    expect(
      find.textContaining('also when you play its songs from search'),
      findsOneWidget,
    );
    expect(
      find.textContaining('from several playlists at once'),
      findsOneWidget,
    );

    await tester.tap(find.text('Same for all'));
    await tester.pumpAndSettle();
    expect(player.modesPerPlaylistChoices, [false]);
    expect(button().selected, {false});
    expect(find.textContaining('Same for all playlists'), findsOneWidget);
    expect(find.textContaining('Remember per playlist'), findsNothing);
  });

  group('Pause while the phone rings', () {
    final tile = find.byKey(const ValueKey('pause-while-ringing'));
    SwitchListTile ringSwitch(WidgetTester tester) =>
        tester.widget<SwitchListTile>(tile);
    Future<bool?> stored() async => (await SharedPreferences.getInstance())
        .getBool(AppSettingsService.pauseWhileRingingKey);

    Future<(_Player, _PhonePermission)> pump(
      WidgetTester tester, {
      bool granted = false,
      PhonePermissionResult answer = PhonePermissionResult.granted,
    }) async {
      final player = _Player();
      final permission =
          _PhonePermission()
            ..granted = granted
            ..answer = answer;
      await pumpSettings(
        tester,
        overrides: [
          playbackServiceProvider.overrideWithValue(player),
          phonePermissionProvider.overrideWithValue(permission),
        ],
      );
      return (player, permission);
    }

    testWidgets('is off by default, right under the pause setting', (
      tester,
    ) async {
      await pump(tester);
      double top(Finder finder) => tester.getTopLeft(finder).dy;

      expect(ringSwitch(tester).value, isFalse);
      expect(
        find.text(
          'Even on vibrate or silent. Plays on if you miss or decline the '
          'call.',
        ),
        findsOneWidget,
      );
      expect(
        top(tile),
        inExclusiveRange(
          top(find.text('Pause when other apps play sound')),
          top(find.byKey(const ValueKey('playback-modes-scope'))),
        ),
      );
    });

    testWidgets('turns on at once when call access is allowed', (tester) async {
      final (player, permission) = await pump(tester, granted: true);

      await tester.tap(tile);
      await tester.pumpAndSettle();

      expect(find.text('Allow call access?'), findsNothing);
      expect(permission.requests, 0);
      expect(ringSwitch(tester).value, isTrue);
      expect(await stored(), isTrue);
      expect(player.pauseWhileRinging, [true]);
    });

    testWidgets('explains call access before Android asks', (tester) async {
      final (player, permission) = await pump(tester);

      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.text('Allow call access?'), findsOneWidget);
      expect(find.textContaining('make and manage phone calls'), findsOne);
      expect(permission.requests, 0);

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(permission.requests, 1);
      expect(ringSwitch(tester).value, isTrue);
      expect(await stored(), isTrue);
      expect(player.pauseWhileRinging, [true]);
    });

    testWidgets('Not now leaves it off without asking Android', (tester) async {
      final (player, permission) = await pump(tester);

      await tester.tap(tile);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();

      expect(permission.requests, 0);
      expect(ringSwitch(tester).value, isFalse);
      expect(await stored(), isNull);
      expect(player.pauseWhileRinging, isEmpty);
    });

    testWidgets('stays off and says why when call access is denied', (
      tester,
    ) async {
      final (player, _) = await pump(
        tester,
        answer: PhonePermissionResult.denied,
      );

      await tester.tap(tile);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Pause while the phone rings stays off: call access was not '
          'allowed.',
        ),
        findsOneWidget,
      );
      expect(ringSwitch(tester).value, isFalse);
      expect(await stored(), isNull);
      expect(player.pauseWhileRinging, isEmpty);
    });

    testWidgets('offers Android settings when access is denied for good', (
      tester,
    ) async {
      final (_, permission) = await pump(
        tester,
        answer: PhonePermissionResult.permanentlyDenied,
      );

      await tester.tap(tile);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          "Call access is turned off for WoolyTube in Android's "
          'settings.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Open settings'));
      await tester.pumpAndSettle();
      expect(permission.settingsOpened, 1);
      expect(ringSwitch(tester).value, isFalse);
      expect(await stored(), isNull);
    });

    testWidgets('shows off with a warning when access was taken away', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        AppSettingsService.pauseWhileRingingKey: true,
      });
      final (_, permission) = await pump(tester);

      expect(ringSwitch(tester).value, isFalse);
      expect(
        find.text(
          'Off: WoolyTube may no longer see calls. Turn on to allow it again.',
        ),
        findsOneWidget,
      );

      // Allowed again in Android's settings, then back to the app.
      permission.granted = true;
      final container = ProviderScope.containerOf(
        tester.element(find.byType(SettingsPage)),
      );
      container.read(appLifecycleProvider.notifier).state =
          AppLifecycleState.paused;
      container.read(appLifecycleProvider.notifier).state =
          AppLifecycleState.resumed;
      await tester.pumpAndSettle();
      expect(ringSwitch(tester).value, isTrue);
    });

    testWidgets('turns off and tells the player', (tester) async {
      SharedPreferences.setMockInitialValues({
        AppSettingsService.pauseWhileRingingKey: true,
      });
      final (player, _) = await pump(tester, granted: true);
      expect(ringSwitch(tester).value, isTrue);

      await tester.tap(tile);
      await tester.pumpAndSettle();

      expect(ringSwitch(tester).value, isFalse);
      expect(await stored(), isFalse);
      expect(player.pauseWhileRinging, [false]);
    });
  });

  testWidgets('restoring settings asks first, then shows and applies them', (
    tester,
  ) async {
    final player = _Player();
    await pumpSettings(
      tester,
      overrides: [
        libraryExportServiceProvider.overrideWithValue(_Exporter()),
        playbackServiceProvider.overrideWithValue(player),
      ],
    );
    SwitchListTile pauseSwitch() => tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, 'Pause when other apps play sound'),
    );
    expect(pauseSwitch().value, isTrue);

    await tester.tap(find.byKey(const ValueKey('restore-settings')));
    await tester.pumpAndSettle();
    expect(find.text('Restore settings?'), findsOneWidget);
    await tester.tap(find.text('Restore'));
    await tester.pumpAndSettle();

    expect(find.text('Restored 2 settings.'), findsOneWidget);
    expect(pauseSwitch().value, isFalse);
    expect(
      tester
          .widget<SwitchListTile>(
            find.widgetWithText(
              SwitchListTile,
              'Update playlists on mobile data',
            ),
          )
          .value,
      isTrue,
    );
    expect(player.pauseOnInterruption, [false]);
  });

  testWidgets('a restore that ends after Settings closed still reaches the '
      'player', (tester) async {
    final player = _Player();
    final exporter = _Exporter()..gate = Completer<void>();
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          libraryExportServiceProvider.overrideWithValue(exporter),
          playbackServiceProvider.overrideWithValue(player),
        ],
        child: MaterialApp(
          navigatorKey: navigatorKey,
          home: const Scaffold(body: Text('home marker')),
        ),
      ),
    );
    navigatorKey.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('restore-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Restore'));
    await tester.pump();

    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('home marker'), findsOneWidget);
    exporter.gate!.complete();
    await tester.pumpAndSettle();

    expect(player.pauseOnInterruption, [false]);
    expect(find.text('Restored 2 settings.'), findsOneWidget);
  });

  testWidgets('the audio setting stays saved when the player cannot take it '
      'right away', (tester) async {
    final player = _Player()..fail = true;
    await pumpSettings(
      tester,
      overrides: [playbackServiceProvider.overrideWithValue(player)],
    );
    final row = find.widgetWithText(
      SwitchListTile,
      'Pause when other apps play sound',
    );

    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(tester.widget<SwitchListTile>(row).value, isFalse);
    expect(await AppSettingsService().getPauseOnAudioInterruption(), isFalse);
    expect(
      find.textContaining('applies after the app restarts'),
      findsOneWidget,
    );
  });
}

class _Exporter implements LibraryExportService {
  /// When set, the restore waits for it.
  Completer<void>? gate;

  @override
  Future<int?> restoreSettings({String? folder}) async {
    await gate?.future;
    return AppSettingsService().importSettings({
      AppSettingsService.pauseOnAudioInterruptionKey: false,
      AppSettingsService.autoDownloadWithMobileDataKey: true,
    });
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PhonePermission implements PhonePermission {
  bool granted = false;
  PhonePermissionResult answer = PhonePermissionResult.granted;
  int requests = 0;
  int settingsOpened = 0;

  @override
  Future<bool> isGranted() async => granted;

  @override
  Future<PhonePermissionResult> request() async {
    requests++;
    granted = answer == PhonePermissionResult.granted;
    return answer;
  }

  @override
  Future<void> openSettings() async {
    settingsOpened++;
  }
}

class _Player implements PlaybackService {
  final pauseOnInterruption = <bool>[];
  final pauseWhileRinging = <bool>[];

  @override
  Future<CallMonitorStart?> setPauseWhileRinging(bool enabled) async {
    pauseWhileRinging.add(enabled);
    return enabled ? CallMonitorStart.started : null;
  }

  bool fail = false;
  final modesPerPlaylistChoices = <bool>[];
  final _modesPerPlaylist = StreamController<bool>.broadcast();
  bool _perPlaylist = true;

  @override
  Stream<bool> get modesPerPlaylistStream async* {
    yield _perPlaylist;
    yield* _modesPerPlaylist.stream;
  }

  @override
  Future<void> setModesPerPlaylist(bool enabled) async {
    modesPerPlaylistChoices.add(enabled);
    _perPlaylist = enabled;
    _modesPerPlaylist.add(enabled);
  }

  @override
  Future<void> setPauseOnAudioInterruption(bool enabled) async {
    if (fail) throw StateError('audio session not ready');
    pauseOnInterruption.add(enabled);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
