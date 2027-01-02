# Agent Reminders test vectors

The Swift core generates these cases. The Windows core can replay the same inputs and compare its results with the recorded expectations.

| File | Input and result |
| --- | --- |
| `when.json` | Duration and date text, parsed values and refusals. Local dates and clock times cross both DST changes in Berlin and New York. |
| `repeat.json` | Interval and cron text, stored rules, titles, the next five slots from the base, and next and latest slots relative to `now`. |
| `reminders.json` | Stored reminder objects before and after operations, with refusal messages, late handling decisions, run caps, rolls, agent marks and list changes. |
| `runs.json` | Automatic-run decisions, repeat counts, cut-off runs, pruning, decoding, migration and opening the two store files. |
| `file.json` | Exact input bytes, decoded data, contents after a no-op and after appending the supplied reminder, any repair backup and failure text. Both repair modes are exercised. |
| `labels.json` | Date labels and quick options in en_US and en_GB, option order, relative time and duration labels. |
| `cli.json` | One `CLI.run` call per scene with arguments, environment, stdin, fake files, store bytes, settings and clock. Results include stdout, stderr, status and store bytes after the call. |
| `prompts.json` | Launch prompts and fallback text when a folder or session is gone. |
| `copy.json` | Copy for Agent prompts, with localized times, safe quoting and rejected ids. |
| `ntfy.json` | Phone messages, publish payloads and fallback URL splitting. No requests are sent. |

Each file has the form `{"cases":[{"name":"…","input":{},"expected":…}]}`. A case with `"machine":true` contains platform-specific text, a command, or a path convention. Windows supplies its corresponding wording for those parts. For `launched`, the optional parameter `beforeLaunch` is the reminder as it was when its launch began. Dates are ISO 8601 in UTC and local calendars use the supplied IANA zone. A JSON null represents an absent result, field value or file where applicable.

Expand `{home}` to a synthetic home when replaying a case and normalize it again in the result. For CLI scenes, create the `work` folder from `PWD` and the listed files and folders relative to that home. CLI output, errors and store files are strings, including when they contain JSON. Compare them byte for byte after placeholder substitution, preserving the store's escaped slashes and line endings. Invalid UTF-8 is written as an object with a `base64` string. The fixtures call the Swift APIs directly, so CLI output has the line endings returned by `CLI.run` itself.

Normalize a newly generated reminder id to `{id}` in the result and any stored records. Fixed ids stay literal. The help output replaces its author and support credit line with `{credits}`.

## Run record

In `reminders.json`, an input's optional `runs` object is the stored record. Its `handleDue` result still lists the reminder IDs picked to run and those skipped at the cap. The `followSeries` result is the updated list of reminders.

| Operation in `runs.json` | Input and result |
| --- | --- |
| `blocks` | A record, a reminder and an optional run ID to leave out. Returns whether this fire waits for a click. |
| `spentSlots` | A record, a reminder, an exclusive end time and a zone. Returns whether its current slot was spent and the spent slots strictly before the end. |
| `cutOff` | A record and the run IDs this app still owns. Returns the record with the other unfinished runs marked as interrupted. |
| `prune` | A record, the current reminders and the clock. Returns the trimmed record. |
| `decode` | Raw record text. Returns the decoded record, or `{"error":true}` when the text cannot be read. |
| `movedOver` | Raw reminders file text. Returns the entries made from the old run fields, with their generated IDs omitted. |
| `open` | Raw reminders and record text or null, the repair flag and a reminder to add. Returns both files, the names of any moved files, and the failure text, first after a no-op and then after adding the reminder. When the record is rewritten, compare its JSON with generated run IDs normalized in list order to `00000000-0000-0000-0000-000000000001` and so on. An untouched record is literal text. |

## Regenerate

From the repository root, set `scratch_dir` to a build directory outside the repository and run:

```sh
WRITE_VECTORS=1 swift test --scratch-path "$scratch_dir" --filter VectorTests
swift test --scratch-path "$scratch_dir" --filter AgentRemindersCoreTests
```

The first command writes the files from [VectorTests.swift](../Tests/AgentRemindersCoreTests/VectorTests.swift). The second compares every file byte for byte. Review fixture changes with the corresponding change to the Swift behavior. Search text lives in the app target and is outside this suite.
