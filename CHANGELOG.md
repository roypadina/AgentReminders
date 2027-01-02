# Changelog

All notable changes to Agent Reminders are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- **Notification History** (⌘Y) lists every reminder pop-up with what happened to it: shown, snoozed, missed, run, or marked by an agent. Its buttons still work there, and a reminder you dismissed by mistake can resume its session with one click. Settings › General sets how many days it is kept, from 1 to 365; it starts with 7.
- **Copy for Agent** hands a reminder to an agent session you already have open: it copies a short prompt, you paste it there, and the agent reads the reminder with `agent-reminders show`. It is on the pop-ups, in the menus (⇧⌘C) and in the editor. Copying changes nothing on the reminder.

### Changed
- The guide for agents (`agent-reminders setup guide`, the Claude Code skill and the Codex note) is one text for macOS and Windows.
- A command that fails now counts as one of its `--times`, once per time. `--every 1h --times 3` with a command that always fails ends after three times; the last one stays due until you run or close it.
- ⌘D and ⌘↩ leave you alone while you type in Search.
- Quitting, also to install an update, asks first when a reminder is still running or the editor has unsaved changes.

### Fixed
- **Automatic runs after a quit:** a run that was waiting or not finished when Agent Reminders closed now says so in its pop-up, and only a click runs it again. Before, it looked like an ordinary due reminder.
- Quitting stops a running command and what it started. Before, it went on without its 10-minute limit and its result was lost.
- A run that waits behind another one checks again when its turn comes: it does not start when you have turned off automatic runs, and a late rule such as “expire” applies.
- When you or an agent change a reminder’s time, prompt or action while its session is starting, it stays scheduled with the change, and a note tells what became of the run. Before, it was marked done although the new prompt had never run.
- A session whose agent is missing or fails right after its start is no longer marked done. Its pop-up shows the exit status.
- Saving in the editor keeps what an agent changed in the meantime, and Run Now no longer runs a prompt the editor does not show. Turning on “Run automatically” is refused when the action has changed since you opened the editor.
- Undo no longer brings back a reminder that an agent has deleted, or takes back a newer change or run.
- A reminder you start early no longer runs a second time by itself when its time comes, also when you undo a change or edit its prompt after the start, or Agent Reminders closes before the run has ended. It waits for your click then. That also holds when you snooze or close it while it runs and reopen it later, when you run a dismissed one from the Notification History, when you move it to another time and back, and after a restart.
- Undo and Redo start nothing. A reminder whose time passed while it was deleted, closed or moved comes back in a pop-up and waits for your click, also when it is set to run automatically.
- Editing a repeating reminder while it runs no longer gives it one run more than `--times` allows. A time that had its run early also counts when the Mac sleeps through it or another run goes on past it, and a run that a quit cut off counts too.
- Undo of Mark as Done on a repeating reminder keeps in mind that its next time had its run. While that one is still running, Undo waits and can be tried again.
- `agent-reminders edit <id> --prompt-file -` no longer freezes the app and other commands while it waits for its text, and refuses a new time that has passed by then.
- The ntfy access token is sent only to the server you entered it for. After you change the server, enter the token for the new one.
- Removing the Claude Code skill leaves other files in its folder, and the Codex note is refused, not guessed, when its markers in `AGENTS.md` are damaged.
- Every damaged reminders file is kept. Before, a second one replaced the copy of the first.
- Pop-ups: the next one waits up to a second before it appears under your pointer in the place of the one you just closed, rows no longer open by themselves under it, and the sound plays when the reminder is really on screen.
- An agent’s “seen” or “done” mark that waits below the visible rows stays long enough to be seen, and a problem note is no longer hidden behind a preview.
- An agent’s “seen” while its session is still starting, and its note, are kept.
- An open menu-bar menu no longer snoozes, closes or runs a reminder that was moved after you opened the menu, or runs one whose action has changed.
- A command file with Windows line ends is accepted.
- **Codex in its usual sandbox** may not write to the reminders folder. The command now says so and tells the agent to ask you for access, and never to change the sandbox settings. The guide and the Codex note say it too, and how Codex comes back to its own session. Run `agent-reminders setup install --codex` again to get the new note.
- `agent-reminders setup uninstall --codex` no longer leaves an empty `AGENTS.md` behind.
- A new reminder no longer shows “The title is empty” before you have typed anything.
- Settings › Phone no longer shows “Sent” next to a server or topic you have not tested, and Copy for Agent says “Copied” only when something was copied.
- A note tells when a command’s output could not be written because the disk is full, and output older than 7 days goes also when nothing runs.
- The Welcome window and the guide say what is true about automatic runs, the rows of a group and the folder.

## [0.7.0] - 2026-12-31

### Added
- Choose when a pop-up tells you about a new version: when it is out, once a week or never. The menu and Settings always show it, with the changes of every version you missed.
- See the news of every release you missed together in What’s New.
- Drag reminder pop-ups where you want them, including grouped reminders.

## [0.6.2] - 2026-12-30

### Added
- The Welcome window lets you turn off anonymous usage data.

### Fixed
- A bug report or feature request you have typed but not sent is back when you open the window again after a quit, an update or a crash. It is kept only on this Mac.

## [0.6.1] - 2026-12-28

### Fixed
- **Long reminder titles can be read in full.** A pop-up shows two lines of the title before it cuts it, an opened reminder shows all of it and its notes, and the arrow appears only when there is more to see.

## [0.6.0] - 2026-12-27

### Changed
- **A new look for the whole app.** The panel starts with one sentence, such as "4 of 7 need you", each due reminder is a card with its action and Done on it, and a click on a card opens its other actions.
- A reminder closed with Done or Dismiss on its card in the panel can be brought back with Undo. A Capsule pop-up stays open with its pin.
- Settings has its pages in a sidebar. Every setting is where it was, and the menu-bar menu and keyboard shortcuts have not changed.

## [0.5.0] - 2026-12-25

### Added
- **Open without showing:** Settings › Sessions › Showing the session sets whether a session comes to the front (Open & Show) or opens without bringing its app forward (Open Without Showing), one choice for your clicks and one for automatic runs. It applies to Terminal, iTerm2, Ghostty, Ghostex and cmux; a custom command opens as its line says, and VS Code always shows. `agent-reminders show <id> --plan` says which applies.

### Changed
- Automatic runs no longer bring their session or its app to the front. A session already open in Ghostex still gets the reminder, where it is. Settings › Sessions › Automatic runs brings back the old way; a click still shows the session.
- Settings › Sessions: "Focus the session when it is already running" is now "Reuse the session when it is already running".

### Fixed
- Ghostex: a reminder that could not be sent to its open session was marked done anyway. It now stays due and says why, and a session that is asleep wakes up to get it.
- Ghostex: when it does not answer whether a session is already open, Agent Reminders says so instead of starting a second copy.

## [0.4.0] - 2026-12-22

### Added
- **Automation ran:** a reminder that ran a session by itself says "Automation ran · waiting for the agent" until that session answers, in its pop-up and in the list.
- Agents mark the reminder that started their session: `agent-reminders seen <id> --note "…"` as soon as they read the prompt and `agent-reminders done <id> --note "…"` when they finish. The prompt now carries the reminder's id and asks for both. `seen` on a reminder that is due closes its pop-up the same way; it stays scheduled, and a snooze or a new time brings the pop-up back.
- A small pop-up shows each agent mark (Agent on it, Done by agent, Dismissed by agent) with the agent's note, then goes after 5 seconds (it stays while you point at it). A pop-up still open for that reminder turns into it and goes the same way.
- **Repeating reminders:** `--every 12h|1d|1w` or a full cron schedule (`--cron "0 9 * * 1-5"`, `@daily`…), with a start (`--from`) and an end (`--until`, `--times`), on `add` and `edit` (`--no-repeat` stops it). When an occurrence is done or expires the next one is set from its planned time, so after a long sleep it runs once and then waits for the next slot; one whose run failed moves on to its next slot by itself. Dismiss ends the series. `list`, `show`, `--json` and the app's rows show the repeat.
- **Settings → Pop-ups → Show:** turn the full pop-up when a reminder comes due, the one after an automatic run, and the small agent-mark pop-up on or off for all agents, with an override for Claude or Codex. A failed automatic run, or one that did not run by itself, always shows.

### Changed
- The app reads changes from `agent-reminders` at once instead of within 30 seconds.
- Usage data (when on) also says how the app was installed (Homebrew or download), Sparkle's update settings, launches and whether the last run quit normally, how often Settings, the Guide and What's New are opened, which pop-up kinds are on (and how many per-agent overrides), and the main window's filter and grouping. README › Usage data lists every field.

## [0.3.1] - 2026-12-15

### Changed
- What's New now ends with a "Fixes in this update" page that lists the bug fixes of each release, starting with the fixes from 0.3.0.

## [0.3.0] - 2026-12-14

### Added
- When several reminders are stacked in one pop-up, the header has a **Dismiss All** button that dismisses every reminder (also those under "+N more") and closes any note, and each row has its own ✕ (VoiceOver reads the action and the title) that works without opening the row or its "…" menu. Dismissing the last row closes the pop-up.

### Fixed
- The update window (Check for Updates…) now closes the status panel right away, like every other window opened from it.

## [0.2.2] - 2026-12-13

### Added
- Every pop-up now shows the app's icon and name at its top left, so you can tell which app it comes from.

## [0.2.1] - 2026-12-12

### Changed
- The daily usage report also says which of my other apps are installed on the same Mac (app names from a fixed list, nothing else), so I can see which apps are used together.
- Claude Code skill: the session name comes from `/rename` or the Ghostex title; the agentctl fallback is gone.

### Fixed
- Ghostex: resuming a session that is already open in Ghostex focuses it and sends it the reminder, instead of starting a second copy that fails with "session is open and active somewhere else". Newer Ghostex versions answer the focus and send-message calls differently, and Agent Reminders now reads both.

## [0.2.0] - 2026-12-12

### Added

- **Report a Bug…** and **Request a Feature…** in the menu: write it in the app and it becomes a GitHub issue, no GitHub
  account needed. You choose whether to include the app and Mac details (versions, launcher, automatic runs and phone push on/off).
- Now and then, after you act on a reminder, a small card asks whether anything is broken or missing. "Don't Ask Again"
  stops it for good.
- Anonymous usage data, sent once a day (app and macOS version, which settings are on, counts such as reminders run or
  snoozed). Turn it off in Settings › General › Usage Data. Details in the README.

## [0.1.1] - 2026-12-11

### Added

- Sessions can open in cmux and in VS Code. VS Code opens Claude reminders in the Claude Code extension, with the
  prompt filled in for you to send, so reminders set to run automatically show their pop-up there instead; Codex
  reminders need a terminal.

### Changed

- Settings › Agents › Allow automatic runs: the footer now says that no `agent-reminders` command turns it on.
- The README's pop-up and panel screenshots have dark-mode versions.

## [0.1.0] - 2026-12-11

### Added

- Reminders your agents set: `agent-reminders add` with a time (`--in 3d`, `--at 14:30`), a prompt, and an action:
  resume this Claude Code session (`--resume-self`), resume a Codex thread, start a new session in a folder, or just
  remind you. `list`, `show`, `snooze`, `edit`, `done` and `dismiss` with `--json` for agents.
- Every reminder carries the session that set it: inside Claude Code or Codex, `add` needs `--session-name` and
  `--subject` (exit 2 without them, saying which is missing); the session id (`$CLAUDE_CODE_SESSION_ID` or
  `$CODEX_THREAD_ID`, or `--session-id`) and the folder `add` ran in are recorded for every action, remind-only too.
  The main window's rows show the action, the session's name and the folder's name (the full folder in the tooltip),
  Group By › Session groups by name, search finds name, subject, id and folder, Details has a From session section
  (copy the id, show the folder in Finder) and the pop-ups' line names the session. `edit` changes the name and the
  subject; `show` and `--json` have `session_name`, `subject`, `session_id` and `origin_cwd`. Phone pushes leave all
  of it out. Reminders from before keep loading.
- Agent setup: `agent-reminders setup install --claude` / `--codex` (and Settings › Agents) installs a Claude Code skill or a
  marked `AGENTS.md` note; `uninstall` removes exactly what it added.
- Alert panels that stay until you act: Resume Session / Start Session with one click, Snooze with your default time
  and a menu of others, Done, Dismiss and Details. A failed launch shows why and offers Try Again.
- Pop-up styles per case: a reminder that comes due is a Capsule (one line that opens when you point at it, or on a
  click on its title or chevron); one back from a snooze, or still due after 10 minutes, is a full Hairline card. Settings ›
  Pop-ups changes each, with Preview and Restore Defaults.
- Two or more due at once share one card in the corner: "N reminders due", then a row each with its state, title,
  main button and "…" menu, at most 5 rows, then "+N more — Open Agent Reminders". Settings › Pop-ups › Reminders in a
  group: Click to expand (a click opens one row in place, the card grows downward) or Always expanded. A row back from
  a snooze or a failed run is always open. Nothing moves when you point at it.
- Menu-bar icon with a dot and a count, a status panel of what is due and what comes next, and a menu with the due
  reminders, New Reminder…, Pause Alerts and Settings.
- Main window: Due, Upcoming, Snoozed, Done, Dismissed, Expired and All, grouped by session, agent or folder, with search
  (`session:` and `folder:`), a context menu and the reminder editor.
- Reminder editor: title, notes, quick times, the four actions, recent Claude Code sessions, a folder picker, the
  prompt and Close the session when done; Run Now; past reminders open read-only with Duplicate.
- Sessions open in Terminal, iTerm2, Ghostty, Ghostex (focuses a session that is still open) or a command of your
  own, with optional wrapper commands for `claude` and `codex`.
- Shell-command reminders: `--run <command>` / `--run-file <path|->` runs `/bin/zsh -l -c` in the reminder's folder
  without the agent's variables, stopped after 10 minutes, its output (up to 1 MB) kept for 7 days; Run Command in
  the pop-up, Show Output after. A command (`--run`, `--if-late … command=`) with control or invisible characters
  is refused.
- Automatic runs: `--auto` (and Run automatically in the editor) resumes, starts or runs the command by itself when
  due, only while Settings › Agents › Allow automatic runs is on (off by default; the CLI can't turn it on). A quiet
  "Ran automatically" Capsule after; a failed run is a Hairline card with Run Again and Show Output. Automatic
  reminders carry an Automatic badge everywhere. They run one at a time; after a long sleep at most 5 start and the
  rest show their panel.
- Catch-up and late rules: a reminder missed while the Mac slept or the app was closed fires at launch or wake;
  `--if-late <duration> run|remind|expire|prompt=<text>|command=<text>` (and the editor's "If it runs late") decides
  what happens when it is that late. Expired reminders get their own list.
- Phone pushes through ntfy (Settings › Phone): your own server with an access token, or a topic on the public
  ntfy.sh, with a fallback topic URL; the token and fallback URL in the login keychain. A reminder coming due (with
  how late), an automatic run's result and an expired one; title, kind of action, folder name and lateness only,
  never the prompt or the command. Only reminders set to send go: `--push on` from an agent or Send to phone in the
  editor, off by default.
- Settings (General, Pop-ups, Sessions, Agents, Phone), About, a first-run Welcome, the Agent Reminders Guide tour and What's New after
  updates, in-app updates through Sparkle.
