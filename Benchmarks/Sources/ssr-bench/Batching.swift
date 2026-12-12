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

/// Recording events in batches, which takes the channel's lock and makes the system call once per batch.
/// Behind "Recording a batch" in Performance.md.
func batching(_ options: Options) async throws -> BenchmarkResult {
    let total = options.count(200_000)
    var rows: [Row] = []
    for threads in [1, 4] {
        for size in [1, 10, 100] {
            let results = try measure(rounds: options.rounds) {
                try recordConcurrently(
                    threads: threads, perThread: total / threads, batchSize: size,
                    makeEvent: { makeNote($0, parent: $1) })
            }
            let rates = results.map(\.eventsPerSecond)
            rows.append(
                Row(
                    id: "\(threads)-thread-batch-\(size)",
                    label: "\(threads) thread\(threads == 1 ? "" : "s"), batches of \(size)",
                    metrics: [
                        Metric("throughput", "events/s", rounds: rates),
                        Metric("cost", "ns/event per thread", rounds: rates.map { 1e9 / $0 * Double(threads) }),
                    ]
                ))
        }
    }
    return BenchmarkResult(
        name: "batching",
        summary: "Recording small events one at a time, and in batches of 10 and 100",
        rows: rows,
        notes: [
            "Events are made before timing starts, so the times are those of recording them. The cost per thread includes waiting for the lock and the file."
        ]
    )
}
