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

@Suite struct Test_Channel_Init {
    @Test func writesOnlyTheHeaderAndTheManifest() async throws {
        try await withTemporaryDirectory { directory in
            let path = directory + "/artifact"
            let session = makeSession()
            let channelID = makeSession()
            let channel = try Channel(sessionID: session, channelID: channelID, artifactPath: path)
            #expect(channel.channelID == channelID)

            let header = #"{"channelID":"\#(channelID)","sessionID":"\#(session)","ssrStreamVersion":"0.1.0"}"# + "\n"
            #expect(try String(contentsOfFile: "\(path)/\(channelID).jsonl", encoding: .utf8) == header)
            #expect(try fileNames(in: path) == ["attachments", "\(channelID).jsonl", "ssr.json"].sorted())
            #expect(try fileNames(in: path + "/attachments") == [])
        }
    }

    @Test func generatesAChannelIDWhenNoneIsGiven() async throws {
        try await withTemporaryDirectory { directory in
            let channel = try Channel(sessionID: makeSession(), artifactPath: directory + "/artifact")
            #expect(Identifiers.isCanonicalUUID(channel.channelID))
        }
    }

    @Test(arguments: [
        ("uppercase", "5E551011-4455-4677-8899-AABBCCDDEEFF"),
        ("too short", "5e551011-4455-4677-8899-aabbccddeef"),
        ("too long", "5e551011-4455-4677-8899-aabbccddeefff"),
        ("not hex", "5e551011-4455-4677-8899-aabbccddeegg"),
        ("no dashes", "5e55101144554677 8899aabbccddeeff00"),
        ("empty", ""),
    ])
    func rejectsInvalidIdentifiers(_ label: String, _ invalid: String) async throws {
        try await withTemporaryDirectory { directory in
            let path = directory + "/artifact"
            expectRecorderError("invalidIdentifier") { _ = try Channel(sessionID: invalid, artifactPath: path) }
            expectRecorderError("invalidIdentifier") {
                _ = try Channel(sessionID: makeSession(), channelID: invalid, artifactPath: path)
            }
            expectRecorderError("invalidIdentifier") {
                _ = try Channel(sessionID: makeSession(), parentID: invalid, artifactPath: path)
            }
            // Nothing is created for a channel that can't be initialized.
            #expect(!FileManager.default.fileExists(atPath: path), "\(label)")
        }
    }

    @Test func rejectsAnEmptyArtifactPath() {
        expectRecorderError("invalidArtifact", containing: "empty") {
            _ = try Channel(sessionID: makeSession(), artifactPath: "")
        }
    }

    @Test func reportsAnArtifactPathThatIsAFile() async throws {
        try await withTemporaryDirectory { directory in
            let path = directory + "/file"
            try Data("not a directory".utf8).write(to: URL(fileURLWithPath: path))
            expectRecorderError("io") { _ = try Channel(sessionID: makeSession(), artifactPath: path) }
            #expect(try String(contentsOfFile: path, encoding: .utf8) == "not a directory")
        }
    }

    @Test func refusesToReuseAChannelID() async throws {
        try await withTemporaryDirectory { directory in
            let path = directory + "/artifact"
            let session = makeSession()
            let id = makeSession()
            _ = try Channel(sessionID: session, channelID: id, artifactPath: path)
            let before = try Data(contentsOf: URL(fileURLWithPath: "\(path)/\(id).jsonl"))

            expectRecorderError("io") { _ = try Channel(sessionID: session, channelID: id, artifactPath: path) }
            #expect(try Data(contentsOf: URL(fileURLWithPath: "\(path)/\(id).jsonl")) == before)
        }
    }

    @Test func parentIDIsTheParentOfTheChannelEvent() async throws {
        try await withTemporaryDirectory { directory in
            let path = directory + "/artifact"
            let session = makeSession()
            let parent = makeSession()
            let nested = try Channel(sessionID: session, parentID: parent, artifactPath: path)
            try nested.start()
            let topLevel = try Channel(sessionID: session, artifactPath: path)
            try topLevel.start()

            let nestedStream = try readStream(of: nested, in: path)
            #expect(nestedStream.header["sessionID"] as? String == session)
            #expect(nestedStream.events.first?.parentID == parent)
            #expect(try readStream(of: topLevel, in: path).events.first?.parentID == session)
            try await nested.finalize()
            try await topLevel.finalize()
        }
    }

    @Test func aChannelThatIsNeverStartedCanBeDropped() async throws {
        try await withTemporaryDirectory { directory in
            let path = directory + "/artifact"
            let channelID: String
            do {
                let channel = try Channel(sessionID: makeSession(), artifactPath: path)
                channelID = channel.channelID
            }
            // The stream is just the header, which is a valid unfinished stream.
            let text = try String(contentsOfFile: "\(path)/\(channelID).jsonl", encoding: .utf8)
            #expect(text.split(separator: "\n").count == 1)
        }
    }

    @Test(arguments: ["artifact/", "artifact with spaces", "artïfact-日本語", "a/b/c/artifact"])
    func handlesUnusualArtifactPaths(_ name: String) async throws {
        try await withTemporaryDirectory { directory in
            let path = directory + "/" + name
            let channel = try Channel(sessionID: makeSession(), artifactPath: path)
            try channel.start()
            let attachment = Event(parentID: channel.channelID, payload: Attachment(fileName: "a.txt"))
            try channel.record(event: attachment)
            try await channel.save(attachmentWithID: attachment.id, bytes: Array("x".utf8))
            try await channel.finalize()

            let stream = try readStream(of: channel, in: path)
            #expect(stream.events.map(\.type) == ["Channel", "Attachment", "AttachmentFinalization", "Completion"])
            #expect(FileManager.default.fileExists(atPath: "\(path)/attachments/\(attachment.id).txt"))
        }
    }
}
