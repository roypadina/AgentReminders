# Contributing to Agent Reminders

Thanks for your interest! Bug reports, feature ideas, docs and code are all welcome.

## Ground rules

- **`main` is protected.** No direct pushes; changes land via Pull Request and are
  reviewed/merged by the maintainer ([@roypadina](https://github.com/roypadina)).
- Be respectful — see the [Code of Conduct](CODE_OF_CONDUCT.md).
- Keep changes focused. One logical change per PR, smallest diff that solves it.
- Keep it public-clean: no real session ids, prompts, folder paths or names in code, fixtures,
  screenshots or issues. Use made-up ones (`~/Code/app`, `alice`).

## Getting started

```bash
git clone https://github.com/roypadina/AgentReminders.git
cd AgentReminders
swift test                 # core logic tests
./build.sh                 # builds dist/AgentReminders.app
# install dist/AgentReminders.app to /Applications to test it: on macOS 27 the menu-bar item only shows for the /Applications copy
```

Requirements: **macOS 14+**, Xcode or the Xcode command line tools (Swift 6.0 or later).

`Scripts/package_app.sh` (what `build.sh` runs) signs with `AGENT_REMINDERS_SIGN_IDENTITY` if set, falls
back to the maintainer's stable identity when it is in your keychain, and otherwise signs ad hoc.
Use your own code-signing certificate through `AGENT_REMINDERS_SIGN_IDENTITY` if you want a stable
signature between builds. `RELEASE=1 ./build.sh` also strips the binary and writes `dist/AgentReminders.zip`.

To try the `agent-reminders` command without touching your real reminders, point it at a scratch file:

```bash
swift build
AGENT_REMINDERS_STORE=$TMPDIR/ar-test.json .build/debug/AgentReminders add --title test --in 1h --session-name test --subject "Trying the CLI" --json
```

## Layout

- `Sources/AgentRemindersCore` — UI-free, tested logic: the reminder model and its states, the
  reminders file and run record, time parsing, the `agent-reminders` command, launch planning, agent setup.
- `Sources/AgentReminders` — the SwiftUI/AppKit menu-bar app: status panel, main window, alert
  panels, settings.
- `Tests/AgentRemindersCoreTests` — tests for the core; fake sessions and folders only.
- `Tests/AgentRemindersScreenshotTests` — renders the README screenshots (skipped unless
  `RENDER_DIR=<dir>` is set).
- `Assets/icons` and `AppIcon.icon` — SVG sources and the Liquid Glass icon; regenerate the PNG and
  icns files with `Scripts/make_icons.sh` (needs `brew install librsvg`).

## Workflow

1. **Fork** and branch: `git checkout -b feat/my-thing`.
2. Make your change; run `swift test` and try it in the packaged app.
3. Match the surrounding style; no drive-by refactors.
   A change users can see (new feature, changed behaviour, moved or renamed control) also updates
   `Sources/AgentReminders/GuideContent.swift`: a What's New page stamped `"NEXT"` (or `updated: "NEXT"` + `changed:` on the
   feature's existing page), every guide page that describes it, and the CHANGELOG. Fixes get no page.
   `swift test --filter AgentRemindersScreenshotTests` checks the pages and renders them, light and dark, into `$RENDER_GUIDE`
   (default `$TMPDIR/guide-renders/AgentReminders`).
4. Open a **Pull Request** against `main`. CI must be green and the maintainer must approve.

## Commit messages

[Conventional Commits](https://www.conventionalcommits.org): `feat: ...`, `fix: ...`, `docs: ...`.

## Feature requests and bugs

- **Feature requests:** [open one](https://github.com/roypadina/AgentReminders/issues/new?template=feature_request.yml) and say what you're trying to do; that matters more than the exact feature. Search the [open requests](https://github.com/roypadina/AgentReminders/issues?q=is%3Aissue+is%3Aopen+label%3Aenhancement) first and 👍 an existing one if it's there.
- **Bugs:** use the [bug report](https://github.com/roypadina/AgentReminders/issues/new?template=bug_report.yml).
- **Ko-fi supporters:** add your Ko-fi name to the request and it goes to the front of my queue. It's a thank-you, not a purchase: no promise on what ships or when.
- **Bigger changes:** open an issue before the PR so we agree on the shape first. Small, focused PRs can come straight in.
- Replies are best effort, evenings and weekends. I read everything.
