# Benchmarks

The measurements behind the design choices in [Performance.md](../Documentation/Notes/Performance.md), in a form that
can be run again. They show where time goes when recording events, and were used to choose between ways of doing it.
Run them on your own machine to check the numbers, to see whether a change has made recording slower, or to report a
result that differs from ours: that is what they are for.

This is a package of its own, like `SchemaValidation`, so the recorder's manifest stays as it is. It has no
dependencies other than the recorder.

## Running

Always build in release mode: the numbers from a debug build mean little, and the report says which kind of build it
came from.

```
cd Benchmarks
swift run -c release ssr-bench list
swift run -c release ssr-bench run                     # all of them: about six minutes
swift run -c release ssr-bench run write-path locking  # some of them
swift run -c release ssr-bench run --quick             # about 15 seconds; checks that they work, measures little
swift run -c release ssr-bench run --json out.json --markdown out.md
swift run -c release ssr-bench report out.json         # prints a saved run as markdown
```

Results are printed as markdown, and written to the files named, which are updated as each benchmark finishes, so that a
run that fails partway keeps what it measured.

**Resources.** `attachment-copy` writes a 1 GiB file and copies it several times, so it needs about 5 GiB free in the
temporary directory. `attachment-memory` allocates a 400 MiB buffer in each of its worker processes. The other
benchmarks use little.

**For a steady result,** close other programs, keep the machine on power, and let it cool between runs. The benchmarks
that use several threads are the most sensitive to what else the machine is doing.

## What each report says about where it was taken

The machine (the kind of chip, not the host), its performance and efficiency cores where it says, the operating
system, the Swift version, whether this is a release build, the git revision of the recorder and whether its sources
or manifest differ from it, the temporary directory and the kind of filesystem it is on, and what is known of the
machine's state: thermal state, power source and low power mode where they can be read. It doesn't say what else the
machine was running.

## What each benchmark measures

| Benchmark | Measures | Performance.md |
|---|---|---|
| `write-path` | The cost of recording one event step by step (creating it, encoding it, writing it, `Channel.record(event:)` as a whole, and what is left), a control that appends to one file from several threads with no lock or encoding, and `record(event:)`'s throughput and latency from 1 to 8 threads | Write path |
| `batching` | `record(events:)` with batches of 1, 10 and 100, from 1 and 4 threads | Recording a batch |
| `encoding` | Four ways of encoding an event as a line, for a small and a large payload, after checking that they write the same JSON | Event envelope encoding |
| `locking` | A model of the channel: threads that encode an event and append it to one file, with the encoding before or inside the lock, and with a `pthread` mutex or `os_unfair_lock` | Encoding outside the lock, Lock choice |
| `payload-type` | Reading a payload's type through `any Payload` | `payloadType` |
| `attachment-memory` | The peak memory of a process that saves a large buffer, with and without a copy, and of one that only holds the buffer | Attachments without a copy |
| `attachment-copy` | Saving a large file as an attachment, against copying it by hand | Saving an attachment from a file |

`write-path`, `batching`, `payload-type` and the attachment benchmarks run the real recorder. `encoding` and `locking`
are models, which compare arrangements the recorder doesn't offer without changing it: they use the recorder's public
types for the events and write the same kind of line to a file, but they leave out its checking and bookkeeping, so
their numbers are lower than `Channel.record(event:)`'s, and what they show about the recorder is only as good as the
model. To compare the real thing with a change, make the change, and run `write-path` before and after.

## How the numbers are taken

- Each measurement runs once as a warm-up, which is dropped, and then 5 times (2 times in quick runs). Each number is the
  median of those rounds. The JSON has the value of each round for every metric, so how much they vary can be seen.
- Events are made before timing starts, so that the time is the time to record them.
- Each latency statistic (the median, 99th and 99.9th percentile, maximum and mean of the time each call took) is
  worked out for each round and the median reported. A maximum is a single call, so it varies more than the others,
  and "max of the worst round" is reported as well. With a lock that isn't fair a few calls wait much longer than the
  rest, which the mean and the maximum show and the median doesn't.
- Throughput is the number of events recorded divided by the time the threads took.
- Threads are started for each measurement, including when there is one, so that one thread is measured the same way as
  several.
- A benchmark stops with an error if a system call it times fails, or if the variants it compares don't do the same
  work.
- `attachment-memory` runs each case in a process of its own, and reads its peak resident memory, because one case's
  memory would otherwise change the next one's. Sizes are in MiB.

## Results

`Results/` holds the latest full run for each platform that has had one, as JSON and markdown. There is a run for macOS
on Apple silicon. There is none for Linux: the benchmarks run there (`--quick` was checked on Linux in a container), but
a container's numbers say little about a machine, and one such run did not agree with macOS about whether encoding
inside or outside the lock is faster, which is a reason to take Linux numbers on a machine before drawing conclusions
from them.

Replace them with a new run when the numbers are refreshed, and update
[Performance.md](../Documentation/Notes/Performance.md) to match, with the date and revision. Take the run from a clean
checkout, so that the revision in the report is the one that was measured. Results from different machines aren't
comparable, so each file names its own.

```
swift run -c release ssr-bench run --json Results/<platform>.json --markdown Results/<platform>.md
```

### Reporting a result that differs from ours

Run the benchmark in question, and share the JSON. Rows are identified by `id`, which doesn't change from run to run
(a row's label may include something that was measured), and the report has a `schemaVersion`, which changes when its
layout does. Say what differs, and include what the report says about the machine, because most differences come from
the machine: the filesystem, how many cores are fast ones, and what else was running.

Benchmarks aren't run by CI, because their results are too noisy to gate anything on. Building the package is enough to
find one that has stopped compiling, and `run --quick` checks that they all still run.

## Notes for other platforms

- `os_unfair_lock` exists only on Darwin, so `locking` leaves those cases out elsewhere.
- `attachment-copy` reports the filesystem it ran on, because whether a copy is a clone depends on it. The directory it
  uses is the temporary directory.
- On Linux the machine is read from `/proc/cpuinfo` or `lscpu`, and the filesystem from `/proc/mounts`. Where neither
  says, the report says "unknown".

## Adding a benchmark

A benchmark is an async function from `Options` to a `BenchmarkResult`, with a name and a summary, listed in
`main.swift`. Use `measure(rounds:)` from `Harness.swift`, which drops the warm-up and returns each round's result, and
`Metric(_:_:rounds:)`, which keeps them, and `Options.count` to scale the amount of work for quick runs. Give each row an
`id` that stays the same, and say in `notes` anything a reader of the numbers needs to know.
