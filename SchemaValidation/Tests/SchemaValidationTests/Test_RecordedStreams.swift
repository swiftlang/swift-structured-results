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
import JSONSchema
import JSONValue
import StructuredResultsRecorder
import Testing

// Swift Testing has an `Attachment` of its own.
private typealias Attachment = StructuredResultsRecorder.Attachment

private struct Note: Payload {
    static let payloadTypeName = "com.example.Note"
    static let version: String? = nil
    var message: String
}

/// An extension of `Start`, which keeps the structural meaning of a span.
private struct TimedStart: Payload<Start> {
    static let payloadTypeName = "com.example.TimedStart"
    static let version: String? = "2.0.0"
    var base: Start
    var budget: Double
}

/// An extension of a custom payload, so the type chain has two vendor components.
private struct TaggedNote: Payload<Note> {
    static let payloadTypeName = "com.example.TaggedNote"
    static let version: String? = nil
    var base: Note
    var tags: [String]
}

/// Everything in an artifact, read back as parsed documents.
private struct Recorded {
    let manifest: String
    var streams: [(name: String, lines: [String])] = []

    init(artifactPath: String) throws {
        manifest = try String(contentsOfFile: artifactPath + "/ssr.json", encoding: .utf8)
        for name in try FileManager.default.contentsOfDirectory(atPath: artifactPath).sorted()
        where name.hasSuffix(".jsonl") {
            let text = try String(contentsOfFile: artifactPath + "/" + name, encoding: .utf8)
            streams.append((name, text.split(separator: "\n").map(String.init)))
        }
    }

    /// Every line after each stream's header, parsed.
    func events() throws -> [JSONValue] {
        try streams.flatMap { stream in try stream.lines.dropFirst().map { try JSONValue.parse($0) } }
    }
}

@Suite struct Test_RecordedStreams {
    /// Records a session with two channels that uses every predefined payload, extensions of them,
    /// and every way the recorder can close a span or an attachment.
    private func recordSession(into artifactPath: String) async throws {
        let session = UUID().uuidString.lowercased()
        let host = try Channel(sessionID: session, artifactPath: artifactPath, monotonicClock: .continuous)
        try host.start(startTimestamp: 1_790_000_000.25, monotonicTime: 41_234.5)

        let build = Event(parentID: host.channelID, payload: Start(message: "build"))
        let step = Event(parentID: build.id, payload: TimedStart(base: Start(), budget: 2.5))
        let note = Event(parentID: step.id, payload: TaggedNote(base: Note(message: "n"), tags: ["a", "b"]))
        let saved = Event(parentID: build.id, payload: Attachment(fileName: "console.log"))
        let discarded = Event(parentID: build.id, payload: Attachment(fileName: "recording.mov"))
        let empty = Event(parentID: build.id, payload: Attachment(fileName: "empty"))
        let dotfile = Event(parentID: build.id, payload: Attachment(fileName: ".hidden"))
        let neverFinalized = Event(parentID: build.id, payload: Attachment(fileName: "never.bin"))
        try host.record(events: [build, step, note, saved, discarded, empty, dotfile, neverFinalized])

        try await host.save(attachmentWithID: saved.id, bytes: Array("hello".utf8))
        try host.record(
            event: Event(parentID: discarded.id, payload: AttachmentFinalization(discardReason: "Test passed")))
        try await host.save(attachmentWithID: empty.id, bytes: [])
        try await host.save(attachmentWithID: dotfile.id, buffer: UnsafeRawBufferPointer(start: nil, count: 0))
        try host.record(
            event: Event(parentID: build.id, payload: Completion(outcome: .failed, message: "Build failed")))

        // A channel of another producer, nested under the step.
        let nested = try Channel(sessionID: session, parentID: step.id, artifactPath: artifactPath)
        try nested.start()
        let test = Event(parentID: nested.channelID, payload: Start(message: "testExample"))
        try nested.record(events: [test, Event(parentID: test.id, payload: Completion(outcome: .succeeded))])
        try await nested.finalize(endTimestamp: 1_790_000_005, monotonicTime: 41_240, outcome: .interrupted)

        // The step is left open, and one attachment unfinalized, for finalize to close.
        try await host.finalize(outcome: .failed)
    }

    @Test func everythingTheRecorderWritesMatchesTheSchemas() async throws {
        let directory = NSTemporaryDirectory() + "schema-validation-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: directory) }
        try await recordSession(into: directory)
        let recorded = try Recorded(artifactPath: directory)
        let header = try Schemas.header()
        let manifest = try Schemas.manifest()

        let manifestResult = try manifest.validate(recorded.manifest)
        #expect(manifestResult.valid, "ssr.json: \(manifestResult.humanReadable)")

        #expect(recorded.streams.count == 2)
        for (name, lines) in recorded.streams {
            let headerResult = try header.validate(try #require(lines.first))
            #expect(headerResult.valid, "\(name) header: \(headerResult.humanReadable)")
            for (index, line) in lines.enumerated().dropFirst() {
                let problems = try Schemas.problems(inEvent: line)
                #expect(problems.isEmpty, "\(name) line \(index + 1): \(line)\n\(problems)")
            }
        }
    }

    @Test func theRecordedSessionExercisesEveryPredefinedPayload() async throws {
        let directory = NSTemporaryDirectory() + "schema-validation-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: directory) }
        try await recordSession(into: directory)
        let events = try Recorded(artifactPath: directory).events()

        // The checks above prove nothing about a payload that was never recorded.
        func typeNames(_ event: JSONValue) -> [String] {
            (event["payloadType"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
        }
        let types = Set(events.map(typeNames))
        for expected in [["Start"], ["Start", "Channel"], ["Completion"], ["Attachment"], ["AttachmentFinalization"]] {
            #expect(types.contains(expected), "no \(expected) event was recorded")
        }
        #expect(types.contains(["Start", "com.example.TimedStart"]))
        #expect(types.contains(["com.example.Note", "com.example.TaggedNote"]))

        let finalizations = events.filter { typeNames($0) == ["AttachmentFinalization"] }.compactMap { $0["payload"] }
        #expect(finalizations.contains { $0["size"] != nil && $0["discardReason"] == nil })
        #expect(finalizations.contains { $0["discardReason"] != nil && $0["size"] == nil })
        let zero = try JSONValue.parse("0")
        #expect(finalizations.contains { $0["size"] == zero }, "an empty attachment")

        let outcomes = Set(
            events.filter { typeNames($0) == ["Completion"] }.compactMap { $0["payload"]?["outcome"]?.stringValue })
        #expect(outcomes == ["succeeded", "failed", "interrupted"])
    }

    @Test func theVersionsInTheSchemasAreTheVersionsTheRecorderWrites() async throws {
        let directory = NSTemporaryDirectory() + "schema-validation-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: directory) }
        try await recordSession(into: directory)
        let recorded = try Recorded(artifactPath: directory)

        // The stream version: written in each stream's header, and described by the header and event schemas.
        var streamVersions: Set<String> = []
        for stream in recorded.streams {
            let header = try JSONValue.parse(try #require(stream.lines.first))
            streamVersions.insert(try #require(header["ssrStreamVersion"]?.stringValue))
        }
        let streamVersion = try #require(streamVersions.first)
        #expect(streamVersions.count == 1)
        for name in ["stream-header.schema.json", "event.schema.json"] {
            #expect(try Schemas.document(name)["x-version"]?.stringValue == streamVersion, "\(name)")
        }

        // The layout version: written in the manifest, and described by the manifest schema.
        let manifest = try JSONValue.parse(recorded.manifest)
        let layoutVersion = try #require(manifest["version"]?.stringValue)
        #expect(try Schemas.document("manifest.schema.json")["x-version"]?.stringValue == layoutVersion)

        // Each payload's version: written in its component of `payloadType`, and described by its definition.
        var written: [String: String] = [:]
        for event in try recorded.events() {
            let components = event["payloadType"]?.arrayValue ?? []
            let names = components.compactMap { $0["name"]?.stringValue }
            if let definition = Schemas.predefinedPayload(forType: names),
                let version = components.last?["version"]?.stringValue
            {
                written[definition] = version
            }
        }
        #expect(Set(written.keys) == ["Start", "Completion", "Channel", "Attachment", "AttachmentFinalization"])
        let definitions = try #require(try Schemas.document("predefined-payloads.schema.json")["$defs"])
        for (definition, version) in written {
            #expect(definitions[definition]?["x-version"]?.stringValue == version, "\(definition)")
        }
    }
}
