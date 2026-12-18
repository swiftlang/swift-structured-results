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

@Suite struct Test_RecorderError {
    @Test func everyCaseHasADescription() {
        struct Underlying: Error, CustomStringConvertible { var description: String { "disk on fire" } }
        let errors: [(RecorderError, String)] = [
            (.invalidIdentifier("abc"), "abc"),
            (.invalidArtifact("version"), "version"),
            (.notStarted, "not been started"),
            (.alreadyStarted, "already been started"),
            (.finalized, "finalized"),
            (.invalidEvent("duplicate"), "duplicate"),
            (.unknownAttachment("xyz"), "xyz"),
            (.io(Underlying()), "disk on fire"),
        ]
        for (error, text) in errors {
            #expect(error.description.contains(text), "\(error.caseName)")
        }
    }
}
