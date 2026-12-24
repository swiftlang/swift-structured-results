//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for Swift project authors
//

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// File operations that Foundation provides. See `RawFile` for the ones that need system calls.
enum FileSystem {
    /// Creates `path` and any missing parents. An existing directory is not an error.
    static func createDirectories(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    static func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    static func remove(_ path: String) {
        try? FileManager.default.removeItem(atPath: path)
    }

    /// Reads a whole file, or returns `nil` if it doesn't exist.
    static func readIfExists(_ path: String) throws -> [UInt8]? {
        guard exists(path) else { return nil }
        return Array(try Data(contentsOf: URL(fileURLWithPath: path)))
    }

    /// Writes `buffer` to a new file, failing if one already exists. Returns the size written.
    ///
    /// The buffer isn't copied; it only has to stay valid until this returns.
    static func writeExclusively(_ buffer: UnsafeRawBufferPointer, to path: String) throws -> Int {
        let data: Data
        if let base = buffer.baseAddress {
            // `Data` only reads from the memory, and doesn't outlive this call.
            data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: buffer.count, deallocator: .none)
        } else {
            data = Data()
        }
        try data.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        return buffer.count
    }

    /// Copies the file at `source` to a new file, failing if one already exists. Returns the size copied.
    static func copyExclusively(from source: String, to path: String) throws -> Int {
        // `copyItem` would copy a whole directory tree, which isn't an attachment.
        let sourceAttributes = try FileManager.default.attributesOfItem(atPath: source)
        if sourceAttributes[.type] as? FileAttributeType == .typeDirectory {
            throw FileSystemError(operation: "copy", path: source, code: EISDIR)
        }
        try FileManager.default.copyItem(atPath: source, toPath: path)
        // The attribute's concrete type differs between Foundation and FoundationEssentials.
        let size = try FileManager.default.attributesOfItem(atPath: path)[.size]
        if let size = size as? UInt64 { return Int(size) }
        if let size = size as? Int { return size }
        return 0
    }

    /// Atomically creates `path` with `contents`; it is never observable partially written, because
    /// the contents are written to `temporaryPath` first and then hard-linked into place.
    /// Returns `false` if `path` already exists.
    static func createAtomically(_ path: String, contents: [UInt8], temporaryPath: String) throws -> Bool {
        try Data(contents).write(to: URL(fileURLWithPath: temporaryPath), options: .withoutOverwriting)
        defer { remove(temporaryPath) }
        return try RawFile.linkExclusively(temporaryPath, to: path)
    }
}
