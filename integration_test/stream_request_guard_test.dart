// Real libmpv behind the stream request guard: a redirect or playlist entry
// that points at a private address is refused before anything connects to
// it, and streams that redirect to public hosts still play.
//
//   flutter test integration_test/stream_request_guard_test.dart -d windows
//   flutter test integration_test/stream_request_guard_test.dart -d <device>
//
// Needs internet for the redirect that plays. The refusals use only servers
// of the test itself: `cdn.example` stands for a public host.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:onfeed/src/models/playable_source.dart';
import 'package:onfeed/src/models/stream_source.dart';
import 'package:onfeed/src/models/stream_type.dart';
import 'package:onfeed/src/services/network_target_policy.dart';
import 'package:onfeed/src/services/player_engine.dart';
import 'package:onfeed/src/services/stream_request_guard.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_media_kit/video_player_media_kit.dart';

const _mp4 =
    'https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/360/'
    'Big_Buck_Bunny_360_10s_1MB.mp4';

class _Destinations extends NetworkDestinationValidator {
  @override
  Future<List<InternetAddress>> publicAddresses(String host) async =>
      host == 'cdn.example'
      ? [InternetAddress.loopbackIPv4]
      : super.publicAddresses(host);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('libmpv reaches only checked destinations', (tester) async {
    PlayerEngineBootstrap.initialize();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));

    // The private service nothing may reach.
    var reached = 0;
    final private = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    private.listen((socket) {
      reached++;
      socket.destroy();
    });
    final cdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    cdn.listen((request) async {
      final response = request.response;
      final target = switch (request.uri.path) {
        '/http' => 'http://127.0.0.1:${private.port}/admin.mp4',
        '/https' => 'https://127.0.0.1:${private.port}/admin.mp4',
        '/public' => _mp4,
        _ => null,
      };
      if (target != null) {
        response
          ..statusCode = HttpStatus.found
          ..headers.set('location', target);
      } else {
        response.headers.contentType = ContentType(
          'application',
          'vnd.apple.mpegurl',
        );
        response.write(
          '#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\n'
          'http://127.0.0.1:${private.port}/segment.ts\n#EXT-X-ENDLIST\n',
        );
      }
      await response.close();
    });
    final guard = await StreamRequestGuard.bind(destinations: _Destinations());
    addTearDown(() async {
      await guard.close();
      await cdn.close(force: true);
      await private.close();
      MediaKitVideoPlayer.proxyFor = StreamRequestGuard.proxyFor;
    });

    const engine = MpvPlayerEngine();
    await PlayerEngineGate.activate(engine);
    // What the app itself uses; the test's own guard stands in from here.
    expect(MediaKitVideoPlayer.proxyFor, StreamRequestGuard.proxyFor);
    MediaKitVideoPlayer.proxyFor = (_) async => guard.proxyUrl;

    Future<(VideoPlayerController, Object?)> open(
      String path,
      StreamType type,
    ) async {
      final url = 'http://cdn.example:${cdn.port}$path';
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
      final end = DateTime.now().add(const Duration(seconds: 25));
      while (!done && DateTime.now().isBefore(end)) {
        await tester.pump(const Duration(milliseconds: 100));
        failure ??= controller.value.errorDescription;
        if (failure != null) break;
      }
      return (controller, failure);
    }

    for (final (path, type) in [
      ('/http', StreamType.progressive),
      ('/https', StreamType.progressive),
      ('/list.m3u8', StreamType.hls),
    ]) {
      final (controller, failure) = await open(path, type);
      // ignore: avoid_print
      print('GUARD $path -> $failure');
      expect(controller.value.isInitialized, isFalse, reason: path);
      expect(reached, 0, reason: '$path reached the private service');
      if (type == StreamType.progressive) expect(failure, isNotNull);
      await controller.dispose();
    }

    final (controller, failure) = await open('/public', StreamType.progressive);
    expect(failure, isNull);
    expect(controller.value.isInitialized, isTrue);
    expect(controller.value.duration, greaterThan(const Duration(seconds: 5)));
    await controller.dispose();
  });
}
