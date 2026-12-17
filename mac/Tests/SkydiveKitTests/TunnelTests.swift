import XCTest
@testable import SkydiveMac

final class TunnelTests: XCTestCase {
    func testTunnelKeepsAliveAndStaysOnLoopback() {
        let args = LLMTunnel.sshArguments(forward: "127.0.0.1:30590:127.0.0.1:8000", host: "llm-host")
        XCTAssertTrue(args.contains("ServerAliveInterval=30"))
        XCTAssertTrue(args.contains("ServerAliveCountMax=3"))
        XCTAssertTrue(args.contains("ExitOnForwardFailure=yes"))
        XCTAssertTrue(args.contains("BatchMode=yes"))
        // The host comes last, after "--", so it can never be read as an option.
        XCTAssertEqual(Array(args.suffix(2)), ["--", "llm-host"])
        let l = args.firstIndex(of: "-L")!
        XCTAssertEqual(args[l + 1], "127.0.0.1:30590:127.0.0.1:8000")
    }
}
