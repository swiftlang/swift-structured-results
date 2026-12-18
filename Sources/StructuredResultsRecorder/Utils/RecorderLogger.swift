//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for Swift project authors
//

// Where the system has a logging facility the recorder uses it directly, so call sites are written the way
// they would be for any other use of it: with interpolated values, each marked `.public` or `.private`,
// rather than a message built up as a string. Elsewhere `RecorderLogger` accepts the same calls and
// writes them to standard error.

#if canImport(Darwin)
    import os

    /// Reports problems with how the recorder is being used. This is for conditions a producer should
    /// know about and fix, such as leaving work open at `finalize()`, not for ordinary operation.
    typealias RecorderLogger = os.Logger

#else

    extension String.StringInterpolation {
        /// Mirrors `OSLogPrivacy`, which interpolated values are marked with when logging.
        enum LogPrivacy {
            case `private`
            case `public`
        }

        /// Logs `value` only if it is marked `.public`. Like the system logger, which redacts a value that isn't
        /// public, anything else is replaced with a placeholder. The marking applies to strings only, and a value
        /// interpolated without one is logged as is, unlike the system logger's default of treating it as private.
        mutating func appendInterpolation(_ value: String, privacy: LogPrivacy) {
            guard privacy == .public else {
                appendLiteral("_hidden_value_")
                return
            }
            appendLiteral(value)
        }
    }

    /// A stand-in for the system logger where there isn't one. Each message is written to standard error as one
    /// line, `<subsystem>:<category> [<LEVEL>] <message>`. Only the levels the recorder uses are provided.
    struct RecorderLogger: Sendable {
        enum Level: String, Sendable {
            case error = "ERROR"
            case fault = "FAULT"
        }

        let subsystem: String
        let category: String

        /// Something went wrong, and the caller should know about it.
        func error(_ message: String) { emit(.error, message) }

        /// Something that should never happen did: a bug in the recorder, not in how it is used.
        func fault(_ message: String) { emit(.fault, message) }

        /// The line written to standard error for a message.
        func line(_ level: Level, _ message: String) -> String {
            "\(subsystem):\(category) [\(level.rawValue)] \(message)\n"
        }

        private func emit(_ level: Level, _ message: String) {
            // One write per message, so lines from different threads don't interleave. The descriptor is
            // used directly, since `stderr` isn't safe to reference from Swift 6 code.
            let bytes = Array(line(level, message).utf8)
            try? bytes.withUnsafeBytes { try RawFile.writeAll(2, $0, path: "stderr") }
        }
    }

#endif

let recorderLogger = RecorderLogger(subsystem: "org.swift.structured-results.recorder", category: "default")
