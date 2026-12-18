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

// Ways of encoding an event as a line of JSON. These are models of the recorder's encoding, which use only its
// public API, so that they can be compared without changing the recorder.

private func append(_ text: String, to out: inout [UInt8]) { out.append(contentsOf: text.utf8) }

private func appendQuoted(_ text: String, to out: inout [UInt8]) {
    out.append(UInt8(ascii: "\""))
    for byte in text.utf8 {
        switch byte {
        case UInt8(ascii: "\""): out += [92, 34]
        case 92: out += [92, 92]
        case 0..<32: out += Array(String(format: "\\u%04x", byte).utf8)
        default: out.append(byte)
        }
    }
    out.append(UInt8(ascii: "\""))
}

/// Writes the envelope by hand and the payload with a `JSONEncoder`.
private func handBuilt(_ event: Event, encoder: JSONEncoder, typeByHand: Bool) throws -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(512)
    append(#"{"id":"#, to: &out)
    appendQuoted(event.id, to: &out)
    append(#","parentID":"#, to: &out)
    appendQuoted(event.parentID, to: &out)
    if let timestamp = event.timestamp { append(#","timestamp":\#(timestamp)"#, to: &out) }
    if let time = event.monotonicTime { append(#","monotonicTime":\#(time)"#, to: &out) }
    append(#","payloadType":"#, to: &out)
    if typeByHand {
        out.append(UInt8(ascii: "["))
        for (index, component) in event.payloadType.components.enumerated() {
            if index > 0 { out.append(UInt8(ascii: ",")) }
            append(#"{"name":"#, to: &out)
            appendQuoted(component.name, to: &out)
            if let version = component.version {
                append(#","version":"#, to: &out)
                appendQuoted(version, to: &out)
            }
            out.append(UInt8(ascii: "}"))
        }
        out.append(UInt8(ascii: "]"))
    } else {
        out += try encoder.encode(event.payloadType)
    }
    append(#","payload":"#, to: &out)
    out += try encoder.encode(event.payload)
    out += [UInt8(ascii: "}"), 10]
    return out
}

/// Encoding an event as a line, in four ways. Behind "Event envelope encoding" in Performance.md.
func encoding(_ options: Options) async throws -> BenchmarkResult {
    let count = options.count(100_000)
    let parent = lowercaseUUID()
    let shared = makeEncoder()
    var rows: [Row] = []
    var lengths: [String] = []

    // The events have a monotonic time, which the recorder adds to those it records, so that the lines are those
    // that it writes.
    let payloads: [(id: String, label: String, make: (Int) -> Event)] = [
        ("small", "small payload", { makeNote($0, parent: parent, monotonicTime: 41_234.567_891) }),
        ("large", "large payload", { makeReport($0, parent: parent, monotonicTime: 41_234.567_891) }),
    ]
    for payload in payloads {
        let events = (0..<count).map(payload.make)
        let variants: [(id: String, name: String, encode: (Event) throws -> [UInt8])] = [
            (
                "new-encoder", "a new JSONEncoder for each event (what the recorder does)",
                { try makeEncoder().encode($0) + [10] }
            ),
            ("reused-encoder", "one JSONEncoder, reused", { try shared.encode($0) + [10] }),
            (
                "hand-envelope", "hand-built envelope, payloadType with JSONEncoder",
                { try handBuilt($0, encoder: shared, typeByHand: false) }
            ),
            (
                "hand-envelope-and-type", "hand-built envelope, payloadType by hand",
                { try handBuilt($0, encoder: shared, typeByHand: true) }
            ),
        ]

        // The variants must write the same JSON, or comparing their costs means nothing. They don't write the same bytes:
        // the keys are in a different order, and a control character is escaped differently.
        for event in events.prefix(200) {
            let reference = try JSONSerialization.jsonObject(with: Data(variants[0].encode(event))) as? NSDictionary
            for variant in variants.dropFirst() {
                let other = try JSONSerialization.jsonObject(with: Data(variant.encode(event))) as? NSDictionary
                guard reference != nil, reference == other else {
                    throw BenchmarkError(
                        description:
                            "\(variant.id) doesn't encode the same JSON as \(variants[0].id) for \(payload.id) payloads"
                    )
                }
            }
        }

        for variant in variants {
            var bytes = 0
            let costs: [Double] = try measure(rounds: options.rounds) {
                bytes = 0
                let start = nanoseconds()
                for event in events { bytes += try variant.encode(event).count }
                return Double(nanoseconds() - start) / Double(events.count)
            }
            rows.append(
                Row(
                    id: "\(payload.id)-\(variant.id)",
                    label: "\(payload.label): \(variant.name)",
                    metrics: [Metric("cost", "ns/event", rounds: costs)]
                ))
            lengths.append("\(payload.label) \(bytes / events.count)")
        }
    }
    return BenchmarkResult(
        name: "encoding",
        summary: "Encoding an event as one line of JSON, with the envelope built by JSONEncoder or by hand",
        rows: rows,
        notes: [
            "Average line lengths in bytes: \(Array(Set(lengths)).sorted().joined(separator: ", ")).",
            "Each variant is checked to write the same JSON as the first before it is timed. It isn't the same bytes: the keys are in a different order.",
        ]
    )
}
