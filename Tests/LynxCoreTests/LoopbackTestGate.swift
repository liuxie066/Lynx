import Foundation
import Testing

/// Bounds concurrent loopback-socket integration tests so synchronous `LoopbackSocket`
/// calls never exhaust Swift Concurrency's cooperative thread pool on small CI runners
/// (e.g. 3-vCPU `macos-15`), while keeping full parallelism on multi-core developer Macs.
actor LoopbackTestGate {
    static let shared = LoopbackTestGate()

    private let limit: Int = {
        if let raw = ProcessInfo.processInfo.environment["LYNX_TEST_LOOPBACK_CONCURRENCY"],
           let parsed = Int(raw), parsed >= 1 {
            return parsed
        }
        return max(1, ProcessInfo.processInfo.activeProcessorCount - 2)
    }()
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func withPermit(_ operation: @Sendable () async throws -> Void) async throws {
        await acquire()
        defer { release() }
        try await operation()
    }

    private func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if !waiters.isEmpty {
            waiters.removeFirst().resume()
        } else {
            active -= 1
        }
    }
}

struct LoopbackGateTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        // Acquire once per concrete test case execution (never on suites or outer parameterized shells).
        guard testCase != nil else {
            try await function()
            return
        }
        try await LoopbackTestGate.shared.withPermit(function)
    }
}

extension Trait where Self == LoopbackGateTrait {
    static var loopbackGate: Self { Self() }
}
