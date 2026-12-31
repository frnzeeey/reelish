# Playback architecture

From a Play press to a picture on screen. Related pages:
[playback lifecycle](playback-lifecycle.md) (the player session),
[provider integration](provider-integration.md) (where sources come from),
[player engines](platform-player-engines.md) (Media3 and libmpv),
[troubleshooting](troubleshooting.md).

## The pipeline

| Stage | Code | What it does |
|---|---|---|
| 1. Request | `HomeScreen._openItem` → `_resolveAndOpenPlayer` ([`home_screen.dart`](../../lib/src/screens/home_screen.dart)) | One play at a time (`_playbackStart` guard); picks the episode; shows search progress; finds a source; pushes the player |
| 2. Discovery | `SourceLookupService.discoverStreams` → `StreamDiscovery` ([`source_lookup_service.dart`](../../lib/src/services/source_lookup_service.dart), [`provider_plugin_service.dart`](../../lib/src/services/provider_plugin_service.dart), [`stream_discovery.dart`](../../lib/src/services/stream_discovery.dart)) | Runs enabled providers and [Stremio add-ons](stremio-addons.md) progressively; sources arrive one by one |
| 3. Normalise and check | `StreamNormalizer`, `StreamValidator`, `isPlaybackSourceAllowed` ([`stream_normalizer.dart`](../../lib/src/services/stream_normalizer.dart), [`stream_validator.dart`](../../lib/src/services/stream_validator.dart), [`playback_source_policy.dart`](../../lib/src/services/playback_source_policy.dart)) | Provider JSON → `StreamSource`; cheap URL checks; the viewer's provider and P2P preferences |
| 4. Session | `PlayerScreen` → `CustomVideoPlayer` ([`player_screen.dart`](../../lib/src/screens/player_screen.dart), [`custom_video_player.dart`](../../lib/src/widgets/player/custom_video_player.dart)) | Owns the controller, failure policy, controls, subtitles, tracks, progress |
| 5. Prepare | `PlaybackCoordinator.prepareAndOpen` → `SourcePreparer` ([`playback_coordinator.dart`](../../lib/src/services/playback_coordinator.dart), [`source_preparer.dart`](../../lib/src/services/source_preparer.dart)); torrents first through `TorrentSourcePreparer` | Validates the URL, headers and destination (DNS) before any engine sees it |
| 6. Open | `PlayerEngineGate.activate` → `PlayerEngine.createController` → `initialize()` ([`player_engine.dart`](../../lib/src/services/player_engine.dart)) | Media3 or libmpv builds a `VideoPlayerController`; startup timeout 20 s (7 s for a reused cached link, 60 s for a torrent) |
| 7. Play | `CustomVideoPlayer._initialize` | Tracks, preferred audio/video/subtitles, speed, resume seek, `play()` (10 s timeout), first-frame and no-picture watchdogs |
| 8. Recover | `CustomVideoPlayer._handleFailure` + `PlaybackCoordinator` | Reconnect, refresh a stale cached link, other engine, next source; at most 5 distinct sources |

## Play request flow

```mermaid
sequenceDiagram
  participant UI as Play / Episodes / Resume
  participant H as HomeScreen._resolveAndOpenPlayer
  participant TMDB as TmdbService
  participant SS as StorageService
  participant PPS as ProviderPluginService
  participant D as StreamDiscovery
  participant P as PlayerScreen / CustomVideoPlayer
  UI->>H: _openItem(item, season?, episode?)
  opt series without an episode
    H->>TMDB: allEpisodes(item)
    H->>SS: seriesProgress(item)
    H->>UI: EpisodePanel (opens on the episode watched last)
  end
  H->>UI: ProviderSearchDialog, or the resolving overlay<br/>(Windows: DesktopProviderSearch) with Cancel
  H->>TMDB: resolveTmdbId (3 s cap), resolveIds in parallel
  opt Reuse last link is on
    H->>SS: lastStream(item, maxAge, cacheKey)
  end
  alt no cached link
    H->>PPS: discoverStreams(item, season, episode, allowed, allowTorrents)
    PPS-->>H: StreamDiscovery
    H->>D: startingSource() (prefers a direct stream over a torrent for 2 s)
    opt automatic selection off
      H->>D: wait for all providers or the selection timeout
      H->>UI: StreamSelectorSheet (live updates)
    end
  end
  alt no source, or cancelled
    H->>UI: snackbar with the reason and a Plugins action / nothing
  else source found
    H->>P: push PlayerScreen(item, source, sources, discovery, …)
    P->>P: prepare, open, play (see lifecycle)
    P-->>H: route pops
    H->>SS: _loadHistory() (Continue watching refreshes)
  end
```

Notes:

- **Who calls `_openItem`.** The phone, TV and Windows details screens;
  the Windows hero and Spotlight play button for a movie (for a series they
  open its details, where episodes are chosen); and Windows Home's
  Continue watching row (`_resumeTitle`, which picks the episode watched
  last). The player also calls it for every episode change
  (`onPlayEpisode`), handing over its engine through `EpisodeHandOff`.
- **Cancel.** The search can be cancelled from the dialog or overlay. A
  cancelled search never opens the player, even when it was cancelled during
  a step that does not watch for it (the check after the source is chosen).
- **Torrents** are requested only when P2P streaming is on and
  `TorrentSupport.available` (64-bit Android, and Windows with its engine
  DLL). See
  [player engines](platform-player-engines.md#torrents).

## Recovery policy

`CustomVideoPlayer._handleFailure` is the single failure path for start-up
and mid-playback errors. `PlaybackFailure.classify` turns the engine's error
into a `PlaybackFailureKind` (preparation, http, network, timeout, manifest,
format, decoder, rendering, engine, source, cancelled, unknown). Then, in
order:

1. **Cancelled**: stop.
2. **Reconnect** the same source on the same engine, if it was already
   playing (its position moved after play: `_showedPlayback`; an engine
   that only accepted play has not played, and its failure is a failed
   start that goes on to steps 4 and 5), the failure is not "no picture"
   and the server did not refuse
   the link (401, 403, 404, 410: `linkRejected`): at most two reconnects per
   source in two minutes (`_allowReconnect`), after 1 s then 3 s.
3. **Refresh a link**: a reused last link that fails is usually an expired
   signed URL, so providers are asked again (`_refreshAfterCachedFailure`).
   So is a source that played and no longer opens (`_refreshDeadLink`),
   at most twice per session (`LinkRefreshBudget`); it returns to the same
   source when the providers still offer it, at the same position. A
   refresh is always a new lookup (`discoverStreams(fresh: true)`), never
   the first lookup still running, which only has the links it already gave
   (PB-05). That first lookup keeps running and its late sources still
   become candidates. The refresh's links go first, followed by the
   sources found earlier that were never tried; tried ones stay out. While
   such untried sources exist, the refresh holds recovery for at most 10 s
   (`_refreshWaitWithAlternatives`), then the policy moves on and the
   refresh's later links still arrive as candidates. With none left, it
   waits for the lookup, up to its 60 s search cap.
4. **Other engine** for the same source, when the failure kind can depend
   on the engine (`canTryAnotherEngine`: manifest, format, decoder,
   rendering, engine, source, unknown), the engine can open the URL
   (Media3 needs HTTPS), and that pair was not tried yet. Android only.
5. **Next source** from `PlaybackCoordinator.nextAfterFailure`: a different
   provider first, providers that already failed lower, direct streams
   before torrents, known stream types before unknown. Sources still
   arriving from the running discovery join the candidates
   (`_listenForSources`). Budget: 5 distinct sources (`maxAutomaticAttempts`).
   A host whose response no engine recognized as video (a `format` failure:
   a page where a file should be) has its other links ranked last for the
   session (`hostSentNoVideo`).
6. **Wait for the lookup** when nothing is left but a lookup is still
   running: the loading screen says "Finding another source…", and each
   source it still adds is tried past the budget unless its provider failed
   twice or its host sent no video (`nextAfterFailure(pastBudget: true)`).
   A provider that answers first can otherwise fill the budget with links
   that do not play while working ones are seconds away.
7. **Error screen** once every lookup has finished, with
   `PlaybackFailure.userMessage` ("Could not play 3 sources. …").

Network, HTTP, DNS and timeout failures skip step 4: they do not depend on
the engine, so retrying them only doubles the wait.

## Security on this path

Stream URLs and headers come from untrusted provider code. Before an engine
receives them, `SourcePreparer` drops hop-by-hop headers, validates the
rest, and resolves the host through `NetworkDestinationValidator`, which
rejects private, loopback and special-use addresses. The only loopback URL
allowed is the one Reelish's own torrent streamer creates. Native engines
then do their own networking, and each http(s) destination is checked again,
redirects included: libmpv's by `StreamRequestGuard`, Media3's by
`PrivateAddressGuard` (SEC-01,
[`docs/streaming_security.md`](../streaming_security.md)).

Diagnostics go through `PlaybackLog`, which only logs in debug builds and
never includes URLs, query strings, header values or cookies.
