// Subtitles inside a video on Android: Media3 plays it and cannot offer
// them, so the subtitle menu moves playback to libmpv, which lists them.
//
//   flutter test integration_test/embedded_subtitles_fallback_test.dart -d <device>
//
// Needs internet: plays a Matroska test file with several subtitle tracks.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:onfeed/src/models/media_item.dart';
import 'package:onfeed/src/models/stream_source.dart';
import 'package:onfeed/src/platform/device_capabilities.dart';
import 'package:onfeed/src/screens/player_screen.dart';
import 'package:onfeed/src/services/playback_settings_controller.dart';
import 'package:onfeed/src/services/player_engine.dart';
import 'package:onfeed/src/services/storage_service.dart';
import 'package:onfeed/src/theme/glass_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_android/video_player_android.dart';
import 'package:video_player_media_kit/video_player_media_kit.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

const _clip = StreamSource(
  name: 'Clip',
  url:
      'https://raw.githubusercontent.com/ietf-wg-cellar/matroska-test-files/'
      'master/test_files/test5.mkv',
);
const _offer = 'Look for subtitles in this video';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized().framePolicy =
      LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  for (final tv in [false, true]) {
    testWidgets(
      'the ${tv ? 'TV' : 'phone'} menu finds subtitles Media3 '
      'cannot offer',
      (tester) => _findSubtitles(tester, tv: tv),
    );
  }
}

Future<void> _findSubtitles(WidgetTester tester, {required bool tv}) async {
  if (defaultTargetPlatform != TargetPlatform.android) {
    markTestSkipped('Only Android has two players.');
    return;
  }
  SharedPreferences.setMockInitialValues({});
  DeviceCapabilities.debugOverride = DeviceCapabilities(isTelevision: tv);
  addTearDown(
    () => DeviceCapabilities.debugOverride = const DeviceCapabilities(),
  );
  final files = await Directory.systemTemp.createTemp('embedded-subtitles-');
  addTearDown(() => files.delete(recursive: true));
  final storage = StorageService(filesDirectory: () async => files);
  PlayerEngineBootstrap.initialize();
  await tester.pumpWidget(
    MaterialApp(
      theme: tv ? GlassTheme.tv : GlassTheme.dark,
      home: PlayerScreen(
        item: const MediaItem(id: '10378', type: 'movie', name: 'Clip'),
        source: _clip,
        sources: const [_clip],
        storage: storage,
        playbackSettings: PlaybackSettingsController(storage: storage),
      ),
    ),
  );

  VideoPlayerValue? value() {
    final players = find.byType(VideoPlayer);
    return players.evaluate().isEmpty
        ? null
        : tester.widget<VideoPlayer>(players.first).controller.value;
  }

  Future<void> until(bool Function() condition, String what) async {
    final deadline = DateTime.now().add(const Duration(seconds: 45));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) fail('Timed out waiting: $what');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  bool playing() => (value()?.position ?? Duration.zero).inSeconds >= 3;
  await until(playing, 'Media3 to play');
  expect(VideoPlayerPlatform.instance, isA<AndroidVideoPlayer>());

  if (tv) {
    await tester.sendKeyEvent(LogicalKeyboardKey.closedCaptionToggle);
  } else {
    final button = find.bySemanticsLabel('Subtitles');
    await until(() => button.evaluate().isNotEmpty, 'the controls');
    // A tap on the picture brings hidden controls back.
    if (button.hitTestable().evaluate().isEmpty) {
      await tester.tapAt(tester.getCenter(find.byType(VideoPlayer).first));
      await until(
        () => button.hitTestable().evaluate().isNotEmpty,
        'the subtitle button',
      );
    }
    await tester.tap(button.hitTestable().first);
  }
  await until(() => find.text(_offer).evaluate().isNotEmpty, 'the offer');
  await Future<void>.delayed(const Duration(milliseconds: 500));
  final before = value()!.position;
  await tester.tap(find.text(_offer));

  // libmpv takes over, and the menu comes back with the video's tracks.
  await until(
    () => find.text('English').evaluate().isNotEmpty,
    'the embedded subtitles',
  );
  expect(VideoPlayerPlatform.instance, isA<MediaKitVideoPlayer>());
  expect(find.text('IN VIDEO'), findsOneWidget);
  expect(find.text(_offer), findsNothing);
  // ignore: avoid_print
  print('SUBTITLES switched at $before, now ${value()?.position}');
  expect(value()!.position, greaterThanOrEqualTo(before * 0.5));

  await tester.pumpWidget(const SizedBox());
  await Future<void>.delayed(const Duration(seconds: 2));
}
