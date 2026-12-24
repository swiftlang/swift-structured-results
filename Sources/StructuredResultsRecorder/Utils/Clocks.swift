//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for Swift project authors
//

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#else
    #error("Unsupported platform")
#endif

/// Clock readings in seconds.
enum Clocks {
    #if canImport(Darwin)
        private static var realtimeID: clockid_t { CLOCK_REALTIME }
        private static var suspendingID: clockid_t { CLOCK_UPTIME_RAW }
        private static var continuousID: clockid_t { CLOCK_MONOTONIC_RAW }
    #else
        private static var realtimeID: clockid_t { clockid_t(CLOCK_REALTIME) }
        private static var suspendingID: clockid_t { clockid_t(CLOCK_MONOTONIC) }
        private static var continuousID: clockid_t { clockid_t(CLOCK_BOOTTIME) }
    #endif

    private static func read(_ clock: clockid_t) -> Double {
        var ts = timespec()
        clock_gettime(clock, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000
    }

    static func wallClock() -> Double { read(realtimeID) }

    /// `SuspendingClock`'s underlying clock: doesn't advance while the system sleeps.
    static func suspending() -> Double { read(suspendingID) }

    /// `ContinuousClock`'s underlying clock: advances while the system sleeps.
    static func continuous() -> Double { read(continuousID) }
}
