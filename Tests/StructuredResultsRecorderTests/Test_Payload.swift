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

// The extension chain from the proposal's Payload Extension section.
struct ExampleIssue: Payload {
    static let payloadTypeName = "com.example.Issue"
    static let version: String? = nil
    var message: String
}

struct TaggedIssue: Payload<ExampleIssue> {
    static let payloadTypeName = "com.example.TaggedIssue"
    static let version: String? = "1.0.0"
    var base: ExampleIssue
    var tags: [String]
}

struct ContextualIssue: Payload<TaggedIssue> {
    static let payloadTypeName = "com.example.ContextualIssue"
    static let version: String? = nil
    var base: TaggedIssue
    var environment: [String: String]
}

/// Payloads whose chain of `Base` types never reaches `RootPayload`.
struct SelfExtending: Payload {
    typealias Base = SelfExtending
    static let payloadTypeName = "com.example.SelfExtending"
    static let version: String? = nil
    var base: SelfExtending { self }
}

struct CycleA: Payload {
    typealias Base = CycleB
    static let payloadTypeName = "com.example.CycleA"
    static let version: String? = nil
    var base: CycleB { CycleB() }
}

struct CycleB: Payload {
    typealias Base = CycleA
    static let payloadTypeName = "com.example.CycleB"
    static let version: String? = nil
    var base: CycleA { CycleA() }
}

@Suite struct Test_Payload {
    @Test func theRootPayloadHasNoComponentsAndExtendsItself() {
        #expect(RootPayload.payloadType.components.isEmpty)
        #expect(ExampleIssue(message: "m").base is RootPayload)
        #expect(TaggedIssue(base: ExampleIssue(message: "m"), tags: []).base.base is RootPayload)
    }

    @Test func aCycleOfBaseTypesHasNoPayloadType() {
        #expect(SelfExtending.resolvedPayloadType == nil)
        #expect(CycleA.resolvedPayloadType == nil)
        #expect(CycleB.resolvedPayloadType == nil)
        #expect(
            ContextualIssue.resolvedPayloadType?.components.map(\.name) == [
                "com.example.Issue", "com.example.TaggedIssue", "com.example.ContextualIssue",
            ])
    }

    @Test func aPayloadTypeIsTheChainOfExtensions() throws {
        #expect(Start.payloadType.components.map(\.name) == ["Start"])
        #expect(ChannelPayload.payloadType.components.map(\.name) == ["Start", "Channel"])
        #expect(
            ContextualIssue.payloadType.components.map(\.name) == [
                "com.example.Issue", "com.example.TaggedIssue", "com.example.ContextualIssue",
            ])
        #expect(
            try json(TaggedIssue.payloadType)
                == #"[{"name":"com.example.Issue"},{"name":"com.example.TaggedIssue","version":"1.0.0"}]"#)
    }

    @Test func aPayloadTypeIsTheSameWhateverTheStaticTypeOfThePayload() {
        // Read through `any Payload`, as `Event` does, not through the concrete type.
        let payload: any Payload = ContextualIssue(
            base: TaggedIssue(base: ExampleIssue(message: "m"), tags: []),
            environment: [:]
        )
        let expected = ["com.example.Issue", "com.example.TaggedIssue", "com.example.ContextualIssue"]
        #expect(type(of: payload).payloadType.components.map(\.name) == expected)
        #expect(Event(parentID: makeSession(), payload: payload).payloadType.components.map(\.name) == expected)
        let plain: any Payload = ExampleIssue(message: "m")
        #expect(type(of: plain).payloadType.components.map(\.name) == ["com.example.Issue"])
    }

    @Test func aPayloadTypeEncodesAsABareArrayAndRoundTrips() throws {
        let type = ContextualIssue.payloadType
        let decoded = try JSONDecoder().decode(PayloadType.self, from: Data(json(type).utf8))
        #expect(decoded == type)
        #expect(decoded.components.map(\.version) == [nil, "1.0.0", nil])
    }

    @Test func extensionsNestTheirBaseOnePerLayer() throws {
        let issue = ContextualIssue(
            base: TaggedIssue(base: ExampleIssue(message: "m"), tags: ["lint"]),
            environment: ["CONFIGURATION": "debug"]
        )
        let object = try #require(JSONSerialization.jsonObject(with: Data(json(issue).utf8)) as? [String: Any])
        #expect(object["environment"] as? [String: String] == ["CONFIGURATION": "debug"])
        let tagged = try #require(object["base"] as? [String: Any])
        #expect(tagged["tags"] as? [String] == ["lint"])
        #expect((tagged["base"] as? [String: Any])?["message"] as? String == "m")
    }

    @Test func eventsEncodeTheirEnvelopeAndTypeChain() throws {
        let event = Event(
            id: "b026ad51-ecc0-419d-a3d1-8f81f78e986f",
            parentID: "3a594587-86c6-426f-86cc-24c3a95d3e0c",
            timestamp: 1,
            monotonicTime: 2,
            payload: TaggedIssue(base: ExampleIssue(message: "m"), tags: ["a"])
        )
        let object = try #require(JSONSerialization.jsonObject(with: Data(json(event).utf8)) as? [String: Any])
        #expect(Set(object.keys) == ["id", "parentID", "timestamp", "monotonicTime", "payloadType", "payload"])
        #expect(object["timestamp"] as? Double == 1 && object["monotonicTime"] as? Double == 2)
        #expect((object["payloadType"] as? [[String: Any]])?.count == 2)
    }

    @Test func optionalValuesAreOmitted() throws {
        #expect(try json(Start()) == "{}")
        #expect(try json(Start(message: "m")) == #"{"message":"m"}"#)
        #expect(try json(Completion(outcome: .succeeded)) == #"{"outcome":"succeeded"}"#)
        #expect(try json(Completion(outcome: .failed, message: "no")) == #"{"message":"no","outcome":"failed"}"#)
        #expect(try json(ChannelPayload()) == #"{"base":{}}"#)
        #expect(try json(ChannelPayload(processID: 7)) == #"{"base":{},"processID":7}"#)
        #expect(try json(AttachmentFinalization.saved(size: 0)) == #"{"size":0}"#)
        #expect(try json(AttachmentFinalization(discardReason: "x")) == #"{"discardReason":"x"}"#)
    }

    @Test func anAttachmentFinalizationIsSavedOrDiscardedAndNothingElse() throws {
        func decode(_ text: String) throws -> AttachmentFinalization {
            try JSONDecoder().decode(AttachmentFinalization.self, from: Data(text.utf8))
        }
        guard case .saved(let size) = try decode(#"{"size":12}"#), size == 12 else {
            Issue.record("a size should decode as a saved finalization")
            return
        }
        guard case .discarded(let reason) = try decode(#"{"discardReason":"why"}"#), reason == "why" else {
            Issue.record("a discard reason should decode as a discarded finalization")
            return
        }
        for invalid in ["{}", #"{"size":1,"discardReason":"x"}"#, #"{"size":"1"}"#, #"{"discardReason":3}"#, "[]"] {
            #expect(throws: DecodingError.self, "\(invalid)") { try decode(invalid) }
        }
        // Zero is a size, not the absence of one.
        guard case .saved(let empty) = try decode(#"{"size":0}"#), empty == 0 else {
            Issue.record("a size of 0 should decode as a saved finalization")
            return
        }
    }

    @Test(arguments: [(Outcome.succeeded, "succeeded"), (.failed, "failed"), (.interrupted, "interrupted")])
    func outcomesEncodeAsTheirNames(_ outcome: Outcome, _ name: String) throws {
        #expect(try json(outcome) == "\"\(name)\"")
    }

    @Test func eventsWithoutSuppliedTimesCaptureThemAtCreation() {
        let before = Clocks.wallClock()
        let event = Event(parentID: makeSession(), payload: Start())
        let after = Clocks.wallClock()
        #expect(event.timestamp.map { before <= $0 && $0 <= after } == true)
        #expect(event.monotonicTime == nil, "the monotonic reading is chosen when the channel records the event")
    }
}
