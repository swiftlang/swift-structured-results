// swift-tools-version: 6.2

//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for Swift project authors
//

import PackageDescription

// Checks the JSON Schemas in Documentation/Schema against what the recorder writes.
//
// This is a package of its own so that the recorder's manifest has no dependencies: the JSON Schema validator
// needs a newer Swift toolchain and macOS than the recorder supports, and brings in swift-syntax. Run it with
// `swift test` from this directory.
// The recorder is the package that contains this one. SwiftPM refers to a package that is added by path by
// the name of its directory, which depends on where the repository was cloned, so it is read from the path.
let recorderPackage = Context.packageDirectory.split(separator: "/").dropLast().last.map(String.init) ?? ""

let package = Package(
    name: "SchemaValidation",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: ".."),
        .package(url: "https://github.com/swift-library/swift-json-schema.git", exact: "0.1.1"),
    ],
    targets: [
        .testTarget(
            name: "SchemaValidationTests",
            dependencies: [
                .product(name: "StructuredResultsRecorder", package: recorderPackage),
                .product(name: "JSONSchema", package: "swift-json-schema"),
                .product(name: "JSONValue", package: "swift-json-schema"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
