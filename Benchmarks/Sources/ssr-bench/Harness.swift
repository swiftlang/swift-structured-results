//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for Swift project authors
//

import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

// MARK: - Results

/// One measured value, such as a cost per event or a throughput.
struct Metric: Codable, Sendable {
    var name: String
    /// The median of `rounds` where there are any, otherwise the value of the single measurement.
    var value: Double
    var unit: String
    /// The value taken in each round, after the warm-up round, so that how much they vary can be seen.
    var rounds: [Double]?

    init(name: String, value: Double, unit: String, rounds: [Double]? = nil) {
        self.name = name
        self.value = value
        self.unit = unit
        self.rounds = rounds
    }

    /// A metric whose value is the median of its per-round values.
    init(_ name: String, _ unit: String, rounds: [Double]) {
        self.init(name: name, value: median(rounds), unit: unit, rounds: rounds)
    }
}

/// The measurements of one case of a benchmark.
struct Row: Codable, Sendable {
    /// Names the case, and doesn't change from run to run, so that results can be compared. A label may include
    /// something that was measured, such as a line length, which an identifier mustn't.
    var id: String
    var label: String
    var metrics: [Metric]
}

struct BenchmarkResult: Codable, Sendable {
    var name: String
    var summary: String
    var rows: [Row]
    /// Anything a reader of the numbers should know, such as a case that was skipped.
    var notes: [String]
}

// MARK: - Options

struct Options: Sendable {
    /// Fewer and smaller runs, to check that the benchmarks work rather than to measure.
    var quick = false

    /// How many times each measurement is taken, after a warm-up. The median is reported.
    var rounds: Int { quick ? 2 : 5 }

    /// Scales how much work a benchmark does.
    func count(_ full: Int) -> Int { quick ? max(full / 10, 1) : full }
}

// MARK: - Timing and statistics

func nanoseconds() -> UInt64 {
    var ts = timespec()
    #if canImport(Darwin)
        clock_gettime(CLOCK_UPTIME_RAW, &ts)
    #else
        clock_gettime(CLOCK_MONOTONIC, &ts)
    #endif
    return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
}

func median(_ values: [Double]) -> Double {
    let sorted = values.sorted()
    guard !sorted.isEmpty else { return 0 }
    return sorted.count % 2 == 1
        ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
}

/// The value at quantile `q` (0 to 1) of already sorted `values`.
func percentile(_ sorted: [Double], _ q: Double) -> Double {
    guard !sorted.isEmpty else { return 0 }
    return sorted[Int(Double(sorted.count - 1) * q)]
}

/// Runs `body` once as a warm-up, which is dropped, then `rounds` times, and returns what each of those rounds returned.
func measure<T>(rounds: Int, _ body: () throws -> T) rethrows -> [T] {
    _ = try body()
    return try (0..<rounds).map { _ in try body() }
}

/// Runs `body` on `threads` threads at once, always on threads started for the purpose, so that one thread is
/// measured the same way as several, and waits for them all. The first error thrown, if any, is thrown.
func runConcurrently(threads: Int, _ body: @escaping @Sendable (Int) throws -> Void) throws {
    let group = DispatchGroup()
    let firstError = Collector<(any Error)?>(nil)
    for index in 0..<threads {
        group.enter()
        Thread.detachNewThread {
            do { try body(index) } catch { firstError.with { $0 = $0 ?? error } }
            group.leave()
        }
    }
    group.wait()
    if let error = firstError.with({ $0 }) { throw error }
}

/// A lock around a value, for collecting results from several threads.
final class Collector<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func with<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

func temporaryPath(_ name: String) -> String {
    NSTemporaryDirectory() + "ssr-bench-\(name)-\(UUID().uuidString)"
}

func lowercaseUUID() -> String { UUID().uuidString.lowercased() }

struct BenchmarkError: Error, CustomStringConvertible {
    var description: String
}

/// Appends `bytes` to `descriptor`, throwing if the write is short or fails, so that a benchmark never times a
/// system call that isn't doing what it should.
func appendLine(_ bytes: [UInt8], to descriptor: Int32) throws {
    let written = bytes.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    guard written == bytes.count else {
        throw BenchmarkError(description: "write(2) wrote \(written) of \(bytes.count) bytes (errno \(errno))")
    }
}

/// Opens a file for appending, creating it.
func openForAppending(_ path: String) throws -> Int32 {
    let descriptor = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
    guard descriptor >= 0 else { throw BenchmarkError(description: "can't open \(path) (errno \(errno))") }
    return descriptor
}
