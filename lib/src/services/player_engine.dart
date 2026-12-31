import 'dart:async';
import 'dart:io' show InternetAddress;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_media_kit/video_player_media_kit.dart';
import 'package:video_player_android/video_player_android.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../models/playable_source.dart';
import '../models/stream_type.dart';
import 'stream_request_guard.dart';

enum PlayerEngineId { media3, mediaKit, flutterPlatform }

/// Common controller boundary. Reelish's UI consumes video_player events and
/// controls, while platform engines own demuxing, decoding, and rendering.
abstract interface class PlayerEngine {
  PlayerEngineId get id;
  void activate();
  VideoPlayerController createController(PlayableSource source);
}

class Media3PlayerEngine implements PlayerEngine {
  const Media3PlayerEngine();

  static AndroidVideoPlayer? _platform;

  @override
  PlayerEngineId get id => PlayerEngineId.media3;

  /// Selects Media3 without replacing an already active instance.
  /// package:video_player sends every controller call through the current
  /// platform instance and calls `init()` whenever that instance changes,
  /// which on Android disposes every native player.
  @override
  void activate() {
    // Media3 follows redirects and playlist entries itself; from here on the
    // app's Java HTTP stack refuses private addresses (PrivateAddressGuard).
    // Sent before the request that creates a player, so handled before it.
    unawaited(
      const MethodChannel(
        'onfeed/player',
      ).invokeMethod<void>('guardRequests').catchError((Object _) {}),
    );
    final current = VideoPlayerPlatform.instance;
    if (current is AndroidVideoPlayer) {
      _platform = current;
      return;
    }
    VideoPlayerPlatform.instance = _platform ??= AndroidVideoPlayer();
  }

  @override
  VideoPlayerController createController(PlayableSource source) =>
      PlayerEngineGate._track(
        _EngineVideoController(
          source.uri,
          formatHint: _formatHint(source.streamType),
          httpHeaders: source.headers,
        ),
        id,
      );
}

class MpvPlayerEngine implements PlayerEngine {
  const MpvPlayerEngine();

  @override
  PlayerEngineId get id => PlayerEngineId.mediaKit;

  @override
  void activate() {
    // Loads libmpv on first use rather than at app launch; on Android it is
    // the fallback engine, so most sessions never need it. On Windows it is
    // the only engine (libmpv comes from media_kit_libs_windows_video).
    // Idempotent.
    VideoPlayerMediaKit.ensureInitialized(android: true, windows: true);
    // Every address a stream leads libmpv to is checked, not only the first.
    MediaKitVideoPlayer.proxyFor = StreamRequestGuard.proxyFor;
    MediaKitVideoPlayer.networkTimeoutFor = networkTimeoutFor;
    VideoPlayerMediaKit.registerWith();
  }

  /// How long libmpv waits for data from [uri]; null for its usual 5 s.
  ///
  /// The torrent streamer, the only loopback address the player opens, sends
  /// nothing until peers deliver the piece asked for. An MKV's index is often
  /// at the end of the file, and libmpv gives up on it at the timeout: the
  /// video then plays, but seeking ahead reads through the whole file.
  ///
  /// Not longer: libmpv ends the wait it is in before it follows a new seek,
  /// and an open that waits twice (index, then tags) for pieces nobody has
  /// must still fit the player's 60 s limit for opening a torrent.
  @visibleForTesting
  static Duration? networkTimeoutFor(Uri uri) =>
      uri.host == InternetAddress.loopbackIPv4.address
      ? const Duration(seconds: 25)
      : null;

  @override
  VideoPlayerController createController(PlayableSource source) {
    WindowsDashGuard.admit(source.streamType);
    return PlayerEngineGate._track(
      _EngineVideoController(
        source.uri,
        formatHint: _formatHint(source.streamType),
        httpHeaders: source.headers,
      ),
      id,
    );
  }
}

/// Thrown instead of opening a second DASH stream with libmpv on Windows,
/// which would end the app (PB-24, see [WindowsDashGuard]). The player
/// treats it as a failed source and moves on to the next one.
class DashReopenUnsupported implements Exception {
  const DashReopenUnsupported();

  @override
  String toString() =>
      'This DASH stream cannot be opened again until Reelish restarts.';
}

/// Lets libmpv on Windows open one DASH stream per app session.
///
/// The bundled libmpv's FFmpeg (n6.0) calls libxml2's process-wide
/// `xmlCleanupParser()` after every DASH manifest it parses, and the next
/// manifest parse in the same process crashes natively (access violation),
/// taking the whole app down: FFmpeg ticket #11236, reproduced in
/// `docs/playback-audit/RELIABILITY_OPTIMIZATION_REPORT.md` (PB-24). A
/// second DASH open, including a reconnect of the same one, is refused
/// before libmpv sees it, so it fails like any unplayable source instead.
///
/// Only sources Reelish recognizes as DASH (provider hint, MIME type or
/// `.mpd` path) are held back; libmpv still detects others itself. Other
/// formats and Android are unaffected.
abstract final class WindowsDashGuard {
  static bool _opened = false;

  /// Throws [DashReopenUnsupported] when [type] is DASH and libmpv on
  /// Windows has already been given one; otherwise records a DASH open.
  static void admit(StreamType type, {TargetPlatform? platform}) {
    if ((platform ?? defaultTargetPlatform) != TargetPlatform.windows ||
        type != StreamType.dash) {
      return;
    }
    if (_opened) throw const DashReopenUnsupported();
    _opened = true;
  }

  @visibleForTesting
  static void debugReset() => _opened = false;
}

class FlutterPlatformPlayerEngine implements PlayerEngine {
  const FlutterPlatformPlayerEngine();

  @override
  PlayerEngineId get id => PlayerEngineId.flutterPlatform;

  @override
  void activate() {}

  @override
  VideoPlayerController createController(PlayableSource source) =>
      PlayerEngineGate._track(
        _EngineVideoController(
          source.uri,
          formatHint: _formatHint(source.streamType),
          httpHeaders: source.headers,
        ),
        id,
      );
}

/// A controller that tells [PlayerEngineGate] when it is gone.
class _EngineVideoController extends VideoPlayerController {
  _EngineVideoController(super.uri, {super.formatHint, super.httpHeaders})
    : super.networkUrl();

  /// Longest a caller waits for an engine to dispose a player.
  static const disposeTimeout = Duration(seconds: 5);

  /// Bounded: libmpv (media_kit) runs play and dispose under one per-player
  /// lock, and its play first waits for the Android video surface. When that
  /// surface never initializes, play never returns and dispose would wait
  /// behind it forever, leaving the screen that disposes it (and the next
  /// source or episode) stuck. The native dispose still finishes if the
  /// engine ever recovers; callers just stop waiting for it.
  @override
  Future<void> dispose() async {
    try {
      await super.dispose().timeout(
        disposeTimeout,
        onTimeout: () {
          if (kDebugMode) {
            debugPrint(
              '[Playback][Engine] player did not dispose within '
              '${disposeTimeout.inSeconds}s; moving on',
            );
          }
        },
      );
    } finally {
      PlayerEngineGate._release(this);
    }
  }
}

/// Keeps engines from switching under a live player.
///
/// package:video_player sends every controller call, dispose included,
/// through one app-wide platform instance. Selecting another engine while a
/// player of the current one is still open (or still being disposed) would
/// send that player's calls, and its dispose, to the wrong engine: its
/// native player would be orphaned and could keep playing, and switching
/// back makes the plugin dispose all of its players at once. So a switch
/// first waits for the other engine's players to be disposed.
abstract final class PlayerEngineGate {
  static final Map<VideoPlayerController, PlayerEngineId> _live = {};
  static Completer<void>? _released;

  /// Longest a switch waits for the other engine's players.
  static const maxWait = Duration(seconds: 5);

  /// Live controllers by engine, for diagnostics and tests.
  @visibleForTesting
  static int liveCount(PlayerEngineId engine) =>
      _live.values.where((id) => id == engine).length;

  static VideoPlayerController _track(
    VideoPlayerController controller,
    PlayerEngineId engine,
  ) {
    _live[controller] = engine;
    return controller;
  }

  static void _release(VideoPlayerController controller) {
    if (_live.remove(controller) == null) return;
    final released = _released;
    _released = null;
    released?.complete();
  }

  /// Selects [engine] once no player of another engine is alive, or after
  /// [maxWait], whichever comes first.
  static Future<void> activate(
    PlayerEngine engine, {
    Duration timeout = maxWait,
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (_live.values.any((id) => id != engine.id)) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        if (kDebugMode) {
          debugPrint(
            '[Playback][Engine] switching to ${engine.id.name} while another '
            'engine still has a player open',
          );
        }
        break;
      }
      await (_released ??= Completer<void>()).future.timeout(
        remaining,
        onTimeout: () {},
      );
    }
    engine.activate();
  }
}

VideoFormat? _formatHint(StreamType type) => switch (type) {
  StreamType.hls => VideoFormat.hls,
  StreamType.dash => VideoFormat.dash,
  _ => null,
};

class PlayerEngineFactory {
  static PlayerEngine forCurrentPlatform() => switch (defaultTargetPlatform) {
    TargetPlatform.android => const Media3PlayerEngine(),
    // package:video_player has no Windows implementation; libmpv does all
    // decoding, rendering and networking there.
    TargetPlatform.windows => const MpvPlayerEngine(),
    _ => const FlutterPlatformPlayerEngine(),
  };

  /// The engine to try first for [url], given the session's [preferred]
  /// engine.
  ///
  /// On Android, Media3 obeys the platform network security policy, which
  /// blocks cleartext HTTP (including the torrent streamer's loopback URL)
  /// for this app's target SDK, and Media3 has no RTMP/RTSP/UDP/SRT/MMS
  /// support here. libmpv uses its own network stack and handles those, so
  /// such URLs go to it directly instead of failing on Media3 first.
  static PlayerEngine forSource(String url, PlayerEngine preferred) {
    if (preferred.id != PlayerEngineId.media3) return preferred;
    final scheme = Uri.tryParse(url.trim())?.scheme.toLowerCase() ?? '';
    return scheme == 'https' ? preferred : const MpvPlayerEngine();
  }

  /// Whether [engine] can open [url] at all, so a fallback to it is useful.
  static bool canOpen(PlayerEngine engine, String url) {
    if (engine.id != PlayerEngineId.media3) return true;
    return Uri.tryParse(url.trim())?.scheme.toLowerCase() == 'https';
  }

  static PlayerEngine? alternateFor(PlayerEngine engine) {
    // Media3 exists only on Android; Windows has libmpv alone.
    if (defaultTargetPlatform == TargetPlatform.windows) return null;
    return switch (engine.id) {
      PlayerEngineId.media3 => const MpvPlayerEngine(),
      PlayerEngineId.mediaKit => const Media3PlayerEngine(),
      PlayerEngineId.flutterPlatform => null,
    };
  }
}

/// Selects the default engine at launch. libmpv is loaded lazily by
/// [MpvPlayerEngine.activate], keeping its native libraries off the cold-start
/// path.
class PlayerEngineBootstrap {
  static void initialize() {
    if (defaultTargetPlatform == TargetPlatform.android) {
      const Media3PlayerEngine().activate();
      unawaited(_configureForEmulator());
    }
  }

  /// On an Android emulator libmpv's OpenGL video output cannot start, so
  /// libmpv would play audio over a black picture; render through MediaCodec
  /// instead. Physical devices are unaffected. Resolves long before libmpv is
  /// first used (it is the fallback engine).
  static Future<void> _configureForEmulator() async {
    try {
      final emulator = await const MethodChannel(
        'onfeed/player',
      ).invokeMethod<bool>('isEmulator');
      MediaKitVideoPlayer.useMediaCodecOutput = emulator ?? false;
    } catch (_) {
      // Unknown: keep media_kit's defaults.
    }
  }
}
