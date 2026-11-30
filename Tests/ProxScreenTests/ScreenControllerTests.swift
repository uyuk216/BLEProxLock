import XCTest
@testable import ProxScreen

final class ScreenControllerTests: XCTestCase {
    private enum Action: Equatable {
        case wake, wait(TimeInterval), dismiss, character(Character), enter
    }

    private final class Events: KeyEventPosting {
        var actions: [Action] = []
        var failAt: Action?
        var failureText = "dependency failure"

        private func record(_ action: Action) throws {
            actions.append(action)
            if action == failAt {
                throw NSError(domain: failureText, code: 1,
                              userInfo: [NSLocalizedDescriptionKey: failureText])
            }
        }
        func wakeDisplay() throws { try record(.wake) }
        func wait(seconds: TimeInterval) { actions.append(.wait(seconds)) }
        func dismissBlankState() throws { try record(.dismiss) }
        func type(character: Character) throws { try record(.character(character)) }
        func pressReturn() throws { try record(.enter) }
    }

    private func controller(_ events: Events, locked: Bool = true, trusted: Bool = true,
                            run: @escaping () throws -> Int32 = { 0 }) -> ScreenController {
        ScreenController(isLocked: { locked }, isAccessibilityTrusted: { trusted },
                         runLock: run, events: events)
    }

    func testUnlockSequenceIncludesUnicodeAndReturn() throws {
        let events = Events()
        let password = "Aé🔒か\u{3099}"
        XCTAssertEqual(try controller(events).unlock(password: password), .submitted)
        var expected: [Action] = [.wake, .wait(1), .dismiss, .wait(0.5)]
        for character in password {
            expected += [.character(character), .wait(0.01)]
        }
        expected.append(.enter)
        XCTAssertEqual(events.actions, expected)
    }

    func testUnlockedDoesNothing() throws {
        let events = Events()
        XCTAssertEqual(try controller(events, locked: false).unlock(password: "test-only"), .notAttempted)
        XCTAssertTrue(events.actions.isEmpty)
    }

    func testUntrustedDoesNothingEvenWhenUnlocked() {
        for locked in [true, false] {
            let events = Events()
            XCTAssertThrowsError(try controller(events, locked: locked, trusted: false)
                .unlock(password: "test-only")) {
                XCTAssertEqual($0 as? ScreenError, .accessibilityDenied)
            }
            XCTAssertTrue(events.actions.isEmpty)
        }
    }

    func testLockInvokesOnlyInjectedRunner() throws {
        let events = Events()
        var calls = 0
        try controller(events, run: { calls += 1; return 0 }).lock()
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(events.actions.isEmpty)
    }

    func testLockNonzeroExitFails() {
        XCTAssertThrowsError(try controller(Events(), run: { 7 }).lock()) {
            XCTAssertEqual($0 as? ScreenError,
                           .lockFailed("Display sleep command exited with status 7"))
        }
    }

    func testLockLaunchFailureRedactsUnderlyingError() {
        let secret = "synthetic-secret-never-real"
        XCTAssertThrowsError(try controller(Events(), run: {
            throw NSError(domain: secret, code: 1)
        }).lock()) {
            XCTAssertEqual($0 as? ScreenError,
                           .lockFailed("Unable to launch display sleep command"))
            XCTAssertFalse(String(reflecting: $0).contains(secret))
            XCTAssertFalse($0.localizedDescription.contains(secret))
        }
    }

    func testUnlockFailuresStopSequenceAndRedactPassword() {
        let password = "synthetic-password-only"
        for failure in [Action.wake, .dismiss, .character("s"), .enter] {
            let events = Events()
            events.failAt = failure
            events.failureText = password
            XCTAssertThrowsError(try controller(events).unlock(password: password)) {
                XCTAssertEqual($0 as? ScreenError,
                               .unlockFailed("Unable to deliver unlock input"))
                XCTAssertFalse(String(describing: $0).contains(password))
                XCTAssertFalse(String(reflecting: $0).contains(password))
                XCTAssertFalse($0.localizedDescription.contains(password))
            }
            XCTAssertEqual(events.actions.last, failure)
        }
    }

    func testEmptyPasswordStillDismissesAndSubmits() throws {
        let events = Events()
        XCTAssertEqual(try controller(events).unlock(password: ""), .submitted)
        XCTAssertEqual(events.actions, [.wake, .wait(1), .dismiss, .wait(0.5), .enter])
    }

    func testStateReadIsLiveAndHasNoEventSideEffects() {
        let events = Events()
        var locked = false
        let screen = ScreenController(isLocked: { locked }, isAccessibilityTrusted: { true },
                                      runLock: { 0 }, events: events)
        XCTAssertFalse(screen.isLocked)
        locked = true
        XCTAssertTrue(screen.isLocked)
        XCTAssertTrue(events.actions.isEmpty)
    }

    /// Locked state flips to unlocked after `lockedChecks` reads.
    private func flippingController(_ events: Events, lockedChecks: Int,
                                    frontmost: @escaping () -> String? = { nil }) -> ScreenController {
        var remaining = lockedChecks
        return ScreenController(isLocked: { remaining -= 1; return remaining >= 0 },
                                isAccessibilityTrusted: { true }, runLock: { 0 },
                                events: events, frontmostBundleID: frontmost)
    }

    func testUnlockedBeforeFirstCharacter_typesNothing() throws {
        let events = Events()
        let outcome = try flippingController(events, lockedChecks: 1).unlock(password: "test-only")
        XCTAssertEqual(outcome, .notAttempted)
        XCTAssertFalse(events.actions.contains { if case .character = $0 { return true }; return false })
        XCTAssertFalse(events.actions.contains(.enter))
    }

    func testUnlockedBeforeReturn_doesNotPressReturn() throws {
        let events = Events()
        let outcome = try flippingController(events, lockedChecks: 2).unlock(password: "ab")
        XCTAssertEqual(outcome, .abandoned)
        XCTAssertFalse(events.actions.contains(.enter))
    }

    func testUnlockedBeforeReturn_withEmptyPassword_isNotAttempted() throws {
        let events = Events()
        let outcome = try flippingController(events, lockedChecks: 2).unlock(password: "")
        XCTAssertEqual(outcome, .notAttempted)
        XCTAssertFalse(events.actions.contains(.enter))
    }

    func testOtherFrontmostApp_typesNothing() throws {
        let events = Events()
        let screen = ScreenController(isLocked: { true }, isAccessibilityTrusted: { true }, runLock: { 0 },
                                      events: events, frontmostBundleID: { "com.example.editor" })
        XCTAssertEqual(try screen.unlock(password: "test-only"), .notAttempted)
        XCTAssertTrue(events.actions.isEmpty)
    }

    func testFrontmostChangesAwayFromLoginWindow_beforeFirstCharacter() throws {
        let events = Events()
        var calls = 0
        let screen = ScreenController(isLocked: { true }, isAccessibilityTrusted: { true }, runLock: { 0 },
                                      events: events, frontmostBundleID: {
                                          calls += 1
                                          return calls == 1 ? ScreenController.loginWindowBundleID : "com.example.editor"
                                      })
        XCTAssertEqual(try screen.unlock(password: "test-only"), .notAttempted)
        XCTAssertFalse(events.actions.contains { if case .character = $0 { return true }; return false })
    }

    func testLoginWindowFrontmost_unlocks() throws {
        let events = Events()
        let screen = ScreenController(isLocked: { true }, isAccessibilityTrusted: { true }, runLock: { 0 },
                                      events: events, frontmostBundleID: { ScreenController.loginWindowBundleID })
        XCTAssertEqual(try screen.unlock(password: "ab"), .submitted)
        XCTAssertEqual(events.actions.last, .enter)
    }

    func testLockMethodUsesPrimaryWhenAvailable() throws {
        var fallbackCalled = false
        let status = try LockMethod.run(primary: { 0 }, fallback: { fallbackCalled = true; return 9 })
        XCTAssertEqual(status, 0)
        XCTAssertFalse(fallbackCalled)
    }

    func testLockMethodFallsBackWhenPrimaryUnavailable() throws {
        let status = try LockMethod.run(primary: { nil }, fallback: { 7 })
        XCTAssertEqual(status, 7)
    }

    func test_litDisplay_usesShortWaits() throws {
        let events = Events()
        let controller = ScreenController(isLocked: { true }, isAccessibilityTrusted: { true },
                                          runLock: { 0 }, events: events, displayAsleep: { false })
        _ = try controller.unlock(password: "")
        XCTAssertEqual(Array(events.actions.prefix(4)), [.wake, .wait(0.3), .dismiss, .wait(0.2)])
    }

    // MARK: - Fast user switching (2026-11-30)

    func testOffConsole_countsAsUnlocked_andTypesNothing() throws {
        let events = Events()
        let c = ScreenController(isLocked: { true }, isOnConsole: { false }, isAccessibilityTrusted: { true },
                                 runLock: { 0 }, events: events)
        XCTAssertFalse(c.isLocked)
        XCTAssertEqual(try c.unlock(password: "test-only"), .notAttempted)
        XCTAssertTrue(events.actions.isEmpty)
    }

    func testConsoleLostBeforeTyping_typesNothing() throws {
        let events = Events()
        let c = ScreenController(isLocked: { true },
                                 isOnConsole: { !events.actions.contains(.dismiss) },
                                 isAccessibilityTrusted: { true }, runLock: { 0 }, events: events)
        XCTAssertEqual(try c.unlock(password: "test-only"), .notAttempted)
        XCTAssertFalse(events.actions.contains { if case .character = $0 { return true }; return false })
        XCTAssertFalse(events.actions.contains(.enter))
    }

    func testConsoleLostWhileTyping_neverPressesReturn() throws {
        let events = Events()
        let c = ScreenController(isLocked: { true },
                                 isOnConsole: { !events.actions.contains(.character("t")) },
                                 isAccessibilityTrusted: { true }, runLock: { 0 }, events: events)
        XCTAssertEqual(try c.unlock(password: "test-only"), .abandoned)
        XCTAssertFalse(events.actions.contains(.enter))
    }
}
