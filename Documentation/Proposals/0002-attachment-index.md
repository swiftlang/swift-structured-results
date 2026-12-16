# 0002 - Attachment Index

This proposal adds an optional file to the artifact layout described in [0001 - Swift Structured Results](0001-swift-structured-results.md): the Attachment Index. The index maps attachments to remote locations where their data can be retrieved. As in 0001, terms such as "must" describe the intended behavior of the implementation, not a conformance requirement on third parties (see [About This Proposal](0001-swift-structured-results.md#about-this-proposal)).

## Overview

### Motivation

In [0001](0001-swift-structured-results.md), an attachment's data is a file in the artifact's `attachments/` directory, named after the `Attachment` event's id (see [Attachment Files](0001-swift-structured-results.md#attachment-files)). This keeps an artifact self-contained: it can be copied, archived, or read in place as a single unit.

Some systems that adopt Structured Results might want to keep attachment data in dedicated remote storage, such as a CDN or an artifact server, and have consumers fetch it on demand. Consider a CI job that runs tests on several devices. Each run records a few megabytes of events, along with screen recordings, screenshots, and crash reports that can total gigabytes. Many consumer workflows only require event data, not attachments. Being able to store attachments separately keeps the results cheap to move and inspect.

To fetch attachments from remote storage, a consumer needs to know where each attachment's data can be retrieved. Recording that information in the event streams doesn't work well, for a few reasons:

- **It isn't known when the attachment is recorded.** The `AttachmentFinalization` event is recorded once the data is saved locally, and uploading happens after that, possibly in another process or even on another host.
- **It should be easy to look up.** Streams and attachments can be copied independently, and a consumer shouldn't need to scan a stream to find where an attachment is hosted.
- **It can't be added to the producer's stream.** A channel writes only its own stream, and streams aren't modified once written. Locations found after the fact would need a stream of their own.
- **It changes over time.** URLs expire, data moves between storage services, and copies are added or removed. Event streams record what happened and are append-only, while a location describes where data is now.

This proposal adds an optional file, the *Attachment Index*, that records this information alongside the existing artifact contents. It is written by a component that moves attachment files to remote storage (referred to as an "uploader"), and read by consumers that need an attachment's data. Because the index is separate from the event streams, copies and merges of an artifact can refer to the same remote data without carrying or uploading it again.

### Summary

The artifact layout gains one optional file at the top level:

```
$ARTIFACT_PATH/
    ssr.json
    <CHANNEL_ID>.jsonl
    attachment-index.jsonl            Optional; attachment locations
    attachments/
        <ATTACHMENT_EVENT_ID>.<ext>
```

The index is a [JSON Lines](https://jsonlines.org) file, and the pull request that implements this proposal will include a JSON Schema specification for its entries. The index holds a mapping from an attachment's event id to a prioritized list of locations:

```
ATTACHMENT_EVENT_ID -> [location_1, location_2, ...]
```

The Recorder neither reads nor writes the index. A consumer uses the index to find an attachment's data when the file isn't available locally, or when a remote copy is preferable.

This proposal is purely additive: artifacts that don't need an index are unaffected, and event streams, payloads, the manifest, and the Recorder API are unchanged.

---

## Detailed Approach

### Index File

The index is the file `attachment-index.jsonl` at the top level of the artifact directory. It is optional: an artifact without it is valid, and means that no remote locations are known. Like event streams, it is JSON Lines: each record is serialized to a single line of UTF-8 terminated by `\n`, and the conventions of [Stream Encoding](0001-swift-structured-results.md#stream-encoding) in 0001 apply, including omission of optional properties without a value and treating `null` as absent.

The first line is a header and every following line is an entry.

#### Header

```json
{"ssrAttachmentIndexVersion":"0.1.0"}
```

- `ssrAttachmentIndexVersion` - Version of the Attachment Index format, a SemVer version string. Required.

The index version is distinct from the stream, layout, and payload versions, and follows the compatibility rule described under [Versioning](0001-swift-structured-results.md#versioning) in 0001. It governs the header and entries described here. Consumers ignore unrecognized fields in the header and in entries. Once the format reaches `1.0.0`, this lets later minor versions add fields without breaking existing consumers. Before that, a minor version change is incompatible.

The header is written atomically, so an index contains either a complete header or nothing.

#### Entries

```json
{"attachmentID":"9f1b2c3d-4e5f-4a6b-8c7d-0e1f2a3b4c5d","locations":[{"url":"https://cdn.example.com/results/9f1b2c3d-4e5f-4a6b-8c7d-0e1f2a3b4c5d.log"},{"url":"https://mirror.example.net/results/9f1b2c3d-4e5f-4a6b-8c7d-0e1f2a3b4c5d.log"}]}
```

- `attachmentID` - The `id` of an `Attachment` event, the lowercase string representation of a UUID. This is the same identifier that names the attachment's file in `attachments/`. Required.
- `locations` - An array of locations, ordered by priority. Required, and may be empty.

Each location is an object with:

- `url` - An absolute URL (RFC 3986 URI with a scheme) from which the attachment's data can be retrieved. Required.

The index describes where bytes can be found and nothing else. Details of the attachment, such as its file name and size, remain in the event stream and aren't repeated here.

#### Invalid Content

- If the file has no terminated line, or its first terminated line isn't a valid header, the index is treated as empty. This covers a zero-length file and a truncated header.
- If the header's version isn't compatible with a version the consumer supports, the index is treated as empty.
- A line that isn't a valid entry is ignored. An entry is valid if it is a JSON object whose `attachmentID` is a lowercase UUID string and whose `locations` is an array. A location that isn't an object with a `url` that is an absolute URL is ignored, and the remaining locations of the entry are used. An entry whose `locations` array isn't empty but contains no valid location is ignored, so it doesn't supersede earlier entries.

#### Priority and Availability

The order of `locations` is significant: the first location is the most preferred and the last is the least. A consumer tries locations in order, skipping any whose URL scheme it doesn't support or that it can't reach, and uses the first that works. Any failure to retrieve the complete data counts as the location not working, and the consumer moves on to the next. This allows an uploader to record, for example, a nearby cache before the origin storage, or to record a fallback copy in a second region.

The index doesn't describe the local file in `attachments/`. If the artifact contains the file, a consumer may use it, and whether the local file is tried before or after the indexed locations is the consumer's choice. An artifact may have had files removed from `attachments/` once they were uploaded, and the index is what keeps those attachments reachable.

A location is a suggestion, not a guarantee. The data may have been deleted, the URL may have expired, or access may require credentials the consumer doesn't have. A consumer that can't retrieve an attachment from any of its locations or locally treats its data as unavailable, in the same way as for an attachment whose file is missing.

#### Retrieved Data

A location serves a representation of the attachment's data. It is usually the original bytes, but an uploader may compress or transform the data when it stores it, for example to lower the bitrate of a screen recording, and the index neither describes nor limits that. Transport-level compression, such as HTTP `Content-Encoding`, is decoded by the client in the usual way.

A consumer therefore shouldn't assume that retrieved data is identical to the file in `attachments/`, or that its length is the `size` recorded in `AttachmentFinalization`, which describes the data as saved by the channel. Whether and how to verify retrieved data is up to the consumer.

The path and extension of a URL carry no meaning. A consumer takes the attachment's file name from its `Attachment` event.

#### Multiple Entries for an Attachment

An uploader may discover or change locations over time, and the index is appended to, not rewritten, so it has the same crash-tolerance as event streams. An `attachmentID` may therefore appear on more than one line. The last entry in the file for an `attachmentID` supersedes all earlier ones, and its `locations` replace the earlier list entirely, which allows an uploader to remove a location that is no longer valid by appending an entry without it. An entry with an empty `locations` array means the attachment has no known remote location.

#### Writing

Each entry must be appended as a complete line, and the header must be written only once, as the first line. An uploader may use whatever synchronization it needs to ensure this, for example file locks or atomic appends.

An uploader that resumes writing to an existing index, for example after a crash, must first check that the file has a valid header (see Invalid Content). If it doesn't, the uploader doesn't append to the file and writes a new index instead. The uploader must then check whether the file ends with `\n`. If it doesn't, the uploader begins its first new entry on a new line, by writing `\n` first, so that the fragment is not joined to it. Once the `\n` is written the fragment is an ordinary terminated line, and consumers treat it like any other: if it is a valid entry it takes effect, otherwise it is ignored (see Invalid Content). An uploader that can't tell whether a fragment was complete, and doesn't want it to take effect, should append an entry for the affected attachment that supersedes it.

#### Truncation

As in an event stream, a final line that isn't terminated by `\n` is the result of truncation, for example from an uploader that crashed mid-write or an interrupted copy. Consumers discard it and process every preceding line normally, even if the fragment happens to parse as valid JSON, because the missing `\n` means the writer may not have completed it. A writer that later resumes the file may terminate the fragment, and it is then treated as an ordinary line (see Writing). An entry whose line is discarded has no effect: if it was the first entry for an attachment, the attachment has no known location from it, and if it was meant to supersede an earlier entry, the earlier entry remains in effect.

#### Relationship to Events

Entries are not events. They are not part of the event tree, don't have ids or timestamps, and are never referenced by `parentID`. The index doesn't change the interpretation of any event stream.

Consumers must ignore entries that don't correspond to an attachment they can see:

- An `attachmentID` that isn't the id of an `Attachment` event in the artifact. An index may be larger than the event streams it accompanies.
- An attachment that was discarded or never finalized. Such an attachment has no data, and its locations are ignored.

The index is for locating data only. See Retrieved Data for what a consumer can assume about the data it retrieves.

#### Upload Completeness

An attachment is only complete once its `AttachmentFinalization` records a `size`, and the same applies to remote locations: an uploader must only record a location for data that was fully uploaded, and should not upload an attachment until it is finalized with a `size`, which it learns from the event streams, as for a "collector" (see [Collector](0001-swift-structured-results.md#future-directions) in 0001).

### Layout

This section describes how the index fits into the artifact layout of 0001. The amendments to 0001 are listed under Changes to 0001.

#### Version

The layout version stays at `0.1.0`. The required parts of the layout are unchanged, and existing consumers ignore the new file (see Compatibility with Existing Consumers). A minor version bump would add nothing, and under the `0.x` compatibility rule it would make every existing artifact incompatible with new consumers and vice versa. The index has its own version in its header.

#### Compatibility with Existing Consumers

Existing consumers already ignore files they don't recognize: 0001 specifies that they discover event files by the name `<UUID>.jsonl` and ignore other files and directories, apart from `ssr.json` and `attachments/`, and `attachment-index.jsonl` doesn't match that pattern. A merge tool that predates this proposal doesn't know about the index, so it won't carry the index into the merged artifact.

#### Merging

[0001](0001-swift-structured-results.md#merging) defines merging as a copy of event and attachment files, and treats two inputs with a file at the same relative path as an error, other than `ssr.json`, which is regenerated. `attachment-index.jsonl` is a second exception, because inputs that each have an index are expected, and they will not have disjoint contents.

When merging, the index of the new artifact is created as follows:

- If no input has an index, the new artifact doesn't have one. An input whose index is treated as empty (see Invalid Content) counts as having no index.
- Otherwise the new index has a single header, whose version is the highest index version among the inputs. All inputs that have an index must have compatible index versions, otherwise the merge is an error and does not produce an artifact.
- After the header come the entries of each input's index, in the order the inputs were given to the merge, preserving the order of entries in each. Only complete lines are carried over: an input's final unterminated line is dropped, so that a fragment can't be joined to the content that follows it. Entries are otherwise copied unmodified, including those for attachments whose files weren't present in the inputs.
- Entries for the same `attachmentID` follow the rule for Multiple Entries, so an entry from a later input supersedes one from an earlier input. Because attachment ids are UUIDs this is unusual, but it happens when copies of the same artifact were uploaded independently, for example to different storage, and then merged. The result depends on the order of the inputs, and a merge should report an `attachmentID` that appears in more than one input with different locations.

#### Changes to 0001

This proposal amends [0001](0001-swift-structured-results.md) as follows:

- The layout diagram under Artifact Layout lists `attachment-index.jsonl`.
- Merging gains the exception for `attachment-index.jsonl` described above.
- The conformance rules under Summary in Artifact Layout gain one rule: an `attachment-index.jsonl`, if present, conforms to Index File.
- The Collector bullet in Future Directions refers to this proposal for recording where uploaded attachments can be retrieved, and the Attachment metadata bullet notes that locations are recorded in the index, but content digests aren't.

---

## Security Considerations

An index is data supplied by the artifact's producer or an uploader, and the URLs in it aren't trusted. A consumer that retrieves from them should consider the following:

- **Schemes.** Support `https` by default. Other schemes, in particular `file`, and `http` where the transport isn't otherwise protected, should be opt-in, so that an artifact can't direct a consumer to read local files.
- **Destinations.** Locations are network destinations chosen by whoever wrote the index. A consumer running inside a private network should consider the risk of requests to internal hosts (server-side request forgery) and may restrict the hosts or address ranges it contacts.
- **Credentials.** Whether a consumer uses or sends credentials when it retrieves from a location, and which, is up to the consumer. The index has no field for credentials and doesn't imply that any should be sent. A URL can itself contain credentials, such as a pre-signed URL, and an index that contains such URLs is sensitive and should be shared accordingly.
- **Responses.** A consumer should bound the size of what it retrieves, limit the redirects it follows, and guard against responses that expand excessively when decompressed.
- **Verification.** Whether and how to verify retrieved data, for example against the `size` in `AttachmentFinalization`, is up to the consumer. Since an uploader is free to transform the data, such a check may not apply to every location (see Retrieved Data).

The index doesn't establish that retrieved data is what was recorded. Without a content digest (see Future Directions), a location can serve different data than was uploaded.

---

## Alternatives Considered

### Locations in the event stream

An uploader could record locations as events in a stream of its own. It creates a channel whose `Channel` event is parented to the `Attachment` event (see [Hierarchy](0001-swift-structured-results.md#hierarchy) in 0001), then records an `AttachmentLocation` payload in that channel. This needs no change to the producer's stream and uses the existing machinery. It wasn't chosen for these reasons:

- A consumer has to read every stream in the artifact to find locations, instead of one file.
- Events are immutable, and nothing reliably orders events across streams. `timestamp` and `monotonicTime` are optional, and `monotonicTime` is only comparable within a single process. There's no way to say that a later location replaces an earlier one or that a location is no longer valid, which the index does with its last-entry-wins rule.
- Each uploader run adds a channel and a stream to the artifact for what is a lookup table.
- A channel only writes to an artifact whose manifest lists exactly its own session (see [Manifest](0001-swift-structured-results.md#manifest) in 0001), so an uploader couldn't record locations in a merged artifact that contains several sessions.

### Locations in `Attachment` or `AttachmentFinalization`

A producer could record a location in one of these events. The `Attachment` event is recorded before the data is saved, and the finalization is recorded by the channel when the data is saved locally, before any upload. Neither can hold a location, because the Recorder doesn't upload and the location doesn't exist yet. Adding it later would mean modifying a stream that has already been written.

### A single JSON file

A JSON object would be simpler to parse, but it can't be appended to, and an uploader that crashes while rewriting it could damage the locations already recorded. JSON Lines matches the event streams, is tolerant of truncation, and lets an uploader record locations as each upload completes.

### Locations in the manifest

The manifest is created once, exclusively, and isn't rewritten (see [Manifest](0001-swift-structured-results.md#manifest) in 0001). Updating it as uploads complete would break that guarantee and make an artifact's description change after its sessions have finished.

### A file next to each attachment

A small file per attachment, for example `attachments/<ID>.locations`, avoids a shared file, but it ties the locations to the attachment files. Those files may have been removed after upload, which is the case the index is meant to cover.

---

## Future Directions

- Location metadata. Locations have only a `url`. Possible additions are an expiration time for URLs such as pre-signed ones, a digest of the data at the location, the size and media type of that data (which may differ from the original if the uploader transformed it), and a description of how it was transformed. Each can be added as an optional field in a new version of the index.
- Attachment integrity. The `Attachment` or `AttachmentFinalization` payloads could record a content digest, or other validation data, when the channel saves an attachment (see Attachment metadata in Future Directions of 0001). A consumer that reads the event streams could then verify an attachment's data against what the producer recorded, wherever the data was retrieved from. A digest of the original data wouldn't match a location whose data was transformed, so such a check would apply to copies that are served unmodified, or be paired with the location metadata above.
- Reader and `ssrtool`. How `StructuredResultsReader` and `ssrtool` expose locations, and whether `ssrtool` provides an uploader, will be covered in the Reader proposal.
- Referencing existing attachments. If a future proposal lets several events refer to one attachment (see 0001), the key of the index, currently an `Attachment` event id, will need to be defined for that case.
- JSON Schemas. Schemas for the index header and entries will be published alongside the schemas described in 0001.
