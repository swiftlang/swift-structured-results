//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for Swift project authors
//

/// The compatibility rule shared by stream, layout, and payload versions.
enum Versioning {
    private struct SemVer {
        var major: Int
        var minor: Int
        var isPreRelease: Bool

        init?(_ string: String) {
            var core = Substring(string)
            if let plus = core.firstIndex(of: "+") { core = core[..<plus] }
            isPreRelease = false
            if let dash = core.firstIndex(of: "-") {
                isPreRelease = true
                core = core[..<dash]
            }
            let parts = core.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3 else { return nil }
            let numbers = parts.compactMap { part -> Int? in
                guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
                return Int(part)
            }
            guard numbers.count == 3 else { return nil }
            major = numbers[0]
            minor = numbers[1]
        }
    }

    /// Two versions are compatible if they are identical strings, or have the same major version
    /// (and, for major version 0, the same minor version) and neither is a pre-release.
    /// A version that isn't SemVer, or an omitted one, is only compatible with an identical one.
    static func areCompatible(_ lhs: String?, _ rhs: String?) -> Bool {
        if lhs == rhs { return true }
        guard let lhs, let rhs, let a = SemVer(lhs), let b = SemVer(rhs) else { return false }
        guard !a.isPreRelease, !b.isPreRelease, a.major == b.major else { return false }
        return a.major != 0 || a.minor == b.minor
    }
}
