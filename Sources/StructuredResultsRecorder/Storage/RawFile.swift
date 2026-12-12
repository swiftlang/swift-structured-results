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
#endif

struct FileSystemError: Error, CustomStringConvertible {
    var operation: String
    var path: String
    var code: Int32

    var description: String {
        "\(operation) \(path) failed: \(String(cString: strerror(code))) (errno \(code))"
    }
}

/// The few operations that need system calls, because Foundation has no equivalent that is also
/// available without full Foundation: creating a file exclusively for appending, writing to it in
/// whole `write(2)` calls, and hard-linking. Everything else goes through `FileSystem`.
///
/// Each event is a single `write(2)` on an `O_APPEND` descriptor, so it reaches the kernel before
/// `Channel.record(event:)` returns and lines from one writer are never interleaved.
enum RawFile {
    /// Opens a new file for appending. Fails if it already exists.
    static func createExclusive(_ path: String) throws -> Int32 {
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_APPEND | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw FileSystemError(operation: "create", path: path, code: errno) }
        return fd
    }

    /// Writes all of `buffer`, continuing after partial writes and interruptions.
    static func writeAll(_ fd: Int32, _ buffer: UnsafeRawBufferPointer, path: String) throws {
        var offset = 0
        while offset < buffer.count {
            let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
            if written < 0 {
                if errno == EINTR { continue }
                throw FileSystemError(operation: "write", path: path, code: errno)
            }
            offset += written
        }
    }

    static func closeFile(_ fd: Int32) { _ = close(fd) }

    /// Atomically creates a hard link at `path` to `existingPath`. Returns `false` if `path` exists.
    static func linkExclusively(_ existingPath: String, to path: String) throws -> Bool {
        if link(existingPath, path) == 0 { return true }
        let code = errno
        if code == EEXIST { return false }
        throw FileSystemError(operation: "link", path: path, code: code)
    }
}
