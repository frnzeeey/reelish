# Stremio add-ons

Reelish can search Stremio add-ons for streams next to its provider plugins.
A Stremio add-on is an HTTPS service that answers with JSON. No add-on code
runs in Reelish, and nothing here uses QuickJS or `ProviderRunner`
([provider integration](provider-integration.md) covers those).

This is **not full Stremio compatibility**. Only the `stream` resource is
used, over HTTPS, for movies and series episodes.

## Using one

1. Open **Plugins → Stremio add-ons**.
2. Paste the add-on's manifest link (`https://…/manifest.json`) or its
   `stremio://` install link. If the add-on has a setup page, finish the
   setup there first and copy the link it gives you.
3. Press Play on a title. Its streams appear with the add-on's name, and
   **Playback settings › Allowed plugins** can include or exclude it.

An add-on's page row has a switch and a remove button, and shows why its last
search failed.

| Supported | Not supported |
|---|---|
| Manifests over HTTPS, with configuration in the path or query | HTTP, IPFS and IPNS, and the old `/stremio/v1` protocol |
| The `stream` resource, for `movie` and `series` | Catalogs, metadata and other types (`tv` in Stremio means live channels) |
| IMDb ids; `tmdb:` ids for add-ons that declare that prefix | Other id schemes such as `kitsu:` |
| Direct links, magnet links, and torrents by `infoHash` with `fileIdx` and trackers | `ytId`, `externalUrl`, Usenet and archive entries, `dht:` sources |
| `behaviorHints.proxyHeaders.request`, `behaviorHints.filename`, a stream's own HTTPS subtitles | Response headers and other hints |
| Public hosts | Add-ons on this device or the local network |

Torrents need P2P streaming on and a 64-bit device, as for providers.
Subtitle add-ons are managed on their own page (below).

## Pieces

| Component | File | Responsibility |
|---|---|---|
| `StremioAddon` | [`stremio_addon.dart`](../../lib/src/models/stremio_addon.dart) | Link and manifest checks, type and id filters, resource addresses |
| `StremioAddonService` | [`stremio_addon_service.dart`](../../lib/src/services/stremio_addon_service.dart) | Install, enable, remove; bounded lookups; per-add-on errors |
| `StremioStreamParser` | [`stremio_stream_parser.dart`](../../lib/src/services/stremio_stream_parser.dart) | Untrusted response → `StreamSource` |
| `StremioAddonStore` | [`stremio_addon_store.dart`](../../lib/src/services/stremio_addon_store.dart) | The saved list, in secure storage |
| `SourceLookupService` | [`source_lookup_service.dart`](../../lib/src/services/source_lookup_service.dart) | One lookup over providers and add-ons |
| `StremioAddonsScreen` | [`stremio_addons_screen.dart`](../../lib/src/screens/stremio_addons_screen.dart) | The page, on all three interfaces |

## A lookup

`HomeScreen` and Universal Search ask `SourceLookupService`. It runs
`ProviderPluginService.streams` and `StremioAddonService.streams` side by
side into one `StreamDiscovery`, so neither waits for the other, and removes
duplicates by `StreamSource.identityKey`.

1. **Filter.** Add-ons that are on, in Allowed plugins, and whose `stream`
   resource lists the type. Filters on the resource win; what it leaves out
   comes from the top of the manifest.
2. **Id.** The IMDb id comes from the title or `TmdbService.resolveIds` (at
   most 10 s), and `SubtitleRequest` builds the video id, so episodes are
   `tt0944947:2:3` as for subtitles. A `tmdb:` id is sent only to an add-on
   that declares a `tmdb` prefix. An add-on that accepts neither is not
   contacted.
3. **Ask.** `{base}/stream/{type}/{id}.json`, keeping the query. At most 8
   at once, 20 s each with redirects, 2 MiB, 5 redirects.
4. **Read.** At most 200 entries; malformed, unsupported and unsafe ones are
   left out. `SourcePreparer` still checks the stream's address and headers
   before playback.

HTTP 404 counts as no result. Any other failure is kept for that add-on
only. Leaving the lookup closes open connections and is not an error.

An add-on's sources carry the provider id `stremio:<manifest id>`, which
holds no address, so it is safe in Playback settings.

## Setups, updates and Allowed plugins

- **Several setups.** The same link is refused twice, but another link with
  the same manifest id is another setup: `Name (2)`, provider id
  `stremio:<manifest id>#2`, with its own switch and errors.
- **Updates.** Manifests read over 24 hours ago are read again at launch, and
  **Check for updates** reads all of them. The viewer's switches are kept. An
  add-on that does not answer, or whose new manifest is unusable or has
  another id, keeps its saved copy.
- **Allowed plugins.** When the viewer limited them, installing an add-on
  allows it (`PlaybackSettingsController.allowSource`).

## Security and privacy

- Every request and redirect goes through `NetworkDestinationValidator`:
  HTTPS, public addresses, a connection pinned to the checked address.
- **A manifest link can hold an account token.** The list is therefore saved
  in the platform's secure storage (`reelish.stremioAddons.v1`: Android
  Keystore, Windows DPAPI), not in SharedPreferences, and is not in Android
  backups. The page shows only the host. If storage cannot be read, nothing
  is saved over it.
- Errors and debug logs hold the add-on's name or id, a status or a count;
  never an address or response text.
- An add-on's operator receives the title's id, the season and episode, and
  the viewer's IP address.

## Why subtitle add-ons are separate

`SubtitleAddonService` keeps its own list (`onfeed.subtitleAddons.v1`), with
OpenSubtitles v3 preinstalled and working player code behind it. Merging the
two would migrate every viewer's list for no change they would notice. An
add-on with both resources is added on each page; the stream page uses only
its streams. Subtitle links are still in SharedPreferences, as before.

## Limitations

- Setups of one add-on are told apart by a number, `Name (2)`: the link that
  tells what each is set up for can hold a token, so it is not shown.
- Only the resources and transports in the table above are supported.

## Tests

`stremio_addons_test`, `stremio_addons_screen_test`,
`desktop_settings_plugins_test`. They use fake HTTP clients only.
