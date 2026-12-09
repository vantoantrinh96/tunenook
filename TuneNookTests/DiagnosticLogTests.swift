import Foundation
import Testing
@testable import TuneNook

struct DiagnosticLogTests {
    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("diagnostic-log-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func writesLinesWithCategory() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = DiagnosticLog(directory: directory)
        log.write(.youtube, "pause (was playing)")
        log.write(.system, "Mac woke")
        log.flush()
        let text = try String(contentsOf: log.fileURL, encoding: .utf8)
        let lines = text.split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines[0].hasSuffix("[youtube] pause (was playing)"))
        #expect(lines[1].hasSuffix("[system] Mac woke"))
    }

    @Test func appendsAcrossInstances() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = DiagnosticLog(directory: directory)
        first.write(.music, "one")
        first.flush()
        let second = DiagnosticLog(directory: directory)
        second.write(.music, "two")
        second.flush()
        let text = try String(contentsOf: second.fileURL, encoding: .utf8)
        #expect(text.contains("one") && text.contains("two"))
    }

    @Test func rollsOverPastMaxSize() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = DiagnosticLog(directory: directory, maxFileSize: 200)
        for index in 0..<10 { log.write(.music, "line \(index) " + String(repeating: "x", count: 40)) }
        log.flush()
        let current = try String(contentsOf: log.fileURL, encoding: .utf8)
        let previous = try String(contentsOf: directory.appendingPathComponent(DiagnosticLog.previousFileName), encoding: .utf8)
        #expect(current.utf8.count <= 200)
        #expect(current.contains("line 9"))
        #expect(!previous.isEmpty)
        // Only two files are kept.
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(Set(files) == [DiagnosticLog.fileName, DiagnosticLog.previousFileName])
    }

    @Test func writesNoFileWhenDisabled() {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = DiagnosticLog(directory: directory, writesFile: false)
        log.write(.music, "hidden")
        log.flush()
        #expect(!FileManager.default.fileExists(atPath: log.fileURL.path))
    }

    @Test func describesPlayerState() {
        var state = PlayerState()
        state.isPlaying = true
        state.currentTime = 61.6
        state.duration = 200
        state.videoID = "abc"
        state.title = "Song"
        #expect(state.logDescription == "playing t=62/200 video=abc title=\"Song\"")
        #expect(PlayerState().logDescription == "paused t=0/0 video=-")
    }

    @Test func parsesPageLogEvent() throws {
        let body: [String: Any] = [
            "type": "log", "event": "visibilitychange",
            "visibility": "hidden", "focused": NSNumber(value: false), "currentTime": 42,
        ]
        let event = try #require(PageLogEvent(message: body))
        #expect(event.event == "visibilitychange")
        #expect(event.logDescription == "page: visibilitychange currentTime=42 focused=false visibility=hidden")
        #expect(PageLogEvent(message: ["type": "state", "isPlaying": true]) == nil)
        #expect(PageLogEvent(message: ["type": "log"]) == nil)
    }

    @Test func cookieSummaryNeverHasValues() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let cookies = try [
            #require(HTTPCookie(properties: [
                .name: "SAPISID", .value: "secret-sapisid", .domain: ".youtube.com", .path: "/",
                .expires: now.addingTimeInterval(10 * 86_400),
            ])),
            #require(HTTPCookie(properties: [.name: "SID", .value: "secret-sid", .domain: ".google.com", .path: "/"])),
            #require(HTTPCookie(properties: [.name: "other", .value: "x", .domain: "example.com", .path: "/"])),
        ]
        let summary = YouTubeAccount.cookieSummary(cookies, now: now)
        #expect(!summary.contains("secret"))
        #expect(summary.contains("3 cookies, 2 Google/YouTube"))
        #expect(summary.contains("SAPISID@.youtube.com (expires in 10d)"))
        #expect(summary.contains("SID@.google.com (session-only)"))
        #expect(YouTubeAccount.cookieSummary([]).hasSuffix("sign-in cookies: none"))
    }
}
