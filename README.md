# ClaudeHub

A macOS menu bar app that shows my Claude usage limits and every Claude session that's working, done, or waiting on me.

![ClaudeHub popover open from the menu bar](docs/0-hero.png)

> Every screenshot comes from `--demo` mode: made-up sessions, threads and usage. Nothing is read from a real machine.

## The problem

I run several Claude Code sessions in Terminal tabs and a few Claude Desktop chats at once. Two things kept costing me time: a session would sit for twenty minutes waiting on a permission prompt in a tab I wasn't looking at, and I'd find out I was close to the weekly limit only after hitting it. I wanted one glance at the menu bar to answer "who needs me?" and "how fast am I burning through this week?"

## What it does

- **Usage with pace:** the model-specific and all-models weekly limits, plus where you'll land at the current rate ("→ 76% at this pace").
- **Needs you:** sessions and Desktop chats waiting on a permission or an answer go to the top, in red, and the menu bar icon shows a count.
- **Live session list:** every Claude Code session in Terminal.app and recent Claude Desktop threads, with state and age. Click a row to jump to that exact Terminal tab or Desktop thread.
- **Banners** when a session needs input or finishes, with an optional sound.
- **Footer stats:** tokens, estimated cost and session count for today and this week, read from local transcripts.
- **Housekeeping:** hide rows you don't care about (that also mutes them), pin any Desktop thread by name or link.

## How it works

```mermaid
flowchart LR
  CC[Claude Code sessions] -- hook events --> H[claudehub-hook.sh]
  H -- one JSON per session --> S[(~/.claude/hub/sessions)]
  S -- file watcher --> APP[ClaudeHub menu bar app]
  T[(Local transcripts)] -- token + cost totals --> APP
  N[(macOS notification DB)] -- Desktop 'needs you' --> APP
  API[Usage endpoint] -- weekly limits --> APP
  APP -- click --> J{Jump}
  J --> TT[Terminal tab via AppleScript]
  J --> DT[Desktop thread via claude:// link]
```

A small shell hook is registered for Claude Code's `SessionStart`, `UserPromptSubmit`, `PreToolUse`, `Notification`, `Stop` and `SessionEnd` events. It writes one JSON file per session (state, folder, tab title, tty). The app watches that folder, so state changes show up within a fraction of a second, and prunes sessions whose process is gone.

Claude Desktop doesn't expose an API for its threads, so the app reads Desktop's own notifications from the macOS notification database (needs Full Disk Access) and its recently visited list to map a title to a chat link. Usage comes from the same OAuth usage endpoint Claude Code uses, polled once a minute with backoff. The pace number is simply utilization divided by the fraction of the week elapsed.

It's SwiftUI inside an `NSStatusItem` popover, built with Swift Package Manager and Command Line Tools only (no Xcode project).

## Screenshots

| | | |
|---|---|---|
| ![Popover, dark](docs/1-popover-dark.png) | ![Popover, light](docs/2-popover-light.png) | ![Quiet afternoon](docs/3-popover-quiet.png) |
| Two things need you; two sessions working | Same, light theme | Nothing waiting: just usage and recent work |
| ![Hidden rows shown](docs/4-popover-hidden.png) | ![Settings](docs/5-settings.png) | ![Menu bar states](docs/6-menu-bar.png) |
| Hidden rows revealed | Settings: display, notifications, permissions | Menu bar icon: idle, working, needs you |

## Stack

| Part | Choice |
|---|---|
| App | Swift 5.9, SwiftUI + AppKit (`NSStatusItem`, `NSPopover`) |
| Build | Swift Package Manager, Command Line Tools |
| Session state | Bash hook + `jq`, one JSON file per session, `DispatchSource` file watcher |
| Desktop threads | SQLite (macOS notification DB), LevelDB log scan |
| Jumping | AppleScript to Terminal, `claude://` deep links |
| Notifications | `UserNotifications` |

## How to run

Needs macOS 14+ on Apple Silicon, Command Line Tools (`xcode-select --install`), `jq` and `sqlite3`. Full Xcode isn't required. There are no environment variables or keys to set: usage is read with the Claude Code sign-in already in your Keychain.

**Try it without touching anything (demo data):**

```bash
swift build -c release
.build/release/ClaudeHub --demo                        # menu bar app with made-up data
.build/release/ClaudeHub --snapshot /tmp/snap --demo   # render the popover, settings and icons to PNGs
```

**Install for real:**

```bash
./scripts/make-signing-cert.sh   # once: a local signing identity so permissions survive rebuilds
./scripts/install.sh             # build, bundle ClaudeHub.app, install hooks, launch
```

`install.sh` copies the app to `/Applications`, installs the hook into `~/.claude/hooks/` and adds it to `~/.claude/settings.json` (existing hooks are kept; a backup is written first), then registers a login item.

Permissions it asks for:

| Permission | Why |
|---|---|
| Notifications | Banners for "needs input" and "finished" |
| Automation → Terminal | Switching to the right Terminal tab |
| Full Disk Access (optional) | Reading Claude Desktop's notifications |

Test the hook by hand:

```bash
printf '%s' '{"session_id":"demo","hook_event_name":"Notification","cwd":"/tmp/demo","message":"Claude needs your permission to use Bash","notification_type":"permission_prompt"}' | ~/.claude/hooks/claudehub-hook.sh
printf '%s' '{"session_id":"demo","hook_event_name":"SessionEnd"}' | ~/.claude/hooks/claudehub-hook.sh
```

## What I learned

- **Hooks beat polling.** Watching a folder of tiny JSON files written by Claude Code's own hooks is instant and nearly free. Scraping Terminal or transcripts for state would have been slow and fragile.
- **Ad-hoc signing quietly breaks permissions.** macOS pins Full Disk Access and Automation to the build's hash, so every rebuild dropped them. A self-signed local identity keeps the same designated requirement across builds.
- **Undocumented surfaces need fallbacks.** The usage response changed shape during the build; the parser now accepts both the old per-model keys and the newer `limits[]` list. Desktop thread links come from two independent sources, and clicking falls back from deep link to https to Accessibility.
- **A demo mode pays for itself.** Snapshotting the UI offscreen with fake data made it possible to check layouts without screen recording permission, and it's how these screenshots were made.

## License

MIT. See [LICENSE](LICENSE).
