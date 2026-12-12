// PSST (WALKIE-FIX 27.01.0): a walkie-talkie connect ends — connected or with a clear error — within 15 seconds, even
// when the server is unreachable or an operation underneath never returns (27.01.0 (17) stayed „Pripája sa…“ for ever).
import Foundation
@testable import PsstPTT
import Testing

@MainActor
@Suite(.serialized) struct PTTConnectTests {
    /// What the app's walkie-talkie does on „Pripojiť“: begin the attempt, run the steps (joining the room, the token
    /// request, the media), report their failure; the deadline ends it otherwise.
    @MainActor
    final class Driver {
        let attempt: PsstPTTConnectAttempt
        var state = "connecting"
        var failure: PsstPTTConnectFailure?
        var finishCount = 0

        init(limit: Duration) {
            attempt = PsstPTTConnectAttempt(limit: limit)
            attempt.onFinish = { [unowned self] outcome in
                finishCount += 1
                switch outcome {
                case .connected:
                    state = "connected"
                case .failed(let failure):
                    state = "failed"
                    self.failure = failure
                }
            }
        }

        func connect(_ step: @escaping @MainActor () async -> Bool) {
            attempt.begin()
            Task { @MainActor in
                let ok = await step()
                guard attempt.isRunning else { return } // too late: the attempt already ended
                if ok {
                    attempt.succeeded()
                } else {
                    attempt.failed(.roomUnavailable)
                }
            }
        }
    }

    /// The step talks to a server nobody answers (a blackholed address: the TCP connect hangs, URLSession would wait
    /// 60 s) — or that the network refuses at once. Either way the user sees an error within 15 seconds.
    @Test func unreachableServerEndsWithAnErrorWithin15Seconds() async throws {
        let driver = Driver(limit: PsstPTTConnectAttempt.defaultLimit)
        let clock = ContinuousClock()
        let start = clock.now
        driver.connect {
            var request = URLRequest(url: URL(string: "http://10.255.255.1:8448/livekit/jwt/sfu/get")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 60
            let result = try? await URLSession.shared.data(for: request)
            return result != nil
        }
        let outcome = await driver.attempt.result()
        let elapsed = clock.now - start
        #expect(elapsed <= .seconds(15) + .milliseconds(750), "took \(elapsed)")
        guard case .failed(let failure) = outcome else {
            Issue.record("an unreachable server must not connect: \(outcome)")
            return
        }
        #expect([.timedOut, .roomUnavailable].contains(failure))
        #expect(driver.state == "failed")
        #expect(driver.finishCount == 1)
        #expect(!failure.message.isEmpty)
    }

    /// The step never returns at all (the 27.01.0 (17) native core waiting for a token it never asked for).
    @Test func hangingStepTimesOutAtTheLimit() async throws {
        let driver = Driver(limit: PsstPTTConnectAttempt.defaultLimit)
        let clock = ContinuousClock()
        let start = clock.now
        driver.connect {
            try? await Task.sleep(for: .seconds(3600))
            return true
        }
        let outcome = await driver.attempt.result()
        let elapsed = clock.now - start
        #expect(outcome == .failed(.timedOut))
        #expect(elapsed >= .seconds(15) - .milliseconds(50), "took \(elapsed)")
        #expect(elapsed <= .seconds(15) + .milliseconds(750), "took \(elapsed)")
        #expect(driver.state == "failed")
        #expect(driver.failure == .timedOut)
    }

    /// The main thread is blocked right after the connect begins (the app makes its web view there): the deadline
    /// still counts from the tap (iOS simulator, CI run 3: a deadline counted from the task's start came 3 s late).
    @Test func deadlineCountsFromTheTapEvenWhenTheMainThreadIsBusy() async throws {
        let driver = Driver(limit: .seconds(1))
        let clock = ContinuousClock()
        let start = clock.now
        driver.connect {
            try? await Task.sleep(for: .seconds(60))
            return true
        }
        usleep(1_500_000) // synchronous work on the main actor before anything else runs
        let outcome = await driver.attempt.result()
        let elapsed = clock.now - start
        #expect(outcome == .failed(.timedOut))
        #expect(elapsed < .milliseconds(2000), "took \(elapsed)")
    }

    @Test func successBeforeTheDeadlineIsNotOverriddenLater() async throws {
        let driver = Driver(limit: .milliseconds(300))
        driver.connect { true }
        #expect(await driver.attempt.result() == .connected)
        try await Task.sleep(for: .milliseconds(500))
        #expect(driver.state == "connected")
        #expect(driver.finishCount == 1)
    }

    @Test func aLateFailureAfterTheDeadlineIsIgnored() async throws {
        let driver = Driver(limit: .milliseconds(200))
        driver.connect {
            try? await Task.sleep(for: .milliseconds(500))
            return false
        }
        #expect(await driver.attempt.result() == .failed(.timedOut))
        try await Task.sleep(for: .milliseconds(600))
        #expect(driver.failure == .timedOut)
        #expect(driver.finishCount == 1)
    }

    @Test func cancelledAttemptReportsNothing() async throws {
        let driver = Driver(limit: .milliseconds(200))
        driver.connect {
            try? await Task.sleep(for: .seconds(5))
            return true
        }
        driver.attempt.cancel()
        try await Task.sleep(for: .milliseconds(400))
        #expect(driver.finishCount == 0)
        #expect(driver.state == "connecting")
        #expect(!driver.attempt.isRunning)
        #expect(await driver.attempt.result() == .failed(.timedOut))
    }

    @Test func manyWaitersAllGetTheOutcome() async {
        let attempt = PsstPTTConnectAttempt(limit: .milliseconds(100))
        attempt.begin()
        async let a = attempt.result()
        async let b = attempt.result()
        let outcomes = await [a, b]
        #expect(outcomes == [.failed(.timedOut), .failed(.timedOut)])
    }

    // MARK: Policy

    @Test func userConnectShowsItsFirstFailure() {
        var policy = PsstPTTConnectPolicy(isUserInitiated: true)
        #expect(policy.failed(.timedOut) == .giveUp(.timedOut))
        #expect(policy.failed(.mediaFailed) == .giveUp(.mediaFailed))
    }

    @Test func connectedWalkieRetriesThreeTimesThenReportsTheLoss() {
        var policy = PsstPTTConnectPolicy(isUserInitiated: true)
        policy.connected()
        #expect(policy.failed(.mediaFailed) == .retry)
        #expect(policy.failed(.timedOut) == .retry)
        #expect(policy.failed(.timedOut) == .retry)
        #expect(policy.failed(.timedOut) == .giveUp(.connectionLost))
    }

    @Test func reconnectingResetsTheRetries() {
        var policy = PsstPTTConnectPolicy(isUserInitiated: true)
        policy.connected()
        #expect(policy.failed(.mediaFailed) == .retry)
        #expect(policy.failed(.mediaFailed) == .retry)
        policy.connected()
        #expect(policy.retries == 0)
        #expect(policy.failed(.mediaFailed) == .retry)
    }

    @Test func backgroundRestoreRetriesThenGivesUp() {
        var policy = PsstPTTConnectPolicy(isUserInitiated: false)
        for _ in 0..<PsstPTTConnectPolicy.maxAutomaticRetries {
            #expect(policy.failed(.roomUnavailable) == .retry)
        }
        #expect(policy.failed(.roomUnavailable) == .giveUp(.roomUnavailable))
    }

    /// Each failure has a real text (not a missing key); the timeout names the limit.
    @Test func everyFailureHasAText() {
        for failure in PsstPTTConnectFailure.allCases {
            #expect(!failure.message.isEmpty)
            #expect(!failure.message.hasPrefix("ptt_"), "missing text: \(failure)")
        }
        #expect(PsstPTTConnectFailure.timedOut.message.contains("15"))
    }

    // MARK: Settings

    @Test func preferencesDefaultOnAndPersist() throws {
        let name = "psst.ptt.tests.prefs.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(PsstPTTPreferences.soundsEnabled(defaults))
        #expect(PsstPTTPreferences.systemChannelEnabled(defaults))
        let model = PsstWalkieSettingsModel(roomName: "Tím", isSystemChannelAvailable: true, defaults: defaults)
        #expect(model.soundsEnabled && model.systemChannelEnabled && !model.usesNativeEngine)
        model.soundsEnabled = false
        model.systemChannelEnabled = false
        model.usesNativeEngine = true
        #expect(!PsstPTTPreferences.soundsEnabled(defaults))
        #expect(!PsstPTTPreferences.systemChannelEnabled(defaults))
        #expect(PsstPTTEngine.current(defaults) == .native)
    }
}
