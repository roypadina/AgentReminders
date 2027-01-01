# Agent Reminders test vectors

The Swift core generates these cases. The Windows core can replay the same inputs and compare its results with the recorded expectations.

| File | Input and result |
| --- | --- |
| `when.json` | Duration and date text, parsed values and refusals. Local dates and clock times cross both DST changes in Berlin and New York. |
| `repeat.json` | Interval and cron text, stored rules, titles, the next five slots from the base, and next and latest slots relative to `now`. |
| `reminders.json` | Stored reminder objects before and after operations, with refusal messages, late handling decisions, run caps, rolls, agent marks and list changes. |
| `file.json` | Exact input bytes, decoded data, contents after a no-op and after appending the supplied reminder, any repair backup and failure text. Both repair modes are exercised. |
| `labels.json` | Date labels and quick options in en_US and en_GB, option order, relative time and duration labels. |
| `cli.json` | One `CLI.run` call per scene with arguments, environment, stdin, fake files, store bytes, settings and clock. Results include stdout, stderr, status and store bytes after the call. |
| `prompts.json` | Launch prompts and fallback text when a folder or session is gone. |
| `copy.json` | Copy for Agent prompts, with localized times, safe quoting and rejected ids. |
| `ntfy.json` | Phone messages, publish payloads and fallback URL splitting. No requests are sent. |

Each file has the form `{"cases":[{"name":"…","input":{},"expected":…}]}`. A case with `"machine":true` contains platform-specific text, a command, or a path convention. Windows supplies its corresponding wording for those parts. For `launched`, the optional parameter `beforeLaunch` is the reminder as it was when its launch began. Dates are ISO 8601 in UTC and local calendars use the supplied IANA zone. A JSON null represents an absent result, field value or file where applicable.

Expand `{home}` to a synthetic home when replaying a case and normalize it again in the result. For CLI scenes, create the `work` folder from `PWD` and the listed files and folders relative to that home. CLI output, errors and store files are strings, including when they contain JSON. Compare them byte for byte after placeholder substitution, preserving the store's escaped slashes and line endings. Invalid UTF-8 is written as an object with a `base64` string. The fixtures call the Swift APIs directly, so CLI output has the line endings returned by `CLI.run` itself.

Normalize a newly generated reminder id to `{id}` in the result and any stored records. Fixed ids stay literal. The help output replaces its author and support credit line with `{credits}`.

## Regenerate

From the repository root, set `scratch_dir` to a build directory outside the repository and run:

```sh
WRITE_VECTORS=1 swift test --scratch-path "$scratch_dir" --filter VectorTests
swift test --scratch-path "$scratch_dir" --filter AgentRemindersCoreTests
```

The first command writes the files from [VectorTests.swift](../Tests/AgentRemindersCoreTests/VectorTests.swift). The second compares every file byte for byte. Review fixture changes with the corresponding change to the Swift behavior. Search text lives in the app target and is outside this suite.
