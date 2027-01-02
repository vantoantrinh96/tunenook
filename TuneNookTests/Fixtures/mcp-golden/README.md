# What the MCP tools answered before the core

Every tool of TuneNook's MCP server, called on commit `06b64df`, the last one whose tools read and wrote the
SwiftData store and the old defaults. `MCPGoldenTests` makes the same calls on the same data in the core and
expects the same answers. All of the data is made up.

The JSON is what agents rely on. So never edit a file here, and none can be made again once the old tools are
gone. If a test disagrees with one, the tools are wrong, or the change is one for the release notes.

## How they were made

A temporary test filled a store (`default.store`) and defaults (`defaults.plist`) with the app's own models,
`GoalStore` and keys, and put the store into one file with `PRAGMA wal_checkpoint(TRUNCATE)`. Then, for each
file, it opened a fresh copy of both, called `TuneNookTools.call` once per step and wrote down what came back.
The clock was fixed, the time zone of the tools and of the process was America/New_York, the stations were two
made-up ones, and `isBusy` named the task in `running`. macOS 27.3, Xcode 27.3.

The test imports the same store and defaults with `ImportGate`, as the app does at its first launch.

## What a file holds

- `now`: the time of the calls. A step with its own `now` moves the clock for itself and those after it.
- `has_data`: whether the calls had the store and the defaults, or neither.
- `defaults`: put over those of `defaults.plist`.
- `running`: the task a focus session is running on.
- `steps`: the calls in order, each on what the ones before left. `arguments` is the JSON object sent, or
  `text` what was sent instead of one. Then comes either the `result` or the `error` message.

The keys are sorted, as the order the tools wrote them in was never the same twice.

An ID stands as `<topic:Work>` or `<task:Write report>`, after the name its row had at first, and `<unknown>`
is one of the right form that no row has. The old IDs were the base64url of a SwiftData `PersistentIdentifier`;
the new ones are UUIDs. That is the one difference a file can't show.

## The data

5 topics, one of them without tasks and one with a color that is no longer offered; 17 tasks, open and done,
with and without a deadline, overdue, due in December, locked and not, one done without a time; 694 sessions of
every kind over eleven months, some abandoned, without a task, of a task that was deleted, or from before the
app recorded the active time, and some around both changes of daylight saving; four goals; days that start at 4;
and every setting the tools show at another value than its default.

No two topics, tasks or sessions have the same time where the tools sort by it, as the old tools left the order
of those open. No task is without a topic: the import moves such tasks to a topic of their own.
