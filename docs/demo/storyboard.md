# Agent Reminders demo — storyboard (12.4 s, loops)

Real code: `PopupView` + `AlertContent` (the due reminder's pop-up, exactly the root view `AlertPanels` puts in its panel), `StatusPanelView` (the status
item popover), `StatusItem.glyph(_:dot:)` (the menu-bar icon and its due dot), `Store`, `Fixtures`, `Reminder`, `Remind`, `When` and
`LaunchPlanner.promptText`, compiled unchanged from `Sources/AgentReminders` + `Sources/AgentRemindersCore` as static modules (`render.sh`; the UI module
with `-enable-testing`, the scene `@testable import`s it; `main.swift` left out). The pop-up is drawn with `ImageRenderer`; the status panel (a ScrollView
whose height arrives a run-loop turn later, AppKit-backed buttons) is hosted in an offscreen borderless window and `cacheDisplay`ed, like the app's own
`ScreenshotRenderTests`. Fake data: the app's own `Fixtures.sampleStore()` (memory-only store, mode `.fixture`: no keychain, no reminders file, no
launch), with reminder `1a2b3c4d` (Claude session `deploy-soak`, `~/Code/app`) given the text of the guide's "Reminders your agents set" picture
(`GuideContent.swift`: title "Check the deploy soak", subject "Watching the deploy", the two-line prompt) and the three other due fixtures removed.
Upcoming: `5e1a7c90` snoozed until tomorrow 9:00, `7a3c9eb2` tomorrow 10:00, `8b4daf03` tomorrow 2:30 PM (fixed clock times, so the labels never depend on
the render's minute).

Numbers and words come from the app, not typed in: the count is `Store.due.count` (0 → 1 → 0), the dot is `StatusItem.glyph(dot: due > 0)`, the pop-up's
style is `AlertPanels.resolve` at the default Settings (a reminder that just came due = a closed Capsule), its text is `AlertContent.content` ("Reminder
due", "now", "Resume Claude session 0f3c… · ~/Code/app · deploy-soak", Resume Session / Snooze / Done / Details / ✕). The CLI reply is CLI.swift's `add`
line with its own formatter and `When.firesIn` at pinned dates (Wed Dec 9 9:00 → Sat Dec 12 9:00); the resumed session's prompt is
`LaunchPlanner.promptText` of that reminder at the same pinned dates; the Terminal title is `LaunchPlanner.plan`'s "Agent Reminders: <title>".
Typed by hand (commented in `scene.swift`): the agent's shell command (verbatim from the guide picture), the menu-bar clocks, the terminal chrome and the
agent's one reply line.

State machine (checked in source): `agent-reminders add --in 3d` leaves the icon plain (the icon shows only what is due: `StatusItem.render`). When it
comes due, the dot, the count and the pop-up arrive together (`Store.sync` → `AlertPanels.sync` → `add`: 0.25 s fade, no slide, top right 12 pt under the
menu bar, `PopupBlockLayout.frame`). Exactly one due reminder, so it is a lone Capsule, not the group block (`AlertPanels.target`). A Capsule under the
pointer opens (`PopupState.isOpen`; not `forced`, so its chevron shows). Resume Session = `Store.run`: while the launch is in flight the button reads
"Starting…" and is disabled (AlertPanel.swift:533/535); on success the reminder is marked done by "launch" (`Reminder.launched`), so it is no longer due,
the pop-up goes (`AlertPanels.remove`: 0.15 s fade) and the dot and count clear; Terminal opens `claude --resume <session>` in `~/Code/app` with the
prompt file. A left click on the icon opens the popover (`StatusItem.togglePopover`, icon highlighted while shown): nothing due, Upcoming only.

| # | Scene | Start | Dur | What happens | Caption |
|---|-------|-------|-----|--------------|---------|
| 1 | set | 0.0 | 2.6 | Terminal frontmost, clock Wed Dec 9 9:00 AM, icon plain. The agent's `agent-reminders add --title "Check the deploy soak" --in 3d --resume-self --session-name deploy-soak --subject … --prompt-file -` with its heredoc; at 1.0 s the reply appears: "Reminder 1a2b3c4d set for Sat, Dec 12 at 9:00 AM (in 3d): resume this session." | Your agent sets a reminder to come back |
| 2 | due | 2.6 | 2.4 | Desktop, clock Sat Dec 12 9:00 AM. At 0.35 s the icon gets its dot and "1" and the closed Capsule fades in top right ("Reminder due · Check the deploy soak · ⌄ · Resume Session · …"). Cursor appears at 1.05 s, glides onto the title; at 1.75 s the Capsule opens (badge "now", what a click runs, Snooze / Done / Details, ✕). | Three days later, it pops up on time |
| 3 | resume | 5.0 | 2.2 | Cursor glides to Resume Session, clicks at 0.9 s: the button reads "Starting…", dimmed. | One click resumes the same agent session |
| 4 | resumed | 7.2 | 2.8 | At 0.3 s the launch worked: the pop-up fades out (0.15 s), dot and count clear, Terminal comes to the front with the window "Agent Reminders: Check the deploy soak": `~/Code/app`, then the reminder prompt (who set it, when, Reminder, What to do). At 1.4 s the agent starts on it. Cursor fades out. | The agent picks up where it left off |
| 5 | panel | 10.0 | 2.4 | Cursor appears, glides to the icon, clicks at 0.95 s: icon highlights, the popover opens (0.12 s): "Agent Reminders", Upcoming: Review the release notes draft (snoozed, Tomorrow 9:00 AM), Look at the nightly benchmark trend (Tomorrow 10:00 AM), Clean up old feature flags (Tomorrow 2:30 PM), Open Agent Reminders. | What comes next waits in the menu bar |

Transitions: 0.2 s crossfade between scenes; captions fade old 0–0.12 s / new 0.12–0.35 s; the last 0.2 s dissolves into scene 1's first frame.
Cursor: system arrow (`NSCursor.arrow`), eased glides on a slight arc, click = dip + ripple; only while it points at something.
Render: `./render.sh` (swiftc for the two static modules + kit + scene, 30 fps frames, encode). Poster frame 165 (5.5 s: the Capsule open under the pointer).
Least real: the pop-up's `.regularMaterial` renders as a flat dark colour offscreen; the Capsule's 540 pt width is drawn 1:1 on the 960 pt canvas, so it
looks larger than on a real screen; no hover or pressed states inside SwiftUI views; the open/close is a 0.2 s crossfade, not the app's spring.
Determinism: `ImageRenderer`'s first passes of the Capsule come out "cold" (they differ from the settled form and vary when the Mac is busy), so
`scene.swift` renders each one, lets the run loop settle and renders again until two settled passes agree.
