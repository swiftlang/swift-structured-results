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

@Suite struct Test_Schemas {
    @Test(arguments: Schemas.names)
    func isValidAgainstItsMetaschema(_ name: String) throws {
        let result = try Schemas.compile(name).checkSchema()
        #expect(result.valid, "\(result.humanReadable)")
    }

    @Test func declaresTheDialectItIsWrittenIn() throws {
        for name in Schemas.names {
            let document = try Schemas.document(name)
            #expect(document["$schema"]?.stringValue == "https://json-schema.org/draft/2020-12/schema", "\(name)")
            #expect(document["$id"]?.stringValue == name, "\(name)")
        }
    }

    @Test(arguments: [
        ("Start", "Payload"), ("Completion", "Payload"), ("Attachment", "Payload"),
        ("AttachmentFinalization", "Payload"),
        ("Channel", "ExtendedPayload"),
    ])
    func eachPredefinedPayloadShowsWhatItIs(_ name: String, _ parent: String) throws {
        let definition = try #require(try Schemas.document("predefined-payloads.schema.json")["$defs"]?[name])
        let references = (definition["allOf"]?.arrayValue ?? []).compactMap { $0["$ref"]?.stringValue }
        #expect(references == ["event.schema.json#/$defs/\(parent)"], "\(name)")
    }

    @Test func theEventSchemaDoesNotChoosePayloadSchemasByType() throws {
        // That is left to the validator, so that extensions and vendors' payloads aren't mistaken for them.
        let event = try Schemas.document("event.schema.json")
        #expect(event["allOf"] == nil)
        #expect(event["properties"]?["payload"]?["$ref"]?.stringValue == "#/$defs/Payload")
    }

    @Test func everyPredefinedPayloadIsChosenByTheTypeItIsNamedFor() throws {
        let defined = try #require(try Schemas.document("predefined-payloads.schema.json")["$defs"]?.objectValue)
        let chosen = Set(
            ["Start", "Completion", "Channel", "Attachment", "AttachmentFinalization"].compactMap {
                Schemas.predefinedPayload(forType: $0 == "Channel" ? ["Start", "Channel"] : [$0])
            })
        for name in chosen { #expect(defined[name] != nil, "\(name) isn't defined") }
        #expect(chosen.count == 5)
        #expect(Schemas.predefinedPayload(forType: ["Start", "com.example.Timed"]) == nil)
        #expect(Schemas.predefinedPayload(forType: ["com.example.Start"]) == nil)
        #expect(Schemas.predefinedPayload(forType: []) == nil)
    }

    @Test func eachSchemaSaysWhichVersionItDescribes() throws {
        func isSemVer(_ text: String?) -> Bool {
            guard let text else { return false }
            let parts = text.split(separator: ".", omittingEmptySubsequences: false)
            return parts.count == 3 && parts.allSatisfy { Int($0) != nil }
        }
        for name in ["stream-header.schema.json", "event.schema.json", "manifest.schema.json"] {
            #expect(isSemVer(try Schemas.document(name)["x-version"]?.stringValue), "\(name)")
        }
        // The payloads have versions of their own, so each definition says its version, and the file doesn't.
        let payloads = try Schemas.document("predefined-payloads.schema.json")
        #expect(payloads["x-version"] == nil)
        for name in ["Start", "Completion", "Channel", "Attachment", "AttachmentFinalization"] {
            #expect(isSemVer(payloads["$defs"]?[name]?["x-version"]?.stringValue), "\(name)")
        }
    }
}
