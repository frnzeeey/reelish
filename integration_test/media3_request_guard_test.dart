// Real Media3 behind PrivateAddressGuard: a redirect, a playlist entry or a
// name that leads to a private address is refused before anything connects.
//
//   flutter test integration_test/media3_request_guard_test.dart -d <emulator>
//
// Needs internet: two public echo services answer with the redirects, and
// localtest.me is a public name for 127.0.0.1. Run it on an emulator: a test
// build has the released app's id, so on a phone it would replace that app.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:onfeed/src/models/playable_source.dart';
import 'package:onfeed/src/models/stream_source.dart';
import 'package:onfeed/src/models/stream_type.dart';
import 'package:onfeed/src/services/player_engine.dart';
import 'package:video_player/video_player.dart';

const _mp4 =
    'https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/360/'
    'Big_Buck_Bunny_360_10s_1MB.mp4';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Media3 reaches only public addresses', (tester) async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      markTestSkipped('Media3 is Android only.');
      return;
    }
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    var reached = 0;
    final private = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    private.listen((socket) {
      reached++;
      socket.destroy();
    });
    addTearDown(private.close);
    final target = 'https://127.0.0.1:${private.port}/admin.mp4';
    final playlist = base64Encode(
      utf8.encode(
        '#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\n$target\n'
        '#EXT-X-ENDLIST\n',
      ),
    );

    const engine = Media3PlayerEngine();
    await PlayerEngineGate.activate(engine);

    Future<(VideoPlayerController, Object?)> open(
      String url,
      StreamType type,
    ) async {
      final controller = engine.createController(
        PlayableSource(
          source: StreamSource(name: 'test', url: url),
          uri: Uri.parse(url),
          headers: const {},
          streamType: type,
        ),
      );
      Object? failure;
      var done = false;
      unawaited(
        controller
            .initialize()
            .then<void>((_) {}, onError: (Object error) => failure = error)
            .whenComplete(() => done = true),
      );
      final end = DateTime.now().add(const Duration(seconds: 30));
      while (!done && DateTime.now().isBefore(end)) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      return (controller, failure);
    }

    // The checks only mean something if the redirects are really given.
    String redirect(String service, String to) =>
        '$service/redirect-to?url=${Uri.encodeQueryComponent(to)}';
    for (final (name, url, type) in [
      ('direct', target, StreamType.progressive),
      (
        'name',
        'https://localtest.me:${private.port}/a.mp4',
        StreamType.progressive,
      ),
      (
        'redirect',
        redirect('https://postman-echo.com', target),
        StreamType.progressive,
      ),
      (
        'redirect 2',
        redirect('https://httpbin.dev', target),
        StreamType.progressive,
      ),
      (
        'playlist',
        'data:application/x-mpegurl;base64,$playlist',
        StreamType.hls,
      ),
    ]) {
      final (controller, failure) = await open(url, type);
      // ignore: avoid_print
      print('MEDIA3 $name reached=$reached failure=${failure != null}');
      // An error, not a wait without end.
      expect(failure, isNotNull, reason: name);
      expect(reached, 0, reason: '$name reached the private service');
      await controller.dispose();
    }

    for (final url in [_mp4, redirect('https://postman-echo.com', _mp4)]) {
      final (controller, failure) = await open(url, StreamType.progressive);
      expect(failure, isNull, reason: 'public streams still play');
      expect(controller.value.isInitialized, isTrue);
      await controller.dispose();
    }
  });
}
