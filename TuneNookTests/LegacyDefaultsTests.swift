import Foundation
import Testing
@testable import TuneNook

struct LegacyDefaultsTests {
    private let byKey = Dictionary(uniqueKeysWithValues: LegacySettingKey.all.map { ($0.key, $0) })

    @Test func missingSettingReadsDefault() {
        let d = TestDefaults.make()
        #expect(byKey["timer.focusMinutes"]!.read(from: d) == .int(25))
        #expect(byKey["music.breakStationID"]!.read(from: d) == .null)
        #expect(LegacySettingKey.all.count == 14)
    }

    @Test func eachTypeIsReadAsItWasStored() {
        let d = TestDefaults.make()
        d.set(40, forKey: "timer.focusMinutes")
        d.set(true, forKey: "timer.autoStartFocus")
        d.set("st", forKey: "music.breakStationID")
        #expect(byKey["timer.focusMinutes"]!.read(from: d) == .int(40))
        #expect(byKey["timer.autoStartFocus"]!.read(from: d) == .bool(true))
        #expect(byKey["music.breakStationID"]!.read(from: d) == .string("st"))
    }

    /// A date cut down twice would differ from the baseline, and its record count as changed.
    @Test func syncMillisIsIdempotent() {
        for _ in 0..<1_000 {
            let date = Date(timeIntervalSinceReferenceDate: .random(in: 0...1e9)).syncMillis
            #expect(date.syncMillis == date)
        }
    }
}
