// Stremio stream add-ons: manifests, links, ids, bounded lookups, parsing and
// the lookup shared with provider plugins. Every host here is a stand-in.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:onfeed/src/app/app_services.dart';
import 'package:onfeed/src/models/media_item.dart';
import 'package:onfeed/src/models/provider_plugin.dart';
import 'package:onfeed/src/models/stream_source.dart';
import 'package:onfeed/src/models/stremio_addon.dart';
import 'package:onfeed/src/services/network_target_policy.dart';
import 'package:onfeed/src/services/playback_settings_controller.dart';
import 'package:onfeed/src/services/playback_source_policy.dart';
import 'package:onfeed/src/services/provider_plugin_service.dart';
import 'package:onfeed/src/services/source_lookup_service.dart';
import 'package:onfeed/src/services/source_preparer.dart';
import 'package:onfeed/src/services/stream_discovery.dart';
import 'package:onfeed/src/services/stremio_addon_service.dart';
import 'package:onfeed/src/services/stremio_addon_store.dart';
import 'package:onfeed/src/services/stremio_stream_parser.dart';
import 'package:onfeed/src/services/subtitle_addon_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _hash = '0123456789abcdef0123456789abcdef01234567';
const _movie = MediaItem(id: '278', type: 'movie', name: 'Film');
const _series = MediaItem(id: '1399', type: 'series', name: 'Show');

Map<String, Object?> _manifest({
  String id = 'org.example.streams',
  String name = 'Example',
  Object? resources = const ['stream'],
  Object? types = const ['movie', 'series'],
  Object? idPrefixes = const ['tt'],
  Object? hints,
}) => {
  'id': id,
  'name': name,
  'version': '1.0.0',
  'resources': resources,
  'types': types,
  'idPrefixes': ?idPrefixes,
  'behaviorHints': ?hints,
};

StremioAddon _addon(
  String name, {
  Object? types = const ['movie', 'series'],
  Object? idPrefixes = const ['tt'],
}) => StremioAddon.fromManifest(
  'https://$name.example.com/manifest.json',
  _manifest(id: name, name: name, types: types, idPrefixes: idPrefixes),
);

MemoryStremioAddonStore _saved(List<StremioAddon> addons) =>
    MemoryStremioAddonStore(
      jsonEncode([for (final addon in addons) addon.toJson()]),
    );

/// Private for hosts starting with `private`, public otherwise.
NetworkDestinationValidator _network() => NetworkDestinationValidator(
  lookup: (host) async => [
    InternetAddress(host.startsWith('private') ? '10.0.0.5' : '93.184.216.34'),
  ],
);

StremioAddonService _service(
  Future<http.Response> Function(http.Request request) answer, {
  StremioAddonStore? store,
  Future<String> Function(MediaItem item)? imdb,
  Duration timeout = const Duration(seconds: 5),
  DateTime Function()? clock,
  Future<void> Function(StremioAddon addon)? onInstalled,
}) => StremioAddonService(
  clock: clock,
  onInstalled: onInstalled,
  resolveImdbId: imdb ?? (_) async => 'tt0111161',
  store: store ?? MemoryStremioAddonStore(),
  network: _network(),
  requestTimeout: timeout,
  resolveTimeout: const Duration(milliseconds: 200),
  testClient: MockClient(answer),
);

http.Response _json(Object? body) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), 200);

http.Response _streams(List<Object?> streams) => _json({'streams': streams});

Matcher _says(String text) => throwsA(
  isA<FormatException>().having((e) => e.message, 'message', contains(text)),
);

class _BrokenStore implements StremioAddonStore {
  var writes = 0;
  @override
  Future<String?> read() async => throw StateError('keystore');
  @override
  Future<void> write(String value) async => writes++;
}

/// Provider plugins answering with fixed sources.
class _Providers extends ProviderPluginService {
  _Providers({this.sources = const [], this.gate, this.message}) {
    repositories.add(
      const ProviderRepository(
        url: 'https://example.com/r.json',
        name: 'Repo',
        plugins: [ProviderPlugin(id: 'p', name: 'P', filename: 'p.js')],
      ),
    );
  }

  final List<StreamSource> sources;
  final Future<void>? gate;
  final String? message;

  @override
  Future<List<StreamSource>> streams(
    MediaItem item, {
    int? season,
    int? episode,
    Set<String>? allowedPluginIds,
    bool allowTorrents = true,
    void Function(StreamSource source)? onSource,
    void Function()? onCandidate,
    bool Function()? isCancelled,
    Future<void>? cancelled,
    void Function(String? message)? onMessage,
    void Function({required bool failed, required bool stalled})? onProviderRun,
  }) async {
    await gate;
    sources.forEach(onSource ?? (_) {});
    onMessage?.call(message);
    return sources;
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('manifest', () {
    StremioAddon read(Object? json) =>
        StremioAddon.fromManifest('https://a.example.com/manifest.json', json);

    test('a plain resource uses the manifest’s types and prefixes', () {
      final addon = read(_manifest());
      expect(addon.sourceId, 'stremio:org.example.streams');
      expect(addon.videoIdFor('movie', imdb: 'tt1'), 'tt1');
      expect(addon.videoIdFor('channel', imdb: 'tt1'), isNull);
      expect(
        read(
          _manifest(idPrefixes: ['kitsu:']),
        ).videoIdFor('movie', imdb: 'tt1'),
        isNull,
      );
    });

    test('a resource’s own filters win, and what it omits is inherited', () {
      final own = read(
        _manifest(
          resources: [
            'catalog',
            {
              'name': 'stream',
              'types': ['movie'],
              'idPrefixes': ['tt'],
            },
            {
              'name': 'subtitles',
              'types': ['series'],
            },
          ],
          idPrefixes: ['kitsu:'],
        ),
      );
      expect(own.videoIdFor('movie', imdb: 'tt1'), 'tt1');
      expect(own.videoIdFor('series', imdb: 'tt1:1:1'), isNull);

      final inherits = read(
        _manifest(
          resources: [
            {
              'name': 'stream',
              'types': ['series'],
            },
          ],
          idPrefixes: ['kitsu:'],
        ),
      );
      expect(inherits.videoIdFor('series', imdb: 'tt1:1:1'), isNull);
    });

    test('each of several stream resources keeps its own filters', () {
      final addon = read(
        _manifest(
          resources: [
            {
              'name': 'stream',
              'types': ['movie'],
              'idPrefixes': ['tt'],
            },
            {
              'name': 'stream',
              'types': ['series'],
              'idPrefixes': ['tmdb:'],
            },
          ],
        ),
      );
      expect(addon.videoIdFor('movie', imdb: 'tt1', tmdb: 'tmdb:1'), 'tt1');
      expect(
        addon.videoIdFor('series', imdb: 'tt1:1:2', tmdb: 'tmdb:1:1:2'),
        'tmdb:1:1:2',
      );
    });

    test('a TMDB id goes only to add-ons that declare the prefix', () {
      const tmdb = 'tmdb:1';
      expect(read(_manifest()).videoIdFor('movie', tmdb: tmdb), isNull);
      expect(
        read(_manifest(idPrefixes: null)).videoIdFor('movie', tmdb: tmdb),
        isNull,
      );
      expect(
        read(_manifest(idPrefixes: ['t'])).videoIdFor('movie', tmdb: tmdb),
        isNull,
      );
      expect(
        read(_manifest(idPrefixes: ['tmdb'])).videoIdFor('movie', tmdb: tmdb),
        tmdb,
      );
    });

    test('Stremio’s tv type is live channels, not series', () {
      expect(
        () => read(_manifest(types: ['tv', 'channel'])),
        _says('no movie or series streams'),
      );
    });

    test('refuses invalid manifests with the reason', () {
      expect(() => read('text'), _says('not a Stremio add-on'));
      expect(() => read({'id': 'x'}), _says('lists no resources'));
      expect(
        () => read(_manifest(resources: ['catalog', 'subtitles'])),
        _says('does not provide streams'),
      );
      expect(() => read(_manifest(id: ' ')), _says('missing id'));
      expect(
        () => read(_manifest()..remove('version')),
        _says('missing version'),
      );
      expect(
        () => read(_manifest(hints: {'configurationRequired': true})),
        _says('must be set up first'),
      );
    });

    test('names from a manifest are one short line', () {
      final addon = read(_manifest(name: 'A\n\u0000 B${'x' * 200}'));
      expect(addon.name, startsWith('A Bx'));
      expect(addon.name.length, 80);
    });
  });

  group('links', () {
    test('accepts manifest, base and install links', () {
      for (final (link, url) in [
        ('https://a.com/manifest.json', 'https://a.com/manifest.json'),
        (
          ' stremio://a.com/cfg/manifest.json ',
          'https://a.com/cfg/manifest.json',
        ),
        ('https://a.com/cfg', 'https://a.com/cfg/manifest.json'),
        ('https://a.com/cfg/?k=v#x', 'https://a.com/cfg/manifest.json?k=v'),
      ]) {
        expect(StremioAddon.manifestUrlOf(link), url);
      }
    });

    test('refuses other transports and links, saying why', () {
      for (final (link, why) in [
        ('ipfs://abc/manifest.json', 'IPFS'),
        ('ipns://abc/manifest.json', 'IPFS'),
        ('http://a.com/manifest.json', 'HTTPS'),
        ('https://a.com/stremio/v1', 'old protocol'),
        ('https://a.com/configure', 'setup page'),
        ('https://me:pw@a.com/manifest.json', 'password'),
        ('a.com/manifest.json', 'https://'),
        ('not a link', 'https://'),
      ]) {
        expect(
          () => StremioAddon.manifestUrlOf(link),
          _says(why),
          reason: link,
        );
      }
    });

    test('resource addresses keep the base path, configuration and query', () {
      final addon = StremioAddon.fromManifest(
        'https://a.com/x/quality=1080%7Ckey=ab/manifest.json?token=a%2Fb&u=1',
        _manifest(),
      );
      expect(
        addon.streamUri('series', 'tt0944947:2:3').toString(),
        'https://a.com/x/quality=1080%7Ckey=ab/stream/series/'
        'tt0944947%3A2%3A3.json?token=a%2Fb&u=1',
      );
    });
  });

  group('installing', () {
    test('saves, switches off, removes, and reads it back', () async {
      final store = MemoryStremioAddonStore();
      Future<http.Response> answer(http.Request _) async => _json(_manifest());
      final service = _service(answer, store: store);
      final addon = await service.install(
        'https://a.example.com/k/manifest.json',
      );
      await service.setEnabled(addon, false);

      final reopened = _service(answer, store: store);
      await reopened.load();
      expect(reopened.addons.single.toJson(), {
        ...addon.toJson(),
        'enabled': false,
      });

      await reopened.remove(addon);
      final empty = _service(answer, store: store);
      await empty.load();
      expect(empty.addons, isEmpty);
    });

    test('keeps links out of preferences and leaves subtitle add-ons as they '
        'were', () async {
      final service = _service((_) async => _json(_manifest()));
      await service.install('https://a.example.com/SECRET/manifest.json');
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getKeys(), isEmpty);
      expect(
        (await SubtitleAddonService().addons()).single.name,
        'OpenSubtitles v3',
      );
    });

    test('refuses the same link; another link is another setup', () async {
      var requests = 0;
      final told = <String>[];
      final store = MemoryStremioAddonStore();
      final service = _service(
        (request) async {
          if (!request.url.path.endsWith('manifest.json')) {
            return request.url.path.startsWith('/other')
                ? http.Response('', 500)
                : _streams([
                    {'url': 'https://cdn.example.com/a.mp4'},
                  ]);
          }
          requests++;
          return _json(_manifest());
        },
        store: store,
        onInstalled: (addon) async => told.add(addon.sourceId),
      );
      await service.install('https://a.example.com/manifest.json');
      await expectLater(
        service.install('stremio://a.example.com/manifest.json'),
        _says('already installed'),
      );
      expect(requests, 1);
      final second = await service.install(
        'https://a.example.com/other/manifest.json',
      );
      expect(second.displayName, 'Example (2)');
      expect(told, [
        'stremio:org.example.streams',
        'stremio:org.example.streams#2',
      ]);

      // Each has its own errors, switch and place in the settings.
      final found = <StreamSource>[];
      await service.streams(_movie, onSource: found.add);
      expect(found.single.providerName, 'Example');
      expect(service.errors.keys, [second.sourceId]);
      await service.setEnabled(second, false);
      expect([for (final a in service.addons) a.enabled], [true, false]);

      final reopened = _service((_) async => fail('Asked'), store: store);
      await reopened.load();
      expect(reopened.addons.last.sourceId, second.sourceId);
      await service.remove(service.addons.first);
      expect(service.addons.single.sourceId, second.sourceId);
      // The freed number is used again.
      final again = await service.install(
        'https://a.example.com/manifest.json',
      );
      expect(again.setup, 1);
    });

    test('refreshing takes manifest changes and keeps choices', () async {
      var now = DateTime(2026);
      var requests = 0;
      http.Response answer = _json(_manifest(types: ['movie']));
      final service = _service((_) async {
        requests++;
        return answer;
      }, clock: () => now);
      final addon = await service.install(
        'https://a.example.com/manifest.json',
      );
      await service.setEnabled(addon, false);
      answer = _json(_manifest(name: 'Renamed'));

      // Read less than a day ago.
      now = now.add(const Duration(hours: 23));
      expect(await service.refresh(onlyStale: true), (updated: 0, failed: 0));
      expect(requests, 1);
      now = now.add(const Duration(hours: 2));
      expect(await service.refresh(onlyStale: true), (updated: 1, failed: 0));
      final updated = service.addons.single;
      expect(updated.name, 'Renamed');
      expect(updated.supportsType('series'), isTrue);
      expect(updated.enabled, isFalse);
      expect(updated.sourceId, addon.sourceId);
      expect(await service.refresh(), (updated: 0, failed: 0));

      // Down, no longer usable, or another add-on: the saved copy stays.
      for (final bad in [
        http.Response('', 503),
        _json(_manifest(resources: ['catalog'])),
        _json(_manifest(id: 'other')),
      ]) {
        answer = bad;
        expect(await service.refresh(), (updated: 0, failed: 1));
        expect(service.addons.single.toJson(), {
          ...updated.toJson(),
          'checkedAt': service.addons.single.checkedAt!
              .toUtc()
              .toIso8601String(),
        });
      }
    });

    test('removing an add-on while it refreshes keeps it removed', () async {
      final slow = Completer<http.Response>();
      final service = _service(
        (_) => slow.future,
        store: _saved([_addon('a')]),
      );
      await service.load();
      final refresh = service.refresh();
      await service.remove(service.addons.single);
      slow.complete(_json(_manifest(id: 'a')));
      await refresh;
      expect(service.addons, isEmpty);
    });

    test('a new add-on joins the allowed plugins only when limited', () async {
      final services = AppServices();
      final settings = services.playbackSettings;
      final onInstalled = services.stremioAddons.onInstalled!;
      await onInstalled(_addon('a'));
      expect(settings.value.allowedProviderIds, isNull);
      await settings.update(
        settings.value.copyWith(allowedProviderIds: {'https://r|p'}),
      );
      await onInstalled(_addon('a'));
      expect(settings.value.allowedProviderIds, {'https://r|p', 'stremio:a'});
      final reopened = PlaybackSettingsController();
      await reopened.load();
      expect(reopened.value.allowedProviderIds, contains('stremio:a'));
    });

    test('a bad certificate is told apart from a dropped connection', () async {
      for (final (error, why) in [
        ('CERTIFICATE_VERIFY_FAILED: expired', 'security certificate'),
        ('Connection terminated during handshake', 'could not be reached'),
      ]) {
        await expectLater(
          _service(
            (_) async => throw HandshakeException(error),
          ).install('https://a.example.com/manifest.json'),
          _says(why),
        );
      }
    });

    test('two installs at once keep both', () async {
      final service = _service(
        (request) async => _json(_manifest(id: request.url.host)),
      );
      await Future.wait([
        service.install('https://a.example.com/manifest.json'),
        service.install('https://b.example.com/manifest.json'),
      ]);
      expect(service.addons, hasLength(2));
    });

    test('reports HTTP errors, bad JSON, size and private hosts', () async {
      Future<void> refuses(
        String link,
        String why,
        Future<http.Response> Function(http.Request) answer,
      ) async {
        final service = _service(answer);
        await expectLater(service.install(link), _says(why));
        expect(service.addons, isEmpty);
      }

      const link = 'https://a.example.com/SECRET/manifest.json';
      await refuses(link, 'HTTP 503', (_) async => http.Response('', 503));
      await refuses(
        link,
        'could not read',
        (_) async => http.Response('<html>', 200),
      );
      await refuses(
        link,
        'too large',
        (_) async => http.Response('x' * (1024 * 1024 + 1), 200),
      );
      await refuses(
        'https://private.example.com/manifest.json',
        'not allowed',
        (_) async => fail('A private host was contacted'),
      );
      await refuses(
        link,
        'could not be reached',
        (_) async => throw http.ClientException('no route to $link'),
      );
    });

    test('never saves over add-ons it could not read', () async {
      final store = _BrokenStore();
      final service = _service((_) async => _json(_manifest()), store: store);
      await service.load();
      expect(service.loadFailed, isTrue);
      await expectLater(
        service.install('https://a.example.com/manifest.json'),
        _says('could not be read'),
      );
      expect(store.writes, 0);
    });
  });

  group('lookup', () {
    late List<StreamSource> found;
    setUp(() => found = []);

    test('asks with the IMDb id: a movie, and one episode', () async {
      final asked = <String>[];
      final service = _service((request) async {
        asked.add(request.url.path);
        return _streams([
          {'url': 'https://cdn.example.com/a.mp4'},
        ]);
      }, store: _saved([_addon('a')]));
      expect(await service.streams(_movie, onSource: found.add), isNull);
      await service.streams(
        _series,
        season: 2,
        episode: 3,
        onSource: found.add,
      );
      expect(asked, [
        '/stream/movie/tt0111161.json',
        '/stream/series/tt0111161%3A2%3A3.json',
      ]);
      expect(found.first.providerId, 'stremio:a');
      expect(found.first.providerName, 'a');
    });

    test('asks only add-ons that serve the title', () async {
      final asked = <String>[];
      final service = _service(
        (request) async {
          asked.add('${request.url.host}${request.url.path}');
          return _streams([]);
        },
        store: _saved([
          _addon('imdb'),
          _addon('films', types: ['movie']),
          _addon('anime', idPrefixes: ['kitsu:']),
          _addon('tmdb', idPrefixes: ['tmdb:']),
          _addon('off').copyWith(enabled: false),
          _addon('barred'),
        ]),
      );
      final message = await service.streams(
        _series,
        season: 1,
        episode: 4,
        allowedSourceIds: {
          for (final id in ['imdb', 'films', 'anime', 'tmdb', 'off'])
            'stremio:$id',
        },
        onSource: found.add,
      );
      expect(asked, [
        'imdb.example.com/stream/series/tt0111161%3A1%3A4.json',
        'tmdb.example.com/stream/series/tmdb%3A1399%3A1%3A4.json',
      ]);
      expect(message, contains('returned no streams'));
    });

    test('without an IMDb id, only TMDB add-ons are asked', () async {
      for (final imdb in <Future<String> Function(MediaItem)>[
        (_) async => '',
        (_) => Future<String>.error(StateError('offline')),
        (_) => Completer<String>().future,
      ]) {
        final asked = <String>[];
        Future<http.Response> answer(http.Request request) async {
          asked.add(request.url.host);
          return _streams([]);
        }

        final both = _service(
          answer,
          imdb: imdb,
          store: _saved([
            _addon('a'),
            _addon('t', idPrefixes: ['tmdb:']),
          ]),
        );
        await both.streams(_movie, onSource: found.add);
        expect(asked, ['t.example.com']);

        final one = _service(answer, imdb: imdb, store: _saved([_addon('a')]));
        expect(
          await one.streams(_movie, onSource: found.add),
          contains('IMDb ID'),
        );
        expect(asked, hasLength(1));
      }
    });

    test('an IMDb id already known is not looked up again', () async {
      final service = _service(
        (_) async => _streams([]),
        imdb: (_) async => fail('Looked up'),
        store: _saved([_addon('a')]),
      );
      await service.streams(
        _movie.copyWith(externalId: 'tt5'),
        onSource: found.add,
      );
    });

    test('one add-on failing leaves the others, and is told apart', () async {
      final service = _service(
        (request) => switch (request.url.host.split('.').first) {
          'slow' => Completer<http.Response>().future,
          'down' => Future.value(http.Response('token=SECRET', 500)),
          'html' => Future.value(http.Response('<p>SECRET', 200)),
          'huge' => Future.value(
            http.Response('x' * (2 * 1024 * 1024 + 1), 200),
          ),
          'list' => Future.value(_json([1])),
          'gone' => Future.value(http.Response('', 404)),
          _ => Future.value(
            _streams([
              {'url': 'https://cdn.example.com/a.mp4'},
            ]),
          ),
        },
        timeout: const Duration(milliseconds: 300),
        store: _saved([
          for (final name in [
            'slow',
            'down',
            'html',
            'huge',
            'list',
            'gone',
            'good',
          ])
            _addon(name),
        ]),
      );
      final runs = <(bool, bool)>[];
      expect(
        await service.streams(
          _movie,
          onSource: found.add,
          onAddonRun: ({required failed, required stalled}) =>
              runs.add((failed, stalled)),
        ),
        isNull,
      );
      expect(found, hasLength(1));
      expect(
        service.errors.keys,
        unorderedEquals([
          'stremio:slow',
          'stremio:down',
          'stremio:html',
          'stremio:huge',
          'stremio:list',
        ]),
      );
      expect(service.errors['stremio:slow'], contains('too long'));
      expect(service.errors['stremio:down'], contains('HTTP 500'));
      expect(service.errors['stremio:huge'], contains('too large'));
      expect('${service.errors}', isNot(contains('SECRET')));
      expect(runs.where((run) => run.$1), hasLength(5));
      expect(runs.where((run) => run.$2), hasLength(1));
    });

    test('an error clears once the add-on answers, or is removed', () async {
      var up = false;
      final service = _service(
        (_) async => up ? _streams([]) : http.Response('', 500),
        store: _saved([_addon('a')]),
      );
      expect(
        await service.streams(_movie, onSource: found.add),
        contains('HTTP 500'),
      );
      up = true;
      await service.streams(_movie, onSource: found.add);
      expect(service.errors, isEmpty);
      up = false;
      await service.streams(_movie, onSource: found.add);
      await service.remove(service.addons.single);
      expect(service.errors, isEmpty);
    });

    test('checks every redirect before following it', () async {
      Future<(List<String>, StremioAddonService)> follow(String target) async {
        final asked = <String>[];
        final service = _service((request) async {
          asked.add(request.url.host);
          expect(request.followRedirects, isFalse);
          return request.url.host == 'a.example.com'
              ? http.Response('', 302, headers: {'location': target})
              : _streams([
                  {'url': 'https://cdn.example.com/a.mp4'},
                ]);
        }, store: _saved([_addon('a')]));
        await service.streams(_movie, onSource: found.add);
        return (asked, service);
      }

      final (ok, _) = await follow('https://b.example.com/x.json');
      expect(ok, ['a.example.com', 'b.example.com']);
      expect(found, hasLength(1));
      for (final bad in [
        'https://private.example.com/x.json',
        'http://b.example.com/x.json',
        'https://127.0.0.1/x.json',
      ]) {
        final (asked, service) = await follow(bad);
        expect(asked, ['a.example.com'], reason: bad);
        expect(service.errors['stremio:a'], contains('not allowed'));
      }
      final (loop, service) = await follow('https://a.example.com/again.json');
      expect(loop, hasLength(6));
      expect(service.errors['stremio:a'], contains('redirected too many'));
    });

    test('leaving ends the lookup at once, without an error', () async {
      final answer = Completer<http.Response>();
      final leave = Completer<void>();
      final service = _service(
        (_) => answer.future,
        store: _saved([_addon('a')]),
      );
      final lookup = service.streams(
        _movie,
        onSource: found.add,
        cancelled: leave.future,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      leave.complete();
      expect(await lookup.timeout(const Duration(seconds: 1)), isNull);
      answer.complete(
        _streams([
          {'url': 'https://cdn.example.com/a.mp4'},
        ]),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(found, isEmpty);
      expect(service.errors, isEmpty);
    });

    test('torrents follow the P2P setting', () async {
      final service = _service(
        (_) async => _streams([
          {'infoHash': _hash},
        ]),
        store: _saved([_addon('a')]),
      );
      expect(
        await service.streams(
          _movie,
          allowTorrents: false,
          onSource: found.add,
        ),
        contains('only torrent sources'),
      );
      expect(found, isEmpty);
      await service.streams(_movie, onSource: found.add);
      expect(found.single.isTorrent, isTrue);
    });

    test('nothing is logged that could hold a token', () async {
      final lines = <String>[];
      final print = debugPrint;
      debugPrint = (message, {wrapWidth}) => lines.add('$message');
      addTearDown(() => debugPrint = print);
      final service = _service(
        (request) async => request.url.path.endsWith('manifest.json')
            ? _json(_manifest())
            : http.Response('SECRET', 500),
      );
      await service.install(
        'https://a.example.com/SECRET/manifest.json?k=SECRET',
      );
      await service.streams(_movie, onSource: found.add);
      expect(lines, isNotEmpty);
      expect(lines.join(), isNot(contains('SECRET')));
    });
  });

  group('streams', () {
    ({List<StreamSource> sources, int unusable}) parse(List<Object?> streams) =>
        StremioStreamParser.parse(
          {'streams': streams},
          providerId: 'stremio:a',
          providerName: 'A',
        );

    test('a direct link keeps its text, headers and subtitles', () {
      final source = parse([
        {
          'name': 'A\n1080p',
          'title': 'Film.2020.1080p.mkv\n2 GB',
          'url': 'https://cdn.example.com/a.mkv?sig=1',
          'behaviorHints': {
            'notWebReady': true,
            'proxyHeaders': {
              'request': {
                'Referer': 'https://site.example.com/',
                'Connection': 'keep-alive',
                'X-Bad': 5,
              },
              'response': {'X': 'y'},
            },
          },
          'subtitles': [
            {'id': '1', 'url': 'https://subs.example.com/1.srt', 'lang': 'eng'},
            {'id': '2', 'url': 'http://subs.example.com/2.srt', 'lang': 'eng'},
            {'url': 5},
            'x',
          ],
        },
      ]).sources.single;
      expect(source.name, 'A 1080p');
      expect(source.description, 'Film.2020.1080p.mkv 2 GB');
      expect(source.url, 'https://cdn.example.com/a.mkv?sig=1');
      expect(source.headers, {'Referer': 'https://site.example.com/'});
      expect(source.subtitles.single.url, 'https://subs.example.com/1.srt');
      expect(source.providerId, 'stremio:a');
    });

    test('a torrent keeps its hash, file and safe trackers', () {
      final source = parse([
        {
          'infoHash': _hash.toUpperCase(),
          'fileIdx': 4,
          'sources': [
            'tracker:udp://tracker.example.com:1337/announce',
            'dht:$_hash',
            'tracker:file:///etc/passwd',
            7,
          ],
        },
      ]).sources.single;
      expect(source.isTorrent, isTrue);
      expect(source.infoHash, _hash);
      expect(source.fileIdx, 4);
      expect(source.name, 'A');
      expect(source.torrentSources, [
        'tracker:udp://tracker.example.com:1337/announce',
      ]);
    });

    test('leaves out what it cannot play or trust', () {
      final result = parse([
        {'ytId': 'abc'},
        {'externalUrl': 'https://site.example.com'},
        {'url': 'file:///etc/passwd'},
        {'url': 'javascript:alert(1)'},
        {'url': 'https://me:pw@cdn.example.com/a.mp4'},
        {'url': 'magnet:?xt=urn:btih:nope'},
        {'infoHash': 'nope'},
        {
          'url': {'a': 1},
        },
        {
          'url': 'https://cdn.example.com/a.mp4',
          'behaviorHints': {
            'proxyHeaders': {
              'request': {'Host': 'router.local'},
            },
          },
        },
        {
          'url': 'https://cdn.example.com/a.mp4',
          'behaviorHints': {
            'proxyHeaders': {
              'request': {'X-A': 'a\r\nHost: b'},
            },
          },
        },
        null,
        'text',
      ]);
      expect(result.sources, isEmpty);
      expect(result.unusable, 12);
    });

    test('odd shapes read as nothing, and one answer is capped', () {
      ({List<StreamSource> sources, int unusable}) body(Object? value) =>
          StremioStreamParser.parse(value, providerId: 'p', providerName: 'P');
      expect(body({}).sources, isEmpty);
      expect(body({'streams': null}).sources, isEmpty);
      expect(() => body([]), throwsFormatException);
      expect(() => body({'streams': 'x'}), throwsFormatException);
      expect(
        parse([
          for (var i = 0; i < 500; i++)
            {'url': 'https://cdn.example.com/$i.mp4'},
        ]).sources,
        hasLength(StremioStreamParser.maxStreams),
      );
    });

    test('a link to a private address is refused before playback', () async {
      final source = parse([
        {'url': 'https://private.example.com/a.mp4'},
      ]).sources.single;
      await expectLater(
        SourcePreparer(destinations: _network()).prepare(source),
        throwsFormatException,
      );
    });

    test('Playback settings apply by add-on', () {
      final source = parse([
        {'infoHash': _hash},
      ]).sources.single;
      bool allowed({Set<String>? ids, bool torrents = true}) =>
          isPlaybackSourceAllowed(
            source,
            allowedProviderIds: ids,
            allowTorrents: torrents,
          );
      expect(allowed(), isTrue);
      expect(allowed(ids: {'stremio:a'}), isTrue);
      expect(allowed(ids: {'https://example.com/r.json|p'}), isFalse);
      expect(allowed(torrents: false), isFalse);
    });
  });

  group('with provider plugins', () {
    const shared = StreamSource(
      name: 'P',
      url: 'https://cdn.example.com/a.mp4',
      providerName: 'P',
    );

    test('sources arrive as found, each once', () async {
      final gate = Completer<void>();
      final lookup = SourceLookupService(
        providers: _Providers(sources: const [shared], gate: gate.future),
        addons: _service(
          (_) async => _streams([
            {'url': 'https://cdn.example.com/a.mp4'},
            {'infoHash': _hash, 'fileIdx': 1},
            {'infoHash': _hash.toUpperCase(), 'fileIdx': 1},
            {'infoHash': _hash, 'fileIdx': 2},
          ]),
          store: _saved([_addon('a')]),
        ),
      );
      final discovery = lookup.discoverStreams(_movie);
      expect(lookup.discoverStreams(_movie), same(discovery));
      expect(
        lookup.discoverStreams(_movie, fresh: true),
        isNot(same(discovery)),
      );
      // The providers are still searching.
      expect((await discovery.firstSource)?.providerName, 'a');
      expect(discovery.isRunning, isTrue);
      gate.complete();
      await discovery.finished;
      expect(discovery.sources, hasLength(3));
      expect(discovery.message, isNull);
    });

    test('a slow add-on does not hold back the providers', () async {
      final lookup = SourceLookupService(
        providers: _Providers(sources: const [shared]),
        addons: _service(
          (_) => Completer<http.Response>().future,
          store: _saved([_addon('a')]),
        ),
      );
      final discovery = lookup.discoverStreams(_movie);
      expect((await discovery.firstSource)?.providerName, 'P');
      discovery.cancel();
      await discovery.finished.timeout(const Duration(seconds: 1));
    });

    test('an empty result explains both sides', () async {
      Future<StreamDiscovery> run(
        ProviderPluginService providers,
        List<StremioAddon> addons,
      ) async {
        final discovery = SourceLookupService(
          providers: providers,
          addons: _service(
            (_) async => http.Response('', 500),
            store: _saved(addons),
          ),
        ).discoverStreams(_movie);
        await discovery.finished;
        return discovery;
      }

      expect(
        (await run(_Providers(message: 'None.'), [_addon('a')])).message,
        'None.\na answered with an error (HTTP 500).',
      );
      expect((await run(_Providers(message: 'None.'), [])).message, 'None.');
      // No provider installed: its "install one" advice would mislead.
      expect(
        (await run(ProviderPluginService(), [_addon('a')])).message,
        'a answered with an error (HTTP 500).',
      );
    });
  });
}
