# 0003 - Diagnostics and Test Payloads

[0001 - Swift Structured Results](0001-swift-structured-results.md) described the core of Structured Results: events, payloads, attachments, sessions, and channels. It deferred payloads that model data for specific domains to later proposals. This proposal introduces the first of them: a set of payloads for test-related concepts, and one, `Diagnostic`, intended to serve as a building block for issues such as test failures, compiler failures and warnings, and general errors surfacing in a broad range of contexts.

As in 0001, this document describes the proposed design direction and isn't a conformance specification (see [About This Proposal](0001-swift-structured-results.md#about-this-proposal)). The payload versions in this proposal are `0.1.0` because the format may still change incompatibly, and they will move to `1.0.0` together with the versions described in 0001.

## Overview

### Motivation

Results producers such as test frameworks and build systems report their results in their own formats, with their own names for what are mostly the same things: a test's identity, outcomes of test executions, compiler errors and warnings, etc. Consumers that want results from jobs involving multiple subsystems, for example a project that uses both Swift Testing and PyTest, need to interpret each separately, and the results can't be easily compared or combined.

The payloads in this proposal address this. The testing payloads are intended to be flexible enough for adoption by all test results data producers, regardless of how they define and execute tests. They include the basic properties that most test frameworks report, such as a test's identity, its name, where it's declared, and the outcome of each execution. Frameworks generally report these in similar ways even when they name them differently, so one set of payloads can describe the results of all of them. Properties specific to a framework, such as those of Swift Testing, XCTest, or JUnit, are added by extending the base payloads, using the [payload extension](0001-swift-structured-results.md#payload-extension) mechanism described in 0001.

`Diagnostic` does the same for issues. It's a small base payload for something a producer observed, whatever its source, and producers can extend it with the data specific to their domain.

### Modelling

This proposal introduces the following payloads:

- `Diagnostic` - reports something a producer observed while doing its work, such as a failed expectation or a warning. It's an instant event and can be used as is or be extended.
- `Test` - declares a test, independent of any particular execution of it.
- `TestRun` - describes one execution of a test. It's a span, so it extends the `Start` payload.
- `TestRunCompletion` - closes a `TestRun` with a test-specific outcome, such as skipped or expected failure. It extends the `Completion` payload.

A `Test` and its `TestRun` events aren't linked through the event tree, which is constructed with UUIDs. Instead, they share a semantically meaningful test identifier, `Test.ID`, which a consumer uses to associate runs with tests and also to derive the test hierarchy, for test systems that have that structure.

The payloads have some properties that are defined by a small set of shared types. These are plain `Codable` values, not payloads: they have no `payloadType` and never appear as an event's payload. `SourceLocation` and `ErrorInfo` are examples. Payloads use them, but they aren't specific to any payload. Any current or future payload, including payloads defined outside this proposal, can use them, and later proposals are expected to add more.

### Considerations

The payloads and shared types in this proposal ship in the `StructuredResultsRecorder` module, so they follow the same rule as the Recorder APIs in 0001 (see [Considerations](0001-swift-structured-results.md#considerations)): their APIs use only standard library types. For example, they don't use `Date`, `URL`, or `UUID`. As described in 0001, this lets producers at every level of the stack adopt them, including Swift Testing when it tests Foundation.

The enumerations in these payloads can gain cases in later minor versions. A consumer that reads a value it doesn't recognize doesn't fail to decode the event. It keeps the raw string and interprets the value as described where each enumeration is introduced.

### Requirements

This proposal targets Swift 6 and the following platforms: macOS 14.0, iOS 17.0, tvOS 17.0, watchOS 10.0, visionOS 1.0, and Mac Catalyst 17.0, each and later, as well as Linux and Windows.

---

## Detailed Approach

The remainder of the document describes each payload and how they fit together:

- Shared Types - types used by the payloads that aren't tied to any one of them.
- Diagnostic - reporting something observed during the work.
- Tests and Test Runs - the `Test`, `Test.ID`, and `TestRun` concepts, their roles, and how they relate.
- Completions for TestRuns - recording the outcome of a test run.
- Test Hierarchy - how consumers organize tests, and how runs relate to them.
- Extending Test and TestRun - adding framework-specific data, such as parameterized test arguments.
- Deriving Test Identifiers - how to build a `Test.ID` from common test frameworks.

---

### Shared Types

Shared types describe concepts that aren't specific to one payload, such as where something is in source code or the details of an error. They're declared at the top level of the Recorder module and can be freely used. A shared type has a single definition and the same encoding in every payload that uses it, such as `SourceLocation` in `Diagnostic` and in `Test`, so a change to a shared type is a change for every payload that uses it. The Recorder declares them as:

```swift
public struct SourceLocation: Codable, Sendable {
    public let filePath: String?
    public let line: Int?
    public let column: Int?

    public init(filePath: String? = nil, line: Int? = nil, column: Int? = nil)
}

public struct SourceFrame: Codable, Sendable {
    public let address: String
    public let symbolName: String?
    public let symbolOffset: UInt64?
    public let location: SourceLocation?

    public init(
        address: String,
        symbolName: String? = nil,
        symbolOffset: UInt64? = nil,
        location: SourceLocation? = nil
    )
}

public struct ErrorInfo: Codable, Sendable {
    public let code: Int?
    public let domain: String?
    public let description: String?

    public init(code: Int? = nil, domain: String? = nil, description: String? = nil)
}
```

- `SourceLocation` - a position in source code: the `filePath`, `line`, and `column`, each optional. The path is as the producer reports it and can be relative or absolute. A consumer interprets a relative path against whatever root it knows. Lines and columns are 1-based.
- `SourceFrame` - one frame of a call stack: its `address`, a hexadecimal string with a `0x` prefix, and optionally a `symbolName`, a `symbolOffset`, and a `location`. The `symbolOffset` is in bytes from the start of the symbol.
- `ErrorInfo` - details of an error: its `code`, `domain`, and `description`, each optional. The `description` is a human-readable description of the error.

A shared type with every field absent carries no information. Producers omit the property that would hold it instead of writing an empty value.

Shared types have no version of their own, because only payloads are versioned. A shared type is part of the payloads that use it, so the version of each such payload covers it. When a shared type changes, every payload that uses it must account for the change in its own version, following the compatibility rule in [Versioning](0001-swift-structured-results.md#versioning) in 0001. Because several payloads can share one type, a change to `SourceLocation` affects `Diagnostic` and `Test` together, and also `SourceFrame`, which embeds it. The built-in payloads are updated together, and they reach `1.0.0` together.

Once the format reaches `1.0.0`, shared types change only additively: a field added to a shared type must be optional or have a default value, and fields aren't removed, renamed, or retyped. A change that can't be additive is a new type. Before `1.0.0`, shared types may change incompatibly, so payload authors outside this package should pin the version of the package they build against. A payload author has the same responsibility for any plain type their payload embeds: the payload's version must reflect changes to the types nested within it.

Shared types can't be extended by vendors the way payloads are. A vendor with a payload that needs more data than a shared type provides extends the payload that holds it.

---

### Diagnostic

A `Diagnostic` reports something a producer observed while doing its work, such as a failed test expectation, a build error, or a warning. It's deliberately small: it carries what most producers can report and can be used as is. Producers, later proposals, and frameworks that need more can extend it with data specific to their domain, for example an Xcode extension adding an issue category and a detailed description. A diagnostic is an instant event, so it doesn't extend `Start`, and its parent is the event it's related to, such as the `TestRun` in which an expectation failed. The Recorder declares the payload as:

```swift
public struct Diagnostic: Payload, Sendable {
    public static let payloadTypeName = "Diagnostic"
    public static let version: String? = "0.1.0"

    public let severity: Severity
    public let message: String?
    public let error: ErrorInfo?
    public let sourceLocation: SourceLocation?
    public let callStack: [SourceFrame]?

    public init(
        severity: Severity,
        message: String? = nil,
        error: ErrorInfo? = nil,
        sourceLocation: SourceLocation? = nil,
        callStack: [SourceFrame]? = nil
    )
}

// Related Types:
extension Diagnostic {
    public enum Severity: String, Codable, Sendable {
        case info
        case warning
        case error
        case fault
        case unknown
    }
}
```

`SourceLocation`, `ErrorInfo`, and `SourceFrame` are shared types; see Shared Types.

- `severity` - how serious the diagnostic is:
  - `info` - an informational message, either standing alone or providing additional context for a parent diagnostic.
  - `warning` - a problem that doesn't fail the work.
  - `error` - a problem with the work being reported, such as a failed expectation or a compile error.
  - `fault` - a failure of a process or component involved in the work, possibly not the producer itself. Examples are a crash of another process that the producer observed, a tool that died, or a lost device connection.
  - `unknown` - stands in for a value the consumer doesn't recognize. Producers don't write it, and consumers keep the raw string.

  The cases are ordered by increasing severity, from `info` to `fault`, so a consumer can filter at a threshold. `unknown` isn't part of the order.
- `message` - a human-readable summary of what happened. Optional.
- `error` - details of an error associated with the diagnostic, such as one thrown by a test: its `code`, `domain`, and `description`, each optional. The `message` and the error's `description` may be identical. Optional.
- `sourceLocation` - where in the project's source code the diagnostic was raised, such as the line of a failed expectation. Optional.
- `callStack` - the stack frames leading to the diagnostic, innermost frame first. Each frame has an `address`, and optionally a `symbolName`, a `symbolOffset`, and a `location`. Optional.

A diagnostic doesn't determine the outcome of its parent, and a consumer doesn't derive an outcome from diagnostics. The parent's outcome is reported by its `Completion`, and producers have broad discretion over the `Outcome` and `testOutcome` they report, whatever diagnostics they record. A `TestRun` closed as `passed` can therefore contain `error` diagnostics, for example for an issue that was expected. Severity describes the problem itself, and whether it was expected is carried by the run's `testOutcome` (see Completions for TestRuns) or by an extension of `Diagnostic`.

```json
{
  "severity": "error",
  "message": "Expectation failed: (order.toppings → []).contains(.cheese)",
  "sourceLocation": { "filePath": "FoodTruckTests/LunchMenuTests.swift", "line": 18, "column": 5 },
  "callStack": [
    {
      "address": "0x0000000104a3c2f8",
      "symbolName": "LunchMenuTests.burritoPreparationIncludesCheese()",
      "symbolOffset": 212,
      "location": { "filePath": "FoodTruckTests/LunchMenuTests.swift", "line": 18, "column": 5 }
    }
  ]
}
```

---

### Tests and Test Runs

Three concepts work together to describe test results, each with a different role:

- `Test` - a payload that declares a test, independent of any particular execution of it. It's recorded as an instant event.
- `Test.ID` - the identifier of a test, an array of strings. It is meaningful, stable, and determined by the producer - it is not a UUID.
- `TestRun` - a single execution of a test, recorded as a span with a testing-specific outcome.

A `Test` and associated `TestRun` events aren't connected through the event tree. Both have the same `Test.ID`, and that shared identifier is how a consumer matches each run to the test it executed. The following sections describe each concept in turn, and then how they work together.

#### Test

In Structured Results, a `Test` is a repeatable unit of code or sequence of actions used to verify some behavior. This could be an `@Test func foodTruckExists()` function in Swift Testing, a `def test_food_truck_exists()` function in PyTest, or even a manual test case sequence. The Recorder declares the payload as:

```swift
public struct Test: Payload, Sendable {
    public static let payloadTypeName = "Test"
    public static let version: String? = "0.1.0"

    public let kind: Kind
    public let testID: Test.ID
    public let name: String?
    public let tags: [String]?
    public let sourceLocation: SourceLocation?

    public init(
        kind: Kind = .case,
        testID: Test.ID,
        name: String? = nil,
        tags: [String]? = nil,
        sourceLocation: SourceLocation? = nil
    )
}

// Related Types:
extension Test {
    public enum Kind: String, Codable, Sendable {
        case target
        case suite
        case `case`
    }
}
```

- `kind` - what the test represents: a single test `.case`, a `.suite` of tests, or a `.target`, the build target that contains a group of test source files. Not every system has build targets, so `.target` isn't expected, and a `testID` doesn't need to begin with one. The initializer defaults to `.case`, and a consumer that reads a kind it doesn't recognize treats it as `.case`. The test hierarchy comes from the `testID`, not the kind, so this doesn't change it.
- `testID` - identifies the test, independent of any particular execution of it. It's present on both `Test` and `TestRun`; see Test Identifiers.
- `name` - the name of the test, which might be the same as the test function or a more descriptive string. Optional.
- `tags` - user defined labels associated with the test. Optional.
- `sourceLocation` - where the test is declared in a project's source code. Optional.

```json
{
  "kind": "case",
  "testID": ["FoodTruckTests", "LunchMenuTests", "burritoPreparationIncludesCheese()"],
  "name": "Verify that burrito preparation includes cheese",
  "tags": ["handhelds", "mains"],
  "sourceLocation": { "filePath": "FoodTruckTests/LunchMenuTests.swift", "line": 12, "column": 3 }
}
```

#### Test Identifiers

A test identifier is shared by a `Test` and all of its runs, and doesn't depend on any particular execution. It appears on the `Test` payload and on every `TestRun` payload. In the Swift implementation it's the `Test.ID` type:

```swift
extension Test {
    public typealias ID = [String]
}
```

`testID` is an array of strings:

- Its components reflect the test's position in its hierarchy, ordered from outermost to innermost. For example, module, suite, then function: `["AppModule", "ExampleSuite", "exampleTest()"]`.
- It can have a single component when the framework has no hierarchy: `["test_login"]`.
- It has at least one component, and no component is empty. A `testID` that doesn't meet this is invalid.
- It's compared with another by exact, component-wise string equality, with no normalization.
- It must be stable. The same test should produce the same `testID` across runs, machines, and sessions, so results can be compared over time. It should not include run-specific data: arguments, iteration numbers, devices, timestamps, or random values.
- Unlike an event identifier, it isn't a UUID. It's chosen by the producer, and is usually derived directly from the test framework's own test identifier.

In JSON, the identifier appears as a property of both `Test` and `TestRun`:

```json
"testID": ["FoodTruckTests", "LunchMenuTests", "burritoPreparationIncludesCheese()"]
```

Approaches for deriving test identifiers from various testing systems are explored in Deriving Test Identifiers.

#### TestRun

A `TestRun` is a single execution of a `Test`. A session may contain multiple runs of the same test, either as repetitions, executions with varying inputs, executions on different devices, or executions with different configurations such as environment variables, localizations, or code sanitizers. A `TestRun` is a span, so it extends `Start`. The Recorder declares the payload as:

```swift
public struct TestRun: Payload<Start>, Sendable {
    public static let payloadTypeName = "TestRun"
    public static let version: String? = "0.1.0"

    public let base: Start
    public let testID: Test.ID
    public let iteration: Int?

    public init(base: Start = Start(), testID: Test.ID, iteration: Int? = nil)
}
```

- `base` - the `Start` payload that `TestRun` extends.
- `testID` - identifies the test being run. Also found on the `Test` payload.
- `iteration` - when a test is repeated, the ordinal of the iteration being reported, starting at 1. Optional.

```json
{
  "base": {},
  "testID": ["FoodTruckTests", "LunchMenuTests", "burritoPreparationIncludesCheese()"],
  "iteration": 1
}
```

#### Declaring Tests and Running Them

A `Test` says what exists and a `TestRun` says what happened. One `Test` can have any number of runs, and each run closes with its own outcome.

A `Test` must be recorded before any `TestRun` with the same `testID` in the same stream. The Recorder's `Channel` rejects a `TestRun` whose `testID` hasn't been declared earlier in its own stream, and consumers may ignore such a `TestRun`. To enforce this, the channel remembers the identifiers of the tests it has recorded. Producers whose runs are recorded in a different stream from the declarations, such as a nested channel for a test runner on a device, declare the tests they run in their own stream. Within that requirement, test payloads fit producers that find and run tests in different ways. Some frameworks, such as Swift Testing, have a discovery phase: they declare every `Test` together, before any test runs, and then record a `TestRun` for each execution. Others declare each test just before they run it. Both are valid.

The following events declare a test and record two runs of it, one for each iteration (`monotonicTime` omitted for brevity):

```json
{"id":"7d1c2a40-93e5-4b1f-a0c6-5e2f8d9b3a11","parentID":"c0ffee00-1b0a-4998-8877-665544332211","timestamp":1757548800.1,"payloadType":[{"name":"Test","version":"0.1.0"}],"payload":{"kind":"case","testID":["FoodTruckTests","LunchMenuTests","burritoPreparationIncludesCheese()"]}}
{"id":"e4a0b7c2-1d36-4f58-8b9e-62c7a1f40d93","parentID":"c0ffee00-1b0a-4998-8877-665544332211","timestamp":1757548800.5,"payloadType":[{"name":"Start","version":"0.1.0"},{"name":"TestRun","version":"0.1.0"}],"payload":{"base":{},"testID":["FoodTruckTests","LunchMenuTests","burritoPreparationIncludesCheese()"],"iteration":1}}
{"id":"2b9f6e18-c4d7-4a03-9e51-f8a3d0c7b624","parentID":"c0ffee00-1b0a-4998-8877-665544332211","timestamp":1757548801.2,"payloadType":[{"name":"Start","version":"0.1.0"},{"name":"TestRun","version":"0.1.0"}],"payload":{"base":{},"testID":["FoodTruckTests","LunchMenuTests","burritoPreparationIncludesCheese()"],"iteration":2}}
```

All three events share one `testID`, so a consumer knows that both runs executed the declared test, even though neither run refers to the `Test`'s event id. The runs in this example aren't closed yet. Completions for TestRuns describes how they are.

A `Test` with no `TestRun` doesn't indicate why the test didn't run: it may be disabled, may not have been selected, or the producer may have ended before running it.

A session can contain more than one `Test` with the same `testID`, for example when several producers, or several channels of one producer, each declare the tests they run. Producers should keep the properties of a `Test` the same across every declaration of a `testID`. When declarations differ, how to resolve the differences is left to the consumer.

---

### Completions for TestRuns

`TestRun` is a span that extends `Start` and is paired with an extension of `Completion` named `TestRunCompletion`. This allows test runs to record a result that is idiomatic to the testing domain, alongside the primary `Outcome` that is common to all spans. In addition to passed and failed, test systems often have concepts such as skipping a test or an expected failure. A `TestRunCompletion` keeps the base outcome and adds a `testOutcome` that expresses them. The Recorder declares the payload as:

```swift
public struct TestRunCompletion: Payload<Completion>, Sendable {
    public static let payloadTypeName = "TestRunCompletion"
    public static let version: String? = "0.1.0"

    public let base: Completion
    public let testOutcome: TestOutcome

    public init(completionMessage: String? = nil, testOutcome: TestOutcome)
}

// Related Types:
extension TestRunCompletion {
    public enum TestOutcome: String, Codable, Sendable {
        case passed
        case failed
        case skipped
        case expectedFailure
        case interrupted
        case unknown
    }
}
```

- `base` - the `Completion` payload that `TestRunCompletion` extends. The initializer creates it, deriving its `outcome` from `testOutcome` (see Outcome Mapping) so the two can't disagree, and passes `completionMessage` to its `message`. The initializer traps if `testOutcome` is `.unknown`, which is only for decoding values a consumer doesn't recognize and isn't for producers.
- `testOutcome` - the result of the test run:
  - `passed` - the test ran and met all of its expectations.
  - `failed` - the test ran and at least one expectation failed, or it ended with an unexpected error.
  - `skipped` - the test started and its own code decided at run time, based on dynamic conditions, not to proceed, for example a skip raised by the test. A test that is disabled and never scheduled isn't skipped. It has no `TestRun` at all.
  - `expectedFailure` - the test failed in a way that was marked as expected, for example with `withKnownIssue` in Swift Testing or `XCTExpectFailure` in XCTest.
  - `interrupted` - the test didn't finish, for example because it was cancelled.
  - `unknown` - stands in for a value the consumer doesn't recognize. Producers don't write it, and consumers keep the raw string.

A consumer that reads a `testOutcome` it doesn't recognize decodes it as `unknown` and can present it together with `base.outcome`. It shouldn't describe the run as passed or failed from `base.outcome` alone, although `base.outcome` remains usable for a tally of passes and failures.

A `TestRun` must be closed by an event whose payload is a `TestRunCompletion` or an extension of it, that is, whose `payloadType` begins `[Completion, TestRunCompletion]` followed by any further components. As a `Completion`, a `TestRunCompletion`'s parent must be the `TestRun` span it closes. A `TestRun` can't be closed by a plain `Completion`, or by any other event whose payload type doesn't begin that way. The Recorder's `Channel` rejects such an event when it's recorded, and consumers may ignore it, in which case the `TestRun` is treated as not completed, like any span without a `Completion`. To enforce this, the channel remembers the payload type of each open span.

When `finalize()` closes spans that are still open (see [Lifecycle](0001-swift-structured-results.md#lifecycle) in 0001), it records a `TestRunCompletion` with `testOutcome` `interrupted` for each open `TestRun`, and a plain `Completion` for other spans.

For example, the completion of a skipped test run:

```json
{
  "base": {
    "outcome": "succeeded",
    "message": "Not supported in this configuration"
  },
  "testOutcome": "skipped"
}
```

#### Outcome Mapping

Each `TestOutcome` other than `unknown` corresponds to one `Outcome`. The `TestRunCompletion` initializer sets the base outcome to the value in the following table, so Swift producers can't record an inconsistent pair. Producers that write the stream without the Recorder must set it themselves, and a `TestRunCompletion` whose base outcome doesn't match its `testOutcome` is invalid. This doesn't apply to `unknown`, which producers don't write.

| `testOutcome` | `base.outcome` |
|---|---|
| `passed` | `succeeded` |
| `failed` | `failed` |
| `skipped` | `succeeded` |
| `expectedFailure` | `succeeded` |
| `interrupted` | `interrupted` |

Expected failures and skipped tests map to `succeeded` because neither is a problem with the run: an expected failure is the outcome the test was marked to have, and a skip is a decision made by the test itself at run time. Only `failed` and `interrupted` runs are reported as problems. The `testOutcome` tells these apart.

---

### Test Hierarchy

Tests are organized into a hierarchy of suites and cases, and runs are organized separately.

#### Test Hierarchy Rules

Consumers build the test hierarchy from the `testID` of `Test` events alone. The event tree carries no information about it, and the parent event of a `Test` isn't consulted. A test's parent is the test whose `testID` is the same array without its last component. For example, the parent of `["FoodTruckTests", "LunchMenuTests", "burritoPreparationIncludesCheese()"]` is `["FoodTruckTests", "LunchMenuTests"]`. A test whose `testID` has a single component has no parent and is at the top level of the test hierarchy. A producer whose tests all have single-component identifiers produces a flat list of tests, and a producer whose framework has a hierarchy encodes it in the `testID`. See Test hierarchy from event parentage under Alternatives Considered for the reasoning.

If no `Test` declares the parent's identifier, the consumer still places the test under it, as an implied level of the hierarchy. An implied level is a grouping node with no declared kind and no other properties, and a consumer doesn't assume it is a suite or a target. A producer that wants a level to have a kind, a name, or a source location declares a `Test` for it. An implied level has no runs, because a run requires an earlier declaration of its test.

#### Test Run Hierarchy

There's no restriction on how `TestRun` events are organized. A run's parent can be any event in the same stream, as described in [Event Tree](0001-swift-structured-results.md#event-tree) in 0001. Generally, a run tree mirrors execution - the run of a test case is the child of the run of the suite that contains it - but this isn't required.

The outcome of a suite's `TestRun` is whatever its producer reports. It isn't required to be derived from the runs of the tests the suite contains. Aggregating results across the hierarchy is left to consumers.

#### Examples

A producer with a discovery phase, such as Swift Testing, declares its tests first and then runs them. In the following example, the declarations are recorded under the channel and each run is recorded under the run that executed it:

```
channel
├─ test (suite)   ["FoodTruckTests", "LunchMenuTests"]
├─ test (case)    ["FoodTruckTests", "LunchMenuTests", "burritoPreparationIncludesCheese()"]
├─ test (case)    ["FoodTruckTests", "LunchMenuTests", "tacoShellIsCrispy()"]
└─ run            ["FoodTruckTests", "LunchMenuTests"]
   ├─ run         ["FoodTruckTests", "LunchMenuTests", "burritoPreparationIncludesCheese()"]
   │  └─ test run completion    passed
   ├─ run         ["FoodTruckTests", "LunchMenuTests", "tacoShellIsCrispy()"]
   │  └─ test run completion    skipped
   └─ test run completion       passed
```

Every `testID` has more than one component except the outermost, so each test's parent is its `testID` without the last component:

| Test | Parent |
|---|---|
| `["FoodTruckTests", "LunchMenuTests", "burritoPreparationIncludesCheese()"]` | `["FoodTruckTests", "LunchMenuTests"]` |
| `["FoodTruckTests", "LunchMenuTests", "tacoShellIsCrispy()"]` | `["FoodTruckTests", "LunchMenuTests"]` |
| `["FoodTruckTests", "LunchMenuTests"]` | `["FoodTruckTests"]`, an implied level |
| `["FoodTruckTests"]` | none (not declared, but implied by the rows above) |

A producer that declares the test target would record `["FoodTruckTests"]` as a `Test` with `kind: .target`. The rules don't change: it has no parent and sits at the top level.

A producer without a discovery phase declares each test just before it runs it. In the following example, the producer records each `Test` next to its run:

```
channel
├─ test (suite)   ["checkout_flow"]
└─ run            ["checkout_flow"]
   ├─ test (case) ["checkout_flow", "apply_coupon"]
   ├─ run         ["checkout_flow", "apply_coupon"]
   │  └─ test run completion    failed
   └─ test run completion       failed
```

The `apply_coupon` test is placed under `checkout_flow` because its `testID` begins with that identifier. Where the `Test` events are recorded in the event tree doesn't affect the test hierarchy, and neither does the run of `apply_coupon` being a child of the run of `checkout_flow`.

---

### Extending Test and TestRun

`Test` and `TestRun` don't include some common concepts such as parameterized testing. That is because many test frameworks have these features but implement and model them in different ways. In parameterized tests, Swift Testing, PyTest, and JUnit each describe arguments differently. Producers that want to include results from such features should extend `Test` or `TestRun`. In the case of parameterized tests, since arguments belong to a single execution of a test they should be modelled using an extension of `TestRun`. The `Test.ID` will be the same for every set of argument values, so each set describes a run of the test, not a distinct test. The following example shows the mechanism as a proof of concept rather than a complete implementation of parameterized tests:

```swift
struct ParameterizedTestRun: Payload<TestRun> {
    static let payloadTypeName = "com.example.ParameterizedTestRun"
    static let version: String? = nil

    var base: TestRun
    var arguments: [String: String]
}
```

```json
{
  "payloadType": [
    { "name": "Start", "version": "0.1.0" },
    { "name": "TestRun", "version": "0.1.0" },
    { "name": "com.example.ParameterizedTestRun" }
  ],
  "payload": {
    "base": {
      "base": {},
      "testID": ["FoodTruckTests", "LunchMenuTests", "toppingCount(_:)"]
    },
    "arguments": { "magicNumber": "7" }
  }
}
```

---

### Deriving Test Identifiers

A `testID` is derived from the identifier the test framework already uses. The derivation:

- splits on the framework's own hierarchy separators, such as `/` in Swift Testing or `::` in PyTest.
- keeps each component exactly as the framework spells it, including case and argument labels. Names should not be normalized - this can cause collisions.
- drops anything that describes a single execution, such as arguments, parameter sets, and retry numbers. Each execution is reported as its own `TestRun` instead.
- drops source locations, which are recorded in `sourceLocation` instead.
- removes whitespace that a text format, such as XML, adds around a value when the producer reads it. The whitespace was never part of the name.

The sections below show how this applies to common frameworks.

#### Swift Testing

A Swift Testing `Test.ID` has three parts: a `moduleName`, the `nameComponents` (types, then the function name), and, for test functions, a `sourceLocation`. Its string form joins the module name and the first name component with a period, then appends the remaining components and the source location, separated by `/`, as in `MyAppTests.ExampleSuite/exampleTest(_:_:)/MyAppTests/ExampleTests.swift:12:3`.

The `testID` is built from the module name followed by the name components:

```swift
import Testing
import StructuredResultsRecorder

func testID(for id: Testing.Test.ID) -> StructuredResultsRecorder.Test.ID {
    [id.moduleName] + id.nameComponents
}

func location(for id: Testing.Test.ID) -> StructuredResultsRecorder.SourceLocation? {
    id.sourceLocation.map {
        StructuredResultsRecorder.SourceLocation(filePath: $0.filePath, line: $0.line, column: $0.column)
    }
}
```

| Test | Swift Testing ID | `testID` |
|---|---|---|
| Function in a suite | `MyAppTests.ExampleSuite/exampleTest(_:_:)/MyAppTests/ExampleTests.swift:12:3` | `["MyAppTests", "ExampleSuite", "exampleTest(_:_:)"]` |
| Global function | `MyAppTests.launchesApp()/MyAppTests/LaunchTests.swift:5:2` | `["MyAppTests", "launchesApp()"]` |
| Function in a nested suite | `MyAppTests.CLITests/Help/showsHelp()/MyAppTests/LaunchTests.swift:40:6` | `["MyAppTests", "CLITests", "Help", "showsHelp()"]` |
| Suite | `MyAppTests.ExampleSuite` | `["MyAppTests", "ExampleSuite"]` |

Where an ID has a source location, it goes into `sourceLocation`. A suite has no source location in its ID, but the Swift Testing test for a suite knows where it's declared, so a producer can use that location for the `Test` payload's `sourceLocation`.

Swift Testing has no test for a module, so a producer that wants to represent the test target synthesizes the identifier `["MyAppTests"]` and records it as a `Test` with `kind: .target`. It's optional: the `testID` of every other test begins with the module name either way.

A few more details:

- Display names don't change the identifier. `@Test("Accepts expired cards") func acceptsExpiredCard()` still produces the name component `acceptsExpiredCard()`. The display name goes in the `Test` payload's `name`.
- Parameterized tests have one identifier. Every argument combination of `@Test(arguments: [1, 2, 3]) func roundTrips(value: Int)` shares the `testID` `["MyAppTests", "roundTrips(value:)"]`, and each execution is reported as a `TestRun`.

#### JUnit

The identifier depends on what the producer reads. From an XML report, it comes from the `classname` and `name` attributes of each `<testcase>`. The fully qualified class name is kept as one component, and nested classes are split on `$`:

| `<testcase>` | `testID` |
|---|---|
| `classname="com.example.MyTests" name="printsWelcomeText"` | `["com.example.MyTests", "printsWelcomeText"]` |
| `classname="com.example.MyTests$LaunchTests" name="launches"` | `["com.example.MyTests", "LaunchTests", "launches"]` |

A name that carries argument values or an invocation index, such as the `[1]` in `divides(int, int)[1]`, has that part removed, as for the parameter sets described under PyTest. Producers that read other JUnit sources apply the same general rules.

#### PyTest

A PyTest node ID is a file path, relative to the root directory, followed by `::`-separated class and function names, and optionally a parameter set in brackets. The parameter set is removed first, because parameter values can themselves contain `::`, and the rest is then split on `::`:

```python
def test_id(nodeid: str) -> list[str]:
    path, _, names = nodeid.partition("::")
    names = names.split("[", 1)[0]
    return [path] + names.split("::")
```

In a plugin hook such as `pytest_runtest_logreport`, `report.nodeid` holds the node ID.

| Node ID | `testID` |
|---|---|
| `tests/test_math.py::test_add` | `["tests/test_math.py", "test_add"]` |
| `tests/api/test_service.py::TestAPI::test_create` | `["tests/api/test_service.py", "TestAPI", "test_create"]` |
| `tests/test_service.py::TestAPI::TestErrors::test_returns_error` | `["tests/test_service.py", "TestAPI", "TestErrors", "test_returns_error"]` |
| `tests/test_math.py::test_divide[2-3-5]` | `["tests/test_math.py", "test_divide"]` |

The last row is one parameter set of a `@pytest.mark.parametrize` test. All parameter sets share one `testID`, and each execution is reported as a `TestRun`. The file path stays relative, as PyTest reports it. An absolute path changes from machine to machine and breaks the stability rule.

---

## Changes to 0001

This proposal amends 0001 as follows:

- Spans and Instant Events: a `Completion` closes its parent span, but a span opened by a `TestRun` must be closed by a `TestRunCompletion` or an extension of it (see Completions for TestRuns).
- The `Channel` enforces two additional rules when an event is recorded, described under Declaring Tests and Running Them and Completions for TestRuns. 0001 specifies some Recorder validation, such as rejecting malformed payload types, and leaves the rest unspecified in its Future Directions.
- Lifecycle: `finalize()` records a `TestRunCompletion` with `testOutcome` `interrupted` for each open `TestRun`, instead of a plain `Completion`.
- The Domain payloads bullet in 0001's Future Directions refers to this proposal for the first of them.

---

## Alternatives Considered

### Linking tests and runs through the event tree

A `TestRun` could be a child of its `Test`. That wasn't chosen for these reasons:

- A `Test` is an instant event and one test can have many runs, on different devices or with different configurations, recorded by different producers. A run's parent is naturally the work that executed it, such as the run of the enclosing suite, which the tree already expresses. A test harness can schedule runs in many ways that are unrelated to the test hierarchy, such as distributing the tests of one suite across processes or threads, or interleaving tests from different suites. Parenting a run to its `Test` would tie the structure of execution to the declarations, while a shared identifier leaves the tree of runs free to follow how the work was actually scheduled.
- A producer with a discovery phase declares tests before running any of them, and a producer without one records them as it goes. Linking through a shared identifier works for both and doesn't tie the placement of one event to the other.
- A `testID` is stable across sessions, so results for one test can be compared over time and across merged artifacts. An event id can't be.

### A bare outcome on Completion

`Completion` already has an outcome, and test outcomes such as skipped and expected failure could be encoded in its message. A new span-closing payload that doesn't extend `Completion` wouldn't close the span under 0001's rules, so everything that handles spans, such as computing durations and detecting interrupted spans, would need to special-case test runs. `TestRunCompletion` extends `Completion`, so it closes the span like any other and adds the test-specific outcome, which it maps onto a base outcome.

### A string or UUID for the test identifier

A single string would have to pick a delimiter, and every framework uses a different one (`/`, `::`, `.`, `$`), and any of them can appear inside names. A UUID isn't derived from anything the framework knows, so it can't be stable across machines or sessions. An array of strings keeps each component exactly as the framework spells it and lets the hierarchy be read from the identifier.

### Test hierarchy from event parentage

The parent of a `Test` event could define the test hierarchy. That makes the hierarchy depend on where producers choose to record events, and on declaration order. Deriving the hierarchy from the `testID` gives every consumer the same hierarchy, and it holds when streams are merged or when only some tests are declared.

### Extensible shared types

Shared types could be payloads, with versions and vendor extensions. A nested value's type isn't recorded in the stream, so this needs a form for nested values that records their payload type, and that cost applies to high-volume values such as `SourceLocation`. Plain values versioned through the payloads that use them are enough for now. See Shared Types under Future Directions.

---

## Future Directions

The following topics are intentionally not addressed here and are left to future proposals or to the implementation.

### Related Designs

- Aggregation across the hierarchy. Summarizing a suite from the runs of the tests it contains, and how consumers present the test hierarchy, will be covered by the Reader proposal described in [0001](0001-swift-structured-results.md#future-directions).
- JSON Schemas. Schemas for these payloads will be published with their implementation.

### Payloads

- Framework-specific payloads. Payload extensions that model properties specific to Swift Testing, XCTest, JUnit, and other frameworks are not part of this proposal.
- Build payloads. Payloads that model build activity, such as compiler tasks, will be proposed separately.
- Identifiers for other frameworks. Rules for deriving `testID` from other test frameworks may be added as they are adopted.
- Retries. How a retry of a test is reported, and whether it's distinguished from a repetition recorded in `iteration`, isn't specified.
- Reasons for no run. A `Test` with no `TestRun` doesn't say why, for example whether it was disabled or not selected. A way to record that may be proposed.
- Richer diagnostics. `Diagnostic` is a base payload. Data such as source ranges, categories or identifiers, related notes, and fix-its is left to extensions or later proposals.

### Data Consistency

- Conflicting `Test` declarations. When several declarations of one `testID` disagree, resolution is left to the consumer. A recommended resolution may be specified.

### Shared Types

- Versioned and extensible shared types. Shared types are plain values, versioned through the payloads that use them. A later proposal may let some of them, such as `ErrorInfo`, be versioned and extended by vendors in the same way as payloads, while consumers that don't know an extension still read the base type. This needs a form for nested values that records their payload type, since a nested value's type isn't otherwise recorded in the stream. It also needs support in the Reader for resolving nested values through the type registry and reporting their unrecognized properties, and a way for APIs to hold values of vendor-defined types. It's not expected to apply to high-volume leaf values such as `SourceLocation`.
- Detecting the shape of shared types. A consumer can't tell which version of a shared type a stream uses unless the version of the payload that uses it changes. Recording a version for shared types, for example in the stream header, may be proposed.
