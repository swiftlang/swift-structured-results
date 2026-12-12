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

let benchmarks: [(name: String, summary: String, run: (Options) async throws -> BenchmarkResult)] = [
    ("write-path", "What recording an event costs, step by step, and how it scales with threads", writePath),
    ("batching", "Recording events in batches", batching),
    ("encoding", "Ways of encoding an event as a line of JSON", encoding),
    ("locking", "Where encoding happens relative to the lock, and which lock (a model of the channel)", locking),
    ("payload-type", "Reading a payload's type through any Payload", payloadType),
    ("attachment-memory", "Peak memory when saving a large buffer, with and without a copy", attachmentMemory),
    ("attachment-copy", "Saving a large file, against a copy that reads and writes it", attachmentCopy),
]

let usage = """
    Usage: ssr-bench list
           ssr-bench run [benchmark ...] [--quick] [--json <file>] [--markdown <file>]
           ssr-bench report <file.json>

    Runs the benchmarks, all of them if none are named. Build with -c release: the numbers from a debug build
    mean little. --quick runs less of each, to check that they work. Results are printed as markdown, and written
    to the files given, which are updated as each benchmark finishes. `report` prints a saved JSON run as markdown.
    """

/// Prints `message` and the usage to standard error, and exits with a failure.
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n\n\(usage)\n".utf8))
    exit(2)
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else { fail("No command given.") }
arguments.removeFirst()

switch command {
case "--help", "-h", "help":
    print(usage)

case "list":
    for benchmark in benchmarks {
        print("\(benchmark.name.padding(toLength: 20, withPad: " ", startingAt: 0)) \(benchmark.summary)")
    }

case "_attachment-worker":
    // Used by attachment-memory, to run one case in a process of its own.
    guard arguments.count == 2, let mebibytes = Int(arguments[1]) else {
        fail("Usage: _attachment-worker <variant> <mebibytes>")
    }
    try await attachmentWorker(variant: arguments[0], mebibytes: mebibytes)

case "run":
    var options = Options()
    var jsonPath: String?
    var markdownPath: String?
    var names: [String] = []
    var iterator = arguments.makeIterator()
    while let argument = iterator.next() {
        switch argument {
        case "--quick": options.quick = true
        case "--json":
            guard let path = iterator.next() else { fail("--json needs a file.") }
            jsonPath = path
        case "--markdown":
            guard let path = iterator.next() else { fail("--markdown needs a file.") }
            markdownPath = path
        case "--help", "-h":
            print(usage)
            exit(0)
        default:
            if argument.hasPrefix("-") { fail("Unknown option \(argument).") }
            guard benchmarks.contains(where: { $0.name == argument }) else { fail("No benchmark named \(argument).") }
            names.append(argument)
        }
    }
    let selected = names.isEmpty ? benchmarks : benchmarks.filter { names.contains($0.name) }
    let environment = captureEnvironment(quick: options.quick)
    if environment.configuration == "debug" {
        FileHandle.standardError.write(
            Data("Warning: this is a debug build, so the numbers mean little. Build with -c release.\n".utf8))
    }

    // The files are written after each benchmark, so a run that fails partway keeps what it measured.
    func save(_ report: BenchmarkReport) throws {
        if let markdownPath { try markdown(report).write(toFile: markdownPath, atomically: true, encoding: .utf8) }
        if let jsonPath {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: URL(fileURLWithPath: jsonPath), options: .atomic)
        }
    }
    var report = BenchmarkReport(environment: environment, benchmarks: [])
    for benchmark in selected {
        FileHandle.standardError.write(Data("Running \(benchmark.name)...\n".utf8))
        do {
            report.benchmarks.append(try await benchmark.run(options))
        } catch {
            FileHandle.standardError.write(Data("\(benchmark.name) failed: \(error)\n".utf8))
            try save(report)
            exit(1)
        }
        try save(report)
    }
    print(markdown(report))

case "report":
    // Prints a saved run as markdown, to refresh the tables without running anything.
    guard let path = arguments.first else { fail("report needs a JSON file.") }
    do {
        let report = try JSONDecoder().decode(BenchmarkReport.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        print(markdown(report))
    } catch {
        fail("Can't read \(path) as a report: \(error)")
    }

default:
    fail("Unknown command \(command).")
}
