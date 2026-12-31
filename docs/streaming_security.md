# Streaming network and plugin trust boundary

Provider manifests, provider scripts, and every URL they supply are untrusted
input. Installed repository URLs are user configured; manifest and script
content is fetched again when providers are used. The current repository format
has no signing key or signature verification mechanism, so a repository owner
or compromised hosting account can change executable provider code. Do not
describe installed providers as immutable or cryptographically trusted.

Reelish pins provider code by SHA-256 instead (trust on first use). The first
version of each script that is downloaded is recorded and runs. If a later
download differs, that provider is paused and the Plugins screen lists the
repository under "Needs attention" until the viewer chooses **Allow update**.
This doesn't prove who wrote the code, but it stops a repository from
silently swapping in new code. Removing a repository forgets its approvals.

Provider scripts run in an isolated QuickJS runtime, on a background isolate,
that is interrupted after 40 seconds and has a 64 MiB runtime memory cap; a
run that still has not returned is abandoned after 45 seconds. The provider
scheduler has four workers, but only two QuickJS runtimes can be active
simultaneously (a configured JS heap ceiling of 128 MiB, plus native/runtime
overhead). Provider script downloads are bounded to 20 seconds, asynchronous
`getStreams` calls to 30 seconds, and a discovery to 60 seconds. Provider
HTTP has at most four concurrent
requests per runtime, a 20 second request timeout, and 2 MiB request/response
limits. These limits are configuration bounds, not device benchmark results.

Providers have no filesystem, credential store, local storage, or arbitrary
Dart bindings. They receive the requested title and episode identifiers and an
empty settings object. Their only exposed network interfaces are `fetch` and
`XMLHttpRequest`, both backed by `ProviderFetchBridge`. The bridge enforces
public destination resolution, HTTPS, bounded requests and responses, redirect
validation, and runtime-local cookie storage (cookies are not shared between
provider runtimes). Response bytes remain binary-safe through `arrayBuffer()`;
`text()` and `json()` decode on demand. Gzip and deflate responses are decoded;
Brotli responses fail explicitly because the current Dart runtime has no
bundled Brotli decoder. Abort signals stop result delivery, while the bounded
Dart HTTP operation itself may continue until its request timeout. Providers
can still send the title identifiers they receive to any public HTTPS host;
that is part of the provider capability and should be considered when enabling
a repository.

`NetworkDestinationValidator` rejects non-public IPv4 and IPv6 destinations and
pins Dart HTTP sockets to the addresses checked before connecting. Each
redirect is validated separately. HTTPS uses the normal verified TLS handshake
and checks certificates against the original hostname while connecting to the
pinned address. This covers provider fetches and plugin metadata, TMDB,
OpenSubtitles, and subtitle downloads.

Stremio add-ons ([`docs/playback/stremio-addons.md`](playback/stremio-addons.md))
are JSON services: none of their code runs. Their manifests, answers and
redirects use the same validator, HTTPS only, and their streams go through the
same `SourcePreparer` as provider results. Their links can hold tokens and are
kept in secure storage.

Images are outside that validator. TMDB artwork is loaded only from
`https://image.tmdb.org` and kept in a disk cache (`ArtworkCache`,
`lib/src/widgets/artwork_image.dart`); its downloader (`ArtworkFileService`)
follows at most three redirects and only to that host, caps a file at 8 MiB,
and names cached files with a random id plus an image extension from a fixed
list, never from the response (the stock downloader derived the extension
from the Content-Type subtype, which can contain `../`). Add-on logos from
catalog and manifest data load through Flutter's image loader, uncached, and
only from HTTPS hostnames (no IP literals or local names,
`PluginLogo.isLoadableLogo`); a hostname that resolves to a private address
is not caught there, which allows at most a blind GET with no data returned.

Provider results pass through `StreamNormalizer`, `StreamValidator`, and
`SourcePreparer` before native playback. Provider-supplied media headers are
preserved in the canonical source and passed through `VideoPlayerController`
to the engine. HLS and DASH format hints are carried into the `video_player`
API. On Android, HTTPS sources open on Media3 first. Other schemes, torrents
(through the streamer's loopback URL), and sources Media3 cannot decode open on
MediaKit/libmpv. Other platforms use Flutter's registered video player.

Android's app-wide `usesCleartextTraffic` override is removed. Android's
cleartext policy cannot safely enumerate dynamically discovered provider
domains. Media3 follows that policy; libmpv uses its own network stack and
does not. HTTP media URLs remain eligible on libmpv after public-address
preflight because some providers require them.

## Native media requests (SEC-01)

`SourcePreparer` checks that a stream's host resolves to public addresses
before the URL is handed to a native engine. Media3 and libmpv then do their
own networking, including HTTP redirects and HLS/DASH playlist entries
(variant playlists, segments, keys). A hostile provider or a compromised
stream host could use those to make the player send requests to a private or
local address on the viewer's network (a router admin page, a local
service). Such a request carries no Reelish data beyond the URL and the
provider's own headers, and the response is fed to a media decoder, not
returned to the provider: blind request forgery, not data theft.

### libmpv: every destination is checked

Neither libmpv nor FFmpeg can ask the app about a redirect, but both can use
an HTTP proxy. `StreamRequestGuard`
([`stream_request_guard.dart`](../lib/src/services/stream_request_guard.dart))
is one, on `127.0.0.1`, and `MediaKitVideoPlayer.proxyFor` hands it to
libmpv's `http-proxy` option before a stream opens. libmpv sends every
http(s) connection through it: the first request, each redirect, each
playlist entry.

- The guard resolves the host once, keeps only public addresses and connects
  to those, so a name cannot resolve elsewhere after the check. Anything
  else is answered 403 and nothing connects.
- HTTPS is tunnelled (`CONNECT`): TLS stays between FFmpeg and the stream
  host, and the guard sees only the host name. Plain HTTP is passed on one
  request per connection, so the next request is checked again.
- Random credentials, made at each launch, keep other apps on the device
  from using the port.
- It runs on its own isolate, so calls into libmpv that block the main one
  cannot stall it. Before each stream it is asked for a connection, and
  replaced if it no longer answers.

What it does not cover: protocols with no HTTP proxy (RTMP, RTSP, SRT, UDP,
MMS), whose first host alone is checked; the torrent engine's peer, tracker
and DHT traffic; and a launch where no loopback port could be opened (libmpv
then connects directly, as before the guard).

### Media3: private addresses are refused

On Android, `https` streams open on Media3 first. Its plugin follows
redirects itself and offers no hook, but it connects through
`HttpURLConnection`, which asks Java's default `ProxySelector` before every
new connection, redirects and playlist entries included.
`PrivateAddressGuard`
([`PrivateAddressGuard.kt`](../android/app/src/main/kotlin/com/example/onfeed/PrivateAddressGuard.kt))
is that selector: it resolves the host and refuses the connection when any
address is not public, and otherwise leaves the answer to the selector
Android installed, so the device's proxy settings still apply. It is
installed again each time Media3 is selected, because Android replaces the
selector when proxy settings change. Its address rules repeat
`NetworkDestinationValidator`'s; change both together.

The refusal must be a `ProtocolException`: `HttpURLConnection` retries any
other exception thrown there without end, and after a dead proxy it tries a
direct connection.

What remains: the host is resolved once for the check and again for the
connection. Android caches the answer for about two seconds in between, so a
name that changes its address in that moment (DNS rebinding) is made
unlikely, not impossible. Media3 also still needs HTTPS with a certificate
the device trusts. `media3_request_guard_test` covers this on an emulator.

Other mitigations:

- Every URL a provider returns is checked for scheme and public destination
  before playback, so a provider cannot point the player straight at a
  private address.
- Provider scripts can only make network requests through the validating
  fetch bridge.
- Provider code is pinned by hash and changed code needs approval (see
  above), which limits a repository's ability to start sending hostile
  results silently.
- Install only repositories you trust.

Revisit this if Reelish ever handles credentials, or runs on networks where
local services must be protected (managed or enterprise devices).
