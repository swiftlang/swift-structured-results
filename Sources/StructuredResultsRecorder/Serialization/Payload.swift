//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for Swift project authors
//

/// A typed body carried by an ``Event``.
///
/// A payload must encode as a JSON object.
public protocol Payload: Codable, Sendable {
    /// The `name` of this type's component in `payloadType`.
    static var payloadTypeName: String { get }

    /// The `version` of this type's component in `payloadType`, or `nil` for an unversioned payload.
    static var version: String? { get }
}

extension Payload {
    /// The full payload type, from the root (base) payload to this one.
    ///
    /// This isn't a protocol requirement, so a payload can't declare a type that disagrees with its
    /// `payloadTypeName`, `version` and `base`. It is one member that checks at runtime whether the payload
    /// extends another: separate members for `Payload` and `ExtendedPayload` would be chosen at compile time,
    /// so reading the type from an `any Payload` would only ever see the most specific component.
    public static var payloadType: PayloadType {
        if let extended = self as? any ExtendedPayload.Type {
            return extended.combinedPayloadType
        }
        return PayloadType(components: [.init(name: payloadTypeName, version: version)])
    }
}

/// Allows declaring custom payloads that extend known payloads.
///
/// An extended payload is serialized as `{"base": <base payload>, <additional data>}`.
public protocol ExtendedPayload<BasePayload>: Payload where BasePayload: Payload {
    associatedtype BasePayload

    /// The payload being extended.
    var base: BasePayload { get }
}

extension ExtendedPayload {
    /// The payload type of this payload: the type of the payload it extends, followed by its own component.
    static var combinedPayloadType: PayloadType {
        PayloadType(
            components: BasePayload.payloadType.components
                + [.init(name: payloadTypeName, version: version)]
        )
    }
}

/// Describes a sequence of payload extensions, root payload first.
///
/// Encodes as the bare array of components.
public struct PayloadType: Codable, Sendable, Hashable {
    public struct Component: Codable, Sendable, Hashable {
        public let name: String
        public let version: String?

        public init(name: String, version: String? = nil) {
            self.name = name
            self.version = version
        }
    }

    public let components: [Component]

    public init(components: [Component]) {
        self.components = components
    }

    public init(from decoder: any Decoder) throws {
        components = try decoder.singleValueContainer().decode([Component].self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(components)
    }
}
