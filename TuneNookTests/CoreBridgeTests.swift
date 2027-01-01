import CoreBindings
import Foundation
import Testing
@testable import TuneNook

struct CoreBridgeTests {
    @Test func coreReportsItsVersion() {
        #expect(CoreInfo.version.wholeMatch(of: /\d+\.\d+\.\d+/) != nil)
    }

    @Test func echoSurvivesNonASCII() {
        #expect(bridgeProbeEcho(value: "nốt ♪") == "nốt ♪")
    }

    @Test func bridgeCallCost() {
        let calls = 100_000
        let clock = ContinuousClock()
        let noop = clock.measure {
            for _ in 0..<calls { bridgeProbeNoop() }
        }
        let echo = clock.measure {
            for _ in 0..<calls { _ = bridgeProbeEcho(value: "hello") }
        }
        let noopCost = Int(noop / .nanoseconds(1)) / calls
        let echoCost = Int(echo / .nanoseconds(1)) / calls
        print("bridge noop: \(noopCost) ns/call, echo: \(echoCost) ns/call")
        #expect(noopCost < 50_000)
    }
}
