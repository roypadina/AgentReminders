# For coding agents

Agent Reminders has two apps: Swift for the Mac (here) and C# for Windows, in its own repo [AgentReminders-Windows](https://github.com/roypadina/AgentReminders-Windows) (in development), which holds this repo as a pinned submodule.

**A change to what the core or the app decides, stores or says is done when both repos have it and both pass the vectors in `vectors/`.** This repo is the source of the shared files (`vectors/`, `docs/agent-usage.md`): change them here, never in the Windows repo's submodule. Order:

1. Here: the Swift change and the vectors (`WRITE_VECTORS=1 swift test --filter VectorTests`, see [vectors/README.md](vectors/README.md)), commit, push.
2. In the Windows repo: move the pin (`external/AgentReminders`), change the C# code, run the tests, push.

A fix that starts on Windows: push it, bring it here, then set `twin-seen` here to that Windows commit. Every change here gets a line in the Windows repo's `MAC-CHANGES.md` (`to do`, `done` or `not for Windows`): the maintainer decides, so ask. A Windows change this app does not need: move `twin-seen` and say why in the commit.

Public repository: never a token, a real name, an ntfy topic or a personal path, also not in tests and vectors.
