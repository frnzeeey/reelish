# Getting Started poster

A 4:5 onboarding poster that takes a new viewer from download to their first
play. It is built for Facebook, Discord and the website's onboarding section,
and can also be printed.

| Folder | Contents |
|---|---|
| `exports/` | `reelish-getting-started-4x5.png` (2160 x 2700) and `reelish-getting-started-4x5.pdf` (one 1080 x 1350 px page, vector text, Montserrat embedded) |
| `source/poster.html` | The editable source: HTML and CSS with live text. Open it in a browser to preview it |
| `source/export.ps1` | Rebuilds both exports with Microsoft Edge (headless) |
| `source/assets/` | The horizontal wordmark and the emblem (unchanged brand assets), and Montserrat with its OFL licence |
| `source/artwork/` | Sample artwork from Blender open movies, used in the screenshots (credits below) |
| `screenshots/raw/` | Every screen rendered for the guide, at 3x (1179 x 2556 portrait) |
| `exports/series/` | The step-by-step series: six 4:5 posters, each as PNG (2160 x 2700) and PDF, plus `reelish-getting-started-series.pdf` with all six |
| `source/series.html` | Editable source of the series (open it to see all six; add `#p1` to `#p6` to see one) |
| `source/export-series.ps1` | Rebuilds the series exports |

The PDFs are not in the repository (about 36 MB); the export scripts rebuild
them into `exports/`, which git ignores for PDFs.

## The series

One poster per step, each built around a large real screen. Numbered markers
on the screen match the numbered instructions beside it.

| # | Poster | Screens |
|---|---|---|
| 1 | Download & install: Android, Android TV and Google TV, Windows | none (platform cards) |
| 2 | Accept the terms | `01_before_you_start` |
| 3 | Sign in with Trakt, then genres (optional) | `02_sign_in`, `04_genres` |
| 4 | Add a source: Settings › Plugins › Browse the library | `07_settings`, `08_plugins_empty` |
| 5 | Find a title, press Play | `10_details`, plus the top of `05_search` (cropped above its source status) |
| 6 | Enjoy the show: source, subtitles, playback settings, then Watch together, My list sync, themes | `13_player_controls`, `14_player_sources` |

The player shots use two real Big Buck Bunny clips (720p and 360p), so the
player offers its source chip and **Playback source** list.

## The onboarding steps covered

Each step was checked against the code, the in-app Help (`lib/src/support/help_content.dart`),
the README and the live website.

| # | Step | Required? | What the user sees |
|---|---|---|---|
| 1 | Download from reelishofficial.netlify.app or GitHub Releases, then install. Android: `reelish.apk`, allowing installs from this source if asked. Android TV and Google TV: the same APK, with Unknown sources allowed for the app that opens it. Windows 10 and 11 (64-bit): `Reelish-Setup-x64.exe`; if SmartScreen asks, choose More info › Run anyway | Required | Outside the app |
| 2 | Read the privacy policy and terms of use, tick both, then **Agree and continue** | Required (first launch) | **Before you start** (`first_run_consent_screen.dart`) |
| 3 | Sign in with Trakt (**Continue with Trakt**; on a TV, **Sign in with Trakt** shows a code to approve on another device). There is no guest mode | Required | **Sign in to Reelish** (`sign_in_screen.dart`) |
| 3b | Pick genres, or **Skip for now** (full screen, or from Home's **Choose genres** card) | Optional | **What do you love watching?** |
| 4 | Add a source: phone **Settings › Plugins › Browse the library** (TV and Windows: Plugins in the side menu), then **Install** a collection. Reelish ships without sources | Required to play | **Plugins**, **Community Library** |
| 5 | Browse Home or Search, open a title and press **Play movie** (or an episode). Automatic stream selection is on by default; the player's source list switches streams | Required | Title page, then the player |
| — | Watch together (8-digit code, join from Together), Trakt watchlist sync (Settings › Profile and account), themes (Settings › Appearance) | Optional, "When you're ready" | — |

Pressing Play with no plugin installed opens **Add a source to watch**
(`11_play_without_source.png`). The guide prevents this by putting step 4
before step 5.

## Screenshots

All screens are real Reelish renders, not mock-ups.
`integration_test/onboarding_shots_test.dart` draws them with the app's own
widgets in the real Flutter engine on Windows, with the app's fonts, the
phone layout and the default Living Room theme. Only the network is faked:
a signed-in test account (`alex`) on the Reelish API, and TMDB answering with
Blender open movies. Their artwork is served from `source/artwork/` in place
of image.tmdb.org. The player plays a real Big Buck Bunny clip through
libmpv.

| File | Used in the poster |
|---|---|
| `01_before_you_start.png` | Step 2 |
| `02_sign_in.png` | Step 3 |
| `03_home_new_account.png` | Not used (Home before a source is added) |
| `04_genres.png` | Not used (the genre step is named in step 3's text) |
| `05_search.png` | Not used: with no plugin installed, its top result reads "Your providers listed no sources", which would contradict step 4 |
| `07_settings.png` | Not used |
| `08_plugins_empty.png` | Step 4 |
| `09_plugin_library.png` | Not used: it lists third-party collections by name, and an official poster should not single any out |
| `10_details.png` | Step 5 |
| `11_play_without_source.png` | Not used |
| `12_player.png`, `13_player_controls.png` | Single poster hero (13); series poster 6 (13) |
| `14_player_sources.png` | Series poster 6 |

Sample data is honest: real titles, years and runtimes, with no votes or
ratings, because TMDB's numbers were not available. Home's rows favour
releases from the last year, so the older open movies are reached through
Search, as a viewer would find them.

Regenerate the screenshots (Windows, about two minutes):

```sh
flutter test integration_test/onboarding_shots_test.dart -d windows \
  --dart-define=SAVE_SHOTS="$PWD/docs/marketing/getting-started-poster/screenshots/raw" \
  --dart-define=SHOT_ART="$PWD/docs/marketing/getting-started-poster/source/artwork"
```

Then rebuild the exports:

```powershell
powershell -ExecutionPolicy Bypass -File docs/marketing/getting-started-poster/source/export.ps1
```

## Design

- Palette: the Brand Guidelines' recommended #D17B5B family (terracotta,
  apricot, cream, espresso, sage) on base #14110E. This palette is still a
  pending decision in the guidelines. The screenshots keep the shipped
  Living Room theme.
- Type: Montserrat only. The wordmark and emblem are the existing image
  assets, used unaltered.
- Rings mark the one control to tap in each screen. Their positions are in
  the screenshot's own pixels (the `--x/--y/--w/--h` values in
  `poster.html`).

## Credits

Sample artwork, all from Wikimedia Commons:

- Big Buck Bunny: poster and film still, © Blender Foundation, CC BY 3.0
- Sintel and Tears of Steel: © Blender Foundation, CC BY 3.0
- Spring, Sprite Fright and Charge: © Blender Foundation / Blender Studio, CC BY 4.0
- Cosmos Laundromat: poster CC BY 4.0, still CC BY-SA 4.0
- The playback clip is from test-videos.co.uk (Big Buck Bunny, CC BY 3.0)

Montserrat is © The Montserrat Project Authors, under the SIL Open Font
License (`source/assets/fonts/Montserrat-OFL.txt`).
