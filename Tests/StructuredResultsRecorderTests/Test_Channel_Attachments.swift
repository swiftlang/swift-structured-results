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

/// A zero-filled buffer, handed to tasks that are known to finish with it before the test does.
private struct LargeBuffer: @unchecked Sendable {
    let pointer: UnsafeMutableRawPointer
    let count: Int

    init(megabytes: Int) {
        count = megabytes << 20
        pointer = calloc(count, 1)!
    }

    var bytes: UnsafeRawBufferPointer { UnsafeRawBufferPointer(start: pointer, count: count) }
    func free() { Foundation.free(pointer) }
}

/// Waits until `path` exists, which for an attachment means a save has started writing it.
private func waitForFile(at path: String) async throws {
    let deadline = Date().addingTimeInterval(30)
    while !FileManager.default.fileExists(atPath: path) {
        try #require(Date() < deadline, "\(path) never appeared")
        try await Task.sleep(for: .milliseconds(1))
    }
}

@Suite struct Test_Channel_Attachments {
    /// Records an `Attachment` event under the channel, returning it.
    private func declare(_ fileName: String, in channel: Channel) throws -> Event {
        let event = Event(parentID: channel.channelID, payload: Attachment(fileName: fileName))
        try channel.record(event: event)
        return event
    }

    // MARK: Saving

    @Test func savesBytesBuffersAndFiles() async throws {
        try await withStartedChannel { channel, path in
            let source = path + "-source.bin"
            defer { try? FileManager.default.removeItem(atPath: source) }
            let contents = Data((0..<600_000).map { UInt8($0 % 251) })
            try contents.write(to: URL(fileURLWithPath: source))

            let fromBytes = try declare("bytes.txt", in: channel)
            let fromBuffer = try declare("buffer.dat", in: channel)
            let fromFile = try declare("file", in: channel)
            try await channel.save(attachmentWithID: fromBytes.id, bytes: Array("hello".utf8))
            let small = UnsafeMutableRawBufferPointer.allocate(byteCount: 3, alignment: 1)
            defer { small.deallocate() }
            small.copyBytes(from: [1, 2, 3])
            try await channel.save(attachmentWithID: fromBuffer.id, buffer: UnsafeRawBufferPointer(small))
            try await channel.save(attachmentWithID: fromFile.id, filePath: source)

            #expect(try String(contentsOfFile: "\(path)/attachments/\(fromBytes.id).txt", encoding: .utf8) == "hello")
            #expect(
                try Data(contentsOf: URL(fileURLWithPath: "\(path)/attachments/\(fromBuffer.id).dat"))
                    == Data([1, 2, 3]))
            #expect(try Data(contentsOf: URL(fileURLWithPath: "\(path)/attachments/\(fromFile.id)")) == contents)

            let finalizations = try readStream(of: channel, in: path).events(ofType: "AttachmentFinalization")
            #expect(finalizations.map(\.parentID) == [fromBytes.id, fromBuffer.id, fromFile.id])
            #expect(finalizations.map { $0.payload["size"] as? Int } == [5, 3, contents.count])
            #expect(finalizations.allSatisfy { $0.payload["discardReason"] == nil })
        }
    }

    @Test func emptyAttachmentsAreSavedWithSizeZero() async throws {
        try await withStartedChannel { channel, path in
            let source = path + "-empty"
            defer { try? FileManager.default.removeItem(atPath: source) }
            try Data().write(to: URL(fileURLWithPath: source))
            let fromBytes = try declare("a", in: channel)
            let fromBuffer = try declare("b", in: channel)
            let fromFile = try declare("c", in: channel)
            try await channel.save(attachmentWithID: fromBytes.id, bytes: [])
            try await channel.save(
                attachmentWithID: fromBuffer.id, buffer: UnsafeRawBufferPointer(start: nil, count: 0))
            try await channel.save(attachmentWithID: fromFile.id, filePath: source)

            let finalizations = try readStream(of: channel, in: path).events(ofType: "AttachmentFinalization")
            #expect(finalizations.map { $0.payload["size"] as? Int } == [0, 0, 0])
            for event in [fromBytes, fromBuffer, fromFile] {
                #expect(FileManager.default.fileExists(atPath: "\(path)/attachments/\(event.id)"))
            }
        }
    }

    @Test(arguments: [
        ("a.log", ".log"), ("a.tar.gz", ".gz"), ("noext", ""), (".gitignore", ""), ("foo.", ""),
        (".a.b", ".b"), ("a..b", ".b"), ("a.b.", ""), (".", ""), ("..", ""), ("", ""), ("name with.sp ace", ".sp ace"),
    ])
    func attachmentFilesAreNamedForTheEventAndTheExtension(_ fileName: String, _ expectedExtension: String) async throws
    {
        try await withStartedChannel { channel, path in
            let event = try declare(fileName, in: channel)
            try await channel.save(attachmentWithID: event.id, bytes: [7])
            #expect(try fileNames(in: path + "/attachments") == [event.id + expectedExtension])
        }
    }

    // MARK: Failures

    /// Checks what a failed save leaves behind: a discard finalization, no size, and the error.
    private func expectDiscarded(
        _ channel: Channel,
        _ path: String,
        attachment: Event,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let last = try #require(try readStream(of: channel, in: path).events.last, sourceLocation: sourceLocation)
        #expect(last.type == "AttachmentFinalization" && last.parentID == attachment.id, sourceLocation: sourceLocation)
        #expect(last.payload["size"] == nil, sourceLocation: sourceLocation)
        #expect(
            (last.payload["discardReason"] as? String)?.hasPrefix("Saving failed") == true,
            sourceLocation: sourceLocation)
    }

    @Test func aMissingSourceFileDiscardsTheAttachment() async throws {
        try await withStartedChannel { channel, path in
            let event = try declare("a.bin", in: channel)
            await expectRecorderError("io") {
                try await channel.save(attachmentWithID: event.id, filePath: path + "-does-not-exist")
            }
            #expect(try fileNames(in: path + "/attachments") == [])
            try expectDiscarded(channel, path, attachment: event)
        }
    }

    @Test func aDirectoryIsNotAnAttachment() async throws {
        try await withStartedChannel { channel, path in
            let directory = path + "-directory"
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try Data("inside".utf8).write(to: URL(fileURLWithPath: directory + "/file"))
            defer { try? FileManager.default.removeItem(atPath: directory) }

            let event = try declare("dir", in: channel)
            await expectRecorderError("io") { try await channel.save(attachmentWithID: event.id, filePath: directory) }
            #expect(try fileNames(in: path + "/attachments") == [])
            try expectDiscarded(channel, path, attachment: event)
        }
    }

    @Test func aFileAlreadyAtTheTargetIsKept() async throws {
        try await withStartedChannel { channel, path in
            let event = try declare("a.txt", in: channel)
            let target = "\(path)/attachments/\(event.id).txt"
            try Data("keep me".utf8).write(to: URL(fileURLWithPath: target))

            await expectRecorderError("io") {
                try await channel.save(attachmentWithID: event.id, bytes: Array("new".utf8))
            }
            #expect(try String(contentsOfFile: target, encoding: .utf8) == "keep me")
            try expectDiscarded(channel, path, attachment: event)
        }
    }

    @Test(.enabled(if: !isRunningAsRoot, "Permissions don't apply to root"))
    func anUnwritableAttachmentsDirectoryDiscardsTheAttachment() async throws {
        try await withStartedChannel { channel, path in
            let directory = path + "/attachments"
            let event = try declare("a.txt", in: channel)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory) }

            await expectRecorderError("io") { try await channel.save(attachmentWithID: event.id, bytes: [1]) }
            #expect(try fileNames(in: directory) == [])
            try expectDiscarded(channel, path, attachment: event)
        }
    }

    @Test func anAttachmentCanOnlyBeSavedOnce() async throws {
        try await withStartedChannel { channel, path in
            let event = try declare("a", in: channel)
            try await channel.save(attachmentWithID: event.id, bytes: [1])

            await expectRecorderError("unknownAttachment") {
                try await channel.save(attachmentWithID: event.id, bytes: [2])
            }
            await expectRecorderError("unknownAttachment") {
                try await channel.save(attachmentWithID: makeSession(), bytes: [2])
            }
            await expectRecorderError("unknownAttachment") {
                try await channel.save(attachmentWithID: "not-a-uuid", bytes: [2])
            }
            #expect(try Data(contentsOf: URL(fileURLWithPath: "\(path)/attachments/\(event.id)")) == Data([1]))
            #expect(try readStream(of: channel, in: path).events(ofType: "AttachmentFinalization").count == 1)
        }
    }

    @Test func racingSavesOfOneAttachmentHaveOneWinner() async throws {
        try await withStartedChannel { channel, path in
            let event = try declare("a", in: channel)
            let outcomes = await withTaskGroup(of: Bool.self) { group in
                for value in 0..<4 {
                    group.addTask {
                        (try? await channel.save(attachmentWithID: event.id, bytes: [UInt8(value)])) != nil
                    }
                }
                return await group.reduce(into: []) { $0.append($1) }
            }
            #expect(outcomes.filter { $0 }.count == 1)
            let finalizations = try readStream(of: channel, in: path).events(ofType: "AttachmentFinalization")
            #expect(finalizations.count == 1 && finalizations.first?.payload["size"] as? Int == 1)
        }
    }

    // MARK: Explicit finalization

    @Test func aProducerCanDiscardAnAttachment() async throws {
        try await withStartedChannel { channel, path in
            let event = try declare("a", in: channel)
            try channel.record(
                event: Event(parentID: event.id, payload: AttachmentFinalization(discardReason: "not kept")))

            // It is finalized, so it can't be finalized or saved again, and finalize leaves it alone.
            expectRecorderError("invalidEvent", containing: "not an unfinalized Attachment") {
                try channel.record(
                    event: Event(parentID: event.id, payload: AttachmentFinalization(discardReason: "again")))
            }
            await expectRecorderError("unknownAttachment") {
                try await channel.save(attachmentWithID: event.id, bytes: [1])
            }
            try await channel.finalize()
            let finalizations = try readStream(of: channel, in: path).events(ofType: "AttachmentFinalization")
            #expect(finalizations.map { $0.payload["discardReason"] as? String } == ["not kept"])
            #expect(try fileNames(in: path + "/attachments") == [])
        }
    }

    @Test func onlySaveCanRecordASavedFinalization() async throws {
        try await withStartedChannel { channel, path in
            let event = try declare("a", in: channel)
            // Producers discard attachments. A size is only recorded by `save`, once the data is written.
            let saved = Event(parentID: event.id, payload: AttachmentFinalization.saved(size: 5))
            expectRecorderError("invalidEvent", containing: "recorded by save") { try channel.record(event: saved) }
            expectRecorderError("invalidEvent", containing: "recorded by save") { try channel.record(events: [saved]) }
            #expect(try readStream(of: channel, in: path).events(ofType: "AttachmentFinalization").isEmpty)
            try await channel.save(attachmentWithID: event.id, bytes: [1])
        }
    }

    @Test func aFinalizationMustBelongToAnAttachment() async throws {
        try await withStartedChannel { channel, _ in
            let span = Event(parentID: channel.channelID, payload: Start())
            try channel.record(event: span)
            let discard = AttachmentFinalization(discardReason: "x")
            for parent in [span.id, channel.channelID, makeSession()] {
                expectRecorderError("invalidEvent") {
                    try channel.record(event: Event(parentID: parent, payload: discard))
                }
            }
        }
    }

    // MARK: File names

    @Test(arguments: ["a/b", "a\\b", "/x", "\\", "..\\x", "../x", "dir/"])
    func rejectsFileNamesWithPathSeparators(_ fileName: String) async throws {
        try await withStartedChannel { channel, path in
            let event = Event(parentID: channel.channelID, payload: Attachment(fileName: fileName))
            expectRecorderError("invalidEvent", containing: "path separator") { try channel.record(event: event) }
            // Also when the attachment is reached through an extension of it.
            let extended = Event(
                parentID: channel.channelID,
                payload: LabeledAttachment(base: Attachment(fileName: fileName), label: "l"))
            expectRecorderError("invalidEvent", containing: "path separator") { try channel.record(event: extended) }

            // A rejected attachment is not pending, so finalize has nothing to discard for it.
            try await channel.finalize()
            #expect(try readStream(of: channel, in: path).events(ofType: "AttachmentFinalization").isEmpty)
        }
    }

    @Test func acceptsExtensionsOfAttachment() async throws {
        try await withStartedChannel { channel, path in
            let event = Event(
                parentID: channel.channelID, payload: LabeledAttachment(base: Attachment(fileName: "a.b.c"), label: "l")
            )
            try channel.record(event: event)
            try await channel.save(attachmentWithID: event.id, bytes: [1])
            #expect(try fileNames(in: path + "/attachments") == [event.id + ".c"])
        }
    }

    @Test func anAttachmentWithoutAFileNameIsRejected() async throws {
        try await withStartedChannel { channel, _ in
            expectRecorderError("invalidEvent", containing: "no fileName") {
                try channel.record(event: Event(parentID: channel.channelID, payload: NamelessAttachment()))
            }
        }
    }

    // MARK: In-flight saves

    @Test func finalizeWaitsForASaveInProgress() async throws {
        try await withStartedChannel { channel, path in
            let event = try declare("big", in: channel)
            let buffer = LargeBuffer(megabytes: 128)
            defer { buffer.free() }
            let saving = Task { try await channel.save(attachmentWithID: event.id, buffer: buffer.bytes) }
            try await waitForFile(at: "\(path)/attachments/\(event.id)")

            // If the save already finished the assertions below still hold, but they prove less.
            try await channel.finalize()
            try await saving.value

            let events = try readStream(of: channel, in: path).events
            #expect(events.map(\.type) == ["Channel", "Attachment", "AttachmentFinalization", "Completion"])
            #expect(events[2].payload["size"] as? Int == buffer.count)
        }
    }

    @Test func aSecondSaveIsRejectedWhileOneIsInProgress() async throws {
        try await withStartedChannel { channel, path in
            let event = try declare("big", in: channel)
            let buffer = LargeBuffer(megabytes: 128)
            defer { buffer.free() }
            let saving = Task { try await channel.save(attachmentWithID: event.id, buffer: buffer.bytes) }
            try await waitForFile(at: "\(path)/attachments/\(event.id)")

            // If the first save already finished, the attachment is finalized, and this fails the same way.
            await expectRecorderError("unknownAttachment") {
                try await channel.save(attachmentWithID: event.id, bytes: [1])
            }
            try await saving.value
            let finalizations = try readStream(of: channel, in: path).events(ofType: "AttachmentFinalization")
            #expect(finalizations.count == 1 && finalizations.first?.payload["size"] as? Int == buffer.count)
        }
    }

    @Test func aFinalizationCannotBeRecordedWhileASaveIsInProgress() async throws {
        try await withStartedChannel { channel, path in
            let event = try declare("big", in: channel)
            let buffer = LargeBuffer(megabytes: 128)
            defer { buffer.free() }
            let saving = Task { try await channel.save(attachmentWithID: event.id, buffer: buffer.bytes) }
            try await waitForFile(at: "\(path)/attachments/\(event.id)")

            // The save's own finalization is the only one that can be recorded for the attachment.
            expectRecorderError("invalidEvent") {
                try channel.record(
                    event: Event(parentID: event.id, payload: AttachmentFinalization(discardReason: "x")))
            }
            try await saving.value
            #expect(try readStream(of: channel, in: path).events(ofType: "AttachmentFinalization").count == 1)
        }
    }
}
