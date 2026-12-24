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

/// The cost of recording an event, step by step, and how recording scales with the number of threads.
/// Behind "Write path" in Performance.md.
func writePath(_ options: Options) async throws -> BenchmarkResult {
    let count = options.count(100_000)
    var rows: [Row] = []
    let parent = lowercaseUUID()

    // Recording through the real channel, which also says how long a recorded line is.
    var lineLength = 0
    let recordCosts: [Double] = try measure(rounds: options.rounds) {
        let channelPath = temporaryPath("channel")
        defer { try? FileManager.default.removeItem(atPath: channelPath) }
        let channel = try Channel(sessionID: lowercaseUUID(), artifactPath: channelPath)
        try channel.start()
        let recorded = (0..<count).map { makeNote($0, parent: channel.channelID) }
        let start = nanoseconds()
        for event in recorded { try channel.record(event: event) }
        let elapsed = nanoseconds() - start
        let size =
            try FileManager.default.attributesOfItem(atPath: "\(channelPath)/\(channel.channelID).jsonl")[.size] as? Int
            ?? 0
        // The header, the channel's own events, and the lines recorded.
        lineLength = size / (count + 3)
        try finalizeSynchronously(channel)
        return Double(elapsed) / Double(count)
    }

    // The steps, on one thread, for an event like those that are recorded.
    let createCosts: [Double] = measure(rounds: options.rounds) {
        var sink = 0
        let start = nanoseconds()
        for index in 0..<count { sink &+= makeNote(index, parent: parent, monotonicTime: 1).id.utf8.count }
        let elapsed = nanoseconds() - start
        if sink == 0 { print() }
        return Double(elapsed) / Double(count)
    }
    let events = (0..<count).map { makeNote($0, parent: parent, monotonicTime: 41_234.567_891) }
    let encodeCosts: [Double] = try measure(rounds: options.rounds) {
        var bytes = 0
        let start = nanoseconds()
        // A new encoder for each event, as the recorder does.
        for event in events { bytes += try makeEncoder().encode(event).count + 1 }
        let elapsed = nanoseconds() - start
        if bytes == 0 { print() }
        return Double(elapsed) / Double(count)
    }
    let path = temporaryPath("append")
    defer { try? FileManager.default.removeItem(atPath: path) }
    let descriptor = try openForAppending(path)
    defer { close(descriptor) }
    let line = [UInt8](repeating: 65, count: lineLength)
    let writeCosts: [Double] = try measure(rounds: options.rounds) {
        let start = nanoseconds()
        for _ in 0..<count { try appendLine(line, to: descriptor) }
        return Double(nanoseconds() - start) / Double(count)
    }

    let created = Metric("cost", "ns/event", rounds: createCosts)
    let encoded = Metric("cost", "ns/event", rounds: encodeCosts)
    let written = Metric("cost", "ns/event", rounds: writeCosts)
    let recordedCost = Metric("cost", "ns/event", rounds: recordCosts)
    rows.append(
        Row(
            id: "create",
            label: "create the event and its payload (its identifier, three clock reads, and the message)",
            metrics: [created]))
    rows.append(Row(id: "encode", label: "encode with a new JSONEncoder, as the recorder does", metrics: [encoded]))
    rows.append(
        Row(
            id: "write", label: "write(2) of a line of \(lineLength) bytes to a file opened for appending",
            metrics: [written]))
    rows.append(
        Row(id: "record", label: "Channel.record(event:), with the event already made", metrics: [recordedCost]))
    rows.append(
        Row(
            id: "other",
            label:
                "the rest of record(event:): checking the event, bookkeeping, and the lock (record, less encode and write)",
            metrics: [Metric(name: "cost", value: recordedCost.value - encoded.value - written.value, unit: "ns/event")]
        ))

    // A control: raw appends from several threads, with no lock, encoding or checking.
    let perRound = options.count(200_000)
    let threadCounts = options.quick ? [1, 4] : [1, 2, 4, 8]
    for threads in threadCounts {
        let rates: [Double] = try measure(rounds: options.rounds) {
            let path = temporaryPath("raw")
            defer { try? FileManager.default.removeItem(atPath: path) }
            let descriptor = try openForAppending(path)
            defer { close(descriptor) }
            let each = perRound / threads
            let start = nanoseconds()
            try runConcurrently(threads: threads) { _ in
                for _ in 0..<each { try appendLine(line, to: descriptor) }
            }
            return Double(each * threads) / (Double(nanoseconds() - start) / 1e9)
        }
        rows.append(
            Row(
                id: "raw-append-\(threads)",
                label:
                    "control: write(2) only, \(threads) thread\(threads == 1 ? "" : "s"), no lock, encoding or checking",
                metrics: [Metric("throughput", "events/s", rounds: rates)]
            ))
    }

    // Throughput and the time each call takes, by the number of threads.
    for threads in threadCounts {
        let results = try measure(rounds: options.rounds) {
            try recordConcurrently(
                threads: threads, perThread: perRound / threads, batchSize: 1, makeEvent: { makeNote($0, parent: $1) })
        }
        rows.append(
            Row(
                id: "record-\(threads)",
                label: "Channel.record(event:), \(threads) thread\(threads == 1 ? "" : "s")",
                metrics: [Metric("throughput", "events/s", rounds: results.map(\.eventsPerSecond))]
                    + latencyMetrics(rounds: results.map(\.callDurations))
            ))
    }
    return BenchmarkResult(
        name: "write-path",
        summary: "What recording one event costs, and how recording scales with threads (one small event at a time)",
        rows: rows,
        notes: [
            "A recorded line is \(lineLength) bytes. The standalone steps use events with a monotonic time, which the recorder adds, so that they are encoded and written at that length.",
            "Each latency statistic is taken for each round and the median reported. \"max\" is the median of the rounds' maximums, which is a single call each, and \"max of the worst round\" is the largest of them.",
            "The control shows what appending to one file from several threads costs without a lock, encoding or checking, to tell the file's share of any fall in throughput from the recorder's.",
        ]
    )
}
