import XCTest
import YattFFIBindings
@testable import YattApp

@MainActor
final class BlockerTests: XCTestCase {
    private struct Idle: BlockEnforcer {
        func enforce(apps: [String], siteBlocked: (String) -> Bool) -> Bool { false }
    }

    private func state(_ phase: Phase, running: Bool, mode: Mode = .pomodoro) -> TimerState {
        var state = SharedBoardFixture.store.core.loadedTimerState()
        state.phase = phase
        state.isRunning = running
        state.mode = mode
        return state
    }

    func test_blocks_only_while_work_runs_and_giving_up_costs_the_run() {
        let core = SharedBoardFixture.store.core
        let blocker = Blocker(core: core, enforcer: Idle())
        var gaveUp = 0
        blocker.onGiveUp = { gaveUp += 1 }
        defer { try? core.setBlockRules(rules: BlockRules(enabled: false, sites: [], apps: [])) }
        try? core.setBlockRules(rules: BlockRules(enabled: false, sites: [], apps: []))

        blocker.follow(state(.work, running: true))
        XCTAssertFalse(blocker.active, "switched off")
        blocker.follow(state(.idle, running: false))
        blocker.change { $0.sites = ["vk.com"] }
        XCTAssertTrue(core.siteBlocked(address: "https://m.vk.com/feed"))
        // Set directly: switching on through `change` would ask for access.
        try? core.setBlockRules(rules: BlockRules(enabled: true, sites: ["vk.com"], apps: []))
        let on = Blocker(core: core, enforcer: Idle())
        on.onGiveUp = { gaveUp += 1 }
        for idle in [state(.work, running: false), state(.shortBreak, running: true),
                     state(.work, running: true, mode: .stopwatch)] {
            on.follow(idle)
            XCTAssertFalse(on.active)
        }
        on.follow(state(.work, running: true))
        XCTAssertTrue(on.active)
        XCTAssertEqual(gaveUp, 0)
        on.change { $0.enabled = false }
        XCTAssertFalse(on.active)
        XCTAssertEqual(gaveUp, 1)
    }
}
