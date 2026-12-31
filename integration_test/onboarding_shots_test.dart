// Draws the screens of a new viewer's first session, on the phone layout in
// the real engine with the app's own fonts and the Living Room
// theme, and saves each as a picture for the Getting Started guide
// (docs/marketing/getting-started-poster):
//
//   flutter test integration_test/onboarding_shots_test.dart -d windows \
//     --dart-define=SAVE_SHOTS=<folder> \
//     --dart-define=SHOT_ART=<folder with the sample artwork>
//
// Nothing is faked but the network: TMDB answers with Blender Foundation open
// movies (CC BY artwork, served from SHOT_ART instead of image.tmdb.org) and
// the Reelish API with a signed-in test account. Files go to a temporary
// folder, so the viewer's own Reelish data on this PC is never read or
// written.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:onfeed/src/account/account_api.dart';
import 'package:onfeed/src/account/account_controller.dart';
import 'package:onfeed/src/account/session_store.dart';
import 'package:onfeed/src/models/app_update.dart';
import 'package:onfeed/src/models/media_item.dart';
import 'package:onfeed/src/models/stream_source.dart';
import 'package:onfeed/src/platform/device_capabilities.dart';
import 'package:onfeed/src/screens/first_run_consent_screen.dart';
import 'package:onfeed/src/screens/home_screen.dart';
import 'package:onfeed/src/screens/player_screen.dart';
import 'package:onfeed/src/screens/sign_in_screen.dart';
import 'package:onfeed/src/services/accent_settings_controller.dart';
import 'package:onfeed/src/services/network_target_policy.dart';
import 'package:onfeed/src/services/playback_settings_controller.dart';
import 'package:onfeed/src/services/storage_service.dart';
import 'package:onfeed/src/services/tmdb_response_cache.dart';
import 'package:onfeed/src/services/tmdb_service.dart';
import 'package:onfeed/src/theme/glass_theme.dart';
import 'package:onfeed/src/widgets/artwork_image.dart';
import 'package:onfeed/src/widgets/soft_glass_dock.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _shots = String.fromEnvironment('SAVE_SHOTS');
const _art = String.fromEnvironment('SHOT_ART');

/// A public test clip of Big Buck Bunny (CC BY 3.0), as the Windows player
/// tests use.
const _clip =
    'https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/720/'
    'Big_Buck_Bunny_720_10s_5MB.mp4';
const _clip360 =
    'https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/360/'
    'Big_Buck_Bunny_360_10s_1MB.mp4';

/// Blender Foundation open movies, as TMDB would list them. Artwork names
/// are files in [_art].
const _titles = <Map<String, Object?>>[
  {
    'id': 564231,
    'title': 'Spring',
    'release_date': '2019-04-04',
    'runtime': 8,
    'overview':
        'A shepherd girl and her dog face ancient spirits in order to '
        'continue the cycle of life.',
    'poster_path': '/spring_poster.jpg',
    'backdrop_path': '/spring_backdrop.png',
    'genre_ids': [16, 14],
  },
  {
    'id': 10378,
    'title': 'Big Buck Bunny',
    'release_date': '2008-05-30',
    'runtime': 10,
    'overview':
        'A large and lovable rabbit deals with three tiny bullies, led by a '
        'flying squirrel, who are determined to squelch his happiness.',
    'poster_path': '/bbb_poster.jpg',
    'backdrop_path': '/bbb_still.png',
    'genre_ids': [16, 35],
  },
  {
    'id': 885110,
    'title': 'Sprite Fright',
    'release_date': '2021-10-29',
    'runtime': 29,
    'overview':
        'A group of rowdy teenagers on a trip to the woods meet the tiny, '
        'mushroom-like sprites who live there.',
    'poster_path': '/sprite_poster.jpg',
    'backdrop_path': '/sprite_poster.jpg',
    'genre_ids': [16, 27, 35],
  },
  {
    'id': 45745,
    'title': 'Sintel',
    'release_date': '2010-09-27',
    'runtime': 15,
    'overview':
        'A lonely young woman, Sintel, helps and befriends a dragon, whom '
        'she calls Scales. When he is kidnapped, she sets out to find him.',
    'poster_path': '/sintel_poster.jpg',
    'backdrop_path': '/sintel_poster.jpg',
    'genre_ids': [16, 14],
  },
  {
    'id': 1042150,
    'title': 'Charge',
    'release_date': '2022-11-22',
    'overview':
        'A short action film from Blender Studio, set in a dystopian world '
        'where energy is scarce.',
    'poster_path': '/charge_poster.jpg',
    'backdrop_path': '/charge_backdrop.jpg',
    'genre_ids': [16, 28, 878],
  },
  {
    'id': 358332,
    'title': 'Cosmos Laundromat',
    'release_date': '2015-08-10',
    'runtime': 12,
    'overview':
        'On a desolate island, a suicidal sheep named Franck meets his fate '
        'in a quirky salesman, who offers him the gift of a lifetime.',
    'poster_path': '/cosmos_poster.jpg',
    'backdrop_path': '/cosmos_backdrop.jpg',
    'genre_ids': [16, 878],
  },
  {
    'id': 133701,
    'title': 'Tears of Steel',
    'release_date': '2012-09-26',
    'runtime': 12,
    'overview':
        'In an apocalyptic future, a group of soldiers and scientists takes '
        'refuge in Amsterdam to try to stop an army of robots.',
    'poster_path': '/tos_poster.png',
    'backdrop_path': '/tos_poster.png',
    'genre_ids': [878, 28],
  },
];

/// TMDB's movie genres.
const _genreNames = {
  28: 'Action',
  12: 'Adventure',
  16: 'Animation',
  35: 'Comedy',
  80: 'Crime',
  99: 'Documentary',
  18: 'Drama',
  10751: 'Family',
  14: 'Fantasy',
  36: 'History',
  27: 'Horror',
  10402: 'Music',
  9648: 'Mystery',
  10749: 'Romance',
  878: 'Science Fiction',
  10770: 'TV Movie',
  53: 'Thriller',
  10752: 'War',
  37: 'Western',
};

/// TMDB's series genres.
const _seriesGenreNames = {
  10759: 'Action & Adventure',
  16: 'Animation',
  35: 'Comedy',
  80: 'Crime',
  99: 'Documentary',
  18: 'Drama',
  10751: 'Family',
  10762: 'Kids',
  9648: 'Mystery',
  10763: 'News',
  10764: 'Reality',
  10765: 'Sci-Fi & Fantasy',
  10766: 'Soap',
  10767: 'Talk',
  10768: 'War & Politics',
  37: 'Western',
};

Map<String, Object?> _listItem(Map<String, Object?> title) => {
  ...title,
  'media_type': 'movie',
  // No votes or rating: the sample shows no numbers TMDB did not give.
  'vote_count': 0,
  'popularity': 50,
  'original_language': 'en',
};

http.Response _json(Object? body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

/// TMDB, answering every list with the open movies.
Future<http.Response> _tmdb(http.Request request) async {
  final path = request.url.path.replaceFirst('/3', '');
  if (path.startsWith('/genre/')) {
    final names = path.contains('/tv') ? _seriesGenreNames : _genreNames;
    return _json({
      'genres': [
        for (final entry in names.entries)
          {'id': entry.key, 'name': entry.value},
      ],
    });
  }
  // Search finds the titles whose name contains the query.
  if (path.startsWith('/search/')) {
    final query = (request.url.queryParameters['query'] ?? '').toLowerCase();
    return _json({
      'page': 1,
      'total_pages': 1,
      'results': [
        for (final t in _titles)
          if (query.isNotEmpty && '${t['title']}'.toLowerCase().contains(query))
            _listItem(t),
      ],
    });
  }
  final details = RegExp(r'^/movie/(\d+)$').firstMatch(path);
  if (details != null) {
    final id = int.parse(details.group(1)!);
    final title = _titles.firstWhere(
      (t) => t['id'] == id,
      orElse: () => _titles.first,
    );
    return _json({
      ..._listItem(title),
      'genres': [
        for (final g in title['genre_ids']! as List)
          {'id': g, 'name': _genreNames[g]},
      ],
      'status': 'Released',
      'tagline': '',
      'credits': {'cast': [], 'crew': []},
      'external_ids': {},
    });
  }
  if (path.endsWith('/images')) return _json({'logos': []});
  if (path.endsWith('/release_dates')) return _json({'results': []});
  // Series rows stay empty: the sample catalog is movies.
  if (path.contains('/tv')) {
    return _json({'page': 1, 'total_pages': 1, 'results': []});
  }
  return _json({
    'page': 1,
    'total_pages': 1,
    'results': [for (final t in _titles) _listItem(t)],
  });
}

/// The Reelish API: a signed-in account with nothing else set up.
Future<http.Response> _api(http.Request request) async => _json({
  'error': {'code': 'not_found', 'message': 'Not found.'},
}, 404);

int _now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

AccountController _account({required bool signedIn}) => AccountController(
  api: AccountApi(
    baseUrl: Uri.parse('https://api.reelish.test'),
    client: MockClient(_api),
  ),
  store: MemorySessionStore(
    signedIn
        ? StoredSession(
            sessionId: 'session',
            accessToken: 'access',
            accessExpiresAt: _now() + 3600,
            refreshToken: 'refresh',
            refreshExpiresAt: _now() + 86400,
            userId: 'user-1',
            username: 'alex',
          )
        : null,
  ),
);

/// Serves the sample artwork for image.tmdb.org addresses.
class _LocalArtwork extends FileService {
  @override
  Future<FileServiceResponse> get(
    String url, {
    Map<String, String>? headers,
  }) async {
    final name = Uri.parse(url).pathSegments.last;
    final file = File('$_art/$name');
    final bytes = await file.exists() ? await file.readAsBytes() : null;
    return _Artwork(bytes ?? Uint8List(0), name);
  }
}

class _Artwork implements FileServiceResponse {
  _Artwork(this.bytes, this.name);
  final Uint8List bytes;
  final String name;
  @override
  Stream<List<int>> get content => Stream.value(bytes);
  @override
  int get contentLength => bytes.length;
  @override
  int get statusCode => bytes.isEmpty ? 404 : 200;
  @override
  DateTime get validTill => DateTime.now().add(const Duration(days: 1));
  @override
  String? get eTag => null;
  @override
  String get fileExtension => name.substring(name.lastIndexOf('.'));
}

/// Keeps every file the app writes in [root].
class _TempPaths extends PathProviderPlatform {
  _TempPaths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationCachePath() async => root;
  @override
  Future<String?> getDownloadsPath() async => root;
}

final _frame = GlobalKey();

Future<void> _settle(WidgetTester tester, {int rounds = 30}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots.isEmpty) return;
  final boundary =
      _frame.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 3);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_shots).create(recursive: true);
    await File('$_shots/$name.png').writeAsBytes(data!.buffer.asUint8List());
  });
  debugPrint('saved $name');
}

Widget _app(Widget home) => MaterialApp(
  title: 'Reelish',
  debugShowCheckedModeBanner: false,
  theme: GlassTheme.dark,
  // A phone's window is black behind the app's own pages.
  builder: (context, child) => RepaintBoundary(
    key: _frame,
    child: ColoredBox(color: Colors.black, child: child),
  ),
  home: home,
);

Future<void> _tapText(WidgetTester tester, String text) async {
  final finder = find.text(text).hitTestable();
  expect(finder, findsWidgets, reason: 'no "$text" on screen');
  await tester.tap(finder.first);
  await _settle(tester, rounds: 20);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AccentSettingsController accent;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('reelish-shots-');
    PathProviderPlatform.instance = _TempPaths(root.path);
    // The guide's pictures are in Living Room; the default is Classic.
    SharedPreferences.setMockInitialValues({
      'onfeed.appearance.theme': 'living_room',
    });
    StorageService.debugResetWrites();
    ArtworkCache.downloader = _LocalArtwork();
    ArtworkCache.debugManager = null;
    // The phone interface.
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    DeviceCapabilities.debugOverride = const DeviceCapabilities(
      isTelevision: false,
      hasTouchscreen: true,
    );
    accent = AccentSettingsController();
    await accent.load();
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    DeviceCapabilities.debugOverride = const DeviceCapabilities();
  });

  void phone(WidgetTester tester, {Size size = const Size(393, 852)}) {
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
  }

  testWidgets('first launch: documents and sign-in', (tester) async {
    phone(tester);
    await tester.pumpWidget(_app(FirstRunConsentScreen(onAccepted: () {})));
    await _settle(tester);
    expect(find.text('Before you start'), findsOneWidget);
    await _shot(tester, '01_before_you_start');

    final account = _account(signedIn: false);
    await tester.runAsync(account.restore);
    await tester.pumpWidget(_app(SignInScreen(account: account)));
    await _settle(tester);
    expect(find.text('Sign in to Reelish'), findsOneWidget);
    await _shot(tester, '02_sign_in');
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Home, Plugins, a title and Play', (tester) async {
    phone(tester);
    AccountController.instance = _account(signedIn: true);
    await tester.runAsync(AccountController.instance.restore);
    final client = MockClient(_tmdb);
    await tester.pumpWidget(
      _app(
        HomeScreen(
          accentSettings: accent,
          tmdbService: TmdbService(
            baseUrl: 'https://api.themoviedb.org/3',
            accessToken: ({bool forceRefresh = false}) async => 'test',
            testClient: client,
            network: NetworkDestinationValidator(
              lookup: (_) async => [InternetAddress('8.8.8.8')],
            ),
            cache: TmdbResponseCache(directory: root),
            wait: (_) async {},
            jitter: () => 0,
          ),
          updateChecker: () async =>
              const UpdateCheckResult(UpdateCheckStatus.upToDate),
        ),
      ),
    );
    await _settle(tester, rounds: 80);
    // Home for a new account: no source yet, and no genres picked.
    await _shot(tester, '03_home_new_account');

    // The genre step, from Home's card (or on its own for some accounts).
    if (find.text('What do you love watching?').evaluate().isEmpty) {
      await _tapText(tester, 'Choose genres');
      await _settle(tester, rounds: 30);
    }
    for (final genre in const [
      'Animation',
      'Comedy',
      'Fantasy',
      'Science fiction',
    ]) {
      final tile = find.text(genre).hitTestable();
      if (tile.evaluate().isNotEmpty) {
        await tester.tap(tile.first);
        await _settle(tester, rounds: 4);
      }
    }
    await _settle(tester);
    await _shot(tester, '04_genres');
    await _tapText(tester, 'Continue');
    await _settle(tester, rounds: 80);

    // Settings › Plugins › Browse the library.
    await tester.tap(
      find.descendant(
        of: find.byType(SoftGlassDock),
        matching: find.text('Settings'),
      ),
    );
    await _settle(tester, rounds: 30);
    await _shot(tester, '07_settings');
    await _tapText(tester, 'Plugins');
    await _settle(tester, rounds: 30);
    await _shot(tester, '08_plugins_empty');
    await _tapText(tester, 'Browse the library');
    await _settle(tester, rounds: 120);
    await _shot(tester, '09_plugin_library');

    // Back to Home, then a title.
    for (var i = 0; i < 2; i++) {
      await tester.binding.handlePopRoute();
      await _settle(tester, rounds: 15);
    }
    await tester.tap(
      find.descendant(
        of: find.byType(SoftGlassDock),
        matching: find.text('Home'),
      ),
    );
    await _settle(tester, rounds: 30);

    // Search for a title and open it. (Home's rows lead with recent
    // releases; search reaches any title, so the sample movies show there.)
    await tester.tap(find.byTooltip('Search').hitTestable().first);
    await _settle(tester, rounds: 20);
    await tester.enterText(find.byType(TextField).first, 'Big Buck Bunny');
    await tester.pump(const Duration(milliseconds: 600));
    await _settle(tester, rounds: 60);
    // The keyboard would cover half a phone; close it as a viewer would.
    FocusManager.instance.primaryFocus?.unfocus();
    await _settle(tester, rounds: 10);
    await _shot(tester, '05_search');
    await tester.tap(find.text('Big Buck Bunny').hitTestable().last);
    await _settle(tester, rounds: 60);
    await _shot(tester, '10_details');

    final play = find.text('Play movie').hitTestable();
    expect(play, findsWidgets);
    await tester.tap(play.first);
    await _settle(tester, rounds: 40);
    await _shot(tester, '11_play_without_source');

    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester, rounds: 5);
    client.close();
    debugDefaultTargetPlatformOverride = null;
  }, timeout: const Timeout(Duration(minutes: 5)));

  testWidgets('the player', (tester) async {
    phone(tester, size: const Size(852, 393));
    // On the Android layout the player tries Media3 first, which has no
    // Windows side; answer its setup call so it fails over to libmpv
    // cleanly, the fallback a phone uses for streams Media3 cannot open.
    tester.binding.defaultBinaryMessenger.setMockMessageHandler(
      'dev.flutter.pigeon.video_player_android.AndroidVideoPlayerApi.initialize',
      (_) async => const StandardMessageCodec().encodeMessage(<Object?>[null]),
    );
    final storage = StorageService();
    await tester.pumpWidget(
      _app(
        PlayerScreen(
          item: const MediaItem(
            id: '10378',
            type: 'movie',
            name: 'Big Buck Bunny',
            year: '2008',
          ),
          source: const StreamSource(name: '720p', url: _clip),
          // Two sources, so the player offers its source list.
          sources: const [
            StreamSource(name: '720p', url: _clip),
            StreamSource(name: '360p', url: _clip360),
          ],
          storage: storage,
          playbackSettings: PlaybackSettingsController(storage: storage),
        ),
      ),
    );
    await _settle(tester, rounds: 160);
    await _shot(tester, '12_player');
    // Controls appear on a tap.
    await tester.tapAt(const Offset(426, 196));
    await _settle(tester, rounds: 10);
    await _shot(tester, '13_player_controls');
    // The source list, from the bottom bar's source chip.
    final chip = find.text('720p').hitTestable();
    if (chip.evaluate().isNotEmpty) {
      await tester.tap(chip.first);
      await _settle(tester, rounds: 20);
      await _shot(tester, '14_player_sources');
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester, rounds: 10);
    debugDefaultTargetPlatformOverride = null;
  }, timeout: const Timeout(Duration(minutes: 3)));
}
