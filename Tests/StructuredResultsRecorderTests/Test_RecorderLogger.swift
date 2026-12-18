//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for Swift project authors
//
import Testing

@testable import StructuredResultsRecorder

@Suite struct Test_RecorderLogger {
    @Test func loggingDoesNotThrowOrCrash() {
        // Where it goes isn't checked: the unified log on Darwin, standard error elsewhere.
        let id = "some-id"
        recorderLogger.error("a test error message about \(id, privacy: .public) in \(3)")
        recorderLogger.fault("a test fault message")
    }

    #if !canImport(Darwin)
        // Where there is no system logger, the stand-in's own formatting is checked.
        @Test func linesNameTheSubsystemCategoryAndLevel() {
            let logger = RecorderLogger(subsystem: "org.example.sub", category: "cat")
            #expect(logger.line(.error, "something broke") == "org.example.sub:cat [ERROR] something broke\n")
            #expect(logger.line(.fault, "impossible") == "org.example.sub:cat [FAULT] impossible\n")
        }

        @Test func onlyValuesMarkedPublicAreShown() {
            let secret = "s3cret"
            let message: String = "shown \(secret, privacy: .public), hidden \(secret, privacy: .private)"
            #expect(message == "shown s3cret, hidden _hidden_value_")
        }

        @Test func theSharedLoggerIdentifiesTheRecorder() {
            #expect(recorderLogger.subsystem == "org.swift.structured-results.recorder")
            #expect(recorderLogger.category == "default")
        }
    #endif
}
