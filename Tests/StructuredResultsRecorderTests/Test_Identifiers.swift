//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for Swift project authors
//

import Foundation
import Testing

@testable import StructuredResultsRecorder

@Suite struct Test_Identifiers {
    @Test func generatedUUIDsAreLowercaseCanonical() {
        let ids = (0..<100).map { _ in Identifiers.makeUUID() }
        #expect(ids.allSatisfy(Identifiers.isCanonicalUUID))
        #expect(Set(ids).count == ids.count)
        #expect(ids.allSatisfy { $0 == $0.lowercased() && $0.count == 36 })
    }

    @Test(arguments: [
        "5e551011-4455-4677-8899-aabbccddeeff", "00000000-0000-0000-0000-000000000000",
        "ffffffff-ffff-ffff-ffff-ffffffffffff",
    ])
    func acceptsLowercaseCanonicalUUIDs(_ string: String) {
        #expect(Identifiers.isCanonicalUUID(string))
        #expect(UUIDValue(string) != nil)
    }

    @Test(arguments: [
        ("uppercase", "5E551011-4455-4677-8899-AABBCCDDEEFF"),
        ("mixed case", "5e551011-4455-4677-8899-aabbccddEEFF"),
        ("braces", "{5e551011-4455-4677-8899-aabbccddeeff}"),
        ("no dashes", "5e55101144554677889 9aabbccddeeff00"),
        ("only dashes moved", "5e55101-14455-4677-8899-aabbccddeeff"),
        ("dashes replaced", "5e551011_4455_4677_8899_aabbccddeeff"),
        ("leading space", " 5e551011-4455-4677-8899-aabbccddeef"),
        ("trailing newline", "5e551011-4455-4677-8899-aabbccddeef\n"),
        ("too short", "5e551011-4455-4677-8899-aabbccddeef"),
        ("too long", "5e551011-4455-4677-8899-aabbccddeeff0"),
        ("non-hex digit", "5e551011-4455-4677-8899-aabbccddeegg"),
        ("non-ASCII digit", "5e551011-4455-4677-8899-aabbccddee٣٣"),
        ("empty", ""),
    ])
    func rejectsEverythingElse(_ label: String, _ string: String) {
        #expect(!Identifiers.isCanonicalUUID(string), "\(label)")
        #expect(UUIDValue(string) == nil, "\(label)")
    }

    @Test func uuidValuesCompareByTheirBytes() {
        let a = "5e551011-4455-4677-8899-aabbccddeeff"
        #expect(UUIDValue(a) == UUIDValue(a))
        #expect(UUIDValue(a) != UUIDValue("5e551011-4455-4677-8899-aabbccddeef0"))
        #expect(UUIDValue(a) != UUIDValue("0e551011-4455-4677-8899-aabbccddeeff"))
        #expect(Set([UUIDValue(a), UUIDValue(a)]).count == 1)
    }
}
