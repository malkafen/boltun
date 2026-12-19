# Boltun — contributor guide

Boltun is a native macOS client for Mattermost, written in Swift (AppKit + SwiftUI). It replaces the Electron-based
[mattermost/desktop](https://github.com/mattermost/desktop) for text messaging across multiple servers. It talks to the
Mattermost REST API v4 and WebSocket directly; there is no web view.

## Rules

- **English only** for code, identifiers, docs, commit messages, PRs and releases.
- No comments in source code. Make the code self-explanatory with naming and small functions.
- Swift 6 language mode, strict concurrency. UI state is `@MainActor`.
- Dark appearance only (`.preferredColorScheme(.dark)` / `NSAppearance(named: .darkAqua)`).
- Maximize test coverage. Every new type or behavior gets tests (Swift Testing: `import Testing`, `@Test`, `#expect`).
- Prefer performance and low resource use: lazy lists, no polling, cache images, avoid needless re-rendering.
- Audio/video calls are out of scope.

## Contributing

- **Short, clear errors.** Tell the user what failed and how to fix it in one line when possible.
  Keep detailed troubleshooting in the docs.
- **One topic per PR.** Branch from `main`, keep the diff small and merge only after CI passes.
  Never push directly to `main`.
- **Docs and changelog in the same PR.** For every user-visible change, update `README.md` or the
  relevant page in `docs/` and add a short entry under `## [Unreleased]` in [CHANGELOG.md](CHANGELOG.md).
  Refresh the screenshots in `docs/screenshots/` when the main screens change.
- **Check the diff for private data.** Use sample accounts and example addresses. Keep real server
  names, credentials, messages and personal data out of code, logs and screenshots.
- **Before a PR**, run the build, tests and coverage checks below on macOS. For packaging changes,
  also run `scripts/build-app.sh` followed by `scripts/test-install.sh`.
- **Group changes into releases.** At release time, move the unreleased entries into a dated
  version section and update the comparison links. A `vX.Y.Z` tag on `main` triggers the
  [release workflow](.github/workflows/release.yml). Check that the Apple Silicon ZIP and its
  SHA-256 checksum are downloadable and match.

## Layout

| Target | Purpose |
| --- | --- |
| `BoltunKit` | Models, REST client (`APIClient`), WebSocket (`RealtimeClient`), state (`ServerSession`, `AppModel`), storage. No UI. |
| `BoltunMarkup` | Mattermost markdown → `AttributedString`, emoji, mentions. |
| `BoltunUI` | SwiftUI/AppKit views, windows, menus, notifications, dock badge. |
| `Boltun` | Executable entry point only. |

Tests live in `Tests/<Target>Tests`. Network is mocked with `HTTPTransport` / `WebSocketConnector` fakes.

## Building and testing

Swift is only available on the macOS build host. Sync the working tree and run commands there:

```bash
MAC_DIR=boltun-<yourname> scripts/mac.sh 'swift build'
MAC_DIR=boltun-<yourname> scripts/mac.sh 'scripts/test.sh'
MAC_DIR=boltun-<yourname> scripts/mac.sh 'scripts/coverage.sh'
MAC_DIR=boltun-<yourname> scripts/mac.sh 'scripts/build-app.sh'
```

Use a distinct `MAC_DIR` per parallel worker so builds do not collide.

## Test servers

Two Mattermost servers run in Docker on the Linux dev host (`scripts/testenv/up.sh`):

- `http://192.168.15.101:8065` (3 teams) and `http://192.168.15.101:8066` (2 teams)
- user `boltun` / `Boltun-pass1` (system admin), sample users `sysadmin` / `Sys@dmin-sample1`
- `scripts/testenv/chatter.py <url> <count> <delay>` posts live traffic (mentions, DMs, markdown) as `sysadmin`.
- `scripts/testenv/demo.py <url>` seeds the `Northwind` demo team (people, avatars, channels, a thread, reactions, an
  image, DMs) used for the README screenshots in `docs/screenshots`; it needs ImageMagick and runs once per server.

A third server runs the Enterprise Edition image (`scripts/testenv/enterprise.sh`) at `http://192.168.15.101:8067`. It
carries the built-in Entry license, so licensed features such as post acknowledgements and burn-on-read messages work.
It has teams `alpha` and `beta` and users `boltun`, `sysadmin` and `user1` / `User1-pass1`.
