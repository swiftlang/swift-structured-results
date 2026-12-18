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
import Testing

@testable import StructuredResultsRecorder

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

// MARK: - Fixtures

/// Swift Testing has an `Attachment` of its own, which would make this one ambiguous in every test file.
typealias Attachment = StructuredResultsRecorder.Attachment

/// An instant event's payload: unlike `Start`, it doesn't open a span.
struct Note: Payload {
    static let payloadTypeName = "com.example.Note"
    static let version: String? = nil
    var message: String
}

/// A new session identifier. Each test uses its own, so no test depends on another's artifacts.
func makeSession() -> String { Identifiers.makeUUID() }

/// Runs `body` with the path of a new, empty temporary directory, and removes it afterwards.
/// The directory is kept, and its path printed, if the body fails, to help debugging.
func withTemporaryDirectory<R>(_ body: (String) async throws -> R) async throws -> R {
    let path = NSTemporaryDirectory() + "ssr-tests-\(Identifiers.makeUUID())"
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    do {
        let result = try await body(path)
        try? FileManager.default.removeItem(atPath: path)
        return result
    } catch {
        print("Keeping \(path) for debugging")
        throw error
    }
}

/// Runs `body` with a started channel in a temporary artifact, then finalizes the channel if the body
/// hasn't, so a failure partway through a test doesn't trip the assertion in `Channel.deinit`.
func withStartedChannel(
    sessionID: String = makeSession(),
    monotonicClock: MonotonicClock = .suspending,
    _ body: (_ channel: Channel, _ artifactPath: String) async throws -> Void
) async throws {
    try await withTemporaryDirectory { directory in
        let artifactPath = directory + "/artifact"
        let channel = try Channel(sessionID: sessionID, artifactPath: artifactPath, monotonicClock: monotonicClock)
        try channel.start()
        do {
            try await body(channel, artifactPath)
        } catch {
            try? await channel.finalize()
            throw error
        }
        try? await channel.finalize()
    }
}

/// JSON for `value`, with sorted keys, from Foundation's encoder instead of the recorder's own.
func json(_ value: some Encodable) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

// MARK: - Reading streams back

/// One line of an event stream, as parsed JSON.
struct StreamLine {
    let json: [String: Any]

    var id: String { json["id"] as? String ?? "" }
    var parentID: String { json["parentID"] as? String ?? "" }
    var timestamp: Double? { json["timestamp"] as? Double }
    var monotonicTime: Double? { json["monotonicTime"] as? Double }
    var payload: [String: Any] { json["payload"] as? [String: Any] ?? [:] }
    var typeComponents: [[String: Any]] { json["payloadType"] as? [[String: Any]] ?? [] }
    var typeNames: [String] { typeComponents.compactMap { $0["name"] as? String } }
    var typeVersions: [String?] { typeComponents.map { $0["version"] as? String } }
    /// The name of the most specific payload type.
    var type: String { typeNames.last ?? "" }
}

/// The parsed contents of a channel's event file.
struct Stream {
    let header: [String: Any]
    let events: [StreamLine]

    func events(ofType type: String) -> [StreamLine] { events.filter { $0.type == type } }
}

func eventFile(of channel: Channel, in artifactPath: String) -> String {
    "\(artifactPath)/\(channel.channelID).jsonl"
}

/// Reads and parses a channel's event file. Every line, including the last, must end with a newline.
func readStream(
    of channel: Channel,
    in artifactPath: String,
    sourceLocation: SourceLocation = #_sourceLocation
) throws -> Stream {
    let text = try String(contentsOfFile: eventFile(of: channel, in: artifactPath), encoding: .utf8)
    #expect(text.hasSuffix("\n"), "the stream ends with a newline", sourceLocation: sourceLocation)
    let objects = try text.split(separator: "\n").map {
        try #require(
            JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any],
            sourceLocation: sourceLocation
        )
    }
    let header = try #require(objects.first, sourceLocation: sourceLocation)
    return Stream(header: header, events: objects.dropFirst().map(StreamLine.init))
}

func decodeJSONObject(atPath path: String) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any])
}

func fileNames(in directory: String) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: directory).sorted()
}

// MARK: - Errors

extension RecorderError {
    /// The name of the case, for matching without its associated value.
    var caseName: String {
        switch self {
        case .invalidIdentifier: "invalidIdentifier"
        case .invalidArtifact: "invalidArtifact"
        case .notStarted: "notStarted"
        case .alreadyStarted: "alreadyStarted"
        case .finalized: "finalized"
        case .invalidEvent: "invalidEvent"
        case .unknownAttachment: "unknownAttachment"
        case .io: "io"
        }
    }

    /// The associated message, if the case has one.
    var message: String {
        switch self {
        case .invalidIdentifier(let text), .invalidArtifact(let text), .invalidEvent(let text),
            .unknownAttachment(let text):
            text
        case .io(let error): "\(error)"
        case .notStarted, .alreadyStarted, .finalized: ""
        }
    }
}

/// Expects `operation` to throw a `RecorderError` with the given case, and a message containing `text` if given.
/// `RecorderError` can't be `Equatable`, because `.io` holds an arbitrary error.
func expectRecorderError(
    _ caseName: String,
    containing text: String? = nil,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ operation: () throws -> Void
) {
    #expect(sourceLocation: sourceLocation) {
        try operation()
    } throws: { error in
        guard let error = error as? RecorderError else { return false }
        return error.caseName == caseName && (text.map { error.message.contains($0) } ?? true)
    }
}

func expectRecorderError(
    _ caseName: String,
    containing text: String? = nil,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ operation: () async throws -> Void
) async {
    await #expect(sourceLocation: sourceLocation) {
        try await operation()
    } throws: { error in
        guard let error = error as? RecorderError else { return false }
        return error.caseName == caseName && (text.map { error.message.contains($0) } ?? true)
    }
}

/// Whether the process may ignore file permissions, which makes permission-based tests meaningless.
var isRunningAsRoot: Bool { geteuid() == 0 }
