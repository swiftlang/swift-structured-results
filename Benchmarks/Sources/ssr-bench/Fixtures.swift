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
import StructuredResultsRecorder

// Payloads that stand in for typical ones. Sizes are those of a diagnostic and of a larger report.

struct Note: Payload {
    static let payloadTypeName = "com.example.Note"
    static let version: String? = nil
    var message: String
    var line: Int
}

struct Report: Payload {
    static let payloadTypeName = "com.example.Report"
    static let version: String? = "1.2.0"
    var message: String
    var tags: [String]
    var values: [Double]
    var environment: [String: String]
}

struct Plain: Payload {
    static let payloadTypeName = "com.example.Plain"
    static let version: String? = nil
    var message: String
}

struct Middle: ExtendedPayload<Plain> {
    static let payloadTypeName = "com.example.Middle"
    static let version: String? = "1.0.0"
    var base: Plain
    var tags: [String]
}

struct Top: ExtendedPayload<Middle> {
    static let payloadTypeName = "com.example.Top"
    static let version: String? = nil
    var base: Middle
    var extra: Int
}

/// A diagnostic-sized event. The recorder adds a monotonic time to events that don't have one when it records them, so
/// an event that is encoded by itself is given one, to be the length of a line that is recorded.
func makeNote(_ index: Int, parent: String, monotonicTime: Double? = nil) -> Event {
    Event(
        parentID: parent,
        monotonicTime: monotonicTime,
        payload: Note(message: "diagnostic message number \(index) with some typical text", line: index)
    )
}

func makeReport(_ index: Int, parent: String, monotonicTime: Double? = nil) -> Event {
    Event(
        parentID: parent,
        monotonicTime: monotonicTime,
        payload: Report(
            message: String(repeating: "lorem ipsum \(index) ", count: 100),
            tags: ["lint", "warning", "swift", "build", "\(index)"],
            values: (0..<20).map { Double($0) * 1.5 + Double(index) },
            environment: ["CONFIGURATION": "debug", "SDK": "macosx", "ARCH": "arm64", "JOBS": "\(index)"]
        )
    )
}

func makeEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
    return encoder
}

/// Latency metrics, in microseconds, from the per-call durations, in nanoseconds, of each round. Each is taken
/// for each round and the median reported, like every other number, with the maximum of the worst round as well:
/// a maximum is a single call, so how much it varies from round to round matters.
func latencyMetrics(rounds: [[UInt64]]) -> [Metric] {
    let sorted = rounds.map { $0.map { Double($0) / 1000 }.sorted() }
    func perRound(_ statistic: ([Double]) -> Double) -> [Double] { sorted.map(statistic) }
    return [
        Metric("p50", "µs", rounds: perRound { percentile($0, 0.5) }),
        Metric("p99", "µs", rounds: perRound { percentile($0, 0.99) }),
        Metric("p99.9", "µs", rounds: perRound { percentile($0, 0.999) }),
        Metric("max", "µs", rounds: perRound { $0.last ?? 0 }),
        Metric(name: "max of the worst round", value: perRound { $0.last ?? 0 }.max() ?? 0, unit: "µs"),
        Metric("mean", "µs", rounds: perRound { $0.reduce(0, +) / Double(max($0.count, 1)) }),
    ]
}

/// What one round of recording from several threads found.
struct RecordingRound: Sendable {
    var eventsPerSecond: Double
    /// The time each call took, per event recorded, in nanoseconds.
    var callDurations: [UInt64]
}

/// Records `batchSize` events at a time until each of `threads` threads has recorded `perThread`.
func recordConcurrently(
    threads: Int, perThread: Int, batchSize: Int, makeEvent: @escaping @Sendable (Int, String) -> Event
) throws -> RecordingRound {
    let path = temporaryPath("record")
    defer { try? FileManager.default.removeItem(atPath: path) }
    let channel = try Channel(sessionID: lowercaseUUID(), artifactPath: path)
    try channel.start()
    let parent = channel.channelID
    let durations = Collector<[UInt64]>([])

    // Events are made before timing starts, so that the time is the time to record them.
    let batches = (0..<threads).map { _ in
        stride(from: 0, to: perThread, by: batchSize).map { start in
            (0..<min(batchSize, perThread - start)).map { makeEvent(start + $0, parent) }
        }
    }
    let started = nanoseconds()
    try runConcurrently(threads: threads) { thread in
        var local: [UInt64] = []
        local.reserveCapacity(batches[thread].count)
        for batch in batches[thread] {
            let before = nanoseconds()
            if batch.count == 1 { try channel.record(event: batch[0]) } else { try channel.record(events: batch) }
            local.append((nanoseconds() - before) / UInt64(batch.count))
        }
        durations.with { $0 += local }
    }
    let seconds = Double(nanoseconds() - started) / 1e9
    // A started channel asserts if it is released without being finalized.
    try finalizeSynchronously(channel)
    return RecordingRound(eventsPerSecond: Double(threads * perThread) / seconds, callDurations: durations.with { $0 })
}

/// Finalizes a channel from synchronous code.
func finalizeSynchronously(_ channel: Channel) throws {
    let semaphore = DispatchSemaphore(value: 0)
    let failure = Collector<(any Error)?>(nil)
    Task.detached {
        do { try await channel.finalize() } catch { failure.with { $0 = error } }
        semaphore.signal()
    }
    semaphore.wait()
    if let error = failure.with({ $0 }) { throw error }
}
