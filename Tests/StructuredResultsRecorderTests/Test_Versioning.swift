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

@Suite struct Test_Versioning {
    @Test(
        arguments: [
            // Identical strings, whatever they are.
            ("0.1.0", "0.1.0", true), ("foo", "foo", true), ("1.0-beta", "1.0-beta", true),
            ("1.0.0-beta", "1.0.0-beta", true),
            // Major 0 needs the same minor; patch levels are compatible.
            ("0.1.0", "0.1.5", true), ("0.1.0", "0.2.0", false), ("0.0.1", "0.0.2", true), ("0.1.0", "0.0.9", false),
            // From major 1 on, the same major is enough.
            ("1.0.0", "1.4.2", true), ("1.4.2", "1.0.0", true), ("1.0.0", "2.0.0", false), ("2.1.0", "1.1.0", false),
            // Pre-releases are only compatible with themselves.
            ("1.0.0-beta", "1.0.1", false), ("1.0.1", "1.0.0-beta", false), ("1.0.0-beta", "1.0.0-rc.1", false),
            ("1.0.0-beta.1", "1.0.0-beta.1", true),
            // Build metadata is ignored.
            ("1.0.0+a", "1.0.1", true), ("1.0.0+a", "1.0.0+b", true), ("1.0.0-rc.1+b", "1.0.0-rc.1+c", false),
            // Anything that isn't SemVer is only compatible with an identical string.
            ("1.0", "1.0.1", false), ("1.0.0.0", "1.0.0", false), ("v1.0.0", "1.0.0", false), ("", "1.0.0", false),
            ("1.0.x", "1.0.1", false), ("-1.0.0", "1.0.0", false),
            ("99999999999999999999.0.0", "99999999999999999999.0.1", false),
            // An omitted version is only compatible with an omitted version.
            (nil, nil, true), (nil, "1.0.0", false), ("1.0.0", nil, false), (nil, "", false),
        ] as [(String?, String?, Bool)])
    func compatibility(_ lhs: String?, _ rhs: String?, _ expected: Bool) {
        #expect(Versioning.areCompatible(lhs, rhs) == expected)
        #expect(Versioning.areCompatible(rhs, lhs) == expected, "it is symmetric")
    }
}
