# Changelog

This changelog lists user-visible changes in Boltun. It follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- Format messages with buttons or keyboard shortcuts: bold, italic, strikethrough, headings, links, code, quotes and lists.

### Fixed

- Paste screenshots and copied images into the message field with ⌘V, including images copied together with their web address.

### Changed

- Give Boltun a black app icon with a lightning bolt cut into a speech bubble.
- Use 14.25-point text for messages and the composer at 100% zoom, with larger channel names, avatars and buttons. The sidebar and thread pane now adapt to zoom and window width.
- Smooth mouse wheel scrolling at the display’s refresh rate in channels, threads and the sidebar. Prepare nearby messages in the background and pause hover actions during scrolling.
- Manual scrolling cancels pending jumps. Loading history no longer leaves a scroll target that can pull the conversation back later.

## [0.10.1] - 2026-12-19

### Security

- Isolate server sessions, credentials and image requests across hosts, ports and installation paths. External Markdown images open on click.
- Keep pending thread and post navigation with the original session and reject ambiguous server links.

## [0.10.0] - 2026-12-19

### Added

- Install Boltun on Apple Silicon with `brew install --cask malkafen/tap/boltun`.
- Share selected conversations with a read-only agent using an expiring link. Choose history, new messages or triggers.
- Expand previous message versions, copy their text or review it in the editor before saving.
- Create public and private channels, add team members and start or reopen group conversations.
- Click a channel row to open a joined channel or see its details before joining.
- Save messages for later across teams and browse pinned messages in a channel.
- Open profiles, links and attachments directly from pinned messages, saved messages and search results.
- Restore unsent text drafts in channels, direct messages and threads after restarting Boltun.
- Preview files in posts and drafts, enlarge Markdown images and follow web links in integration cards.
- Preview Markdown, quote a message and forward a link with an optional comment.
- Jump from message timestamps, open pinned and saved lists from message labels, and copy code blocks.
- Type `/` to browse and run commands from the current Mattermost server.
- Open profiles from sidebar avatars and access conversation, category, team and server actions from sidebar menus.
- View the edit history of your own messages and set reminders for posts and replies.
- Open profiles from direct message headers and introductions. Click conversation titles for options, descriptions for details and muted bells to unmute.
- Mark a channel message as unread and sync the read position across devices.
- Open profiles from thread participant avatars, reaction lists and acknowledgements.

### Changed

- Open links to messages and conversations on the current server inside Boltun.
- Reuse avatars and custom emoji across launches, limit inactive channel history in memory,
  and combine repeated navigation writes and read receipts.
- Muted conversations show mentions in the channel list and stay silent. Their mentions no
  longer count toward team, server or Dock badges.
- Boltun stores preferences in `~/.config/boltun/` and navigation state in
  `~/.local/share/boltun/`. It copies existing settings on upgrade.
- Keep search results up to date across channel switches and open older file results in a thread.
- The local installer verifies the app signature before replacing an existing installation.

### Fixed

- Keep the main window responsive while macOS asks for Keychain access.
- Open older saved messages and search results in the thread pane even when the original
  post is outside the loaded history.
- Keep failed burn-on-read messages separate from ordinary drafts so they can be retried safely.
- Respect the selected download folder and remove temporary Quick Look files when switching
  servers or quitting.
- Restore conversations and sessions more reliably after reconnecting on macOS Sequoia.

## [0.9.2] - 2026-10-26

### Changed

- Mentions in muted channels and teams show a badge without triggering a notification.

### Fixed

- Mark the open channel as read when you return to it.

## [0.9.1] - 2026-10-26

### Added

- Choose which messages, thread replies and keywords trigger notifications for each account.
  Settings sync with Mattermost.

## [0.9.0] - 2026-10-26

### Added

- Open images at full resolution in a zoomable viewer.

### Changed

- Muted channels and teams send notifications only when someone mentions you directly.

### Fixed

- Move the pointer onto the reaction popover without closing it and see everyone who reacted.
- Keep mentions that arrive while Boltun recounts unread messages in muted channels.

## [0.8.1] - 2026-10-25

### Fixed

- Exclude muted channels and teams from the Dock badge unless someone mentions you directly.

## [0.8.0] - 2026-10-25

### Added

- Hover over a reaction to see who reacted.

## [0.7.2] - 2026-10-25

### Fixed

- Keep the server sidebar clear of the window title bar.

## [0.7.1] - 2026-10-25

### Added

- Published [performance benchmarks](docs/benchmark.md) comparing Boltun with Mattermost Desktop.

### Fixed

- Keep new messages in view when the conversation is scrolled to the bottom.

## [0.7.0] - 2026-10-25

### Added

- Browse channel files, view member profiles and open the channel member list.
- Jump to unread messages or the latest post from the conversation view.

## [0.6.0] - 2026-10-25

### Added

- See read receipts on your direct and group messages.
- Reorder channels and categories by dragging them or using the sidebar menu.

## [0.5.1] - 2026-10-24

### Fixed

- Prevent a crash when the single sign-on window finishes authentication.

## [0.5.0] - 2026-10-24

### Added

- Configure notifications per channel and mute teams locally.
- Mark messages as important or urgent, request acknowledgements and send burn-on-read
  messages on servers that support them.

## [0.4.0] - 2026-10-24

### Added

- See who is online, set your own status and follow or unfollow threads.

## [0.3.0] - 2026-10-24

### Added

- Read replies in collapsed threads, reorder teams and pin favorites.

## [0.2.1] - 2026-10-24

### Fixed

- Truncate long team names so they fit in the sidebar header.

## [0.2.0] - 2026-10-24

### Changed

- Switch teams from the left sidebar and choose a server from a dropdown menu.

## [0.1.0] - 2026-10-24

### Added

- First native macOS release with multiple Mattermost servers, real-time messages, threads,
  search, Markdown, file attachments and desktop notifications.

[Unreleased]: https://github.com/malkafen/boltun/compare/v0.10.1...HEAD
[0.10.1]: https://github.com/malkafen/boltun/compare/v0.10.0...v0.10.1
[0.10.0]: https://github.com/malkafen/boltun/compare/v0.9.2...v0.10.0
[0.9.2]: https://github.com/malkafen/boltun/compare/v0.9.1...v0.9.2
[0.9.1]: https://github.com/malkafen/boltun/compare/v0.9.0...v0.9.1
[0.9.0]: https://github.com/malkafen/boltun/compare/v0.8.1...v0.9.0
[0.8.1]: https://github.com/malkafen/boltun/compare/v0.8.0...v0.8.1
[0.8.0]: https://github.com/malkafen/boltun/compare/v0.7.2...v0.8.0
[0.7.2]: https://github.com/malkafen/boltun/compare/v0.7.1...v0.7.2
[0.7.1]: https://github.com/malkafen/boltun/compare/v0.7.0...v0.7.1
[0.7.0]: https://github.com/malkafen/boltun/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/malkafen/boltun/compare/v0.5.1...v0.6.0
[0.5.1]: https://github.com/malkafen/boltun/compare/v0.5.0...v0.5.1
[0.5.0]: https://github.com/malkafen/boltun/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/malkafen/boltun/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/malkafen/boltun/compare/v0.2.1...v0.3.0
[0.2.1]: https://github.com/malkafen/boltun/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/malkafen/boltun/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/malkafen/boltun/releases/tag/v0.1.0
