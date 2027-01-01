# The old store's fixtures

What TuneNook 0.17.3, the last version before the Rust core, leaves on disk: the SwiftData store
(`default.store`), the app's defaults (`defaults.plist`) and the file of the last sync pass
(`sync-baseline.json`). `LegacyImportTests` imports them. All of it is made up.

Nothing here can be made again once the SwiftData models are gone, so never edit or regenerate a file.

## How they were made

`legacy`, `legacy-changed` and `legacy-duplicates` come from a temporary test on commit `cbd20b7`, whose
models and sync code are those of 0.17.3. It ran two Macs, "Fixture Mac A" and "B", with stores on disk, a
shared folder and the shipping `SyncController`, and saved the files of A. Three things differ from
a real Mac: `SyncController` took the name from the test instead of the computer's, `sync.folderBookmark` was
left out of the defaults as it holds paths, and each store was then put into one file with
`PRAGMA wal_checkpoint(TRUNCATE)`. macOS 27.3, Xcode 27.3.

`legacy-v0.8`, `legacy-v0.9` and `legacy-newer` come from a small program built with the model files of the
tags `v0.8.0` and `v0.9.0`, and with those of 0.17.3 and one more attribute, `Topic.emoji`. They were not
written by the released apps.

## What is in them

| Folder | Topics | Tasks | Sessions | Goals | |
|---|---|---|---|---|---|
| `legacy` | 5 | 10 | 26 | 3 | Nothing changed since the last pass |
| `legacy-changed` | 4 | 9 | 28 | 3 | The same Mac two hours later, with changes no pass has seen |
| `legacy-duplicates` | 4 | 8 | 8 | 0 | Rows that share a `syncID`, and never synced |
| `legacy-v0.8` | 3 | 6 | 6 | | The store of 0.3 to 0.8: no `syncID`, deadlines on topics |
| `legacy-v0.9` | 3 | 6 | 6 | | The store of 0.9: `syncID`, deadlines still on topics |
| `legacy-newer` | 3 | 6 | 6 | | A store this version must refuse |

`legacy` has, among others:

- a topic merged away, still pending in `sync.mergedTopics` and a tombstone in the baseline;
- a topic and a task deleted after they were synced, with sessions of theirs left;
- two tasks B added before it heard of that. In the baseline one still names the merged topic, and the
  other the deleted one, so it is hidden and not in the store;
- sessions of every kind, abandoned ones, one with `activeSeconds` 0 and one with a long fraction;
- a day that starts at 4, a chosen icon and station, and settings never touched;
- dates with fractions of a millisecond, and names in Vietnamese and Japanese and with an emoji.

`legacy-changed` adds a renamed topic, a topic merged into another, one deleted with its task, a task done,
one reopened, one without its deadline and one deleted, new records of each kind, a topic that was made and
merged between two passes, and changed settings, goals and icons. `expected-first-pass.json` is the file
0.17.3 itself wrote in its next pass, at the time in its `exportedAt`.
