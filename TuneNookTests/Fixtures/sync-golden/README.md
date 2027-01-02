# What two Macs wrote before sync used the core

Recorded at commit d2c657b, whose `SyncController` still worked on SwiftData as 0.17.3 does, on macOS 27.3 with
Xcode 27. Two of them shared one folder, with a clock of their own and the time zone of New York.

- `histories.json`: for each history its steps, in order. A step has the `mac` (`A` or `B`), the time in
  milliseconds and what was done. One that ran a pass also has the other files that were in the folder (`given`), this
  Mac's own `file` after it, and what the user then saw: the status, the notes, the other Macs, the questions of the
  first sync and the `state` of the data.
- `files`: every file the Macs wrote or were given, byte for byte, by the numbers used above. The one difference: the
  name of the computer they were recorded on is `Mac A` or `Mac B`. Some are cut off or empty on purpose.
- `recorder.swift.txt`: the test that recorded them. It needs the types of that commit, so it is not built.

`SyncGoldenTests` runs each history again with either Mac on the core, and the recorded files as the other Mac's.

To record again: check out that commit, copy `recorder.swift.txt` to `TuneNookTests/TemporarySyncRecorder.swift`, run
`scripts/build-core.sh debug && xcodegen generate`, then only `TuneNookTests/TemporarySyncRecorder` with
`xcodebuild test`. It prints the folder it wrote.
