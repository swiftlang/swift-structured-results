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

@Suite struct Test_Channel_Lifecycle {
    @Test func recordsTheChannelEventFirstAndItsCompletionLast() async throws {
        try await withStartedChannel { channel, path in
            let test = Event(parentID: channel.channelID, payload: Start(message: "testLogin"))
            try channel.record(event: test)
            try channel.record(event: Event(parentID: test.id, payload: Completion(outcome: .failed, message: "nope")))
            try await channel.finalize()

            let stream = try readStream(of: channel, in: path)
            #expect(stream.events.map(\.type) == ["Channel", "Start", "Completion", "Completion"])
            #expect(
                stream.events.map(\.parentID) == [
                    stream.header["sessionID"] as? String, channel.channelID, test.id, channel.channelID,
                ])
            let completion = try #require(stream.events.last)
            #expect(completion.payload["outcome"] as? String == "succeeded")
        }
    }

    @Test func theChannelEventDescribesTheProducer() async throws {
        try await withStartedChannel { channel, path in
            let event = try #require(try readStream(of: channel, in: path).events.first)
            #expect(event.id == channel.channelID)
            #expect(event.typeNames == ["Start", "Channel"])
            #expect(event.typeVersions == ["0.1.0", "0.1.0"])
            #expect((event.payload["base"] as? [String: Any])?.isEmpty == true)
            #expect(event.payload["processID"] as? Int == Int(ProcessInfo.processInfo.processIdentifier))
        }
    }

    @Test func startAndFinalizeRecordTheTimesTheyAreGiven() async throws {
        try await withTemporaryDirectory { directory in
            let path = directory + "/artifact"
            let channel = try Channel(sessionID: makeSession(), artifactPath: path)
            try channel.start(startTimestamp: 5, monotonicTime: 6)
            try await channel.finalize(endTimestamp: 7, monotonicTime: 8, outcome: .failed)

            let events = try readStream(of: channel, in: path).events
            #expect(events.map(\.timestamp) == [5, 7])
            #expect(events.map(\.monotonicTime) == [6, 8])
            #expect(events.last?.payload["outcome"] as? String == "failed")
        }
    }

    @Test(arguments: [MonotonicClock.suspending, .continuous])
    func eventsRecordTheReadingFromTheChannelsClock(_ clock: MonotonicClock) async throws {
        let read = clock == .suspending ? Clocks.suspending : Clocks.continuous
        try await withStartedChannel(monotonicClock: clock) { channel, path in
            let before = read()
            let event = Event(parentID: channel.channelID, payload: Start())
            let after = read()
            try channel.record(event: event)

            // On a machine that has slept, the two clocks differ, so this tells them apart.
            let recorded = try #require(try readStream(of: channel, in: path).events.last?.monotonicTime)
            #expect(before <= recorded && recorded <= after)
            // The caller's event is unchanged by recording it.
            #expect(event.monotonicTime == nil)
        }
    }

    @Test func suppliedTimesAreRecordedAsGiven() async throws {
        try await withStartedChannel { channel, path in
            let event = Event(parentID: channel.channelID, timestamp: 42, monotonicTime: 99, payload: Start())
            try channel.record(event: event)
            let recorded = try #require(try readStream(of: channel, in: path).events.last)
            #expect(recorded.timestamp == 42)
            #expect(recorded.monotonicTime == 99)
        }
    }

    @Test func rejectsOperationsInTheWrongState() async throws {
        try await withTemporaryDirectory { directory in
            let path = directory + "/artifact"
            let channel = try Channel(sessionID: makeSession(), artifactPath: path)
            let notYetParented = Event(parentID: channel.channelID, payload: Start())

            expectRecorderError("notStarted") { try channel.record(event: notYetParented) }
            await expectRecorderError("notStarted") { try await channel.finalize() }
            await expectRecorderError("notStarted") {
                try await channel.save(attachmentWithID: makeSession(), bytes: [])
            }
            // The failed finalize changed nothing, and the channel can still be started.
            let before = try Data(contentsOf: URL(fileURLWithPath: eventFile(of: channel, in: path)))
            try channel.start()
            #expect(try Data(contentsOf: URL(fileURLWithPath: eventFile(of: channel, in: path))).starts(with: before))

            expectRecorderError("alreadyStarted") { try channel.start() }
            try await channel.finalize()
            expectRecorderError("finalized") {
                try channel.record(event: Event(parentID: channel.channelID, payload: Start()))
            }
            expectRecorderError("finalized") { try channel.start() }
            await expectRecorderError("finalized") { try await channel.finalize() }
            await expectRecorderError("finalized") {
                try await channel.save(attachmentWithID: makeSession(), bytes: [])
            }
        }
    }

    @Test func onlyOneOfSeveralConcurrentFinalizeCallsFinalizes() async throws {
        try await withStartedChannel { channel, path in
            let span = Event(parentID: channel.channelID, payload: Start())
            try channel.record(event: span)

            let outcomes = await withTaskGroup(of: String.self) { group in
                for _ in 0..<16 {
                    group.addTask {
                        do {
                            try await channel.finalize()
                            return "succeeded"
                        } catch let error as RecorderError {
                            return error.caseName
                        } catch {
                            return "unexpected error: \(error)"
                        }
                    }
                }
                return await group.reduce(into: []) { $0.append($1) }
            }

            // One call finalized the channel, and every other call was refused with `finalized`.
            #expect(outcomes.filter { $0 == "succeeded" }.count == 1)
            #expect(outcomes.filter { $0 == "finalized" }.count == 15)

            // The stream was closed once: the open span was interrupted, and one completion ends it.
            let events = try readStream(of: channel, in: path).events
            #expect(events.map(\.type) == ["Channel", "Start", "Completion", "Completion"])
            #expect(events.map(\.parentID).suffix(2) == [span.id, channel.channelID])
        }
    }

    @Test func finalizeWithNoWorkRecordsOnlyTheCompletion() async throws {
        try await withStartedChannel { channel, path in
            try await channel.finalize(outcome: .interrupted)
            let events = try readStream(of: channel, in: path).events
            #expect(events.map(\.type) == ["Channel", "Completion"])
            #expect(events.last?.payload["outcome"] as? String == "interrupted")
        }
    }

    @Test func finalizeClosesWhatIsLeftOpen() async throws {
        try await withStartedChannel(monotonicClock: .continuous) { channel, path in
            let outer = Event(parentID: channel.channelID, payload: Start())
            let inner = Event(parentID: outer.id, payload: Start())
            let attachment = Event(parentID: inner.id, payload: Attachment(fileName: "x"))
            let other = Event(parentID: inner.id, payload: Attachment(fileName: "y"))
            for event in [outer, inner, attachment, other] { try channel.record(event: event) }
            try await channel.finalize(outcome: .failed)

            let tail = try readStream(of: channel, in: path).events.suffix(5)
            // Attachments are discarded in the order they were declared, then spans are interrupted,
            // innermost first, and the channel's own completion is last.
            #expect(
                tail.map(\.type) == [
                    "AttachmentFinalization", "AttachmentFinalization", "Completion", "Completion", "Completion",
                ])
            #expect(tail.map(\.parentID) == [attachment.id, other.id, inner.id, outer.id, channel.channelID])
            #expect(
                tail.prefix(2).allSatisfy {
                    ($0.payload["discardReason"] as? String) == "The attachment was never saved"
                })
            #expect(tail.dropFirst(2).dropLast().allSatisfy { ($0.payload["outcome"] as? String) == "interrupted" })
            #expect(tail.last?.payload["outcome"] as? String == "failed")
        }
    }

    @Test func finalizeDoesNotCloseWhatIsAlreadyClosed() async throws {
        try await withStartedChannel { channel, path in
            let span = Event(parentID: channel.channelID, payload: Start())
            let saved = Event(parentID: span.id, payload: Attachment(fileName: "saved"))
            let discarded = Event(parentID: span.id, payload: Attachment(fileName: "discarded"))
            for event in [span, saved, discarded] { try channel.record(event: event) }
            try await channel.save(attachmentWithID: saved.id, bytes: [1])
            try channel.record(
                event: Event(parentID: discarded.id, payload: AttachmentFinalization(discardReason: "no")))
            try channel.record(event: Event(parentID: span.id, payload: Completion(outcome: .succeeded)))
            try await channel.finalize()

            let stream = try readStream(of: channel, in: path)
            #expect(stream.events(ofType: "AttachmentFinalization").count == 2)
            #expect(stream.events(ofType: "Completion").count == 2)
        }
    }

    @Test func manyTasksCanRecordToOneChannel() async throws {
        let tasks = 8
        let eventsPerTask = 500
        try await withStartedChannel { channel, path in
            let padding = String(repeating: "x", count: 5_000)
            try await withThrowingTaskGroup(of: Void.self) { group in
                for task in 0..<tasks {
                    group.addTask {
                        for index in 0..<eventsPerTask {
                            let message = "\(task)-\(index) \(padding)"
                            try channel.record(
                                event: Event(parentID: channel.channelID, payload: Note(message: message)))
                        }
                    }
                }
                try await group.waitForAll()
            }
            try await channel.finalize()

            // Every line is whole, and none was lost or interleaved with another.
            let events = try readStream(of: channel, in: path).events
            #expect(events.count == tasks * eventsPerTask + 2)
            #expect(Set(events.map(\.id)).count == events.count)
            #expect(events.first?.type == "Channel")
            #expect(events.last?.type == "Completion" && events.last?.parentID == channel.channelID)
            let messages = Set(
                events.compactMap { $0.payload["message"] as? String }.map { String($0.prefix { $0 != " " }) })
            #expect(messages.count == tasks * eventsPerTask)
        }
    }
}
