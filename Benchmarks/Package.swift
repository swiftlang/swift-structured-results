// swift-tools-version: 6.0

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

// Measurements behind the design choices in Documentation/Notes/Performance.md, which can be run again.
// This is a package of its own, like SchemaValidation, so that the recorder's manifest stays as it is.
//
// The recorder is the package that contains this one. SwiftPM refers to a package that is added by path by the
// name of its directory, which depends on where the repository was cloned, so it is read from the path.
let recorderPackage = Context.packageDirectory.split(separator: "/").dropLast().last.map(String.init) ?? ""

let package = Package(
    name: "Benchmarks",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: ".."),
    ],
    targets: [
        .executableTarget(
            name: "ssr-bench",
            dependencies: [
                .product(name: "StructuredResultsRecorder", package: recorderPackage),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
