# JSON Schemas

JSON Schemas for what the recorder writes, in draft 2020-12. They let software that can't call into Swift write or
read the format. They describe version `0.1.0` of the stream, the layout, and the predefined payloads.

| Schema | Describes |
|---|---|
| [`stream-header.schema.json`](stream-header.schema.json) | The first line of every event stream |
| [`event.schema.json`](event.schema.json) | Every other line of an event stream |
| [`predefined-payloads.schema.json`](predefined-payloads.schema.json) | The payloads the package defines: `Start`, `Completion`, `Channel`, `Attachment`, and `AttachmentFinalization` |
| [`manifest.schema.json`](manifest.schema.json) | `ssr.json`, at the top of an artifact |

The schemas refer to each other by relative identifiers (for example `event.schema.json#/$defs/Identifier`), so a
validator needs all four available, under addresses that those identifiers resolve against.

`event.schema.json` describes the envelope. It requires an event's `payload` to be a `Payload`: a JSON object, defined
there so that it is clear which types can be a payload. Each payload that Structured Results defines refers to
`Payload` in `predefined-payloads.schema.json`, and `Channel`, which extends `Start`, refers to `ExtendedPayload`, an
object that nests the payload it extends under `base`.

The schemas describe the shape of the encoded payload, so they distinguish a payload that has a `base` from one that
doesn't. The Recorder's Swift API has a single `Payload` protocol, and a payload extends another exactly when its
`Base` isn't `RootPayload`. The two describe the same thing: a payload extends another if and only if it encodes a
`base`. A payload that extends nothing doesn't encode one, and `RootPayload` never appears in an encoded payload.

Which payload schema applies to an event is up to the validator, which chooses it from the event's `payloadType`. A
payload is one of the predefined payloads only if its type is exactly one of these (names without a period are reserved
for them, so another vendor's payload can't be mistaken for one):

| `payloadType` names | Payload schema |
|---|---|
| `Start` | `Start` |
| `Completion` | `Completion` |
| `Start`, `Channel` | `Channel` |
| `Attachment` | `Attachment` |
| `AttachmentFinalization` | `AttachmentFinalization` |

A vendor's payload, and an extension of a predefined payload (which has further components and nests the predefined
one under `base`), only has to be an object. Choosing by type and not by shape means a vendor's payload can have the
same properties as a predefined one.

## Versions

Each schema says which version of the format it describes, in an `x-version` property. It is an annotation: validators
ignore it, and it doesn't change how a schema is identified or referred to.

| Schema | `x-version` is the | Same as what the recorder writes in |
|---|---|---|
| `stream-header.schema.json`, `event.schema.json` | version of the event stream | the header's `ssrStreamVersion` |
| `manifest.schema.json` | version of the artifact layout | the manifest's `version` |
| each payload in `predefined-payloads.schema.json` | version of that payload | the `version` of its component of `payloadType` |

The payloads each have a version of their own, which can differ from the stream's and from each other's, so the file
that holds them has none, and each definition has one. A test checks that every one of these matches what the recorder
writes, so a change to a version has to be made in both places.

## What the schemas don't cover

- **`null` as absent.** The schemas describe what a producer writes, so optional properties are omitted, never `null`.
  The format tells consumers to treat `null` as absent, which a consumer handles itself.
- **Unique `payloadType` names.** The names in one `payloadType` must be different, but JSON Schema can't say that
  about the items of an array.
- **Rules that span lines.** A parent must appear earlier in the same stream, an event's `id` must be unique, a span
  has at most one `Completion`, and an `Attachment` has at most one `AttachmentFinalization`. They need the whole
  stream, so a validator that looks at one line at a time can't check them.
- **Other versions.** The schemas allow no properties other than those of version `0.1.0`, which suits that version
  because additions need a new minor version while the major version is 0.

## Checking them

The tests in [`SchemaValidation`](../../SchemaValidation) compile the schemas with
[swift-json-schema](https://github.com/swift-library/swift-json-schema), then:

- check each schema against the draft 2020-12 metaschema,
- record a session that uses every predefined payload and validate every header, event (choosing the payload schema
  from its type, as above), and the manifest, and
- check that documents that break the schemas' rules are rejected, at the right place in the document.

A validator for another language can be checked the same way: the artifact the first test records is ordinary files
(`ssr.json`, and a `<channel id>.jsonl` file for each channel).
