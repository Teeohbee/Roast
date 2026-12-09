import Foundation

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

nonisolated(unsafe) var totalTests = 0
nonisolated(unsafe) var failedTests = 0
nonisolated(unsafe) private var testDefaultsSuites: [String] = []

func makeTestDefaults() -> UserDefaults {
    let suiteName = "com.roast.test.\(testDefaultsSuites.count)"
    testDefaultsSuites.append(suiteName)
    return UserDefaults(suiteName: suiteName)!
}

private func removeTestDefaults() {
    for suiteName in testDefaultsSuites {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }
    testDefaultsSuites.removeAll()
}

/// Runs async work to completion from the synchronous test harness.
func blockingAwait<T: Sendable>(_ body: @Sendable @escaping () async throws -> T) throws -> T {
    nonisolated(unsafe) var result: Result<T, Error>!
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        do { result = .success(try await body()) }
        catch { result = .failure(error) }
        done.signal()
    }
    done.wait()
    return try result.get()
}

func suite(_ name: String, _ body: () -> Void) {
    print("\n\(name)")
    body()
}

func test(_ name: String, _ body: () throws -> Void) {
    totalTests += 1
    defer { removeTestDefaults() }
    do {
        try body()
        print("  ✓ \(name)")
    } catch {
        failedTests += 1
        print("  ✗ \(name): \(error)")
    }
}

func expect<T: Equatable>(_ actual: T, _ expected: T, file: String = #file, line: Int = #line) throws {
    guard actual == expected else {
        throw TestFailure(description: "expected \(expected), got \(actual) (\(file):\(line))")
    }
}

func expect(_ condition: Bool, _ message: String = "condition was false", file: String = #file, line: Int = #line) throws {
    guard condition else {
        throw TestFailure(description: "\(message) (\(file):\(line))")
    }
}

func reportResults() {
    print("\n\(totalTests) tests, \(failedTests) failed")
    if failedTests > 0 {
        exit(1)
    }
}
