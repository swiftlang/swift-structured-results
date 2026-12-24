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

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

private final class PthreadMutex: @unchecked Sendable {
    private let mutex = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1)
    init() {
        mutex.initialize(to: pthread_mutex_t())
        pthread_mutex_init(mutex, nil)
    }
    deinit {
        pthread_mutex_destroy(mutex)
        mutex.deallocate()
    }
    func lock() { pthread_mutex_lock(mutex) }
    func unlock() { pthread_mutex_unlock(mutex) }
}

#if canImport(Darwin)
    private final class UnfairLock: @unchecked Sendable {
        private let lockPointer = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        init() { lockPointer.initialize(to: os_unfair_lock()) }
        deinit { lockPointer.deallocate() }
        func lock() { os_unfair_lock_lock(lockPointer) }
        func unlock() { os_unfair_lock_unlock(lockPointer) }
    }
#endif

/// Threads that encode an event and append its line to one shared file, with the encoding done before taking the
/// lock or while holding it, and with two kinds of lock. This models `Channel.record(event:)`, whose lock covers
/// the same append, to compare the arrangements without changing the recorder. Behind "Encoding outside the lock"
/// and "Lock choice" in Performance.md.
///
/// The model's critical section is the write, and the encoding for the arrangements that put it inside. The
/// recorder's also covers checking the event and its bookkeeping, so its numbers are higher.
func locking(_ options: Options) async throws -> BenchmarkResult {
    let perRound = options.count(200_000)
    var rows: [Row] = []
    var notes = [
        "The model has no checking or bookkeeping, so it is cheaper than Channel.record(event:), and what it shows about the recorder is only as good as the model.",
        "Neither lock is fair. A call that waits a long time shows up in the maximum and the mean, not the median, so with encoding inside the lock a low median goes with a long worst case.",
    ]

    typealias Variant = (
        id: String, name: String, lock: @Sendable () -> Void, unlock: @Sendable () -> Void, encodeInside: Bool
    )
    var variants: [Variant] = []
    let mutex = PthreadMutex()
    variants.append(("mutex-outside", "pthread mutex, encoding outside the lock", mutex.lock, mutex.unlock, false))
    variants.append(("mutex-inside", "pthread mutex, encoding inside the lock", mutex.lock, mutex.unlock, true))
    #if canImport(Darwin)
        let unfair = UnfairLock()
        variants.append(
            ("unfair-outside", "os_unfair_lock, encoding outside the lock", unfair.lock, unfair.unlock, false))
        variants.append(("unfair-inside", "os_unfair_lock, encoding inside the lock", unfair.lock, unfair.unlock, true))
    #else
        notes.append("os_unfair_lock is Darwin only, so it isn't measured here.")
    #endif

    for threads in options.quick ? [1, 4] : [1, 4, 8] {
        for variant in variants {
            let results = try measure(rounds: options.rounds) { () throws -> RecordingRound in
                let path = temporaryPath("lock")
                defer { try? FileManager.default.removeItem(atPath: path) }
                let descriptor = try openForAppending(path)
                defer { close(descriptor) }
                let parent = lowercaseUUID()
                let events = (0..<threads).map { _ in
                    (0..<perRound / threads).map { makeNote($0, parent: parent, monotonicTime: 41_234.567_891) }
                }
                let collected = Collector<[UInt64]>([])
                let started = nanoseconds()
                try runConcurrently(threads: threads) { thread in
                    var local: [UInt64] = []
                    local.reserveCapacity(events[thread].count)
                    for event in events[thread] {
                        let before = nanoseconds()
                        var line: [UInt8] = []
                        var failure: (any Error)?
                        do {
                            // A new encoder for each event, as the recorder does.
                            if !variant.encodeInside { line = try makeEncoder().encode(event) + [10] }
                            variant.lock()
                            defer { variant.unlock() }
                            if variant.encodeInside { line = try makeEncoder().encode(event) + [10] }
                            try appendLine(line, to: descriptor)
                        } catch {
                            failure = error
                        }
                        if let failure { throw failure }
                        local.append(nanoseconds() - before)
                    }
                    collected.with { $0 += local }
                }
                let seconds = Double(nanoseconds() - started) / 1e9
                return RecordingRound(
                    eventsPerSecond: Double(perRound / threads * threads) / seconds,
                    callDurations: collected.with { $0 })
            }
            rows.append(
                Row(
                    id: "\(threads)-\(variant.id)",
                    label: "\(threads) thread\(threads == 1 ? "" : "s"), \(variant.name)",
                    metrics: [Metric("throughput", "events/s", rounds: results.map(\.eventsPerSecond))]
                        + latencyMetrics(rounds: results.map(\.callDurations))
                ))
        }
    }
    return BenchmarkResult(
        name: "locking",
        summary:
            "Appending encoded events to one file from several threads: where the encoding happens, and which lock",
        rows: rows,
        notes: notes
    )
}
