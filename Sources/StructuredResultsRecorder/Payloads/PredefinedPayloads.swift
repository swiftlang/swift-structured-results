//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for Swift project authors
//

/// Opens a span. The event's `id` identifies the span.
public struct Start: Payload, Sendable {
    public static let payloadTypeName = "Start"
    public static let version: String? = "0.1.0"

    public let message: String?

    public init(message: String? = nil) {
        self.message = message
    }
}

/// Closes the span identified by the event's `parentID`.
public struct Completion: Payload, Sendable {
    public static let payloadTypeName = "Completion"
    public static let version: String? = "0.1.0"

    public let outcome: Outcome
    public let message: String?

    public init(outcome: Outcome, message: String? = nil) {
        self.outcome = outcome
        self.message = message
    }
}

public enum Outcome: String, Codable, Sendable {
    case succeeded
    case failed
    case interrupted
}

/// The root of a producer's stream, and a span.
public struct ChannelPayload: Payload<Start>, Sendable {
    public static let payloadTypeName = "Channel"
    public static let version: String? = "0.1.0"

    public let base: Start
    public let processID: Int?

    public init(base: Start = Start(), processID: Int? = nil) {
        self.base = base
        self.processID = processID
    }
}

/// Declares an attachment. The data is saved separately and finalized with ``AttachmentFinalization``.
public struct Attachment: Payload, Sendable {
    public static let payloadTypeName = "Attachment"
    public static let version: String? = "0.1.0"

    public let fileName: String

    public init(fileName: String) {
        self.fileName = fileName
    }
}

/// Finalizes the attachment identified by the event's `parentID`: either saved, with its size, or discarded,
/// with the reason. It is one or the other, so it can't be both or neither, including when decoded.
///
/// Producers discard attachments. A saved finalization is recorded by the channel's `save` methods once an
/// attachment's data is written, and recording one with `Channel.record(event:)` is rejected.
public enum AttachmentFinalization: Payload, Sendable {
    public static let payloadTypeName = "AttachmentFinalization"
    public static let version: String? = "0.1.0"

    /// The attachment was saved, and this is its size in bytes. 0 is an empty attachment.
    case saved(size: Int)
    /// The attachment was discarded and no data was saved. `reason` is a human-readable explanation.
    case discarded(reason: String)

    /// A finalization that discards the attachment.
    public init(discardReason: String) {
        self = .discarded(reason: discardReason)
    }

    private enum CodingKeys: String, CodingKey {
        case size
        case discardReason
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let size = try container.decodeIfPresent(Int.self, forKey: .size)
        let reason = try container.decodeIfPresent(String.self, forKey: .discardReason)
        switch (size, reason) {
        case (let size?, nil): self = .saved(size: size)
        case (nil, let reason?): self = .discarded(reason: reason)
        default:
            throw DecodingError.dataCorrupted(
                .init(
                    codingPath: decoder.codingPath, debugDescription: "Expected exactly one of size and discardReason")
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .saved(let size): try container.encode(size, forKey: .size)
        case .discarded(let reason): try container.encode(reason, forKey: .discardReason)
        }
    }
}
