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

/// A payload that extends `Attachment`, to check that rules about attachments hold for extensions too.
struct LabeledAttachment: Payload<Attachment> {
    static let payloadTypeName = "com.example.LabeledAttachment"
    static let version: String? = nil
    var base: Attachment
    var label: String
}

/// Claims to be an `Attachment` without having its `fileName`.
struct NamelessAttachment: Payload {
    static let payloadTypeName = "Attachment"
    static let version: String? = nil
}

@Suite struct Test_Channel_Recording {
    @Test func rejectsDuplicateIDs() async throws {
        try await withStartedChannel { channel, _ in
            let span = Event(parentID: channel.channelID, payload: Start())
            try channel.record(event: span)
            let note = Event(parentID: span.id, payload: Note(message: "x"))
            try channel.record(event: note)

            // Of a span, of an instant event, and of the channel itself.
            for id in [span.id, note.id, channel.channelID] {
                expectRecorderError("invalidEvent", containing: "duplicate") {
                    try channel.record(event: Event(id: id, parentID: span.id, payload: Note(message: "again")))
                }
            }
            // Recording the same event twice is a duplicate too.
            expectRecorderError("invalidEvent", containing: "duplicate") { try channel.record(event: note) }
        }
    }

    @Test func rejectsPayloadsThatExtendThemselves() async throws {
        try await withStartedChannel { channel, _ in
            let payloads: [any Payload] = [SelfExtending(), CycleA(), CycleB()]
            for payload in payloads {
                expectRecorderError("invalidEvent", containing: "extends itself") {
                    try channel.record(event: Event(parentID: channel.channelID, payload: payload))
                }
            }
            // In a batch, the error says which event, and none of the batch is recorded.
            let first = Event(parentID: channel.channelID, payload: Note(message: "fine"))
            expectRecorderError("invalidEvent", containing: "events[1]: ") {
                try channel.record(events: [
                    first,
                    Event(parentID: channel.channelID, payload: CycleA()),
                ])
            }
            expectRecorderError("invalidEvent", containing: "unknown parent") {
                try channel.record(event: Event(parentID: first.id, payload: Note(message: "child")))
            }
        }
    }

    @Test func rejectsTheRootPayload() async throws {
        try await withStartedChannel { channel, _ in
            expectRecorderError("invalidEvent", containing: "RootPayload") {
                try channel.record(event: Event(parentID: channel.channelID, payload: RootPayload()))
            }
            expectRecorderError("invalidEvent", containing: "events[1]: ") {
                try channel.record(events: [
                    Event(parentID: channel.channelID, payload: Note(message: "fine")),
                    Event(parentID: channel.channelID, payload: RootPayload()),
                ])
            }
        }
    }

    @Test func rejectsParentsThatAreNotInTheStream() async throws {
        try await withStartedChannel { channel, _ in
            // The session, an event from another stream, and an event that was never recorded.
            let session = makeSession()
            let unrecorded = Event(parentID: channel.channelID, payload: Start())
            for parent in [session, makeSession(), unrecorded.id] {
                expectRecorderError("invalidEvent", containing: "unknown parent") {
                    try channel.record(event: Event(parentID: parent, payload: Note(message: "x")))
                }
            }
        }
    }

    @Test func aRejectedEventChangesNothing() async throws {
        try await withStartedChannel { channel, path in
            let rejected = Event(parentID: makeSession(), payload: Start())
            expectRecorderError("invalidEvent") { try channel.record(event: rejected) }
            #expect(try readStream(of: channel, in: path).events.count == 1)

            // Its id is still free, and it didn't become a span that finalize would close.
            try channel.record(event: Event(id: rejected.id, parentID: channel.channelID, payload: Note(message: "ok")))
            try await channel.finalize()
            #expect(
                try readStream(of: channel, in: path).events.map(\.type) == [
                    "Channel", Note.payloadTypeName, "Completion",
                ])
        }
    }

    @Test func aCompletedSpanCanStillBeAParent() async throws {
        try await withStartedChannel { channel, path in
            let span = Event(parentID: channel.channelID, payload: Start())
            try channel.record(event: span)
            try channel.record(event: Event(parentID: span.id, payload: Completion(outcome: .succeeded)))
            try channel.record(event: Event(parentID: span.id, payload: Note(message: "late")))
            #expect(try readStream(of: channel, in: path).events.last?.parentID == span.id)
        }
    }

    @Test func aCompletionMustCloseAnOpenSpan() async throws {
        try await withStartedChannel { channel, _ in
            let span = Event(parentID: channel.channelID, payload: Start())
            let note = Event(parentID: span.id, payload: Note(message: "x"))
            try channel.record(event: span)
            try channel.record(event: note)
            try channel.record(event: Event(parentID: span.id, payload: Completion(outcome: .succeeded)))

            // A second completion, one for an event that isn't a span, and the channel's own.
            for parent in [span.id, note.id, channel.channelID] {
                expectRecorderError("invalidEvent", containing: "not an open span") {
                    try channel.record(event: Event(parentID: parent, payload: Completion(outcome: .failed)))
                }
            }
        }
    }

    @Test func aChannelEventCanOnlyBeRecordedByStart() async throws {
        try await withStartedChannel { channel, _ in
            let event = Event(parentID: channel.channelID, payload: ChannelPayload())
            expectRecorderError("invalidEvent", containing: "start()") { try channel.record(event: event) }
        }
    }

    @Test func rejectsIdentifiersThatAreNotLowercaseUUIDs() async throws {
        try await withStartedChannel { channel, _ in
            let upper = Identifiers.makeUUID().uppercased()
            expectRecorderError("invalidIdentifier") {
                try channel.record(event: Event(id: upper, parentID: channel.channelID, payload: Note(message: "x")))
            }
            expectRecorderError("invalidIdentifier") {
                try channel.record(event: Event(parentID: "not-a-uuid", payload: Note(message: "x")))
            }
        }
    }

    @Test func extendedPayloadsAreRecordedWithTheirChainOfTypes() async throws {
        try await withStartedChannel { channel, path in
            let event = Event(
                parentID: channel.channelID, payload: TaggedIssue(base: ExampleIssue(message: "m"), tags: ["a"]))
            try channel.record(event: event)
            let recorded = try #require(try readStream(of: channel, in: path).events.last)
            #expect(recorded.typeNames == ["com.example.Issue", "com.example.TaggedIssue"])
            #expect(recorded.typeVersions == [nil, "1.0.0"])
            #expect((recorded.payload["base"] as? [String: Any])?["message"] as? String == "m")
            #expect(recorded.payload["tags"] as? [String] == ["a"])
        }
    }

    // MARK: Batches

    @Test func aBatchIsRecordedInOrderWithItsEventsAsParentsOfEachOther() async throws {
        try await withStartedChannel { channel, path in
            let span = Event(parentID: channel.channelID, payload: Start())
            let note = Event(parentID: span.id, payload: Note(message: "inside"))
            let done = Event(parentID: span.id, payload: Completion(outcome: .succeeded))
            let attachment = Event(parentID: span.id, payload: Attachment(fileName: "a"))
            let discard = Event(parentID: attachment.id, payload: AttachmentFinalization(discardReason: "no"))
            try channel.record(events: [span, note, attachment, discard, done])

            let events = try readStream(of: channel, in: path).events
            #expect(events.map(\.id) == [channel.channelID, span.id, note.id, attachment.id, discard.id, done.id])
            // The bookkeeping knows what the batch did: the attachment is finalized, and nothing is left for
            // finalize to close, so the only event it adds is the channel's own completion.
            await expectRecorderError("unknownAttachment") {
                try await channel.save(attachmentWithID: attachment.id, bytes: [])
            }
            try await channel.finalize()
            let stream = try readStream(of: channel, in: path)
            #expect(stream.events.count == 7)
            #expect(stream.events.last?.parentID == channel.channelID)
        }
    }

    @Test func aBatchCanLeaveSpansOpenForFinalizeToClose() async throws {
        try await withStartedChannel { channel, path in
            let outer = Event(parentID: channel.channelID, payload: Start())
            let inner = Event(parentID: outer.id, payload: Start())
            try channel.record(events: [outer, inner])
            try await channel.finalize()
            let tail = try readStream(of: channel, in: path).events.suffix(3)
            #expect(tail.map(\.parentID) == [inner.id, outer.id, channel.channelID])
        }
    }

    @Test func anEmptyBatchRecordsNothing() async throws {
        try await withStartedChannel { channel, path in
            let before = try Data(contentsOf: URL(fileURLWithPath: eventFile(of: channel, in: path)))
            try channel.record(events: [])
            #expect(try Data(contentsOf: URL(fileURLWithPath: eventFile(of: channel, in: path))) == before)
        }
        try await withTemporaryDirectory { directory in
            let channel = try Channel(sessionID: makeSession(), artifactPath: directory + "/artifact")
            expectRecorderError("notStarted") { try channel.record(events: []) }
        }
    }

    @Test func aRejectedBatchRecordsNothingAndSaysWhichEventWasRejected() async throws {
        try await withStartedChannel { channel, path in
            let first = Event(parentID: channel.channelID, payload: Start())
            let second = Event(parentID: first.id, payload: Note(message: "ok"))
            let rejected = Event(parentID: makeSession(), payload: Note(message: "unknown parent"))
            expectRecorderError("invalidEvent", containing: "events[2]: unknown parent") {
                try channel.record(events: [first, second, rejected])
            }
            #expect(try readStream(of: channel, in: path).events.count == 1, "only the Channel event")

            // The earlier events' ids are still free, and the span they opened wasn't left open.
            try channel.record(events: [first, second])
            try await channel.finalize()
            #expect(
                try readStream(of: channel, in: path).events.map(\.type) == [
                    "Channel", "Start", Note.payloadTypeName, "Completion", "Completion",
                ])
        }
    }

    @Test func aBatchIsCheckedAgainstTheEventsBeforeItInTheBatch() async throws {
        try await withStartedChannel { channel, _ in
            let span = Event(parentID: channel.channelID, payload: Start())
            let child = Event(parentID: span.id, payload: Note(message: "x"))
            // A child before its parent.
            expectRecorderError("invalidEvent", containing: "events[0]: unknown parent") {
                try channel.record(events: [child, span])
            }
            // The same id twice.
            let twin = Event(id: child.id, parentID: span.id, payload: Note(message: "y"))
            expectRecorderError("invalidEvent", containing: "events[2]: duplicate") {
                try channel.record(events: [span, child, twin])
            }
            // A second completion of one span.
            let close = Event(parentID: span.id, payload: Completion(outcome: .succeeded))
            let closeAgain = Event(parentID: span.id, payload: Completion(outcome: .failed))
            expectRecorderError("invalidEvent", containing: "events[2]: Completion's parent") {
                try channel.record(events: [span, close, closeAgain])
            }
            // A finalization of an attachment that the batch already finalized.
            let attachment = Event(parentID: channel.channelID, payload: Attachment(fileName: "a"))
            let discard = Event(parentID: attachment.id, payload: AttachmentFinalization(discardReason: "1"))
            let discardAgain = Event(parentID: attachment.id, payload: AttachmentFinalization(discardReason: "2"))
            expectRecorderError("invalidEvent", containing: "events[2]: AttachmentFinalization") {
                try channel.record(events: [attachment, discard, discardAgain])
            }
        }
    }

    @Test func aBatchWithABadIdentifierIsRejectedWhole() async throws {
        try await withStartedChannel { channel, path in
            let good = Event(parentID: channel.channelID, payload: Note(message: "ok"))
            let bad = Event(id: "NOT-A-UUID", parentID: channel.channelID, payload: Note(message: "bad"))
            expectRecorderError("invalidIdentifier") { try channel.record(events: [good, bad]) }
            let stream = try readStream(of: channel, in: path)
            #expect(stream.events.count == 1)
        }
    }

    @Test func batchesFromDifferentTasksAreNotInterleaved() async throws {
        let tasks = 8
        let batches = 50
        let size = 10
        try await withStartedChannel { channel, path in
            try await withThrowingTaskGroup(of: Void.self) { group in
                for task in 0..<tasks {
                    group.addTask {
                        for batch in 0..<batches {
                            let events = (0..<size).map { index in
                                Event(parentID: channel.channelID, payload: Note(message: "\(task)-\(batch)-\(index)"))
                            }
                            try channel.record(events: events)
                        }
                    }
                }
                try await group.waitForAll()
            }
            try await channel.finalize()

            // Each batch is a contiguous run of its own events, in order.
            let tags = try readStream(of: channel, in: path).events.compactMap { $0.payload["message"] as? String }
            #expect(tags.count == tasks * batches * size)
            for start in stride(from: 0, to: tags.count, by: size) {
                let run = tags[start..<start + size].map { $0.split(separator: "-").map(String.init) }
                #expect(Set(run.map { $0[0] + "-" + $0[1] }).count == 1, "a batch was split")
                #expect(run.map { $0[2] } == (0..<size).map(String.init), "a batch was reordered")
            }
        }
    }
}
