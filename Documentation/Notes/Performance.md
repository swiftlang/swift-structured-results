# Recorder performance notes

Measurements behind a few design choices in `StructuredResultsRecorder`. They come from the
[benchmarks](../../Benchmarks/README.md), which can be run again, and each section says which one. The numbers here were
taken on 2026-12-11 on an Apple M4 Pro (10 performance and 4 efficiency cores, macOS, a release build, Swift 6.5, APFS),
at recorder revision `b75e419`, with small events written to a single file. The full results, with the value of every
round, are in [`Benchmarks/Results`](../../Benchmarks/Results/macos-apple-m4-pro.md).

Treat them as indications of relative cost, not as guarantees. They were taken on one machine, a Mac, and none has been
taken on Linux, so none says anything about Linux. Throughput and typical times repeat well from run to run, to within a
few percent. The worst-case times don't: a maximum is one call, and the same experiment has given values several times
apart, so they are described below as ranges or orders of magnitude. Run the benchmarks again before relying on a number,
and when a section here is out of date, update it from a new run. If yours differ, we would like to know: see "Reporting a
result that differs from ours" in the benchmarks' README.

## Write path

*Reproduce with `ssr-bench run write-path`.*

Each event is encoded and then written with one `write(2)` on an `O_APPEND` descriptor, synchronously, so it has reached
the kernel before `Channel.record(event:)` returns. A recorded line of the small events used here is 295 bytes. Per
event, on one thread:

| Step | Cost |
|---|---|
| Create the event and its payload (its identifier, three clock reads, and the message) | about 0.3 µs |
| Encode with a new `JSONEncoder`, as the recorder does | about 4.2 µs |
| `write(2)` of the line | about 3.6 µs |
| `Channel.record(event:)`, with the event already made | about 10.4 µs |
| The rest of `record(event:)` (checking the event, bookkeeping, taking the lock), by subtraction | about 2.6 µs |

The steps before the last two aren't all of `record(event:)`, because the event is made before it is called.

By the number of threads, `record(event:)` sustains about 99k events/s from one thread, with a median call of 9.7 µs, and
about 69k, 71k and 70k from 2, 4 and 8 threads, with median calls of 28, 54 and 111 µs (and means of 29, 56 and 114 µs).
The worst call in a round was typically about 3.5 ms in every case, one thread included, and up to 9.8 ms in one round,
which looks like the filesystem and not the recorder.

A control that does nothing but append to one file with `write(2)` (no lock, encoding or checking) sustained about 274k,
218k, 172k and 94k events/s from 1, 2, 4 and 8 threads. So appending to one file from several threads is slower than from
one, and it accounts for part of the fall in the recorder's throughput at 8 threads. It does not limit the recorder at 2
or 4 threads, where the file alone can do more than twice as much. The recorder's ceiling of about 70k events/s comes
from somewhere else: the work done under the channel's lock, and handing the lock between threads.

## Recording a batch

*Reproduce with `ssr-bench run batching`.*

`Channel.record(events:)` encodes the batch before taking the lock, then checks it, writes it with a single `write(2)`
and updates the bookkeeping, under one acquisition of the lock:

| Batch size | 1 thread | 4 threads |
|---|---|---|
| 1 (`record(event:)`) | about 100k events/s | about 68k events/s |
| 10 | about 169k events/s | about 348k events/s |
| 100 | about 189k events/s | about 459k events/s |

Batching removes most of the per-event cost of the lock and of the system call, and encoding remains.

## Encoding outside the lock

*Reproduce with `ssr-bench run locking`, which models the channel.*

Encoding runs before the channel's lock is taken, so the lock covers only checking, the write, and bookkeeping. In the
model, with a `pthread` mutex and 4 or 8 threads:

| | Encoding outside the lock | Encoding inside the lock |
|---|---|---|
| Throughput | about 76k events/s | about 84k to 86k events/s (11 to 14% more in this run, 11 to 17% across runs) |
| Median call | about 53 to 108 µs | about 12 µs |
| Mean call | about 53 to 105 µs | about 42 to 82 µs |
| Worst call in a round | milliseconds | hundreds of milliseconds |

With the encoding inside the lock most calls are fast and a few wait for a very long time, which is why the median is low
and the mean isn't: the mean is the better guide to what a call costs on average, and it is a little lower inside the
lock. What encoding outside the lock buys is the worst case. A call's wait is bounded by the time of a few critical
sections, instead of by how long the lock stays with the threads that keep taking it again. The cost is about 11 to 17%
of throughput, and a higher typical time. Neither arrangement is fair, and the mutex inside the lock stalled calls for
a fifth of a second to over half a second in these runs, so a bounded worst case is a property of encoding outside the
lock and not of the mutex.

## Lock choice

*Reproduce with `ssr-bench run locking`.*

The lock is a `pthread_mutex_t` on every platform. In the same model `os_unfair_lock` gave a lower median call with the
encoding outside the lock (about 40 µs against 53 to 108 µs), but its tail was much worse: the 99.9th percentile was
2.5 to 15 ms against 0.2 to 0.35 ms, and the worst call in a round was about 70 to 110 ms against about 1 to 7 ms for the
mutex. With the encoding inside the lock its stalls were 1.4 to 1.9 s, against 0.2 to 0.7 s for the mutex. Throughput was
the same within a few percent. A stalled `record(event:)` stalls the producer, so a smaller worst case is preferred.

## Event envelope encoding (not adopted)

*Reproduce with `ssr-bench run encoding`.*

Writing the event envelope by hand and encoding only the payload with `JSONEncoder`, per event on one thread. The
variants are checked to write the same JSON, though not the same bytes:

| Variant | Small payload (about 290 B) | Large payload (about 2.3 KB) |
|---|---|---|
| `JSONEncoder` for the whole event, a new encoder per event (current) | 4.2 µs | 11.8 µs |
| Same, one reused encoder | 4.0 µs | 11.7 µs |
| Hand-built envelope, `payloadType` via `JSONEncoder` | 2.7 µs | 10.4 µs |
| Hand-built envelope, `payloadType` also by hand | 1.5 µs | 9.0 µs |

That saves about 2.7 µs per event for the small payload, about half from building the envelope by hand and half from
writing the `payloadType` by hand, and 2.8 µs for the large one. It would also allow a fixed key order, which would make
the start of each line cheap to inspect. It is a CPU saving only, since encoding is already outside the lock. Encoding the
`payloadType` once per payload type and caching the bytes would likely capture the second half of the saving.

## `payloadType`

*Reproduce with `ssr-bench run payload-type`.*

`payloadType` is one member that checks at runtime whether a payload extends another, so that reading it through
`any Payload` includes the types it extends. Reading it takes about 48 ns for a payload that doesn't extend another and
about 220 ns for an extension of an extension. Each call also builds the array of components. Recording an event reads it
three times (to check the event, to track it, and to encode it), which is about 0.14 µs of the 10.4 µs for a payload that
doesn't extend another, and about 0.67 µs, or 6%, for an extension of an extension.

## Attachments without a copy

*Reproduce with `ssr-bench run attachment-memory`.*

`FileSystem.writeExclusively` wraps the caller's buffer with `Data(bytesNoCopy:count:deallocator: .none)`. In a process
holding a 400 MiB buffer, saving it that way peaked at about 406 MiB of resident memory, the same as a process that only
holds the buffer, against about 806 MiB when `Data` copied the bytes.

## Saving an attachment from a file

*Reproduce with `ssr-bench run attachment-copy`.*

`Channel.save(attachmentWithID:filePath:)` copies with `FileManager.copyItem`. On APFS (macOS, a 1 GiB file of random
data, copied within one volume) that is a copy-on-write clone: the call returned in about 1 ms and used no measurable
free space, against about 0.6 s and 1 GiB for a copy that reads and writes the bytes. The times are those for the calls to
return, with nothing flushed to disk, and the source was in the page cache. Other filesystems, and Linux, were not
tested, and may copy the bytes: a quick run in a Linux container copied them.

## Monotonic clocks

This check isn't one of the benchmarks.

`Clocks.suspending()` and `Clocks.continuous()` read the raw system clocks. On macOS they matched `SuspendingClock`
and `ContinuousClock` to within 0.3 µs: `CLOCK_UPTIME_RAW` for the first and `CLOCK_MONOTONIC_RAW` for the second
(`CLOCK_MONOTONIC` was 18 s off the continuous clock). On Linux the clocks could not be told apart in a container
that had never been suspended, so the choice there, `CLOCK_MONOTONIC` and `CLOCK_BOOTTIME`, rests on the stdlib's
implementation.
