# Notch Island

A menu-bar agent that turns the MacBook notch into a small dashboard for Claude Code, and
nothing else: usage limits with a pace forecast, every running Claude session across all your
projects (what each one is doing, its subagents, its context use), and alerts when a session
needs you, finished or failed. No telemetry. The one network call is optional: per-model weekly
limits (Fable, Opus, …) read from Claude's usage endpoint (see "Per-model limits" below).

## Quick start

```sh
git clone https://github.com/Rasimoghlu/notch-island.git
cd notch-island
scripts/build-app.sh --install   # builds, copies to ~/Applications, launches
hooks/install.sh --dry-run       # see exactly what the hooks change
hooks/install.sh                 # apply (asks y/N per file, makes backups)
```

Then restart running Claude Code sessions and open a new terminal tab. Building from source is
also the easiest way to share it: an app you build yourself is not quarantined, so Gatekeeper
does not block it (see "Sharing" below).

| State | What you see |
|---|---|
| idle | Looks exactly like the hardware notch (a small black pill on Macs without one) |
| working | Notch widens a little: pulsing amber dot on the left, percent on the right, and the 5-hour usage fills along the island's edge (down the left side, across the bottom, up the right; red above 90%) |
| expanded | Hover ~90 ms: drops into an 820 pt panel with **Overview / Settings** |
| needs you | Opens by itself with an amber glow: **Allow / Deny / Open terminal**, and **Always allow** when Claude Code offers "don't ask again" |
| done / failed | Green check or red x with a short bounce; closes after 4 s unless hovered |

### Things this island does differently

- **Pace ghost.** On the edge fuse and on the 5-hour bar, a white marker shows where usage would
  be if spent evenly across the window. When the fuse runs more than 15 points ahead of it, the
  fuse turns red; the card says "18% ahead of pace", "on pace" or "9% under pace". The fuse and
  its marker appear only after the shape has settled, so they never slide along a moving outline.
- **Context per session.** The status line also passes each session's `context_window.used_percentage`.
  It is saved to `~/.notch-island/usage/context/<session>.json` and shown on each feed row as
  a small ring (amber from 80%; the tooltip suggests `/compact`).
- **While you were away.** After 2 minutes without keyboard or mouse input (read with
  `CGEventSource`, no permission needed), done / failed / limit alerts are held back. When you
  return, you get one summary row instead: "While you were away · 12 min — Claude finished ·
  api failed · …". "Needs you" is never held.

### Needs attention: every project at once

The right column of the Overview is a feed of **active** Claude Code sessions (working, waiting on
you, or idle for less than 30 minutes; forgotten tabs and processes stuck "exiting" stay hidden).
It answers "which tab needs me, and why?" without switching tabs.

**Needs attention**, most urgent first, two lines each:

| Row | When | Second line |
|---|---|---|
| ● needs you / is asking | A permission request, a question, or Claude waiting for input | The command or the question |
| ⧗ no progress for N min | Working, but nothing written to the transcript for 5+ min and no subagent running (a hung command, a prompt nobody sees) | The step it is on |
| ✕ last command failed | The turn **ended** on a failing shell command. Failures Claude recovered from mid-turn are normal and not flagged | `npm test · exit 1` |
| ✓ finished | The turn ended | Claude's own first sentence: "Moved the header into its own component; all 48 tests pass." |
| ☾ waiting for a prompt | Open, nothing done yet | – |

Every row also shows the session's **model and effort** ("Fable 5.2 · high", a bolt for fast mode;
xhigh / max in amber, since they spend the limit fastest), from the same status line that
reports the context. It updates whenever the model or effort changes.

**Working** sessions get one line: current step, running subagents, elapsed time, context ring
(amber from 80%). Click any row to bring that session forward (its tab or its project window; see the known limits below).

A todo / plan progress row was considered, but Claude Code in this setup does not call a todo
tool, so there is no data for it.

### Limits that matter this week

- **Weekly forecast.** Weekly limits fill over days, so the 5-hour pace says little about them.
  Using the average pace since the week began, the card warns "Weekly full ~Tue 05:00, before its
  reset Thu 06:30" (also for per-model limits like Fable), or says it lasts until the reset.
- **Who spent this window.** A stacked bar of the current 5-hour window by project, from the
  session logs' token counts (cache reads weighted a tenth). It is a share, not an exact percent
  of the limit; hover for the full list.

No extra hooks: it reads each transcript's tail, only while the island is open, and re-parses a
quiet session only when its transcript changes.

### Feels like a Dynamic Island

- **Island layout.** No boxed cards: content sits straight on the black shape, columns are split
  by hairlines, and the key number (5-hour %) is set large in SF Pro Rounded. Colour has a job:
  amber = Claude / needs attention, red = a problem, green = success, everything else neutral.
  Buttons stay quiet until hovered (Kill turns red only then).
- **Real app icons.** The terminal or IDE behind a session shows up in "needs you", on result
  rows (as a small badge) and on each session row (with a status dot).
- **Pulse follows the burn rate.** The working dot breathes slowly when you're on pace and faster
  when you're spending ahead of the 5-hour window.
- **Frosted glass.** The open island is see-through below the notch row (black at ~20% over a
  behind-window blur), with a hairline of light along its sides and bottom.
- **Success shine.** When something finishes, a soft diagonal shine sweeps across the island once.
- **Several sessions at once.** When more than one Claude session is working, the compact notch
  shows their app icons, overlapped, and a count.
- **Touch.** Clicking the collapsed island opens it straight away, with a small squish. When open
  it casts a soft shadow, so it reads as floating over the windows below.

### Alerts that stay out of the way

- **Usage limits.** A short alert when the Claude 5-hour or weekly limit crosses 80%, 90% and
  95% (each once per window, with the reset time and the pace forecast), and one when a limit
  you were warned about resets. The reset alert uses a one-shot timer, not polling.
- **Quiet when you're already looking.** Done/failed alerts are skipped when the terminal that
  ran the job is the front app. "Needs you" always shows.
- **Mute for 1 hour** from the menu-bar icon or Settings (everything except "needs you").
- **Hidden from screen sharing.** The panel is excluded from screenshots, recordings and
  screen sharing (`NSWindow.sharingType = .none`). Some ScreenCaptureKit-based apps on newer
  macOS may still capture it.
- **Keyboard:** while a permission request is showing, ⌃⌥Y allows, ⌃⌥A always allows, ⌃⌥N
  denies, ⌃⌥T opens the terminal. The keys are registered only during that time (Carbon hot keys, no Accessibility
  permission needed), so they never shadow other apps.

macOS has no public API to read Focus / Do Not Disturb, so the app does not follow it. Use mute.

## Requirements

- macOS 14+ on Apple Silicon. The build is `arm64` only; a universal (Intel) build needs Xcode.
- Swift 5.9+ toolchain. **Xcode is not required**: Command Line Tools are enough
  (`xcode-select --install`), with the SDK caveat below. With Xcode you can also open `Package.swift`.

## Build and run

```sh
scripts/build-app.sh             # → build/Notch Island.app (release, ad-hoc signed)
scripts/build-app.sh --install   # also copies to ~/Applications and launches it
```

**SDK note.** Recent Command Line Tools (macOS 27 SDK) compile SwiftUI's `@State` through a
macro plugin that only ships with Xcode ("plugin for module 'SwiftUIMacros' not found").
`build-app.sh` detects this and builds against the newest installed `MacOSX26.*.sdk` instead.
For plain `swift build` / `swift run selftest`, prefix
`SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk`. If a future update removes
the 26.x SDKs, install Xcode.

The app has no Dock icon (`LSUIElement`). Use the menu-bar icon for **Show Island**,
**Settings…** and **Quit**. Launch at login is a toggle in Settings.

It is **not sandboxed** on purpose: it reads `~/.claude` and walks the process tree to find the
terminal behind each session. Distribute outside the App Store.

### Sharing

The app is ad-hoc signed, so a copied or downloaded `.app` is rejected by Gatekeeper on another
Mac ("developer cannot be verified"). Options:

- **Build from source** on each Mac (Quick start above). Nothing is quarantined, nothing is blocked.
- Send the `.app` and have the receiver run `xattr -dr com.apple.quarantine "Notch Island.app"` once.
- For a proper release: sign with a Developer ID certificate and notarize (Apple Developer
  Program membership needed).

## Hook setup

Nothing is installed automatically. The installer shows a diff of every change and asks
before writing each file. It also makes a backup.

```sh
open "$HOME/Applications/Notch Island.app"   # first launch creates ~/.notch-island/bin/notch-hook
hooks/install.sh --dry-run                  # only print the diffs
hooks/install.sh                            # apply, with a y/N prompt per file
hooks/uninstall.sh                          # remove everything install.sh added
```

### What it changes

**`~/.claude/settings.json`**: it adds these entries and leaves everything else untouched:

```jsonc
"hooks": {
  "Notification":      [{ "hooks": [{ "type": "command", "command": "\"~/.notch-island/bin/notch-hook\" claude Notification", "timeout": 5 }] }],
  "Stop":              [{ "hooks": [{ "type": "command", "command": "\"…/notch-hook\" claude Stop", "timeout": 10 }] }],
  "StopFailure":       [{ "hooks": [{ "type": "command", "command": "\"…/notch-hook\" claude StopFailure", "timeout": 5 }] }],
  "PermissionRequest": [{ "matcher": "*", "hooks": [{ "type": "command", "command": "\"…/notch-hook\" claude PermissionRequest", "timeout": 30 }] }]
},
"statusLine": { "type": "command", "command": "\"…/notch-hook\" statusline", "padding": 0 }
```

(The real file gets absolute paths.) If you already have a `statusLine`, it is saved to
`~/.notch-island/statusline-chain`, and `notch-hook` runs it and prints its output, so
your status line looks the same.

Nothing else is changed. (Older versions also added a zsh hook for shell commands. The island
ignores those, and `hooks/uninstall.sh` removes that line from `~/.zshrc`; answer **N** for
`settings.json` there to keep the Claude hooks.)

Restart running Claude Code sessions and open a new terminal tab afterwards.

## Where the data comes from

| Card | Source | Refresh |
|---|---|---|
| Claude 5-hour / weekly % | Claude Code passes `rate_limits` (`used_percentage`, `resets_at`) to status-line commands on stdin. `notch-hook statusline` saves it to `~/.notch-island/usage/claude.json` | File watch (FSEvents), no polling |
| Per-model weekly (Fable, Opus, …) | `GET https://api.anthropic.com/api/oauth/usage` (what Claude Code's `/usage` reads) with Claude Code's own login from the Keychain item `Claude Code-credentials`. Rows come from `limits[]` entries scoped to a model, plus `seven_day_opus` / `seven_day_sonnet`. Last answer cached in `~/.notch-island/usage/oauth-usage.json` | On launch, then at most every 5 min while the island is open |
| Forecast | Least-squares fit of the last 45 min of percent samples. With too few samples, it falls back to token throughput from `~/.claude/projects/**/*.jsonl` scaled by percent-per-token | On each new sample; log scan on expand and every 30 s while expanded |
| Sessions | `~/.claude/sessions/<pid>.json` (`status`: busy/idle, `cwd`) | File watch |
| Feed rows | Tail of each active session's transcript (`~/.claude/projects/*/<session>.jsonl`): tool calls of the current turn in plain words, files changed, `is_error` results (last shell command failed?), Claude's last text (summary), and the file's last write time (no progress?). Subagents come from `Agent` calls; each one's own transcript gives its current step, and it counts as running while that file was written in the last 30 s | On expand, then every 3 s while expanded |
| Project share | `usage` + `cwd` of each request in `~/.claude/projects/**/*.jsonl` since the 5-hour window began | On expand, then every 30 s while expanded |
| Alerts | Claude hooks → `~/.notch-island/events/*.json` | File watch |

### Where the limits come from

The 5-hour and weekly numbers come from the status line's `rate_limits` field, which is official
and local. They only update while a Claude Code session is open and rendering its status line.
When they are old, the card says "as of 12 min ago". After `resets_at` passes, a window counts as 0%.

### Per-model limits (Fable, Opus, …)

The status line does not carry per-model weekly windows, so these rows come from
`/api/oauth/usage`, the endpoint Claude Code's `/usage` reads. It is **not a public API**: it can
change or disappear, and the rows then simply stay hidden.

- The first time, macOS asks whether Notch Island may read `Claude Code-credentials` from the
  Keychain. Choose **Always Allow**. A rebuilt (ad-hoc signed) app is a new binary to macOS and
  asks again.
- The token is sent only to `api.anthropic.com`, kept in memory, and **never refreshed** by the
  app (a refresh would rotate it under Claude Code). When it has expired, the rows wait until a
  Claude Code session renews it.
- Turn it off in Settings → "Per-model limits"; then the app makes no network calls at all.

### Allow / Deny from the notch

A `Notification` hook can only report; it cannot answer. Allow/Deny therefore uses a
`PermissionRequest` hook that **blocks** while it waits for the app's answer in
`~/.notch-island/responses/<id>.json`:

- If the app isn't running, the hook returns immediately.
- Claude Code shows its own prompt in the terminal at the same time. Answer wherever is
  closer: an answer in the terminal (allow, deny, Esc, or an option of a question) writes a
  result for that tool call into the transcript, and the hook sees it within ~0.3 s and closes
  the card. Claude Code does not stop the hook itself, so without that the card stayed up until
  the timeout.
- If nobody answers within `NOTCH_ISLAND_PERMISSION_TIMEOUT` seconds (default 20), the hook
  prints nothing and the terminal prompt stays. The same happens if the app quits while
  waiting. The app also drops the card 2 s after the timeout, in case the hook was killed.

Deny sends Claude the message "Denied from Notch Island."

**Always allow** is Claude Code's own "Yes, and don't ask again" choice. The hook receives it as
`permission_suggestions` (for example a `Bash` rule `npm test:*` saved to the project's local
settings) and, when you pick it, sends those same suggestions back as
`decision.updatedPermissions`, so Claude Code saves the rule exactly as its terminal dialog would.
The button names what it allows and where ("Always allow npm test commands in api", "… this
session", "… in every project"). It only appears when Claude Code offers the choice; when Claude
Code says no lasting rule may be offered (`suppress_always_allow_rule`), it stays hidden.

### Answering Claude's questions

When Claude asks something (`AskUserQuestion`), the same `PermissionRequest` hook fires. The
island shows the question with its options as buttons (checkboxes for multi-select), an "Other
answer…" field, and **In terminal**. Several questions come one at a time. The choice goes back
as `updatedInput.answers` (question → label, multi-select comma-separated), the same field Claude
Code's own dialog fills in, so Claude continues as if you had answered in the terminal.

The hook waits `NOTCH_ISLAND_QUESTION_TIMEOUT` seconds (default 27, under the hook's 30 s limit;
the card counts down). After that, or right away with **In terminal**, Claude Code shows its own
dialog.

## Project layout

```
Package.swift                 targets: NotchIslandCore, NotchIsland, notch-hook, selftest
Sources/NotchIslandCore/      pure logic, Foundation only
  IslandMachine.swift         state + reducer (the state machine), away digest
  Usage.swift                 UsageProvider protocol, Claude provider, Forecast, Pace, context
  LimitWatch.swift            80/90/95 % and reset alerts, once per window
  LiveActivity.swift          transcript tail → current step, recent steps, subagents
  ClaudeLogScanner.swift      incremental jsonl token reader
  AnswerWatch.swift           permission hook: was the request answered in the terminal?
  AlwaysAllow.swift           "don't ask again" suggestions → button label
  Sessions.swift              ~/.claude/sessions, turn summary
  AgentEvent.swift, Paths.swift, Fmt.swift
Sources/NotchIsland/          the app (AppKit + SwiftUI)
  App/        entry, AppModel (store + scheduling), Snapshot (dev tool)
  Window/     NotchPanel, PanelController (hit-testing, hover), IslandLayout
  Services/   FileWatcher (FSEvents), ProcessControl, HotKeys, settings
  UI/         root view + shape morph, compact, alerts, Motion (all timings), Theme
  UI/Expanded Overview (Claude usage, attention feed), Settings
Sources/notch-hook/           CLI called by Claude hooks and the status line
Sources/selftest/             assertion tests
hooks/                        install.sh, uninstall.sh, merge_settings.py
```

### State machine

`IslandState` is a struct, and `phase` is derived from it (alert > expanded > compact > idle),
so there is only one source of truth. `IslandMachine.reduce(&state, input)` is pure and
returns effects (the 4 s auto-close timer). The store runs the effects and feeds
`.alertTimedOut` back in; a stale timer finds nothing and does nothing.

```
idle/compact ── hover 90 ms ──▶ expanded ── leave + 180 ms ──▶ compact if busy, else idle
any          ── event ─────────▶ alert (needs-you first, up to 3 result rows)
done/failed  ── 4 s ───────────▶ back (if hovered: closes when the pointer leaves)
needs-you    ── Allow/Deny here or in the terminal, timeout, the session resumes, or Stop ──▶ back
```

The black shape is a single `NotchShape`: a body with rounded bottom corners whose top corners
flare outward with a small concave curve, the way the hardware notch meets the screen edge. In
idle the body is exactly the notch cut-out, so the island grows out of it and shrinks back into
it. When opening, the width leads by a hair and the height follows (alerts overshoot a little).
When closing, the content blinks out first (70 ms), then every edge converges onto the notch
outline together on a critically damped spring, so it never undershoots and slips behind the
cut-out. Content enters once the shape is about two-thirds open (~95 ms): the header, then the cards
30 ms apart, each fading in, rising a few points and un-blurring. A full open takes about
0.3 s and a close about 0.25 s. Every timing lives in `UI/Motion.swift`.

Smaller touches:
- The collapsed notch swells slightly while the pointer rests on it, just before it opens.
- The tab highlight is one capsule that slides between tabs (`matchedGeometryEffect`).
- Percentages roll when they change (`.numericText`).
- In alerts, the done check draws itself, the failed x shakes, and the warning ! pops.

The status dot moves between the compact notch and the header with `matchedGeometryEffect`.

### Performance

Measured on this machine: **0.0% CPU** idle and in the compact working state, about 50–60 MB RSS.
- The working dot's pulse is a Core Animation layer animation (it runs in the render server).
- The liquid wave and needs-you glow exist only while their view is on screen.
- Transcripts are read only while the island is open. The frosted blur is drawn by the WindowServer.
- Reduce Motion or Low Power Mode turns off every loop and the bounce.
- When collapsed, the panel ignores the mouse, so clicks reach the menu bar. A mouse-moved
  monitor turns hit-testing on only inside the current shape.

## Development

```sh
export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk   # see the SDK note
swift build                          # debug build of everything
swift run selftest                   # state machine, parsers, forecast, live activity, permission hook
.build/debug/NotchIsland --demo overview          # live panel with sample data (overview|single|settings|compact|needs|done|limits|idle)
.build/debug/NotchIsland --snapshot overview out.png # render a state to PNG with this Mac's notch shown in red (--no-notch to hide)
.build/debug/NotchIsland --snapshot-morph compact:expanded frames   # PNG frames during a transition
NOTCH_ISLAND_DEBUG=1 open -W "build/Notch Island.app"            # logs every state transition to stderr
```

XCTest and swift-testing do not run with Command Line Tools alone, so tests are a plain
executable (`selftest`).

### Event format (`~/.notch-island/events/*.json`)

```json
{"v":1,"id":"1795611527000-ab12cd34","ts":1795611527.35,"source":"claude",
 "kind":"permission|permission_resolved|needs_you|done|failed",
 "session_id":"…","cwd":"/path","title":"…","message":"…","command":"…",
 "duration_ms":1208,"files_changed":2,"request_id":"…"}
```

To add a new agent, write these files from its hooks. To add a new usage source, implement
`UsageProvider`.

## Not done yet / known limits

- Only **Claude Code** is visible (terminal, IDE plugins, and most likely the Code tab of the
  desktop app). Plain chats in the Claude desktop app or on claude.ai run no hooks and no status
  line, so the island cannot see them. Reading the desktop app's private storage was rejected
  (undocumented, fragile, private).
- The 5-hour / weekly limit is shared with those chats, but the percent only refreshes while a
  Claude Code session renders its status line. If you mostly chat in the desktop app, the number
  can be behind; the card then says "as of N min ago".
- Subagents launched in the background return at once, so one counts as running while its own
  transcript was written in the last 30 s. An agent thinking for longer can briefly show as done.
- Apple Silicon only, ad-hoc signed (see Sharing). No auto-update: pull and run
  `scripts/build-app.sh --install` again.
- On very bright windows the frosted panel's contrast drops a little; tune `Theme.islandOpacity`.
- Clicking a session brings it forward: in Terminal and iTerm2 its own tab (macOS asks once
  for permission to control them), in a JetBrains IDE running it through Air the window of its
  project. Air has no way to select a session tab inside that window, and Warp, Ghostty and
  other terminals have no tab scripting, so for those only the app comes forward.
- The menu bar must not auto-hide for hover to feel right on Macs without a notch.
- Over full-screen apps the panel uses `.statusBar + 1` with `fullScreenAuxiliary`. This
  was not checked on screen here, because this terminal has no Screen Recording permission.
