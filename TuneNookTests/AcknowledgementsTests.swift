import Foundation
import Testing
@testable import TuneNook

@MainActor
struct AcknowledgementsTests {
    @Test func theAppContainsTheLicensesOfTheCore() throws {
        let url = try #require(Acknowledgements.url)
        let text = try String(contentsOf: url, encoding: .utf8)
        for part in ["SQLite", "uniffi_core", "Mozilla Public License Version 2.0", "Unicode, Inc."] {
            #expect(text.contains(part), "\(part)")
        }
    }
}
