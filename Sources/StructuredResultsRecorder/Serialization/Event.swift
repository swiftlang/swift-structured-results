//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for Swift project authors
//

/// The fundamental unit of the results stream: a payload plus the structure of the stream.
public struct Event: Encodable, Sendable {
    public typealias ID = String

    public let id: ID
    public let parentID: ID
    public let timestamp: Double?
    public let monotonicTime: Double?
    public var payloadType: PayloadType { type(of: payload).payloadType }
    public let payload: any Payload

    // Readings from both monotonic clocks, captured at creation. The channel selects one when
    // it records the event, so that every event in a channel uses the clock it was configured with.
    private let suspendingReading: Double?
    private let continuousReading: Double?

    /// Creates an event. An omitted `id` is generated; omitted clock readings are captured now.
    public init(
        id: ID? = nil,
        parentID: ID,
        timestamp: Double? = nil,
        monotonicTime: Double? = nil,
        payload: any Payload
    ) {
        self.id = id ?? Identifiers.makeUUID()
        self.parentID = parentID
        self.timestamp = timestamp ?? Clocks.wallClock()
        self.monotonicTime = monotonicTime
        self.payload = payload
        if monotonicTime == nil {
            suspendingReading = Clocks.suspending()
            continuousReading = Clocks.continuous()
        } else {
            suspendingReading = nil
            continuousReading = nil
        }
    }

    /// A copy whose `monotonicTime` is the reading from `clock`, unless one was supplied explicitly.
    func recorded(using clock: MonotonicClock) -> Event {
        var copy = self
        if monotonicTime == nil {
            copy = Event(
                copying: self,
                monotonicTime: clock == .suspending ? suspendingReading : continuousReading
            )
        }
        return copy
    }

    private init(copying other: Event, monotonicTime: Double?) {
        id = other.id
        parentID = other.parentID
        timestamp = other.timestamp
        self.monotonicTime = monotonicTime
        payload = other.payload
        suspendingReading = other.suspendingReading
        continuousReading = other.continuousReading
    }

    private enum CodingKeys: String, CodingKey {
        case id, parentID, timestamp, monotonicTime, payloadType, payload
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(parentID, forKey: .parentID)
        try container.encodeIfPresent(timestamp, forKey: .timestamp)
        try container.encodeIfPresent(monotonicTime, forKey: .monotonicTime)
        try container.encode(payloadType, forKey: .payloadType)
        try container.encode(payload, forKey: .payload)
    }
}

/// The clock whose reading a channel records as `monotonicTime`.
public enum MonotonicClock: Sendable {
    /// `SuspendingClock`: doesn't advance while the system sleeps.
    case suspending
    /// `ContinuousClock`: advances while the system sleeps.
    case continuous
}
