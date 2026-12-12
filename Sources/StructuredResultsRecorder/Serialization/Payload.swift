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
///
/// A payload can extend another payload by declaring a `Base` type and a stored `base` property, for example
/// `struct Channel: Payload<Start> { let base: Start }`. An extended payload is serialized as
/// `{"base": <base payload>, <additional data>}`. A payload that extends nothing has `Base == RootPayload`
/// and needs no `base` property.
public protocol Payload<Base>: Codable, Sendable {
    /// The payload being extended, or ``RootPayload`` if this payload extends nothing.
    associatedtype Base: Payload = RootPayload

    /// The `name` of this type's component in `payloadType`.
    static var payloadTypeName: String { get }

    /// The `version` of this type's component in `payloadType`, or `nil` for an unversioned payload.
    static var version: String? { get }

    /// The payload being extended.
    var base: Base { get }
}

extension Payload where Base == RootPayload {
    /// A payload that extends nothing has no stored base.
    public var base: RootPayload { RootPayload() }
}

extension Payload {
    /// The full payload type, from the root (base) payload to this one.
    ///
    /// A chain of `Base` types that never reaches ``RootPayload`` is a programmer error, and traps. A
    /// channel rejects such a payload with `RecorderError.invalidEvent` before reading this.
    public static var payloadType: PayloadType {
        guard let payloadType = resolvedPayloadType else {
            preconditionFailure("\(Self.self) extends itself, directly or through its bases")
        }
        return payloadType
    }

    /// The `payloadType`, or `nil` if the chain of `Base` types has a cycle, so never reaches `RootPayload`.
    ///
    /// This walks the chain, rather than recursing through `Base`, so that a cycle is found instead of
    /// overflowing the stack.
    static var resolvedPayloadType: PayloadType? {
        var components: [PayloadType.Component] = []
        var visited: Set<ObjectIdentifier> = []
        var current: any Payload.Type = self
        while ObjectIdentifier(current) != ObjectIdentifier(RootPayload.self) {
            guard visited.insert(ObjectIdentifier(current)).inserted else { return nil }
            components.append(.init(name: current.payloadTypeName, version: current.version))
            current = current.baseType
        }
        return PayloadType(components: components.reversed())
    }

    private static var baseType: any Payload.Type { Base.self }
}

/// The sentinel `Base` of a payload that extends nothing. It contributes no component to `payloadType`.
///
/// It isn't a payload to record: a channel rejects an event whose payload is a `RootPayload`.
public struct RootPayload: Payload {
    public typealias Base = RootPayload
    public static let payloadTypeName = "Root"
    public static let version: String? = nil

    public var base: RootPayload { self }

    public init() {}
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
