<div align="center">

<img src="docs/icon-beta.png" width="128" alt="Agent Reminders icon with a BETA tag">

# Agent Reminders

### Reminders that bring your agent sessions back.

Your coding agent says "I'll check again in three days". Agent Reminders makes that true: the agent leaves a reminder,
and when it is due one click reopens the same Claude Code or Codex session with its own notes.

[![Beta](https://img.shields.io/badge/status-beta-F5A623)](#limitations)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-6.0%2B-F05138?logo=swift&logoColor=white)](https://swift.org)
[![Universal](https://img.shields.io/badge/Apple%20Silicon%20%2B%20Intel-universal-555555?logo=apple&logoColor=white)](#install)
[![Release](https://img.shields.io/github/v/release/roypadina/AgentReminders?logo=github&label=release)](https://github.com/roypadina/AgentReminders/releases/latest)
[![Homebrew](https://img.shields.io/badge/brew-roypadina%2Ftap-FBB040?logo=homebrew&logoColor=white)](https://github.com/roypadina/homebrew-tap)
[![CI](https://github.com/roypadina/AgentReminders/actions/workflows/ci.yml/badge.svg)](https://github.com/roypadina/AgentReminders/actions/workflows/ci.yml)
[![Website](https://img.shields.io/badge/website-apps.roypadina-2F62E6)](https://apps.roypadina.synology.me/apps/agent-reminders/)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg?logo=opensourceinitiative&logoColor=white)](LICENSE)
[![Ko-fi](https://img.shields.io/badge/Ko--fi-support-F16061?logo=ko-fi&logoColor=white)](https://ko-fi.com/roypadina)
[![PRs welcome](https://img.shields.io/badge/PRs-welcome-brightgreen.svg)](CONTRIBUTING.md)

<img src="docs/demo.gif" alt="Agent Reminders in action: an agent sets a reminder from its terminal; when it comes due the menu-bar icon shows a dot and a one-line pop-up opens when pointed at; Resume Session reopens the same session in Terminal with the agent's prompt; the status panel lists what comes next." width="720">

<br>

```bash
brew install --cask roypadina/tap/agent-reminders
```

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/alert-resume-dark.png"><img src="docs/screenshots/alert-resume.png" alt="An Agent Reminders pop-up, the Capsule open: Reminder due, Check the deploy soak on staging, Resume Claude session in ~/Code/app from the session deploy-soak, with Resume, Snooze, Done and Details buttons" width="420"></picture>
&nbsp;
<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/status-panel-dark.png"><img src="docs/screenshots/status-panel.png" alt="The Agent Reminders status panel: 4 of 7 need you, 1 failed and 3 due; a card for each with Done, Start, Try Again or Resume, then upcoming reminders" width="300"></picture>

<img src="docs/screenshots/main-window.png" alt="The Agent Reminders main window: a sidebar with Due, Upcoming, Snoozed, Done, Dismissed, Expired and All, and every reminder grouped by session" width="720">

</div>

---

## Features

- **Notification History (⌘Y).** See what was shown, snoozed, missed or run, and use the buttons of a pop-up you missed or dismissed.
- **Set by the agent, from its own session.** One `agent-reminders add` with a time and a prompt. Claude Code can say
  `--resume-self`; Codex passes its thread id.
- **You always know which session set it.** Every reminder an agent sets carries the session's name, what it was working
  on, its session id and its folder: in the list, the pop-up and Details › From session.
- **One click to resume or start fresh.** A due reminder opens a panel that stays until you act. Resume Session
  reopens the same conversation with the prompt the agent wrote; Start Session opens a new one in the right folder.
- **Nothing runs behind your back, unless you allow it.** The panel names the agent, the session and the folder before
  you click. A reminder can be set to run automatically, but only after you turn on **Allow automatic runs** in
  Settings, off by default.
- **Shell commands too.** A reminder can run a command (`--run`) instead of a session, in its folder, stopped after
  10 minutes, with its output kept for 7 days.
- **Missed while you were away?** A reminder due while the Mac slept or Agent Reminders was closed comes as soon as it can.
  Late rules (`--if-late 1h remind`, `--if-late 5d expire`) say what to do when it is that late.
- **Repeats.** `--every 1d` or a full cron schedule (`--cron "0 9 * * 1-5"`), with a start (`--from`) and an end
  (`--until`, `--times`). After a long sleep it runs once, then waits for the next slot; Dismiss ends the series.
- **Snooze, done, dismiss, for you and the agent.** The panel, the menu, the main window and the CLI do the same
  things.
- **Quiet first, louder when it comes back.** A reminder that comes due is a one-line Capsule that opens when you point
  at it; one back from a snooze, or still due after 10 minutes, is a full card. Several at once share one card, a row
  each. Pick the style for each in Settings.
- **On your phone too, if you want.** Reminders set to Send to phone go to the ntfy app (Settings → Phone): your own
  server with a token, or a topic on the public ntfy.sh. The phone gets the title and the kind of action, never the prompt.
- **Your own reminders too.** New Reminder (in the menu or the window) takes a title and a time, and optionally a
  folder and a prompt.
- **Opens sessions where you work:** Terminal, iTerm2, Ghostty, Ghostex, cmux, VS Code (Claude, through the Claude Code
  extension) or a command of your own (WezTerm, kitty, …). In Ghostex, Resume focuses a session that is still open and sends it the reminder.
- **Automatic runs stay out of your way.** A session that starts by itself opens without coming to the front; one you click
  does. Change either in Settings → Sessions (Open & Show or Open Without Showing).
- **A short tour** (Agent Reminders Guide in the menu) and What's New after updates.

## Install

### Homebrew

```bash
brew install --cask roypadina/tap/agent-reminders
```

The cask also links the `agent-reminders` command into your Homebrew `bin`.

### First launch

Agent Reminders is signed with a self-made certificate, not notarized. If macOS blocks it, open
**System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to Agent Reminders. Or clear
quarantine once:

```bash
xattr -dr com.apple.quarantine /Applications/AgentReminders.app
```

A **Welcome** window explains where Agent Reminders lives, offers **Set Up Agents…** and offers to open it at login.
Agent Reminders never adds itself to Login Items silently.

### Updating

In **Settings → General → Updates**, choose when a pop-up tells you about a new version: **When it is out**, **Once a week** or **Never**. A new version always shows in Settings and the menu. Turn off **Check for new versions every day** to stop the checks. **Check for Updates…** checks now. Homebrew users can also run `brew upgrade --cask agent-reminders`.

### Build from source

```bash
git clone https://github.com/roypadina/AgentReminders.git
cd AgentReminders
./build.sh
rm -rf /Applications/AgentReminders.app && ditto dist/AgentReminders.app /Applications/AgentReminders.app   # menu-bar icons show only for the /Applications copy
open /Applications/AgentReminders.app
```

`build.sh` runs `swift build` for Apple Silicon and Intel and assembles and signs `dist/AgentReminders.app`. It is a plain
Swift Package, no Xcode project. `swift test` runs the tests. Without Homebrew, the CLI is the app binary:
`/Applications/AgentReminders.app/Contents/MacOS/AgentReminders`.

## Usage

### When it is due

The menu-bar icon shows a dot and a count, and a pop-up appears in the corner of the screen: a one-line Capsule
with **Resume** that opens when you point at it (its pin keeps it open), or a full card when the reminder is back
from a snooze or still due after 10 minutes (**Settings → Pop-ups** picks the style for each). Two or more due: one
card, "N reminders due", a row each (the 5 oldest, then "+N more"); a click opens a row in place, or set **Reminders in
a group** to **Always expanded**. The header has **Dismiss All** (it dismisses every reminder, also those under "+N more", and closes any note) and each row has its own ✕ that dismisses that reminder without opening it. A row that came back or failed starts open. Drag the pop-up to move it. **Resume Session** or
**Start Session** opens the terminal you picked in **Settings → Sessions**. **Snooze** takes your default time with a
click; the menu beside it has the others. **Done** means it happened, **Dismiss** means it will not. Click the icon for the
panel of what is due and what comes next: a click on a due reminder shows its other actions, and **Undo** brings back one you just closed there; right-click it for the menu. **Open Agent Reminders** lists every reminder,
grouped by session, agent or folder, with search (`session:` and `folder:` narrow it).

**Copy for Agent** (pop-ups, menus, editor) hands a reminder to an agent session you already have open: it copies a short
prompt for you to paste there, and changes nothing on the reminder.

A reminder set to run automatically (with the switch on) runs without a pop-up, then a quiet Capsule (or a row,
when others are showing) says **Ran automatically** (with **Show Output** for a command). A failed run (a non-zero exit, the 10-minute limit, a launch
error) is a full card with **Run Again** and **Show Output**. When a reminder set to run automatically may already
have run, it waits for your click and shows its pop-up even if due pop-ups are off. A reminder handled late says
how late and which rule applied. A reminder expired by a rule waits under **Expired**.

A session a reminder started is asked to mark it: `agent-reminders seen <id> --note "…"` when it reads the prompt, `done`
when it has finished. Until then an automatic run shows **Automation ran**; each mark shows a small pop-up with the
agent's note for a few seconds, and a pop-up still open for that reminder says so and goes. **Settings → Pop-ups → Show**
turns the full pop-up (when due, after an automatic run) and the small one on or off for every agent, with an override for
Claude or Codex.

### On your phone

**Settings → Phone** sends reminders to [ntfy](https://ntfy.sh) as well: subscribe to the same topic in the ntfy phone
app. Use your own server with an access token, or a topic on the public `https://ntfy.sh` (as the server, or as the
fallback topic URL Agent Reminders posts to, without the token, when your server can't be reached). Only reminders set
to send go to the phone: **Send to phone** in the editor, or `--push on` from an agent; new reminders are off. The
phone gets such a reminder when it comes due (with how late, if it is), its automatic run's result (a failed one with
high priority) and its expiry by a late rule (low priority); nothing while alerts are paused. Agents can turn a
reminder's push on or off, never set the server, the topic or the token.

## For agents

Agents talk to Agent Reminders through the `agent-reminders` command, from their own session.

### Teach your agents

**Settings → Agents** installs a small Claude Code skill and a marked note in Codex's `AGENTS.md`, so both know the
command. The same from a terminal:

```bash
agent-reminders setup install --claude     # writes ~/.claude/skills/agent-reminders/SKILL.md ($CLAUDE_CONFIG_DIR is honored)
agent-reminders setup install --codex      # adds a marked block to ~/.codex/AGENTS.md
agent-reminders setup status               # what is installed, and whether the app is running
```

`setup uninstall --claude` / `--codex` removes exactly what `install` added. Then ask your agent: "check this again
in three days".

### What the agent runs

```bash
agent-reminders add --title "Check the deploy soak" --in 3d --resume-self --session-name deploy-soak \
  --subject "Shipping the deploy and watching its soak" --close-when-done --json --prompt-file - <<'EOF'
Check the error rate of the deploy we shipped today and report whether it is safe to remove the old version.
EOF
```

- Session: inside Claude Code or Codex, `--session-name` (the session's name) and `--subject` (one line on what it is
  working on) are required; the session id and the folder are recorded by themselves (`--session-id` sets another id).
  They never go to the phone.
- Times: `--in 90m`, `--in 3h`, `--in 2d`, `--in 1w`, or `--at "2026-12-24 09:00"`, `--at 14:30`.
- Actions: `--resume-self` (Claude Code), `--resume <thread id> --agent codex`, `--new-session --cwd <dir>`, or none
  for a plain reminder.
- Commands: `--run "<shell command>"` (or `--run-file <path|->`) runs `/bin/zsh -l -c` in `--cwd` instead of a session.
- Automatic: `--auto` makes Agent Reminders do the action itself when it is due, once you have turned on **Settings → Agents →
  Allow automatic runs**. Agents can set `--auto`; nothing in the `agent-reminders` command can turn the switch on.
- Late: `--if-late <duration> <then>` (repeatable), `<then>` being `run`, `remind`, `expire`, `prompt=<text>` or
  `command=<text>`. The rule with the largest duration that fits applies; expired reminders are listed under **Expired**.
- Repeat: `--every <n>h|d|w` or `--cron "<minute hour day month weekday>"` (or `@daily`, `@weekly`…), from `--from <when>`,
  until `--until <when>` and/or `--times <n>`. Each occurrence is its own reminder; `dismiss` ends the series, `edit --no-repeat` stops it.
- Later: `agent-reminders list`, `show` (`--plan` shows exactly what would run), `snooze`, `edit`, `seen`, `done`, `dismiss`.
  `agent-reminders --help` lists everything; [docs/agent-usage.md](docs/agent-usage.md) is the guide the agents get.

## Permissions

None at install. With Ghostty as the terminal, the first session Agent Reminders opens there makes macOS ask once whether
Agent Reminders may control Ghostty (Automation). Terminal, iTerm2, Ghostex, cmux and VS Code need nothing. Agent Reminders needs no Accessibility, no notification permission (the panels
are its own) and no Full Disk Access. Open at Login is optional and only through the toggle you turn on.

## Limitations

- **Beta.** The reminder format and the CLI may still change before 1.0.
- **Automatic runs are yours to allow.** Off by default; only the Settings switch turns them on. Keep in mind that a
  program running as you (an agent with a shell, too) can change any app's preferences, the switch included: allow
  automatic runs only on a Mac where you trust what runs. **Pause Alerts** holds pop-ups and phone pushes, not
  automatic runs: turn the switch off to stop them.
- **Catch-up needs Agent Reminders running.** A missed reminder fires when the app next runs or the Mac wakes; turn on
  **Open at Login** in Settings → General so it runs after a restart.
- **Commands run as you**, in a login shell (your `.zprofile`), with no terminal: interactive commands get no input
  and are stopped after 10 minutes. Output over 1 MB is cut. Background jobs (`cmd &`) keep running after the
  command ends, but their later output is not kept and writing it can stop them: send it to a file.
- **Automatic runs go one at a time.** When many were missed at once (a long sleep), at most 5 start; the rest show
  their panel, with a line saying why.
- **Only Ghostex can find a session that is still open.** With Terminal, iTerm2, Ghostty, cmux or a custom command,
  Resume opens the session in a new window even if it is open elsewhere; close the old one.
- **Open Without Showing** can't move a custom command to the background (it opens as its line says), and VS Code always comes
  forward. If Terminal, iTerm2, Ghostty or cmux is already the front app, its new window still takes the keyboard.
- **VS Code opens Claude only, and waits for you.** It needs the Claude Code extension; the session opens with the
  prompt filled in, and you press Return to send it. So a session reminder set to run automatically shows its pop-up
  instead. Codex reminders need a terminal launcher. VS Code reads sessions from its own Claude Code config folder, not
  one a reminder recorded with `CLAUDE_CONFIG_DIR`.
- **Close the session when done** ends the session in Ghostex. Elsewhere it is an instruction in the prompt: the agent
  stops and says so, and you close the window.
- **Claude Code config folders.** `agent-reminders add` run in a session with a non-default `CLAUDE_CONFIG_DIR` records it, so
  Resume finds the session there. A resume reminder made in the app uses the config folder your shell sets.
- **Alerts need the app running.** A reminder that comes due while Agent Reminders is closed shows when it opens.
- **Prompts and commands are stored as plain text** on your Mac (see Privacy). Do not put secrets in them.
- **Not notarized.** See [First launch](#first-launch).

## Privacy

- **Your reminders stay on your Mac** in `~/Library/Application Support/Agent Reminders/reminders.json` (owner-only), with
  its run record in `reminders-runs.json` beside it. Launch prompts, scripts and command output stay in `runs/` for 7 days.
  Done, dismissed and expired reminders are deleted 30 days after they close.
- **Notification History is kept on this Mac** in `notices.jsonl` beside the reminder store, for 7 days by default. It keeps titles, outcomes and the references needed to find current reminders. It is never sent anywhere.
- **Prompts are plain text.** Anything an agent or you write into a reminder is readable by your user account.
- **Network:** GitHub for the daily update check, your ntfy server if you set up Settings → Phone, one anonymous usage
  report a day (you can turn it off, see [Usage data](#usage-data-and-reports)) and a bug report or feature request when you
  send one. No crash reporting, no accounts. The `agent-reminders` command sends nothing.
- **What goes to the phone:** the reminder's title, the kind of action (resume, new session, command, reminder), the
  folder's name (not its path) and how late — never the prompt, the command, paths, session ids or notes. A topic on
  a public server is readable by anyone who knows its name: pick a long random one, and keep secrets out of titles.
  The access token and the fallback topic URL are kept in your login keychain; the server and topic in Agent Reminders'
  preferences.
- **Agent text never reaches a shell line**, except a command reminder's own command, which is shell by design: read it
  in the editor or with `agent-reminders show <id> --plan` before you run it or allow it to run automatically. The prompt
  goes to a file the launch reads (with VS Code, into the extension's link, percent-encoded inside single quotes); ids,
  folders and titles are checked and quoted. Sessions start in a login shell without the parent session's variables and without any
  permission flags.
- The agent you resume sends what it reads to its own provider (Anthropic, OpenAI), as in any session you start.
- **Allow automatic runs guards against agents limited to the `agent-reminders` command.** An agent that can run any shell
  command as you can also run commands itself, change Agent Reminders' preferences file, or read the ntfy token with
  `/usr/bin/security`: macOS doesn't separate programs running as the same user.

### Usage data and reports

**Usage data (on by default).** Once a day Agent Reminders sends one anonymous report, so I can see which versions and
settings are used and what to fix next. The report never holds the text, title, prompt, command, folder, session or id of
any reminder, your ntfy server or topic, or anything that identifies you. It holds:

- a random ID made on your Mac (not tied to you, your Mac or your Apple ID), the day, the app version and build, the macOS
  major version (for example 27), Apple Silicon or Intel, and your language;
- how long ago Agent Reminders was installed, in ranges (0, 1, 2–7, 8–30, 31–90, 91+ days);
- which of my other apps are installed on this Mac: only their names, checked against a fixed list of my apps (for example MeetAlert or PullPing);
- which settings are on: booleans, choices and count ranges (0, 1–2, 3–5, 6–10, 11+), such as the launcher you picked, whether
  automatic runs, phone push and Open at Login are on, whether sessions open shown or not, whether a custom command is set (never the command), the default
  snooze, the pop-up style per case, which pop-up kinds are on for all agents (due, ran, marks) and how many per-agent overrides, the main window's filter and grouping, and how many reminders are scheduled ([the full list](Sources/AgentReminders/Store.swift),
  `usageSettings()`);
- how Agent Reminders was installed (Homebrew, downloaded into Applications, or elsewhere; found from Homebrew's folder names and links, no file is read) and your update choice, whether automatic installation is on, and whether you skipped a version;
- counts since the last report: launches, launches after a run that did not quit normally (a crash, force quit or power loss), Settings, the Guide and What's New opened by you, reminders created in the app, reminders run (a session or a command) by you or automatically, reminders
  marked done, dismissed or snoozed, phone pushes sent, and which button you chose on the feedback and Ko-fi cards.

The complete list of fields is one function: `UsageData.report` in [UsageData.swift](Sources/AgentReminders/UsageData.swift).
The report goes through a small relay I run on Cloudflare, which stores it and forwards it to [TelemetryDeck](https://telemetrydeck.com)
(EU-hosted, built for privacy). Neither stores your IP address. The first report waits at least 24 hours after you install or
update to a version that has the switch.

**Turn it off:** Welcome, Settings → General → Usage Data, or `defaults write com.padina.agentreminders usageDataEnabled -bool false`.
Off deletes the random ID and any counts not yet sent, and nothing more is sent.

**Bug reports and feature requests** you send from the app (**Report a Bug…** and **Request a Feature…** in the menu) go
through the same relay, which stores the report and opens a public GitHub issue for it. A report holds what you type, the
app and Mac details shown under the checkbox (app and macOS version, Apple Silicon or Intel, launcher, and whether automatic
runs and phone push are on; ticked by default, untick to leave them out) and a few fields that help the relay drop spam
(how long the form was open). Source builds (without the release relay) open GitHub in your browser instead and send nothing.

## Uninstall

1. Remove the agent setup in **Settings → Agents** (or `agent-reminders setup uninstall --claude` and `--codex`), then quit
   Agent Reminders.
2. Homebrew: `brew uninstall --cask agent-reminders`. Otherwise delete `/Applications/AgentReminders.app`.
3. Delete its data: `~/Library/Application Support/Agent Reminders` and `~/Library/Preferences/com.padina.agentreminders.plist`.
4. If you turned on Open at Login, it is removed with the app; check
   **System Settings → General → Login Items & Extensions**.

## Feature requests and contributions

The quickest way is from the app: **Report a Bug…** or **Request a Feature…** in the Agent Reminders menu. No GitHub account
needed; your report becomes a public GitHub issue, so leave out anything private.

Or on GitHub: have an idea for Agent Reminders? [Request a feature](https://github.com/roypadina/AgentReminders/issues/new?template=feature_request.yml) and say what you're trying to do; that matters more than the exact feature. Found a bug? [Report it](https://github.com/roypadina/AgentReminders/issues/new?template=bug_report.yml). Agent Reminders is in beta, so a bug report counts as much as a feature request.

Code is welcome too: small, focused pull requests, and an issue first for anything bigger. See [CONTRIBUTING.md](CONTRIBUTING.md).

Tipped on [Ko-fi](https://ko-fi.com/roypadina)? Add your Ko-fi name to the request and it goes to the front of my queue. It's a thank-you, not a purchase: no promise on what ships or when.

## More Mac apps by Roy

Free, open-source Mac menu-bar apps and terminal tools, all on one site: **[apps.roypadina.synology.me](https://apps.roypadina.synology.me/)**.

- [PullPing](https://apps.roypadina.synology.me/apps/pullping/) — Know when your pull requests need you, across every GitHub account.
- [AgentsSessionHopper](https://apps.roypadina.synology.me/apps/agents-session-hopper/) — Profiles for Claude Code. One conversation, any of your accounts.
- [Agents Monitor](https://apps.roypadina.synology.me/apps/agents-monitor/) — See your Claude Code and Codex usage limits before you hit them.
- [MeetAlert](https://apps.roypadina.synology.me/apps/meetalert/) — Meeting alerts you can't miss: a popup that stays, a phone push that escalates.

## Support

If Agent Reminders brings back a session you would have forgotten, you can support its development. It's optional and
always appreciated.

Once in a while, Agent Reminders asks too. After you act on a reminder and then glance at the menu-bar panel with nothing
due, a small card can show up about 10 seconds later. It only appears after 5 reminders acted on and at least 7 days,
and at most 3 times a year. "Ask me in 2 weeks" snoozes it, and "Nope, don't ask again" keeps it away until the next
major version. It never takes keyboard focus, it fades if you step away, and its counts stay on your Mac.

[![Support me on Ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/roypadina)

A ⭐ on the repo helps just as much.

## License

[MIT](LICENSE) © 2026 Roy Padina
