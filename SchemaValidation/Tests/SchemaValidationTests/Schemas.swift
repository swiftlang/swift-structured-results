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

/// The JSON Schemas in `Documentation/Schema`, compiled for validating documents.
enum Schemas {
    static let names = [
        "stream-header.schema.json", "event.schema.json", "predefined-payloads.schema.json", "manifest.schema.json",
    ]

    /// The schemas refer to each other by relative identifiers, so each is registered, and compiled, under
    /// an absolute address that those identifiers resolve against.
    private static let baseURI = "https://schemas.example/structured-results/"

    /// `Documentation/Schema` in the package that contains this one.
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // SchemaValidationTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // SchemaValidation
        .deletingLastPathComponent()  // the package
        .appending(path: "Documentation/Schema", directoryHint: .isDirectory)

    static func document(_ name: String) throws -> JSONValue {
        try JSONValue.parse(Data(contentsOf: directory.appending(path: name)))
    }

    static func compile(_ name: String) throws -> CompiledSchema {
        var registry = SchemaRegistry.bundled
        for other in names { registry.register(try document(other), at: baseURI + other) }
        return try SchemaCompiler(registry: registry).compile(try document(name), baseURI: baseURI + name)
    }

    static func header() throws -> CompiledSchema { try compile("stream-header.schema.json") }
    static func event() throws -> CompiledSchema { try compile("event.schema.json") }
    static func manifest() throws -> CompiledSchema { try compile("manifest.schema.json") }

    /// Compiles one definition from a schema file, such as `Start` in `predefined-payloads.schema.json`.
    static func compileDefinition(_ name: String, in file: String) throws -> CompiledSchema {
        var registry = SchemaRegistry.bundled
        for other in names { registry.register(try document(other), at: baseURI + other) }
        let wrapper = try JSONValue.parse(
            #"{"$schema":"https://json-schema.org/draft/2020-12/schema","$ref":"\#(file)#/$defs/\#(name)"}"#
        )
        return try SchemaCompiler(registry: registry).compile(wrapper, baseURI: baseURI + "definition-" + name)
    }

    /// The definition in `predefined-payloads.schema.json` for a payload whose type is exactly `typeNames`, if it
    /// is one of the predefined payloads. Names without a period are reserved for them, so a payload with a
    /// name of its own can't be mistaken for one. Extensions of a predefined payload have more components, and
    /// their shape belongs to whoever defines them.
    ///
    /// The schemas leave choosing the payload schema to the validator, so a validator does what this does.
    static func predefinedPayload(forType typeNames: [String]) -> String? {
        switch typeNames {
        case ["Start"]: "Start"
        case ["Completion"]: "Completion"
        case ["Start", "Channel"]: "Channel"
        case ["Attachment"]: "Attachment"
        case ["AttachmentFinalization"]: "AttachmentFinalization"
        default: nil
        }
    }

    struct Problem: CustomStringConvertible {
        /// Where in the document, as a JSON Pointer: the empty string for the document itself.
        let location: String
        let message: String

        var description: String { "\(location.isEmpty ? "(document)" : location): \(message)" }
    }

    /// Everything wrong with an event: its envelope against `event.schema.json`, and its payload against the
    /// predefined payload that its type names, if it names one.
    static func problems(inEvent text: String) throws -> [Problem] {
        var problems = try event().validate(text).errors.map {
            Problem(location: "\($0.instanceLocation)", message: $0.error ?? "")
        }
        let value = try JSONValue.parse(text)
        let typeNames = (value["payloadType"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
        if let definition = predefinedPayload(forType: typeNames), let payload = value["payload"] {
            let result = try compileDefinition(definition, in: "predefined-payloads.schema.json").validate(payload)
            problems += result.errors.map {
                Problem(location: "/payload\($0.instanceLocation)", message: $0.error ?? "")
            }
        }
        return problems
    }
}
