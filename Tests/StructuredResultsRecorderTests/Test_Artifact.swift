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

@Suite struct Test_Artifact {
    /// Creates an artifact directory that already holds `manifest`, returning its path.
    private func makeArtifact(in directory: String, manifest: String) throws -> String {
        let path = directory + "/artifact"
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try Data(manifest.utf8).write(to: URL(fileURLWithPath: path + "/ssr.json"))
        return path
    }

    private func eventFiles(in path: String) throws -> [String] {
        try fileNames(in: path).filter { $0.hasSuffix(".jsonl") }
    }

    @Test func theFirstChannelCreatesTheManifest() async throws {
        try await withTemporaryDirectory { directory in
            let path = directory + "/a/b/artifact"
            let session = makeSession()
            _ = try Channel(sessionID: session, artifactPath: path)

            let manifest = try decodeJSONObject(atPath: path + "/ssr.json")
            #expect(manifest["version"] as? String == "0.1.0")
            #expect(manifest["sessions"] as? [String] == [session])
            #expect(Set(manifest.keys) == ["version", "sessions"])
        }
    }

    @Test func channelsOfTheSameSessionShareAnArtifact() async throws {
        try await withTemporaryDirectory { directory in
            let path = directory + "/artifact"
            let session = makeSession()
            let first = try Channel(sessionID: session, artifactPath: path)
            let second = try Channel(sessionID: session, artifactPath: path)
            #expect(try eventFiles(in: path) == [first.channelID, second.channelID].map { "\($0).jsonl" }.sorted())
        }
    }

    @Test func aChannelOfAnotherSessionCannotWriteToAnArtifact() async throws {
        try await withTemporaryDirectory { directory in
            let path = directory + "/artifact"
            let first = try Channel(sessionID: makeSession(), artifactPath: path)
            expectRecorderError("invalidArtifact", containing: "exactly session") {
                _ = try Channel(sessionID: makeSession(), artifactPath: path)
            }
            #expect(try eventFiles(in: path) == ["\(first.channelID).jsonl"])
        }
    }

    @Test(arguments: [
        (
            "several sessions", #"{"version":"0.1.0","sessions":["SESSION","5e551011-4455-4677-8899-aabbccddeeff"]}"#,
            "exactly session"
        ),
        ("duplicate sessions", #"{"version":"0.1.0","sessions":["SESSION","SESSION"]}"#, "exactly session"),
        ("no sessions", #"{"version":"0.1.0","sessions":[]}"#, "exactly session"),
        (
            "another session", #"{"version":"0.1.0","sessions":["5e551011-4455-4677-8899-aabbccddeeff"]}"#,
            "exactly session"
        ),
        ("uppercase session", #"{"version":"0.1.0","sessions":["UPPERSESSION"]}"#, "exactly session"),
        ("not JSON", "this is not json", "not valid"),
        ("empty file", "", "not valid"),
        ("not an object", "[]", "not valid"),
        ("no version", #"{"sessions":["SESSION"]}"#, "not valid"),
        ("no sessions key", #"{"version":"0.1.0"}"#, "not valid"),
        ("newer minor version", #"{"version":"0.2.0","sessions":["SESSION"]}"#, "not compatible"),
        ("newer major version", #"{"version":"1.0.0","sessions":["SESSION"]}"#, "not compatible"),
        ("prerelease version", #"{"version":"0.1.0-beta","sessions":["SESSION"]}"#, "not compatible"),
        ("not a SemVer version", #"{"version":"0.1","sessions":["SESSION"]}"#, "not compatible"),
    ])
    func refusesAnArtifactItCannotWriteTo(_ label: String, _ manifest: String, _ reason: String) async throws {
        try await withTemporaryDirectory { directory in
            let session = makeSession()
            let text = manifest.replacingOccurrences(of: "UPPERSESSION", with: session.uppercased())
                .replacingOccurrences(of: "SESSION", with: session)
            let path = try makeArtifact(in: directory, manifest: text)
            expectRecorderError("invalidArtifact", containing: reason) {
                _ = try Channel(sessionID: session, artifactPath: path)
            }
            // A channel that can't write to the artifact writes nothing at all, not even a header.
            #expect(try eventFiles(in: path) == [], "\(label)")
            #expect(try String(contentsOfFile: path + "/ssr.json", encoding: .utf8) == text)
        }
    }

    @Test(arguments: ["0.1.0", "0.1.7", "0.1.0+build.5"])
    func writesToAnArtifactWithACompatibleVersion(_ version: String) async throws {
        try await withTemporaryDirectory { directory in
            let session = makeSession()
            let manifest = #"{"version":"\#(version)","sessions":["\#(session)"]}"#
            let path = try makeArtifact(in: directory, manifest: manifest)
            let channel = try Channel(sessionID: session, artifactPath: path)
            #expect(try eventFiles(in: path) == ["\(channel.channelID).jsonl"])
            #expect(
                try String(contentsOfFile: path + "/ssr.json", encoding: .utf8) == manifest,
                "the manifest isn't rewritten")
        }
    }

    @Test func concurrentChannelsCreateOneManifest() async throws {
        let session = makeSession()
        for _ in 0..<5 {
            try await withTemporaryDirectory { directory in
                let path = directory + "/artifact"
                let ids = try await withThrowingTaskGroup(of: String.self) { group in
                    for _ in 0..<16 {
                        group.addTask {
                            let channel = try Channel(sessionID: session, artifactPath: path)
                            try channel.start()
                            try await channel.finalize()
                            return channel.channelID
                        }
                    }
                    return try await group.reduce(into: []) { $0.append($1) }
                }

                // No stray temporary files, whichever channel won the race to create the manifest.
                #expect(try fileNames(in: path) == (ids.map { "\($0).jsonl" } + ["attachments", "ssr.json"]).sorted())
                let manifest = try decodeJSONObject(atPath: path + "/ssr.json")
                #expect(manifest["sessions"] as? [String] == [session])
                for id in ids {
                    let text = try String(contentsOfFile: "\(path)/\(id).jsonl", encoding: .utf8)
                    let header = try #require(
                        JSONSerialization.jsonObject(with: Data(text.split(separator: "\n")[0].utf8)) as? [String: Any])
                    #expect(header["sessionID"] as? String == session && header["channelID"] as? String == id)
                }
            }
        }
    }

    @Test(arguments: [
        ("a.log", ".log"), ("a.tar.gz", ".gz"), ("noext", ""), (".gitignore", ""), ("foo.", ""), (".a.b", ".b"),
        ("a..b", ".b"), ("a.b.", ""), (".", ""), ("..", ""), ("", ""), ("a.日本", ".日本"),
    ])
    func fileExtensionRules(_ fileName: String, _ expected: String) {
        #expect(Artifact.fileExtension(of: fileName) == expected)
    }
}
