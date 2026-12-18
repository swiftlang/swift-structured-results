//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for Swift project authors
//

import JSONSchema
import Testing

/// Documents the schemas must reject, each with where in the document the problem is.
@Suite struct Test_InvalidDocuments {
    private static let id = "5e551011-4455-4677-8899-aabbccddeeff"
    private static let parent = "3a594587-86c6-426f-86cc-24c3a95d3e0c"

    private static func event(
        type: String = #"[{"name":"Start","version":"0.1.0"}]"#, payload: String = #"{"message":"m"}"#,
        extra: String = ""
    ) -> String {
        #"{"id":"\#(id)","parentID":"\#(parent)","payloadType":\#(type),"payload":\#(payload)\#(extra)}"#
    }

    private static func exactly(_ name: String, payload: String) -> String {
        event(type: #"[{"name":"\#(name)"}]"#, payload: payload)
    }

    @Test func aValidEventIsAccepted() throws {
        let problems = try Schemas.problems(inEvent: Self.event())
        #expect(problems.isEmpty, "\(problems)")
    }

    @Test(arguments: [
        ("uppercase id", event().replacingOccurrences(of: id, with: id.uppercased()), "/id"),
        ("id that isn't a UUID", event().replacingOccurrences(of: id, with: "not-a-uuid"), "/id"),
        ("no parentID", #"{"id":"\#(id)","payloadType":[{"name":"Start"}],"payload":{}}"#, ""),
        ("unknown event field", event(extra: #","extra":1"#), ""),
        ("no payloadType", #"{"id":"\#(id)","parentID":"\#(parent)","payload":{}}"#, ""),
        ("empty payloadType", event(type: "[]"), "/payloadType"),
        ("payloadType component without a name", event(type: #"[{"version":"1"}]"#), "/payloadType"),
        ("payloadType that isn't an array", event(type: #"{"name":"Start"}"#), "/payloadType"),
        ("payload that isn't an object", event(payload: "[]"), "/payload"),
        ("timestamp that isn't a number", event(extra: #","timestamp":"now""#), "/timestamp"),
        ("Start with a bad message", exactly("Start", payload: #"{"message":3}"#), "/payload"),
        ("Completion without an outcome", exactly("Completion", payload: "{}"), "/payload"),
        ("Completion with an unknown outcome", exactly("Completion", payload: #"{"outcome":"skipped"}"#), "/payload"),
        (
            "Channel without a base",
            event(type: #"[{"name":"Start"},{"name":"Channel"}]"#, payload: #"{"processID":1}"#), "/payload"
        ),
        (
            "Channel with a fractional process id",
            event(type: #"[{"name":"Start"},{"name":"Channel"}]"#, payload: #"{"base":{},"processID":1.5}"#), "/payload"
        ),
        ("Attachment with a path separator", exactly("Attachment", payload: #"{"fileName":"a/b"}"#), "/payload"),
        ("Attachment with a backslash", exactly("Attachment", payload: #"{"fileName":"a\\b"}"#), "/payload"),
        ("Attachment without a file name", exactly("Attachment", payload: "{}"), "/payload"),
        (
            "finalization with both a size and a reason",
            exactly("AttachmentFinalization", payload: #"{"size":1,"discardReason":"x"}"#), "/payload"
        ),
        ("finalization with neither", exactly("AttachmentFinalization", payload: "{}"), "/payload"),
        ("finalization with a negative size", exactly("AttachmentFinalization", payload: #"{"size":-1}"#), "/payload"),
    ])
    func rejectsAnInvalidEvent(_ label: String, _ document: String, _ location: String) throws {
        let problems = try Schemas.problems(inEvent: document)
        #expect(!problems.isEmpty, "\(label) was accepted")
        #expect(
            problems.contains { $0.location.hasPrefix(location) },
            "\(label): no problem at \(location.isEmpty ? "the document" : location) in \(problems)"
        )
    }

    @Test(arguments: [
        (
            "a vendor payload",
            event(type: #"[{"name":"com.example.X","version":"1.0.0"}]"#, payload: #"{"anything":[1,2]}"#)
        ),
        (
            "an extension of Start",
            event(type: #"[{"name":"Start"},{"name":"com.example.T"}]"#, payload: #"{"base":{},"budget":2}"#)
        ),
        ("an event with only a timestamp", event(extra: #","timestamp":1.5"#)),
        ("an event with both clocks", event(extra: #","timestamp":1.5,"monotonicTime":0.25"#)),
        ("an empty attachment", exactly("AttachmentFinalization", payload: #"{"size":0}"#)),
        ("a discarded attachment", exactly("AttachmentFinalization", payload: #"{"discardReason":"why"}"#)),
        // The predefined payloads are chosen by type, not by shape, so a payload of a vendor's own type
        // is free to have the same properties as one of them.
        (
            "a vendor payload shaped like Completion",
            event(type: #"[{"name":"com.example.Done"}]"#, payload: #"{"outcome":"skipped","message":3}"#)
        ),
        (
            "a vendor payload shaped like an attachment finalization",
            event(type: #"[{"name":"com.example.Upload"}]"#, payload: #"{"size":1,"discardReason":"both"}"#)
        ),
        (
            "an extension of Completion",
            event(
                type: #"[{"name":"Completion"},{"name":"com.example.Timed"}]"#,
                payload: #"{"base":{"outcome":"succeeded"},"seconds":2}"#)
        ),
        ("a file name that is a dotfile", exactly("Attachment", payload: #"{"fileName":".gitignore"}"#)),
    ])
    func acceptsAValidEvent(_ label: String, _ document: String) throws {
        let problems = try Schemas.problems(inEvent: document)
        #expect(problems.isEmpty, "\(label): \(problems)")
    }

    @Test(arguments: [
        ("a version that isn't SemVer", #"{"ssrStreamVersion":"1.0","sessionID":"\#(id)","channelID":"\#(id)"}"#),
        ("no channelID", #"{"ssrStreamVersion":"0.1.0","sessionID":"\#(id)"}"#),
        (
            "an uppercase session",
            #"{"ssrStreamVersion":"0.1.0","sessionID":"\#(id.uppercased())","channelID":"\#(id)"}"#
        ),
        ("an unknown field", #"{"ssrStreamVersion":"0.1.0","sessionID":"\#(id)","channelID":"\#(id)","extra":1}"#),
    ])
    func rejectsAnInvalidHeader(_ label: String, _ document: String) throws {
        #expect(try !Schemas.header().validate(document).valid, "\(label) was accepted")
    }

    @Test(arguments: [
        ("duplicate sessions", #"{"version":"0.1.0","sessions":["\#(id)","\#(id)"]}"#),
        ("no sessions", #"{"version":"0.1.0","sessions":[]}"#),
        ("a pre-release layout version", #"{"version":"0.1.0-beta","sessions":["\#(id)"]}"#),
        ("a layout version with two parts", #"{"version":"0.1","sessions":["\#(id)"]}"#),
        ("a session that isn't a UUID", #"{"version":"0.1.0","sessions":["x"]}"#),
        ("no version", #"{"sessions":["\#(id)"]}"#),
        ("an unknown field", #"{"version":"0.1.0","sessions":["\#(id)"],"extra":1}"#),
    ])
    func rejectsAnInvalidManifest(_ label: String, _ document: String) throws {
        #expect(try !Schemas.manifest().validate(document).valid, "\(label) was accepted")
    }

    @Test func acceptsAManifestAndAHeader() throws {
        #expect(try Schemas.manifest().validate(#"{"version":"0.1.0","sessions":["\#(Self.id)"]}"#).valid)
        #expect(
            try Schemas.header().validate(
                #"{"ssrStreamVersion":"0.1.0-rc.1+build.5","sessionID":"\#(Self.id)","channelID":"\#(Self.id)"}"#
            ).valid)
    }

    @Test(arguments: [
        ("an object", "{}", true), ("an object with properties", #"{"a":[1]}"#, true),
        ("an array", "[]", false), ("a string", #""s""#, false), ("a number", "1", false), ("null", "null", false),
    ])
    func aPayloadIsAnObject(_ label: String, _ document: String, _ valid: Bool) throws {
        #expect(
            try Schemas.compileDefinition("Payload", in: "event.schema.json").validate(document).valid == valid,
            "\(label)")
    }

    @Test(arguments: [
        ("a base and properties of its own", #"{"base":{},"budget":2}"#, true),
        ("only a base", #"{"base":{"message":"m"}}"#, true),
        ("extensions nested", #"{"base":{"base":{"a":1},"b":2},"c":3}"#, true),
        ("no base", #"{"budget":2}"#, false),
        ("a base that isn't an object", #"{"base":1}"#, false),
        ("not an object", "[]", false),
    ])
    func anExtendedPayloadNestsItsBase(_ label: String, _ document: String, _ valid: Bool) throws {
        #expect(
            try Schemas.compileDefinition("ExtendedPayload", in: "event.schema.json").validate(document).valid == valid,
            "\(label)")
    }
}
