import Foundation
import Testing
@testable import TuneNook

@MainActor
struct AcknowledgementsTests {
    @Test func theAppContainsTheLicensesOfWhatItIsBuiltWith() throws {
        let url = try #require(Acknowledgements.url)
        let text = try String(contentsOf: url, encoding: .utf8)
        for part in [
            "SQLite", "uniffi_core", "Mozilla Public License Version 2.0", "Unicode, Inc.", "Sparkle 2",
            "MCP Swift SDK", "Kaset", "Copyright (c) 2025 sozercan", "gimli",
        ] {
            #expect(text.contains(part), "\(part)")
        }
    }
}
