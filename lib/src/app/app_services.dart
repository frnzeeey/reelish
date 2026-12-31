import '../services/playback_settings_controller.dart';
import '../services/plugin_library_repository.dart';
import '../services/provider_plugin_service.dart';
import '../services/source_lookup_service.dart';
import '../services/storage_service.dart';
import '../services/stremio_addon_service.dart';
import '../services/tmdb_service.dart';

/// The app's shared services, built in one place and handed to the screens
/// and ViewModels that use them, rather than constructed inside widgets.
///
/// Home owns one for its lifetime (as it owned these services before), so
/// nothing about when they start or stop has changed. A test can pass its
/// own [tmdb], [storage] and [stremioAddons].
class AppServices {
  AppServices({TmdbService? tmdb, StorageService? storage, this._stremioAddons})
    : tmdb = tmdb ?? TmdbService(),
      storage = storage ?? StorageService();

  final TmdbService tmdb;
  final StorageService storage;

  /// Provider repositories, their plugins and stream lookups.
  final providerPlugins = ProviderPluginService();

  final StremioAddonService? _stremioAddons;

  /// Installed Stremio add-ons and their stream lookups.
  late final StremioAddonService stremioAddons =
      _stremioAddons ??
      StremioAddonService(
        resolveImdbId: (item) async => (await tmdb.resolveIds(item)).externalId,
        onInstalled: (addon) => playbackSettings.allowSource(addon.sourceId),
      );

  /// Both of the above behind one lookup: what Play and Search use.
  late final sources = SourceLookupService(
    providers: providerPlugins,
    addons: stremioAddons,
  );

  /// The plugin catalog, loaded the first time the Plugin Library opens.
  final pluginLibrary = PluginLibraryRepository();

  final playbackSettings = PlaybackSettingsController();

  void dispose() {
    playbackSettings.dispose();
    providerPlugins.dispose();
    stremioAddons.dispose();
    pluginLibrary.dispose();
  }
}
