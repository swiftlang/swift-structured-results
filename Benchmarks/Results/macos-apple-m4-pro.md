# Benchmark results

Taken on 2026-12-11T23:00:58Z: Apple M4 Pro, 10 performance and 4 efficiency cores, macOS 27.2 (26B118), Apple Swift version 6.5 (swiftlang-6.5.0.111.5 clang-2300.0.111.2), a release build of recorder revision b75e419. The temporary directory is on a apfs filesystem. The machine was in these states: thermal state nominal, AC power.

Each number is the median of the rounds, and the JSON has the value of each round.

## write-path

What recording one event costs, and how recording scales with threads (one small event at a time).

| Case | cost (ns/event) | throughput (events/s) | p50 (µs) | p99 (µs) | p99.9 (µs) | max (µs) | max of the worst round (µs) | mean (µs) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| create the event and its payload (its identifier, three clock reads, and the message) | 329 |  |  |  |  |  |  |  |
| encode with a new JSONEncoder, as the recorder does | 4166 |  |  |  |  |  |  |  |
| write(2) of a line of 295 bytes to a file opened for appending | 3625 |  |  |  |  |  |  |  |
| Channel.record(event:), with the event already made | 10409 |  |  |  |  |  |  |  |
| the rest of record(event:): checking the event, bookkeeping, and the lock (record, less encode and write) | 2619 |  |  |  |  |  |  |  |
| control: write(2) only, 1 thread, no lock, encoding or checking |  | 273623 |  |  |  |  |  |  |
| control: write(2) only, 2 threads, no lock, encoding or checking |  | 218096 |  |  |  |  |  |  |
| control: write(2) only, 4 threads, no lock, encoding or checking |  | 171970 |  |  |  |  |  |  |
| control: write(2) only, 8 threads, no lock, encoding or checking |  | 93809 |  |  |  |  |  |  |
| Channel.record(event:), 1 thread |  | 98936 | 9.67 | 14.7 | 28.4 | 3152 | 3676 | 10.0 |
| Channel.record(event:), 2 threads |  | 68835 | 28.3 | 51.2 | 145 | 3550 | 9789 | 28.9 |
| Channel.record(event:), 4 threads |  | 71100 | 54.2 | 102 | 245 | 3371 | 3710 | 56.0 |
| Channel.record(event:), 8 threads |  | 69973 | 111 | 222 | 474 | 3566 | 3715 | 114 |

A recorded line is 295 bytes. The standalone steps use events with a monotonic time, which the recorder adds, so that they are encoded and written at that length.
Each latency statistic is taken for each round and the median reported. "max" is the median of the rounds' maximums, which is a single call each, and "max of the worst round" is the largest of them.
The control shows what appending to one file from several threads costs without a lock, encoding or checking, to tell the file's share of any fall in throughput from the recorder's.

## batching

Recording small events one at a time, and in batches of 10 and 100.

| Case | throughput (events/s) | cost (ns/event per thread) |
|---|---:|---:|
| 1 thread, batches of 1 | 99761 | 10024 |
| 1 thread, batches of 10 | 168641 | 5930 |
| 1 thread, batches of 100 | 189074 | 5289 |
| 4 threads, batches of 1 | 68299 | 58566 |
| 4 threads, batches of 10 | 348390 | 11481 |
| 4 threads, batches of 100 | 458646 | 8721 |

Events are made before timing starts, so the times are those of recording them. The cost per thread includes waiting for the lock and the file.

## encoding

Encoding an event as one line of JSON, with the envelope built by JSONEncoder or by hand.

| Case | cost (ns/event) |
|---|---:|
| small payload: a new JSONEncoder for each event (what the recorder does) | 4190 |
| small payload: one JSONEncoder, reused | 4037 |
| small payload: hand-built envelope, payloadType with JSONEncoder | 2745 |
| small payload: hand-built envelope, payloadType by hand | 1528 |
| large payload: a new JSONEncoder for each event (what the recorder does) | 11841 |
| large payload: one JSONEncoder, reused | 11691 |
| large payload: hand-built envelope, payloadType with JSONEncoder | 10431 |
| large payload: hand-built envelope, payloadType by hand | 9032 |

Average line lengths in bytes: large payload 2316, small payload 290.
Each variant is checked to write the same JSON as the first before it is timed. It isn't the same bytes: the keys are in a different order.

## locking

Appending encoded events to one file from several threads: where the encoding happens, and which lock.

| Case | throughput (events/s) | p50 (µs) | p99 (µs) | p99.9 (µs) | max (µs) | max of the worst round (µs) | mean (µs) |
|---|---:|---:|---:|---:|---:|---:|---:|
| 1 thread, pthread mutex, encoding outside the lock | 113707 | 8.46 | 12.9 | 20.4 | 1266 | 1485 | 8.72 |
| 1 thread, pthread mutex, encoding inside the lock | 113711 | 8.46 | 13.2 | 22.2 | 910 | 1844 | 8.72 |
| 1 thread, os_unfair_lock, encoding outside the lock | 113397 | 8.46 | 13.1 | 22.7 | 1477 | 4883 | 8.75 |
| 1 thread, os_unfair_lock, encoding inside the lock | 113441 | 8.46 | 13.2 | 20.4 | 1209 | 1747 | 8.75 |
| 4 threads, pthread mutex, encoding outside the lock | 75688 | 53.4 | 95.1 | 194 | 2158 | 6895 | 52.5 |
| 4 threads, pthread mutex, encoding inside the lock | 86327 | 11.6 | 16.8 | 62.0 | 209843 | 387030 | 42.3 |
| 4 threads, os_unfair_lock, encoding outside the lock | 75452 | 40.2 | 70.1 | 2523 | 70793 | 111142 | 51.9 |
| 4 threads, os_unfair_lock, encoding inside the lock | 88480 | 11.2 | 16.7 | 28.4 | 1356989 | 1416210 | 36.9 |
| 8 threads, pthread mutex, encoding outside the lock | 75517 | 108 | 202 | 349 | 1269 | 5389 | 105 |
| 8 threads, pthread mutex, encoding inside the lock | 84356 | 11.7 | 17.0 | 54.4 | 546149 | 673753 | 82.4 |
| 8 threads, os_unfair_lock, encoding outside the lock | 74389 | 40.4 | 485 | 15460 | 80917 | 94551 | 102 |
| 8 threads, os_unfair_lock, encoding inside the lock | 85624 | 11.6 | 16.9 | 31.4 | 1650697 | 1923575 | 65.3 |

The model has no checking or bookkeeping, so it is cheaper than Channel.record(event:), and what it shows about the recorder is only as good as the model.
Neither lock is fair. A call that waits a long time shows up in the maximum and the mean, not the median, so with encoding inside the lock a low median goes with a long worst case.

## payload-type

Reading the type of a payload through any Payload.

| Case | cost (ns/call) |
|---|---:|
| a payload that doesn't extend another | 47.7 |
| an extension of an extension | 223 |

Each call builds the array of components, so the cost includes allocating it, not only checking whether the payload extends another.
Recording an event reads the payload's type three times (to check it, to track it, and to encode it), so the cost per event is three times these.

## attachment-memory

Peak resident memory of a process that saves a 400 MiB buffer as an attachment.

| Case | peak memory (MiB) |
|---|---:|
| baseline: the buffer is allocated and nothing is done with it | 406 |
| save(attachmentWithID:buffer:), which doesn't copy | 406 |
| Data(bytesNoCopy:) written exclusively, as the recorder does | 406 |
| Data(bytes:count:) written exclusively, which copies | 806 |

The buffer is 400 MiB, all of it resident, and the baseline is the process with only the buffer, so a case that doesn't copy peaks a little above it, and a copy peaks about a buffer's size above that.
Needs about 800 MiB of memory, and writes 400 MiB to the temporary directory.

## attachment-copy

Saving a 1024 MiB file of random data as an attachment, against copying it by hand.

| Case | time (s) | free space used (MiB) |
|---|---:|---:|
| Channel.save(attachmentWithID:filePath:) | 0.0010 | 0.012 |
| a copy that reads and writes the bytes | 0.614 | 1024 |

Filesystem: apfs.
The time is the time for the call to return. Neither copy is flushed to disk, and the source was just written, so it is in the page cache, which helps the copy that reads it.
Free space is read a second after each copy, and includes anything else the machine writes meanwhile, so a value near zero, even a slightly negative one, means nothing was copied.
Needs about 5120 MiB of free space in the temporary directory.

