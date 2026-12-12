# swift-structured-results

A common set of APIs for recording the results of build, test, and other software development activities in a unified
format, with tooling for processing the data. The design is described in the proposal,
[0001 - Swift Structured Results](Documentation/Proposals/0001-swift-structured-results.md).

## Status

Implemented so far:

- The `StructuredResultsRecorder` module: events, payloads, attachments, channels, and the artifact layout.
- JSON Schemas for the stream header, events, predefined payloads, and manifest, with tests that check them against
  what the recorder writes.

Not yet implemented: the Reader module and `ssrtool`, which a separate proposal will cover. The format and the Swift
APIs are experimental. All versions in the format are `0.1.0` and may change incompatibly until `1.0.0`.

## Requirements

Swift 6.3 or later (the package declares tools version 6.3) on macOS 14, iOS 17, tvOS 17, watchOS 10, visionOS 1,
Mac Catalyst 17, and Linux. It is tested on macOS and Linux with Swift 6.3, 6.4 and a nightly toolchain, and doesn't
build with Swift 6.2 or earlier. Windows is not supported yet: the file, lock, and clock code uses POSIX
calls.

## Recording results

A producer creates a `Channel`, starts it, records events and saves attachments through it, and finalizes it. The
data is written to an artifact directory, one event file per channel.

```swift
import Foundation
import StructuredResultsRecorder

// Every producer in a session shares its identifier, a lowercase UUID.
let sessionID = UUID().uuidString.lowercased()

let channel = try Channel(sessionID: sessionID, artifactPath: "results")
try channel.start()

let test = Event(parentID: channel.channelID, payload: Start(message: "testLogin"))
try channel.record(event: test)

let log = Event(parentID: test.id, payload: Attachment(fileName: "console.log"))
try channel.record(event: log)
try await channel.save(attachmentWithID: log.id, bytes: Array(consoleOutput.utf8))

try channel.record(event: Event(parentID: test.id, payload: Completion(outcome: .failed, message: "Login button not found")))
try await channel.finalize()
```

Some things to know:

- A started channel must be finalized. Debug builds assert if one is released without it.
- `record(events:)` records several events at once, which costs less per event.
- Events are checked as they are recorded: identifiers must be lowercase UUIDs and unique, and an event's parent
  must already be in the same stream.
- The recorder doesn't read event streams. That is for the Reader, once it exists.

## Layout

| Path | Contents |
|---|---|
| `Sources/StructuredResultsRecorder` | The recorder |
| `Tests/StructuredResultsRecorderTests` | Tests of the recorder |
| `SchemaValidation` | A separate package that checks the schemas against recorder output |
| `Benchmarks` | A separate package of benchmarks, which can be run again to check or refresh the numbers in the performance notes |
| `Documentation/Proposals` | The proposal |
| `Documentation/Schema` | The JSON Schemas, and how to use them |
| `Documentation/Notes` | Measurements behind some of the design choices |

## Building and testing

```
swift build
swift test
```

The schema tests are in a package of their own, because the JSON Schema validator they use needs macOS 15 and depends on
swift-syntax. Keeping them separate leaves the recorder with no dependencies. They need network access the first time, to fetch those packages.

```
cd SchemaValidation
swift test
```

Both packages' tests also pass on Linux, for example in the `swift:latest` container. The schema tests load the
schemas from `Documentation/Schema`, so run them from a checkout that contains it.

The benchmarks are another package, built in release mode. See [its README](Benchmarks/README.md).

```
cd Benchmarks
swift run -c release ssr-bench run --quick
```

To measure test coverage:

```
swift test --enable-code-coverage
```

## Documentation

- [Proposal](Documentation/Proposals/0001-swift-structured-results.md)
- [JSON Schemas](Documentation/Schema/README.md)
- [Performance notes](Documentation/Notes/Performance.md), and the [benchmarks](Benchmarks/README.md) behind them
