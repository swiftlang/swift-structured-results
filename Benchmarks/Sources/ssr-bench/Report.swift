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

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// Where the numbers were taken. It names the kind of machine, not the machine.
struct Environment: Codable, Sendable {
    var date: String
    var machine: String
    var processors: Int
    /// The performance and efficiency cores, where the machine says (Apple silicon).
    var performanceCores: Int?
    var efficiencyCores: Int?
    var operatingSystem: String
    var swift: String
    /// The git revision of the recorder, and whether its sources or manifest differ from it.
    var recorderRevision: String
    var recorderSourcesModified: Bool
    /// `release` or `debug`: numbers from a debug build mean little.
    var configuration: String
    var powerSource: String?
    var lowPowerMode: Bool?
    var thermalState: String
    var temporaryDirectory: String
    var temporaryDirectoryFilesystem: String
    var quick: Bool
}

struct BenchmarkReport: Codable, Sendable {
    /// Changes when the layout of this report does, so that reports can be told apart.
    var schemaVersion = 1
    var environment: Environment
    var benchmarks: [BenchmarkResult]
}

private func output(of command: [String], in directory: String? = nil) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = command
    if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    guard (try? process.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return nil }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

/// The filesystem that `path` is on, where it can be found out.
func filesystemType(at path: String) -> String {
    #if canImport(Darwin)
        var info = statfs()
        guard statfs(path, &info) == 0 else { return "unknown" }
        return withUnsafePointer(to: &info.f_fstypename) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
        }
    #else
        // The mount with the longest path that `path` is under.
        guard let mounts = try? String(contentsOfFile: "/proc/mounts", encoding: .utf8) else { return "unknown" }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        var best: (length: Int, type: String)?
        for line in mounts.split(separator: "\n") {
            let fields = line.split(separator: " ")
            guard fields.count >= 3 else { continue }
            let mountPoint = String(fields[1])
            let isUnder = mountPoint == "/" || resolved == mountPoint || resolved.hasPrefix(mountPoint + "/")
            if isUnder, mountPoint.count >= (best?.length ?? 0) { best = (mountPoint.count, String(fields[2])) }
        }
        return best?.type ?? "unknown"
    #endif
}

private func machineName() -> String {
    #if os(macOS)
        return output(of: ["sysctl", "-n", "machdep.cpu.brand_string"]) ?? "unknown"
    #else
        if let cpuinfo = try? String(contentsOfFile: "/proc/cpuinfo", encoding: .utf8),
            let line = cpuinfo.split(separator: "\n").first(where: { $0.hasPrefix("model name") }),
            let name = line.split(separator: ":", maxSplits: 1).last,
            !name.trimmingCharacters(in: .whitespaces).isEmpty
        {
            return name.trimmingCharacters(in: .whitespaces)
        }
        // Where /proc/cpuinfo has no model name, as on Arm, lscpu may.
        if let lscpu = output(of: ["lscpu"]),
            let line = lscpu.split(separator: "\n").first(where: { $0.hasPrefix("Model name:") }),
            let name = line.split(separator: ":", maxSplits: 1).last
        {
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, trimmed != "-" { return trimmed }
        }
        var info = utsname()
        uname(&info)
        let architecture = withUnsafePointer(to: &info.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 65) { String(cString: $0) }
        }
        return "unknown (\(architecture))"
    #endif
}

private func operatingSystemName() -> String {
    #if os(macOS)
        if let name = output(of: ["sw_vers", "-productName"]),
            let version = output(of: ["sw_vers", "-productVersion"]),
            let build = output(of: ["sw_vers", "-buildVersion"])
        {
            return "\(name) \(version) (\(build))"
        }
        return "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
    #else
        if let release = try? String(contentsOfFile: "/etc/os-release", encoding: .utf8),
            let line = release.split(separator: "\n").first(where: { $0.hasPrefix("PRETTY_NAME=") })
        {
            var info = utsname()
            uname(&info)
            let kernel = withUnsafePointer(to: &info.release) {
                $0.withMemoryRebound(to: CChar.self, capacity: 65) { String(cString: $0) }
            }
            return line.dropFirst("PRETTY_NAME=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                + ", kernel " + kernel
        }
        return ProcessInfo.processInfo.operatingSystemVersionString
    #endif
}

/// Where the numbers were taken: the machine, the toolchain, and what is known about its state while they were.
func captureEnvironment(quick: Bool) -> Environment {
    let swiftLine = output(of: ["swift", "--version"])?.split(separator: "\n").first.map(String.init) ?? "unknown"

    // The recorder is the package that contains this one. Only its sources and manifest change what is measured.
    let packageDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .path
    let revision = output(of: ["git", "rev-parse", "--short", "HEAD"], in: packageDirectory) ?? "unknown"
    let modified =
        !(output(of: ["git", "status", "--porcelain", "--", "Sources", "Package.swift"], in: packageDirectory) ?? "")
        .isEmpty

    var performanceCores: Int?
    var efficiencyCores: Int?
    var powerSource: String?
    var lowPowerMode: Bool?
    #if os(macOS)
        performanceCores = output(of: ["sysctl", "-n", "hw.perflevel0.logicalcpu"]).flatMap(Int.init)
        efficiencyCores = output(of: ["sysctl", "-n", "hw.perflevel1.logicalcpu"]).flatMap(Int.init)
        if let battery = output(of: ["pmset", "-g", "batt"])?.split(separator: "\n").first {
            powerSource =
                battery.contains("AC Power")
                ? "AC power" : (battery.contains("Battery Power") ? "battery" : String(battery))
        }
        lowPowerMode = output(of: ["pmset", "-g"]).map { text in
            text.split(separator: "\n").contains {
                $0.contains("lowpowermode") && $0.trimmingCharacters(in: .whitespaces).hasSuffix("1")
            }
        }
    #endif
    #if canImport(Darwin)
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unknown"
        }
    #else
        let thermal = "not reported on this platform"
    #endif
    #if DEBUG
        let configuration = "debug"
    #else
        let configuration = "release"
    #endif
    return Environment(
        date: ISO8601DateFormatter().string(from: Date()),
        machine: machineName(),
        processors: ProcessInfo.processInfo.activeProcessorCount,
        performanceCores: performanceCores,
        efficiencyCores: efficiencyCores,
        operatingSystem: operatingSystemName(),
        swift: swiftLine,
        recorderRevision: revision,
        recorderSourcesModified: modified,
        configuration: configuration,
        powerSource: powerSource,
        lowPowerMode: lowPowerMode,
        thermalState: thermal,
        temporaryDirectory: NSTemporaryDirectory(),
        temporaryDirectoryFilesystem: filesystemType(at: NSTemporaryDirectory()),
        quick: quick
    )
}

private func format(_ value: Double) -> String {
    switch abs(value) {
    case 100...: return String(format: "%.0f", value)
    case 10...: return String(format: "%.1f", value)
    case 1...: return String(format: "%.2f", value)
    case 0.01...: return String(format: "%.3f", value)
    default: return String(format: "%.4f", value)
    }
}

/// The report as markdown, with a table for each benchmark.
func markdown(_ report: BenchmarkReport) -> String {
    let environment = report.environment
    let cores =
        environment.performanceCores.map {
            "\($0) performance and \(environment.efficiencyCores ?? 0) efficiency cores"
        }
        ?? "\(environment.processors) processors"
    var state = ["thermal state \(environment.thermalState)"]
    if let power = environment.powerSource { state.append(power) }
    if environment.lowPowerMode == true { state.append("low power mode on") }
    var text = """
        # Benchmark results

        Taken on \(environment.date): \(environment.machine), \(cores), \(environment.operatingSystem), \
        \(environment.swift), a \(environment.configuration) build of recorder revision \(environment.recorderRevision)\
        \(environment.recorderSourcesModified ? " with changes to its sources" : ""). \
        The temporary directory is on a \(environment.temporaryDirectoryFilesystem) filesystem. \
        The machine was in these states: \(state.joined(separator: ", ")).\(environment.quick ? " This was a quick run, which checks that the benchmarks work and measures little." : "")

        Each number is the median of the rounds, and the JSON has the value of each round.


        """
    for result in report.benchmarks {
        text += "## \(result.name)\n\n\(result.summary).\n\n"
        let names = result.rows.flatMap { $0.metrics.map { "\($0.name) (\($0.unit))" } }.reduce(into: [String]()) {
            if !$0.contains($1) { $0.append($1) }
        }
        text += "| Case | " + names.joined(separator: " | ") + " |\n"
        text += "|---|" + names.map { _ in "---:|" }.joined() + "\n"
        for row in result.rows {
            let cells = names.map { name in
                row.metrics.first { "\($0.name) (\($0.unit))" == name }.map { format($0.value) } ?? ""
            }
            text += "| \(row.label) | " + cells.joined(separator: " | ") + " |\n"
        }
        for note in result.notes { text += "\n\(note)" }
        text += "\n\n"
    }
    return text
}
