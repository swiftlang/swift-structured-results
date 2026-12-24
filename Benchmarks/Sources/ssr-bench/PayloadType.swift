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

/// Reading a payload's type through `any Payload`, as `Event` does. Behind "payloadType" in Performance.md.
func payloadType(_ options: Options) async throws -> BenchmarkResult {
    let count = options.count(2_000_000)
    let payloads: [(id: String, label: String, payload: any Payload)] = [
        ("plain", "a payload that doesn't extend another", Plain(message: "m")),
        (
            "extended", "an extension of an extension",
            Top(base: Middle(base: Plain(message: "m"), tags: ["a"]), extra: 1)
        ),
    ]
    var rows: [Row] = []
    for entry in payloads {
        let costs: [Double] = measure(rounds: options.rounds) {
            var sink = 0
            let start = nanoseconds()
            for _ in 0..<count { sink &+= type(of: entry.payload).payloadType.components.count }
            let elapsed = nanoseconds() - start
            if sink == 0 { print() }
            return Double(elapsed) / Double(count)
        }
        rows.append(Row(id: entry.id, label: entry.label, metrics: [Metric("cost", "ns/call", rounds: costs)]))
    }
    return BenchmarkResult(
        name: "payload-type",
        summary: "Reading the type of a payload through any Payload",
        rows: rows,
        notes: [
            "Each call builds the array of components, so the cost includes allocating it, not only checking whether the payload extends another.",
            "Recording an event reads the payload's type three times (to check it, to track it, and to encode it), so the cost per event is three times these.",
        ]
    )
}
