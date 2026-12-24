//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for Swift project authors
//

public enum RecorderError: Error, Sendable, CustomStringConvertible {
    /// An identifier isn't a UUID in lowercase canonical form.
    case invalidIdentifier(String)
    /// The artifact can't be written to by this channel.
    case invalidArtifact(String)
    /// The channel hasn't been started.
    case notStarted
    /// The channel has already been started.
    case alreadyStarted
    /// The channel has been, or is being, finalized.
    case finalized
    /// The event can't be recorded in this channel.
    case invalidEvent(String)
    /// No unfinalized attachment event with the given id exists, or it is already being saved.
    case unknownAttachment(String)
    /// A file system operation failed. The underlying error is a `FileSystemError` (with its `errno`)
    /// for system calls, or a Foundation error.
    case io(any Error)

    public var description: String {
        switch self {
        case .invalidIdentifier(let id): "invalid identifier '\(id)': expected a lowercase UUID"
        case .invalidArtifact(let reason): "invalid artifact: \(reason)"
        case .notStarted: "the channel has not been started"
        case .alreadyStarted: "the channel has already been started"
        case .finalized: "the channel has been finalized"
        case .invalidEvent(let reason): "invalid event: \(reason)"
        case .unknownAttachment(let id): "no unfinalized attachment with id \(id)"
        case .io(let error): "I/O error: \(error)"
        }
    }
}
