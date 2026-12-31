# Reelish documentation

Technical documentation for developers and AI coding assistants. For what
Reelish is and how to install it, see the root [README](../README.md).

**New here?** Start with [onboarding](development/onboarding.md), then the
[architecture overview](architecture/architecture-overview.md).

**Looking for something specific?** Use the
[codebase index](codebase/codebase-index.md) for the main components, or
search the generated references below: every file, class and function in
`lib/` is listed A–Z with its location.

## Architecture

| Page | What it covers |
|---|---|
| [Architecture overview](architecture/architecture-overview.md) | Layers, startup, choosing the interface, navigation, state; diagrams |
| [Data flow](architecture/data-flow.md) | Catalog rows, library and Continue watching, details, search, settings |
| [Design patterns](architecture/design-patterns.md) | The patterns the code uses and why |
| [Platform architecture](architecture/platform-architecture.md) | Shared versus per-platform code, the platform matrix, native channels |

## Codebase reference

| Page | What it covers |
|---|---|
| [Codebase index](codebase/codebase-index.md) | The main components, A–Z |
| [Directory reference](codebase/directory-reference.md) | Every folder, A–Z |
| [File reference](codebase/file-reference.md) | *Generated.* Every `lib/` file: purpose, declarations, imports, importers, tests |
| [Class reference](codebase/class-reference.md) | *Generated.* Every type, A–Z: role, location, relations, reach |
| [Function reference](codebase/function-reference.md) | *Generated.* Functions and methods, A–Z, with signatures |
| [Dependency map](codebase/dependency-map.md) | *Generated.* Folder graph, most depended-on files, package usage |

## Features

| Page | What it covers |
|---|---|
| [Feature index](features/feature-index.md) | Every feature mapped to its code, data and tests |
| [Caching](features/caching.md) | TMDB response and artwork caches: policies, decision, measurements |
| [Universal Search](features/universal-search.md) | Movies, series, people and collections in one search: requests, ranking, filters, provider sources, cost |
| [Together](features/together.md) | The social home: audit, what the data supports, sections, where every feature went, states, look |
| [Reelish Connect](features/reelish-connect.md) | Sharing: one link and QR engine for invitations, friend codes, titles and parties; link pages, referrals, QR safety, security, cost, deployment, status |
| [Watch Party](features/watch-party.md) | Reliability audit, how actions reach the room, presence and reconnection, reactions, chat, invitation links, cost |
| [Plugin Manager](features/plugin-manager.md) | Provider audit, collection and provider pages, compatibility, source trust, update check, security |
| [Stremio add-ons](playback/stremio-addons.md) | Installing add-ons for streams, what is supported, lookups, link storage, limits |
| [Reelish Wrapped](features/wrapped.md) | The yearly recap: data sources, counting rules, personality rules, coverage, story, share cards and export, privacy, cost |
| [Notifications](features/notifications.md) | New episodes, My list updates, people and collections followed, reminders, quiet hours and summaries: how checks run, deduplication, privacy, cost |
| [Usage statistics](features/analytics.md) | Opt-in Firebase Analytics on Android: events, privacy, setup, DebugView, cost |
| [Account badges](backend/badges.md) | Founder and Supporter: where each comes from, and why neither is a permission |
| [Entitlements](backend/entitlements.md) | Free, Supporter and Founder: one rule for every supporter perk, and how to add one |
| [Supporters](backend/supporters.md) | The Supporter Badge: Buy Me a Coffee webhooks, supporter codes, reviews, setup |
| [App themes](features/supporter-themes.md) | Supporter app themes: the accent and profile they set, entitlement, saving, rendering |
| [Spotlight animations](features/spotlight-animations.md) | The Home Spotlight's six animation presets (two free, four for Supporters): how they move on phone and Windows, the perk, saving, adding one |
| [App icons](features/app-icons.md) | Launcher icon switching, the free and supporter icons, and their assets |
| [Launch screen](features/launch-screen.md) | The system and Flutter splash on each platform, and the Founder's Sovereign Crest splash |
| [Profile card and viewing statistics](features/profile-card.md) | The profile card's backgrounds, colour and effects (free and supporter), and the private viewing statistics |
| [Avatar frames](features/avatar-frames.md) | The Supporter avatar frame collection, the Founder's Sovereign frame, limited editions, and how they are drawn |
| [Avatar frames API](backend/frames.md) | Who may wear which frame, cross-device sync, limited-edition collecting, Watch Party |
| [Trakt profile](features/trakt-profile.md) | The Trakt username and avatar on every device: storage, refresh, failures, cost |
| [Icon system](design/icon-system.md) | Reelish's own icons: design rules, solid forms, how to add one, the gallery |
| [Brand identity and guidelines](brand/Reelish_Brand_Identity_and_Guidelines.md) | Brand strategy, audit findings, logo, palette with contrast, type, voice, ecosystem, guidelines and open decisions (Word and PDF beside it) |
| [Getting Started poster](marketing/getting-started-poster/README.md) | The 4:5 onboarding poster: exports, editable source, real screenshots and how to regenerate them, and the verified first-time steps |
| [Content advisory](features/content-advisory.md) | The age rating card at playback start: TMDB coverage, sourcing rules, behaviour |
| [Crash reporting](features/crash-reporting.md) | Opt-in Crashlytics on Android, the Windows error log, what is reported, testing, symbols |
| [UX redesign plan](REELISH_UX_REDESIGN_PLAN.md) | Audit, feature inventory, proposed navigation and the phased redesign roadmap |
| [Home discovery audit](discovery/DISCOVERY_AUDIT.md) | Every Home section: source, overlap, cache, recommendation; the proposed hierarchy |
| [Genre onboarding and discovery preferences](discovery/DISCOVERY_IMPLEMENTATION_REPORT.md) | First-run genre step, Home card, genre rows, preferences sync, personalisation switch, tests |
| [Personalised discovery](personalized-discovery/PERSONALIZED_DISCOVERY_ARCHITECTURE.md) | On-device recommendations: audit, components, data flow, cold start, limits |
| [Recommendation scoring](personalized-discovery/RECOMMENDATION_SCORING_MODEL.md) | Viewing status, weights, genre affinity, seeds, score terms, rows, diversity, feedback |
| [Personalisation data](personalized-discovery/PERSONALIZATION_DATA_MODEL.md) | What is stored per account, JSON shapes, account isolation, privacy, sync analysis |
| [Discovery TMDB usage](personalized-discovery/TMDB_API_OPTIMIZATION.md) | Requests per refresh, caching, bounding, failure handling |
| [Discovery test report](personalized-discovery/PERSONALIZED_DISCOVERY_TEST_REPORT.md) | Scenarios, results, what was not verified |
| [Discovery changelog](personalized-discovery/IMPLEMENTATION_CHANGELOG.md) | Files created and changed, decisions, follow-ups |
| [Continue watching](intelligent-continue-watching/CONTINUE_WATCHING_ARCHITECTURE.md) | Progress checkpoints, resume, completion, up next, start over, per-account history; diagrams |
| [Playback progress data](intelligent-continue-watching/PLAYBACK_PROGRESS_DATA_MODEL.md) | Stored keys and JSON shapes, derived rules, the per-account migration |
| [Cross-device sync](intelligent-continue-watching/CROSS_DEVICE_SYNC_STRATEGY.md) | Sync through the Reelish API: ordering, conflicts, offline outbox, free-tier budget |
| [Continue watching tests](intelligent-continue-watching/CONTINUE_WATCHING_TEST_REPORT.md) | Tests, results, what was not verified |
| [Continue watching changelog](intelligent-continue-watching/IMPLEMENTATION_CHANGELOG.md) | Files created and changed, decisions, limitations |
| [Custom collections](custom-collections/CUSTOM_COLLECTIONS_ARCHITECTURE.md) | Collections, folders and smart collections on phone, TV and Windows; data and UI flow |
| [Collection data](custom-collections/COLLECTION_DATA_MODEL.md) | Stored records and JSON shape, constraints, ordering, deletion marks, migration |
| [Collection sync](custom-collections/COLLECTION_SYNC_STRATEGY.md) | Local-first storage and sync through the Reelish API: ordering, conflicts, Trakt, free-tier budget |
| [Smart collections](custom-collections/SMART_COLLECTIONS_SPECIFICATION.md) | Recently added, My list, Not started, Finished: sources, rules, edge cases |
| [Collections tests](custom-collections/CUSTOM_COLLECTIONS_TEST_REPORT.md) | Tests, results, what was not verified |
| [Collections changelog](custom-collections/IMPLEMENTATION_CHANGELOG.md) | Files created and changed, decisions, limitations |
| [Friends: audit](friends-activity/CURRENT_ARCHITECTURE_AUDIT.md) | Phase 0: what exists to reuse, sources of truth, what is missing |
| [Friends: requirements](friends-activity/FEATURE_REQUIREMENTS.md) | Social profile, friends, recommendations, shared collections, now watching, privacy settings |
| [Friends: architecture](friends-activity/TECHNICAL_ARCHITECTURE.md) | Backend choice, components, request flows, playback and collections integration |
| [Friends: schema](friends-activity/DATABASE_SCHEMA.md) | D1 tables (migration 0013), indexes, state transitions, retention |
| [Friends: security and privacy](friends-activity/SECURITY_AND_PRIVACY.md) | Threat model, defaults, revocation, testing approach |
| [Friends: free-tier costs](friends-activity/FREE_TIER_COST_ANALYSIS.md) | Cloudflare and Firebase limits, per-user estimates, 100–5,000 user scenarios |
| [Friends: plan](friends-activity/IMPLEMENTATION_PLAN.md) | Phases and the decisions that need approval |
| [Friends: progress](friends-activity/IMPLEMENTATION_PROGRESS.md) | What each phase changed, deviations, where it is deployed |
| [Friends: testing report](friends-activity/TESTING_REPORT.md) | Tests per phase, results, what was not verified |
| [Private messages](messaging/README.md) | 1:1 messages with friends: mailboxes, delivery and acknowledgement, local storage, security, free-tier quotas and costs, protocol, limitations |
| [Friends: final audit](friends-activity/FINAL_AUDIT.md) | Security review of every route, fixes, accepted risks, cost against the code as built |
| [Friends: deployment guide](friends-activity/DEPLOYMENT_GUIDE.md) | Taking Friends to production: migrations, deploy, smoke test, rollback |

## Playback

| Page | What it covers |
|---|---|
| [Playback architecture](playback/playback-architecture.md) | The pipeline from Play to picture, the play request flow, recovery |
| [Intro and outro audit](player/INTRO_OUTRO_AUDIT.md) | The player and IntroDB as found: identity, seeking, engines, the API's real shape |
| [Intro and outro skipping](player/INTRO_OUTRO_IMPLEMENTATION.md) | IntroDB integration, validation, skip rules, button, settings, cache, tests, limits |
| [Playback lifecycle](playback/playback-lifecycle.md) | The player session: opening, playing, subtitles, episodes, closing |
| [Provider integration](playback/provider-integration.md) | Repositories, script approval, the QuickJS sandbox, discovery |
| [Player engines](playback/platform-player-engines.md) | Media3 and libmpv, selection, the engine gate, torrents |
| [Quality prioritization](playback/quality-prioritization.md) | Choosing sources by resolution: what Reelish can know, the device target, ranking, fallback, platform limits |
| [Audio tracks](playback/audio-tracks.md) | Dual audio: discovery, naming, switching, engine support and limits |
| [Troubleshooting](playback/troubleshooting.md) | Symptoms mapped to code and logs |
| [Player memory](playback/memory.md) | Measuring memory over repeated opens; the semantics leak and PlayerSlider |

Playback audit (2026-11-13, static review of v1.33.1; findings await review):

| Page | What it covers |
|---|---|
| [Audit: architecture overview](playback-audit/PLAYBACK_ARCHITECTURE_OVERVIEW.md) | Verified components, lifecycle and failure diagrams, invariants, platform matrix |
| [Audit: report](playback-audit/PLAYBACK_AUDIT_REPORT.md) | Findings PB-01 to PB-15 with evidence, failure scenarios, answers |
| [Audit: performance](playback-audit/PLAYBACK_PERFORMANCE_REPORT.md) | Stage model, timeout budget, bottlenecks, metrics and targets |
| [Audit: test strategy](playback-audit/PLAYBACK_TEST_STRATEGY.md) | Existing coverage, gaps, fake-engine harness, device and stress tests |
| [Audit: remediation roadmap](playback-audit/PLAYBACK_REMEDIATION_ROADMAP.md) | Phased fixes with dependencies, risks and definitions of done |
| [Audit: deep audit 2026-11-21](playback-audit/DEEP_AUDIT_2026-11-21.md) | Measured provider waits: lookups that hold runtime slots (PB-01), slow top providers (PB-02); fixes and results |
| [Reliability and optimization report](playback-audit/RELIABILITY_OPTIMIZATION_REPORT.md) | Checkpoint log of the 2026-11 reliability initiative: baseline, fresh lookups for link refresh (PB-05), later checkpoints |

Playback audit (2026-11-20, runtime investigation on Windows; follows the one above):

| Page | What it covers |
|---|---|
| [Playback audit](REELISH_PLAYBACK_AUDIT.md) | Windows audio track names from real media, root causes, findings PB-16 to PB-21, status of PB-01 to PB-15 |
| [Implementation plan](REELISH_PLAYBACK_IMPLEMENTATION_PLAN.md) | Steps, files, risks, tests and acceptance criteria for the fixes |
| [Final report](REELISH_PLAYBACK_FINAL_REPORT.md) | What changed, measurements before and after, tests run, limits |

## Backend

| Page | What it covers |
|---|---|
| [Reelish API](backend/README.md) | Trakt sign-in, sessions, the TMDB gateway: architecture, API, data, threat model |
| [API operations](backend/operations.md) | Setup, secrets, deploy, rollback, backups, rotation, monitoring, incidents, costs |

## Platforms

| Page | What it covers |
|---|---|
| [Android](platforms/android.md) | Phones and tablets |
| [Android TV](platforms/android-tv.md) | The remote interface |
| [Google TV](platforms/google-tv.md) | Same code as Android TV; what differs on its devices |
| [Windows](platforms/windows.md) | The desktop interface, runner, packaging and updates |

## Development

| Page | What it covers |
|---|---|
| [Onboarding](development/onboarding.md) | First questions answered, reading order |
| [Getting started](development/getting-started.md) | Requirements, first run, builds, commands |
| [Coding standards](development/coding-standards.md) | Style, structure, async, safety rules |
| [Debugging guide](development/debugging-guide.md) | Logs, entry points, common failures, measuring |
| [Testing guide](development/testing-guide.md) | Test kinds, integration tests, writing tests, validation before a commit |
| [Adding features](development/adding-features.md) | Where code goes and what to keep |

## Maintenance

| Page | What it covers |
|---|---|
| [Maintenance guide](maintenance/maintenance-guide.md) | Routine tasks, ownership areas |
| [Documentation standards](maintenance/documentation-standards.md) | Keeping these docs accurate; the `docs_tool` checks |
| [Known issues](maintenance/known-issues.md) | Verified limitations |
| [Technical debt](maintenance/technical-debt.md) | Maintainability observations |

## Reference

| Page | What it covers |
|---|---|
| [Configuration reference](reference/configuration-reference.md) | Local files, defines, version, CI secret names, stored data |
| [Third-party dependencies](reference/third-party-dependencies.md) | Every package, why, where, and how to upgrade |
| [Glossary](reference/glossary.md) | Terms, A–Z |

## Guides and records kept from before

| Page | What it covers |
|---|---|
| [Android TV and Google TV](android_tv.md) | TV detection, focus management, testing, limitations |
| [Reelish for Windows](windows.md) | Install, use, build from source, releases |
| [Releasing](releasing.md) | The release pipeline, secrets, debug symbols, updater |
| [Streaming security](streaming_security.md) | The trust boundary and native media requests (SEC-01) |
| [Code protection](code_protection.md) | Obfuscation and what remains visible |

Audit records describe the codebase at the time they were written; paths
and details in them may have changed since:
[production readiness audit](production_readiness_audit.md),
[production sanity check](production_sanity_check.md),
[Windows readiness audit](WINDOWS_READINESS_AUDIT.md),
[security audit](security/SECURITY_AUDIT.md),
[security remediation](security/SECURITY_REMEDIATION.md),
[API and rate-limit audit](security/API_RATE_LIMIT_AUDIT.md),
[frontend/backend audit](security/FRONTEND_BACKEND_AUDIT.md),
[improvement report](security/IMPROVEMENT_REPORT.md).

## Keeping this accurate

The generated pages are rebuilt from the source:

```sh
dart run tool/docs/docs_tool.dart generate
dart run tool/docs/docs_tool.dart check
```

`check` fails on broken links, missing paths, stale generated pages,
unlinked pages and undocumented files. See
[documentation standards](maintenance/documentation-standards.md).
