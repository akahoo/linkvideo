import Foundation
import XCTest
@testable import LinkVideoCore

final class ResolutionTicketGateTests: XCTestCase {
    func testInitialStateIsInactive() {
        var gate = ResolutionTicketGate()
        let unrelated = UUID()
        XCTAssertNil(gate.active)
        XCTAssertFalse(gate.isCurrent(unrelated))
        XCTAssertFalse(gate.finish(unrelated))
        XCTAssertNil(gate.active)
    }

    func testBeginCreatesCurrentTicket() {
        var gate = ResolutionTicketGate()
        let token = gate.begin()
        XCTAssertEqual(gate.active, token)
        XCTAssertTrue(gate.isCurrent(token))
        XCTAssertFalse(gate.isCurrent(UUID()))
    }

    func testBeginReplacesTicketWithUniqueIdentity() {
        var gate = ResolutionTicketGate()
        var tokens = Set<UUID>()
        for _ in 0..<128 {
            let previous = gate.active
            let token = gate.begin()
            XCTAssertTrue(tokens.insert(token).inserted)
            XCTAssertEqual(gate.active, token)
            XCTAssertTrue(gate.isCurrent(token))
            if let previous { XCTAssertFalse(gate.isCurrent(previous)) }
        }
        XCTAssertEqual(tokens.count, 128)
    }

    func testStaleFinishCannotClearRestartedResolution() {
        var gate = ResolutionTicketGate()
        let old = gate.begin()
        let current = gate.begin()
        XCTAssertFalse(gate.finish(old))
        XCTAssertEqual(gate.active, current)
        XCTAssertTrue(gate.isCurrent(current))
    }

    func testCurrentFinishClearsActiveTicket() {
        var gate = ResolutionTicketGate()
        let token = gate.begin()
        XCTAssertTrue(gate.finish(token))
        XCTAssertNil(gate.active)
        XCTAssertFalse(gate.isCurrent(token))
    }

    func testDuplicateFinishIsIgnored() {
        var gate = ResolutionTicketGate()
        let token = gate.begin()
        XCTAssertTrue(gate.finish(token))
        XCTAssertFalse(gate.finish(token))
        XCTAssertNil(gate.active)
    }

    func testUnknownFinishPreservesCurrentTicket() {
        var gate = ResolutionTicketGate()
        let current = gate.begin()
        XCTAssertFalse(gate.finish(UUID()))
        XCTAssertEqual(gate.active, current)
        XCTAssertTrue(gate.finish(current))
    }

    func testCancelRestartAndLateCallbacksSequence() {
        var gate = ResolutionTicketGate()
        let cancelled = gate.begin()
        XCTAssertTrue(gate.finish(cancelled))
        let replacement = gate.begin()
        // A late timeout or completion from the cancelled request must do nothing.
        XCTAssertFalse(gate.isCurrent(cancelled))
        XCTAssertFalse(gate.finish(cancelled))
        XCTAssertTrue(gate.isCurrent(replacement))
        let superseding = gate.begin()
        XCTAssertFalse(gate.finish(replacement))
        XCTAssertFalse(gate.finish(cancelled))
        XCTAssertEqual(gate.active, superseding)
        XCTAssertTrue(gate.finish(superseding))
        XCTAssertFalse(gate.finish(superseding))
        XCTAssertNil(gate.active)
    }

    func testOnlyOneCompletionWinsAcrossRepeatedRestarts() {
        var gate = ResolutionTicketGate()
        let tickets = (0..<64).map { _ in gate.begin() }
        guard let current = tickets.last else { return XCTFail("Missing ticket") }
        for stale in tickets.dropLast().reversed() {
            XCTAssertFalse(gate.finish(stale))
            XCTAssertEqual(gate.active, current)
        }
        XCTAssertTrue(gate.finish(current))
        for ticket in tickets { XCTAssertFalse(gate.finish(ticket)) }
        XCTAssertNil(gate.active)
    }
}
