//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for Swift project authors
//

/// The on-disk layout of an artifact directory.
enum Artifact {
    static let layoutVersion = "0.1.0"
    static let streamVersion = "0.1.0"
    static let manifestFileName = "ssr.json"
    static let attachmentsDirectoryName = "attachments"

    struct Manifest: Codable {
        var version: String
        var sessions: [String]
    }

    struct StreamHeader: Encodable {
        var ssrStreamVersion: String
        var sessionID: String
        var channelID: String
    }

    static func eventFilePath(artifactPath: String, channelID: String) -> String {
        "\(artifactPath)/\(channelID).jsonl"
    }

    static func attachmentFilePath(artifactPath: String, attachmentID: String, fileName: String) -> String {
        "\(artifactPath)/\(attachmentsDirectoryName)/\(attachmentID)\(fileExtension(of: fileName))"
    }

    /// The suffix after the last period, including the period. Empty if `fileName` has no extension:
    /// no period, a period only as the first character (a dotfile), or a period as the last character.
    static func fileExtension(of fileName: String) -> String {
        guard let dot = fileName.lastIndex(of: "."),
            dot != fileName.startIndex,
            fileName.index(after: dot) != fileName.endIndex
        else { return "" }
        return String(fileName[dot...])
    }

    /// Creates the artifact structure if needed and verifies the manifest belongs to exactly `sessionID`.
    static func prepare(artifactPath: String, sessionID: String) throws {
        try FileSystem.createDirectories(artifactPath)
        try FileSystem.createDirectories("\(artifactPath)/\(attachmentsDirectoryName)")

        let manifestPath = "\(artifactPath)/\(manifestFileName)"
        if try FileSystem.readIfExists(manifestPath) == nil {
            let manifest = Manifest(version: layoutVersion, sessions: [sessionID])
            let temporaryPath = "\(artifactPath)/.\(manifestFileName).\(Identifiers.makeUUID()).tmp"
            if try FileSystem.createAtomically(
                manifestPath,
                contents: try JSONCoding.encode(manifest),
                temporaryPath: temporaryPath
            ) {
                return
            }
        }

        // Another channel created the manifest; it is always complete.
        guard let bytes = try FileSystem.readIfExists(manifestPath) else {
            throw RecorderError.invalidArtifact("manifest \(manifestPath) disappeared")
        }
        let manifest: Manifest
        do {
            manifest = try Manifest.decode(from: bytes)
        } catch {
            throw RecorderError.invalidArtifact("manifest \(manifestPath) is not valid: \(error)")
        }
        guard Versioning.areCompatible(manifest.version, layoutVersion) else {
            throw RecorderError.invalidArtifact(
                "layout version \(manifest.version) is not compatible with \(layoutVersion)")
        }
        guard manifest.sessions == [sessionID] else {
            throw RecorderError.invalidArtifact("artifact does not contain exactly session \(sessionID)")
        }
    }
}
