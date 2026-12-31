/// This file is a part of media_kit (https://github.com/media-kit/media-kit).
///
/// Copyright © 2023 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
/// All rights reserved.
/// Use of this source code is governed by MIT license that can be found in the LICENSE file.
import 'dart:async';
import 'dart:collection';
import 'package:flutter/foundation.dart'
    show debugPrint, defaultTargetPlatform, kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'mpv_audio_track_info.dart';

// https://github.com/dart-lang/linter/issues/1381
// ignore_for_file: close_sinks

/// package:media_kit implementation of [VideoPlayerPlatform].
///
/// References:
/// * https://pub.dev/packages/media_kit
/// * https://github.com/media-kit/media-kit
///
class MediaKitVideoPlayer extends VideoPlayerPlatform {
  // The implementation uses [Player.hashCode] as texture ID.
  final _players = HashMap<int, Player>();

  /// libmpv's `aid` per player, as last observed.
  final _selectedAudio = HashMap<int, String>();

  /// libmpv's audio metadata per player, from its observed `track-list`.
  final _audioInfo = HashMap<int, Map<String, MpvAudioTrackInfo>>();
  final _completers = HashMap<int, Completer<void>>();
  final _videoControllers = HashMap<int, VideoController>();
  final _streamControllers = HashMap<int, StreamController<VideoEvent>>();
  final _streamSubscriptions = HashMap<int, List<StreamSubscription>>();

  static MediaKitVideoPlayer? _shared;

  /// Renders video through Android's MediaCodec straight into the video
  /// surface (`vo=mediacodec_embed`, `hwdec=mediacodec`) instead of libmpv's
  /// OpenGL ES output (`vo=gpu`).
  ///
  /// For Android emulators: there media_kit switches to software decoding,
  /// and libmpv cannot create its EGL context on the emulator's OpenGL ES
  /// translator ("Could not create EGL context for GLES 2.x"). libmpv then
  /// drops the video track and plays audio over a black picture. Physical
  /// devices keep media_kit's defaults. Applies to players created after
  /// it is set.
  static bool useMediaCodecOutput = false;

  /// Registers this class as the default instance of [VideoPlayerPlatform].
  ///
  /// One instance is shared and re-registering it is a no-op. package:
  /// video_player routes every controller call (including dispose) through
  /// the current instance, so replacing it while a player is open or still
  /// opening would leave that native player unreachable and never disposed.
  static void registerWith() {
    final shared = _shared ??= MediaKitVideoPlayer();
    if (identical(VideoPlayerPlatform.instance, shared)) return;
    VideoPlayerPlatform.instance = shared;
  }

  /// Initializes the platform interface and disposes all existing players.
  ///
  /// This method is called when the plugin is first initialized and on every full restart.
  @override
  Future<void> init() async {
    // Copy the keys: dispose() removes entries while this loop runs.
    for (final textureId in _players.keys.toList()) {
      await dispose(textureId);
    }

    _players.clear();
    _audioInfo.clear();
    _completers.clear();
    _videoControllers.clear();
    _streamControllers.clear();
    _streamSubscriptions.clear();
  }

  /// Clears one video.
  @override
  Future<void> dispose(int textureId) async {
    await _players[textureId]?.dispose();

    await _streamControllers[textureId]?.close();
    await Future.wait(
      _streamSubscriptions[textureId]?.map((e) => e.cancel()) ?? [],
    );

    _players.remove(textureId);
    _selectedAudio.remove(textureId);
    _audioInfo.remove(textureId);
    _completers.remove(textureId);
    _videoControllers.remove(textureId);
    _streamControllers.remove(textureId);
    _streamSubscriptions.remove(textureId);
  }

  /// The protocols FFmpeg inside libmpv may open: the network schemes Reelish
  /// accepts for streams, plus what they are built on (TLS, TCP/UDP, AES
  /// encrypted HLS segments, `data:` URIs in playlists). Redirects and
  /// playlist entries are held to it too, so a stream from a provider can
  /// never make the engine read `file:` or other local resources.
  static const _allowedProtocols = 'http,https,tls,tcp,udp,crypto,data,'
      'httpproxy,hls,rtmp,rtmps,rtmpe,rtmpt,rtmpte,rtmpts,rtsp,rtsps,rtp,'
      'srt,mmsh,mmst';

  static Future<void> _restrictProtocols(Player player) async {
    final platform = player.platform;
    if (platform is! NativePlayer) return;
    try {
      // `[…]` quotes the value, whose commas would otherwise split options.
      for (final option in const ['stream-lavf-o', 'demuxer-lavf-o']) {
        await platform.setProperty(
          option,
          'protocol_whitelist=[$_allowedProtocols]',
        );
        if (kDebugMode) {
          debugPrint('[MPV] $option=${await platform.getProperty(option)}');
        }
      }
    } catch (error) {
      if (kDebugMode) debugPrint('[MPV] protocol allowlist not set: $error');
    }
  }

  /// The HTTP proxy for a stream, by its address; null for a direct
  /// connection. libmpv follows redirects and playlist entries itself, so
  /// this is how the app gets to check each of those destinations. FFmpeg
  /// sends https through it too, as an encrypted tunnel.
  static Future<String?> Function(Uri uri)? proxyFor;

  /// How long libmpv may wait for data from a stream, by its address; null
  /// keeps media_kit's default (5 s).
  static Duration? Function(Uri uri)? networkTimeoutFor;

  static Future<void> _useNetworkTimeout(Player player, String? uri) async {
    final platform = player.platform;
    final parsed = uri == null ? null : Uri.tryParse(uri);
    if (platform is! NativePlayer || parsed == null) return;
    final timeout = networkTimeoutFor?.call(parsed);
    if (timeout == null) return;
    try {
      await platform.setProperty('network-timeout', '${timeout.inSeconds}');
      if (kDebugMode) {
        debugPrint(
          '[MPV] network-timeout='
          '${await platform.getProperty('network-timeout')}',
        );
      }
    } catch (error) {
      debugPrint('[MPV] network timeout not set: ${error.runtimeType}');
    }
  }

  static Future<void> _useProxy(Player player, String? uri) async {
    final platform = player.platform;
    final proxyFor = MediaKitVideoPlayer.proxyFor;
    final parsed = uri == null ? null : Uri.tryParse(uri);
    if (platform is! NativePlayer || proxyFor == null || parsed == null) {
      return;
    }
    try {
      final proxy = await proxyFor(parsed);
      if (proxy != null) await platform.setProperty('http-proxy', proxy);
    } catch (error) {
      debugPrint('[MPV] stream proxy not set: ${error.runtimeType}');
    }
  }

  /// How far before the end of a title an end of file still counts as the
  /// real end: durations are estimates (an HLS length is the sum of rounded
  /// segment times), and a loss this close to the end costs only the credits.
  static Duration _endTolerance(Duration duration) {
    final share = duration * 0.01;
    const least = Duration(seconds: 3);
    return share > least ? share : least;
  }

  /// Whether an end of file at [position] came too early to be the end of
  /// the title.
  ///
  /// When the connection is lost and every reconnect fails, libmpv reports a
  /// normal end of file, without an error, once it has played what it has.
  /// `video_player` would then seek to the end and report the title as
  /// finished. A stream of unknown length (live) has no early end.
  static bool endedEarly(Duration position, Duration duration) =>
      duration > Duration.zero && duration - position > _endTolerance(duration);

  /// Creates an instance of a video player and returns its textureId.
  @override
  Future<int?> create(DataSource dataSource) async {
    final player = Player();
    await _restrictProtocols(player);
    if (dataSource.sourceType == DataSourceType.network) {
      await _useProxy(player, dataSource.uri);
      await _useNetworkTimeout(player, dataSource.uri);
    }
    final completer = Completer();
    final videoController = VideoController(
      player,
      configuration: useMediaCodecOutput
          ? const VideoControllerConfiguration(
              vo: 'mediacodec_embed',
              hwdec: 'mediacodec',
            )
          : const VideoControllerConfiguration(),
    );
    // VideoController creates its native output after the next frame, and
    // Player.open waits for that. A post-frame callback does not request a
    // frame, so on a still screen (nothing animating) opening would wait
    // indefinitely. Ask for one. Windows only: Android output is unchanged.
    if (defaultTargetPlatform == TargetPlatform.windows) {
      WidgetsBinding.instance.ensureVisualUpdate();
    }
    // NOTE: [StreamController] without broadcast buffers events.
    final streamController = StreamController<VideoEvent>();
    final streamSubscriptions = <StreamSubscription>[];

    final textureId = player.hashCode;
    _latestPlayerId = textureId;

    _players[textureId] = player;
    _completers[textureId] = completer;
    _videoControllers[textureId] = videoController;
    _streamControllers[textureId] = streamController;
    _streamSubscriptions[textureId] = streamSubscriptions;

    // --------------------------------------------------
    final markMediaOpened = _initialize(textureId);
    // --------------------------------------------------

    // The audio track libmpv plays, observed rather than read on request:
    // a property read blocks this thread on libmpv's core, which can wait on
    // the video output, which waits on this thread.
    final platform = player.platform;
    if (platform is NativePlayer) {
      unawaited(
        platform.observeProperty('aid', (value) async {
          _selectedAudio[textureId] = value;
        }).catchError((Object _) {}),
      );
      // The whole track list, for what media_kit's track model leaves out
      // (flags, channel layout, HLS variant). Replaced on every change,
      // so a new file never shows the previous one's metadata.
      unawaited(
        platform.observeProperty('track-list', (value) async {
          if (!_players.containsKey(textureId)) return;
          _audioInfo[textureId] = MpvAudioTrackInfo.parseTrackList(value);
        }).catchError((Object _) {}),
      );
    }

    final String resource;
    final Map<String, String> httpHeaders = dataSource.httpHeaders;

    switch (dataSource.sourceType) {
      case DataSourceType.asset:
        final String? asset;
        if (dataSource.package == null) {
          asset = dataSource.asset;
        } else {
          asset = 'packages/${dataSource.package}/${dataSource.asset}';
        }
        resource = 'asset:///$asset';
        break;

      case DataSourceType.network:
      case DataSourceType.file:
      case DataSourceType.contentUri:
        if (dataSource.uri == null) {
          throw ArgumentError('uri must not be null');
        }
        resource = dataSource.uri!;
        break;

      default:
        throw UnsupportedError('${dataSource.sourceType} is not supported');
    }

    await player.open(
      Media(
        resource,
        httpHeaders: httpHeaders,
      ),
      play: false,
    );
    markMediaOpened();

    return textureId;
  }

  /// Returns a Stream of [VideoEventType]s.
  @override
  Stream<VideoEvent> videoEventsFor(int textureId) {
    if (_streamControllers[textureId] == null) {
      throw StateError(
          'VideoPlayer for textureId $textureId is not found, Check if its disposed.');
    }
    return _streamControllers[textureId]!.stream;
  }

  /// Sets the looping attribute of the video.
  @override
  Future<void> setLooping(int textureId, bool looping) async {
    final playlistMode = looping ? PlaylistMode.single : PlaylistMode.none;
    return _players[textureId]?.setPlaylistMode(playlistMode);
  }

  /// Starts the video playback.
  @override
  Future<void> play(int textureId) async {
    return _players[textureId]?.play();
  }

  /// Stops the video playback.
  @override
  Future<void> pause(int textureId) async {
    return _players[textureId]?.pause();
  }

  /// Sets the volume to a range between 0.0 and 1.0.
  @override
  Future<void> setVolume(int textureId, double volume) async {
    // NOTE: [volume] is in the range of 0.0 to 1.0 while [setVolume] expects 0.0 to 100.
    return _players[textureId]?.setVolume(volume * 100);
  }

  /// Sets the video position to a [Duration] from the start.
  @override
  Future<void> seekTo(int textureId, Duration position) async {
    return _players[textureId]?.seek(position);
  }

  /// Sets the playback speed to a [speed] value indicating the playback rate.
  @override
  Future<void> setPlaybackSpeed(int textureId, double speed) async {
    return _players[textureId]?.setRate(speed);
  }

  /// Gets the video position as [Duration] from the start.
  @override
  Future<Duration> getPosition(int textureId) async {
    return _players[textureId]?.platform?.state.position ?? Duration.zero;
  }

  /// Returns a widget displaying the video with a given textureId.
  @override
  Widget buildView(int textureId) {
    if (_videoControllers[textureId] == null) {
      throw StateError(
          'VideoPlayer for textureId $textureId is not found, Check if its disposed.');
    }
    return Video(
      key: ValueKey(_videoControllers[textureId]!),
      controller: _videoControllers[textureId]!,
      wakelock: false,
      controls: NoVideoControls,
      fill: const Color(0x00000000),
      pauseUponEnteringBackgroundMode: false,
      // The app renders subtitle text itself (see subtitleLines) so every
      // subtitle source uses the same style and can be turned off.
      subtitleViewConfiguration:
          const SubtitleViewConfiguration(visible: false),
      resumeUponEnteringForegroundMode: false,
    );
  }

  /// Sets the audio mode to mix with other sources.
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) => Future.value();

  /// Sets additional options on web.
  @override
  Future<void> setWebOptions(int textureId, VideoPlayerWebOptions options) =>
      Future.value();

  @override
  Future<List<VideoAudioTrack>> getAudioTracks(int playerId) async {
    final player = _players[playerId];
    if (player == null) return [];
    // media_kit's selected track stays `auto` until the app picks one; the
    // track libmpv chose by itself is its observed `aid`.
    final selectedId = _selectedAudio[playerId] ?? player.state.track.audio.id;
    return player.state.tracks.audio
        .where((track) => track.id != 'auto' && track.id != 'no')
        .map((track) => VideoAudioTrack(
              id: track.id,
              // Only the stream's own title: the app names tracks from their
              // language and must know when there is no title.
              label: track.title,
              language: track.language,
              isSelected: track.id == selectedId,
              bitrate: track.bitrate,
              sampleRate: track.samplerate,
              channelCount: track.channelscount,
              codec: track.codec,
            ))
        .toList();
  }

  @override
  Future<void> selectAudioTrack(int playerId, String trackId) async {
    final player = _players[playerId];
    if (player == null) return;
    for (final track in player.state.tracks.audio) {
      if (track.id == trackId) {
        await player.setAudioTrack(track);
        // libmpv took `aid`; the observer reports the same a moment later.
        if (_players.containsKey(playerId)) _selectedAudio[playerId] = trackId;
        return;
      }
    }
  }

  @override
  bool isAudioTrackSupportAvailable() => true;

  /// libmpv's extra audio metadata for player [playerId], by track id,
  /// as last observed. Empty for an unknown player or before libmpv has
  /// listed the tracks.
  Map<String, MpvAudioTrackInfo> audioTrackInfo(int playerId) =>
      _audioInfo[playerId] ?? const {};

  /// The shared instance, for the embedded-subtitle API below, which
  /// package:video_player's platform interface does not cover.
  static MediaKitVideoPlayer? get shared => _shared;

  int? _latestPlayerId;

  /// The most recently created player, while it is alive. Apps that keep one
  /// player at a time use it to reach that player (package:video_player keeps
  /// its player id private).
  int? get activePlayerId {
    final id = _latestPlayerId;
    return id != null && _players.containsKey(id) ? id : null;
  }

  /// Subtitle tracks inside the media (not external files), once mpv has
  /// read them. Empty for an unknown player.
  List<EmbeddedSubtitleTrack> embeddedSubtitles(int playerId) {
    final player = _players[playerId];
    if (player == null) return const [];
    return [
      for (final track in player.state.tracks.subtitle)
        if (track.id != 'auto' && track.id != 'no' && !track.uri && !track.data)
          EmbeddedSubtitleTrack(
            id: track.id,
            title: track.title ?? '',
            language: track.language ?? '',
          ),
    ];
  }

  /// The embedded track mpv is showing, or null for none.
  String? selectedEmbeddedSubtitle(int playerId) {
    final track = _players[playerId]?.state.track.subtitle;
    if (track == null ||
        track.id == 'auto' ||
        track.id == 'no' ||
        track.uri ||
        track.data) {
      return null;
    }
    return track.id;
  }

  /// Shows embedded track [trackId], or turns embedded subtitles off when
  /// null. Playback continues; only mpv's subtitle selection changes.
  Future<void> selectEmbeddedSubtitle(int playerId, String? trackId) async {
    final player = _players[playerId];
    if (player == null) return;
    if (trackId == null) {
      await player.setSubtitleTrack(SubtitleTrack.no());
      return;
    }
    for (final track in player.state.tracks.subtitle) {
      if (track.id == trackId) {
        await player.setSubtitleTrack(track);
        return;
      }
    }
  }

  /// Notifies when the track list or the selected track changes.
  Stream<void> subtitleTracksChanged(int playerId) {
    final player = _players[playerId];
    if (player == null) return const Stream.empty();
    StreamSubscription<void>? tracks, selection;
    late final StreamController<void> changes;
    changes = StreamController<void>(
      onListen: () {
        tracks = player.stream.tracks.listen((_) => changes.add(null));
        selection = player.stream.track.listen((_) => changes.add(null));
      },
      onCancel: () async {
        await tracks?.cancel();
        await selection?.cancel();
      },
    );
    return changes.stream;
  }

  /// Text of the current embedded subtitle, drawn by the app so it can use
  /// its own subtitle style (media_kit's own subtitle view is disabled).
  Stream<List<String>> subtitleLines(int playerId) =>
      _players[playerId]?.stream.subtitle ?? const Stream.empty();

  /// Shifts embedded subtitles by [seconds] (mpv `sub-delay`).
  Future<void> setSubtitleDelay(int playerId, double seconds) async {
    final platform = _players[playerId]?.platform;
    if (platform is NativePlayer) {
      await platform.setProperty('sub-delay', seconds.toStringAsFixed(3));
    }
  }

  /// The sample format each time libmpv's audio output (re)starts, as
  /// media_kit observes `audio-params`: for tests that check a new audio
  /// track really decodes.
  @visibleForTesting
  Stream<String?> debugAudioFormats(int playerId) =>
      _players[playerId]?.stream.audioParams.map((params) => params.format) ??
      const Stream.empty();

  /// Reports libmpv's own value of property [name] (such as `aid`) whenever
  /// it changes, for tests that check what libmpv plays: media_kit's track
  /// state records a request, not its result. Observed, never read on
  /// request (see [create]); a property that becomes unavailable is not
  /// reported.
  @visibleForTesting
  Future<void> debugObserveMpv(
    int playerId,
    String name,
    void Function(String value) onValue,
  ) async {
    final platform = _players[playerId]?.platform;
    if (platform is NativePlayer) {
      await platform.observeProperty(name, (value) async => onValue(value));
    }
  }

  /// Initialize the [Stream]s for a given textureId.
  VoidCallback _initialize(int textureId) {
    if (_streamSubscriptions[textureId]?.isNotEmpty ?? false) {
      return () {};
    }

    final player = _players[textureId];
    final completer = _completers[textureId];
    final streamController = _streamControllers[textureId];
    final streamSubscriptions = _streamSubscriptions[textureId];

    if (player != null &&
        completer != null &&
        streamController != null &&
        streamSubscriptions != null) {
      // VideoEventType.initialized

      int? width;
      int? height;
      Duration? duration;
      var mediaOpened = false;
      var videoDiagnosticsLogged = false;
      var audioDiagnosticsLogged = false;
      final diagnosticsClock = Stopwatch()..start();

      void notify() {
        if (!completer.isCompleted) {
          if (width != null &&
              height != null &&
              (duration != null || mediaOpened)) {
            streamController.add(
              VideoEvent(
                eventType: VideoEventType.initialized,
                size: Size(
                  (width ?? 0) * 1.0,
                  (height ?? 0) * 1.0,
                ),
                duration: duration ?? player.state.duration,
              ),
            );
            completer.complete();
          }
        }
      }

      streamSubscriptions.add(
        player.stream.duration.listen(
          (event) {
            if (event > Duration.zero) {
              duration = event;
              notify();
            }
          },
        ),
      );
      streamSubscriptions.add(
        player.stream.videoParams.listen(
          (event) {
            width = event.dw;
            height = event.dh;
            if (!videoDiagnosticsLogged &&
                (width ?? 0) > 0 &&
                (height ?? 0) > 0) {
              videoDiagnosticsLogged = true;
              if (kDebugMode) {
                debugPrint(
                  '[MPV] video decoder output at ${diagnosticsClock.elapsedMilliseconds}ms: '
                  '${event.w}x${event.h} display=${event.dw}x${event.dh} '
                  'pixel=${event.pixelformat ?? 'unknown'} '
                  'hardwarePixel=${event.hwPixelformat ?? 'unknown'}',
                );
              }
            }
            if ((width ?? 0) > 0 && (height ?? 0) > 0) {
              notify();
            }
          },
        ),
      );
      streamSubscriptions.add(
        player.stream.audioParams.listen((event) {
          if (audioDiagnosticsLogged || event.format == null) return;
          audioDiagnosticsLogged = true;
          if (kDebugMode) {
            debugPrint(
              '[MPV] audio decoder output at ${diagnosticsClock.elapsedMilliseconds}ms: '
              'format=${event.format} rate=${event.sampleRate} '
              'channels=${event.channels}',
            );
          }
        }),
      );
      streamSubscriptions.add(
        player.stream.tracks.listen(
          (event) {
            if (kDebugMode && !videoDiagnosticsLogged) {
              final videoTracks = event.video
                  .where((track) => track.id != 'auto' && track.id != 'no')
                  .toList();
              final audioTracks = event.audio
                  .where((track) => track.id != 'auto' && track.id != 'no')
                  .toList();
              final video = videoTracks.isEmpty ? null : videoTracks.first;
              final audio = audioTracks.isEmpty ? null : audioTracks.first;
              debugPrint(
                '[MPV] tracks discovered: '
                'video=${video?.codec ?? 'none'} decoder=${video?.decoder ?? 'unknown'} '
                '${video?.w ?? 0}x${video?.h ?? 0}; '
                'audio=${audio?.codec ?? 'none'} decoder=${audio?.decoder ?? 'unknown'}',
              );
            }
            // No video track is available i.e. an audio file.
            if (event.video.length == 2 && event.audio.length > 2) {
              width = 0;
              height = 0;
              notify();
            }
          },
        ),
      );
      // VideoEventType.isPlayingStateUpdate
      streamSubscriptions.add(
        player.stream.playing.listen(
          (event) async {
            await completer.future;
            streamController.add(
              VideoEvent(
                eventType: VideoEventType.isPlayingStateUpdate,
                isPlaying: event,
              ),
            );
          },
        ),
      );
      // VideoEventType.completed
      streamSubscriptions.add(
        player.stream.completed.listen(
          (event) async {
            await completer.future;
            if (!event || streamController.isClosed) return;
            final state = player.state;
            if (endedEarly(state.position, state.duration)) {
              if (kDebugMode) {
                debugPrint(
                  '[MPV] end of file at ${state.position} of '
                  '${state.duration}: reporting a lost connection',
                );
              }
              streamController.addError(
                PlatformException(
                  code: '',
                  message: 'The connection to the stream was lost before '
                      'the end of the video.',
                ),
              );
              return;
            }
            streamController.add(
              VideoEvent(
                eventType: VideoEventType.completed,
              ),
            );
          },
        ),
      );
      // VideoEventType.bufferingStart
      streamSubscriptions.add(
        player.stream.buffering.listen(
          (event) async {
            await completer.future;
            streamController.add(
              VideoEvent(
                eventType: event
                    ? VideoEventType.bufferingStart
                    : VideoEventType.bufferingEnd,
              ),
            );
          },
        ),
      );
      // VideoEventType.bufferingUpdate
      streamSubscriptions.add(
        player.stream.buffer.listen(
          (event) async {
            await completer.future;
            streamController.add(
              VideoEvent(
                eventType: VideoEventType.bufferingUpdate,
                buffered: [
                  DurationRange(
                    Duration.zero,
                    event,
                  ),
                ],
              ),
            );
          },
        ),
      );

      // A decoder message after the media opened, waiting to see whether
      // playback actually suffered.
      Timer? decoderErrorCheck;
      streamSubscriptions.add(
        player.stream.error.listen(
          (event) {
            final opened = completer.isCompleted;
            if (kDebugMode) {
              debugPrint(
                '[MPV] error at ${diagnosticsClock.elapsedMilliseconds}ms '
                '(opened=$opened): '
                '${event.replaceAll(RegExp(r'https?://\S+'), '[URL]')}',
              );
            }
            void forward() {
              if (streamController.isClosed) return;
              streamController.addError(
                PlatformException(code: '', message: event),
              );
            }

            // Initialization can fail before video dimensions or duration
            // arrive. Forward the error immediately so video_player's
            // initialize future can fail instead of timing out.
            if (!opened) {
              forward();
              completer.complete();
              return;
            }
            // libmpv logs decoder trouble it recovers from at error level:
            // "Could not open codec." when a hardware decoder cannot start and
            // the software decoder takes over, or a single bad frame. Treating
            // those as fatal discarded sources that were playing. Report one
            // only if, a few seconds later, playback has stalled or the video
            // track was dropped (both decoders failed, leaving audio over a
            // black picture). Network and stream errors still fail at once.
            //
            // The exception is MediaCodec output (`vo=mediacodec_embed`, used
            // on emulators): it can only show hardware-decoded frames, so a
            // codec that fails to open there leaves the picture black. Audio
            // is decoded in software either way, so its messages still get
            // the grace check: "Error decoding audio." on the first packet
            // after an audio track switch passes while playback goes on.
            if (!_isDecoderMessage(event) ||
                (useMediaCodecOutput && !_isAudioDecoderMessage(event))) {
              forward();
              return;
            }
            if (decoderErrorCheck?.isActive ?? false) return;
            final positionAtError = player.state.position;
            final hadVideo = (width ?? 0) > 0;
            decoderErrorCheck = Timer(_decoderErrorGrace, () {
              if (streamController.isClosed) return;
              final state = player.state;
              final stalled = state.playing &&
                  !state.completed &&
                  state.position <= positionAtError;
              final videoLost = hadVideo &&
                  (state.track.video.id == 'no' ||
                      (state.videoParams.dw ?? 0) == 0);
              if (kDebugMode) {
                debugPrint(
                  '[MPV] decoder message check: stalled=$stalled '
                  'videoLost=$videoLost',
                );
              }
              if (stalled || videoLost) forward();
            });
          },
        ),
      );

      return () {
        mediaOpened = true;
        duration ??= player.state.duration;
        notify();
      };
    }

    return () {};
  }

  /// How long a decoder message after opening may go unreported while
  /// playback is checked.
  static const _decoderErrorGrace = Duration(seconds: 5);

  /// Whether [message] comes from a video or audio decoder, which libmpv
  /// usually survives, as opposed to the network or the file itself.
  static bool _isDecoderMessage(String message) {
    final text = message.toLowerCase();
    return text.contains('codec') || text.contains('decod');
  }

  /// Whether [message] names the audio decoder ("Error decoding audio.").
  static bool _isAudioDecoderMessage(String message) =>
      _isDecoderMessage(message) && message.toLowerCase().contains('audio');
}

/// A subtitle track inside the media itself.
class EmbeddedSubtitleTrack {
  const EmbeddedSubtitleTrack({
    required this.id,
    required this.title,
    required this.language,
  });

  final String id;
  final String title;
  final String language;
}
