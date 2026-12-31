import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/media_item.dart';
import '../models/stream_source.dart';
import '../models/stremio_addon.dart';
import 'network_target_policy.dart';
import 'stremio_addon_store.dart';
import 'stremio_stream_parser.dart';
import 'subtitle_addon_service.dart';
import 'torrent_source_preparer.dart';

class _LookupCancelled implements Exception {
  const _LookupCancelled();
}

/// Installed Stremio add-ons and their stream lookups.
///
/// An add-on is a remote JSON service: Reelish asks
/// `stream/{type}/{id}.json` and reads the answer. It never runs add-on code
/// and has nothing to do with `ProviderRunner`. Subtitle add-ons are kept
/// apart, in `SubtitleAddonService`.
class StremioAddonService extends ChangeNotifier {
  StremioAddonService({
    required this._resolveImdbId,
    StremioAddonStore? store,
    NetworkDestinationValidator? network,
    this.requestTimeout = const Duration(seconds: 20),
    this.resolveTimeout = const Duration(seconds: 10),
    this.onInstalled,
    DateTime Function()? clock,
    @visibleForTesting this._testClient,
  }) : _store = store ?? const SecureStremioAddonStore(),
       _network = network ?? NetworkDestinationValidator(),
       _clock = clock ?? DateTime.now;

  /// The IMDb id of a catalog title, empty when it has none.
  final Future<String> Function(MediaItem item) _resolveImdbId;
  final StremioAddonStore _store;
  final NetworkDestinationValidator _network;
  final http.Client? _testClient;
  final DateTime Function() _clock;

  /// Told about each new add-on once it is saved, so a viewer who limited
  /// the allowed plugins does not have to allow it as well.
  final Future<void> Function(StremioAddon addon)? onInstalled;

  /// For one add-on's whole answer, redirects included.
  final Duration requestTimeout;
  final Duration resolveTimeout;

  static const _maxManifestBytes = 1024 * 1024;
  static const _maxStreamBytes = 2 * 1024 * 1024;
  static const _maxRedirects = 5;

  /// Add-ons asked at the same time in one lookup.
  static const _maxConcurrent = 8;

  List<StremioAddon> _addons = const [];
  List<StremioAddon> get addons => _addons;

  /// Why each add-on's last lookup failed, by [StremioAddon.sourceId]. Safe to show: no
  /// addresses or response text.
  final Map<String, String> errors = {};

  /// Whether the saved add-ons could not be read. Nothing is saved over them.
  bool get loadFailed => _loadFailed;
  bool _loadFailed = false;
  bool _loaded = false;
  Future<void>? _loading;
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  // ---------------------------------------------------------------------
  // Installed add-ons

  /// Reads the saved add-ons once; tried again after a failure.
  Future<void> load() {
    if (_loaded) return Future.value();
    return _loading ??= _serialized(_read)
        .then<void>((_) {}, onError: (Object _) {})
        .whenComplete(() => _loading = null);
  }

  Future<void> _changes = Future.value();

  /// Changes run one at a time, so none saves over another.
  Future<T> _serialized<T>(Future<T> Function() action) {
    final result = _changes.then((_) => action());
    _changes = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> _read() async {
    if (_loaded) return;
    final String? raw;
    try {
      raw = await _store.read();
    } catch (_) {
      _loadFailed = true;
      notifyListeners();
      throw const FormatException(
        'Your saved add-ons could not be read. Restart Reelish and try again.',
      );
    }
    var saved = const <StremioAddon>[];
    try {
      final decoded = raw == null ? null : jsonDecode(raw);
      if (decoded is List) {
        saved = [for (final entry in decoded) ?StremioAddon.fromJson(entry)];
      }
    } on FormatException {
      // Not a list Reelish wrote: start again with none.
    }
    _addons = List.unmodifiable(saved);
    _loaded = true;
    _loadFailed = false;
    notifyListeners();
  }

  Future<void> _change(
    List<StremioAddon> Function(List<StremioAddon> current) change,
  ) => _serialized(() async {
    await _read();
    final next = change(_addons);
    try {
      await _store.write(
        jsonEncode([for (final addon in next) addon.toJson()]),
      );
    } catch (_) {
      throw const FormatException('Reelish could not save this change.');
    }
    _addons = List.unmodifiable(next);
    notifyListeners();
  });

  static const _alreadyInstalled = FormatException(
    'This add-on is already installed.',
  );

  /// Installs the add-on at [link]. Throws [FormatException] with a
  /// user-facing message.
  Future<StremioAddon> install(String link) async {
    final url = StremioAddon.manifestUrlOf(link);
    await load();
    if (_addons.any((addon) => addon.manifestUrl == url)) {
      throw _alreadyInstalled;
    }
    final addon = await _readManifest(url);
    late StremioAddon installed;
    await _change((current) {
      if (current.any((existing) => existing.manifestUrl == url)) {
        throw _alreadyInstalled;
      }
      // Another setup of an installed add-on gets the first free number.
      installed = addon;
      while (current.any((e) => e.sourceId == installed.sourceId)) {
        installed = installed.copyWith(setup: installed.setup + 1);
      }
      return [...current, installed];
    });
    _log('installed ${installed.id}');
    try {
      await onInstalled?.call(installed);
    } catch (_) {
      // Installed all the same; it can be allowed in Playback settings.
    }
    return installed;
  }

  /// Downloads and checks the manifest at [url]. Throws [FormatException]
  /// with a user-facing message.
  Future<StremioAddon> _readManifest(String url) async {
    final Object? manifest;
    try {
      final response = await _get(Uri.parse(url), maxBytes: _maxManifestBytes);
      if (response.statusCode != 200) {
        throw FormatException(
          'The add-on did not answer (HTTP ${response.statusCode}). Check '
          'the link.',
        );
      }
      manifest = _decode(response);
    } on _AddonError catch (error) {
      throw FormatException('This add-on ${error.message}');
    }
    return StremioAddon.fromManifest(url, manifest).copyWith(
      checkedAt: _clock(),
    );
  }

  /// How long a manifest is trusted before [refresh] reads it again.
  static const manifestLifetime = Duration(hours: 24);

  Future<({int updated, int failed})>? _refreshing;

  /// Reads the installed add-ons' manifests again, so changed types, id
  /// prefixes and names are picked up. With [onlyStale], only those last read
  /// over [manifestLifetime] ago. An add-on that cannot be read, or whose
  /// manifest is no longer usable, keeps the copy it has.
  Future<({int updated, int failed})> refresh({bool onlyStale = false}) =>
      _refreshing ??= _refresh(
        onlyStale: onlyStale,
      ).whenComplete(() => _refreshing = null);

  Future<({int updated, int failed})> _refresh({
    required bool onlyStale,
  }) async {
    await load();
    final now = _clock();
    final due = [
      for (final addon in _addons)
        if (!onlyStale ||
            addon.checkedAt == null ||
            now.difference(addon.checkedAt!).abs() >= manifestLifetime)
          addon,
    ];
    final fresh = <String, StremioAddon>{};
    var next = 0;
    Future<void> worker() async {
      while (next < due.length) {
        final addon = due[next++];
        try {
          final read = await _readManifest(addon.manifestUrl);
          // Another add-on at that address is not an update of this one.
          if (read.id == addon.id) fresh[addon.sourceId] = read;
        } on FormatException {
          _log('${addon.id}: manifest not refreshed');
        }
      }
    }

    await Future.wait([
      for (var i = 0; i < _maxConcurrent && i < due.length; i++) worker(),
    ]);
    var updated = 0;
    if (fresh.isNotEmpty) {
      await _change((current) {
        return [
          for (final addon in current)
            if (fresh[addon.sourceId] case final read?
                when read.manifestUrl == addon.manifestUrl)
              () {
                // What the viewer chose, and may have changed meanwhile.
                final merged = read.copyWith(
                  enabled: addon.enabled,
                  setup: addon.setup,
                );
                if (!merged.sameManifest(addon)) updated++;
                return merged;
              }()
            else
              addon,
        ];
      });
    }
    return (updated: updated, failed: due.length - fresh.length);
  }

  Future<void> remove(StremioAddon addon) async {
    await _change(
      (current) => [
        for (final existing in current)
          if (existing.sourceId != addon.sourceId) existing,
      ],
    );
    if (errors.remove(addon.sourceId) != null) notifyListeners();
  }

  Future<void> setEnabled(StremioAddon addon, bool enabled) async {
    await _change(
      (current) => [
        for (final existing in current)
          existing.sourceId == addon.sourceId
              ? existing.copyWith(enabled: enabled)
              : existing,
      ],
    );
    if (!enabled && errors.remove(addon.sourceId) != null) notifyListeners();
  }

  // ---------------------------------------------------------------------
  // Stream lookups

  /// Asks every enabled, allowed add-on that serves [item] for streams, side
  /// by side, and reports each source to [onSource] as its add-on answers.
  /// One add-on failing never affects another.
  ///
  /// Returns why nothing was found, or null (something was found, the lookup
  /// was cancelled, or no add-on is installed).
  Future<String?> streams(
    MediaItem item, {
    int? season,
    int? episode,
    Set<String>? allowedSourceIds,
    bool allowTorrents = true,
    required void Function(StreamSource source) onSource,
    void Function()? onCandidate,
    Future<void>? cancelled,
    void Function({required bool failed, required bool stalled})? onAddonRun,
  }) async {
    await load();
    if (_addons.isEmpty) return null;
    final enabled = _addons.where((addon) => addon.enabled).toList();
    if (enabled.isEmpty) {
      return 'Your Stremio add-ons are switched off. Turn one on in Plugins.';
    }
    final allowed = enabled
        .where(
          (addon) =>
              allowedSourceIds == null ||
              allowedSourceIds.contains(addon.sourceId),
        )
        .toList();
    if (allowed.isEmpty) {
      return 'Your Stremio add-ons are not in Allowed plugins. Update it in '
          'Playback settings.';
    }

    final series = item.type == 'series' || item.type == 'tv';
    final type = series ? 'series' : 'movie';
    const unsupported = 'None of your Stremio add-ons supports this title.';
    // Add-ons answer for one episode, never a whole series.
    if (series && (season == null || episode == null)) return unsupported;
    final serving = allowed.where((addon) => addon.supportsType(type)).toList();
    if (serving.isEmpty) return unsupported;

    var stopped = false;
    final stop = cancelled?.then((_) => stopped = true);
    String? idFor(StremioAddon addon, {String? imdb}) => addon.videoIdFor(
      type,
      imdb: imdb,
      tmdb: int.tryParse(item.id) == null
          ? null
          : 'tmdb:${item.id}${series ? ':$season:$episode' : ''}',
    );
    // Add-ons that take the catalog's own id need no lookup first.
    const probe = 'tt0000000';
    String? imdb;
    if (serving.any((addon) => idFor(addon, imdb: probe) == probe)) {
      final resolving = _imdbIdOf(item);
      await Future.any([resolving, ?stop]);
      if (stopped) return null;
      imdb = SubtitleRequest.create(
        type: type,
        imdbId: await resolving,
        season: season,
        episode: episode,
      )?.videoId;
    }
    final eligible = [
      for (final addon in serving)
        if (idFor(addon, imdb: imdb) case final id?) (addon: addon, id: id),
    ];
    if (eligible.isEmpty) {
      return imdb == null &&
              serving.any((addon) => idFor(addon, imdb: probe) == probe)
          ? 'Your Stremio add-ons need this title’s IMDb ID, and Reelish '
                'could not find it.'
          : unsupported;
    }

    var found = 0, skippedTorrents = 0, unusable = 0;
    final failures = <String>[];
    Future<void> ask(StremioAddon addon, String videoId) async {
      try {
        final response = await _get(
          addon.streamUri(type, videoId),
          maxBytes: _maxStreamBytes,
          cancelled: stop,
        );
        final status = response.statusCode;
        // Some add-ons answer 404 for a title they do not have.
        if (status != 200 && status != 404) {
          throw _AddonError('answered with an error (HTTP $status).');
        }
        final parsed = status == 404 ? null : _parse(addon, _decode(response));
        if (stopped) return;
        for (final source in parsed?.sources ?? const <StreamSource>[]) {
          onCandidate?.call();
          if (!allowTorrents && source.isTorrent) {
            skippedTorrents++;
            continue;
          }
          found++;
          onSource(source);
        }
        unusable += parsed?.unusable ?? 0;
        onAddonRun?.call(failed: false, stalled: false);
        if (errors.remove(addon.sourceId) != null) notifyListeners();
        _log('${addon.id}: ${parsed?.sources.length ?? 0} sources');
      } on _LookupCancelled {
        // Stopped by the viewer, not a failure.
      } on _AddonError catch (error) {
        if (stopped) return;
        onAddonRun?.call(failed: true, stalled: error.timedOut);
        failures.add('${addon.displayName} ${error.message}');
        final message = 'Last search failed: it ${error.message}';
        if (errors[addon.sourceId] != message &&
            _addons.any((existing) => existing.sourceId == addon.sourceId)) {
          errors[addon.sourceId] = message;
          notifyListeners();
        }
        _log('${addon.id} ${error.message}');
      }
    }

    var next = 0;
    Future<void> worker() async {
      while (!stopped && next < eligible.length) {
        final (:addon, :id) = eligible[next++];
        await ask(addon, id);
      }
    }

    await Future.wait([
      for (var i = 0; i < _maxConcurrent && i < eligible.length; i++) worker(),
    ]);
    if (stopped || found > 0) return null;
    if (skippedTorrents > 0) {
      return TorrentSupport.available
          ? 'Your Stremio add-ons found only torrent sources. Turn on P2P '
                'streaming in Playback settings to play them.'
          : 'Your Stremio add-ons found only torrent sources, and '
                '${TorrentSupport.unavailableReason}';
    }
    if (failures.isNotEmpty) {
      return failures.length == 1
          ? failures.single
          : '${failures.first} Open Plugins to see the other add-on errors.';
    }
    return unusable > 0
        ? 'Your Stremio add-ons returned only links Reelish cannot play.'
        : 'Your Stremio add-ons returned no streams for this title.';
  }

  Future<String> _imdbIdOf(MediaItem item) async {
    for (final id in [item.externalId, item.id]) {
      if (id.startsWith('tt')) return id;
    }
    try {
      return await _resolveImdbId(
        item,
      ).timeout(resolveTimeout, onTimeout: () => '');
    } catch (_) {
      return '';
    }
  }

  static ({List<StreamSource> sources, int unusable}) _parse(
    StremioAddon addon,
    Object? body,
  ) {
    try {
      return StremioStreamParser.parse(
        body,
        providerId: addon.sourceId,
        providerName: addon.displayName,
      );
    } on FormatException {
      throw const _AddonError('sent an answer Reelish could not read.');
    }
  }

  static Object? _decode(http.Response response) {
    try {
      return jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const _AddonError('sent an answer Reelish could not read.');
    }
  }

  /// One bounded GET. Redirects are followed here, each destination checked
  /// first. Throws [_AddonError], whose text never quotes the address.
  Future<http.Response> _get(
    Uri uri, {
    required int maxBytes,
    Future<void>? cancelled,
  }) async {
    http.Client? open;
    var ended = false;
    Future<http.Response> run() async {
      var current = uri;
      for (var redirects = 0; redirects <= _maxRedirects; redirects++) {
        // Its own client, so leaving the lookup closes the connection.
        final client = _testClient == null
            ? await _network.createPinnedClient(current)
            : null;
        open = client;
        final http.Response response;
        try {
          if (ended) throw const _LookupCancelled();
          response = await _network.sendForBytes(
            http.Request('GET', current)
              ..followRedirects = false
              ..headers['Accept'] = 'application/json',
            allowedSchemes: const {'https'},
            maxResponseBytes: maxBytes,
            timeout: requestTimeout,
            testClient: _testClient,
            pinnedClient: client,
          );
        } finally {
          client?.close();
        }
        if (!const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
          return response;
        }
        final location = response.headers['location'];
        if (location == null) break;
        current = await _network.validateRedirect(
          current,
          location,
          allowedSchemes: const {'https'},
        );
      }
      throw const _AddonError('redirected too many times.');
    }

    try {
      return await Future.any([
        run().timeout(requestTimeout),
        if (cancelled != null)
          cancelled.then<http.Response>((_) => throw const _LookupCancelled()),
      ]);
    } on _LookupCancelled {
      rethrow;
    } on _AddonError {
      rethrow;
    } on TimeoutException {
      throw const _AddonError('took too long to answer.', timedOut: true);
    } on FormatException {
      // The network policy: a private or malformed destination, or a
      // response over the limit.
      throw const _AddonError(
        'was blocked: its address is not allowed, or its answer was too '
        'large.',
      );
    } on HandshakeException catch (error) {
      // Also thrown when the connection drops during the handshake.
      throw _AddonError(
        '$error'.contains('CERTIFICATE')
            ? 'has no valid security certificate.'
            : 'could not be reached.',
      );
    } catch (_) {
      throw const _AddonError('could not be reached.');
    } finally {
      ended = true;
      open?.close();
    }
  }

  /// Ids, counts and fixed text only: addresses can hold tokens.
  static void _log(String message) {
    if (kDebugMode) debugPrint('[Stremio] $message');
  }
}

/// A failure told as the end of a sentence about the add-on ("took too long
/// to answer."), safe to show.
class _AddonError implements Exception {
  const _AddonError(this.message, {this.timedOut = false});

  final String message;
  final bool timedOut;
}
