import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';
import 'package:flutter_go_torrent_streamer/flutter_go_torrent_streamer.dart';
import 'package:video_player_media_kit/video_player_media_kit.dart';
import '../../models/content_advisory.dart';
import '../../diagnostics/crash_reporter.dart';
import '../../diagnostics/playback_diagnostics.dart';
import '../../intro_skip/intro_outro_service.dart';
import '../../intro_skip/skip_planner.dart';
import '../../intro_skip/skip_segments.dart';
import '../../models/episode_context.dart';
import '../../models/episode_progress.dart';
import '../../models/media_details.dart';
import '../../models/media_item.dart';
import '../../models/playback_settings.dart';
import '../../models/stream_source.dart';
import '../../models/subtitle_language.dart';
import '../../platform/desktop_window.dart';
import '../../platform/device_capabilities.dart';
import '../../services/storage_service.dart';
import '../../services/playback_settings_controller.dart';
import '../../services/stream_discovery.dart';
import '../../services/perf_timeline.dart';
import '../../services/playback_metrics.dart';
import '../../services/playback_coordinator.dart';
import '../../services/playback_quality_policy.dart';
import '../../services/source_quality.dart';
import '../../services/player_engine.dart';
import '../../services/playback_source_policy.dart';
import '../../services/video_quality_selector.dart';
import '../../services/network_target_policy.dart';
import '../../services/subtitle_addon_service.dart';
import '../../services/subtitle_loader.dart';
import '../../services/torrent_source_preparer.dart';
import '../../theme/design_tokens.dart';
import '../../theme/glass_theme.dart';
import '../../social/activity_publisher.dart';
import '../../watch_party/party_player_sync.dart';
import 'audio_switch_check.dart';
import 'audio_track_sheet.dart';
import 'content_advisory_overlay.dart';
import 'episode_panel.dart';
import 'external_cue_clock.dart';
import 'gesture_touch_layer.dart';
import 'party_activity.dart';
import 'party_badge.dart';
import 'paused_overlay.dart';
import 'player_controls.dart';
import 'player_lock_overlay.dart';
import 'subtitle_position_panel.dart';
import 'player_settings_sheet.dart';
import 'player_pip.dart';
import 'skip_segment_button.dart';
import 'stall_watchdog.dart';
import 'stream_selector_sheet.dart';
import 'subtitle_picker_sheet.dart';

/// Starts [episode] in a new player that replaces the current one.
typedef EpisodeSwitch =
    Future<void> Function(EpisodeRef episode, EpisodeHandOff handOff);

/// What the playing player offers the episode it hands over to.
class EpisodeHandOff {
  const EpisodeHandOff({required this.context, required this.release});

  /// The playing player, which hosts the stream search and its errors.
  final BuildContext context;

  /// Frees this player's video engine. Called once streams for the new
  /// episode are found, just before its player opens: the engine is chosen
  /// app-wide, so this player must let go of it first, or disposing it later
  /// would reach the new episode's engine and leave its own one running.
  final Future<void> Function() release;
}

class CustomVideoPlayer extends StatefulWidget {
  const CustomVideoPlayer({
    super.key,
    required this.item,
    required this.source,
    required this.sources,
    required this.subtitles,
    required this.storage,
    required this.playbackSettings,
    this.sourceFromCache = false,
    this.streamCacheKey,
    this.discovery,
    this.resolution,
    this.onRediscover,
    this.onPlayEpisode,
    this.episodeLabel = '',
    this.episodeContext,
    this.season,
    this.episode,
    this.imdbId,
    this.details,
    this.advisory,
    this.startFromBeginning = false,
  });
  final MediaItem item;
  final StreamSource source;
  final List<StreamSource> sources;
  final List<SubtitleTrack> subtitles;

  /// Start over: play from the beginning instead of the saved position.
  final bool startFromBeginning;
  final StorageService storage;
  final PlaybackSettingsController playbackSettings;
  final bool sourceFromCache;
  final String? streamCacheKey;
  final StreamDiscovery? discovery;

  /// How [source] was found, for the session's diagnostics.
  final SourceResolution? resolution;

  /// Starts a fresh progressive provider lookup for this title, used by
  /// Retry and when a link has expired. It must be a new lookup, not
  /// [discovery] still running: that one only has the links it already gave.
  final StreamDiscovery Function()? onRediscover;

  /// Plays another episode of this series through the app's play flow,
  /// which finds its streams while this player stays open and then replaces
  /// it. Completes early, with this player still open, when the switch fails
  /// or is cancelled. Null for movies.
  final EpisodeSwitch? onPlayEpisode;

  /// For series, the episode being played, such as `S2 · E3`.
  final String episodeLabel;

  /// Resolves episode titles and whether a next episode can be played.
  final Future<EpisodeContext?>? episodeContext;

  /// Season and episode being played, for subtitle search.
  final int? season;
  final int? episode;

  /// Resolves the IMDb id (`tt…`) used by OpenSubtitles when the item does
  /// not carry one yet. Subtitle search waits for it; playback does not.
  final Future<String>? imdbId;

  /// TMDB details (genres, runtime, synopsis) for the pause screen. Optional;
  /// the pause screen shows what the item itself carries until it resolves.
  final Future<MediaDetails?>? details;

  /// The age rating and content advisory shown as playback starts. Optional;
  /// playback never waits for it.
  final Future<ContentAdvisory?>? advisory;

  /// Where a title resumes from its history entry: its saved position, or
  /// the beginning once watched (a rewatch, not the credits), as episodes
  /// do. A length that was never saved keeps the position.
  static Duration historyStart(MediaItem item) => Duration(
    milliseconds: EpisodeProgress(
      positionMs: item.resumeMs,
      durationMs: item.durationMs,
    ).resumeMs,
  );

  /// A saved start checked against this stream's own length: from the
  /// beginning when it falls in the watched end of the title or past it
  /// (another source of the same title can be shorter). An unknown length
  /// (live streams) keeps it; the seek itself is clamped to the end.
  static Duration validResume(Duration saved, Duration duration) {
    if (saved <= Duration.zero) return Duration.zero;
    if (duration <= Duration.zero) return saved;
    return EpisodeProgress(
          positionMs: saved.inMilliseconds,
          durationMs: duration.inMilliseconds,
        ).isWatched
        ? Duration.zero
        : saved;
  }

  @override
  State<CustomVideoPlayer> createState() => _CustomVideoPlayerState();
}

class _CustomVideoPlayerState extends State<CustomVideoPlayer>
    implements PlayerPipListener {
  VideoPlayerController? _controller;
  StreamSource? _source;
  bool _ready = false, _error = false;

  /// The watch party this title plays in, if any. Null outside a party,
  /// and then nothing below behaves differently.
  PartyPlayerSync? _party;

  /// Intro and outro skipping (IntroDB). The planner decides; the player
  /// seeks through [_seekTo]. Automatic skips are off in a party.
  late final SkipPlanner _skipPlanner;

  /// The segment a Skip button offers now, if any.
  final ValueNotifier<SkipSegment?> _skipOffer = ValueNotifier(null);
  bool _skipSegmentsRequested = false;

  /// Friends' "Watching now". Null unless the viewer shares activity and is
  /// not in a party; it only ever reports, and never waits on the network.
  ActivitySession? _activity;

  /// Controls visibility. A notifier, so showing or hiding controls rebuilds
  /// only the overlay, never the video surface or the rest of the player.
  final ValueNotifier<bool> _controlsVisible = ValueNotifier(true);
  final _advisory = ContentAdvisoryController();

  /// Controls lock against accidental touches. Session-only: every player
  /// (and so every episode) starts unlocked. It blocks touches, never
  /// playback.
  final ValueNotifier<bool> _locked = ValueNotifier(false);
  final ValueNotifier<bool> _unlockVisible = ValueNotifier(false);
  Timer? _unlockHide;

  /// Whether controls are really on screen: visible and not locked. The
  /// layers that make room for the controls follow this.
  final ValueNotifier<bool> _controlsShown = ValueNotifier(true);

  /// Desktop: whether this player put the window into fullscreen, so
  /// closing it restores the window (fullscreen from F11 is left alone).
  bool _enteredFullscreen = false;

  /// What Back depends on.
  late final Listenable _backState = Listenable.merge([
    _locked,
    _controlsShown,
  ]);

  /// Remote control, on TV. [_playerFocus] is the player itself: it holds
  /// focus whenever no control does, so every key reaches [_onRemoteKey].
  /// The play buttons are where focus lands when the controls appear.
  final FocusNode _playerFocus = FocusNode(debugLabel: 'Player');
  final FocusNode _playButtonFocus = FocusNode(debugLabel: 'Play');
  final FocusNode _pausePlayFocus = FocusNode(debugLabel: 'Resume');
  final FocusNode _errorActionFocus = FocusNode(debugLabel: 'Error action');
  final FocusNode _slowOpenFocus = FocusNode(debugLabel: 'Slow open action');
  final FocusNode _subtitlePositionFocus = FocusNode(
    debugLabel: 'Subtitle position',
  );
  ModalRoute<Object?>? _route;

  /// TV interface (TVs and desktop): remote/keyboard handling, no rotation
  /// or brightness gestures. (Only a real TV also goes without the screen
  /// lock: see [_tvHardware].)
  static bool get _tv => DeviceCapabilities.usesTvLayout;

  /// A real TV, where Back reveals the controls and they stay up longer.
  static bool get _tvHardware => DeviceCapabilities.isTv;

  static bool get _desktop => DeviceCapabilities.isDesktop;

  /// Live subtitle position, so moving subtitles rebuilds only their layer.
  late final ValueNotifier<double> _subtitlePosition;
  late final Listenable _subtitleLayout = Listenable.merge([
    _controlsShown,
    _subtitlePosition,
  ]);

  /// Whether the subtitle position panel is open.
  bool _adjustingSubtitles = false;

  /// Whether the window is picture in picture (Android): only the video
  /// and its subtitles show.
  bool _inPip = false;

  /// Whether the viewer is dragging the progress bar.
  final ValueNotifier<bool> _scrubbing = ValueNotifier(false);
  int _sheetsOpen = 0;
  bool _landscapeLocked = false;
  bool _orientationDecided = false;

  /// What the viewer sees while no frame is available yet.
  String _status = 'Starting playback…';
  String? _nextStatus;

  /// How long one source may take to open before the loading view says so
  /// and offers another source.
  static const _slowOpenDelay = Duration(seconds: 15);
  Timer? _slowOpenTimer;
  bool _slowOpen = false;
  final ValueNotifier<SeekFlash?> _seekFlash = ValueNotifier(null);
  DateTime _lastSeekFlashAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _seekFlashId = 0;
  Timer? _nextEpisodeTimer;
  int? _nextEpisodeCountdown;

  /// Episode titles and the next episode, once resolved. While unresolved
  /// (or if the lookup fails) the player falls back to the season/episode
  /// label and still offers the next episode.
  EpisodeContext? _episodes;
  bool _episodesResolved = false;
  double _brightness = 1;

  /// The player's own volume, 0–1 (0 is muted): the engine's level, not the
  /// system volume. A notifier, so the Windows volume control redraws alone
  /// while the slider moves.
  final _volumeLevel = ValueNotifier<double>(1);
  double get _volume => _volumeLevel.value;
  set _volume(double value) => _volumeLevel.value = value;
  BoxFit _fit = BoxFit.contain;
  double _ratio = 0;
  late double _speed;
  SubtitleTrack? _subtitle;
  List<SubtitleCue> _cues = [];

  /// The downloaded subtitle text to show, timed from the player clock.
  final _externalCue = ExternalCueClock();
  List<VideoTrack> _videoTracks = [];
  List<VideoAudioTrack> _audioTracks = [];

  /// libmpv's extra metadata for [_audioTracks], by track id (flags,
  /// channel layout, HLS variant); empty on Media3.
  Map<String, MpvAudioTrackInfo> _audioInfo = const {};

  /// The audio language the viewer picked in this session. A reopened player
  /// (another source, a reconnect, the other engine) plays it ahead of the
  /// language preferences.
  String? _chosenAudioLanguage;

  /// Sources (by URL) whose audio libmpv could not switch this session (see
  /// [_confirmMpvAudio]); they offer no audio choice.
  final Set<String> _audioLockedSources = {};

  /// A libmpv audio switch not yet seen to play on: its source and the
  /// language chosen before it. A reopen of that source while it is pending
  /// means the switch failed it (see [_audioSwitchFailedSource]).
  ({String url, String? previousLanguage})? _unconfirmedAudioSwitch;

  /// The audio tracks the viewer can choose between: every track, less the
  /// copies of the playing audio in an HLS stream's other variants
  /// ([AudioTrackLabel.choices]).
  List<VideoAudioTrack> get _audioChoices =>
      _audioLockedSources.contains(_source?.url)
      ? const []
      : AudioTrackLabel.choices(_audioTracks, _audioInfo);

  /// The audio tracks for the debug log: ids, languages, codecs, layouts and
  /// flags as the engine reported them. No titles or URLs.
  String _describeAudioTracks() {
    final offered = _audioChoices.map((track) => track.id).toSet();
    String describe(VideoAudioTrack track) {
      final info = _audioInfo[track.id];
      return [
        '${track.id}${track.isSelected ? '*' : ''}',
        track.language ?? '-',
        track.codec ?? '-',
        info?.channelLayout ?? '${track.channelCount ?? '-'}ch',
        if (info?.isDefault == true) 'default',
        if (info?.isForced == true) 'forced',
        if (info?.visualImpaired == true) 'ad',
        if (info?.hearingImpaired == true) 'hi',
        if (!offered.contains(track.id)) 'variant-copy',
      ].join('/');
    }

    return 'tracks=${_audioTracks.length} offered=${offered.length} '
        'engine=${_engine.id.name} ${_audioTracks.map(describe).join(' ')}';
  }

  /// libmpv's extra audio metadata for the newest player, when libmpv is
  /// the engine. Read with the track list, so the two describe one file.
  Map<String, MpvAudioTrackInfo> _readAudioInfo() {
    if (_engine.id != PlayerEngineId.mediaKit) return const {};
    final mpv = MediaKitVideoPlayer.shared;
    final id = mpv?.activePlayerId;
    return id == null ? const {} : mpv!.audioTrackInfo(id);
  }

  /// Counts audio switches, so a late answer about an older one is dropped.
  int _audioRequest = 0;
  VideoTrack? _selectedVideoTrack;
  double _subtitleDelay = 0;
  late PlaybackSettings _playback;
  Timer? _pauseOverlayTimer;

  /// Whether the pause screen is up. A notifier, so it animates in and out
  /// without rebuilding the player.
  final ValueNotifier<bool> _pauseOverlay = ValueNotifier(false);

  /// Title details for the pause screen, once [CustomVideoPlayer.details]
  /// resolves.
  MediaDetails? _details;

  /// Starts the one artwork download of the session, after startup.
  Timer? _artworkTimer;
  final Set<String> _precachedArtwork = {};
  int? _artworkWidth;
  bool _nextEpisodePromptVisible = false;
  bool _nextEpisodeHandled = false;

  /// True from choosing another episode until its player replaces this one
  /// (or the switch fails): ignores further choices and holds the offers.
  bool _switchingEpisode = false;

  /// Players currently alive. Switching episodes briefly overlaps the old
  /// player (closing) with the new one (opening).
  static int _livePlayers = 0;

  /// Whether the window is currently asked to keep the screen on. Neither
  /// engine holds a wakelock itself, so playback would otherwise let the
  /// screen time out.
  static bool _keepingScreenOn = false;

  static void _setKeepScreenOn(bool value) {
    if (_keepingScreenOn == value) return;
    _keepingScreenOn = value;
    if (defaultTargetPlatform == TargetPlatform.windows) {
      unawaited(DesktopWindow.keepDisplayOn(value));
      return;
    }
    if (defaultTargetPlatform != TargetPlatform.android) return;
    unawaited(
      const MethodChannel(
        'onfeed/player',
      ).invokeMethod<void>('keepScreenOn', {'value': value}).catchError((_) {}),
    );
  }

  double? _speedBeforeHold;
  TorrentStreamSession? _torrentSession;
  Timer? _hide, _save, _hint;

  /// Saves the position when the app is hidden (sent to the background,
  /// the screen turned off, or the Windows window minimised): the process
  /// may then be killed without this screen being disposed. A close or
  /// kill is not reported, so the 15-second checkpoints cover that.
  AppLifecycleListener? _lifecycle;
  String? _gestureHint;
  String? _errorMessage;
  int _initializationGeneration = 0;
  Completer<void>? _openCancellation;
  int _lastProgressSaveBucket = -1;
  int _lastCheckpointBucket = -1;
  bool _wasPlaying = false;
  final PlaybackCoordinator _playbackCoordinator = PlaybackCoordinator();

  /// The engine new sources start on. It changes for the rest of the session
  /// once the other engine shows a picture for a source the preferred one
  /// could not play.
  final EnginePreference _enginePreference = EnginePreference(
    PlayerEngineFactory.forCurrentPlatform(),
  );

  /// The engine used by the current attempt.
  late PlayerEngine _engine = _enginePreference.preferred;
  late List<StreamSource> _sources;
  final _subtitleAddons = SubtitleAddonService();
  final _subtitleLoader = SubtitleLoader();

  /// Subtitle menu contents; an open menu updates as results arrive.
  final ValueNotifier<SubtitleMenu> _subtitleMenu = ValueNotifier(
    const SubtitleMenu(),
  );
  List<SubtitleTrack> _addonSubtitleResults = const [];
  List<SubtitleTrack> _embeddedSubtitles = const [];

  /// Current text of an embedded (libmpv) subtitle.
  final ValueNotifier<List<String>> _embeddedLines = ValueNotifier(const []);
  final List<StreamSubscription<void>> _embeddedSubscriptions = [];

  /// Set once the viewer picks a subtitle (or Off); automatic selection
  /// then never overrides that choice.
  bool _userChoseSubtitle = false;
  bool _addonSearchStarted = false;
  int _subtitleSearchGeneration = 0;

  /// The viewer's remembered subtitle choice for this title.
  late final Future<RememberedSubtitle?> _remembered;

  /// Whether every subtitle addon has answered (or none applies).
  bool _addonSearchFinished = false;
  bool _handlingFailure = false;
  bool _cachedRefreshAttempted = false;
  StreamSubscription<StreamSource>? _discoverySubscription;
  StreamDiscovery? _rediscovery;
  StreamSubscription<StreamSource>? _rediscoverySubscription;

  /// Every candidate allowed so far failed while a lookup was still running:
  /// the next worthwhile source it finds is tried instead of an error.
  bool _awaitingLookup = false;

  /// Last playback position of this session, so a source switch or recovery
  /// resumes where the viewer was rather than at the original resume point.
  Duration? _lastPosition;

  /// Length of the playing title, kept like [_lastPosition].
  Duration _lastDuration = Duration.zero;

  /// Recent automatic reconnects per source, to bound retries after the
  /// stream drops during playback.
  final Map<String, List<DateTime>> _runtimeRetries = {};

  /// Fresh lookups left for links that stopped working during this session.
  final LinkRefreshBudget _linkRefresh = LinkRefreshBudget();

  /// Off restores the behaviour before stall recovery: a stream that stops
  /// delivering without an error leaves the spinner up until the viewer acts.
  static const _recoverStalls = true;

  /// How long playback may buffer without moving before it counts as a
  /// failure. Torrents wait for peers, so they get longer, to open as well.
  static const _stallLimit = Duration(seconds: 25);
  static const _torrentStallLimit = Duration(seconds: 60);

  /// Whether the current attempt has shown playback (its position moved
  /// after play). [_ready] only says the engine accepted play: a source
  /// that fails before this is a failed start, not a dropped stream, so it
  /// is not reconnected or refreshed as if it had played.
  bool _showedPlayback = false;

  /// Ends an attempt whose engine accepted play but never moved, and never
  /// said it was buffering either, so [_stallWatchdog] cannot see it.
  Timer? _firstFrameDeadline;

  /// How long a refresh may hold recovery for its first source while other
  /// sources found earlier are still untried. With none left, it waits for
  /// the lookup as before, since there is nothing else to try.
  static const _refreshWaitWithAlternatives = Duration(seconds: 10);

  /// Watches the playing source; replaced with each attempt.
  StallWatchdog? _stallWatchdog;
  final DateTime _playerStartedAt = DateTime.now();

  /// Timings and failures of this session, for debug and profile builds.
  final PlaybackMetrics _metrics = PlaybackMetrics();
  final NetworkDestinationValidator _networkDestinations =
      NetworkDestinationValidator();
  @override
  void initState() {
    super.initState();
    unawaited(widget.advisory?.then(_advisory.provide, onError: (Object _) {}));
    _playback = widget.playbackSettings.value;
    _speed = _playback.defaultPlaybackSpeed;
    _subtitlePosition = ValueNotifier(_playback.subtitlePosition);
    // Windows remembers its player volume between videos; the first player
    // is opened at it (see the carry-over in _open).
    if (_desktop && _playback.desktopVolume > 0) {
      _volume = _playback.desktopVolume;
      _volumeBeforeMute = _volume;
    }
    _controlsVisible.addListener(_syncControlsShown);
    _locked.addListener(_syncControlsShown);
    widget.playbackSettings.addListener(_onPlaybackSettingsChanged);
    if (_desktop) DesktopWindow.fullscreen.addListener(_onFullscreenChanged);
    if (DeviceCapabilities.current.supportsPictureInPicture) {
      PlayerPip.attach(this);
      // Opened inside picture in picture (the next episode, from its
      // countdown): compact from the start.
      if (PlayerPip.inPip) {
        _inPip = true;
        _controlsVisible.value = false;
      }
    }
    if (_tv) {
      FocusManager.instance.addListener(_keepRemoteFocus);
      _pauseOverlay.addListener(_followPauseScreen);
    }
    _sources = List.of(widget.sources);
    _playbackCoordinator.replaceCandidates(_sources);
    // Fallbacks prefer the resolution tier this device and connection suit;
    // ready long before a first failure.
    unawaited(
      PlaybackQualityPolicy.resolve(_playback.preferredVideoHeight).then((
        target,
      ) {
        if (mounted) _playbackCoordinator.quality ??= target;
      }),
    );
    _party = PartyPlayerSync.forTitle(
      id: widget.item.id,
      type: widget.item.type,
      season: widget.season,
      episode: widget.episode,
    )?..attach(_PartyHandle(this));
    // A party plays at the room's pace, not the viewer's usual speed: a host
    // at 1.25x would leave everyone behind for as long as the party lasts.
    if (_party != null) _speed = 1;
    // A party is shared already, so it is not published as well.
    _activity = _party == null
        ? ActivityPublisher.instance.sessionFor(
            widget.item,
            season: widget.season,
            episode: widget.episode,
          )
        : null;
    _source = widget.source;
    _metrics.resolution = widget.resolution;
    final discovery = widget.discovery;
    if (discovery != null) {
      _discoverySubscription = _listenForSources(discovery);
    }
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    unawaited(_resolveEpisodes());
    unawaited(_resolveDetails());
    _livePlayers++;
    _lifecycle = AppLifecycleListener(
      onHide: () {
        if (_progressHandedOff) return;
        _save?.cancel();
        unawaited(_saveProgress().catchError((Object _) => <void>[]));
      },
    );
    unawaited(_startPosition); // Read alongside the stream opening.
    _skipPlanner = SkipPlanner(
      introMode: _playback.introSkip,
      outroMode: _playback.outroSkip,
      allowAutomatic: _party == null,
    );
    unawaited(_loadSkipSegments()); // Also alongside; playback never waits.
    _remembered = widget.storage
        .rememberedSubtitle(_titleKey)
        .catchError((Object _) => null);
    _initialize(widget.source);
  }

  /// Adds sources from [discovery] as fallback candidates while it runs, and
  /// resumes playback with one when every earlier candidate has failed.
  StreamSubscription<StreamSource> _listenForSources(
    StreamDiscovery discovery,
  ) {
    return discovery.updates.listen((source) {
      if (!mounted || !source.isPlayable || !_isSourceAllowed(source)) return;
      if (!_playbackCoordinator.addCandidate(source)) return;
      setState(() => _sources.add(source));
      // Waiting past the automatic budget: a source still arriving is tried
      // unless its provider or host has already failed this session.
      if (_awaitingLookup) {
        final next = _playbackCoordinator.nextAfterFailure(
          _source ?? widget.source,
          pastBudget: true,
        );
        if (next == null) return;
        PlaybackLog.log(
          'Fallback',
          'new source arrived while waiting -> ${PlaybackLog.describe(next)}',
        );
        _nextStatus = 'Trying another source…';
        unawaited(_initialize(next, resetAttempts: false));
        return;
      }
      if (_error) {
        final alternative = _playbackCoordinator.nextAfterFailure(
          _source ?? widget.source,
        );
        if (alternative == null) return;
        PlaybackLog.log(
          'Fallback',
          'new source arrived after failure -> ${PlaybackLog.describe(alternative)}',
        );
        setState(() {
          _error = false;
          _errorMessage = null;
        });
        unawaited(_initialize(alternative, resetAttempts: false));
      }
    });
  }

  /// Engine for the first attempt of [source]. Torrents play from the
  /// streamer's loopback HTTP URL, which only libmpv may open on Android.
  PlayerEngine _engineFor(StreamSource source) =>
      source.isTorrent && defaultTargetPlatform == TargetPlatform.android
      ? const MpvPlayerEngine()
      : PlayerEngineFactory.forSource(source.url, _enginePreference.preferred);

  Future<void> _initialize(
    StreamSource source, {
    bool resetAttempts = true,
    PlayerEngine? engine,
    Duration? startupTimeout,
    bool engineFallback = false,
  }) async {
    final failedCandidate = source;
    if (resetAttempts) _playbackCoordinator.reset();
    final attemptEngine = engine ?? _engineFor(source);
    _engine = attemptEngine;
    _playbackCoordinator.beginAttempt(source, attemptEngine.id);
    final attemptClock = Stopwatch()..start();
    PlaybackLog.log(
      'Player',
      'opening engine=${attemptEngine.id.name} '
          'candidate=${_playbackCoordinator.attemptedCount} '
          '${PlaybackLog.describe(source)}',
    );
    if (!mounted) return;
    _metrics
      ..interrupted()
      ..attempted();
    final previousOpen = _openCancellation;
    if (previousOpen != null && !previousOpen.isCompleted) {
      previousOpen.complete();
    }
    final cancellation = Completer<void>();
    _openCancellation = cancellation;
    final generation = ++_initializationGeneration;
    _handlingFailure = false;
    _awaitingLookup = false;
    _showedPlayback = false;
    _firstFrameDeadline?.cancel();
    _firstFrameDeadline = null;
    final old = _controller;
    _controller = null;
    final oldTorrent = _torrentSession;
    _torrentSession = null;
    try {
      await old?.dispose();
      await oldTorrent?.stop();
    } catch (_) {
      // Cleanup failure should not prevent trying the newly selected source.
    }
    if (old != null) {
      _metrics.closed(attemptClock.elapsed);
      PlaybackLog.log(
        'Player',
        'previous player closed after ${attemptClock.elapsedMilliseconds}ms',
      );
    }
    if (!mounted || generation != _initializationGeneration) return;
    setState(() {
      _ready = false;
      _error = false;
      _errorMessage = null;
      _status =
          _nextStatus ??
          (source.isTorrent ? 'Finding peers…' : 'Starting playback…');
      _nextStatus = null;
      _slowOpen = false;
    });
    _watchSlowOpen(source, generation);
    _pauseOverlay.value = false;
    _controlsVisible.value = true;
    _pauseOverlayTimer?.cancel();
    _pauseOverlayTimer = null;
    final unconfirmed = _unconfirmedAudioSwitch;
    _unconfirmedAudioSwitch = null;
    if (unconfirmed != null && unconfirmed.url == source.url) {
      _audioSwitchFailedSource(unconfirmed.url, unconfirmed.previousLanguage);
    }
    _source = source;
    _videoTracks = [];
    _audioTracks = [];
    _audioInfo = const {};
    _selectedVideoTrack = null;
    // A new source keeps an OpenSubtitles choice (same title) and a provider
    // subtitle the new source also offers. Embedded tracks belong to the
    // previous file, so they are dropped.
    final keepSubtitle = switch (_subtitle) {
      null => true,
      SubtitleTrack(source: SubtitleSource.addon) => true,
      SubtitleTrack(source: SubtitleSource.embedded) => false,
      final current => [
        ...widget.subtitles,
        ...source.subtitles,
      ].any((track) => track.url == current.url),
    };
    if (!keepSubtitle) {
      _subtitle = null;
      _cues = [];
    }
    _syncExternalCue();
    _unbindEmbeddedSubtitles();
    try {
      // Read before the torrent becomes a plain loopback stream below.
      final isTorrent = source.isTorrent;
      final stallLimit = isTorrent ? _torrentStallLimit : _stallLimit;
      if (isTorrent) {
        source = await _prepareTorrent(source, generation);
        if (mounted && generation == _initializationGeneration && !_slowOpen) {
          setState(() => _status = 'Loading video…');
        }
      }
      // MediaKit/libmpv performs native media requests, so source preparation
      // preflights public hosts before the URL crosses into the native engine.
      // The only bypass is the loopback URL created by Reelish's torrent
      // streamer after validating its magnet and tracker inputs.
      final opened = await _playbackCoordinator.prepareAndOpen(
        source,
        engine: attemptEngine,
        allowLoopback: isTorrent,
        startupTimeout:
            startupTimeout ??
            (isTorrent
                ? _torrentStallLimit
                : Duration(
                    seconds: widget.sourceFromCache && !_cachedRefreshAttempted
                        ? 7
                        : 20,
                  )),
        cancellation: cancellation.future,
      );
      final playable = opened.source;
      final c = opened.controller;
      if (!mounted || generation != _initializationGeneration) {
        await c.dispose();
        return;
      }
      PlaybackLog.log(
        'Player',
        'initialized in ${attemptClock.elapsedMilliseconds}ms '
            '(${DateTime.now().difference(_playerStartedAt).inMilliseconds}ms '
            'since screen open) type=${playable.streamType.name} '
            'engine=${attemptEngine.id.name}',
      );
      // What the provider claimed against what the engine opened: claims are
      // never verified before playing (docs/playback/quality-prioritization.md).
      PlaybackLog.log(
        'Quality',
        'claimed=${SourceQuality.claimedHeight(source) ?? '?'}p '
            'actual=${c.value.size.height.round()}p '
            'target=${_playbackCoordinator.quality?.height ?? '?'}p',
      );
      _metrics.opened(attemptClock.elapsed, prepared: opened.preparation);
      _metrics.sourceType(isTorrent ? 'torrent' : playable.streamType.name);
      CrashReporter.instance
        ..setContext(CrashContext.playbackState, 'opening')
        ..setContext(CrashContext.playbackEngine, attemptEngine.id.name);
      _controller = c;
      _bindEmbeddedSubtitles(c);
      // Track menus are optional. Query both concurrently and never make
      // playback wait indefinitely for a backend that does not expose tracks.
      Future<void> loadVideoTracks() async {
        try {
          final tracks = c.isVideoTrackSupportAvailable()
              ? await c.getVideoTracks()
              : <VideoTrack>[];
          if (generation != _initializationGeneration) return;
          _videoTracks = tracks
            ..sort((a, b) => (b.height ?? 0).compareTo(a.height ?? 0));
          await _applyPreferredVideoTrack(c, generation);
        } catch (_) {
          if (generation == _initializationGeneration) _videoTracks = [];
        }
      }

      Future<void> loadAudioTracks() async {
        try {
          final tracks = c.isAudioTrackSupportAvailable()
              ? await c.getAudioTracks()
              : <VideoAudioTrack>[];
          if (generation == _initializationGeneration) {
            _audioTracks = tracks;
            _audioInfo = _readAudioInfo();
            PlaybackLog.log('Audio', _describeAudioTracks());
          }
        } catch (_) {
          if (generation == _initializationGeneration) {
            _audioTracks = [];
            _audioInfo = const {};
          }
        }
      }

      await Future.wait<void>([
        loadVideoTracks(),
        loadAudioTracks(),
      ]).timeout(const Duration(seconds: 2), onTimeout: () => <void>[]);
      await _applyPreferredAudio(c, beforePlay: true);
      // A newer source, episode or close during the track queries above has
      // already disposed [c]; it must not be listened to or played.
      if (!mounted || generation != _initializationGeneration) return;
      if (_subtitle == null) unawaited(_applyPreferredSubtitle());
      _stallWatchdog?.dispose();
      _stallWatchdog = _recoverStalls
          ? StallWatchdog(
              limit: stallLimit,
              onStall: () => _onStall(generation),
            )
          : null;
      c.addListener(_tick);
      // Engines start at 1x, so only a non-default speed needs a round trip.
      if (_speed != 1) {
        try {
          await c.setPlaybackSpeed(_speed).timeout(const Duration(seconds: 2));
        } catch (_) {
          // Playback at normal speed can proceed if the backend is slow here.
        }
      }
      // Volume and mute belong to the session: a reconnect, another source
      // or stall recovery must not start the new player at full volume (on
      // a phone, after the swipe lowered it; the slider would then jump).
      // Set before play, so it never starts loud. TV never changes it.
      if (_volume != 1) {
        try {
          await c.setVolume(_volume).timeout(const Duration(seconds: 2));
        } catch (_) {
          // The engine keeps full volume if it refuses; playback continues.
        }
      }
      // A party decides where to start, from its state at this moment.
      final duration = c.value.duration;
      final resume =
          _party?.takeOpeningPosition() ??
          _lastPosition ??
          CustomVideoPlayer.validResume(await _startPosition, duration);
      if (resume > Duration.zero) {
        final safeResume =
            duration > const Duration(seconds: 1) && resume >= duration
            ? duration - const Duration(seconds: 1)
            : resume;
        try {
          await c.seekTo(safeResume).timeout(const Duration(seconds: 2));
        } catch (_) {
          // Some live streams do not support seeking; playback can continue.
        }
      }
      if (!mounted || generation != _initializationGeneration) return;
      // A play request the engine never answers would leave the viewer on
      // the loading screen. It fails as an engine problem, so the other
      // engine gets the same source before another source is tried.
      // A paused party, or one yet to start, leaves this player waiting.
      if (_party?.holdOpening != true) {
        _metrics.playRequested();
        await c.play().timeout(
          const Duration(seconds: 10),
          onTimeout: () => throw const EngineStartTimeout(),
        );
      }
      if (mounted && generation == _initializationGeneration) {
        PlaybackLog.log(
          'Player',
          'play accepted after ${attemptClock.elapsedMilliseconds}ms '
              '(${DateTime.now().difference(_playerStartedAt).inMilliseconds}ms '
              'since screen open)',
        );
        _awaitFirstFrame(c, generation, attemptClock, attemptEngine);
        _watchForPicture(c, generation, attemptEngine, failedCandidate);
        if (_party?.holdOpening != true) {
          _armFirstFrameDeadline(c, generation, failedCandidate, stallLimit);
        }
        // The other engine started what the preferred one could not. It is
        // tried first for the rest of the session once it shows a picture
        // (_awaitFirstFrame), not on accepting play: some sources fail a
        // moment later, when the codec opens.
        if (engineFallback) _enginePreference.fallbackStarted(attemptEngine);
        _slowOpenTimer?.cancel();
        setState(() {
          _ready = true;
          _slowOpen = false;
        });
        // Nothing else reports readiness to a player that is waiting.
        _party?.playerChanged();
        // Pause artwork downloads once, after startup has had the network,
        // so the first pause shows it from memory.
        _artworkTimer ??= Timer(
          const Duration(seconds: 4),
          _precachePauseArtwork,
        );
        _decideOrientation(c);
        // Subtitle discovery starts once the video plays, never before it.
        unawaited(_searchSubtitleAddons());
        unawaited(
          widget.storage.saveLastStream(
            widget.item,
            _source ?? source,
            cacheKey: widget.streamCacheKey,
          ),
        );
        _scheduleHide();
      }
    } catch (error) {
      await _handleFailure(failedCandidate, error, generation);
    }
  }

  /// How long Media3 may play with no picture before the source counts as a
  /// rendering failure.
  static const _noPictureGrace = Duration(seconds: 4);

  /// Catches audio playing over a black screen on Media3.
  ///
  /// Media3 drops a video track it cannot decode (an unsupported codec or
  /// profile) and plays the audio alone without reporting an error; its video
  /// size then stays zero. After [_noPictureGrace] of such playback the
  /// source is handed to the failure policy as a rendering failure, which
  /// tries it on the other engine at the same position. libmpv reports its
  /// size differently, so it keeps the viewer's manual engine switch.
  void _watchForPicture(
    VideoPlayerController controller,
    int generation,
    PlayerEngine engine,
    StreamSource source,
  ) {
    if (engine.id != PlayerEngineId.media3 || !controller.value.size.isEmpty) {
      return;
    }
    final start = controller.value.position;
    late VoidCallback listener;
    listener = () {
      final value = controller.value;
      if (!mounted ||
          generation != _initializationGeneration ||
          value.hasError ||
          !value.size.isEmpty) {
        controller.removeListener(listener);
        return;
      }
      if (value.isPlaying && value.position - start >= _noPictureGrace) {
        controller.removeListener(listener);
        PlaybackLog.log('Failure', 'audio is playing but no picture appeared');
        unawaited(
          _handleFailure(source, PlaybackFailure.noPicture, generation),
        );
      }
    };
    controller.addListener(listener);
  }

  /// Fails the attempt when [controller] accepted play but its position has
  /// not moved after [limit]. The stall watchdog only sees an engine that
  /// says it is buffering; one that never says so would otherwise leave the
  /// viewer on a still picture with every other source untried. It fails as
  /// an engine problem, so on Android the other engine gets the same source
  /// first. Paused by the viewer before the first frame, it waits again.
  void _armFirstFrameDeadline(
    VideoPlayerController controller,
    int generation,
    StreamSource source,
    Duration limit,
  ) {
    _firstFrameDeadline?.cancel();
    _firstFrameDeadline = Timer(limit, () {
      _firstFrameDeadline = null;
      if (!mounted ||
          generation != _initializationGeneration ||
          _showedPlayback) {
        return;
      }
      if (!controller.value.isPlaying) {
        _armFirstFrameDeadline(controller, generation, source, limit);
        return;
      }
      PlaybackLog.log(
        'Failure',
        'no playback ${limit.inSeconds}s after play was accepted',
      );
      unawaited(_handleFailure(source, const EngineStartTimeout(), generation));
    });
  }

  /// Follows the start of playback: notes the first frame (the position
  /// starts advancing after play) for diagnostics, then, after a second of
  /// playback with a picture, tells [_enginePreference] that [engine] really
  /// plays this source.
  void _awaitFirstFrame(
    VideoPlayerController controller,
    int generation,
    Stopwatch attemptClock,
    PlayerEngine engine,
  ) {
    final start = controller.value.position;
    var noted = false;
    late VoidCallback listener;
    listener = () {
      final value = controller.value;
      if (generation != _initializationGeneration || value.hasError) {
        controller.removeListener(listener);
        return;
      }
      if (!value.isPlaying) return;
      if (!noted && value.position > start) {
        noted = true;
        _showedPlayback = true;
        _firstFrameDeadline?.cancel();
        _firstFrameDeadline = null;
        // Some streams list their audio tracks only once they play.
        unawaited(_refreshAudioTracks(controller));
        _metrics.firstFrame(engine.id.name);
        _advisory.playbackStarted();
        _activity?.playing(
          remaining: value.duration > Duration.zero
              ? value.duration - value.position
              : null,
        );
        CrashReporter.instance.setContext(
          CrashContext.playbackState,
          'playing',
        );
        PlaybackLog.log(
          'Player',
          'first frame after ${attemptClock.elapsedMilliseconds}ms '
              '(${DateTime.now().difference(_playerStartedAt).inMilliseconds}ms '
              'since screen open)',
        );
        PerfTimeline.end('PLAY_PRESSED', 'FIRST_FRAME', finish: true);
      }
      // Media3 can play sound with no picture (see _watchForPicture), so it
      // needs a video size too; libmpv reports its size differently.
      final picture = engine.id != PlayerEngineId.media3 || !value.size.isEmpty;
      if (value.position - start >= const Duration(seconds: 1) && picture) {
        controller.removeListener(listener);
        _enginePreference.presented(engine);
      }
    };
    controller.addListener(listener);
  }

  /// Single failure policy for open and mid-playback errors.
  ///
  /// 1. A source that was playing and then dropped is reconnected on the same
  ///    engine with a short backoff (at most twice in two minutes).
  /// 2. Engine-specific failures (format, decoder, rendering, or Media3's
  ///    unspecific "source error") retry the same URL once on the other
  ///    engine. Network, HTTP, DNS and timeout failures do not, because the
  ///    other engine would reach the same server.
  /// 3. Otherwise the next ranked source is tried, up to the coordinator's
  ///    budget of distinct sources, resuming at the current position.
  Future<void> _handleFailure(
    StreamSource failedCandidate,
    Object error,
    int generation,
  ) async {
    if (!mounted ||
        generation != _initializationGeneration ||
        _handlingFailure) {
      return;
    }
    _handlingFailure = true;
    // An engine that failed before showing a picture does not take over.
    _enginePreference.attemptEnded();
    _stallWatchdog?.dispose();
    _stallWatchdog = null;
    _firstFrameDeadline?.cancel();
    _firstFrameDeadline = null;
    // Played, not just accepted: a source that never moved is a failed
    // start. Reconnecting it, refreshing its link or skipping the other
    // engine as for a dropped stream only delays the next source.
    final wasPlaying = _ready && _showedPlayback;
    _reportPip(null);
    final failedEngine = _engine;
    final failedController = _controller;
    _controller = null;
    failedController?.removeListener(_tick);
    // Desktop: nothing plays now, and with the controller gone [_tick] no
    // longer follows playback, so the display would stay awake on the error
    // screen until the player closed. The next player turns it back on.
    if (_desktop) _setKeepScreenOn(false);
    _unbindEmbeddedSubtitles();
    _metrics.interrupted();
    final closeClock = Stopwatch()..start();
    try {
      await failedController?.dispose();
      await _torrentSession?.stop();
    } catch (_) {}
    if (failedController != null) _metrics.closed(closeClock.elapsed);
    _torrentSession = null;
    if (!mounted || generation != _initializationGeneration) return;

    // Every cancellation Reelish makes (a newer source, an episode change,
    // closing) moves the generation on first and returned above. Here
    // "cancelled" is only wording in the engine's own error for this player,
    // so it is handled like any unexplained failure: stopping would leave
    // the viewer on the loading screen with nothing to retry.
    final classified = PlaybackFailure.classify(error);
    final failure = classified.kind == PlaybackFailureKind.cancelled
        ? PlaybackFailure(PlaybackFailureKind.unknown, error)
        : classified;
    _metrics.failure(failure.kind);
    PlaybackDiagnostics.failed(
      failure.kind,
      engine: failedEngine.id.name,
      wasPlaying: wasPlaying,
    );
    PlaybackLog.log(
      'Failure',
      'kind=${failure.kind.name}'
          '${failure.statusCode == null ? '' : ' status=${failure.statusCode}'} '
          'engine=${failedEngine.id.name} wasPlaying=$wasPlaying '
          '${PlaybackLog.describe(failedCandidate)} '
          'detail="${_safePlaybackError(error.toString())}"',
    );
    if (wasPlaying) {
      _metrics.recovering();
      _linkRefresh.played(_sourceKey(failedCandidate));
    }

    // Reconnecting cannot help a picture that was never drawn, or a link the
    // server has refused.
    if (wasPlaying &&
        failure.kind != PlaybackFailureKind.rendering &&
        !failure.linkRejected &&
        _allowReconnect(failedCandidate)) {
      final attempt = _runtimeRetries[_sourceKey(failedCandidate)]!.length;
      final delay = Duration(seconds: attempt == 1 ? 1 : 3);
      PlaybackLog.log(
        'Fallback',
        'reconnecting same source in ${delay.inSeconds}s (attempt $attempt)',
      );
      setState(() {
        _ready = false;
        _status = 'Reconnecting…';
      });
      await Future<void>.delayed(delay);
      if (!mounted || generation != _initializationGeneration) return;
      _nextStatus = 'Reconnecting…';
      await _initialize(
        failedCandidate,
        resetAttempts: false,
        engine: failedEngine,
      );
      return;
    }

    if (await _refreshAfterCachedFailure(failedCandidate)) return;
    // Rediscovery can take seconds; the viewer may have left or picked
    // another source meanwhile.
    if (!mounted || generation != _initializationGeneration) return;
    if (await _refreshDeadLink(failedCandidate, failure)) return;
    if (!mounted || generation != _initializationGeneration) return;

    final alternateEngine = PlayerEngineFactory.alternateFor(failedEngine);
    // A picture that never appeared is also worth the other engine after
    // playback started: the audio was playing, the video was not.
    if ((!wasPlaying || failure.kind == PlaybackFailureKind.rendering) &&
        failure.canTryAnotherEngine &&
        alternateEngine != null &&
        PlayerEngineFactory.canOpen(alternateEngine, failedCandidate.url) &&
        _playbackCoordinator.beginAttempt(
          failedCandidate,
          alternateEngine.id,
        )) {
      PlaybackLog.log(
        'Fallback',
        'engine ${failedEngine.id.name} -> ${alternateEngine.id.name} '
            'for the same source',
      );
      await _initialize(
        failedCandidate,
        resetAttempts: false,
        engine: alternateEngine,
        engineFallback: true,
        // A server problem fails fast on either engine; only a slow first
        // open needs the full startup allowance.
        startupTimeout: const Duration(seconds: 12),
      );
      return;
    }

    _playbackCoordinator.recordFailure(
      failedCandidate,
      kind: failure.kind,
      // The engine read the response and found no video: the host sent a
      // page, not a file. Windows' one-DASH-per-session refusal says
      // nothing about the host.
      hostSentNoVideo:
          failure.kind == PlaybackFailureKind.format &&
          error is! DashReopenUnsupported,
    );
    final alternative = failure.canTryAnotherSource
        ? _playbackCoordinator.nextAfterFailure(failedCandidate)
        : null;
    if (alternative != null) {
      PlaybackLog.log(
        'Fallback',
        'candidate=${_playbackCoordinator.attemptedCount} -> '
            'candidate=${_playbackCoordinator.attemptedCount + 1} '
            '${PlaybackLog.describe(alternative)}',
      );
      _nextStatus = 'Trying another source…';
      await _initialize(alternative, resetAttempts: false);
      return;
    }

    if (!mounted || generation != _initializationGeneration) return;
    // A provider that answers first can fill the whole budget with links
    // that do not play while others are still looking. With a lookup still
    // running, its next source is tried (_listenForSources) instead of the
    // viewer being shown an error that a source seconds away would fix.
    final running = [
      widget.discovery,
      _rediscovery,
    ].whereType<StreamDiscovery>().where((lookup) => lookup.isRunning).toList();
    if (failure.canTryAnotherSource && running.isNotEmpty) {
      // One that arrived during the last attempt has not been offered yet.
      final late = _playbackCoordinator.nextAfterFailure(
        failedCandidate,
        pastBudget: true,
      );
      if (late != null) {
        PlaybackLog.log(
          'Fallback',
          'budget spent, lookup running -> ${PlaybackLog.describe(late)}',
        );
        _nextStatus = 'Trying another source…';
        await _initialize(late, resetAttempts: false);
        return;
      }
      PlaybackLog.log('Fallback', 'no candidate left; waiting for the lookup');
      setState(() {
        _awaitingLookup = true;
        _status = 'Finding another source…';
      });
      _giveUpWhenLookupsEnd(running, failure, generation);
      return;
    }
    _showPlaybackFailed(failure);
  }

  /// Ends a wait for [lookups] (see [_handleFailure]): when every one has
  /// finished or been cancelled and nothing they found started, the viewer
  /// gets the error after all.
  void _giveUpWhenLookupsEnd(
    List<StreamDiscovery> lookups,
    PlaybackFailure failure,
    int generation,
  ) {
    unawaited(
      Future.wait([
        for (final lookup in lookups)
          Future.any([lookup.finished, lookup.whenCancelled]),
      ]).then((_) {
        if (!mounted ||
            !_awaitingLookup ||
            generation != _initializationGeneration) {
          return;
        }
        PlaybackLog.log('Fallback', 'lookup ended without a playable source');
        _showPlaybackFailed(failure);
      }),
    );
  }

  void _showPlaybackFailed(PlaybackFailure failure) {
    _awaitingLookup = false;
    final attempted = _playbackCoordinator.attemptedCount;
    _metrics.gaveUp();
    CrashReporter.instance.setContext(CrashContext.playbackState, 'failed');
    setState(() {
      _error = true;
      _errorMessage = attempted > 1
          ? 'Could not play $attempted sources. ${failure.userMessage}'
          : failure.userMessage;
    });
    _party?.playerChanged();
  }

  /// Playback stuck buffering for the stall limit: handled like a dropped
  /// stream (reconnect, then another source), as a timeout.
  void _onStall(int generation) {
    if (!mounted || generation != _initializationGeneration) return;
    PlaybackLog.log('Failure', 'buffering without progress; recovering');
    _metrics.stall();
    unawaited(
      _handleFailure(
        _source ?? widget.source,
        TimeoutException('The stream stopped delivering video.'),
        generation,
      ),
    );
  }

  String _sourceKey(StreamSource source) =>
      _playbackCoordinator.sourceKey(source);

  /// Allows at most two automatic reconnects per source in two minutes, so a
  /// stream that keeps dropping moves on instead of retrying forever.
  bool _allowReconnect(StreamSource source) {
    final now = DateTime.now();
    final recent = (_runtimeRetries[_sourceKey(source)] ?? [])
      ..removeWhere(
        (time) => now.difference(time) > const Duration(minutes: 2),
      );
    if (recent.length >= 2) return false;
    _runtimeRetries[_sourceKey(source)] = recent..add(now);
    return true;
  }

  String _safePlaybackError(String error) {
    final cleaned = error.replaceFirst('Exception: ', '').trim();
    final normalized = cleaned.toLowerCase();
    if (normalized.contains('failed to open') ||
        normalized.contains('could not open')) {
      // Native player errors may omit the URL scheme while still including a
      // signed URL's path and query. Never show that raw input to the user.
      return 'The selected stream could not be opened. Try another source or provider.';
    }
    if (normalized.contains('failed to recognize file format') ||
        normalized.contains('unrecognizedinputformatexception') ||
        normalized.contains('unrecognized input format')) {
      return 'The provider did not return a recognizable video stream. Try another source or provider.';
    }
    // Signed stream URLs can carry credentials in their query string. Keep
    // the hostname for diagnostics without rendering the signed URL/token.
    return cleaned.replaceAllMapped(
      RegExp(r'https?://[^\s,()]+', caseSensitive: false),
      (match) {
        final uri = Uri.tryParse(match.group(0)!);
        return uri?.host.isNotEmpty == true ? uri!.host : 'the stream URL';
      },
    );
  }

  Future<void> _beginHoldSpeed() async {
    final controller = _controller;
    if (!_playback.holdToSpeed || controller == null || !_ready) return;
    // A party plays at the room's pace.
    if (_party != null) return;
    if (_speedBeforeHold != null) return;
    _speedBeforeHold = _speed;
    try {
      await controller.setPlaybackSpeed(_playback.holdSpeed);
    } catch (_) {
      _speedBeforeHold = null;
    }
  }

  Future<void> _endHoldSpeed() async {
    final controller = _controller;
    final previousSpeed = _speedBeforeHold;
    _speedBeforeHold = null;
    if (controller == null || previousSpeed == null) return;
    try {
      await controller.setPlaybackSpeed(previousSpeed);
    } catch (_) {}
  }

  /// Plays the next episode (the offer, its countdown, and the panel's Next
  /// button all come here), as listed in [EpisodeContext].
  Future<void> _startNextEpisode() async {
    if (_switchingEpisode) return;
    _nextEpisodeTimer?.cancel();
    if (mounted) setState(() => _nextEpisodePromptVisible = false);
    final next = (await _episodeContext())?.next;
    if (!mounted) return;
    if (next == null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('There is no next episode available.')),
      );
      return;
    }
    await _playEpisode(next);
  }

  /// The episode list, waiting for it if it is still loading.
  Future<EpisodeContext?> _episodeContext() async {
    if (_episodesResolved) return _episodes;
    try {
      return await widget.episodeContext;
    } catch (_) {
      return null;
    }
  }

  /// Whether this is a series episode another one can be chosen from.
  bool get _canSwitchEpisodes =>
      widget.item.type == 'series' &&
      widget.onPlayEpisode != null &&
      widget.season != null &&
      widget.episode != null;

  /// Set once this episode's position is saved and handed over to the
  /// player that replaces it, so disposing this one saves nothing stale.
  bool _progressHandedOff = false;

  /// A source a link refresh found while an episode switch was running: not
  /// opened then, since this episode is being left (PB-04). [_playEpisode]
  /// opens it if the viewer stays.
  StreamSource? _sourceAfterSwitch;

  /// The single way this player moves to another episode. The current
  /// position is saved first, so each episode keeps its own progress.
  /// Repeated taps while a switch is running are ignored.
  Future<void> _playEpisode(EpisodeRef target, {bool remote = false}) async {
    final play = widget.onPlayEpisode;
    if (play == null || _switchingEpisode || !mounted) return;
    if (target.season == widget.season && target.episode == widget.episode) {
      return;
    }
    // In a party the host moves everyone; a guest follows ([remote]).
    final party = _party;
    if (party != null && !remote) {
      if (!party.allowEpisodeChange()) return;
      party.localEpisode(target.season, target.episode);
    }
    setState(() => _switchingEpisode = true);
    _nextEpisodeTimer?.cancel();
    final c = _controller;
    final wasPlaying = c?.value.isPlaying ?? false;
    if (wasPlaying) unawaited(c!.pause().catchError((Object _) {}));
    try {
      await _saveProgress();
    } catch (_) {
      // Progress is best effort; the switch still happens.
    }
    if (!mounted) return;
    _progressHandedOff = true;
    var released = false;
    try {
      await play(
        target,
        EpisodeHandOff(
          context: context,
          release: () {
            released = true;
            return _releaseEngine(target);
          },
        ),
      );
    } catch (_) {}
    // Still mounted: no stream was found, or the viewer cancelled. Continue
    // where they were.
    if (!mounted) return;
    _progressHandedOff = false;
    setState(() => _switchingEpisode = false);
    // A link refresh that finished during the switch (PB-04) holds this
    // episode's fresh source; the dead one it replaced is not reopened.
    final refreshed = _sourceAfterSwitch;
    _sourceAfterSwitch = null;
    if (released || refreshed != null) {
      // The new player did not open after all; reopen this episode at the
      // position it was left.
      unawaited(_initialize(refreshed ?? _source ?? widget.source));
      return;
    }
    if (wasPlaying && identical(c, _controller)) {
      unawaited(c!.play().catchError((Object _) {}));
    }
  }

  /// Lets go of the video engine (and torrent session) before [target]'s
  /// player opens, showing a short status meanwhile. The last position is
  /// kept, so this episode can still be reopened.
  Future<void> _releaseEngine(EpisodeRef target) async {
    if (!mounted) return;
    _initializationGeneration++;
    _stallWatchdog?.dispose();
    _stallWatchdog = null;
    _reportPip(null);
    final opening = _openCancellation;
    if (opening != null && !opening.isCompleted) opening.complete();
    _pauseOverlayTimer?.cancel();
    _pauseOverlay.value = false;
    final controller = _controller;
    _controller = null;
    controller?.removeListener(_tick);
    _unbindEmbeddedSubtitles();
    final torrent = _torrentSession;
    _torrentSession = null;
    setState(() {
      _ready = false;
      _status = 'Opening ${target.code}…';
    });
    try {
      await controller?.dispose();
      await torrent?.stop();
    } catch (_) {
      // The new episode opens either way.
    }
  }

  /// Opens the episode panel over the playing video.
  Future<void> _openEpisodes() async {
    if (_switchingEpisode) return;
    final episodes = await _episodeContext();
    if (!mounted) return;
    if (episodes == null || episodes.episodes.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text('The episode list is not available right now.'),
        ),
      );
      return;
    }
    var progress = SeriesProgress.empty;
    try {
      // Saved first, so this episode's card shows where the viewer is now.
      await _saveProgress();
      progress = await widget.storage.seriesProgress(widget.item);
    } catch (_) {}
    if (!mounted) return;
    final chosen = await _withSheet(
      () => EpisodePanel.show(
        context,
        seriesTitle: widget.item.name,
        episodes: episodes.episodes,
        progress: progress,
        current: episodes.current,
        previous: episodes.previous,
        next: episodes.next,
      ),
    );
    if (chosen == null || !mounted) return;
    await _playEpisode(chosen);
  }

  /// One subtitle line in the viewer's style; nothing when [text] is empty.
  Widget _subtitleBox(String text) {
    if (text.isEmpty) return const SizedBox.shrink();
    return Center(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Color(_playback.subtitleBackgroundColor),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
          child: _subtitleText(text),
        ),
      ),
    );
  }

  /// The subtitle box, with sample text while the position panel is open
  /// and nothing is being said, so there is always something to place.
  Widget _positionedSubtitleBox(String text) => _subtitleBox(
    text.isEmpty && _adjustingSubtitles ? 'Subtitles appear here' : text,
  );

  Widget _subtitleText(String text) {
    final weight = _playback.subtitleBold ? FontWeight.w700 : FontWeight.w500;
    final outline = TextStyle(
      fontSize: _playback.subtitleSize,
      fontWeight: weight,
      foreground: Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = Color(_playback.subtitleOutlineColor),
    );
    final fill = TextStyle(
      fontSize: _playback.subtitleSize,
      fontWeight: weight,
      color: Color(_playback.subtitleTextColor),
      shadows: const [Shadow(blurRadius: 5, color: Colors.black54)],
    );
    return Stack(
      alignment: Alignment.center,
      children: [
        if (_playback.subtitleOutline)
          ExcludeSemantics(
            child: Text(text, textAlign: TextAlign.center, style: outline),
          ),
        Text(text, textAlign: TextAlign.center, style: fill),
      ],
    );
  }

  Future<void> _retryPlayback() async {
    setState(() {
      _error = false;
      _errorMessage = null;
    });
    // Fresh provider links replace expired ones; the first fresh source plays
    // as soon as it arrives instead of waiting for every provider.
    if (await _rediscoverAndPlay(prefer: _source)) return;
    if (mounted) await _initialize(_source!);
  }

  /// Runs provider discovery again and starts the first returned source, or
  /// the one matching [prefer]. Returns false when no source was found.
  Future<bool> _rediscoverAndPlay({StreamSource? prefer}) async {
    final rediscover = widget.onRediscover;
    if (rediscover == null) return false;
    final StreamDiscovery discovery;
    final StreamSource? first;
    if (mounted) setState(() => _status = 'Finding best stream…');
    try {
      final previous = _rediscovery;
      discovery = rediscover();
      // A lookup this player already follows has no new links: it would
      // hand back the one that just failed (PB-05). Leave it running, for
      // its late sources, and let the failure policy move on.
      if (identical(discovery, widget.discovery) ||
          identical(discovery, previous)) {
        return false;
      }
      previous?.cancel();
      _rediscovery = discovery;
      // Sources found earlier and not tried yet can play now; a lookup may
      // take its whole search cap to answer. With any left, the refresh
      // gets a bounded wait, then keeps running: its sources still arrive
      // as candidates through the subscription below.
      final untried = _playbackCoordinator.candidates.any(
        (source) =>
            _isSourceAllowed(source) &&
            !_playbackCoordinator.wasAttempted(source),
      );
      first = untried
          ? await discovery.firstSource.timeout(
              _refreshWaitWithAlternatives,
              onTimeout: () => null,
            )
          : await discovery.firstSource;
    } catch (_) {
      return false;
    }
    unawaited(_rediscoverySubscription?.cancel());
    if (!mounted) return false;
    // Subscribed even when nothing came yet: a late fresh source is then a
    // candidate like any other, and resumes playback after a failure.
    _rediscoverySubscription = _listenForSources(discovery);
    if (first == null) {
      PlaybackLog.log('Resolve', 'rediscovery has no source yet; moving on');
      return false;
    }
    final fresh = discovery.sources.where(_isSourceAllowed).toList();
    if (fresh.isEmpty) return false;
    PlaybackLog.log('Resolve', 'rediscovery found ${fresh.length} source(s)');
    // Fresh links first, then the sources found earlier that were never
    // tried: a refresh that answers with fewer sources must not drop them.
    // Sources already tried stay out; the attempt budget starts again with
    // the fresh link.
    final freshKeys = {for (final source in fresh) _sourceKey(source)};
    final merged = [
      ...fresh,
      for (final source in _playbackCoordinator.candidates)
        if (_isSourceAllowed(source) &&
            !_playbackCoordinator.wasAttempted(source) &&
            !freshKeys.contains(_sourceKey(source)))
          source,
    ];
    _sources = merged;
    _playbackCoordinator
      ..replaceCandidates(merged)
      ..reset();
    final match = prefer == null
        ? null
        : fresh
              .where(
                (source) =>
                    source.name == prefer.name &&
                    source.providerName == prefer.providerName &&
                    source.description == prefer.description,
              )
              .firstOrNull;
    final next = match ?? fresh.first;
    // The viewer is moving to another episode (PB-04): opening this one now
    // would play it behind the hand-off, or beside the new episode's player
    // once the engine is released. Keep it for when the switch falls
    // through; any other recovery is unaffected.
    if (_switchingEpisode) {
      _sourceAfterSwitch = next;
      return true;
    }
    await _initialize(next);
    return true;
  }

  /// A cached link that fails is usually an expired signed URL. Replace it
  /// with fresh provider results once per session.
  Future<bool> _refreshAfterCachedFailure(StreamSource failed) async {
    if (!widget.sourceFromCache ||
        _cachedRefreshAttempted ||
        failed.url != widget.source.url) {
      return false;
    }
    _cachedRefreshAttempted = true;
    PlaybackLog.log('Fallback', 'cached link failed; rediscovering sources');
    return _rediscoverAndPlay();
  }

  /// A source that was playing and no longer opens usually has an expired
  /// link. Asks the providers for a fresh one and returns to the same source
  /// where it can, before anything else is tried. [_initialize] resumes at
  /// the last position.
  Future<bool> _refreshDeadLink(
    StreamSource failed,
    PlaybackFailure failure,
  ) async {
    if (failed.isTorrent || !_linkRefresh.take(_sourceKey(failed), failure)) {
      return false;
    }
    PlaybackLog.log('Fallback', 'link stopped working; rediscovering sources');
    setState(() => _ready = false);
    return _rediscoverAndPlay(prefer: failed);
  }

  late final TorrentSourcePreparer _torrents = TorrentSourcePreparer(
    storage: widget.storage,
    destinations: _networkDestinations,
  );

  Future<StreamSource> _prepareTorrent(StreamSource source, int generation) {
    return _torrents.prepare(
      source,
      // The viewer may close the player or pick another source while the
      // session starts; dispose and the next attempt stop _torrentSession.
      superseded: () => !mounted || generation != _initializationGeneration,
      onSession: (session) => _torrentSession = session,
    );
  }

  /// Controls hide only while playback is running and the viewer is not
  /// scrubbing, using a sheet, or looking at an error.
  bool get _canAutoHide {
    final c = _controller;
    return c != null &&
        _ready &&
        !_error &&
        c.value.isPlaying &&
        !_scrubbing.value &&
        _sheetsOpen == 0;
  }

  void _scheduleHide() {
    _hide?.cancel();
    // Read from across the room with a remote, TV controls stay up longer.
    _hide = Timer(Duration(milliseconds: _tvHardware ? 5000 : 3500), () {
      if (mounted && _canAutoHide) _controlsVisible.value = false;
    });
  }

  static final _arrowKeys = {
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
  };
  static final _selectKeys = {
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.gameButtonA,
  };

  /// Tells the viewer when [source] is taking long to open. Each attempt
  /// starts over: moving to another source is progress of its own.
  void _watchSlowOpen(StreamSource source, int generation) {
    _slowOpenTimer?.cancel();
    _slowOpenTimer = Timer(_slowOpenDelay, () {
      if (!mounted ||
          generation != _initializationGeneration ||
          _ready ||
          _error) {
        return;
      }
      setState(() {
        _slowOpen = true;
        // Recovery after a failure has its own status.
        if (source.isTorrent && !_handlingFailure) {
          _status = 'Still loading. This torrent is slow.';
        }
      });
    });
  }

  /// The remote, on TV. Keys reach this while the player or one of its
  /// controls has focus; a sheet or dialog over the player takes its own.
  ///
  /// Media keys always act on playback. While the controls are hidden the
  /// D-pad drives playback itself: Left/Right seek 10 s (quick presses add
  /// up, as double-taps do) and Up, Down or Select bring the controls up
  /// with focus on play. With a control focused, the D-pad moves between
  /// controls as usual and every press keeps them on screen.
  KeyEventResult _onRemoteKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final repeat = event is KeyRepeatEvent;
    final c = _controller;
    final playable = c != null && _ready;
    // Locked: the player's shortcuts are off whichever widget has focus (the
    // lock overlay normally takes keys first and reveals the unlock button).
    // F still toggles fullscreen, which the lock leaves alone.
    if (_locked.value && playable && key != LogicalKeyboardKey.keyF) {
      return KeyEventResult.ignored;
    }
    if (_desktop) {
      // Keyboard on desktop: Space plays or pauses wherever focus is in the
      // player; F toggles fullscreen. Arrows keep the remote behaviour.
      if (key == LogicalKeyboardKey.space) {
        if (!repeat && playable) {
          _togglePlay();
          _show();
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyF) {
        if (!repeat) unawaited(_toggleFullscreen());
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyM) {
        if (!repeat && playable) _toggleMute();
        return KeyEventResult.handled;
      }
      // Up/Down are volume while no control is focused; with a control
      // focused they move between controls, as on TV.
      if (playable &&
          node.hasPrimaryFocus &&
          (key == LogicalKeyboardKey.arrowUp ||
              key == LogicalKeyboardKey.arrowDown)) {
        _nudgeVolume(key == LogicalKeyboardKey.arrowUp ? .05 : -.05);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.mediaPlayPause) {
      if (!repeat) _togglePlay();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause) {
      final play = key == LogicalKeyboardKey.mediaPlay;
      if (!repeat && playable && c.value.isPlaying != play) _togglePlay();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaFastForward ||
        key == LogicalKeyboardKey.mediaRewind) {
      if (playable) {
        _doubleTapSeek(key == LogicalKeyboardKey.mediaFastForward);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaTrackNext) {
      if (!repeat &&
          widget.onPlayEpisode != null &&
          _hasNextEpisode &&
          !_switchingEpisode) {
        unawaited(_startNextEpisode());
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.closedCaptionToggle) {
      if (!repeat && playable) unawaited(_pickSubtitles());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.contextMenu ||
        key == LogicalKeyboardKey.info) {
      if (!repeat && playable) unawaited(_settings());
      return KeyEventResult.handled;
    }
    final arrow = _arrowKeys.contains(key);
    if (!arrow && !_selectKeys.contains(key)) return KeyEventResult.ignored;
    // Desktop: Left/Right always seek, even with the controls up (Tab moves
    // between controls). A focused slider handles its arrows before this.
    if (_desktop &&
        playable &&
        !_adjustingSubtitles &&
        (key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.arrowRight)) {
      _doubleTapSeek(key == LogicalKeyboardKey.arrowRight);
      if (_controlsVisible.value) _scheduleHide();
      return KeyEventResult.handled;
    }
    if (!node.hasPrimaryFocus) {
      // A control has focus.
      if (_controlsVisible.value) _scheduleHide();
      return KeyEventResult.ignored;
    }
    if (!playable || _adjustingSubtitles) {
      // The loading and error views, and the subtitle position panel, have
      // no playback to drive: the D-pad starts on their controls.
      _focusViewControl();
      return KeyEventResult.handled;
    }
    if (!_controlsShown.value &&
        (key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.arrowRight)) {
      _doubleTapSeek(key == LogicalKeyboardKey.arrowRight);
      return KeyEventResult.handled;
    }
    // While Skip intro / Skip outro shows over hidden controls, Select
    // presses it (remote, or Enter on Windows).
    final offer = _skipOffer.value;
    if (offer != null &&
        !repeat &&
        !_controlsShown.value &&
        _selectKeys.contains(key)) {
      _skipSegment(offer);
      return KeyEventResult.handled;
    }
    if (!repeat) _showControlsFromRemote();
    return KeyEventResult.handled;
  }

  /// Where the D-pad starts when there is no playback to drive: the subtitle
  /// position slider, the error view's first action, the loading view's
  /// Try another source once it shows, or else Back.
  void _focusViewControl() {
    final target = _adjustingSubtitles
        ? _subtitlePositionFocus
        : _error
        ? _errorActionFocus
        : _slowOpenFocus;
    if (target.context != null && target.canRequestFocus) {
      target.requestFocus();
    } else {
      _playerFocus.traversalDescendants.firstOrNull?.requestFocus();
    }
  }

  /// The pause screen covers the center play button with its own, and
  /// takes it away again on resume; focus moves across instead of being
  /// dropped.
  void _followPauseScreen() {
    final paused = _pauseOverlay.value;
    final from = paused ? _playButtonFocus : _pausePlayFocus;
    if (!from.hasFocus) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _pauseOverlay.value != paused) return;
      final to = paused ? _pausePlayFocus : _playButtonFocus;
      if (to.context != null && to.canRequestFocus) {
        to.requestFocus();
      } else {
        _playerFocus.requestFocus();
      }
    });
  }

  /// Brings the controls up with focus on the play button, or on the pause
  /// screen's own button while it shows. Hidden controls cannot take focus,
  /// so focus moves once they are built visible, after this frame.
  void _showControlsFromRemote() {
    _show();
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_playerFocus.hasPrimaryFocus) return;
      final target = _pauseOverlay.value ? _pausePlayFocus : _playButtonFocus;
      if (target.context != null && target.canRequestFocus) {
        target.requestFocus();
      } else {
        _playerFocus.traversalDescendants.firstOrNull?.requestFocus();
      }
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// While the player is the top screen on TV, focus stays inside it.
  /// Otherwise keys would land on the route itself and never reach
  /// [_onRemoteKey], such as when controls hide while one of them is
  /// focused, or a sheet closes over a control that has since hidden.
  void _keepRemoteFocus() {
    final route = _route;
    if (!mounted || route == null || !route.isCurrent) return;
    if (_playerFocus.hasFocus) return;
    // The route's focus scope encloses the player.
    final scope = Focus.maybeOf(
      context,
      scopeOk: true,
      createDependency: false,
    )?.nearestScope;
    if (scope == null) return;
    final primary = FocusManager.instance.primaryFocus;
    // Focus in another route, such as a sheet still closing, is left alone.
    if (primary != null &&
        primary != scope &&
        !primary.ancestors.contains(scope)) {
      return;
    }
    _playerFocus.requestFocus();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_tv) _route = ModalRoute.of(context);
  }

  void _show() {
    _controlsVisible.value = true;
    _scheduleHide();
  }

  /// Desktop: moving the mouse brings the controls up and keeps them there.
  /// While locked it shows only the unlock button.
  void _onPointerMove() {
    if (_locked.value) {
      _revealUnlock();
      return;
    }
    _show();
  }

  Future<void> _toggleFullscreen() async {
    final enter = !DesktopWindow.fullscreen.value;
    await DesktopWindow.setFullscreen(enter);
    if (enter && DesktopWindow.fullscreen.value) _enteredFullscreen = true;
  }

  void _onFullscreenChanged() {
    if (mounted) setState(() {});
  }

  /// Desktop: the mouse shows the controls, and the cursor hides with them
  /// (while locked, it shows with the unlock button so that can be clicked).
  Widget _withPointer(Widget child) => ListenableBuilder(
    listenable: Listenable.merge([_controlsShown, _unlockVisible]),
    builder: (context, child) => MouseRegion(
      cursor: _controlsShown.value || (_locked.value && _unlockVisible.value)
          ? MouseCursor.defer
          : SystemMouseCursors.none,
      onHover: (_) => _onPointerMove(),
      // The mouse wheel sets the volume, 5% per notch; not while locked.
      child: Listener(
        onPointerSignal: (event) {
          if (_locked.value) return;
          if (event is PointerScrollEvent && event.scrollDelta.dy != 0) {
            _nudgeVolume(event.scrollDelta.dy < 0 ? .05 : -.05);
          }
        },
        child: child,
      ),
    ),
    child: child,
  );

  void _syncControlsShown() =>
      _controlsShown.value = _controlsVisible.value && !_locked.value;

  void _lockControls() {
    unawaited(_endHoldSpeed());
    _hide?.cancel();
    if (_adjustingSubtitles) setState(() => _adjustingSubtitles = false);
    _locked.value = true;
    // Shown once at first, so the viewer sees how to get back.
    _revealUnlock();
  }

  /// Shows the unlock button for a few seconds.
  void _revealUnlock() {
    _unlockVisible.value = true;
    _unlockHide?.cancel();
    _unlockHide = Timer(const Duration(seconds: 3), () {
      if (mounted) _unlockVisible.value = false;
    });
  }

  void _unlockControls() {
    _unlockHide?.cancel();
    _unlockVisible.value = false;
    _locked.value = false;
    _show();
    // Desktop: the lock held keyboard focus; the player's shortcuts take it
    // back.
    if (_desktop && _playerFocus.context != null) _playerFocus.requestFocus();
  }

  void _openSubtitlePosition() {
    // Controls step aside so subtitles sit where they will while watching.
    _hide?.cancel();
    _controlsVisible.value = false;
    setState(() => _adjustingSubtitles = true);
    // A remote starts on the slider: Left/Right move the subtitles.
    if (_tv) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted && _adjustingSubtitles) _focusViewControl();
      });
    }
  }

  void _closeSubtitlePosition() {
    if (_adjustingSubtitles) setState(() => _adjustingSubtitles = false);
  }

  /// Saves a final subtitle position; dragging only updates the live value.
  void _commitSubtitlePosition(double value) {
    if (value == _playback.subtitlePosition) return;
    unawaited(
      widget.playbackSettings.update(
        _playback.copyWith(subtitlePosition: value),
      ),
    );
  }

  void _toggleControls() {
    if (_controlsVisible.value) {
      _hide?.cancel();
      _controlsVisible.value = false;
    } else {
      _show();
    }
  }

  /// Keeps controls up while a sheet is open; playback continues behind it.
  /// Watch party only: reactions and chat in a player sheet.
  Future<void> _openPartySocial() async {
    final party = _party?.party;
    if (party == null) return;
    await _withSheet(() => PartySocialSheet.show(context, party));
  }

  Future<T> _withSheet<T>(Future<T> Function() open) async {
    _sheetsOpen++;
    _hide?.cancel();
    _controlsVisible.value = true;
    try {
      return await open();
    } finally {
      _sheetsOpen--;
      if (mounted) _scheduleHide();
    }
  }

  void _onScrubChanged(bool scrubbing) {
    _scrubbing.value = scrubbing;
    if (scrubbing) {
      _hide?.cancel();
    } else {
      _scheduleHide();
    }
  }

  void _togglePlay() {
    final c = _controller;
    if (c == null || !_ready) return;
    final party = _party;
    if (party != null && !party.allowLocal()) {
      _show();
      return;
    }
    final value = c.value;
    if (value.isCompleted && !value.isPlaying) {
      // Watching again from the start: the intro may be skipped again.
      _skipPlanner.userSeeked(Duration.zero);
      unawaited(c.seekTo(Duration.zero).then((_) => c.play()));
      party?.localPlay(Duration.zero);
    } else if (value.isPlaying) {
      unawaited(c.pause());
      party?.localPause(value.position);
    } else {
      unawaited(c.play());
      party?.localPlay(value.position);
    }
    _show();
  }

  /// Back to 1x from the speed pill. Also updates the session speed, so a
  /// source switch or reconnect does not restore the old speed.
  void _resetSpeed() {
    final c = _controller;
    if (c == null) return;
    setState(() => _speed = 1);
    unawaited(c.setPlaybackSpeed(1).catchError((Object _) {}));
    _show();
  }

  /// [skip]: a seek past an intro or outro, which the skip planner made or
  /// approved; every other seek is the viewer's and is reported to it.
  void _seekTo(Duration target, {bool skip = false}) {
    final c = _controller;
    if (c == null || !_ready) return;
    final party = _party;
    if (party != null && !party.allowLocal()) return;
    final max = c.value.duration;
    final clamped = target < Duration.zero
        ? Duration.zero
        : (max > Duration.zero && target > max ? max : target);
    if (!skip) _skipPlanner.userSeeked(clamped);
    unawaited(c.seekTo(clamped));
    party?.localSeek(clamped);
  }

  /// Asks IntroDB (through [IntroOutroService], cached) about this episode,
  /// once, when skipping is on. Playback never waits for it; an answer that
  /// comes late is used only while its segment is still playing.
  Future<void> _loadSkipSegments() async {
    if (_skipSegmentsRequested ||
        !_playback.usesIntroDb ||
        widget.item.type != 'series') {
      return;
    }
    final imdbId = widget.imdbId;
    if (imdbId == null) return;
    _skipSegmentsRequested = true;
    String id;
    try {
      id = await imdbId.timeout(const Duration(seconds: 15));
    } catch (_) {
      return;
    }
    // Without a certain episode, nothing is ever skipped.
    final key = EpisodeKey.of(id, widget.season, widget.episode);
    if (key == null || !mounted) return;
    final segments = await IntroOutroService.instance.segmentsFor(key);
    if (!mounted) return;
    _skipPlanner.setSegments(segments);
  }

  /// Runs on every player update: an automatic skip, or the Skip button.
  void _updateSkip(VideoPlayerValue value) {
    final plan = _skipPlanner.update(
      position: value.position,
      duration: value.duration,
      playing: value.isPlaying,
      buffering: value.isBuffering,
      ready:
          _ready &&
          !_error &&
          value.isInitialized &&
          !_switchingEpisode &&
          !_scrubbing.value,
    );
    if (plan.seekTo case final target?) _seekTo(target, skip: true);
    // The outro button would sit under the next-episode card.
    final offer =
        plan.offer?.kind == SkipKind.outro && _nextEpisodePromptVisible
        ? null
        : plan.offer;
    if (_skipOffer.value != offer) _skipOffer.value = offer;
  }

  /// The Skip intro / Skip outro button, or Select on the remote while it
  /// shows.
  void _skipSegment(SkipSegment segment) {
    final target = _skipPlanner.skip(segment);
    if (target == null) return;
    _skipOffer.value = null;
    _seekTo(target, skip: true);
  }

  void _seekBy(Duration delta) {
    final c = _controller;
    if (c == null) return;
    _seekTo(c.value.position + delta);
    _show();
  }

  /// Double-tap seek with feedback; quick repeated taps on one side add up.
  void _doubleTapSeek(bool forward) {
    final c = _controller;
    if (c == null || !_ready) return;
    // No "+10 s" flash for a seek the party will not allow.
    final party = _party;
    if (party != null && !party.allowLocal()) return;
    final now = DateTime.now();
    final last = _seekFlash.value;
    final continuing =
        last != null &&
        last.forward == forward &&
        now.difference(_lastSeekFlashAt) < const Duration(milliseconds: 900);
    _lastSeekFlashAt = now;
    _seekFlash.value = SeekFlash(
      forward: forward,
      seconds: continuing ? last.seconds + 10 : 10,
      id: ++_seekFlashId,
    );
    _seekTo(c.value.position + Duration(seconds: forward ? 10 : -10));
  }

  /// Wide video starts in landscape once per session. The rotate control
  /// changes this; it is a layout change and never reopens the stream.
  void _decideOrientation(VideoPlayerController c) {
    // A TV is always landscape and cannot rotate.
    if (_orientationDecided || _tv) return;
    _orientationDecided = true;
    final ratio = c.value.aspectRatio;
    if (ratio > 1.05 && !_landscapeLocked) _toggleLandscape();
  }

  void _toggleLandscape() {
    final lock = !_landscapeLocked;
    setState(() => _landscapeLocked = lock);
    unawaited(
      SystemChrome.setPreferredOrientations(
        lock
            ? const [
                DeviceOrientation.landscapeLeft,
                DeviceOrientation.landscapeRight,
              ]
            : const [],
      ),
    );
  }

  Future<void> _pickAudio() async {
    final controller = _controller;
    if (controller == null) return;
    await _refreshAudioTracks(controller);
    if (!mounted || _audioChoices.length < 2) return;
    final id = await _withSheet(
      () => AudioTrackSheet.show(context, _audioChoices, info: _audioInfo),
    );
    if (id == null || !mounted || !identical(controller, _controller)) return;
    await _selectAudioTrack(controller, id);
  }

  /// Reads the engine's audio tracks again: tracks a stream lists late, and
  /// which one the engine really plays (a switch can land after its call
  /// returns, or not at all).
  Future<void> _refreshAudioTracks(
    VideoPlayerController controller, {
    int? request,
  }) async {
    if (!controller.isAudioTrackSupportAvailable()) return;
    try {
      final tracks = await controller.getAudioTracks().timeout(
        const Duration(seconds: 2),
      );
      if (!mounted || !identical(controller, _controller)) return;
      if (request != null && request != _audioRequest) return;
      setState(() {
        _audioTracks = tracks;
        _audioInfo = _readAudioInfo();
      });
    } catch (_) {
      // Keep the last list; a closed or slow engine changes nothing here.
    }
  }

  /// Switches to audio track [id] in place: playback carries on from where
  /// it is, playing or paused, and subtitles are untouched (forced
  /// subtitles follow the audio language). [byViewer] remembers the
  /// language for the rest of the session.
  Future<void> _selectAudioTrack(
    VideoPlayerController controller,
    String id, {
    bool byViewer = true,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final track = _audioTracks.where((entry) => entry.id == id).firstOrNull;
    if (track == null || track.isSelected) return;
    final previous = _audioTracks
        .where((entry) => entry.isSelected)
        .firstOrNull;
    final previousLanguage = _chosenAudioLanguage;
    if (byViewer) _chosenAudioLanguage = AudioTrackLabel.language(track);
    PlaybackLog.log(
      'Audio',
      'select id=$id from=${previous?.id ?? 'none'} '
          '${byViewer ? 'viewer' : 'preference'} engine=${_engine.id.name}',
    );
    final request = ++_audioRequest;
    // Media3 answers once ExoPlayer reports the new track (it waits up to
    // 5 s itself), libmpv at once; either way the engine is asked after.
    var settled = true;
    try {
      await controller.selectAudioTrack(id).timeout(timeout);
    } on TimeoutException {
      settled = false;
    } catch (_) {
      // The engine refused; the refresh below shows the track it kept.
    }
    await _refreshAudioTracks(controller, request: request);
    if (!settled) {
      Timer(const Duration(seconds: 2), () {
        unawaited(
          _refreshAudioTracks(controller, request: request).then((_) {
            if (mounted && _playback.useForcedSubtitles) {
              unawaited(_applyPreferredSubtitle(automatic: false));
            }
          }),
        );
      });
    }
    if (mounted && _playback.useForcedSubtitles) {
      unawaited(_applyPreferredSubtitle(automatic: false));
    }
    if (previous != null && settled && _engine.id == PlayerEngineId.mediaKit) {
      final source = _source;
      if (source != null) {
        _unconfirmedAudioSwitch = (
          url: source.url,
          previousLanguage: previousLanguage,
        );
      }
      unawaited(
        _confirmMpvAudio(controller, request, previous.id, previousLanguage),
      );
    }
  }

  /// On libmpv, makes sure playback goes on after a switch (see
  /// [AudioSwitchCheck]). An fMP4 HLS rendition libmpv cannot start either
  /// freezes playback, and then the previous track is put back here, or
  /// ends the source as a lost connection within a second, and then the
  /// reopen that follows does it ([_audioSwitchFailedSource]). Media3 is
  /// not checked.
  Future<void> _confirmMpvAudio(
    VideoPlayerController controller,
    int request,
    String previousId,
    String? previousLanguage,
  ) async {
    bool current() =>
        mounted &&
        identical(controller, _controller) &&
        request == _audioRequest;
    final plays = await AudioSwitchCheck(
      sample: () {
        if (!current()) return null;
        final value = controller.value;
        return AudioSwitchSample(
          playing: value.isPlaying && !_scrubbing.value,
          position: value.position,
        );
      },
    ).run();
    if (!current()) return;
    _unconfirmedAudioSwitch = null;
    if (plays) return;
    final source = _source;
    if (source != null) _audioSwitchFailedSource(source.url, previousLanguage);
    try {
      await controller
          .selectAudioTrack(previousId)
          .timeout(const Duration(seconds: 6));
    } catch (_) {
      // The refresh below shows whatever libmpv kept.
    }
    await _refreshAudioTracks(controller);
    if (mounted && _playback.useForcedSubtitles) {
      unawaited(_applyPreferredSubtitle(automatic: false));
    }
  }

  /// An audio switch stopped libmpv playing [url]: the language from before
  /// it comes back, the source offers no audio choice for the rest of the
  /// session, and the viewer is told.
  void _audioSwitchFailedSource(String url, String? previousLanguage) {
    PlaybackLog.log(
      'Player',
      'libmpv could not play the selected audio track; restoring the '
          'previous one',
    );
    _chosenAudioLanguage = previousLanguage;
    _audioLockedSources.add(url);
    if (!mounted) return;
    setState(() {}); // Hides the audio choices.
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(
        content: Text(
          'This stream can’t change its audio on this player, so the '
          'previous track is back.',
        ),
      ),
    );
  }

  Future<void> _resolveEpisodes() async {
    final pending = widget.episodeContext;
    if (pending == null) return;
    EpisodeContext? resolved;
    try {
      resolved = await pending;
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _episodes = resolved;
      _episodesResolved = true;
    });
    // At the finale (or before the next episode airs) there is nothing to
    // offer; withdraw an offer made before this was known.
    if (resolved != null &&
        resolved.next == null &&
        _nextEpisodePromptVisible) {
      _dismissNextEpisode();
    }
    // The episode's own still replaces the series artwork; fetch it now if
    // the session's artwork download has already happened.
    if (_ready && _artworkTimer?.isActive == false) _precachePauseArtwork();
  }

  Future<void> _resolveDetails() async {
    final pending = widget.details;
    if (pending == null) return;
    MediaDetails? resolved;
    try {
      resolved = await pending;
    } catch (_) {}
    if (!mounted || resolved == null) return;
    setState(() => _details = resolved);
  }

  /// What the pause screen shows, from the item, the episode list and the
  /// title details as far as they have resolved.
  PauseCardContent _pauseContent() => PauseCardContent.resolve(
    item: widget.item,
    episode: _episodes?.current,
    season: widget.season,
    episodeNumber: widget.episode,
    details: _details,
    duration: _controller?.value.duration,
  );

  /// Artwork decode width: the screen's longest side, so one decoded image
  /// serves both orientations, capped at 1920 px.
  int get _pauseArtworkWidth => _artworkWidth ??= View.of(
    context,
  ).physicalSize.longestSide.clamp(640, 1920).round();

  /// Downloads and decodes the pause artwork ahead of the first pause. The
  /// image cache keeps it, so pausing again never downloads it again.
  void _precachePauseArtwork() {
    if (!mounted || !_playback.pauseOverlay) return;
    final url = _pauseContent().artwork.firstOrNull;
    if (url == null || !_precachedArtwork.add(url)) return;
    unawaited(
      precacheImage(
        pauseArtworkImage(url, _pauseArtworkWidth),
        context,
        // The overlay falls back to other artwork or the video frame.
        onError: (_, _) {},
      ),
    );
  }

  void _resumeFromPauseScreen() {
    final c = _controller;
    if (c == null || !_ready || c.value.isPlaying) return;
    _togglePlay();
  }

  /// False only when the episode list says there is no playable next one.
  bool get _hasNextEpisode =>
      !(_episodesResolved && _episodes != null && _episodes!.next == null);

  /// Shows the next-episode card; with auto-play on, an 8 second countdown
  /// the viewer can cancel starts the existing next-episode flow.
  void _offerNextEpisode() {
    _nextEpisodeTimer?.cancel();
    setState(() {
      _nextEpisodePromptVisible = true;
      _nextEpisodeCountdown = _playback.autoPlayNextEpisode ? 8 : null;
    });
    if (!_playback.autoPlayNextEpisode) return;
    _nextEpisodeTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) return timer.cancel();
      final remaining = (_nextEpisodeCountdown ?? 1) - 1;
      if (remaining <= 0) {
        timer.cancel();
        unawaited(_startNextEpisode());
      } else {
        setState(() => _nextEpisodeCountdown = remaining);
      }
    });
  }

  void _dismissNextEpisode() {
    _nextEpisodeTimer?.cancel();
    setState(() {
      _nextEpisodePromptVisible = false;
      _nextEpisodeCountdown = null;
    });
  }

  /// How much of the title was reached (0–1), as [_saveProgress] measures
  /// it; null when the length is unknown (live streams, nothing played).
  double? _watchedShare() {
    final c = _controller;
    final position = c != null && c.value.isInitialized && _ready
        ? c.value.position
        : _lastPosition;
    final duration =
        c != null && c.value.isInitialized && c.value.duration > Duration.zero
        ? c.value.duration
        : _lastDuration;
    if (position == null || duration <= Duration.zero) return null;
    return position.inMilliseconds / duration.inMilliseconds;
  }

  /// Saves where the viewer is. A [checkpoint] only notes it in case the app
  /// is killed before the next save.
  Future<void> _saveProgress({bool checkpoint = false}) {
    final c = _controller;
    // While a failed source is being replaced there is no controller; keep
    // the last position the viewer reached.
    final position = c != null && c.value.isInitialized && _ready
        ? c.value.position
        : _lastPosition;
    if (position == null) return Future.value();
    final duration =
        c != null && c.value.isInitialized && c.value.duration > Duration.zero
        ? c.value.duration
        : _lastDuration;
    final season = widget.season, episode = widget.episode;
    // A watched episode names the one after it (when the list has resolved
    // and it has aired), so Continue watching moves on to it.
    final watched = EpisodeProgress(
      positionMs: position.inMilliseconds,
      durationMs: duration.inMilliseconds,
    ).isWatched;
    final next = watched ? _episodes?.next : null;
    if (checkpoint) {
      return widget.storage.checkpointProgress(
        widget.item,
        position.inMilliseconds,
        durationMs: duration.inMilliseconds,
        episode: season == null || episode == null
            ? null
            : (season: season, episode: episode),
        next: next == null
            ? null
            : (season: next.season, episode: next.episode),
      );
    }
    return Future.wait([
      widget.storage.saveProgress(
        widget.item,
        position.inMilliseconds,
        durationMs: duration.inMilliseconds,
      ),
      // Each episode keeps its own position, under its own key.
      if (widget.item.type == 'series' && season != null && episode != null)
        widget.storage.saveEpisodeProgress(
          widget.item,
          season: season,
          episode: episode,
          positionMs: position.inMilliseconds,
          durationMs: duration.inMilliseconds,
          next: next == null
              ? null
              : (season: next.season, episode: next.episode),
        ),
    ]);
  }

  /// Where this playback starts: a series episode resumes from its own
  /// saved position, never from another episode's; a movie from its history
  /// entry. Either starts from the beginning once watched.
  late final Future<Duration> _startPosition = () async {
    // Start over: progress is kept until this playback saves its own.
    if (widget.startFromBeginning) return Duration.zero;
    final season = widget.season, episode = widget.episode;
    if (widget.item.type != 'series' || season == null || episode == null) {
      // The saved entry, wherever the title was opened from: a search
      // result or catalog card carries no position of its own.
      try {
        final saved = (await widget.storage.history())
            .where((e) => e.id == widget.item.id && e.type == widget.item.type)
            .firstOrNull;
        if (saved != null) return CustomVideoPlayer.historyStart(saved);
      } catch (_) {}
      return CustomVideoPlayer.historyStart(widget.item);
    }
    try {
      final progress = await widget.storage.seriesProgress(widget.item);
      return Duration(
        milliseconds: progress.of(season, episode)?.resumeMs ?? 0,
      );
    } catch (_) {
      return Duration.zero;
    }
  }();

  Future<void> _pickStream() async {
    final streams = _sources.where(_isSourceAllowed).toList();
    if (streams.length < 2 || _source == null) return;
    final picked = await _withSheet(
      () => StreamSelectorSheet.show(context, streams, _source!),
    );
    if (picked == null || !mounted) return;
    final current = _source!;
    if (picked.identityKey == current.identityKey &&
        picked.providerName == current.providerName &&
        (_ready || (!_error && !_handlingFailure))) {
      return; // Already playing or opening this source.
    }
    _source = picked;
    _error = false;
    _nextStatus = 'Switching source…';
    await _initialize(picked);
  }

  /// The other engine, when it can open the current source.
  PlayerEngine? get _alternateEngine {
    final source = _source;
    final alternate = PlayerEngineFactory.alternateFor(_engine);
    if (source == null ||
        alternate == null ||
        !PlayerEngineFactory.canOpen(alternate, source.url)) {
      return null;
    }
    return alternate;
  }

  static String _engineName(PlayerEngineId id) => switch (id) {
    PlayerEngineId.media3 => 'the Android player',
    PlayerEngineId.mediaKit => 'the compatibility player',
    PlayerEngineId.flutterPlatform => 'the system player',
  };

  /// Reopens the current source on [engine] where the viewer was, and uses
  /// that engine for the rest of the session. Rendering failures that leave
  /// audio over a black picture raise no error, so this is the viewer's way
  /// out of them.
  Future<void> _switchEngine(PlayerEngine engine) async {
    final source = _source;
    if (source == null) return;
    _enginePreference.choose(engine);
    _nextStatus = 'Switching player…';
    PlaybackLog.log(
      'Player',
      'viewer switched engine ${_engine.id.name} -> ${engine.id.name}',
    );
    await _initialize(source, resetAttempts: false, engine: engine);
  }

  Future<void> _settings() async {
    final controller = _controller;
    if (controller != null) await _refreshAudioTracks(controller);
    if (!mounted) return;
    final alternate = _alternateEngine;
    final result = await _withSheet(
      () => PlayerSettingsSheet.show(
        context,
        PlayerSettings(
          speed: _speed,
          fit: _fit,
          ratio: _ratio,
          subtitle: _subtitle,
          subtitleDelay: _subtitleDelay,
          videoTrack: _selectedVideoTrack,
        ),
        _availableSubtitles,
        _videoTracks,
        _audioChoices,
        alternate == null ? null : _engineName(alternate.id),
        _audioInfo,
      ),
    );
    if (result == null || !mounted) return;
    if (result.switchEngine && alternate != null) {
      await _switchEngine(alternate);
      return;
    }
    // Apply only what changed: re-selecting the same quality can make the
    // engine switch renditions, and reloading subtitles blanks them.
    // A party plays at the room's pace; its speed is not the viewer's.
    final speed = _party == null ? result.speed : _speed;
    if (speed != result.speed) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text('Speed stays at 1x while watching together.'),
        ),
      );
    }
    final speedChanged = speed != _speed;
    final trackChanged = result.videoTrack != _selectedVideoTrack;
    final subtitleChanged = result.subtitle?.key != _subtitle?.key;
    final delayChanged = result.subtitleDelay != _subtitleDelay;
    setState(() {
      _speed = speed;
      _fit = result.fit;
      _ratio = result.ratio;
      _subtitleDelay = result.subtitleDelay;
      _selectedVideoTrack = result.videoTrack;
    });
    if (delayChanged) _syncExternalCue();
    final active = identical(controller, _controller) ? controller : null;
    try {
      if (speedChanged) await active?.setPlaybackSpeed(_speed);
      if (trackChanged && _videoTracks.isNotEmpty) {
        await active?.selectVideoTrack(_selectedVideoTrack);
      }
    } catch (_) {
      // The engine keeps its current speed or quality if it refuses.
    }
    final audioTrackId = result.audioTrackId;
    if (active != null &&
        audioTrackId != null &&
        !_audioTracks.any(
          (track) => track.id == audioTrackId && track.isSelected,
        )) {
      await _selectAudioTrack(active, audioTrackId);
    }
    final mpvId = _mpvPlayerId;
    if (delayChanged && mpvId != null) {
      unawaited(
        MediaKitVideoPlayer.shared?.setSubtitleDelay(mpvId, _subtitleDelay),
      );
    }
    if (subtitleChanged) {
      _userChoseSubtitle = true;
      final chosen = result.subtitle;
      _rememberSubtitleChoice(chosen);
      chosen == null ? _clearSubtitle() : await _selectSubtitle(chosen);
    }
    if (result.adjustSubtitlePosition && mounted) _openSubtitlePosition();
  }

  /// Downloadable subtitles: from the provider and from subtitle addons, with
  /// the viewer's filters applied ("show only preferred languages" also
  /// applies to addon results).
  List<SubtitleTrack> get _availableSubtitles =>
      _filterSubtitles([..._providerSubtitles, ..._addonSubtitleResults]);

  List<SubtitleTrack> get _providerSubtitles {
    final unique = <String, SubtitleTrack>{};
    for (final track in [...widget.subtitles, ...?_source?.subtitles]) {
      if (track.url.isNotEmpty) {
        unique.putIfAbsent(
          track.url,
          () => track.hearingImpaired || !_isSdh(track)
              ? track
              : SubtitleTrack(
                  url: track.url,
                  lang: track.lang,
                  id: track.id,
                  format: track.format,
                  headers: track.headers,
                  detail: track.detail,
                  hearingImpaired: true,
                ),
        );
      }
    }
    return unique.values.toList();
  }

  List<String> get _preferredSubtitleLanguages => [
    _playback.preferredSubtitleLanguage,
    _playback.secondarySubtitleLanguage,
    if (_playback.useForcedSubtitles) _selectedAudioLanguage,
  ].where((language) => language.isNotEmpty).toList();

  List<SubtitleTrack> _filterSubtitles(List<SubtitleTrack> tracks) {
    var filtered = tracks;
    if (_playback.stripSdhSubtitles) {
      filtered = filtered
          .where((track) => !track.hearingImpaired && !_isSdh(track))
          .toList();
    }
    if (_playback.showOnlyPreferredLanguages) {
      final preferred = _preferredSubtitleLanguages;
      filtered = preferred.isEmpty
          ? []
          : filtered
                .where(
                  (track) => preferred.any(
                    (language) => _languageMatches(track.lang, language),
                  ),
                )
                .toList();
    }
    return filtered;
  }

  /// Publishes the current subtitle choices to the menu.
  void _refreshSubtitleMenu() {
    final subtitle = _subtitle;
    _subtitleMenu.value = _subtitleMenu.value.copyWith(
      embedded: _embeddedSubtitles,
      provider: _filterSubtitles(_providerSubtitles),
      addonSubtitles: _filterSubtitles(_addonSubtitleResults),
      selectedKey: subtitle?.key,
      clearSelection: subtitle == null,
      preferredLanguages: _preferredSubtitleLanguages,
      inVideo: InVideoSubtitles.of(
        _engine.id,
        canSwitch: _alternateEngine != null,
        searched: _lookedInVideo,
      ),
    );
  }

  void _onPlaybackSettingsChanged() {
    final previous = _playback;
    _playback = widget.playbackSettings.value;
    if (!mounted) return;
    _skipPlanner
      ..introMode = _playback.introSkip
      ..outroMode = _playback.outroSkip;
    unawaited(_loadSkipSegments());
    _subtitlePosition.value = _playback.subtitlePosition;
    // Moving subtitles only redraws their layer, and a saved volume is
    // already playing: neither rebuilds the player.
    if (jsonEncode(
          previous.copyWith(
            subtitlePosition: _playback.subtitlePosition,
            desktopVolume: _playback.desktopVolume,
          ),
        ) ==
        jsonEncode(_playback)) {
      return;
    }
    if (!setEquals(previous.allowedProviderIds, _playback.allowedProviderIds) ||
        previous.p2pStreaming != _playback.p2pStreaming) {
      final candidates = <String, StreamSource>{};
      for (final source in [
        ..._sources,
        ...?widget.discovery?.sources,
        widget.source,
        ?_source,
      ]) {
        candidates.putIfAbsent(
          _playbackCoordinator.sourceKey(source),
          () => source,
        );
      }
      _sources = candidates.values.where(_isSourceAllowed).toList();
      _playbackCoordinator.replaceCandidates(_sources);
    }
    if (previous.holdToSpeed && !_playback.holdToSpeed) {
      unawaited(_endHoldSpeed());
    }
    if (!previous.autoPlayNextEpisode &&
        _playback.autoPlayNextEpisode &&
        _nextEpisodePromptVisible &&
        _nextEpisodeCountdown == null) {
      unawaited(_startNextEpisode());
    }
    if (previous.pauseOverlay && !_playback.pauseOverlay) {
      _pauseOverlayTimer?.cancel();
      _pauseOverlayTimer = null;
      _pauseOverlay.value = false;
    }
    setState(() {
      if (_subtitle != null &&
          _subtitle!.source != SubtitleSource.embedded &&
          !_availableSubtitles.any((track) => track.key == _subtitle!.key)) {
        _subtitle = null;
        _cues = [];
      }
    });
    _syncExternalCue();
    _refreshSubtitleMenu();
    if (previous.preferredAudioLanguage != _playback.preferredAudioLanguage ||
        previous.secondaryAudioLanguage != _playback.secondaryAudioLanguage) {
      // New preferences replace the language picked in the player.
      _chosenAudioLanguage = null;
      final controller = _controller;
      if (controller != null) unawaited(_applyPreferredAudio(controller));
    }
    if (previous.preferredSubtitleLanguage !=
            _playback.preferredSubtitleLanguage ||
        previous.secondarySubtitleLanguage !=
            _playback.secondarySubtitleLanguage ||
        previous.stripSdhSubtitles != _playback.stripSdhSubtitles ||
        previous.useForcedSubtitles != _playback.useForcedSubtitles) {
      unawaited(_applyPreferredSubtitle(automatic: false));
    }
  }

  bool _isSourceAllowed(StreamSource source) => isPlaybackSourceAllowed(
    source,
    allowedProviderIds: _playback.allowedProviderIds,
    allowTorrents: _playback.p2pStreaming && TorrentSupport.available,
  );

  /// Plays the audio the session wants: the language the viewer picked,
  /// else the preferred languages. [beforePlay] is the opening of a player,
  /// before anything plays.
  Future<void> _applyPreferredAudio(
    VideoPlayerController controller, {
    bool beforePlay = false,
  }) async {
    if (_audioChoices.isNotEmpty && controller.isAudioTrackSupportAvailable()) {
      final languages = [
        ?_chosenAudioLanguage,
        _playback.preferredAudioLanguage == 'device'
            ? WidgetsBinding.instance.platformDispatcher.locale.languageCode
            : _playback.preferredAudioLanguage,
        _playback.secondaryAudioLanguage,
      ].where((language) => language.isNotEmpty);
      // The first preferred language any track speaks decides. When the
      // playing track already speaks it, it stays: switching to another
      // track in that language gains nothing, and on HLS it can move the
      // audio to another variant (a second download).
      VideoAudioTrack? track;
      for (final language in languages) {
        final matches = _audioChoices
            .where((entry) => entry.language?.isNotEmpty == true)
            .where((entry) => _languageMatches(entry.language!, language))
            .toList();
        if (matches.isEmpty) continue;
        if (!matches.any((entry) => entry.isSelected)) track = matches.first;
        break;
      }
      if (track != null) {
        await _selectAudioTrack(
          controller,
          track.id,
          byViewer: false,
          // Opening a player must not wait long on a slow engine.
          timeout: Duration(seconds: beforePlay ? 2 : 6),
        );
      }
    }
    if (_playback.useForcedSubtitles) {
      // Subtitle download must not hold back the start of playback.
      unawaited(_applyPreferredSubtitle(automatic: false));
    }
  }

  Future<void> _applyPreferredVideoTrack(
    VideoPlayerController controller,
    int generation,
  ) async {
    final height = selectPreferredVideoHeight(
      _videoTracks.map(
        (track) => track.height ?? _heightFromLabel(track.label),
      ),
      _playback.preferredVideoHeight,
    );
    if (height == null ||
        generation != _initializationGeneration ||
        !controller.isVideoTrackSupportAvailable()) {
      return;
    }
    final track = _videoTracks
        .where(
          (candidate) =>
              (candidate.height ?? _heightFromLabel(candidate.label)) == height,
        )
        .firstOrNull;
    if (track == null) return;
    try {
      await controller.selectVideoTrack(track);
      if (!mounted || generation != _initializationGeneration) return;
      _selectedVideoTrack = track;
      setState(() {});
    } catch (_) {
      // Quality selection is optional; leave the backend's automatic choice.
    }
  }

  int? _heightFromLabel(String? label) {
    if (label == null) return null;
    final match = RegExp(
      r'(?<!\d)(\d{3,4})\s*p?',
      caseSensitive: false,
    ).firstMatch(label);
    return int.tryParse(match?.group(1) ?? '');
  }

  String get _titleKey => '${widget.item.type}:${widget.item.id}';

  /// The best available subtitle for a remembered choice: same language,
  /// then the same source, addon and SDH variant where possible.
  SubtitleTrack? _rememberedMatch(RememberedSubtitle remembered) {
    SubtitleTrack? best;
    var bestScore = -1;
    for (final track in _autoSelectCandidates) {
      if (!_languageMatches(track.lang, remembered.language)) continue;
      final score =
          (track.source == remembered.source ? 4 : 0) +
          (track.addonName == remembered.addonName ? 2 : 0) +
          (track.hearingImpaired == remembered.hearingImpaired ? 1 : 0);
      if (score > bestScore) {
        best = track;
        bestScore = score;
      }
    }
    return best;
  }

  /// Remembers an explicit choice ([track] null for Off) for this title.
  void _rememberSubtitleChoice(SubtitleTrack? track) {
    unawaited(
      widget.storage.rememberSubtitle(
        _titleKey,
        track == null
            ? const RememberedSubtitle.off()
            : RememberedSubtitle.of(track),
      ),
    );
  }

  /// Subtitles automatic selection may pick, in order: tracks in
  /// the video first, then provider subtitles, then OpenSubtitles.
  List<SubtitleTrack> get _autoSelectCandidates => [
    ..._filterSubtitles(_embeddedSubtitles),
    ..._availableSubtitles,
  ];

  /// Selects a subtitle in the preferred language, if one is set. Does
  /// nothing without a preferred language, so subtitles are never forced on.
  ///
  /// [automatic] calls (startup, new tracks or addon results) first restore
  /// the viewer's remembered choice for this title (kept per show):
  /// Off stays off, and a remembered language wins over the general
  /// preference. Calls after a settings change apply the settings directly.
  Future<void> _applyPreferredSubtitle({bool automatic = true}) async {
    if (automatic) {
      final remembered = await _remembered;
      if (!mounted || _subtitle != null || _userChoseSubtitle) return;
      if (remembered != null) {
        if (remembered.off) return;
        final match = _rememberedMatch(remembered);
        if (match != null) {
          await _selectSubtitle(match);
          return;
        }
        // The remembered language may still come from a subtitle addon.
        if (!_addonSearchFinished) return;
      }
    }
    if (_playback.useForcedSubtitles) {
      final audioLanguage = _selectedAudioLanguage;
      final forced = _autoSelectCandidates
          .where(_isForced)
          .where(
            (track) =>
                audioLanguage.isNotEmpty &&
                _languageMatches(track.lang, audioLanguage),
          )
          .firstOrNull;
      if (forced == null) {
        if (_subtitle != null && !_userChoseSubtitle) _clearSubtitle();
        return;
      }
      await _selectSubtitle(forced);
      return;
    }
    for (final language in [
      _playback.preferredSubtitleLanguage,
      _playback.secondarySubtitleLanguage,
    ].where((value) => value.isNotEmpty)) {
      final match = _autoSelectCandidates
          .where((track) => _languageMatches(track.lang, language))
          .firstOrNull;
      if (match != null) {
        await _selectSubtitle(match);
        return;
      }
    }
  }

  String get _selectedAudioLanguage {
    final selected = _audioTracks
        .where((track) => track.isSelected)
        .map((track) => track.language ?? '')
        .firstOrNull;
    if (selected?.isNotEmpty == true) return selected!;
    return _playback.preferredAudioLanguage == 'device'
        ? WidgetsBinding.instance.platformDispatcher.locale.languageCode
        : _playback.preferredAudioLanguage;
  }

  /// Turns [track] on. Embedded tracks switch libmpv's selection; others are
  /// downloaded and drawn by the player. Playback is never interrupted.
  Future<void> _selectSubtitle(SubtitleTrack track) async {
    if (_subtitle?.key == track.key || !mounted) return;
    setState(() {
      _subtitle = track;
      _cues = [];
    });
    _syncExternalCue();
    _refreshSubtitleMenu();
    PlaybackLog.log(
      'Subtitle',
      'select source=${track.source.name} '
          'language=${SubtitleLanguage.normalize(track.lang)}',
    );
    final controller = _controller;
    final mpv = _engine.id == PlayerEngineId.mediaKit && controller != null
        ? MediaKitVideoPlayer.shared
        : null;
    if (track.source == SubtitleSource.embedded) {
      _embeddedLines.value = const [];
      final id = _mpvPlayerId;
      if (id != null) await mpv?.selectEmbeddedSubtitle(id, track.id);
      return;
    }
    // An external subtitle replaces any embedded one libmpv is showing.
    final id = _mpvPlayerId;
    if (id != null) await mpv?.selectEmbeddedSubtitle(id, null);
    await _loadSubtitle(track);
  }

  /// The libmpv player for the current controller, when libmpv is the engine.
  int? get _mpvPlayerId =>
      _engine.id == PlayerEngineId.mediaKit && _controller != null
      ? MediaKitVideoPlayer.shared?.activePlayerId
      : null;

  void _clearSubtitle() {
    if (!mounted) return;
    setState(() {
      _subtitle = null;
      _cues = [];
    });
    _syncExternalCue();
    _embeddedLines.value = const [];
    final controller = _controller;
    if (_engine.id == PlayerEngineId.mediaKit && controller != null) {
      unawaited(
        MediaKitVideoPlayer.shared?.selectEmbeddedSubtitle(
          _mpvPlayerId ?? -1,
          null,
        ),
      );
    }
    _refreshSubtitleMenu();
  }

  bool _languageMatches(String trackLanguage, String preferred) =>
      SubtitleLanguage.matches(trackLanguage, preferred);

  bool _isForced(SubtitleTrack track) => RegExp(
    r'forced|foreign|signs.?only',
    caseSensitive: false,
  ).hasMatch('${track.id} ${track.format} ${track.url} ${track.detail}');

  bool _isSdh(SubtitleTrack track) =>
      track.hearingImpaired ||
      RegExp(
        r'\b(sdh|cc|hi)\b|hearing.?impaired|closed.?caption',
        caseSensitive: false,
      ).hasMatch(
        '${track.id} ${track.lang} ${track.format} ${track.url} ${track.detail}',
      );

  Future<void> _pickSubtitles() async {
    _refreshSubtitleMenu();
    final selected = await _withSheet(
      () => SubtitlePickerSheet.show(
        context,
        menu: _subtitleMenu,
        onRetry: () => unawaited(_searchSubtitleAddons(force: true)),
      ),
    );
    if (selected == null || !mounted) return;
    if (identical(selected, SubtitlePickerSheet.lookInVideo)) {
      await _lookInVideo();
      return;
    }
    _userChoseSubtitle = true;
    final turnedOff =
        selected.url.isEmpty && selected.source != SubtitleSource.embedded;
    _rememberSubtitleChoice(turnedOff ? null : selected);
    if (turnedOff) {
      _clearSubtitle();
    } else {
      await _selectSubtitle(selected);
    }
    _show();
  }

  /// Whether the viewer switched player to find subtitles in this video.
  bool _lookedInVideo = false;

  /// Moves playback to libmpv, the engine that can read subtitles inside the
  /// video, and opens the menu again for the viewer to pick from them.
  Future<void> _lookInVideo() async {
    final alternate = _alternateEngine;
    if (alternate == null) return;
    _lookedInVideo = true;
    await _switchEngine(alternate);
    // The sheet follows the tracks as libmpv lists them. Nothing opens over
    // an error, or when libmpv could not play the video after all.
    if (!mounted || !_ready || _engine.id != PlayerEngineId.mediaKit) return;
    await _pickSubtitles();
  }

  /// Looks up OpenSubtitles results for the playing title in the background,
  /// starting with the player. Never blocks or fails playback.
  Future<void> _searchSubtitleAddons({bool force = false}) async {
    if (_addonSearchStarted && !force) return;
    _addonSearchStarted = true;
    final generation = ++_subtitleSearchGeneration;
    try {
      await _runSubtitleSearch(generation);
    } catch (error) {
      // Subtitle discovery must never affect playback.
      PlaybackLog.log('Subtitle', 'search failed: ${error.runtimeType}');
      if (mounted && generation == _subtitleSearchGeneration) {
        _subtitleMenu.value = _subtitleMenu.value.copyWith(
          status: ExternalSubtitleStatus.failed,
          message: 'Unable to load subtitles.',
        );
      }
    } finally {
      if (mounted && generation == _subtitleSearchGeneration) {
        _addonSearchFinished = true;
        // A remembered language that never arrived falls back to the
        // general preferred-language setting.
        if (_subtitle == null && !_userChoseSubtitle) {
          unawaited(_applyPreferredSubtitle());
        }
      }
    }
  }

  Future<void> _runSubtitleSearch(int generation) async {
    bool stale() => !mounted || generation != _subtitleSearchGeneration;

    _subtitleMenu.value = _subtitleMenu.value.copyWith(
      status: ExternalSubtitleStatus.loading,
      clearMessage: true,
    );
    var imdbId = [
      widget.item.externalId,
      widget.item.id,
    ].firstWhere((id) => id.startsWith('tt'), orElse: () => '');
    if (imdbId.isEmpty && widget.imdbId != null) {
      try {
        imdbId = await widget.imdbId!.timeout(const Duration(seconds: 15));
      } catch (_) {
        imdbId = '';
      }
    }
    if (stale()) return;
    final request = SubtitleRequest.create(
      type: widget.item.type,
      imdbId: imdbId,
      season: widget.season,
      episode: widget.episode,
    );
    if (request == null) {
      PlaybackLog.log('Subtitle', 'search skipped: no IMDb id or episode');
      _subtitleMenu.value = _subtitleMenu.value.copyWith(
        status: ExternalSubtitleStatus.idle,
        message: 'Not available for this title',
      );
      return;
    }
    final byAddon = <String, List<SubtitleTrack>>{};
    final errors = <SubtitleSearchException>[];
    final searched = await _subtitleAddons.search(
      request,
      onAddon: (addon, results, error) {
        if (stale()) return; // A newer search, or the player was closed.
        if (error != null) {
          errors.add(error);
          return;
        }
        // Progressive: each addon's results appear as they come.
        byAddon[addon.manifestUrl] = results;
        _addonSubtitleResults = [
          for (final tracks in byAddon.values) ...tracks,
        ];
        _refreshSubtitleMenu();
        if (_subtitle == null && !_userChoseSubtitle) {
          unawaited(_applyPreferredSubtitle());
        }
      },
    );
    if (stale()) return;
    if (searched.isEmpty) {
      _subtitleMenu.value = _subtitleMenu.value.copyWith(
        status: ExternalSubtitleStatus.idle,
        message: 'No subtitle addon supports this title',
      );
    } else if (errors.length == searched.length) {
      _subtitleMenu.value = _subtitleMenu.value.copyWith(
        status: ExternalSubtitleStatus.failed,
        message: errors.first.message,
      );
    } else {
      _subtitleMenu.value = _subtitleMenu.value.copyWith(
        status: ExternalSubtitleStatus.ready,
        clearMessage: true,
      );
    }
  }

  /// Follows libmpv's embedded subtitle tracks for [controller] (libmpv only;
  /// Media3 does not expose text tracks through package:video_player).
  void _bindEmbeddedSubtitles(VideoPlayerController controller) {
    _unbindEmbeddedSubtitles();
    final mpv = MediaKitVideoPlayer.shared;
    if (_engine.id != PlayerEngineId.mediaKit || mpv == null) return;
    final id = _mpvPlayerId;
    if (id == null) return;
    void refresh() {
      if (!mounted || !identical(controller, _controller)) return;
      _embeddedSubtitles = [
        for (final track in mpv.embeddedSubtitles(id))
          SubtitleTrack(
            url: '',
            id: track.id,
            lang: SubtitleLanguage.normalize(
              track.language.isNotEmpty ? track.language : track.title,
            ),
            source: SubtitleSource.embedded,
            detail: track.title,
            hearingImpaired: RegExp(
              r'\b(sdh|cc|hi)\b|hearing',
              caseSensitive: false,
            ).hasMatch(track.title),
          ),
      ];
      // A track libmpv selected by itself (a default or forced track) is
      // shown as selected, unless the viewer chose something else.
      final active = mpv.selectedEmbeddedSubtitle(id);
      if (active != null && _subtitle == null && !_userChoseSubtitle) {
        final track = _embeddedSubtitles
            .where((track) => track.id == active)
            .firstOrNull;
        if (track != null) setState(() => _subtitle = track);
      }
      _refreshSubtitleMenu();
      if (_subtitle == null &&
          !_userChoseSubtitle &&
          _embeddedSubtitles.isNotEmpty) {
        unawaited(_applyPreferredSubtitle());
      }
    }

    _embeddedSubscriptions
      ..add(mpv.subtitleTracksChanged(id).listen((_) => refresh()))
      ..add(
        mpv.subtitleLines(id).listen((lines) {
          if (_subtitle?.source == SubtitleSource.embedded) {
            _embeddedLines.value = lines;
          }
        }),
      );
    refresh();
    if (_subtitleDelay != 0) {
      unawaited(mpv.setSubtitleDelay(id, _subtitleDelay));
    }
  }

  void _unbindEmbeddedSubtitles() {
    for (final subscription in _embeddedSubscriptions) {
      unawaited(subscription.cancel());
    }
    _embeddedSubscriptions.clear();
    _embeddedSubtitles = const [];
    _embeddedLines.value = const [];
  }

  Future<void> _loadSubtitle(SubtitleTrack track) async {
    try {
      final cues = await _subtitleLoader.load(track);
      // Ignore a download that finished after another subtitle was chosen.
      if (mounted && _subtitle?.key == track.key) {
        setState(() => _cues = cues);
        _syncExternalCue();
      }
    } on SubtitleLoadException catch (error) {
      if (mounted && _subtitle?.key == track.key) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
  }

  /// The last audible level, which unmuting returns to.
  double _volumeBeforeMute = 1;

  /// A drag's pending engine update, and the pending save of the level.
  Timer? _volumeApply, _volumeSave;

  /// Sets the player volume. While a slider drags ([commit] false) the
  /// engine hears at most every 40 ms; a release, key, wheel notch or swipe
  /// applies at once, so the final value always lands. Windows saves the
  /// level for the next video once it settles.
  void _setVolume(double value, {bool commit = true}) {
    if (_controller == null || !_ready) return;
    final next = value.clamp(0.0, 1.0).toDouble();
    if (next > 0) _volumeBeforeMute = next;
    _volume = next;
    if (commit) {
      _volumeApply?.cancel();
      _volumeApply = null;
      _applyVolume();
    } else {
      _volumeApply ??= Timer(const Duration(milliseconds: 40), () {
        _volumeApply = null;
        _applyVolume();
      });
    }
    if (_desktop) {
      _volumeSave?.cancel();
      _volumeSave = Timer(const Duration(milliseconds: 600), _saveVolume);
    }
  }

  void _applyVolume() {
    final c = _controller;
    if (c == null || !mounted) return;
    unawaited(
      c.setVolume(_volume).catchError((Object _) {
        // The engine keeps its previous level; playback continues.
      }),
    );
  }

  /// Saves the level to come back to: never silence, so a video closed
  /// while muted opens the next one at the volume before the mute.
  void _saveVolume() {
    _volumeSave?.cancel();
    _volumeSave = null;
    final level = _volume > 0 ? _volume : _volumeBeforeMute;
    if (level <= 0 || level == _playback.desktopVolume) return;
    unawaited(
      widget.playbackSettings.update(_playback.copyWith(desktopVolume: level)),
    );
  }

  /// Desktop volume steps (wheel, Up/Down), shown with the same hint as
  /// the phone's swipe gesture.
  void _nudgeVolume(double delta) {
    if (_controller == null || !_ready) return;
    _setVolume(_volume + delta);
    _hintFor('Volume ${(_volume * 100).round()}%');
  }

  /// Mutes, or returns to the level before the mute (M, or the speaker).
  void _toggleMute() {
    if (_controller == null || !_ready) return;
    _setVolume(_volume > 0 ? 0 : _volumeBeforeMute);
    _hintFor(_volume == 0 ? 'Muted' : 'Volume ${(_volume * 100).round()}%');
  }

  void _hintFor(String text) {
    setState(() => _gestureHint = text);
    _hint?.cancel();
    _hint = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _gestureHint = null);
    });
  }

  @override
  void dispose() {
    if (_desktop) {
      DesktopWindow.fullscreen.removeListener(_onFullscreenChanged);
      if (_enteredFullscreen && DesktopWindow.fullscreen.value) {
        unawaited(DesktopWindow.setFullscreen(false));
      }
    }
    final inParty = _party != null;
    _party?.dispose();
    _party = null;
    _activity?.stopped();
    _activity = null;
    // Detach first: nothing below may be notified after it is disposed.
    _controller?.removeListener(_tick);
    _stallWatchdog?.dispose();
    _firstFrameDeadline?.cancel();
    PlayerPip.detach(this);
    _discoverySubscription?.cancel();
    _rediscoverySubscription?.cancel();
    // Stop starting further providers for a lookup this screen started.
    _rediscovery?.cancel();
    widget.playbackSettings.removeListener(_onPlaybackSettingsChanged);
    FocusManager.instance.removeListener(_keepRemoteFocus);
    _pauseOverlay.removeListener(_followPauseScreen);
    _initializationGeneration++;
    final openCancellation = _openCancellation;
    if (openCancellation != null && !openCancellation.isCompleted) {
      openCancellation.complete();
    }
    _lifecycle?.dispose();
    // After a hand-over this episode is already saved; saving it again here
    // would mark it as watched last, after the next episode started.
    if (!_progressHandedOff) _saveProgress();
    // A volume change still settling is saved now, after this screen
    // stopped listening to the settings it writes.
    _volumeApply?.cancel();
    if (_volumeSave != null) _saveVolume();
    _advisory.dispose();
    CrashReporter.instance
      ..setContext(CrashContext.playbackState, null)
      ..setContext(CrashContext.playbackEngine, null);
    _metrics.report(
      contentType: widget.item.type,
      itemId: widget.item.id,
      watched: _watchedShare(),
      watchParty: inParty,
    );
    _hide?.cancel();
    _save?.cancel();
    _hint?.cancel();
    _slowOpenTimer?.cancel();
    _pauseOverlayTimer?.cancel();
    _artworkTimer?.cancel();
    _nextEpisodeTimer?.cancel();
    _unlockHide?.cancel();
    _controlsVisible.dispose();
    _locked.dispose();
    _unlockVisible.dispose();
    _controlsShown.dispose();
    _subtitlePosition.dispose();
    _volumeLevel.dispose();
    _scrubbing.dispose();
    _pauseOverlay.dispose();
    _skipPlanner.dispose();
    _skipOffer.dispose();
    _seekFlash.dispose();
    _playerFocus.dispose();
    _playButtonFocus.dispose();
    _pausePlayFocus.dispose();
    _errorActionFocus.dispose();
    _slowOpenFocus.dispose();
    _subtitlePositionFocus.dispose();
    // Invalidate an in-flight subtitle search; its result is then ignored.
    _subtitleSearchGeneration++;
    _unbindEmbeddedSubtitles();
    _subtitleMenu.dispose();
    _embeddedLines.dispose();
    _externalCue.dispose();
    _controller?.dispose();
    _torrentSession?.stop();
    // When another episode's player replaced this one, it is already
    // showing: restoring the app's system UI and rotation would undo its.
    if (--_livePlayers == 0) {
      _setKeepScreenOn(false);
      if (defaultTargetPlatform == TargetPlatform.android) {
        const MethodChannel(
          'onfeed/player',
        ).invokeMethod<void>('resetBrightness').catchError((_) {});
      }
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      // Leave the rest of the app free to rotate again.
      SystemChrome.setPreferredOrientations(const []);
    }
    super.dispose();
  }

  /// Hands the downloaded subtitle and the player's clock to [_externalCue].
  /// Embedded tracks are timed by libmpv itself, so they never use it.
  void _syncExternalCue() {
    final subtitle = _subtitle;
    final external =
        subtitle != null && subtitle.source != SubtitleSource.embedded;
    _externalCue.setCues(
      external ? _cues : const <SubtitleCue>[],
      delay: _subtitleDelay,
    );
    final value = _controller?.value;
    if (value == null || !value.isInitialized) return;
    _externalCue.sync(
      position: value.position,
      playing: value.isPlaying && !value.isBuffering,
      speed: value.playbackSpeed,
    );
  }

  void _tick() {
    final c = _controller;
    if (c == null) return;
    _syncExternalCue();
    _setKeepScreenOn(c.value.isPlaying);
    _reportPip(c);
    // The pause screen follows a viewer pause, after a short hold so the
    // paused frame registers first and quick pause/play taps do not flash
    // it. Seeking while paused keeps it; playing or reaching the end (where
    // the next-episode offer takes over) clears it.
    if (!_canShowPauseScreen(c.value)) {
      _pauseOverlayTimer?.cancel();
      _pauseOverlayTimer = null;
      _pauseOverlay.value = false;
    } else if (!_pauseOverlay.value && _pauseOverlayTimer == null) {
      _pauseOverlayTimer = Timer(const Duration(milliseconds: 450), () {
        _pauseOverlayTimer = null;
        final value = _controller?.value;
        if (mounted && value != null && _canShowPauseScreen(value)) {
          _pauseOverlay.value = true;
          _advisory.dismiss();
        }
      });
    }
    if (c.value.hasError) {
      unawaited(
        _handleFailure(
          _source ?? widget.source,
          c.value.errorDescription ?? 'The video source failed.',
          _initializationGeneration,
        ),
      );
      return;
    }
    if (_ready && c.value.isCompleted) {
      _party?.playerCompleted(c.value.position);
    }
    _updateSkip(c.value);
    _metrics.buffering(_ready && c.value.isPlaying && c.value.isBuffering);
    _metrics.playing(_ready && c.value.isPlaying && !c.value.isBuffering);
    // Playing (not paused, not being scrubbed) yet buffering in place.
    _stallWatchdog?.update(
      stalled:
          _ready &&
          c.value.isPlaying &&
          c.value.isBuffering &&
          !_scrubbing.value,
      position: c.value.position,
    );
    if (_ready && c.value.isInitialized && c.value.position > Duration.zero) {
      _lastPosition = c.value.position;
      if (c.value.duration > Duration.zero) _lastDuration = c.value.duration;
    }
    final duration = c.value.duration;
    if (widget.item.type == 'series' &&
        widget.onPlayEpisode != null &&
        // In a party only the host moves on; guests follow.
        (_party == null || _party!.isHost) &&
        !_nextEpisodeHandled &&
        _hasNextEpisode &&
        duration > Duration.zero &&
        c.value.position.inMilliseconds * 100 >=
            duration.inMilliseconds * _playback.nextEpisodeThresholdPercent) {
      _nextEpisodeHandled = true;
      if (mounted) _offerNextEpisode();
    }
    // Each save rewrites the whole history list, so save every 15 s while
    // playing, plus immediately when playback pauses (the app may then be
    // backgrounded and killed without disposing this screen).
    final playing = c.value.isPlaying;
    final paused = _wasPlaying && !playing && _ready;
    final resumed = !_wasPlaying && playing && _ready;
    _wasPlaying = playing;
    // Controls stay up while paused or ended, however the pause happened.
    if (paused) {
      _hide?.cancel();
      _controlsVisible.value = true;
    } else if (resumed) {
      _scheduleHide();
    }
    // Between saves a small file keeps the position every 5 s, for an app
    // killed while it plays.
    final progressBucket = c.value.position.inSeconds ~/ 15;
    final checkpointBucket = c.value.position.inSeconds ~/ 5;
    if (paused || progressBucket != _lastProgressSaveBucket) {
      _lastProgressSaveBucket = progressBucket;
      _lastCheckpointBucket = checkpointBucket;
      _save?.cancel();
      _save = Timer(const Duration(milliseconds: 300), _saveProgress);
    } else if (playing &&
        _ready &&
        !_progressHandedOff &&
        checkpointBucket != _lastCheckpointBucket) {
      _lastCheckpointBucket = checkpointBucket;
      unawaited(_saveProgress(checkpoint: true));
    }
    _party?.playerChanged();
  }

  bool _canShowPauseScreen(VideoPlayerValue value) =>
      _playback.pauseOverlay &&
      !_inPip &&
      _ready &&
      !_switchingEpisode &&
      !_error &&
      value.isInitialized &&
      !value.isPlaying &&
      !value.isCompleted &&
      !value.hasError;

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    final current = _source;
    final currentUri = current == null ? null : Uri.tryParse(current.url);
    final sourceDetails = <String>{
      if (current?.name.isNotEmpty == true) current!.name,
      if (current?.providerName.isNotEmpty == true) current!.providerName,
      if (currentUri?.hasAuthority == true) currentUri!.host,
    }.join(' · ');
    final playable = c != null && _ready;
    final alternatives = _sources.where(_isSourceAllowed).length;
    final quality = current == null
        ? ''
        : StreamSelectorSheet.qualityOf(current);
    final sourceLabel = [
      if (quality.isNotEmpty) quality,
      if (current?.providerName.isNotEmpty == true) current!.providerName,
    ].join(' · ');
    // Back while locked shows the unlock button instead of leaving, and
    // closes the subtitle position panel first. On TV, Back while watching
    // brings the controls up, so a single press never ends playback; Back
    // with the controls up leaves. Never blocks back while the lock overlay
    // is not up (loading, errors), so the viewer cannot be trapped.
    final player = _buildPlayer(
      c,
      current: current,
      sourceDetails: sourceDetails,
      alternatives: alternatives,
      sourceLabel: sourceLabel,
    );
    return ListenableBuilder(
      listenable: _backState,
      builder: (context, player) {
        final locked = _locked.value;
        final revealControls = _tvHardware && playable && !_controlsShown.value;
        return PopScope(
          canPop:
              !(locked && playable) && !_adjustingSubtitles && !revealControls,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (locked && playable) {
              _revealUnlock();
            } else if (_adjustingSubtitles) {
              _closeSubtitlePosition();
            } else if (revealControls) {
              _showControlsFromRemote();
            }
          },
          child: player!,
        );
      },
      child: _tv
          ? Focus(
              focusNode: _playerFocus,
              autofocus: true,
              onKeyEvent: _onRemoteKey,
              child: _desktop ? _withPointer(player) : player,
            )
          : player,
    );
  }

  Widget _buildPlayer(
    VideoPlayerController? c, {
    required StreamSource? current,
    required String sourceDetails,
    required int alternatives,
    required String sourceLabel,
  }) {
    final playable = c != null && _ready;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Video surface. Controls are separate layers above it, so
          // showing or updating them never rebuilds or recreates the video.
          if (playable)
            Center(
              child: AspectRatio(
                aspectRatio: _ratio > 0 ? _ratio : c.value.aspectRatio,
                child: FittedBox(
                  fit: _fit,
                  clipBehavior: Clip.hardEdge,
                  child: SizedBox(
                    width: c.value.size.width,
                    height: c.value.size.height,
                    child: VideoPlayer(c),
                  ),
                ),
              ),
            ),
          if (playable &&
              _brightness < 1 &&
              defaultTargetPlatform != TargetPlatform.android)
            Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: 1 - _brightness),
                ),
              ),
            ),
          // 2. Subtitles, raised above the bottom controls while they show
          // and moved by the viewer's position preference. Moving them
          // rebuilds only this layer's position, not the text below.
          if (c != null && (_subtitle != null || _adjustingSubtitles))
            ListenableBuilder(
              listenable: _subtitleLayout,
              builder: (context, text) => AnimatedPositioned(
                duration: playerFade,
                curve: Curves.easeOutCubic,
                left: 24,
                right: 24,
                bottom: PlaybackSettings.subtitleBottom(
                  height: MediaQuery.sizeOf(context).height,
                  padding: MediaQuery.viewPaddingOf(context),
                  controlsVisible: _controlsShown.value && playable,
                  position: _subtitlePosition.value,
                ),
                // The picture-in-picture window is a fraction of the
                // screen; subtitles shrink with it.
                child: _inPip
                    ? MediaQuery(
                        data: MediaQuery.of(
                          context,
                        ).copyWith(textScaler: const TextScaler.linear(.55)),
                        child: text!,
                      )
                    : text!,
              ),
              child: IgnorePointer(
                // Embedded tracks: libmpv's current text. Others: cues
                // from the downloaded file, shifted by the subtitle delay
                // and timed from the player clock (see ExternalCueClock).
                child: _subtitle == null
                    ? _positionedSubtitleBox('')
                    : _subtitle!.source == SubtitleSource.embedded
                    ? ValueListenableBuilder<List<String>>(
                        valueListenable: _embeddedLines,
                        builder: (context, lines, _) => _positionedSubtitleBox(
                          lines
                              .map((line) => line.trim())
                              .where((line) => line.isNotEmpty)
                              .join('\n'),
                        ),
                      )
                    : ValueListenableBuilder<String>(
                        valueListenable: _externalCue,
                        builder: (context, text, _) =>
                            _positionedSubtitleBox(text),
                      ),
              ),
            ),
          // In picture in picture only the video and its subtitles show (and
          // a spinner while a source reopens); Android draws the window's
          // own controls.
          if (_inPip && !playable)
            const Center(child: CircularProgressIndicator(strokeWidth: 3)),
          if (!_inPip) ...[
            // 3. Gestures. Desktop: a click plays or pauses, a double click
            // toggles fullscreen. Elsewhere a single tap always toggles the
            // controls; double taps, swipes and hold-to-speed follow the
            // viewer's settings.
            if (playable && _desktop)
              DesktopPointerLayer(
                onClick: _adjustingSubtitles
                    ? _closeSubtitlePosition
                    : _togglePlay,
                onDoubleClick: () => unawaited(_toggleFullscreen()),
                child: const SizedBox.expand(),
              )
            else if (playable)
              GestureTouchLayer(
                // With the position panel open, a tap on the video closes it.
                onTap: _adjustingSubtitles
                    ? _closeSubtitlePosition
                    : _toggleControls,
                onDoubleTap: _playback.touchGestures ? _doubleTapSeek : null,
                onSwipe: !_playback.touchGestures
                    ? null
                    : (right, amount) {
                        if (right) {
                          // The player's level, under the system volume
                          // the hardware keys set.
                          _setVolume(_volume + amount);
                          _hintFor('Volume ${(_volume * 100).round()}%');
                        } else {
                          _brightness = (_brightness + amount).clamp(.15, 1);
                          if (defaultTargetPlatform == TargetPlatform.android) {
                            const MethodChannel(
                              'onfeed/player',
                            ).invokeMethod<void>('setBrightness', {
                              'value': _brightness,
                            });
                          }
                          _hintFor(
                            'Brightness ${(_brightness * 100).round()}%',
                          );
                        }
                      },
                onLongPressStart: _playback.holdToSpeed
                    ? () => unawaited(_beginHoldSpeed())
                    : null,
                onLongPressEnd: _playback.holdToSpeed
                    ? () => unawaited(_endHoldSpeed())
                    : null,
                child: const SizedBox.expand(),
              ),
            // 4. Pause screen: artwork and details over the paused video,
            // under the controls. Only its play button takes touches; other
            // taps reach the gesture layer as usual.
            if (playable)
              ReelishPausedOverlay(
                visible: _pauseOverlay,
                scrubbing: _scrubbing,
                content: _pauseContent(),
                artworkWidth: _pauseArtworkWidth,
                onPlay: _resumeFromPauseScreen,
                playFocusNode: _pausePlayFocus,
              ),
            // 5. Temporary feedback.
            if (playable) PlayerSeekFeedback(flashes: _seekFlash),
            if (playable)
              PlayerBufferingIndicator(
                controller: c,
                controlsVisible: _controlsShown,
                slowMessage:
                    current?.isTorrent == true && _playback.showLoadingStatus
                    ? 'Waiting for this part of the video'
                    : null,
              ),
            if (_gestureHint != null)
              Center(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: GlassTheme.playerSurfaces.background.withValues(
                        alpha: .8,
                      ),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 12,
                      ),
                      child: Text(
                        _gestureHint!,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ),
              ),
            // Under the controls, which never overlap it: it sits below the
            // top bar, and below the party badge in a party.
            if (playable)
              ContentAdvisoryOverlay(
                controller: _advisory,
                controlsVisible: _controlsShown,
                tv: _tv,
                extraTop: _party == null ? 0 : AppSpace.xxl,
              ),
            // 6. Controls: always mounted while playable, faded in and out.
            // Locking hides them without unmounting.
            if (playable)
              ValueListenableBuilder<bool>(
                valueListenable: _controlsShown,
                builder: (context, visible, child) => IgnorePointer(
                  ignoring: !visible,
                  // Hidden controls cannot be reached by the remote either.
                  child: ExcludeFocus(
                    excluding: !visible,
                    child: AnimatedOpacity(
                      opacity: visible ? 1 : 0,
                      duration: playerFade,
                      curve: Curves.easeOutCubic,
                      // Hidden controls run no animations (the title marquee,
                      // button transitions) while the fade-out still completes.
                      child: TickerMode(enabled: visible, child: child!),
                    ),
                  ),
                ),
                child: PlayerControlsOverlay(
                  controller: c,
                  title: widget.item.name,
                  subtitle:
                      _episodes?.current.label ??
                      (widget.episodeLabel.isNotEmpty
                          ? widget.episodeLabel
                          : (current?.providerName ?? '')),
                  sourceLabel: sourceLabel,
                  subtitleEnabled: _subtitle != null,
                  showAudio: _audioChoices.length > 1,
                  showSources: alternatives > 1,
                  landscapeLocked: _landscapeLocked,
                  onBack: () {
                    _saveProgress();
                    Navigator.pop(context);
                  },
                  onTogglePlay: _togglePlay,
                  onSeekBy: _seekBy,
                  onSeekTo: (target) {
                    _seekTo(target);
                    _show();
                  },
                  onScrubChanged: _onScrubChanged,
                  onSubtitles: _pickSubtitles,
                  onAudio: _pickAudio,
                  onSources: _pickStream,
                  onEpisodes: _canSwitchEpisodes
                      ? () => unawaited(_openEpisodes())
                      : null,
                  onSettings: _settings,
                  partyAction: _party == null
                      ? null
                      : PartyChatButton(
                          party: _party!.party,
                          onPressed: _openPartySocial,
                        ),
                  // TV: no rotation and no screen lock. Picture in picture
                  // only where the device supports it (never on desktop).
                  onPip: !DeviceCapabilities.current.supportsPictureInPicture
                      ? null
                      : () async {
                          _hide?.cancel();
                          _controlsVisible.value = false;
                          try {
                            await const MethodChannel(
                              'onfeed/player',
                            ).invokeMethod<bool>('enterPip', {
                              'ratio': c.value.aspectRatio,
                            });
                          } catch (_) {}
                        },
                  onRotate: _tv ? null : _toggleLandscape,
                  onFullscreen: _desktop
                      ? () => unawaited(_toggleFullscreen())
                      : null,
                  fullscreen: DesktopWindow.fullscreen.value,
                  onNextEpisode: _nextEpisodePromptVisible && !_switchingEpisode
                      ? () => unawaited(_startNextEpisode())
                      : null,
                  nextEpisodeCountdown: _nextEpisodeCountdown,
                  onSpeedReset: _resetSpeed,
                  pauseScreen: _pauseOverlay,
                  // A TV remote has nothing to lock away; a phone's touches
                  // and a desktop's mouse and keyboard do.
                  onLock: _tvHardware ? null : _lockControls,
                  // Windows only: phones keep the hardware keys and the
                  // swipe; TVs keep the remote and the TV's own volume.
                  volume: _desktop ? _volumeLevel : null,
                  onVolumeChanged: _desktop
                      ? (value, {required commit}) =>
                            _setVolume(value, commit: commit)
                      : null,
                  onToggleMute: _desktop ? _toggleMute : null,
                  playFocusNode: _playButtonFocus,
                ),
              ),
            // Skip intro / Skip outro while the segment plays: bottom right,
            // clear of subtitles (centred) and, with controls up, above the
            // bottom bar.
            if (playable)
              ValueListenableBuilder<SkipSegment?>(
                valueListenable: _skipOffer,
                builder: (context, offer, _) => ValueListenableBuilder<bool>(
                  valueListenable: _controlsShown,
                  builder: (context, controlsVisible, _) => SafeArea(
                    child: Align(
                      alignment: Alignment.bottomRight,
                      child: AnimatedPadding(
                        duration: playerFade,
                        curve: Curves.easeOutCubic,
                        padding: EdgeInsets.fromLTRB(
                          16,
                          16,
                          _tv ? 48 : 20,
                          controlsVisible ? (_tv ? 168 : 132) : 32,
                        ),
                        child: SkipSegmentButton(
                          segment: offer,
                          onSkip: _skipSegment,
                          large: _tv,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            // The floating card shows while controls are hidden; with controls
            // up, the same offer is a pill in the bottom row, so the card never
            // covers the center controls on short landscape screens.
            if (_nextEpisodePromptVisible && !_switchingEpisode)
              ValueListenableBuilder<bool>(
                valueListenable: _controlsShown,
                builder: (context, controlsVisible, card) => IgnorePointer(
                  ignoring: controlsVisible && playable,
                  child: ExcludeFocus(
                    excluding: controlsVisible && playable,
                    child: AnimatedOpacity(
                      opacity: controlsVisible && playable ? 0 : 1,
                      duration: playerFade,
                      child: card,
                    ),
                  ),
                ),
                child: SafeArea(
                  child: Align(
                    alignment: Alignment.bottomRight,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 460),
                        child: NextEpisodeCard(
                          seriesName: widget.item.name,
                          nextLabel: _episodes?.next?.label,
                          countdown: _nextEpisodeCountdown,
                          onPlay: () => unawaited(_startNextEpisode()),
                          onDismiss: _dismissNextEpisode,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            if (playable && _adjustingSubtitles)
              SubtitlePositionPanel(
                position: _subtitlePosition,
                onChanged: (value) => _subtitlePosition.value = value,
                onCommit: _commitSubtitlePosition,
                onDone: _closeSubtitlePosition,
                sliderFocusNode: _subtitlePositionFocus,
              ),
            // Lock: one layer over everything that takes touches, so no
            // gesture or control beneath it can react. Only while a frame
            // shows; the loading and error views stay usable.
            if (playable)
              ValueListenableBuilder<bool>(
                valueListenable: _locked,
                builder: (context, locked, _) => locked
                    ? PlayerLockOverlay(
                        unlockVisible: _unlockVisible,
                        onReveal: _revealUnlock,
                        onUnlock: _unlockControls,
                        // Desktop: the keyboard and a controller are locked
                        // too, and Enter unlocks once the button shows.
                        handleKeys: _desktop,
                        hint: _desktop
                            ? 'Click or press Enter to unlock'
                            : 'Tap to unlock',
                      )
                    : const SizedBox.shrink(),
              ),
            // 7. No frame yet: starting, switching, reconnecting, or an error.
            if (!playable)
              PlayerStatusView(
                onBack: () {
                  _saveProgress();
                  Navigator.pop(context);
                },
                status: _playback.showLoadingStatus ? _status : null,
                showSpinner: _playback.showLoadingOverlay,
                onTryAnother: _slowOpen && alternatives > 1
                    ? _pickStream
                    : null,
                tryAnotherFocusNode: _slowOpenFocus,
                error: _error
                    ? PlayerErrorPanel(
                        canTryAnother: alternatives > 1,
                        message: _errorMessage ?? '',
                        sourceDetails: sourceDetails,
                        onRetry: _retryPlayback,
                        onTryAnother: _pickStream,
                        primaryFocusNode: _errorActionFocus,
                      )
                    : null,
              ),
            // 8. The watch party's code, people and sync, below the top
            // bar. Only in a party; it never takes taps.
            if (_party != null)
              Positioned(
                top: MediaQuery.paddingOf(context).top + 64,
                left: 16,
                right: 16,
                child: Center(
                  child: PartyBadge(
                    sync: _party!,
                    controlsVisible: _controlsVisible,
                  ),
                ),
              ),
            // 9. Others' reactions and new chat lines; never takes taps.
            if (_party != null)
              Positioned.fill(
                child: PartyActivityLayer(
                  party: _party!.party,
                  topInset: MediaQuery.paddingOf(context).top + 110,
                ),
              ),
          ],
        ],
      ),
    );
  }

  @override
  void onPipChanged(bool inPip) {
    if (!mounted || inPip == _inPip) return;
    setState(() => _inPip = inPip);
    if (inPip) {
      _hide?.cancel();
      _controlsVisible.value = false;
      _pauseOverlayTimer?.cancel();
      _pauseOverlayTimer = null;
      _pauseOverlay.value = false;
    } else {
      _show();
    }
  }

  @override
  void onPipTogglePlay() => _togglePlay();

  /// Tells Android whether leaving the app should continue this video in
  /// picture in picture: phones and tablets only (a TV's Home leaves the
  /// video), and only while it plays.
  void _reportPip(VideoPlayerController? c) {
    final value = c?.value;
    final playing = value != null && _ready && value.isPlaying;
    PlayerPip.report(
      autoEnter: !_tv && playing,
      playing: playing,
      ratio: value?.aspectRatio ?? 0,
    );
  }
}

/// The player as watch party sync sees it. Its commands act on the engine
/// directly, never through [_CustomVideoPlayerState._togglePlay] or
/// [_CustomVideoPlayerState._seekTo], so the room's changes are not sent
/// back to the room as the viewer's.
class _PartyHandle implements PartyPlayerHandle {
  _PartyHandle(this._state);

  final _CustomVideoPlayerState _state;

  VideoPlayerController? get _engine {
    final c = _state._controller;
    return _state.mounted && c != null && c.value.isInitialized ? c : null;
  }

  @override
  bool get ready => _state._ready && _engine != null;

  @override
  bool get playing => _engine?.value.isPlaying ?? false;

  @override
  bool get buffering => _engine?.value.isBuffering ?? false;

  @override
  bool get completed => _engine?.value.isCompleted ?? false;

  @override
  bool get failed => _state._error;

  @override
  Duration get position => _engine?.value.position ?? Duration.zero;

  @override
  int? get season => _state.widget.season;

  @override
  int? get episode => _state.widget.episode;

  @override
  Future<void> remotePlay() async {
    try {
      await _engine?.play();
    } catch (_) {
      // The next check tries again.
    }
  }

  @override
  Future<void> remotePause() async {
    try {
      await _engine?.pause();
    } catch (_) {}
  }

  @override
  Future<void> remoteSeek(Duration position) async {
    final engine = _engine;
    if (engine == null) return;
    final max = engine.value.duration;
    try {
      await engine.seekTo(
        max > Duration.zero && position > max ? max : position,
      );
    } catch (_) {}
  }

  @override
  Future<void> remoteSpeed(double rate) async {
    try {
      await _engine?.setPlaybackSpeed(rate);
    } catch (_) {
      // Without speed control drift is corrected by seeking instead.
    }
  }

  @override
  void remoteEpisode(int season, int episode) => unawaited(
    _state._playEpisode(
      EpisodeRef(season: season, episode: episode),
      remote: true,
    ),
  );

  @override
  void notice(String message) {
    if (!_state.mounted) return;
    ScaffoldMessenger.maybeOf(_state.context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
      );
  }
}
