import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import '../theme/reelish_icons.dart';
import '../account/account_api.dart';
import '../account/account_badges.dart';
import '../account/account_controller.dart';
import '../account/backend_config.dart';
import '../account/profile_controller.dart';
import '../account/avatar_frames.dart';
import '../account/discovery_preferences_sync.dart';
import '../account/progress_sync.dart';
import '../account/supporter_controller.dart';
import '../collections/collection_store.dart';
import '../models/app_update.dart';
import '../models/episode_context.dart';
import '../models/episode_progress.dart';
import '../models/media_details.dart';
import '../discovery/discovery_controller.dart';
import '../discovery/discovery_preferences.dart';
import '../models/media_item.dart';
import '../notifications/episode_alerts.dart';
import '../search/search_models.dart';
import 'notification_settings_screen.dart';
import 'search/search_detail_screens.dart';
import '../wrapped/wrapped_screen.dart';
import '../wrapped/wrapped_service.dart';
import '../models/resume_summary.dart';
import '../models/stream_source.dart';
import '../navigation/app_transitions.dart';
import '../desktop/desktop_details_screen.dart';
import '../desktop/desktop_pages.dart';
import '../desktop/desktop_provider_search.dart';
import '../desktop/desktop_plugins_page.dart';
import '../desktop/desktop_settings_page.dart';
import '../desktop/desktop_shell.dart';
import '../desktop/desktop_widgets.dart' show DesktopMetrics;
import '../platform/device_capabilities.dart';
import '../services/media_catalog_rules.dart';
import '../services/paged_feed_controller.dart';
import '../analytics/analytics_events.dart';
import '../analytics/analytics_service.dart';
import '../services/perf_timeline.dart';
import '../services/source_lookup_service.dart';
import '../services/storage_service.dart';
import '../services/stream_discovery.dart';
import '../services/torrent_source_preparer.dart';
import '../services/tmdb_service.dart';
import '../services/plugin_library_repository.dart';
import '../services/provider_plugin_service.dart';
import '../services/playback_metrics.dart' show SourceResolution;
import '../services/playback_settings_controller.dart';
import '../services/playback_quality_policy.dart';
import '../app/app_services.dart';
import '../services/accent_settings_controller.dart';
import '../theme/design_tokens.dart';
import '../theme/glass_theme.dart';
import '../viewmodels/home_view_model.dart';
import '../widgets/collections/collection_actions.dart';
import '../social/recommendations_controller.dart';
import '../connect/invite_controller.dart';
import '../connect/share_target.dart';
import '../social/friends_controller.dart';
import '../social/social_controller.dart';
import '../widgets/social/social_widgets.dart' show showAddFriend;
import '../widgets/social/share_dialog.dart';
import '../widgets/provider_installer_modal.dart';
import '../widgets/analytics_consent_dialog.dart';
import '../widgets/crash_report_consent_dialog.dart';
import '../widgets/discovery_prompt_card.dart';
import '../widgets/app_update_flow.dart';
import '../widgets/category_chip.dart';
import '../widgets/glass_box.dart';
import '../widgets/media_card.dart';
import '../widgets/empty_state.dart';
import '../widgets/notice_card.dart';
import '../widgets/recommendation_feedback_sheet.dart';
import '../widgets/settings/settings_components.dart';
import '../widgets/settings/tmdb_attribution.dart';
import '../widgets/soft_glass_dock.dart';
import '../widgets/player/custom_video_player.dart';
import '../widgets/player/episode_panel.dart';
import '../widgets/player/stream_selector_sheet.dart';
import '../widgets/provider_search_dialog.dart';
import '../widgets/tv/tv_focus.dart';
import 'tv/tv_details_screen.dart';
import 'tv/tv_home_shell.dart';
import 'search/universal_search_screen.dart';
import 'search/universal_search_view.dart';
import 'tv/tv_pages.dart';
import '../search/playback_availability.dart';
import '../search/universal_search_controller.dart';
import 'genre_onboarding_screen.dart';
import 'plugins_screen.dart';
import 'social/together_screen.dart';
import 'library_screen.dart';
import 'player_screen.dart';
import 'media_details_screen.dart';
import 'playback_settings_screen.dart';
import 'profile_screen.dart';
import 'watch_party/create_party_screen.dart';
import 'watch_party/join_party_screen.dart';
import 'watch_party/party_launcher.dart';
import '../watch_party/party_links.dart';
import '../watch_party/party_models.dart';
import '../widgets/brand_logo.dart';
import '../widgets/artwork_image.dart';
import '../widgets/home_profile_button.dart';
import '../widgets/liquid_glass.dart';
import '../spotlight/spotlight_deck.dart';
import '../spotlight/spotlight_motion.dart';
import '../spotlight/spotlight_motion_controller.dart';
import '../widgets/ambient_backdrop.dart';

/// One independently loaded single-request list (Trending, search). Its
/// fields change only inside the home screen's setState. The catalog rows
/// page and use [PagedFeedController] instead.
class _HomeFeed {
  List<MediaItem> items = const [];
  bool loading = false;
  String? error;

  /// Incremented for each load; a response for an older number is dropped.
  int request = 0;
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.accentSettings,
    this.tmdbService,
    this.updateChecker,
    @visibleForTesting this.spotlightMotion,
  });

  final AccentSettingsController accentSettings;
  final TmdbService? tmdbService;
  final Future<UpdateCheckResult> Function()? updateChecker;

  /// The Spotlight animation; [SpotlightMotionController.instance] when null.
  /// Device tests pass one whose account has the supporter perk.
  final SpotlightMotionController? spotlightMotion;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  /// Built once for Home's lifetime; see [AppServices].
  late final AppServices _services;
  ProviderPluginService get _providerPlugins => _services.providerPlugins;
  SourceLookupService get _sources => _services.sources;
  PluginLibraryRepository get _pluginLibrary => _services.pluginLibrary;
  StorageService get _storage => _services.storage;
  PlaybackSettingsController get _playbackSettings =>
      _services.playbackSettings;
  TmdbService get _tmdb => _services.tmdb;

  /// Universal Search, kept for Home's lifetime so a search survives
  /// switching pages; made on first use.
  UniversalSearchController? _universalSearchController;
  PlaybackAvailability? _playbackAvailability;

  /// Made again (at the same page) when the Spotlight animation changes how
  /// wide a card is ([SpotlightMotionStyle.viewportFraction]).
  late PageController _spotlightController = SpotlightDeck.controllerFor(
    SpotlightMotion.fallback.style,
  );
  late final SpotlightMotionController _spotlightMotion =
      widget.spotlightMotion ?? SpotlightMotionController.instance;
  final _homeScrollController = ScrollController();
  final ValueNotifier<int> _spotlightPageValue = ValueNotifier(0);

  /// The catalog rows, Top 10, Continue watching and My list, shared by
  /// the phone, TV and Windows layouts.
  late final HomeViewModel _homeModel;
  PagedFeedController get _movies => _homeModel.movies;
  PagedFeedController get _series => _homeModel.series;
  PagedFeedController get _releases => _homeModel.releases;
  PagedFeedController get _top10 => _homeModel.top10;
  List<MediaItem> get _continueWatching => _homeModel.continueWatching;
  Set<String> get _favoriteKeys => _homeModel.favoriteKeys;

  /// Personalised rows for the signed-in account, shared by the phone, TV
  /// and Windows layouts. It records viewing while Home is alive.
  late final DiscoveryController _discovery;

  /// What Home itself shows from the catalog rows: their first-load status
  /// and page 1. Home rebuilds only when this changes, so a row loading a
  /// later page rebuilds just that row.
  Object? _catalogSignature;

  /// Kept apart from the catalog rows so Trending never leaks into them.
  final _trending = _HomeFeed();
  List<MediaItem> _spotlightItems = [];
  bool _resolvingStreams = false;

  /// What the Windows search panel names, and how it stops the search.
  ({String title, int? season, int? episode, VoidCallback cancel})? _resolving;
  String _category = 'For you';
  int _tab = 0;

  /// Dock positions; [SoftGlassDock] lists its tabs in this order.
  static const _libraryTab = 1;
  static const _togetherTab = SoftGlassDock.togetherIndex;

  /// Phone: Together has been opened, so its page stays built.
  bool _togetherOpened = false;
  bool _openingDetails = false;
  int _spotlightPage = 0;
  int _libraryRefreshToken = 0;

  /// The preferences the rows were last refreshed for; a change (Settings,
  /// the genre step, another device) refreshes them at once.
  DiscoveryPreferences _discoveryPreferences = const DiscoveryPreferences();

  void _onDiscoveryChanged() {
    _onHomeChanged();
    final preferences = _discovery.data.preferences;
    if (preferences == _discoveryPreferences) return;
    _discoveryPreferences = preferences;
    _refreshDiscovery();
  }

  /// Whether this launch has worked out the genre step; until it has, the
  /// Home card stays hidden, so it never flashes before the full screen.
  bool _genreStepDecided = false;

  /// The Home card offering the genre step: an account that never answered
  /// it, whose preferences are known.
  bool get _showGenrePrompt =>
      _genreStepDecided && _discovery.onboardingNeed() == OnboardingNeed.prompt;

  /// A brand-new account gets the full-screen genre step once; an existing
  /// account without preferences gets the Home card. Waits (briefly) for
  /// the account's preferences from the Reelish API, so a step answered on
  /// another device is not asked again.
  Future<void> _decideGenreStep() async {
    final decided = Completer<OnboardingNeed>();
    void settle(OnboardingNeed need) {
      if (!decided.isCompleted) decided.complete(need);
    }

    // The consent and update prompts wait for this, so it gets 8 seconds;
    // later than that the card is offered, never the full screen.
    _genreStepLimit = Timer(
      const Duration(seconds: 8),
      () => settle(OnboardingNeed.none),
    );
    _genreStepNeed().then(
      settle,
      onError: (Object _) {
        settle(OnboardingNeed.none);
      },
    );
    final need = await decided.future;
    _genreStepLimit?.cancel();
    if (!mounted) return;
    setState(() => _genreStepDecided = true);
    if (need == OnboardingNeed.fullScreen) await _openGenreStep();
  }

  Timer? _genreStepLimit;

  Future<OnboardingNeed> _genreStepNeed() async {
    await _discovery.preferencesSettled;
    if (!mounted) return OnboardingNeed.none;
    final need = _discovery.onboardingNeed();
    // Only an unanswered account that the server knows about may be new.
    if (need != OnboardingNeed.prompt || !_discovery.remoteChecked) {
      return need;
    }
    final created = await _accountCreatedAt();
    if (!mounted) return OnboardingNeed.none;
    return _discovery.onboardingNeed(accountCreatedAt: created);
  }

  /// When the account was created, from `GET /me` (shared with the badge
  /// refresh when both ask at once).
  static Future<DateTime?> _accountCreatedAt() async {
    final body = await AccountController.instance.fetchMe();
    final user = body?['user'];
    final created = user is Map ? user['createdAt'] : null;
    return created is int && created > 0
        ? DateTime.fromMillisecondsSinceEpoch(created * 1000)
        : null;
  }

  Future<void> _openGenreStep() async {
    await GenreOnboardingScreen.show(
      context,
      discovery: _discovery,
      loadGenres: _tmdb.genreCatalog,
    );
  }

  Timer? _spotlightTimer;

  /// The page the TV navigation rail shows. TV only; mobile uses [_tab].
  TvDestination _tvDestination = TvDestination.home;

  @override
  void initState() {
    super.initState();
    _services = AppServices(tmdb: widget.tmdbService);
    _homeModel = HomeViewModel(tmdb: _tmdb, storage: _storage)
      ..addListener(_onHomeChanged);
    final preferencesSync = DiscoveryPreferencesSync();
    _discovery = DiscoveryController(
      recommendationsFor: (seed) => _tmdb.recommendations(seed),
      genreTitles: (type, genre) => _tmdb.genreTitles(type, genre),
      genreCatalog: () => _tmdb.genreCatalog(),
      // A build without the Reelish API keeps preferences on the device.
      remote: preferencesSync.configured ? preferencesSync : null,
      storage: _storage,
    )..startRecording();
    DiscoveryController.active = _discovery;
    // Bound before Home listens: binding notifies at once, and Home cannot
    // rebuild while it is still being set up.
    _onAccountChanged();
    _discoveryPreferences = _discovery.data.preferences;
    _discovery.addListener(_onDiscoveryChanged);
    AccountController.instance.addListener(_onAccountChanged);
    ProgressSync.revision.addListener(_onProgressSynced);
    for (final feed in _catalogFeeds) {
      feed.addListener(_onCatalogFeedChanged);
    }
    WidgetsBinding.instance.addObserver(this);
    _sources.changes.addListener(_onPluginChange);
    PartyPlayerLauncher.open = _openPartyTitle;
    SocialTitles.open = _showDetails;
    TogetherActions.findTitle = _findTitleToHost;
    // A tapped alert, including the one that launched the app: after the
    // first frame, when a page can be pushed.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) AlertRoutes.open = _openAlert;
    });
    WrappedLauncher.open = _openWrapped;
    // Watch party invitations: Home exists only once someone is signed in.
    PartyLinks.pending.addListener(_openPartyLink);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openPartyLink());
    // Reelish Connect links (titles, friend codes, invitations), the same.
    ConnectLinks.pending.addListener(_openConnectLink);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openConnectLink());
    unawaited(PartyLinks.start());
    // An invitation opened before anyone was signed in.
    unawaited(_acceptKeptInvite());
    _spotlightMotion.addListener(_onSpotlightMotionChanged);
    unawaited(_spotlightMotion.load());
    _startSpotlightTimer();
    _start();
    unawaited(_loadFavorites());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      PerfTimeline.markOnce('HOME_USABLE');
      unawaited(_startupPrompts());
      // One GET /me per launch: badges, and the Trakt username and avatar as
      // they are now, wherever they changed. Nothing waits for it.
      unawaited(AccountBadges.instance.refresh());
      unawaited(AvatarFrames.instance.refresh());
      // The entitlement as the server sees it now: perks and app themes.
      unawaited(SupporterController.instance.refresh());
    });
  }

  /// The one-time analytics question (Android, when configured) comes
  /// first, so it never hides an update prompt; then the update check.
  Future<void> _startupPrompts() async {
    // The genre step comes before the consent questions, so they are never
    // drawn over it.
    await _decideGenreStep();
    if (!mounted) return;
    try {
      await AnalyticsConsentDialog.maybeAsk(context);
      if (mounted) await CrashReportConsentDialog.maybeAsk(context);
    } catch (_) {
      // Optional; the update check runs regardless.
    }
    if (!mounted) return;
    AnalyticsService.instance.setUserProperty(
      'interface',
      DeviceCapabilities.isTv ? 'tv' : 'phone',
    );
    // The page the app opened on; only moving to another one logs otherwise.
    AnalyticsService.instance.logScreen(
      DeviceCapabilities.usesTvLayout ? _tvDestination.name : 'home',
    );
    await _checkForUpdate();
  }

  void _startSpotlightTimer() {
    _spotlightTimer?.cancel();
    // The TV hero follows focus instead of rotating on its own, and the
    // desktop hero rotates itself; this timer drives the mobile spotlight.
    if (DeviceCapabilities.isTv || DeviceCapabilities.isDesktop) return;
    _spotlightTimer = Timer.periodic(const Duration(seconds: 6), (_) {
      if (!mounted ||
          MediaQuery.disableAnimationsOf(context) ||
          _tab != 0 ||
          _category != 'For you' ||
          _spotlightItems.length < 2 ||
          !_spotlightController.hasClients ||
          (_homeScrollController.hasClients &&
              (_homeScrollController.position.pixels > 0 ||
                  _homeScrollController.position.isScrollingNotifier.value))) {
        return;
      }
      _spotlightController.animateToPage(
        _spotlightPage + 1,
        duration: const Duration(milliseconds: 650),
        curve: Curves.easeInOutCubic,
      );
    });
  }

  Future<void> _start() async {
    await _playbackSettings.load();
    // Page 1 of the two rows the spotlight is built from. Every other row,
    // and every later page, waits until it is needed.
    unawaited(_movies.ensureLoaded());
    unawaited(_series.ensureLoaded());
    // History is local data and does not depend on plugin repository loading.
    // Start it now so remote manifest requests cannot delay the resume row.
    unawaited(_loadHistory());
    // Before any torrent can start: deletes torrent data when a clear is
    // pending or it has grown too large.
    unawaited(_storage.cleanTorrentDataAtStartup());
    // Loads them, and reads manifests older than a day again.
    unawaited(
      _services.stremioAddons
          .refresh(onlyStale: true)
          .then<void>((_) {}, onError: (Object _) {}),
    );
    await _providerPlugins.load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_checkForUpdate());
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        _startSpotlightTimer();
        _revalidateStaleFeeds();
        _refreshDiscovery();
      }
      // Another device may have changed the genres (at most every 2 min).
      unawaited(_discovery.syncPreferences(pull: false));
    } else {
      _spotlightTimer?.cancel();
      _spotlightTimer = null;
      // A preference change still waiting goes before the app is closed.
      if (state == AppLifecycleState.hidden &&
          _discovery.data.preferencesUnsent) {
        unawaited(_discovery.syncPreferences(pull: false));
      }
    }
  }

  /// Runs in the background on start and resume; it shows nothing unless a
  /// newer release exists. Throttling and caching live in the update service.
  Future<void> _checkForUpdate() =>
      AppUpdateFlow.checkAutomatically(context, checker: widget.updateChecker);

  void _onPluginChange() {
    if (!mounted) return;
    setState(() {});
  }

  /// Continue watching or My list changed.
  void _onHomeChanged() {
    if (mounted) setState(() {});
  }

  List<PagedFeedController> get _catalogFeeds => _homeModel.catalogFeeds;

  /// Rebuilds Home when a catalog row's first-load status or page 1
  /// changes. Later pages only rebuild their own row.
  void _onCatalogFeedChanged() {
    final signature = [
      for (final feed in [_movies, _series, _releases])
        (
          feed.state.status,
          feed.state.firstPageVersion,
          feed.state.items.isNotEmpty,
        ),
    ];
    if (listEquals(signature, _catalogSignature as List?)) return;
    _catalogSignature = signature;
    if (!mounted) return;
    setState(_refreshSpotlight);
    if (_movies.state.items.isNotEmpty || _series.state.items.isNotEmpty) {
      _markContentVisible([..._movies.state.items, ..._series.state.items]);
    }
    _refreshDiscovery();
  }

  /// Personalised rows follow the signed-in account; another account's
  /// rows are dropped before anything of the new one's is read.
  void _onAccountChanged() {
    final account = AccountController.instance;
    final userId = account.status == AccountStatus.signedIn
        ? account.userId
        : null;
    if (userId != _discovery.userId || !_discovery.loaded) {
      unawaited(_discovery.bindUser(userId).then((_) => _refreshDiscovery()));
    }
  }

  /// Rebuilds the personalised rows in the background when they are out of
  /// date, once the catalog they also draw on has loaded. The controller
  /// decides whether anything is due; this costs nothing when not.
  void _refreshDiscovery() {
    if (!mounted || !_catalogSettled) return;
    unawaited(
      _discovery.refresh(
        pool: [
          ..._movies.state.items,
          ..._series.state.items,
          ..._top10.state.items,
          ..._releases.state.items,
          ..._trending.items,
        ],
      ),
    );
  }

  /// Quietly renews rows whose page 1 has outlived its cache lifetime.
  void _revalidateStaleFeeds() => _homeModel.revalidateStaleFeeds();

  /// The catalog rows behind the selected tab.
  List<PagedFeedController> get _tabCatalogFeeds => switch (_category) {
    'Movies' => [_movies],
    'Series' => [_series],
    _ => [_movies, _series],
  };

  bool get _catalogSettled => _homeModel.catalogSettled;

  /// The list Trending shows. The catalog tabs show their rows instead.
  _HomeFeed get _activeFeed => _trending;

  bool get _showsCatalog => _category != 'Trending';

  Future<void> _reloadActiveFeed({bool forceRefresh = false}) async {
    if (_category == 'Trending') {
      return _loadTrending(forceRefresh: forceRefresh);
    }
    await Future.wait([
      for (final feed in _tabCatalogFeeds)
        forceRefresh ? feed.refresh() : feed.retry(),
    ]);
  }

  /// Starts a load of [feed] and returns its request number. Existing items
  /// stay visible; the spinner shows only while the feed is empty.
  int _beginFeedLoad(_HomeFeed feed) {
    final request = ++feed.request;
    if (mounted) {
      setState(() {
        feed.loading = feed.items.isEmpty;
        feed.error = null;
      });
    }
    return request;
  }

  /// The spotlight is built from page 1 of each row, so paging a row never
  /// reshuffles it.
  void _refreshSpotlight() {
    _spotlightItems = _tmdb.spotlight([
      ..._releases.firstPageItems.take(20),
      ..._movies.firstPageItems,
      ..._series.firstPageItems,
    ]);
  }

  /// Loads a single-request feed. Background refreshes replace its items
  /// unless a newer load of the same feed has started.
  Future<void> _loadFeed(
    _HomeFeed feed,
    Future<List<MediaItem>> Function(
      void Function(List<MediaItem>) onRevalidated,
    )
    fetch, {
    bool clearOnError = false,
  }) async {
    final request = _beginFeedLoad(feed);
    void apply(List<MediaItem> items) {
      if (!mounted || request != feed.request) return;
      setState(() {
        feed.items = items;
        feed.loading = false;
        feed.error = null;
      });
      _markContentVisible(items);
    }

    try {
      apply(await fetch(apply));
    } catch (error) {
      if (!mounted || request != feed.request) return;
      setState(() {
        if (clearOnError) feed.items = const [];
        feed.loading = false;
        feed.error = _catalogFailureMessage(error);
      });
    }
  }

  /// Trending is served from the TMDB cache when revisited, so switching
  /// back to the tab costs no request while the cached list is fresh.
  Future<void> _loadTrending({bool forceRefresh = false}) => _loadFeed(
    _trending,
    (onRevalidated) => _tmdb.trending(
      forceRefresh: forceRefresh,
      onRevalidated: onRevalidated,
    ),
  );

  /// Pull-to-refresh: reloads the visible list, and on For you also
  /// refreshes the deferred rows that have already been requested. Each
  /// refreshed row restarts at page 1. Top 10 waits for the catalog so its
  /// seeds come from the refreshed page 1.
  Future<void> _refreshVisibleHome() async {
    if (!_showsCatalog || _category != 'For you') {
      return _reloadActiveFeed(forceRefresh: true);
    }
    bool requested(PagedFeedController feed) =>
        feed.state.status != PagedFeedStatus.idle;
    Future<void> catalogThenTop10() async {
      await Future.wait([_movies.refresh(), _series.refresh()]);
      if (requested(_top10)) await _top10.refresh();
    }

    await Future.wait([
      catalogThenTop10(),
      if (requested(_releases)) _releases.refresh(),
    ]);
  }

  String _catalogFailureMessage(Object error) {
    // The catalog comes through the Reelish API; the app holds no TMDB key.
    final message = error.toString();
    if (message.contains('catalog service is not configured')) {
      return 'This build has no Reelish service configured.';
    }
    final status = RegExp(
      r'TMDB request failed \((\d{3})\)',
    ).firstMatch(message)?.group(1);
    if (status == '401' || status == '403') {
      return 'Your session could not be verified. Sign out and in again.';
    }
    if (status == '429' || status == '503') {
      return 'The catalog is busy right now. Wait a moment and retry.';
    }
    return 'Could not load titles. Check your connection and retry.';
  }

  /// Reelish Wrapped: the years, or [year]'s recap. Titles are looked up
  /// through this screen's catalog, so the recap shares its cache.
  void _openWrapped({int? year}) {
    if (!mounted) return;
    final service = WrappedService(
      account: AccountController.instance,
      api: AccountApi(baseUrl: BackendConfig.apiUrl),
      details: _tmdb.detailsJson,
    );
    final name = ProfileController.instance.displayName ?? '';
    unawaited(
      Navigator.push<void>(
        context,
        MaterialPageRoute<void>(
          builder: (context) => year != null && service.isOpen(year)
              ? WrappedScreen(service: service, year: year, displayName: name)
              : Scaffold(
                  backgroundColor: GlassTheme.background,
                  body: WrappedHubScreen(
                    service: service,
                    displayName: name,
                    onBack: () => Navigator.of(context).pop(),
                  ),
                ),
        ),
      ),
    );
  }

  /// Where a tapped alert leads: the title's details, a person's or a
  /// collection's page, Reelish Wrapped, or for a summary, Settings >
  /// Notifications.
  void _openAlert(AlertTarget target) {
    if (!mounted) return;
    Future<void> push(Widget page) => Navigator.push<void>(
      context,
      AppPageRoute<void>(context: context, builder: (_) => page),
    );
    switch (target.kind) {
      case 'wrapped':
        _openWrapped(year: target.id);
      case 'series' || 'movie':
        unawaited(
          _showDetails(
            MediaItem(id: '${target.id}', type: target.kind, name: target.name),
          ),
        );
      case 'person':
        unawaited(
          push(
            PersonScreen(
              id: target.id,
              name: target.name,
              load: (id) async =>
                  PersonDetails.fromJson(await _tmdb.personJson(id)) ??
                  (throw StateError('No such person.')),
              onOpenTitle: (item) => unawaited(_showDetails(item)),
            ),
          ),
        );
      case 'collection':
        unawaited(
          push(
            CollectionScreen(
              id: target.id,
              name: target.name,
              load: (id) async =>
                  CollectionDetails.fromJson(await _tmdb.collectionJson(id)) ??
                  (throw StateError('No such collection.')),
              onOpenTitle: (item) => unawaited(_showDetails(item)),
            ),
          ),
        );
      default:
        unawaited(
          push(
            Scaffold(
              backgroundColor: GlassTheme.background,
              body: Builder(
                builder: (context) => NotificationSettingsScreen(
                  onBack: () => Navigator.of(context).pop(),
                ),
              ),
            ),
          ),
        );
    }
  }

  Future<void> _showDetails(MediaItem item) async {
    if (_openingDetails) return;
    _openingDetails = true;
    PerfTimeline.begin('DETAIL_OPEN');
    AnalyticsService.instance.log(
      AnalyticsEvent.selectContent(
        contentType: item.type,
        itemId: item.id,
        // Only watch history carries a position.
        from: item.resumeMs > 0 ? 'continue_watching' : null,
      ),
    );
    _spotlightTimer?.cancel();
    // A movie still in Continue watching resumes on Play; Start over plays
    // it from the beginning. Episodes resume from the episode list.
    final ValueChanged<BuildContext>? startOver =
        item.type != 'series' &&
            _continueWatching.any((e) => e.id == item.id && e.type == item.type)
        ? (detailsContext) => _openItem(
            item,
            presentationContext: detailsContext,
            fromStart: true,
          )
        : null;
    // Share appears only while Friends is on (as last known on this device).
    final share = SocialController.instance.enabled ? _shareWithFriends : null;
    try {
      await Navigator.push<void>(
        context,
        AppPageRoute<void>(
          context: context,
          details: true,
          builder: (_) => DeviceCapabilities.isDesktop
              ? DesktopDetailsScreen(
                  item: item,
                  tmdb: _tmdb,
                  onPlay: (detailsContext, target) =>
                      _openItem(target, presentationContext: detailsContext),
                  onPlayEpisode: (detailsContext, target, season, episode) =>
                      _openItem(
                        target,
                        presentationContext: detailsContext,
                        selectedSeason: season,
                        selectedEpisode: episode,
                      ),
                  isFavorite: (target) =>
                      _favoriteKeys.contains(_favoriteKey(target)),
                  onToggleFavorite: _toggleFavorite,
                  seriesProgress: _storage.seriesProgress,
                  onWatchTogether: _startParty,
                  onStartOver: startOver,
                  onCollections: _chooseCollections,
                  onShare: share,
                )
              : DeviceCapabilities.isTv
              ? TvMediaDetailsScreen(
                  item: item,
                  tmdb: _tmdb,
                  isFavorite: _favoriteKeys.contains(_favoriteKey(item)),
                  onToggleFavorite: () => _toggleFavorite(item),
                  // History entries carry their position; catalog ones not.
                  onRemoveFromHistory: item.resumeMs > 0 || item.durationMs > 0
                      ? () => _removeFromHistory(item)
                      : null,
                  onPlay: (detailsContext) =>
                      _openItem(item, presentationContext: detailsContext),
                  onPlayEpisode: (detailsContext, season, episode) => _openItem(
                    item,
                    presentationContext: detailsContext,
                    selectedSeason: season,
                    selectedEpisode: episode,
                  ),
                  onWatchTogether: _startParty,
                  onStartOver: startOver,
                  onCollections: _chooseCollections,
                  onShare: share,
                )
              : MediaDetailsScreen(
                  item: item,
                  tmdb: _tmdb,
                  isFavorite: _favoriteKeys.contains(_favoriteKey(item)),
                  onToggleFavorite: () => _toggleFavoriteAndSay(item),
                  onPlay: (detailsContext) =>
                      _openItem(item, presentationContext: detailsContext),
                  onPlayEpisode: (detailsContext, season, episode) => _openItem(
                    item,
                    presentationContext: detailsContext,
                    selectedSeason: season,
                    selectedEpisode: episode,
                  ),
                  onWatchTogether: _startParty,
                  onStartOver: startOver,
                  onCollections: _chooseCollections,
                  onShare: share,
                ),
        ),
      );
    } finally {
      _openingDetails = false;
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        _startSpotlightTimer();
        // Home kept its rows while Details was open; only rows past their
        // cache lifetime fetch again, quietly.
        _revalidateStaleFeeds();
      }
    }
  }

  /// The TV details page's Remove from history. The Library and Home both
  /// re-read what is saved.
  Future<void> _removeFromHistory(MediaItem item) async {
    await _storage.removeHistory(item);
    if (!mounted) return;
    setState(() => _libraryRefreshToken++);
    await _loadHistory();
  }

  /// Progress from the account's other devices arrived: Home and the
  /// Library read the history again.
  void _onProgressSynced() {
    if (!mounted) return;
    setState(() => _libraryRefreshToken++);
    unawaited(_loadHistory());
  }

  // History and My list live in the shared HomeViewModel.
  Future<void> _loadHistory() async {
    await _homeModel.loadHistory();
    // Back from the player, or history changed: tastes may have too.
    _refreshDiscovery();
  }

  ResumeSummary _resumeSummary(MediaItem item) =>
      _homeModel.resumeSummary(item);
  String _favoriteKey(MediaItem item) => HomeViewModel.keyOf(item);
  Future<void> _loadFavorites() => _homeModel.loadFavorites();
  Future<bool> _toggleFavorite(MediaItem item) async {
    final saved = await _homeModel.toggleFavorite(item);
    AnalyticsService.instance.log(
      AnalyticsEvent.featureUsed(
        saved ? AnalyticsFeature.myListAdd : AnalyticsFeature.myListRemove,
      ),
    );
    return saved;
  }

  /// A details page's Share button: the title to friends.
  void _shareWithFriends(BuildContext context, MediaItem item) =>
      unawaited(shareWithFriends(context, item));

  /// A details page's Collections button: which collections the title is
  /// in, changed in place.
  void _chooseCollections(BuildContext context, MediaItem item) => unawaited(
    CollectionActions.addToCollections(context, CollectionStore.instance, item),
  );

  void _markContentVisible(List<MediaItem> items) {
    if (items.isEmpty) return;
    PerfTimeline.markOnce('HOME_CONTENT_VISIBLE');
    PerfTimeline.end('SEARCH_TYPED', 'RESULTS_VISIBLE', finish: true);
  }

  /// Set while a play request is resolving, so a double tap cannot start a
  /// second resolution or push a second player. Released just before the
  /// player opens: the next-episode flow starts a new request while the
  /// earlier call is still awaiting its player route.
  Object? _playbackStart;

  /// Finds streams for [item] (for a series, one episode) and opens the
  /// player. When a player switches episodes, [handOff] comes from that
  /// player: the search shows over it, a failure leaves it playing, and on
  /// success it releases its video engine and the new episode's player
  /// replaces it.
  /// Watch together, from any details page: the party's settings first.
  void _startParty(BuildContext detailsContext, PartyContent content) =>
      unawaited(
        Navigator.push(
          detailsContext,
          AppPageRoute<void>(
            context: detailsContext,
            builder: (_) => CreatePartyScreen(content: content),
          ),
        ),
      );

  /// A watch party's title, through the same source search as Play. The
  /// catalog entry is fetched for the year and ids providers match on.
  Future<void> _openPartyTitle(
    BuildContext context,
    PartyContent content,
  ) async {
    var item = content.toItem();
    try {
      item = await _tmdb.itemById(content.type, content.tmdbId);
    } catch (_) {
      // The room's own title and id still find most sources.
    }
    if (!mounted || !context.mounted) return;
    await _openItem(
      item,
      presentationContext: context,
      selectedSeason: content.season,
      selectedEpisode: content.episode,
    );
  }

  Future<void> _openItem(
    MediaItem item, {
    BuildContext? presentationContext,
    EpisodeHandOff? handOff,
    int? selectedSeason,
    int? selectedEpisode,
    bool fromStart = false,
  }) async {
    if (_playbackStart != null) return;
    final token = Object();
    _playbackStart = token;
    void release() {
      if (identical(_playbackStart, token)) _playbackStart = null;
    }

    try {
      await _resolveAndOpenPlayer(
        item,
        presentationContext: presentationContext,
        handOff: handOff,
        selectedSeason: selectedSeason,
        selectedEpisode: selectedEpisode,
        fromStart: fromStart,
        beforePlayerOpens: release,
      );
    } finally {
      release();
    }
  }

  Future<void> _resolveAndOpenPlayer(
    MediaItem item, {
    BuildContext? presentationContext,
    EpisodeHandOff? handOff,
    int? selectedSeason,
    int? selectedEpisode,
    bool fromStart = false,
    required VoidCallback beforePlayerOpens,
  }) async {
    // The screen the player belongs to (the details page, or null for home)
    // stays with the new player. Progress and errors show over the playing
    // player when switching episodes.
    final ownerContext = presentationContext;
    final replacePlayer = handOff != null;
    presentationContext = handOff?.context ?? presentationContext;
    var searchDialogOpen = false;
    void dismissSearchDialog() {
      if (!searchDialogOpen) return;
      searchDialogOpen = false;
      if (presentationContext?.mounted == true) {
        Navigator.of(presentationContext!, rootNavigator: true).pop();
      }
    }

    // The search can take up to a minute when providers are slow, so the
    // viewer can stop it. Completes when Cancel is pressed.
    final searchCancelled = Completer<void>();
    void cancelSearch() {
      if (searchCancelled.isCompleted) return;
      searchCancelled.complete();
      dismissSearchDialog();
      // The Windows and TV panel goes at once, not when the search unwinds.
      if (mounted && presentationContext == null && _resolvingStreams) {
        setState(() => _resolvingStreams = false);
      }
    }

    /// [future]'s value, or null once the search is cancelled.
    Future<T?> unlessCancelled<T>(Future<T> future) =>
        Future.any<T?>([future, searchCancelled.future.then((_) => null)]);

    PerfTimeline.begin('PLAY_PRESSED');
    // Restarted once an episode is chosen: the stages below are measured
    // from Play, never including time the viewer spends choosing.
    final playClock = Stopwatch()..start();

    /// A Play that ends without a player: counts and times, never which
    /// providers or title. Nothing is sent when no lookup ran.
    void reportLookup(StreamDiscovery? lookup, LookupOutcome outcome) {
      if (lookup == null) return;
      final stats = lookup.stats;
      AnalyticsService.instance.log(
        AnalyticsEvent.sourceLookup(
          contentType: item.type,
          outcome: outcome,
          lookupMs: playClock.elapsedMilliseconds,
          runs: stats.runs,
          failed: stats.failed,
          stalled: stats.stalled,
        ),
      );
    }

    int? season = selectedSeason, episode = selectedEpisode;
    if (item.type == 'series' && (season == null || episode == null)) {
      var episodeList = <Map<String, dynamic>>[];
      try {
        episodeList = await _tmdb.allEpisodes(item);
      } catch (_) {}
      if (!mounted || presentationContext?.mounted == false) return;
      if (episodeList.isEmpty) {
        ScaffoldMessenger.of(presentationContext ?? context).showSnackBar(
          const SnackBar(
            content: Text('No episode list is available for this series.'),
          ),
        );
        return;
      }
      final episodes = EpisodeRef.listFromTmdb(episodeList);
      var progress = SeriesProgress.empty;
      try {
        progress = await _storage.seriesProgress(item);
      } catch (_) {}
      if (!mounted || presentationContext?.mounted == false) return;
      // Opens on the episode to continue (the one watched last, or the next
      // once that is finished), so continuing is one tap.
      final last = progress.continueAt ?? progress.last;
      final lastWatched = last == null
          ? null
          : episodes
                .where(
                  (ref) =>
                      ref.season == last.season && ref.episode == last.episode,
                )
                .firstOrNull;
      final selected = await EpisodePanel.show(
        presentationContext ?? context,
        seriesTitle: item.name,
        episodes: episodes,
        progress: progress,
        current: lastWatched,
        currentIsPlaying: false,
      );
      if (selected == null ||
          !mounted ||
          presentationContext?.mounted == false) {
        return;
      }
      season = selected.season;
      episode = selected.episode;
      playClock.reset();
    }
    if (presentationContext?.mounted == true) {
      searchDialogOpen = true;
      unawaited(
        ProviderSearchDialog.show(
          presentationContext!,
          title: item.name,
          season: season,
          episode: episode,
          onCancel: cancelSearch,
        ),
      );
    } else if (mounted) {
      setState(() {
        _resolvingStreams = true;
        _resolving = (
          title: item.name,
          season: season,
          episode: episode,
          cancel: cancelSearch,
        );
      });
    }
    try {
      // Resolve IMDb metadata for subtitles in parallel with stream discovery.
      // Providers need the TMDB ID already present on the selected item;
      // serially waiting for this optional lookup delays every playback start.
      final externalIdsFuture = _tmdb.resolveIds(item);
      final episodeCode = season != null && episode != null
          ? ' S${season.toString().padLeft(2, '0')}E${episode.toString().padLeft(2, '0')}'
          : '';
      // Legacy items may carry an IMDb ID and need a TMDB lookup before
      // providers can search. Bound this optional lookup so a slow TMDB
      // response cannot delay provider discovery and playback startup.
      final pluginId =
          await unlessCancelled(
            _tmdb
                .resolveTmdbId(item)
                .timeout(const Duration(seconds: 3), onTimeout: () => ''),
          ) ??
          '';
      if (searchCancelled.isCompleted) return;
      final pluginItem = pluginId.isEmpty ? item : item.copyWith(id: pluginId);
      final playback = _playbackSettings.value;
      final streamCacheKey = item.type == 'series'
          ? '${item.type}:${item.id}:s${season ?? 0}:e${episode ?? 0}'
          : '${item.type}:${item.id}';
      final allowTorrents = playback.p2pStreaming && TorrentSupport.available;
      StreamDiscovery? discovery;
      StreamSource? source;
      var sourceFromCache = false;
      var pickedByViewer = false;
      if (playback.reuseLastLink) {
        source = await _storage.lastStream(
          item,
          maxAge: Duration(hours: playback.lastLinkCacheHours),
          allowTorrents: allowTorrents,
          allowedProviderIds: playback.allowedProviderIds,
          cacheKey: streamCacheKey,
        );
        sourceFromCache = source != null;
      }
      if (source == null) {
        discovery = _sources.discoverStreams(
          pluginItem,
          season: season,
          episode: episode,
          allowedProviderIds: playback.allowedProviderIds,
          allowTorrents: allowTorrents,
        );
        // Read while the providers search; it takes milliseconds.
        final quality = await PlaybackQualityPolicy.resolve(
          playback.preferredVideoHeight,
        );
        source = await unlessCancelled<StreamSource?>(
          discovery.startingSource(quality: quality),
        );
        if (searchCancelled.isCompleted) {
          reportLookup(discovery, LookupOutcome.cancelled);
          discovery.cancel();
          return;
        }
        PerfTimeline.end('PLAY_PRESSED', 'FIRST_SOURCE');
        unawaited(
          discovery.finished.then(
            (_) => PerfTimeline.end('PLAY_PRESSED', 'PROVIDERS_FINISHED'),
          ),
        );
        if (source != null && !playback.autoStreamSelection) {
          await unlessCancelled(
            Future.any([
              discovery.finished,
              Future<void>.delayed(
                Duration(seconds: playback.streamSelectionTimeoutSeconds),
              ),
            ]),
          );
          if (searchCancelled.isCompleted) {
            reportLookup(discovery, LookupOutcome.cancelled);
            discovery.cancel();
            return;
          }
          final available = discovery.sources;
          if (available.isNotEmpty) {
            dismissSearchDialog();
            // Providers still searching add their sources to the open sheet;
            // slower ones were otherwise never offered here.
            // The best by the quality target is preselected; the list keeps
            // the order the providers answered in.
            final preferred = available.reduce(
              (a, b) =>
                  (a.isTorrent != b.isTorrent
                          ? (a.isTorrent ? 1 : -1)
                          : quality.rank(a).compareTo(quality.rank(b))) <=
                      0
                  ? a
                  : b,
            );
            source = await StreamSelectorSheet.show(
              presentationContext ?? context,
              available,
              preferred,
              updates: discovery.updates,
              finished: discovery.finished,
            );
            if (source == null) {
              reportLookup(discovery, LookupOutcome.declined);
              discovery.cancel();
              return;
            }
            pickedByViewer = true;
          }
        }
      }
      dismissSearchDialog();
      // Cancelled during a step that does not watch for it (such as the
      // saved-link read): the player must not open anyway.
      if (!mounted || searchCancelled.isCompleted) {
        if (searchCancelled.isCompleted) {
          reportLookup(discovery, LookupOutcome.cancelled);
        }
        discovery?.cancel();
        return;
      }
      final resolvedItem = await externalIdsFuture.timeout(
        const Duration(milliseconds: 100),
        onTimeout: () => item,
      );
      final subtitleQuery =
          '${item.name}$episodeCode${item.year.isNotEmpty ? ' ${item.year}' : ''}';
      final playableItem = resolvedItem.copyWith(subtitleQuery: subtitleQuery);
      if (presentationContext == null) {
        setState(() => _resolvingStreams = false);
      }
      if (source == null) {
        reportLookup(discovery, LookupOutcome.noSource);
        discovery?.cancel();
        final message =
            (discovery == null
                ? _providerPlugins.lastLookupMessage
                : discovery.message) ??
            'No source was returned for this title.';
        void openPlugins() {
          setState(() => _tvDestination = TvDestination.plugins);
          AnalyticsService.instance.logScreen(TvDestination.plugins.name);
          if (presentationContext?.mounted == true) {
            Navigator.of(presentationContext!).pop();
          }
          // The phone keeps Plugins in Settings: it opens over Home.
          if (!DeviceCapabilities.usesTvLayout) _openPluginsPage(context);
        }

        final noPlugins = !_sources.hasSources;
        // A first Play with nothing installed explains itself, and a remote
        // cannot count on reaching a passing notice's action.
        if (noPlugins || DeviceCapabilities.isTv) {
          await _showNoSourceDialog(
            presentationContext ?? context,
            title: noPlugins ? 'Add a source to watch' : 'No source found',
            message: noPlugins
                ? 'Reelish plays titles through plugins you choose. Add one '
                      'in Plugins, then press Play again.'
                : message,
            onOpenPlugins: openPlugins,
          );
          return;
        }
        ScaffoldMessenger.of(presentationContext ?? context).showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 10),
            content: Text(message),
            action: SnackBarAction(label: 'Plugins', onPressed: openPlugins),
          ),
        );
        return;
      }
      final selectedSource = source;
      if (!mounted) {
        discovery?.cancel();
        return;
      }
      // Titles for the player and whether a next episode exists; resolved in
      // the background from the (usually cached) TMDB episode list.
      final episodeContext = season != null && episode != null
          ? _episodeContext(item, season, episode)
          : null;
      // IMDb id for OpenSubtitles; the player searches subtitles once it plays.
      final imdbId = externalIdsFuture.then(
        (value) => value.externalId,
        onError: (Object _) => '',
      );
      // Genres, runtime and synopsis for the pause screen; usually a cache
      // hit from the details page. The player works without it.
      final details = _tmdb
          .details(item)
          .then<MediaDetails?>((value) => value, onError: (Object _) => null);
      beforePlayerOpens();
      PerfTimeline.end('PLAY_PRESSED', 'PLAYER_OPEN');
      final resolution = SourceResolution(
        origin: sourceFromCache
            ? SourceOrigin.cache
            : pickedByViewer
            ? SourceOrigin.manual
            : SourceOrigin.auto,
        // A picked source includes the viewer's time with the list.
        resolved: pickedByViewer ? null : playClock.elapsed,
        lookup: discovery?.stats,
      );
      _spotlightTimer?.cancel();
      final route = AppPageRoute<void>(
        context: context,
        builder: (_) => PlayerScreen(
          item: playableItem,
          source: selectedSource,
          sources: discovery?.sources ?? [selectedSource],
          discovery: discovery,
          resolution: resolution,
          storage: _storage,
          playbackSettings: _playbackSettings,
          sourceFromCache: sourceFromCache,
          streamCacheKey: streamCacheKey,
          onRediscover: () {
            // Recovery can happen after the user changes source
            // preferences while the player is open. Read the controller
            // here instead of capturing the initial discovery snapshot.
            final current = _playbackSettings.value;
            return _sources.discoverStreams(
              pluginItem,
              season: season,
              episode: episode,
              allowedProviderIds: current.allowedProviderIds,
              allowTorrents: current.p2pStreaming && TorrentSupport.available,
              // A refresh needs new links, not the lookup still running.
              fresh: true,
            );
          },
          episodeLabel: season == null || episode == null
              ? ''
              : 'Season $season · Episode $episode',
          episodeContext: episodeContext,
          season: season,
          episode: episode,
          imdbId: imdbId,
          details: details,
          advisory: _tmdb.contentAdvisory(item),
          startFromBeginning: fromStart,
          // Every episode change (the panel, Previous/Next, auto-play)
          // goes through this same flow.
          onPlayEpisode: season == null || episode == null
              ? null
              : (target, handOff) => _openItem(
                  item,
                  presentationContext: ownerContext,
                  handOff: handOff,
                  selectedSeason: target.season,
                  selectedEpisode: target.episode,
                ),
        ),
      );
      try {
        if (replacePlayer) {
          // The previous episode's player frees its engine first; then it is
          // replaced (it is the top route).
          await handOff.release();
          if (!mounted) return;
          await Navigator.pushReplacement<void, void>(context, route);
        } else {
          await Navigator.push<void>(context, route);
        }
      } finally {
        discovery?.cancel();
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          _startSpotlightTimer();
        }
      }
      await _loadHistory();
    } finally {
      dismissSearchDialog();
      if (mounted && presentationContext == null && _resolvingStreams) {
        setState(() => _resolvingStreams = false);
      }
    }
  }

  /// Why nothing can play, with the way to Plugins beside it. Not now comes
  /// first, so a remote's Select never leaves the page by accident.
  Future<void> _showNoSourceDialog(
    BuildContext context, {
    required String title,
    required String message,
    required VoidCallback onOpenPlugins,
  }) async {
    final open = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Open Plugins'),
          ),
        ],
      ),
    );
    if (open == true && mounted) onOpenPlugins();
  }

  /// An invitation link: Join a party with its code filled in. The room is
  /// looked up and the viewer still chooses to join.
  void _openPartyLink() {
    if (!mounted || PartyLinks.pending.value == null) return;
    final code = PartyLinks.take();
    if (code == null) return;
    unawaited(
      Navigator.push(
        context,
        AppPageRoute<void>(
          context: context,
          builder: (_) => JoinPartyScreen(initialCode: code),
        ),
      ),
    );
  }

  /// A Reelish Connect link: the title's page, Add a friend with the code
  /// filled in (the request still waits for the viewer), or a friend's
  /// invitation accepted. Party links go to [_openPartyLink].
  void _openConnectLink() {
    if (!mounted || ConnectLinks.pending.value == null) return;
    switch (ConnectLinks.take()) {
      case TitleShare(:final type, :final tmdbId):
        unawaited(_openSharedTitle(type, tmdbId));
      case FriendShare(:final code):
        unawaited(_openSharedFriend(code));
      case AppInvite(:final code?):
        unawaited(InviteController.keep(code).then((_) => _acceptKeptInvite()));
      case AppInvite() || PartyShare() || null:
        // Just opening Reelish; parties arrive through PartyLinks.
        break;
    }
  }

  void _note(String message) => ScaffoldMessenger.maybeOf(
    context,
  )?.showSnackBar(SnackBar(content: Text(message)));

  Future<void> _openSharedTitle(String type, int tmdbId) async {
    try {
      final item = await _tmdb.itemById(type, tmdbId);
      if (mounted) await _showDetails(item);
    } catch (_) {
      if (mounted) {
        _note('Couldn’t open that title. Check your connection and try again.');
      }
    }
  }

  Future<void> _openSharedFriend(String code) async {
    final social = SocialController.instance;
    if (!social.known) await social.refresh();
    if (!mounted) return;
    if (!social.enabled) {
      _note('Turn on Friends in Together to add friends.');
      return;
    }
    final result = await showAddFriend(
      context,
      FriendsController.instance,
      initialValue: code,
    );
    final person = result?.person;
    if (person == null || !mounted) return;
    _note(
      result!.friends
          ? 'You and @${person.handle} are now friends'
          : 'Request sent to @${person.handle}',
    );
  }

  Future<void> _acceptKeptInvite() async {
    final message = await InviteController.instance.acceptKept();
    if (message != null && mounted) _note(message);
  }

  void _openJoinParty() => unawaited(
    Navigator.push(
      context,
      AppPageRoute<void>(
        context: context,
        builder: (_) => const JoinPartyScreen(),
      ),
    ),
  );

  /// Universal Search, shared by the three interfaces (made on first use).
  UniversalSearchController get _universalSearch =>
      _universalSearchController ??= UniversalSearchController(
        catalog: TmdbSearchCatalog(_tmdb),
        readSetting: _storage.readSetting,
        saveSetting: _storage.saveSetting,
      )..start();

  /// Whether the viewer's providers list sources for a search result: the
  /// same provider lookup Play uses, with the same playback settings, so a
  /// source shown is one Play could be offered. It never starts playback.
  PlaybackAvailability get _sourceAvailability =>
      _playbackAvailability ??= PlaybackAvailability(
        lookup: (item, {required isCancelled, required onSource}) {
          final playback = _playbackSettings.value;
          return _sources.streams(
            item,
            allowedProviderIds: playback.allowedProviderIds,
            allowTorrents: playback.p2pStreaming && TorrentSupport.available,
            isCancelled: isCancelled,
            onSource: onSource,
          );
        },
      );

  /// Phone: Universal Search over Home. TV and Windows show it as a page.
  /// Together's Movie night: search, where a title's page starts a
  /// party. The phone opens it over the page; TV and Windows go to Search.
  void _findTitleToHost() {
    if (DeviceCapabilities.usesTvLayout) {
      _onTvDestinationChanged(TvDestination.search);
    } else {
      _openSearch();
    }
  }

  void _openSearch() => unawaited(
    Navigator.push(
      context,
      AppPageRoute<void>(
        context: context,
        builder: (_) => UniversalSearchScreen(
          search: _universalSearch,
          availability: _sourceAvailability,
          onOpenTitle: (item) => unawaited(_showDetails(item)),
        ),
      ),
    ),
  );

  Future<void> _openPlaybackSettings(
    List<({String id, String name, String repository})> plugins,
  ) async {
    await Navigator.push<void>(
      context,
      AppPageRoute<void>(
        context: context,
        builder: (settingsContext) => Scaffold(
          backgroundColor: GlassTheme.background,
          body: PlaybackSettingsScreen(
            controller: _playbackSettings,
            plugins: plugins,
            onBack: () => Navigator.of(settingsContext).pop(),
          ),
        ),
      ),
    );
  }

  Future<void> _openAppearanceSettings() async {
    await Navigator.push<void>(
      context,
      AppPageRoute<void>(
        context: context,
        builder: (settingsContext) => Scaffold(
          backgroundColor: GlassTheme.background,
          body: AppearanceSettingsScreen(
            controller: widget.accentSettings,
            onBack: () => Navigator.of(settingsContext).pop(),
          ),
        ),
      ),
    );
  }

  Future<EpisodeContext?> _episodeContext(
    MediaItem item,
    int season,
    int episode,
  ) async {
    try {
      return EpisodeContext.fromTmdb(
        await _tmdb.allEpisodes(item),
        season: season,
        episode: episode,
      );
    } catch (_) {
      return null; // The player falls back to season and episode numbers.
    }
  }

  /// Items for the selected category, from the feed the view shows.
  List<MediaItem> get _shown {
    final items = _activeFeed.items;
    if (_category == 'Movies') {
      return items.where(MediaCatalogFilter.isMovie).toList();
    }
    if (_category == 'Series') {
      return items.where(MediaCatalogFilter.isSeries).toList();
    }
    return items;
  }

  void _onSpotlightPageChanged(int page) {
    _spotlightPage = page;
    _spotlightPageValue.value = page;
  }

  /// Another Spotlight animation was chosen (or the perk changed).
  void _onSpotlightMotionChanged() {
    if (mounted) setState(() {});
  }

  /// The controller for [style], made again at the same page when the card
  /// width changes; the old one is let go after the frame that replaces it.
  PageController _spotlightControllerFor(SpotlightMotionStyle style) {
    final current = _spotlightController;
    if (current.viewportFraction == style.viewportFraction) return current;
    _spotlightController = SpotlightDeck.controllerFor(
      style,
      page: _spotlightPage,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => current.dispose());
    return _spotlightController;
  }

  @override
  void dispose() {
    ProgressSync.revision.removeListener(_onProgressSynced);
    WidgetsBinding.instance.removeObserver(this);
    _spotlightMotion.removeListener(_onSpotlightMotionChanged);
    _spotlightTimer?.cancel();
    _spotlightController.dispose();
    _homeScrollController.dispose();
    _spotlightPageValue.dispose();
    _universalSearchController?.dispose();
    _playbackAvailability?.dispose();
    _sources.changes.removeListener(_onPluginChange);
    if (PartyPlayerLauncher.open == _openPartyTitle) {
      PartyPlayerLauncher.open = null;
    }
    if (SocialTitles.open == _showDetails) SocialTitles.open = null;
    if (TogetherActions.findTitle == _findTitleToHost) {
      TogetherActions.findTitle = null;
    }
    if (AlertRoutes.open == _openAlert) AlertRoutes.open = null;
    if (WrappedLauncher.open == _openWrapped) WrappedLauncher.open = null;
    PartyLinks.pending.removeListener(_openPartyLink);
    ConnectLinks.pending.removeListener(_openConnectLink);
    _services.dispose();
    for (final timer in _gateTimers.values) {
      timer.cancel();
    }
    for (final feed in _catalogFeeds) {
      feed.removeListener(_onCatalogFeedChanged);
    }
    _homeModel.removeListener(_onHomeChanged);
    // Requests still running for its rows finish without touching them.
    _homeModel.dispose();
    AccountController.instance.removeListener(_onAccountChanged);
    _genreStepLimit?.cancel();
    _discovery
      ..removeListener(_onDiscoveryChanged)
      ..dispose();
    super.dispose();
  }

  /// How far from the end of a row the next page is requested: about three
  /// cards, so it usually arrives before the viewer reaches the end.
  static const _loadMoreLead = 480.0;

  /// Calls [onNearEnd] when a row is scrolled, or laid out, within
  /// [_loadMoreLead] of its end. The controller ignores repeated calls
  /// while a page loads, so this can fire on every scroll update.
  bool _onRowScroll(ScrollMetrics metrics, int depth, VoidCallback onNearEnd) {
    if (depth != 0 ||
        metrics.axis != Axis.horizontal ||
        metrics.extentAfter >= _loadMoreLead) {
      return false;
    }
    // Layout can report metrics mid-frame; a row must not rebuild then.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) onNearEnd();
      });
    } else {
      onNearEnd();
    }
    return false;
  }

  /// One catalog row, rebuilt only by its own controller. Before its first
  /// titles arrive it shows [placeholder].
  Widget _pagedRow(
    String title,
    PagedFeedController feed, {
    bool showRanks = false,
    bool showPlaceholder = true,
    bool reserveSpace = false,
  }) => ListenableBuilder(
    listenable: feed,
    builder: (context, _) {
      final state = feed.state;
      if (state.items.isEmpty) {
        return showPlaceholder
            ? _deferredSectionPlaceholder(
                title,
                state.status,
                feed.retry,
                reserveSpace: reserveSpace,
              )
            : const SizedBox.shrink();
      }
      return _section(
        title,
        state.items,
        showRanks: showRanks,
        storageKey: 'row:$title',
        onNearEnd: state.hasMore ? feed.loadMore : null,
        trailing: state.isLoadingMore
            ? const SizedBox(
                width: 48,
                child: Center(
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              )
            : state.error != null
            ? SizedBox(
                width: 64,
                child: Center(
                  child: IconButton(
                    tooltip: 'Retry loading $title',
                    onPressed: () => unawaited(feed.retry()),
                    icon: const Icon(ReelishIcons.refresh),
                  ),
                ),
              )
            : null,
      );
    },
  );

  Widget _section(
    String title,
    List<MediaItem> items, {
    bool showRanks = false,
    String? storageKey,
    VoidCallback? onNearEnd,
    Widget? trailing,
    ValueChanged<MediaItem>? onLongPress,
  }) => Padding(
    padding: const EdgeInsets.fromLTRB(18, 8, 0, 22),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(right: 18),
          child: _RowHeading(title),
        ),
        const SizedBox(height: 13),
        SizedBox(
          height: MediaCard.heightFor(context, MediaCard.rowWidthFor(context)),
          // Anything frosted in the row shares one backdrop blur pass.
          child: BackdropGroup(
            child: NotificationListener<ScrollMetricsNotification>(
              // Also covers a row too short to scroll that has more pages.
              onNotification: (notification) =>
                  onNearEnd != null &&
                  _onRowScroll(
                    notification.metrics,
                    notification.depth,
                    onNearEnd,
                  ),
              child: NotificationListener<ScrollUpdateNotification>(
                onNotification: (notification) =>
                    onNearEnd != null &&
                    _onRowScroll(
                      notification.metrics,
                      notification.depth,
                      onNearEnd,
                    ),
                child: _rowList(
                  items,
                  showRanks,
                  storageKey,
                  trailing,
                  onLongPress: onLongPress,
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );

  /// A poster card; [width] defaults to a row card's width.
  Widget _mediaCard(
    MediaItem item, {
    double? width,
    ValueChanged<MediaItem>? onLongPress,
  }) {
    // Real progress for watch-history entries; catalog items have none.
    final resume = item.resumeMs > 0
        ? _resumeSummary(item)
        : ResumeSummary.unknown;
    return MediaCard(
      item: item,
      width: width ?? MediaCard.rowWidthFor(context),
      isFavorite: _favoriteKeys.contains(_favoriteKey(item)),
      progress: resume.fraction,
      progressLabel: resume.label,
      onTap: () => _showDetails(item),
      onFavorite: () => _toggleFavoriteAndSay(item),
      onLongPress: onLongPress == null ? null : () => onLongPress(item),
    );
  }

  /// Titles whose My list change is still saving.
  final _savingFavorites = <String>{};

  /// Toggles My list and says what happened, as every phone heart does. A
  /// second tap while the first saves is ignored, so a quick double tap
  /// does not add and then remove the title.
  Future<bool> _toggleFavoriteAndSay(MediaItem item) async {
    final key = _favoriteKey(item);
    if (!_savingFavorites.add(key)) return _favoriteKeys.contains(key);
    final bool isFavorite;
    try {
      isFavorite = await _toggleFavorite(item);
    } finally {
      _savingFavorites.remove(key);
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          // Home's dock is on screen unless Details has opened over it,
          // whose Play bar a notice already clears on its own.
          behavior: SnackBarBehavior.floating,
          margin: ModalRoute.of(context)?.isCurrent == true
              ? snackBarMarginOverDock(context)
              : null,
          content: Text(
            isFavorite
                ? '${item.name} saved to your list'
                : '${item.name} removed from your list',
          ),
        ),
      );
    }
    return isFavorite;
  }

  /// A whole catalog as a grid that pages as it nears its end. Before its
  /// first titles arrive it shows the row placeholder.
  Widget _pagedGrid(
    String title,
    PagedFeedController feed, {
    required bool showPlaceholder,
  }) => ListenableBuilder(
    listenable: feed,
    builder: (context, _) {
      final state = feed.state;
      if (state.items.isEmpty) {
        return SliverToBoxAdapter(
          child: showPlaceholder
              ? _deferredSectionPlaceholder(title, state.status, feed.retry)
              : const SizedBox.shrink(),
        );
      }
      return SliverMainAxisGroup(
        slivers: [
          ..._resultGrid(
            title,
            state.items,
            onNearEnd: state.hasMore ? feed.loadMore : null,
          ),
          if (state.isLoadingMore)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.only(bottom: 22),
                child: Center(
                  child: SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ),
            )
          else if (state.error != null)
            SliverToBoxAdapter(
              child: Center(
                child: IconButton(
                  tooltip: 'Retry loading $title',
                  onPressed: () => unawaited(feed.retry()),
                  icon: const Icon(ReelishIcons.refresh),
                ),
              ),
            ),
        ],
      );
    },
  );

  /// Titles in columns that fill the screen, rather than one sideways row.
  /// [onNearEnd] asks for more as the last few are built.
  List<Widget> _resultGrid(
    String title,
    List<MediaItem> items, {
    VoidCallback? onNearEnd,
  }) {
    const gutter = 18.0;
    const spacing = 13.0;
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(gutter, 8, gutter, 13),
          child: _RowHeading(title),
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(gutter, 0, gutter, 22),
        // Anything frosted in the grid shares one backdrop blur pass.
        sliver: BackdropGroup(
          child: SliverLayoutBuilder(
            builder: (context, constraints) {
              final available = constraints.crossAxisExtent;
              // As many row-sized cards as fit, at least two, then widened
              // to fill the line exactly.
              final cardWidth = MediaCard.rowWidthFor(context);
              final columns = ((available + spacing) / (cardWidth + spacing))
                  .floor()
                  .clamp(2, 8);
              final width = (available - spacing * (columns - 1)) / columns;
              return SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  crossAxisSpacing: spacing,
                  mainAxisSpacing: spacing,
                  // A 2:3 poster and the caption, at the text size in use.
                  mainAxisExtent: MediaCard.heightFor(context, width),
                ),
                delegate: SliverChildBuilderDelegate((context, index) {
                  if (onNearEnd != null && index >= items.length - 6) {
                    // Built during layout; a row must not rebuild then.
                    SchedulerBinding.instance.addPostFrameCallback((_) {
                      if (mounted) onNearEnd();
                    });
                  }
                  return _mediaCard(items[index], width: width);
                }, childCount: items.length),
              );
            },
          ),
        ),
      ),
    ];
  }

  Widget _rowList(
    List<MediaItem> items,
    bool showRanks,
    String? storageKey,
    Widget? trailing, {
    ValueChanged<MediaItem>? onLongPress,
  }) => ListView.separated(
    // Keeps each row's scroll position across tab switches and
    // rebuilds.
    key: storageKey == null ? null : PageStorageKey(storageKey),
    padding: const EdgeInsets.only(right: 18),
    scrollDirection: Axis.horizontal,
    itemCount: items.length + (trailing == null ? 0 : 1),
    separatorBuilder: (_, _) => const SizedBox(width: 13),
    itemBuilder: (context, index) {
      if (index == items.length) return trailing!;
      final item = items[index];
      final card = _mediaCard(item, onLongPress: onLongPress);
      if (!showRanks) return card;

      final rank = '${index + 1}';
      final cardWidth = MediaCard.rowWidthFor(context);
      // Room for the numeral before the poster: two digits need twice one,
      // or the poster hides the 0 and 10 reads as 1.
      final gap = rank.length > 1 ? 96.0 : 48.0;
      return SizedBox(
        width: cardWidth + gap,
        height: MediaCard.heightFor(context, cardWidth),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            // The numeral stands on the poster's foot, not the caption's.
            Positioned(
              left: 0,
              bottom: MediaCard.captionHeight(context) - 7,
              child: IgnorePointer(
                child: Text(
                  rank,
                  maxLines: 1,
                  softWrap: false,
                  // Bebas Neue: tall, condensed numerals, drawn as a clean
                  // outline.
                  style: TextStyle(
                    fontFamily: 'BebasNeue',
                    fontSize: 200,
                    height: .8,
                    letterSpacing: index == 9 ? -4 : 0,
                    foreground: Paint()
                      ..style = PaintingStyle.stroke
                      ..strokeWidth = 2.5
                      ..strokeJoin = StrokeJoin.round
                      ..color = GlassTheme.textPrimary.withValues(alpha: .85),
                  ),
                ),
              ),
            ),
            Positioned(left: gap, top: 0, child: card),
          ],
        ),
      );
    },
  );

  /// The top of Home on a phone, in order of importance from the right:
  /// the profile (your own avatar in an accent ring), Search (the main
  /// action, at full contrast) and Join a watch party (quieter, labelled),
  /// each its own piece of glass, with the Reelish mark on the left. Its own
  /// row above
  /// the Spotlight, so it lines up with nothing that moves: the Spotlight's
  /// cards turn, scale and lift with its animation.
  Widget _brandHeader() => ListenableBuilder(
    // The ring, capsule and mark follow the accent and theme as they change.
    listenable: widget.accentSettings,
    builder: (context, _) => Padding(
      padding: const EdgeInsets.fromLTRB(18, 10, 16, 10),
      child: Row(
        children: [
          const _HeaderMark(),
          const SizedBox(width: 12),
          // The actions take the room they need, and no more than there is:
          // with large text the party label shortens rather than overflowing.
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: _HeaderActions(
                onJoinParty: () => Navigator.push(
                  context,
                  AppPageRoute<void>(
                    context: context,
                    builder: (_) => const JoinPartyScreen(),
                  ),
                ),
                onSearch: _openSearch,
              ),
            ),
          ),
          // With the profile button's 2 px of margin around its ring, the
          // same 8 px as between the two pieces of glass.
          const SizedBox(width: _HeaderActions.gap - 2),
          // The profile at the top right, where streaming apps keep it; the
          // dock stays for the main places.
          HomeProfileButton(onOpen: () => _openProfile(context)),
        ],
      ),
    ),
  );

  Widget _filtersAndSearch() {
    return Padding(
      // Side padding lives inside the list, so chips scroll to the screen
      // edge instead of being cut off 18 px before it.
      padding: const EdgeInsets.fromLTRB(0, 8, 0, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 39,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              children: [
                for (final category in [
                  'For you',
                  'Movies',
                  'Series',
                  'Trending',
                ])
                  CategoryChip(
                    label: category,
                    selected: _category == category,
                    onTap: () {
                      setState(() => _category = category);
                      // Trending has its own list; the catalog other tabs
                      // use is never replaced, so they need no reload.
                      if (category == 'Trending' && !_trending.loading) {
                        unawaited(_loadTrending());
                      }
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _home() {
    final sectionCollapseDuration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 220);
    final spotlights = _spotlightItems;
    final continueWatching = _continueWatching;
    final catalogHasItems =
        _movies.state.items.isNotEmpty || _series.state.items.isNotEmpty;
    final showHero = _category == 'For you' && catalogHasItems;

    // The spinner, error and empty message for the whole view. On the
    // catalog tabs they appear only while none of the tab's rows has
    // titles; once one has, a failed row shows its own Retry instead.
    final bool feedLoading;
    final String? feedError;
    final bool feedHasItems;
    if (_showsCatalog) {
      final feeds = _tabCatalogFeeds;
      feedHasItems = feeds.any((feed) => feed.state.items.isNotEmpty);
      feedLoading =
          !feedHasItems &&
          feeds.any(
            (feed) =>
                feed.state.status == PagedFeedStatus.idle ||
                feed.state.status == PagedFeedStatus.loading,
          );
      final error = feeds.map((feed) => feed.state.error).nonNulls.firstOrNull;
      feedError = feedHasItems || feedLoading || error == null
          ? null
          : _catalogFailureMessage(error);
    } else {
      final feed = _activeFeed;
      feedLoading = feed.loading;
      feedError = feed.error;
      feedHasItems = feed.items.isNotEmpty;
    }
    // A catalog row shows its own loading or Retry placeholder only when
    // the view's spinner or message is not already covering it.
    final rowPlaceholders = feedHasItems;

    return RefreshIndicator(
      onRefresh: _refreshVisibleHome,
      child: CustomScrollView(
        key: const PageStorageKey('home-feed'),
        controller: _homeScrollController,
        slivers: [
          SliverToBoxAdapter(
            child: AnimatedSize(
              duration: sectionCollapseDuration,
              curve: Curves.easeInOutCubic,
              alignment: Alignment.topCenter,
              child: showHero && spotlights.isNotEmpty
                  ? _featuredCarousel(spotlights)
                  : _brandHeader(),
            ),
          ),
          SliverToBoxAdapter(child: _filtersAndSearch()),
          // Top 10 leads For you, right under the Spotlight, as on Windows.
          // It still loads only once New movies and Series (its seeds)
          // have, holding its place with placeholders until then.
          if (_category == 'For you')
            _deferredSectionGate(
              enabled: _catalogSettled,
              feed: _top10,
              child: _pagedRow(
                'Top 10 picks',
                _top10,
                showRanks: true,
                reserveSpace: _catalogSettled,
              ),
            ),
          SliverToBoxAdapter(
            child: AnimatedSize(
              duration: sectionCollapseDuration,
              curve: Curves.easeInOutCubic,
              alignment: Alignment.topCenter,
              child: continueWatching.isNotEmpty
                  ? _section('Continue watching', continueWatching)
                  : const SizedBox.shrink(),
            ),
          ),
          if (!_sources.hasSources)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 10),
                // In the page, not floating over it: a solid card.
                child: NoticeCard(
                  icon: ReelishIcons.link,
                  title: 'Add a source to start watching',
                  message: 'Titles play through plugins you choose.',
                  action: IconButton.filledTonal(
                    // Also its name for screen readers.
                    tooltip: 'Add a source',
                    onPressed: () =>
                        ProviderInstallerModal.show(context, _providerPlugins),
                    icon: const Icon(ReelishIcons.add),
                  ),
                ),
              ),
            ),
          if (feedLoading) SliverToBoxAdapter(child: _firstLoadSkeleton()),
          if (!feedLoading && feedError != null && feedHasItems)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 0),
                child: NoticeCard(
                  icon: ReelishIcons.offline,
                  message: feedError,
                  action: IconButton(
                    tooltip: 'Retry catalog',
                    onPressed: () => _reloadActiveFeed(),
                    icon: const Icon(ReelishIcons.refresh),
                  ),
                ),
              ),
            ),
          if (!feedLoading && !feedHasItems)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 28,
                  vertical: 34,
                ),
                child: EmptyState(
                  icon: feedError == null
                      ? ReelishIcons.movie
                      : ReelishIcons.offline,
                  title: feedError ?? 'Nothing to show just yet',
                  message: feedError == null
                      ? 'Refresh your picks, or search for a title.'
                      : 'Titles you saved or started are still on this device.',
                  action: feedError == null
                      ? null
                      : OutlinedButton.icon(
                          onPressed: () => _reloadActiveFeed(),
                          icon: const Icon(ReelishIcons.refresh),
                          label: const Text('Retry'),
                        ),
                ),
              ),
            ),
          // Personalised rows lead the catalog rows; none on a cold start.
          if (_category == 'For you')
            SliverList.list(
              children: [
                if (_showGenrePrompt)
                  DiscoveryPromptCard(
                    key: const ValueKey('genre-prompt'),
                    onChoose: () => unawaited(_openGenreStep()),
                    onDismiss: () => unawaited(_discovery.skipOnboarding()),
                  ),
                for (final section in _discovery.sections)
                  _section(
                    section.title,
                    section.items,
                    storageKey: 'row:discovery:${section.id}',
                    onLongPress: (item) => RecommendationFeedbackSheet.show(
                      context,
                      discovery: _discovery,
                      item: item,
                      reason: section.reasonFor(item),
                    ),
                  ),
              ],
            ),
          if (_category == 'For you')
            _deferredSectionGate(
              enabled: _catalogSettled,
              feed: _releases,
              child: _pagedRow(
                'New releases',
                _releases,
                reserveSpace: _catalogSettled,
              ),
            ),
          if (_category == 'For you') _trendingRow(),
          if (_category == 'Trending' && _shown.isNotEmpty)
            ..._resultGrid('Trending now', _shown),
          if (_category == 'Movies')
            _pagedGrid('New movies', _movies, showPlaceholder: rowPlaceholders),
          if (_category == 'Series')
            _pagedGrid(
              'Series worth the queue',
              _series,
              showPlaceholder: rowPlaceholders,
            ),
          if (_category == 'For you')
            SliverToBoxAdapter(
              child: _pagedRow(
                'New movies',
                _movies,
                showPlaceholder: rowPlaceholders,
              ),
            ),
          if (_category == 'For you')
            SliverToBoxAdapter(
              child: _pagedRow(
                'Series worth the queue',
                _series,
                showPlaceholder: rowPlaceholders,
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 22)),
          // Clears the floating dock so the TMDB notice stays readable.
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              18,
              0,
              18,
              SettingsMetrics.dockClearance +
                  MediaQuery.paddingOf(context).bottom,
            ),
            sliver: const SliverToBoxAdapter(child: TmdbAttributionFooter()),
          ),
        ],
      ),
    );
  }

  /// Poster-shaped stand-ins at a row's real size while the first titles
  /// load, so the page does not jump when they arrive.
  Widget _firstLoadSkeleton() {
    final width = MediaCard.rowWidthFor(context);
    return Semantics(
      label: 'Loading titles',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 8, 0, 22),
        child: SizedBox(
          height: MediaCard.heightFor(context, width),
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: 6,
            separatorBuilder: (_, _) => const SizedBox(width: 13),
            itemBuilder: (_, _) => MediaCardSkeleton(width: width),
          ),
        ),
      ),
    );
  }

  /// The navigation dock floats over about this much of Home's bottom edge.
  static const _dockOverlap = 100.0;

  /// Starts a deferred row's first load as it nears the screen.
  ///
  /// Only an idle row loads automatically. A failed row stays failed while
  /// visible; otherwise each rebuild after the failure would start another
  /// request. Its Retry button and pull-to-refresh are the only ways to try
  /// again.
  Widget _deferredSectionGate({
    required bool enabled,
    required PagedFeedController feed,
    required Widget child,
  }) => SliverLayoutBuilder(
    builder: (context, constraints) {
      final approaching =
          enabled &&
          feed.state.status == PagedFeedStatus.idle &&
          _isApproaching(context, constraints);
      if (!approaching) {
        _gateTimers.remove(feed)?.cancel();
      } else {
        // Loads only once the row has stayed near the screen briefly:
        // a layout animation (the spotlight growing in) or a fling can
        // pass a row by without it being needed.
        _gateTimers[feed] ??= Timer(_gateDwell, () {
          _gateTimers.remove(feed);
          // The row may have left the view (another tab, a search) since.
          if (mounted && _category == 'For you' && _showsCatalog) {
            unawaited(feed.ensureLoaded());
          }
        });
      }
      return SliverToBoxAdapter(child: child);
    },
  );

  /// Trending on For you, as on TV and Windows Home. It loads as it nears
  /// the screen, so a cold start asks for nothing more. A failed load leaves
  /// no row; the Trending chip has its own Retry.
  Widget _trendingRow() => SliverLayoutBuilder(
    builder: (context, constraints) {
      final feed = _trending;
      if (_catalogSettled &&
          feed.items.isEmpty &&
          !feed.loading &&
          feed.error == null &&
          _isApproaching(context, constraints)) {
        SchedulerBinding.instance.addPostFrameCallback((_) {
          if (mounted && feed.items.isEmpty && !feed.loading) {
            unawaited(_loadTrending());
          }
        });
      }
      return SliverToBoxAdapter(
        child: feed.items.isEmpty
            ? const SizedBox.shrink()
            : _section(
                'Trending now',
                HomeViewModel.distinctTrending([
                  for (final section in _discovery.sections) ...section.items,
                  ..._top10.state.items,
                ], feed.items),
                storageKey: 'row:Trending now',
              ),
      );
    },
  );

  static const _gateDwell = Duration(milliseconds: 300);
  final Map<PagedFeedController, Timer> _gateTimers = {};

  /// Before the first scroll only a row the viewer can actually see loads;
  /// the bottom of Home is under the dock. Once Home is scrolled, a row
  /// inside the cache area just below the screen starts early so it is
  /// usually ready when it arrives.
  bool _isApproaching(BuildContext context, SliverConstraints constraints) {
    final hidden = _dockOverlap + MediaQuery.paddingOf(context).bottom;
    if (constraints.remainingPaintExtent > hidden) return true;
    final scrolled =
        _homeScrollController.hasClients && _homeScrollController.offset > 0;
    return scrolled && constraints.remainingCacheExtent > 0;
  }

  /// What a row shows before its first titles. With [reserveSpace], an idle
  /// or loading row keeps the height of a loaded one, so rows below it do
  /// not slide into view (and start loading) before they are reached.
  Widget _deferredSectionPlaceholder(
    String title,
    PagedFeedStatus status,
    VoidCallback onRetry, {
    bool reserveSpace = false,
  }) {
    if (status == PagedFeedStatus.ready) return const SizedBox.shrink();
    if (reserveSpace && status != PagedFeedStatus.failed) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _RowHeading(title),
            const SizedBox(height: 13),
            SizedBox(
              height: MediaCard.heightFor(
                context,
                MediaCard.rowWidthFor(context),
              ),
              // Poster-shaped stand-ins at the row's real size, so nothing
              // moves when the first page arrives.
              child: status == PagedFeedStatus.loading
                  ? Semantics(
                      label: 'Loading $title',
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: 6,
                        separatorBuilder: (_, _) => const SizedBox(width: 13),
                        itemBuilder: (context, _) => MediaCardSkeleton(
                          width: MediaCard.rowWidthFor(context),
                        ),
                      ),
                    )
                  : null,
            ),
          ],
        ),
      );
    }
    if (status == PagedFeedStatus.idle) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
      child: GlassBox(
        radius: 18,
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
            if (status == PagedFeedStatus.loading)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              TextButton.icon(
                onPressed: onRetry,
                icon: const Icon(ReelishIcons.refresh, size: 15),
                label: const Text('Retry'),
              ),
          ],
        ),
      ),
    );
  }

  /// The Spotlight's height: its full size on a tall phone, and short enough
  /// on a small or landscape screen to leave room for what is below it.
  /// The header has its own row above it, so the card is that much shorter
  /// than when the header sat over its artwork, and what follows still
  /// starts where it did.
  double _spotlightHeight(BuildContext context) =>
      (MediaQuery.sizeOf(context).height * .6 - _headerRoom).clamp(
        300.0,
        483.0 - _headerRoom,
      );

  /// What the header row adds above the Spotlight: 68 px (the 48 px
  /// profile button, 10 px above and below) and the 2 px gap under it, less
  /// the 8 px gap the card kept before.
  static const _headerRoom = 62.0;

  Widget _featuredCarousel(List<MediaItem> items) {
    final height = _spotlightHeight(context);
    // The chosen animation (Settings › Appearance), or Minimal Motion when
    // the system asks for reduced motion.
    final style = SpotlightDeck.styleFor(context, _spotlightMotion.value);
    return Column(
      children: [
        // Above the cards, not over them: the header stays put while the
        // cards turn, scale and lift, whichever animation is chosen.
        _brandHeader(),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 2, 14, 0),
          child: Column(
            children: [
              SizedBox(
                height: height,
                child: SpotlightDeck(
                  controller: _spotlightControllerFor(style),
                  style: style,
                  itemCount: items.length > 1 ? null : items.length,
                  onPageChanged: _onSpotlightPageChanged,
                  // A swipe starts the wait for the next turn again, so it
                  // never moves on just after the person moved it.
                  onUserScroll: _startSpotlightTimer,
                  itemBuilder: (context, page) => _featured(
                    items[page % items.length],
                    imageCacheHeight:
                        (height * MediaQuery.devicePixelRatioOf(context))
                            .round(),
                  ),
                  foregroundBuilder: (context, page) => _featuredWords(
                    items[page % items.length],
                    // At its shortest the title and actions take the space
                    // (the header no longer takes the card's top).
                    showDescription: height >= 340 - _headerRoom,
                  ),
                ),
              ),
              if (items.length > 1) ...[
                const SizedBox(height: 12),
                ValueListenableBuilder<int>(
                  valueListenable: _spotlightPageValue,
                  builder: (context, page, _) => Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (var index = 0; index < items.length; index++)
                        AnimatedContainer(
                          duration: AppMotion.resolve(context, AppMotion.hover),
                          curve: AppMotion.enter,
                          width: index == page % items.length ? 16 : 5,
                          height: 5,
                          margin: const EdgeInsets.symmetric(horizontal: 3),
                          decoration: BoxDecoration(
                            color: index == page % items.length
                                ? GlassTheme.primary
                                : GlassTheme.onArtworkQuiet,
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// A Spotlight card's body: its artwork and scrim, which the Spotlight
  /// animation turns, scales and lifts.
  Widget _featured(MediaItem item, {required int imageCacheHeight}) =>
      ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (item.background.isNotEmpty)
              // Zoomed by the Spotlight animation as the card comes into focus;
              // the same decoded image throughout.
              SpotlightZoom(
                child: ArtworkImage.network(
                  item.background,
                  fit: BoxFit.cover,
                  cacheHeight: imageCacheHeight,
                  errorBuilder: (_, _, _) =>
                      ColoredBox(color: GlassTheme.elevatedSurface),
                ),
              )
            else
              ColoredBox(color: GlassTheme.elevatedSurface),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x77000000),
                    Color(0x26000000),
                    Color(0x00000000),
                    GlassTheme.artworkScrim.withValues(alpha: .851),
                    // The page colour in dark themes; a light theme keeps the
                    // foot dark so the white title and buttons still read.
                    GlassTheme.artworkScrim,
                  ],
                  stops: [0, .2, .46, .82, 1],
                ),
              ),
            ),
          ],
        ),
      );

  /// A Spotlight card's words and controls, drawn flat over its artwork
  /// (SpotlightDeck.foregroundBuilder): they follow the card but never scale
  /// or turn with it, so the text is never redrawn at a new size each frame.
  Widget _featuredWords(
    MediaItem item, {
    bool showDescription = true,
  }) => Padding(
    padding: const EdgeInsets.fromLTRB(21, 0, 21, 22),
    child: Align(
      alignment: Alignment.bottomLeft,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        // Each line appears as the card comes into focus, in order
        // (SpotlightReveal; together unless the animation staggers them).
        children: [
          SpotlightReveal(
            order: 0,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              // Dark glass with the brighter accent, as on the details page,
              // so the label keeps its contrast on any artwork: it sits
              // where the shade is clear, and at .8 every accent keeps
              // 4.5:1 even over white (at .38 it fell to about 1:1).
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: .8),
                borderRadius: BorderRadius.circular(30),
                border: Border.all(
                  color: GlassTheme.primary.withValues(alpha: .45),
                ),
              ),
              // The emblem heads Reelish's own picks, as on Windows; the
              // words already say Reelish to a screen reader.
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const ExcludeSemantics(child: ReelishMark(height: 11)),
                  const SizedBox(width: 6),
                  // Wraps on a narrow phone with large text, as it did
                  // before the emblem joined it.
                  Flexible(
                    child: Text(
                      'REELISH SPOTLIGHT',
                      style: TextStyle(
                        color: GlassTheme.coralBright,
                        fontSize: AppTextSize.micro,
                        letterSpacing: 1.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 11),
          SpotlightReveal(
            order: 1,
            child: Text(
              item.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              // Not the page text, which is dark on a light theme.
              style: TextStyle(
                color: GlassTheme.onArtwork,
                fontSize: 35,
                height: 1.02,
                fontWeight: FontWeight.w900,
                letterSpacing: -1.1,
              ),
            ),
          ),
          const SizedBox(height: 8),
          // The rating as on the cards and the other interfaces: the
          // theme star, then the score.
          SpotlightReveal(
            order: 2,
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: [
                      item.year,
                      item.type == 'series' ? 'Series' : 'Movie',
                    ].where((value) => value.isNotEmpty).join('  ·  '),
                  ),
                  if (item.rating.isNotEmpty) ...[
                    const TextSpan(text: '  ·  '),
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: Icon(
                        ReelishIcons.starFilled,
                        size: 15,
                        color: GlassTheme.primary,
                      ),
                    ),
                    TextSpan(text: ' ${item.rating}'),
                  ],
                ],
              ),
              style: TextStyle(
                color: GlassTheme.onArtworkMuted,
                fontSize: AppTextSize.body,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (showDescription && item.description.isNotEmpty) ...[
            const SizedBox(height: 8),
            SpotlightReveal(
              order: 3,
              child: Text(
                item.description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: GlassTheme.onArtworkMuted,
                  height: 1.35,
                  fontSize: AppTextSize.bodySmall,
                ),
              ),
            ),
          ],
          const SizedBox(height: 15),
          // On a narrow phone, or with "In My list" or large text, the
          // two buttons shrink to fit instead of overflowing.
          SpotlightReveal(
            order: 4,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                children: [
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: GlassTheme.primary,
                      foregroundColor: GlassTheme.background,
                      shape: const StadiumBorder(),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 22,
                        vertical: 15,
                      ),
                    ),
                    onPressed: () => _showDetails(item),
                    icon: const Icon(ReelishIcons.info),
                    label: const Text(
                      'Details',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                  const SizedBox(width: 10),
                  // As on the details page, it says when the title is
                  // already saved.
                  Builder(
                    builder: (context) {
                      final saved = _favoriteKeys.contains(_favoriteKey(item));
                      return OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: saved
                              ? GlassTheme.primary
                              : GlassTheme.onArtwork,
                          shape: const StadiumBorder(),
                          side: BorderSide(
                            color: saved
                                ? GlassTheme.primary.withValues(alpha: .55)
                                : GlassTheme.onArtworkQuiet,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 19,
                            vertical: 15,
                          ),
                        ),
                        onPressed: () => _toggleFavoriteAndSay(item),
                        icon: Icon(
                          saved ? ReelishIcons.check : ReelishIcons.add,
                          size: 19,
                        ),
                        label: Text(saved ? 'On My list' : 'My list'),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );

  /// Why the TV catalog is empty, once both rows have failed; null while
  /// either has titles or is still loading.
  String? get _tvCatalogError {
    final feeds = [_movies, _series];
    if (feeds.any(
      (feed) =>
          feed.state.items.isNotEmpty ||
          feed.state.status == PagedFeedStatus.idle ||
          feed.state.status == PagedFeedStatus.loading,
    )) {
      return null;
    }
    final error = feeds.map((feed) => feed.state.error).nonNulls.firstOrNull;
    return error == null ? null : _catalogFailureMessage(error);
  }

  /// Back to the Spotlight and chips, in one step when motion is reduced.
  void _scrollHomeToTop() {
    if (!_homeScrollController.hasClients) return;
    final duration = AppMotion.resolve(context, AppMotion.emphasized);
    if (duration == Duration.zero) {
      _homeScrollController.jumpTo(0);
    } else {
      unawaited(
        _homeScrollController.animateTo(
          0,
          duration: duration,
          curve: AppMotion.move,
        ),
      );
    }
  }

  /// Phone: the Plugins page over the current one, from Settings or from a
  /// Play that found nothing to play.
  void _openPluginsPage(BuildContext from) => unawaited(
    Navigator.push(
      from,
      AppPageRoute<void>(
        context: from,
        builder: (pageContext) => Scaffold(
          backgroundColor: GlassTheme.background,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            scrolledUnderElevation: 0,
            leading: IconButton(
              tooltip: 'Back',
              icon: const Icon(ReelishIcons.back),
              onPressed: () => Navigator.of(pageContext).pop(),
            ),
          ),
          body: PluginsScreen(
            pluginService: _providerPlugins,
            stremioAddons: _services.stremioAddons,
            pluginLibrary: _pluginLibrary,
          ),
        ),
      ),
    ),
  );

  /// Phone: opens a dock tab, refreshing what it shows. Home, tapped while
  /// on Home, returns to its top.
  void _selectTab(int value) {
    if (value == 0 && _tab == 0) _scrollHomeToTop();
    setState(() {
      _tab = value;
      if (value == _libraryTab) _libraryRefreshToken++;
      if (value == _togetherTab) _togetherOpened = true;
    });
    AnalyticsService.instance.logScreen(
      const ['home', 'library', 'together', 'settings'][value.clamp(0, 3)],
    );
    if (value == _libraryTab) {
      unawaited(_loadHistory());
    }
    if (value == 0) {
      unawaited(_loadFavorites());
      _revalidateStaleFeeds();
    }
  }

  /// Phone: the Profile page, over Home; its counts close it and open the
  /// Library tab.
  void _openProfile(BuildContext from) => unawaited(
    Navigator.push(
      from,
      AppPageRoute<void>(
        context: from,
        builder: (pageContext) => Scaffold(
          backgroundColor: GlassTheme.background,
          body: ProfileScreen(
            appearance: widget.accentSettings,
            storage: _storage,
            onBack: () => Navigator.of(pageContext).pop(),
            onOpenLibrary: () {
              Navigator.of(pageContext).pop();
              _selectTab(_libraryTab);
            },
          ),
        ),
      ),
    ),
  );

  /// The same refreshes the mobile dock runs when a tab opens.
  void _onTvDestinationChanged(TvDestination destination) {
    AnalyticsService.instance.logScreen(destination.name);
    setState(() {
      _tvDestination = destination;
      if (destination == TvDestination.library ||
          destination == TvDestination.profile) {
        _libraryRefreshToken++;
      }
    });
    if (destination == TvDestination.library) unawaited(_loadHistory());
    if (destination == TvDestination.home) {
      unawaited(_loadFavorites());
      _revalidateStaleFeeds();
    }
  }

  /// The TV interface: the same catalog, storage, plugins and play flow as
  /// mobile, presented for a remote. See [TvHomeShell].
  Widget _buildTv(
    List<({String id, String name, String repository})> availablePlugins,
  ) {
    final catalog = TvCatalog(
      tmdb: _tmdb,
      movies: _movies,
      series: _series,
      releases: _releases,
      top10: _top10,
      spotlight: _spotlightItems,
      continueWatching: _continueWatching,
      catalogSettled: _catalogSettled,
      resumeFraction: (item) => _resumeSummary(item).fraction,
      favoriteKeys: _favoriteKeys,
      hasSources: _sources.hasSources,
      catalogError: _tvCatalogError,
      discovery: _discovery,
      showGenrePrompt: _showGenrePrompt,
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        TvHomeShell(
          destination: _tvDestination,
          onDestinationChanged: _onTvDestinationChanged,
          pageBuilder: (context, destination) => switch (destination) {
            TvDestination.home => TvHomePage(
              catalog: catalog,
              onOpen: _showDetails,
              onRetry: () => unawaited(_reloadActiveFeed()),
              onAddSource: () =>
                  ProviderInstallerModal.show(context, _providerPlugins),
              onJoinParty: _openJoinParty,
              onChooseGenres: () => unawaited(_openGenreStep()),
            ),
            TvDestination.movies => TvCatalogPage(
              title: 'Movies',
              feed: _movies,
              onOpen: _showDetails,
              isFavorite: catalog.isFavorite,
            ),
            TvDestination.series => TvCatalogPage(
              title: 'Series',
              feed: _series,
              onOpen: _showDetails,
              isFavorite: catalog.isFavorite,
            ),
            TvDestination.search => UniversalSearchView(
              search: _universalSearch,
              availability: _sourceAvailability,
              onOpenTitle: (item) => unawaited(_showDetails(item)),
              // The rail keeps focus; Right moves into the search field.
              autofocus: false,
            ),
            TvDestination.library => TvLibraryPage(
              storage: _storage,
              onOpen: _showDetails,
              refreshToken: _libraryRefreshToken,
            ),
            // Two columns from 720 dp, so wider than the single-column pages.
            TvDestination.together => const TvReadableWidth(
              maxWidth: 1100,
              child: TogetherScreen(),
            ),
            TvDestination.plugins => TvReadableWidth(
              maxWidth: 900,
              child: PluginsScreen(
                pluginService: _providerPlugins,
                stremioAddons: _services.stremioAddons,
                pluginLibrary: _pluginLibrary,
              ),
            ),
            TvDestination.settings => SettingsScreen(
              accentSettings: widget.accentSettings,
              onAppearanceSettings: () => unawaited(_openAppearanceSettings()),
              onPlaybackSettings: () =>
                  unawaited(_openPlaybackSettings(availablePlugins)),
            ),
            TvDestination.profile => TvReadableWidth(
              maxWidth: 900,
              child: ProfileScreen(
                appearance: widget.accentSettings,
                storage: _storage,
                refreshToken: _libraryRefreshToken,
                onOpenLibrary: () =>
                    _onTvDestinationChanged(TvDestination.library),
              ),
            ),
          },
        ),
        if (_resolvingStreams) _resolvingOverlay(),
      ],
    );
  }

  /// Continue watching on Windows Home: a movie plays on from its saved
  /// position; a series plays on in the episode watched last, or the next
  /// one once that is finished. A series with neither known opens the
  /// episode list there instead, as Play does.
  Future<void> _resumeTitle(MediaItem item) async {
    if (item.type != 'series') return _openItem(item);
    var progress = SeriesProgress.empty;
    try {
      progress = await _storage.seriesProgress(item);
    } catch (_) {}
    if (!mounted) return;
    final target = progress.continueAt;
    if (target == null) return _openItem(item);
    return _openItem(
      item,
      selectedSeason: target.season,
      selectedEpisode: target.episode,
    );
  }

  /// The Windows interface: the same catalog, storage, plugins and play
  /// flow, in a desktop layout with the TV-style sidebar. See [DesktopShell].
  Widget _buildDesktop(
    List<({String id, String name, String repository})> availablePlugins,
  ) {
    final catalog = TvCatalog(
      tmdb: _tmdb,
      movies: _movies,
      series: _series,
      releases: _releases,
      top10: _top10,
      spotlight: _spotlightItems,
      continueWatching: _continueWatching,
      catalogSettled: _catalogSettled,
      resumeFraction: (item) => _resumeSummary(item).fraction,
      favoriteKeys: _favoriteKeys,
      hasSources: _sources.hasSources,
      catalogError: _tvCatalogError,
      discovery: _discovery,
      showGenrePrompt: _showGenrePrompt,
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        DesktopShell(
          destination: _tvDestination,
          onDestinationChanged: _onTvDestinationChanged,
          pageBuilder: (context, destination) => switch (destination) {
            TvDestination.home => DesktopHomePage(
              catalog: catalog,
              continueWatching: DesktopResumeShelf(
                items: _continueWatching,
                summaryOf: _resumeSummary,
                onResume: (item) => unawaited(_resumeTitle(item)),
                onDetails: (item) => unawaited(_showDetails(item)),
                onSeeAll: () => _onTvDestinationChanged(TvDestination.library),
              ),
              onOpen: _showDetails,
              // A series needs an episode first, so Play opens its page.
              onPlay: (item) => item.type == 'series'
                  ? unawaited(_showDetails(item))
                  : unawaited(_openItem(item)),
              onToggleFavorite: _toggleFavorite,
              onRetry: () => unawaited(_reloadActiveFeed()),
              onAddSource: () =>
                  ProviderInstallerModal.show(context, _providerPlugins),
              onJoinParty: _openJoinParty,
              onChooseGenres: () => unawaited(_openGenreStep()),
              onDismissGenres: () => unawaited(_discovery.skipOnboarding()),
            ),
            TvDestination.movies => DesktopCatalogPage(
              title: 'Movies',
              subtitle: 'New and noteworthy films.',
              feed: _movies,
              onOpen: _showDetails,
              isFavorite: catalog.isFavorite,
              onToggleFavorite: _toggleFavorite,
            ),
            TvDestination.series => DesktopCatalogPage(
              title: 'Series',
              subtitle: 'Shows worth the queue.',
              feed: _series,
              onOpen: _showDetails,
              isFavorite: catalog.isFavorite,
              onToggleFavorite: _toggleFavorite,
            ),
            TvDestination.search => UniversalSearchView(
              search: _universalSearch,
              availability: _sourceAvailability,
              onOpenTitle: (item) => unawaited(_showDetails(item)),
            ),
            TvDestination.library => DesktopLibraryPage(
              storage: _storage,
              onOpen: _showDetails,
              refreshToken: _libraryRefreshToken,
              onToggleFavorite: _toggleFavorite,
              onHistoryChanged: () => unawaited(_loadHistory()),
            ),
            // Two columns, on the same left edge as the other pages.
            TvDestination.together => _desktopColumn(
              maxWidth: 1100,
              // TogetherScreen pads its own sides by AppSpace.md.
              inset: DesktopMetrics.pagePadding - AppSpace.md,
              child: const TogetherScreen(),
            ),
            TvDestination.plugins => DesktopPluginsPage(
              pluginService: _providerPlugins,
              stremioAddons: _services.stremioAddons,
              pluginLibrary: _pluginLibrary,
            ),
            TvDestination.settings => DesktopSettingsPage(
              accentSettings: widget.accentSettings,
              playbackSettings: _playbackSettings,
              plugins: availablePlugins,
            ),
            // A readable column, on the same left edge as the other pages.
            TvDestination.profile => _desktopColumn(
              // ProfileScreen is a SettingsPage: its readable width (820),
              // so it does not centre itself again, and its side padding.
              maxWidth: 820,
              inset: DesktopMetrics.pagePadding - SettingsMetrics.horizontal,
              child: ProfileScreen(
                appearance: widget.accentSettings,
                storage: _storage,
                refreshToken: _libraryRefreshToken,
                onOpenLibrary: () =>
                    _onTvDestinationChanged(TvDestination.library),
              ),
            ),
          },
        ),
        if (_resolvingStreams) _resolvingOverlay(),
      ],
    );
  }

  /// A Windows page narrower than the window, top left, its text on the
  /// same left edge as the full-width pages: [inset] plus the page's own
  /// side padding makes [DesktopMetrics.pagePadding].
  Widget _desktopColumn({
    required double maxWidth,
    required double inset,
    required Widget child,
  }) => Align(
    alignment: Alignment.topLeft,
    child: Padding(
      padding: EdgeInsets.only(left: inset),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    ),
  );

  Widget _resolvingOverlay() {
    final resolving = _resolving;
    if (DeviceCapabilities.isDesktop && resolving != null) {
      return DesktopProviderSearch(
        title: resolving.title,
        season: resolving.season,
        episode: resolving.episode,
        onCancel: resolving.cancel,
      );
    }
    return _plainResolvingOverlay();
  }

  // On TV and Windows the shell's Stack has no Material above it, so its
  // text would get Flutter's missing-Material underline without one.
  Widget _plainResolvingOverlay() => Material(
    type: MaterialType.transparency,
    child: ColoredBox(
      color: Colors.black.withValues(alpha: 0.72),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: GlassTheme.primary),
            const SizedBox(height: 16),
            Text(
              'Searching providers…',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              'This can take a moment while sources are checked.',
              style: TextStyle(
                color: GlassTheme.muted,
                fontSize: DeviceCapabilities.isTv
                    ? AppTextSize.body
                    : AppTextSize.label,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final availablePlugins = [
      for (final repository in _providerPlugins.repositories)
        for (final plugin in repository.plugins)
          (
            id: '${repository.url}|${plugin.id}',
            name: plugin.name,
            repository: repository.name,
          ),
      for (final addon in _services.stremioAddons.addons)
        (
          id: addon.sourceId,
          name: addon.displayName,
          repository: 'Stremio add-on',
        ),
    ];
    if (DeviceCapabilities.isDesktop) return _buildDesktop(availablePlugins);
    if (DeviceCapabilities.isTv) return _buildTv(availablePlugins);
    final pages = [
      TabPageTransition(active: _tab == 0, child: _home()),
      TabPageTransition(
        active: _tab == _libraryTab,
        child: LibraryScreen(
          storage: _storage,
          onPlay: _showDetails,
          refreshToken: _libraryRefreshToken,
          onBrowse: () => _selectTab(0),
          onHistoryChanged: () => unawaited(_loadHistory()),
          onFavoritesChanged: () => unawaited(_loadFavorites()),
        ),
      ),
      TabPageTransition(
        active: _tab == _togetherTab,
        // Built when first opened: Friends loads from the network.
        child: _tab == _togetherTab || _togetherOpened
            ? const TogetherScreen(
                bottomClearance: SettingsMetrics.dockClearance,
              )
            : const SizedBox.shrink(),
      ),
      TabPageTransition(
        active: _tab == 3,
        // Phone dock tab only: a centred column on a tablet.
        child: PhoneReadableWidth(
          child: Builder(
            builder: (settingsContext) => SettingsScreen(
              accentSettings: widget.accentSettings,
              onAppearanceSettings: () => unawaited(_openAppearanceSettings()),
              onPlaybackSettings: () =>
                  unawaited(_openPlaybackSettings(availablePlugins)),
              onPlugins: () => _openPluginsPage(settingsContext),
            ),
          ),
        ),
      ),
    ];
    return PopScope(
      // Back leaves another tab for Home and returns from Movies, Series or
      // Trending to For you before it leaves the app.
      canPop: _tab == 0 && _category == 'For you',
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_tab != 0) {
          _selectTab(0);
        } else {
          setState(() => _category = 'For you');
          _scrollHomeToTop();
        }
      },
      child: Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: [
            // The theme's soft light, behind everything.
            const AmbientBackdrop(),
            SafeArea(
              bottom: false,
              child: IndexedStack(index: _tab, children: pages),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: RepaintBoundary(
                child: TogetherUpdates(
                  builder: (context, count) => SoftGlassDock(
                    selectedIndex: _tab,
                    onSelected: _selectTab,
                    togetherCount: count,
                  ),
                ),
              ),
            ),
            if (_resolvingStreams) _resolvingOverlay(),
          ],
        ),
      ),
    );
  }
}

/// A Home row's title.
class _RowHeading extends StatelessWidget {
  const _RowHeading(this.title);

  final String title;

  @override
  Widget build(BuildContext context) => Text(
    title,
    style: AppType.title.copyWith(
      fontWeight: FontWeight.w800,
      letterSpacing: -.35,
    ),
  );
}

/// The Reelish emblem on its own, in its own colours: part of the bar rather
/// than an app tile floating on it. Read out as "Reelish".
class _HeaderMark extends StatelessWidget {
  const _HeaderMark();

  @override
  Widget build(BuildContext context) {
    const mark = ReelishMark(height: 28);
    // Its cream squares would vanish on a light theme's ivory page: there it
    // takes the page ink, shapes intact.
    if (!GlassTheme.isLight) return mark;
    return ColorFiltered(
      colorFilter: ColorFilter.mode(GlassTheme.textPrimary, BlendMode.srcIn),
      child: mark,
    );
  }
}

/// Join a watch party (a labelled pill, quieter) and Search (a circle, the
/// main action, at full contrast): two pieces of the dock's glass, as tall
/// as the profile ring beside them and spaced as it is.
class _HeaderActions extends StatelessWidget {
  const _HeaderActions({required this.onJoinParty, required this.onSearch});

  final VoidCallback onJoinParty;
  final VoidCallback onSearch;

  static const height = 44.0;

  /// The space between the pill, the circle and the profile ring.
  static const gap = 8.0;

  /// The dock's glass: a top-lit body, a curved sheen, an inner rim and a
  /// lit edge, over one small backdrop blur.
  static Widget _glass(Widget child) => LiquidGlass(
    quality: LiquidGlassQuality.balanced,
    blurSigma: 9,
    opacity: .82,
    borderRadius: height / 2,
    elevation: .8,
    child: SizedBox(height: height, child: child),
  );

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: _glass(
          TextButton.icon(
            onPressed: onJoinParty,
            style: TextButton.styleFrom(
              minimumSize: const Size(48, height),
              fixedSize: const Size.fromHeight(height),
              // An even pill: the label sits as far from the end as the
              // icon does from the start.
              padding: const EdgeInsets.symmetric(horizontal: 16),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              foregroundColor: GlassTheme.muted,
              shape: const StadiumBorder(),
            ),
            icon: const Icon(ReelishIcons.people, size: 20),
            label: const Text(
              'Join party',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSize.label,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
      const SizedBox(width: gap),
      SizedBox(
        width: height,
        child: _glass(
          IconButton(
            tooltip: 'Search',
            onPressed: onSearch,
            style: IconButton.styleFrom(
              fixedSize: const Size.square(height),
              minimumSize: const Size.square(height),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              foregroundColor: GlassTheme.textPrimary,
              shape: const CircleBorder(),
            ),
            icon: const Icon(ReelishIcons.search, size: 20),
          ),
        ),
      ),
    ],
  );
}
