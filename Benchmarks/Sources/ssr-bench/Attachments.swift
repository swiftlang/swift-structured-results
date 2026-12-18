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
import StructuredResultsRecorder

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

// MARK: - Memory

/// The peak memory of a process that saves a large buffer as an attachment, with and without a copy of it.
/// Each case runs in a process of its own, so that one doesn't affect another's peak.
/// Behind "Attachments without a copy" in Performance.md.
func attachmentMemory(_ options: Options) async throws -> BenchmarkResult {
    let mebibytes = options.quick ? 32 : 400
    var rows: [Row] = []
    let cases = [
        ("baseline", "baseline: the buffer is allocated and nothing is done with it"),
        ("channel-save", "save(attachmentWithID:buffer:), which doesn't copy"),
        ("data-no-copy", "Data(bytesNoCopy:) written exclusively, as the recorder does"),
        ("data-copy", "Data(bytes:count:) written exclusively, which copies"),
    ]
    for (variant, label) in cases {
        var peaks: [Double] = []
        for _ in 0..<(options.quick ? 1 : 3) {
            peaks.append(try runWorker(variant: variant, mebibytes: mebibytes) / 1_048_576)
        }
        rows.append(Row(id: variant, label: label, metrics: [Metric("peak memory", "MiB", rounds: peaks)]))
    }
    return BenchmarkResult(
        name: "attachment-memory",
        summary: "Peak resident memory of a process that saves a \(mebibytes) MiB buffer as an attachment",
        rows: rows,
        notes: [
            "The buffer is \(mebibytes) MiB, all of it resident, and the baseline is the process with only the buffer, so a case that doesn't copy peaks a little above it, and a copy peaks about a buffer's size above that.",
            "Needs about \(mebibytes * 2) MiB of memory, and writes \(mebibytes) MiB to the temporary directory.",
        ]
    )
}

/// The path of the running executable, which is not always `argv[0]`: it may have been found through `PATH`.
private func executablePath() throws -> String {
    #if canImport(Darwin)
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else {
            throw BenchmarkError(description: "can't find the executable")
        }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    #else
        return try FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")
    #endif
}

private func runWorker(variant: String, mebibytes: Int) throws -> Double {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: try executablePath())
    process.arguments = ["_attachment-worker", variant, String(mebibytes)]
    let output = Pipe()
    process.standardOutput = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self)
    guard process.terminationStatus == 0 else {
        throw BenchmarkError(
            description: "the worker for \(variant) failed with status \(process.terminationStatus): \(text)")
    }
    guard
        let peak = text.split(separator: "\n").compactMap({ line -> Double? in
            line.hasPrefix("peak ") ? Double(line.dropFirst(5)) : nil
        }).first
    else {
        throw BenchmarkError(description: "the worker for \(variant) reported no peak memory: \(text)")
    }
    return peak
}

/// What a worker process does: save a buffer one way, then report the peak resident memory in bytes.
func attachmentWorker(variant: String, mebibytes: Int) async throws {
    let count = mebibytes << 20
    let memory = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 16)
    memory.initializeMemory(as: UInt8.self, repeating: 1, count: count)  // makes every page resident
    defer { memory.deallocate() }
    let directory = temporaryPath("worker")
    defer { try? FileManager.default.removeItem(atPath: directory) }

    switch variant {
    case "baseline":
        break
    case "channel-save":
        let channel = try Channel(sessionID: lowercaseUUID(), artifactPath: directory)
        try channel.start()
        let attachment = Event(
            parentID: channel.channelID, payload: StructuredResultsRecorder.Attachment(fileName: "big"))
        try channel.record(event: attachment)
        try await channel.save(
            attachmentWithID: attachment.id, buffer: UnsafeRawBufferPointer(start: memory, count: count))
        try await channel.finalize()
    case "data-no-copy", "data-copy":
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let data =
            variant == "data-copy"
            ? Data(bytes: memory, count: count)
            : Data(bytesNoCopy: memory, count: count, deallocator: .none)
        try data.write(to: URL(fileURLWithPath: directory + "/attachment"), options: .withoutOverwriting)
    default:
        throw BenchmarkError(description: "unknown variant \(variant)")
    }

    var usage = rusage()
    #if canImport(Darwin)
        getrusage(RUSAGE_SELF, &usage)
        let bytes = Double(usage.ru_maxrss)  // bytes
    #else
        getrusage(RUSAGE_SELF.rawValue, &usage)
        let bytes = Double(usage.ru_maxrss) * 1024  // kilobytes
    #endif
    print("peak \(bytes)")
}

// MARK: - Copying a file

private func freeSpace(at path: String) throws -> Int64 {
    let value = try FileManager.default.attributesOfFileSystem(forPath: path)[.systemFreeSize]
    if let number = value as? Int64 { return number }
    if let number = value as? UInt64 { return Int64(number) }
    if let number = value as? Int { return Int64(number) }
    throw BenchmarkError(description: "free space has an unexpected type: \(String(describing: value))")
}

/// Saving a large file as an attachment, against a copy that reads and writes it. On a filesystem that can clone
/// a file the first is almost instant and uses almost no space. Behind "Saving an attachment from a file" in
/// Performance.md.
func attachmentCopy(_ options: Options) async throws -> BenchmarkResult {
    let mebibytes = options.quick ? 64 : 1024
    let directory = temporaryPath("copy")
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: directory) }

    // Random data, so that nothing is saved by compression or deduplication.
    let source = directory + "/source"
    var generator = SystemRandomNumberGenerator()
    _ = FileManager.default.createFile(atPath: source, contents: nil)
    let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: source))
    for _ in 0..<mebibytes {
        var chunk = Data(count: 1 << 20)
        chunk.withUnsafeMutableBytes { buffer in
            for offset in stride(from: 0, to: buffer.count, by: 8) {
                buffer.storeBytes(of: generator.next(), toByteOffset: offset, as: UInt64.self)
            }
        }
        try handle.write(contentsOf: chunk)
    }
    try handle.close()
    sleep(1)

    let copies = options.quick ? 1 : 3
    var recorderSeconds: [Double] = []
    var recorderSpace: [Double] = []
    for _ in 0..<copies {
        let channel = try Channel(sessionID: lowercaseUUID(), artifactPath: directory + "/artifact-\(lowercaseUUID())")
        try channel.start()
        let attachment = Event(
            parentID: channel.channelID, payload: StructuredResultsRecorder.Attachment(fileName: "copy"))
        try channel.record(event: attachment)
        let before = try freeSpace(at: directory)
        let start = nanoseconds()
        try await channel.save(attachmentWithID: attachment.id, filePath: source)
        recorderSeconds.append(Double(nanoseconds() - start) / 1e9)
        sleep(1)
        recorderSpace.append(Double(before - (try freeSpace(at: directory))) / 1_048_576)
        try await channel.finalize()
    }

    var manualSeconds: [Double] = []
    var manualSpace: [Double] = []
    for round in 0..<copies {
        let destination = directory + "/manual-\(round)"
        let before = try freeSpace(at: directory)
        let start = nanoseconds()
        let input = try FileHandle(forReadingFrom: URL(fileURLWithPath: source))
        _ = FileManager.default.createFile(atPath: destination, contents: nil)
        let output = try FileHandle(forWritingTo: URL(fileURLWithPath: destination))
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty { try output.write(contentsOf: chunk) }
        try input.close()
        try output.close()
        manualSeconds.append(Double(nanoseconds() - start) / 1e9)
        sleep(1)
        manualSpace.append(Double(before - (try freeSpace(at: directory))) / 1_048_576)
    }
    return BenchmarkResult(
        name: "attachment-copy",
        summary: "Saving a \(mebibytes) MiB file of random data as an attachment, against copying it by hand",
        rows: [
            Row(
                id: "channel-save", label: "Channel.save(attachmentWithID:filePath:)",
                metrics: [
                    Metric("time", "s", rounds: recorderSeconds),
                    Metric("free space used", "MiB", rounds: recorderSpace),
                ]),
            Row(
                id: "manual-copy", label: "a copy that reads and writes the bytes",
                metrics: [
                    Metric("time", "s", rounds: manualSeconds), Metric("free space used", "MiB", rounds: manualSpace),
                ]),
        ],
        notes: [
            "Filesystem: \(filesystemType(at: directory)).",
            "The time is the time for the call to return. Neither copy is flushed to disk, and the source was just written, so it is in the page cache, which helps the copy that reads it.",
            "Free space is read a second after each copy, and includes anything else the machine writes meanwhile, so a value near zero, even a slightly negative one, means nothing was copied.",
            "Needs about \(mebibytes * (copies + 2)) MiB of free space in the temporary directory.",
        ]
    )
}
