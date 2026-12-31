import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/media_item.dart';
import '../models/stream_source.dart';
import 'provider_plugin_service.dart';
import 'stream_discovery.dart';
import 'stremio_addon_service.dart';

/// One stream lookup over both kinds of source Reelish has: provider plugins
/// (JavaScript, `ProviderPluginService`) and Stremio add-ons (HTTP services,
/// `StremioAddonService`). They run side by side into one [StreamDiscovery],
/// so neither waits for the other.
class SourceLookupService {
  SourceLookupService({required this.providers, required this.addons});

  final ProviderPluginService providers;
  final StremioAddonService addons;

  /// Changes when a provider repository or an add-on does.
  late final Listenable changes = Listenable.merge([providers, addons]);

  /// Whether anything that can find streams is installed.
  bool get hasSources =>
      providers.repositories.isNotEmpty || addons.addons.isNotEmpty;

  final Map<String, StreamDiscovery> _running = {};

  /// Starts a progressive lookup, or returns the one already running for the
  /// same title, episode and filters. [fresh] always starts a new one; see
  /// [ProviderPluginService.discoverStreams].
  StreamDiscovery discoverStreams(
    MediaItem item, {
    int? season,
    int? episode,
    Set<String>? allowedProviderIds,
    bool allowTorrents = true,
    bool fresh = false,
  }) {
    final filter = allowedProviderIds == null
        ? '*'
        : (allowedProviderIds.toList()..sort()).join(',');
    final key =
        '${item.type}|${item.id}|${season ?? ''}|${episode ?? ''}|$filter|$allowTorrents';
    final existing = _running[key];
    if (!fresh && existing != null && !existing.isCancelled) return existing;

    final discovery = StreamDiscovery();
    _running[key] = discovery;
    unawaited(() async {
      try {
        await streams(
          item,
          season: season,
          episode: episode,
          allowedProviderIds: allowedProviderIds,
          allowTorrents: allowTorrents,
          onSource: discovery.add,
          onCandidate: discovery.recordCandidate,
          isCancelled: () => discovery.isCancelled,
          cancelled: discovery.whenCancelled,
          onMessage: (message) => discovery.message = message,
          onRun: discovery.providerRan,
        );
      } finally {
        discovery.complete();
        if (identical(_running[key], discovery)) _running.remove(key);
      }
    }());
    return discovery;
  }

  /// Asks every source and returns what they found, each stream once.
  /// Never throws: a side that fails leaves the other's sources.
  Future<List<StreamSource>> streams(
    MediaItem item, {
    int? season,
    int? episode,
    Set<String>? allowedProviderIds,
    bool allowTorrents = true,
    void Function(StreamSource source)? onSource,
    void Function()? onCandidate,
    bool Function()? isCancelled,
    Future<void>? cancelled,
    void Function(String? message)? onMessage,
    void Function({required bool failed, required bool stalled})? onRun,
  }) async {
    final found = <String, StreamSource>{};
    void add(StreamSource source) {
      if (found.containsKey(source.identityKey)) return;
      found[source.identityKey] = source;
      onSource?.call(source);
    }

    String? providerMessage;
    var providersFound = false;
    Future<void> askProviders() async {
      try {
        final sources = await providers.streams(
          item,
          season: season,
          episode: episode,
          allowedPluginIds: allowedProviderIds,
          allowTorrents: allowTorrents,
          onSource: add,
          onCandidate: onCandidate,
          isCancelled: isCancelled,
          cancelled: cancelled,
          onMessage: (message) => providerMessage = message,
          onProviderRun: onRun,
        );
        providersFound = sources.isNotEmpty;
      } catch (_) {
        providerMessage = 'The provider search failed. Try again.';
      }
    }

    String? addonMessage;
    Future<void> askAddons() async {
      try {
        addonMessage = await addons.streams(
          item,
          season: season,
          episode: episode,
          allowedSourceIds: allowedProviderIds,
          allowTorrents: allowTorrents,
          onSource: (source) {
            if (!(isCancelled?.call() ?? false)) add(source);
          },
          onCandidate: onCandidate,
          cancelled: cancelled,
          onAddonRun: onRun,
        );
      } catch (_) {
        addonMessage = 'The Stremio add-on search failed. Try again.';
      }
    }

    await Future.wait([askProviders(), askAddons()]);
    final hasProviders =
        providers.repositories.isNotEmpty ||
        providers.failedRepositoryUrls.isNotEmpty;
    onMessage?.call(
      found.isNotEmpty
          // Add-ons found some: why the providers found none is moot.
          ? (providersFound ? providerMessage : null)
          : addonMessage == null
          ? providerMessage
          : hasProviders && providerMessage != null
          ? '$providerMessage\n$addonMessage'
          : addonMessage,
    );
    return found.values.toList();
  }
}
