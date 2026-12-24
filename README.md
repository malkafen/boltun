# <img src="Tools/AppIcon.png" width="48" height="48" align="center" alt=""> Boltun · Native Mattermost client for macOS

**[Download Boltun for Mac](https://github.com/malkafen/boltun/releases/latest)** · [Install](#install) · [AI agent access](#read-only-agent-access) · [Features](#features) · [Benchmarks](#benchmark-boltun-vs-mattermost-desktop) · [Build from source](#build-from-source)

Boltun is a free, open-source [Mattermost](https://mattermost.com) client for **Apple Silicon Macs running macOS 15 or later**.
Keep several servers open in one window, follow threads beside your channel and get native notifications for mentions and direct messages.

**Let an AI agent watch your channels without handing over your account.** Pick channels, click **Start & Copy Link**
and paste the link into Claude Code, Cursor, Codex or any other agent that supports MCP or HTTP. The agent can read
only the channels you selected: live messages, messages that mention you or match your phrases, or channel history.
It cannot post anything. Your Mattermost token stays on the Mac, and access ends when you click **Stop** or the link
expires. [How agent access works](#read-only-agent-access)

In a [three-server benchmark](docs/benchmark.md), Boltun 0.7.0 used **54 MB of memory at idle** and **95 MB after three minutes of live messages**.
[Mattermost Desktop](https://github.com/mattermost/desktop) 6.3.1 used 764 MB and 974 MB in the same test.

<img src="docs/screenshots/main.png" alt="Boltun main window: server and team sidebars, channel list with unread badges, and a channel with markdown, reactions, a thread summary and a highlighted mention" width="860">

| Threads in the right pane | Full-resolution image viewer |
|:--:|:--:|
| <img src="docs/screenshots/thread.png" alt="A reply thread open next to the channel, with a markdown table and a Swift code block" width="420"> | <img src="docs/screenshots/image-viewer.png" alt="An image opened in the zoomable viewer window with zoom, copy, open and download controls" width="420"> |

[View a profile from a direct message](docs/screenshots/direct.png)

## Benchmark: Boltun vs Mattermost Desktop

Boltun is a lightweight alternative to Mattermost Desktop. Its interface is built in Swift with SwiftUI and AppKit.
It connects directly to your Mattermost servers over the REST API and WebSocket, without Electron or a web view.

We ran Boltun 0.7.0 and Mattermost Desktop 6.3.1 on the same three servers. Each run included 35 switches between
channels, teams and servers, a scroll through 1,000 posts and three minutes of live traffic. The table shows the
median of three runs on macOS 27 in an 8 GB virtual machine on an Apple M4 Pro.

| Measurement | Mattermost Desktop 6.3.1 | Boltun 0.7.0 |
|:--|--:|--:|
| Launch until the first channel shows its posts | 1.9 s | 0.55 s |
| Launch until all three servers are connected | 2.1 s | 0.35 s |
| Switch channel, team or server (median) | 113 ms | 99 ms |
| Scroll a 1,000-post channel back to its start | 4.7 s | 3.0 s |
| Memory, idle after launch | 764 MB (12 processes) | 54 MB (1 process) |
| Memory after 3 min of live traffic | 974 MB | 95 MB |
| CPU time for 3 min of live traffic (all cores) | 20.6 s | 2.2 s |
| CPU during the final two minutes at idle | 3.7 % of a core | 0.0 % of a core |
| App size on disk | 292 MB | 14 MB |

Mattermost Desktop was faster at switching teams and returning to a previously opened server.
See the [full results and methodology](docs/benchmark.md), [raw measurements](docs/benchmark)
or [benchmark scripts](scripts/bench/run.sh).

<img src="docs/benchmark-usage.svg" alt="At the end of the chart, Boltun used 98 MB of memory and 11 seconds of CPU time. Mattermost Desktop used 938 MB and 62 seconds." width="860">

## Features

### Servers and teams

- Connect to multiple Mattermost servers, including self-hosted instances. Each server has its own session and unread badges.
- Click the team name for team options or to switch servers. Choose **Manage Servers…** to open server settings.
- In the sidebar, hover over a conversation or category and click **…** for its actions. Right-clicking opens the same menu.
- Click a direct message avatar to view that person's profile without opening the conversation or marking it read. Click the name to open the conversation. Your own avatar opens a menu with your profile, status and settings.
- Sign in with a password, multi-factor authentication, a personal access token or single sign-on (SSO), depending on your server settings.
- Open **Browse Channels** and choose **New Channel** to create a public or private channel. Review its URL and add an optional purpose before creating it.
- Click a row in **Browse Channels** to open a channel you belong to or see its full purpose and URL name before choosing **Join**.
- Drag teams to reorder them or pin favorites above the divider. Use ⌃⌘1–9 to jump to a team and ⌃⌘↑ or ⌃⌘↓ to cycle through teams.
- Click a conversation title for its menu or a muted bell to unmute. Click the description to read the full header and follow links. In a direct message, click the avatar in the header or at the start of the conversation to open the profile.
- Click the member count in a public or private channel and choose **Add Member**. Search the team, select one person and confirm. Mattermost checks your permissions.
- Reconnect automatically when your Mac wakes up.
- In Direct Messages, choose **Group Message**, select 2 to 7 other people and click **Open Group**. Selecting the same people reopens their existing conversation.

### Messages and threads

- Use ⌘+ and ⌘− to zoom the workspace, or choose **Settings → General → Interface zoom**. Press ⌘0 to return to 100%. Messages and the composer use 14.25-point text at 100%.
- In channels, threads and the sidebar, mouse wheel steps follow the display refresh rate, including ProMotion. Trackpad gestures keep their native momentum. Message actions appear when scrolling stops. Turn on **Reduce motion** in macOS to skip wheel smoothing.
- Scroll at any time to stop a jump to a message or the unread line. Older messages load as you approach the top.
- Press ⇧⌘F to search messages. Use ⌘K to jump to a channel or direct message.
- Click a post, thread, joined channel or conversation link on the current Mattermost server to open it in Boltun. Links to other servers open externally.
- Type `/` in a channel, direct message or thread to see server commands. Choose with ↑ or ↓ and complete with Tab or Enter. Add arguments and press Enter to run. Esc closes the list. Type `//help` to post `/help` literally.
- Boltun filters command names locally. Arguments stay in the composer until you run the command.
  Private responses appear above the composer. Dismiss the latest one to see earlier responses. Commands do not open links automatically.
- Read and write Markdown, code blocks, tables, emoji and @mentions. Attach files and open images at full resolution.
- Click a file in a message or a completed upload in your draft to preview it. Use the download arrow to save a document. Click an inline image to enlarge it. External Markdown images appear as links and load only when you open them. Integration cards support web links in author names, titles and text.
- Format the selected text with the buttons below the message field: bold (⌘B), italic (⌘I), strikethrough (⇧⌘X), heading (⌥⌘3), link (⌥⌘K), code (⌥⌘C), quote (⌥⌘9), bulleted list (⌥⌘8) and numbered list (⌥⌘7). Repeat bold, italic, strikethrough, code or a line style to remove it. In narrow panes the buttons move into one menu.
- Press ⌘V to attach a screenshot or an image copied from another app.
- Click the eye in a channel or thread to preview Markdown. Remote images stay hidden and sending is disabled. Press Esc or click **Back to writing** to resume.
- Click a timestamp to jump to the message. Click **Pinned** or **Saved** above a message to browse the corresponding list. Use **Copy code** to copy a code block without its Markdown fences.
- Choose **Pin to Channel** from a message menu. Click the pin in the channel header to see pinned messages, jump to a post or reply, or unpin it for everyone.
- In search results, saved messages and pinned messages, click an avatar, author or @mention to see a profile. Click a filename to preview it, the bookmark to save or unsave a message, or **Jump** to open the original. Right-click to copy text or a link.
- Choose **Forward…** on a message or reply to send its link with an optional comment. For public posts, pick a joined channel in this team or an existing conversation. Private channels, direct messages and group messages stay in the original conversation. Burn-on-read messages cannot be forwarded.
- See edits, deletions, reactions, typing indicators and availability in real time. Set your own status from the sidebar.
- Click a participant avatar beside the reply count to see their profile. Click the reply count to open the thread. You can also open profiles from the reaction menu, **View All Reactions** and the acknowledgements list.
- Click **Edited** on your own message or choose **View Edit History** to see the current text and previous versions, newest first. Availability depends on your server and permissions.
- In **Edit History**, click a version’s date to expand or collapse it. Choose **Copy Text** or **Use Text in Editor** to review an earlier message. Press Enter to save or Esc to cancel. Your existing draft returns either way, and attachments stay unchanged.
- Open replies in a side pane or turn off **Collapsed reply threads** in Settings to read them inline.
- Choose **Save for Later** on a message or reply. Open the bookmark next to **Find channel** to browse saved messages across teams on this server, jump to the original or remove a bookmark. Saves sync with Mattermost. Older saved messages and search results beyond the loaded history open in the thread pane. This also works when you choose **Open in channel** in a file’s menu.
- Follow or unfollow a thread from its footer or the message menu. Depending on your notification settings, Boltun follows threads automatically when someone mentions you, uses `@channel` or `@all`, or matches one of your keywords.
- Choose **Quote** from a message menu to append its text to your channel or thread draft. Type your reply below the quote. Burn-on-read messages cannot be quoted.

### Notifications and read status

- Choose **Mark as Unread** in a channel message menu to move the unread line back to that post. With collapsed threads, use the root post. Reopen the channel to mark it read.
- Get native macOS notifications grouped by server and channel, plus an unread badge in the Dock.
- Muted channels and conversations keep their mention badges in the channel list. They stay silent and do not count toward team, server or Dock badges. Muting a team locally leaves direct and group messages unchanged.
- Choose which thread replies, mentions and keywords trigger notifications. Choosing Nothing stops alerts while keeping unread indicators.
- Sync account notification preferences with the Mattermost web app for each server.
- Choose **Remind Me About This** from a message menu. Pick 30 minutes, 1 hour, 2 hours, tomorrow at 9 AM or a custom time.
  Boltun uses your Mattermost time zone when available. Mattermost delivers the reminder even if Boltun is closed.
  Setting another reminder on the same message replaces the previous time.
- See who has read a direct or group message. One checkmark means sent, two gray checkmarks mean some recipients have seen it, and two blue checkmarks mean everyone has seen it. You can turn this off in Settings.
- Mark messages as important or urgent. If your server allows it, you can request acknowledgements, see who responded and enable persistent notifications for urgent messages.
- On servers with burn-on-read enabled, send messages that disappear after a countdown. The countdown starts when the recipient reveals the message. If burn on read becomes unavailable, Boltun blocks the send. Use **Restore** in an empty composer to retry a failed disappearing message separately from a new draft.

### Read-only agent access

Open **Settings → Agent Access**, choose a connected server, select individual channels and click
**Start & Copy Link**. Paste the entire private link into a trusted agent that can reach the Mac.
The link includes a temporary key after `#` and opens instructions for using MCP or plain HTTP.
Anyone with the link can read the selected messages until you click **Stop**, quit Boltun, sign out
or the link expires. Sharing starts off and expires after 15 minutes, 1 hour (default) or 8 hours.

| Mode | What the agent can read |
| --- | --- |
| New messages only (default) | Text received live after sharing starts. |
| Triggered messages only | New text matching your direct @mention or any comma-separated phrase, ignoring case. |
| Channel history | Earlier and current messages, threads, literal text search, direct mentions and messages since the last channel view. |

Direct and group messages stay hidden unless you show them and select each conversation.
Boltun excludes disappearing messages, system posts and attachments. Reading through the agent
leaves your channel selection and read position alone. The Mattermost session token stays on the Mac.
Only share content you can disclose to the agent and its provider.

**Network.** Keep `127.0.0.1` and port `18765` for a local agent. For a remote agent, use an SSH
tunnel with the same loopback port on both ends. You can also bind to a specific IPv4 address
on the Mac and confirm access on a trusted network. HTTP carries the key and messages in clear
text on that network. Never expose the port to the internet. Port `0` selects a free port.

**Agent setup.** Fetch `/instructions` without the fragment. Use the fragment as a bearer token
on the same host and port at `/mcp` (Streamable HTTP). Start with `tools/list` after initialization.
In live modes the agent can call `wait_for_messages` with a cursor to wait up to 20 seconds.
Boltun does not launch an agent. Keep it connected for monitoring. The feed keeps the latest
200 matching posts in memory, drops edited and deleted posts and reports overflow with `gap`.
Messages missed while disconnected are not backfilled. History tools scan 50 posts per page.
Use a recently returned `thread_id` to read a thread.

Boltun uses a dark theme and focuses on text chat. Audio and video calls are not supported.

## Install

On an Apple Silicon Mac running macOS 15 or later, install Boltun with Homebrew.

```bash
brew install --cask malkafen/tap/boltun
```

For a manual installation, follow these steps.

1. Download the ZIP and its `.sha256` file from the [latest release](https://github.com/malkafen/boltun/releases/latest).
2. In Terminal, open the folder containing both files and check the download.

   ```bash
   shasum -a 256 -c Boltun-*-macos-arm64.zip.sha256
   ```

3. If the check prints `OK` for the archive, unzip it and move `Boltun.app` to `/Applications`.
4. Open Boltun, enter your Mattermost server URL and sign in.

Boltun keeps HTTP responses in memory and removes temporary Quick Look copies when you switch servers or quit.
Downloads and images opened in an external app stay in your chosen download folder. Existing files are never overwritten.

The app is ad-hoc signed. If macOS blocks the first launch, follow
[Apple’s instructions for opening an app from an unidentified developer](https://support.apple.com/guide/mac-help/mh40616/mac).

### Server isolation

Use the final server address, including its port and installation path. Each session has a separate HTTP cache
and WebSocket connection. Boltun rejects API redirects and loads inline images only from the current server’s
Mattermost media endpoints. When several servers share a hostname, include the port in `mattermost://` and
`boltun://` links. Boltun skips ambiguous links.

Changing a server address in Settings starts a fresh connection and resets that server’s team layout and
channel selection. Sign in again at the new address. SSO requests a private browser session, so your identity
provider may ask you to sign in again.

### Local files

Boltun stores servers and preferences in `~/.config/boltun/config.json` and the last selected server, teams and
channels in `~/.local/share/boltun/navigation.json`. Session tokens stay in macOS Keychain. Downloads go to
Downloads unless you choose another folder in Settings.

Boltun caches avatars and custom emoji in `~/Library/Caches/Boltun/Images` across launches. The cache holds
up to 100 MiB or 5,000 images across all servers. Entries are scoped to the server and account and are reused
for at most 24 hours. Signing out, removing a server or changing its address clears that server's images.
Messages and attachments are excluded from this cache.

Channel history stays in memory. In addition to the active channel, Boltun keeps up to 20 recently visited
channels per server, normally retaining the latest 120 messages in each. Older pages load again as you scroll.
Open threads, saved posts, pending sends and the latest search results can keep additional messages in memory.
Search results reflect message edits and deletions received while you are connected.

At startup, Boltun reads each server’s token in the background. If macOS asks for Keychain access,
you can use other servers while the request is pending. In Settings, **Checking Keychain…** means
sign-out, removal and address changes for that server are paused. Denying access leaves it signed out.

Boltun restores unsent text in channels, direct messages and threads after a restart. Drafts are stored locally
in `~/.local/share/boltun/drafts-<server-id>.json` as plain text readable only by your macOS account. Sending or
clearing a draft removes it. Signing out, removing a server or changing its URL clears its drafts.
Edits, slash commands, burn-on-read messages and attachments are excluded. Keep credentials out of message drafts.

On upgrade, if there is no configuration yet, Boltun copies settings and navigation from
`~/Library/Application Support/Boltun/state.json`. It leaves the original file in place for rollback.
Debug automation uses a separate [test credential file](docs/automation.md). Sign in again if you used that mode before.

## Build from source

On macOS Sequoia, install the Command Line Tools for Xcode 16.4 (Swift 6.1.2) or use a compatible Xcode installation.

```bash
scripts/test.sh          # run the tests
scripts/coverage.sh      # tests with a coverage report
scripts/build-app.sh     # build/Boltun.app
```

To install a local build, quit Boltun and run `scripts/build-app.sh --install`. The installer verifies the build,
stages it in `/Applications` and swaps it into place without terminating running apps. It refuses to replace an
unrelated folder or a symbolic link.

See [AGENTS.md](AGENTS.md) for the project layout and conventions.

## License

Apache License 2.0, see [LICENSE](LICENSE).
