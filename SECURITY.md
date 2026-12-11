# Security Policy

## Reporting a Vulnerability

Agent Reminders starts AI coding agents (Claude Code, Codex) in a terminal with a prompt an agent wrote, so
security reports are taken seriously. Please **do not** open a public issue for security problems.

Instead, use GitHub's private vulnerability reporting
(**Security → Report a vulnerability** on this repository).

You'll get an acknowledgement within a few days. Once a fix is available it will be released
and the report disclosed, with credit unless you prefer otherwise.

## Scope

Agent Reminders runs on your Mac. Its network traffic is Sparkle's daily update check, your
ntfy server if you set up phone pushes, and in release builds the feedback and usage-data relay (one anonymous report a day,
which you can turn off, and the bug reports you send; see README, Privacy). It requests no elevated privileges. Relevant areas:

- **Launching agents:** nothing starts without a click, unless you turn on Settings → Agents → Allow
  automatic runs (off by default; the `agent-reminders` command cannot turn it on, though a process that can run shell commands as you could still change the app's settings). The prompt an agent wrote is written to an
  owner-only file and passed as `"$(< file)"`; it never becomes part of a shell line. VS Code is the one exception: the
  prompt goes into the Claude Code extension's link, percent-encoded to `[A-Za-z0-9-._~%]` inside single quotes. Session ids,
  folders and titles are validated and shell-quoted (`LaunchPlanner`). Ghostex gets arguments, not
  shell text. Agents start in a login shell without the agent-session variables of the app's
  environment, and without any permission flags.
- **The `agent-reminders` command:** it only reads and writes the reminders file; it never starts or
  signals the app and never runs anything itself (`--run` only stores a command reminder).
- **Command reminders:** a `--run` command is shell by design. It runs as you in a login shell in the
  reminder's folder, without the agent-session variables, and is stopped after 10 minutes.
- **Local data:** reminders, including their prompts, are plain text in
  `~/Library/Application Support/Agent Reminders` (owner-only); delete the folder to remove them.
