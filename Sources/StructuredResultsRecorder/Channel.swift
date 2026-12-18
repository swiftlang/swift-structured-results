//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for Swift project authors
//

/// A producer's stream of results: it records events and attachments to an artifact directory.
///
/// A channel is restricted to a single producer process. Its lifecycle is: init, `start()`, any
/// number of `record(event:)` and `save` calls, then `finalize()`. A started channel must be finalized
/// before it is released; debug builds assert on it. An unfinished stream is still valid, so that a
/// producer fault can be recovered from, but isn't something a producer should leave behind.
public final class Channel: Sendable {
    public let channelID: Event.ID

    private let sessionID: Event.ID
    private let parentID: Event.ID
    private let artifactPath: String
    private let eventFilePath: String
    private let monotonicClock: MonotonicClock
    private let state: Locked<State>

    // MARK: - Nested types

    private enum Phase {
        case initialized, started, finalizing, finalized
    }

    private struct OpenSpan {
        var id: Event.ID
        var order: Int
    }

    private struct PendingAttachment {
        var id: Event.ID
        var fileName: String
        var order: Int
    }

    /// What events being recorded would change in `State`'s bookkeeping, applied once they're written.
    /// Events in a batch can refer to each other, so each is checked against the state as the earlier ones
    /// in the batch would leave it, and nothing changes if one of them is rejected or the write fails.
    private struct Pending {
        var ids: Set<UUIDValue> = []
        /// Spans opened by the batch, or `.some(nil)` for a span it closed.
        var openSpans: [UUIDValue: OpenSpan?] = [:]
        /// Attachments declared by the batch, or `.some(nil)` for one it finalized.
        var attachments: [UUIDValue: PendingAttachment?] = [:]
        var nextOrder: Int
    }

    private struct State {
        var fd: Int32
        var phase = Phase.initialized
        /// Spans opened by events in this stream that have no `Completion` yet. Excludes the channel's own span.
        var openSpans: [UUIDValue: OpenSpan] = [:]
        /// `Attachment` events that have no `AttachmentFinalization` yet.
        var unfinalizedAttachments: [UUIDValue: PendingAttachment] = [:]
        var savingAttachments: Set<UUIDValue> = []
        /// Orders `openSpans` and `unfinalizedAttachments` by when they were recorded, which
        /// the dictionaries don't keep, so `finalize()` can close them in a sensible order.
        var nextOrder = 0
        /// Ids of every event recorded in this stream, for duplicate and parent checks.
        var recordedIDs: Set<UUIDValue> = []
        var pendingSaves = 0
        var finalizeWaiters: [CheckedContinuation<Void, Never>] = []

        /// Throws unless the channel is started and not yet finalized.
        func requireStarted() throws {
            switch phase {
            case .started: return
            case .initialized: throw RecorderError.notStarted
            case .finalizing, .finalized: throw RecorderError.finalized
            }
        }

        func isRecorded(_ id: UUIDValue, _ pending: Pending) -> Bool {
            recordedIDs.contains(id) || pending.ids.contains(id)
        }

        func isOpenSpan(_ id: UUIDValue, _ pending: Pending) -> Bool {
            if let change = pending.openSpans[id] { return change != nil }
            return openSpans[id] != nil
        }

        func isUnfinalizedAttachment(_ id: UUIDValue, _ pending: Pending) -> Bool {
            if let change = pending.attachments[id] { return change != nil }
            return unfinalizedAttachments[id] != nil
        }

        /// Throws unless the channel has been created but not yet started.
        func requireNotStarted() throws {
            switch phase {
            case .initialized: return
            case .started: throw RecorderError.alreadyStarted
            case .finalizing, .finalized: throw RecorderError.finalized
            }
        }
    }

    // MARK: - Initialization

    /// Creates the artifact structure if needed, then the channel's event file with its stream header.
    ///
    /// - Parameters:
    ///   - sessionID: The session the channel belongs to.
    ///   - channelID: The channel identifier; generated if `nil`.
    ///   - parentID: The parent of the `Channel` event; `sessionID` (a top-level channel) if `nil`.
    ///   - artifactPath: The artifact directory the channel writes to.
    ///   - monotonicClock: The clock recorded as `monotonicTime` for events that don't supply their own.
    public init(
        sessionID: Event.ID,
        channelID: Event.ID? = nil,
        parentID: Event.ID? = nil,
        artifactPath: String,
        monotonicClock: MonotonicClock = .suspending
    ) throws {
        let channelID = channelID ?? Identifiers.makeUUID()
        for id in [sessionID, channelID] + (parentID.map { [$0] } ?? []) {
            guard Identifiers.isCanonicalUUID(id) else { throw RecorderError.invalidIdentifier(id) }
        }
        guard !artifactPath.isEmpty else { throw RecorderError.invalidArtifact("empty artifact path") }

        do {
            try Artifact.prepare(artifactPath: artifactPath, sessionID: sessionID)
        } catch let error as RecorderError {
            throw error
        } catch {
            throw RecorderError.io(error)
        }

        let eventFilePath = Artifact.eventFilePath(artifactPath: artifactPath, channelID: channelID)
        let header =
            try JSONCoding.encode(
                Artifact.StreamHeader(
                    ssrStreamVersion: Artifact.streamVersion,
                    sessionID: sessionID,
                    channelID: channelID
                )
            ) + [UInt8(ascii: "\n")]

        let fd: Int32
        do {
            fd = try RawFile.createExclusive(eventFilePath)
            do {
                // A single write, so the header is either complete or absent.
                try header.withUnsafeBytes { try RawFile.writeAll(fd, $0, path: eventFilePath) }
            } catch {
                RawFile.closeFile(fd)
                throw error
            }
        } catch {
            throw RecorderError.io(error)
        }

        self.channelID = channelID
        self.sessionID = sessionID
        self.parentID = parentID ?? sessionID
        self.artifactPath = artifactPath
        self.eventFilePath = eventFilePath
        self.monotonicClock = monotonicClock
        self.state = Locked(State(fd: fd))
    }

    deinit {
        state.withLock { state in
            // A stream left unfinished is valid, since a producer can fault at any time, but a producer
            // that is still running should always finalize. A channel that was never started has nothing
            // to finalize, so a failed `start()` doesn't trip this.
            assert(
                state.phase == .initialized || state.phase == .finalized,
                "Channel must be finalized before it is deinitialized, so its stream is closed properly"
            )
            if state.fd >= 0 { RawFile.closeFile(state.fd) }
        }
    }

    // MARK: - Lifecycle

    /// Records the channel's `Channel` event, the first event in its stream.
    public func start(startTimestamp: Double? = nil, monotonicTime: Double? = nil) throws {
        try state.withLock { state in
            try state.requireNotStarted()
            let event = Event(
                id: channelID,
                parentID: parentID,
                timestamp: startTimestamp,
                monotonicTime: monotonicTime,
                payload: ChannelPayload(processID: currentProcessID())
            )
            try append(event, &state)
            state.phase = .started
        }
    }

    /// Waits for saves in progress, discards unfinalized attachments, interrupts open spans, then
    /// records the channel's own `Completion` as the last event in the stream.
    ///
    /// A channel is finalized once. If this is called more than once, including from several threads at the
    /// same time, one call finalizes the channel and every other call throws `RecorderError.finalized`
    /// straight away. A call that throws doesn't wait for the one that is finalizing, so the stream isn't
    /// complete until that call returns. `record(event:)`, `start` and `save` throw `.finalized` as well once
    /// finalization has begun, except that a save already in progress is waited for and completes.
    ///
    /// - Throws: `RecorderError.notStarted` if the channel hasn't been started, `.finalized` as above, or
    ///   `.io` if the closing events can't be written, in which case the stream is left unfinished.
    public func finalize(
        endTimestamp: Double? = nil,
        monotonicTime: Double? = nil,
        outcome: Outcome = .succeeded
    ) async throws {
        try state.withLock { state in
            try state.requireStarted()
            state.phase = .finalizing
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let idle = state.withLock { state in
                if state.pendingSaves == 0 { return true }
                state.finalizeWaiters.append(continuation)
                return false
            }
            if idle { continuation.resume() }
        }

        try state.withLock { state in
            defer {
                state.phase = .finalized
                RawFile.closeFile(state.fd)
                state.fd = -1
            }
            // Attachments are discarded in the order they were declared, and spans interrupted most
            // recently opened first, so a span's descendants are closed before it is.
            let attachments = state.unfinalizedAttachments.values.sorted { $0.order < $1.order }
            let spans = state.openSpans.values.sorted { $0.order > $1.order }
            if !attachments.isEmpty || !spans.isEmpty {
                reportUnfinishedWork(spans: spans, attachments: attachments)
            }
            for attachment in attachments {
                let discard = AttachmentFinalization(discardReason: "The attachment was never saved")
                try append(Event(parentID: attachment.id, payload: discard), &state)
            }
            for span in spans {
                try append(Event(parentID: span.id, payload: Completion(outcome: .interrupted)), &state)
            }
            let completion = Event(
                parentID: channelID,
                timestamp: endTimestamp,
                monotonicTime: monotonicTime,
                payload: Completion(outcome: outcome)
            )
            try append(completion, &state)
        }
    }

    /// Producers are expected to close their spans and finalize or discard their attachments before
    /// `finalize()`, which cleans up anything left, so leaving work open is logged as an error.
    private func reportUnfinishedWork(spans: [OpenSpan], attachments: [PendingAttachment]) {
        func list(_ ids: [Event.ID]) -> String {
            let shown = ids.prefix(10).joined(separator: ", ")
            return ids.count > 10 ? "\(shown), and \(ids.count - 10) more" : shown
        }
        // The system logger captures interpolated values in a closure, so they are bound to locals first.
        let channel = channelID
        let openSpans = list(spans.map(\.id))
        let openAttachments = list(attachments.map(\.id))
        // Identifiers and counts are safe to log, so they are marked public.
        switch (spans.isEmpty, attachments.isEmpty) {
        case (false, false):
            recorderLogger.error(
                "Channel \(channel, privacy: .public) was finalized with \(spans.count) open span(s), recorded as interrupted: \(openSpans, privacy: .public) and \(attachments.count) unfinalized attachment(s), recorded as discarded: \(openAttachments, privacy: .public)"
            )
        case (false, true):
            recorderLogger.error(
                "Channel \(channel, privacy: .public) was finalized with \(spans.count) open span(s), recorded as interrupted: \(openSpans, privacy: .public)"
            )
        default:
            recorderLogger.error(
                "Channel \(channel, privacy: .public) was finalized with \(attachments.count) unfinalized attachment(s), recorded as discarded: \(openAttachments, privacy: .public)"
            )
        }
    }

    // MARK: - Attachments

    /// Saves `bytes` as the data of an attachment.
    ///
    /// The attachment's `Attachment` event must already have been recorded, and must not have been
    /// finalized or be being saved. When this returns, the data is in the artifact and the attachment's
    /// `AttachmentFinalization`, with its `size`, has been recorded.
    ///
    /// If saving fails, any partial file is removed, a finalization with a `discardReason` describing the
    /// failure is recorded, and this throws `RecorderError.io`. A file that was already at the attachment's
    /// path is never overwritten or removed.
    ///
    /// - Throws: `RecorderError.notStarted` or `.finalized` if the channel isn't started, and
    ///   `.unknownAttachment` if there is no unfinalized `Attachment` event with `attachmentID`, or it is
    ///   already being saved.
    public func save(attachmentWithID attachmentID: Event.ID, bytes: [UInt8]) async throws {
        try await save(attachmentID: attachmentID) { path in
            try bytes.withUnsafeBytes { try FileSystem.writeExclusively($0, to: path) }
        }
    }

    /// Saves the bytes in `buffer` as the data of an attachment. The data isn't copied first, so the memory
    /// `buffer` refers to must stay valid until this returns.
    ///
    /// The attachment's `Attachment` event must already have been recorded, and must not have been
    /// finalized or be being saved. When this returns, the data is in the artifact and the attachment's
    /// `AttachmentFinalization`, with its `size`, has been recorded.
    ///
    /// If saving fails, any partial file is removed, a finalization with a `discardReason` describing the
    /// failure is recorded, and this throws `RecorderError.io`. A file that was already at the attachment's
    /// path is never overwritten or removed.
    ///
    /// - Throws: `RecorderError.notStarted` or `.finalized` if the channel isn't started, and
    ///   `.unknownAttachment` if there is no unfinalized `Attachment` event with `attachmentID`, or it is
    ///   already being saved.
    public func save(attachmentWithID attachmentID: Event.ID, buffer: UnsafeRawBufferPointer) async throws {
        try await save(attachmentID: attachmentID) { path in
            try FileSystem.writeExclusively(buffer, to: path)
        }
    }

    /// Saves a copy of the file at `filePath` as the data of an attachment. The file must stay in place and
    /// unchanged until this returns.
    ///
    /// `filePath` must be a regular file. A directory isn't a valid attachment, so saving one fails like any
    /// other failure below, and nothing is copied. Record the files in a directory as separate attachments.
    ///
    /// The copy is made with `FileManager.copyItem`. On APFS that is a copy-on-write clone, so a large file
    /// is saved almost instantly and takes no extra space; other filesystems may copy the bytes.
    ///
    /// The attachment's `Attachment` event must already have been recorded, and must not have been
    /// finalized or be being saved. When this returns, the data is in the artifact and the attachment's
    /// `AttachmentFinalization`, with its `size`, has been recorded.
    ///
    /// If saving fails, any partial file is removed, a finalization with a `discardReason` describing the
    /// failure is recorded, and this throws `RecorderError.io`. A file that was already at the attachment's
    /// path is never overwritten or removed.
    ///
    /// - Throws: `RecorderError.notStarted` or `.finalized` if the channel isn't started, and
    ///   `.unknownAttachment` if there is no unfinalized `Attachment` event with `attachmentID`, or it is
    ///   already being saved.
    public func save(attachmentWithID attachmentID: Event.ID, filePath: String) async throws {
        try await save(attachmentID: attachmentID) { path in
            try FileSystem.copyExclusively(from: filePath, to: path)
        }
    }

    /// Writes an attachment's data to its file, then records its finalization: a `size` if the write
    /// succeeded, otherwise a `discardReason` after removing the partial file, and the error is rethrown.
    private func save(
        attachmentID: Event.ID,
        writing body: (_ path: String) throws -> Int
    ) async throws {
        guard let key = UUIDValue(attachmentID) else { throw RecorderError.unknownAttachment(attachmentID) }
        let path = try state.withLock { state -> String in
            try state.requireStarted()
            guard let attachment = state.unfinalizedAttachments[key], !state.savingAttachments.contains(key)
            else { throw RecorderError.unknownAttachment(attachmentID) }
            state.savingAttachments.insert(key)
            state.pendingSaves += 1
            return Artifact.attachmentFilePath(
                artifactPath: artifactPath,
                attachmentID: attachmentID,
                fileName: attachment.fileName
            )
        }

        // A file already at the path isn't ours to remove if the save fails.
        let existed = FileSystem.exists(path)
        var result: Result<Int, any Error>
        do {
            result = .success(try body(path))
        } catch {
            result = .failure(error)
        }
        if case .failure = result, !existed { FileSystem.remove(path) }

        let (waiters, recordingError) = state.withLock { state -> ([CheckedContinuation<Void, Never>], (any Error)?) in
            var recordingError: (any Error)?
            let finalization: AttachmentFinalization
            switch result {
            case .success(let size): finalization = .saved(size: size)
            case .failure(let error): finalization = AttachmentFinalization(discardReason: "Saving failed: \(error)")
            }
            do {
                try append(Event(parentID: attachmentID, payload: finalization), &state)
            } catch {
                recordingError = error
            }
            state.savingAttachments.remove(key)
            state.pendingSaves -= 1
            guard state.pendingSaves == 0 else { return ([], recordingError) }
            defer { state.finalizeWaiters = [] }
            return (state.finalizeWaiters, recordingError)
        }
        for waiter in waiters { waiter.resume() }

        if let recordingError { throw recordingError }
        if case .failure(let error) = result { throw RecorderError.io(error) }
    }

    // MARK: - Recording

    /// Records `event`. The channel must be started and not finalized.
    public func record(event: Event) throws {
        try record(events: [event])
    }

    /// Records `events`, in order. The channel must be started and not finalized.
    ///
    /// The batch is checked as a whole, against the stream as each event before it would leave it, so an
    /// event can have an earlier event in the same batch as its parent. If any event is rejected, none are
    /// recorded, and the error says which one, as `events[index]`. The events are written to the stream
    /// together, so no other thread's events come between them.
    ///
    /// If writing fails and this throws `RecorderError.io`, some of the events may have been written, and
    /// the channel doesn't know which. The stream should then be considered unreliable.
    ///
    /// A payload that extends itself, or is a `RootPayload`, is rejected before anything else is checked, so
    /// it's reported as `.invalidEvent` even if the channel isn't started or is finalized, and ahead of
    /// another event's rejection earlier in the batch.
    ///
    /// - Throws: `RecorderError.notStarted` or `.finalized` if the channel isn't started, `.invalidIdentifier`
    ///   or `.invalidEvent` if an event is rejected, and `.io` as above. An empty batch records nothing.
    public func record(events: [Event]) throws {
        // The events are encoded before taking the lock. See `Documentation/Notes/Performance.md`.
        var lines: [UInt8] = []
        for (index, event) in events.enumerated() {
            // Before encoding, which reads the payload type, and so would trap on a cycle.
            do {
                try Self.requireWellFormedPayload(event.payload)
            } catch RecorderError.invalidEvent(let message) where events.count > 1 {
                throw RecorderError.invalidEvent("events[\(index)]: \(message)")
            }
            lines += try encodeLine(event)
        }
        try state.withLock { state in
            try state.requireStarted()
            try write(events, lines: lines, validating: true, &state)
        }
    }

    private func validate(_ event: Event, _ state: State, _ pending: Pending) throws {
        guard let id = UUIDValue(event.id) else { throw RecorderError.invalidIdentifier(event.id) }
        guard let parentID = UUIDValue(event.parentID) else { throw RecorderError.invalidIdentifier(event.parentID) }
        guard !state.isRecorded(id, pending) else {
            throw RecorderError.invalidEvent("duplicate event id \(event.id)")
        }
        // A parent must already be in this stream, so a reader has always seen it first.
        guard state.isRecorded(parentID, pending) else {
            throw RecorderError.invalidEvent("unknown parent \(event.parentID)")
        }
        let names = event.payloadType.components.map(\.name)
        if names.starts(with: ["Start", "Channel"]) {
            throw RecorderError.invalidEvent("a Channel event is recorded by start()")
        }
        switch names.first {
        case "Completion":
            guard state.isOpenSpan(parentID, pending) else {
                throw RecorderError.invalidEvent(
                    "Completion's parent \(event.parentID) is not an open span (the channel's own is closed by finalize())"
                )
            }
        case "Attachment":
            guard let attachment = Self.payload(Attachment.self, in: event.payload) else {
                throw RecorderError.invalidEvent("Attachment payload has no fileName")
            }
            guard !attachment.fileName.contains(where: { $0 == "/" || $0 == "\\" }) else {
                throw RecorderError.invalidEvent(
                    "Attachment fileName '\(attachment.fileName)' contains a path separator")
            }
        case "AttachmentFinalization":
            if case .saved? = Self.payload(AttachmentFinalization.self, in: event.payload) {
                throw RecorderError.invalidEvent(
                    "a saved AttachmentFinalization is recorded by save, which writes the data")
            }
            guard state.isUnfinalizedAttachment(parentID, pending) else {
                throw RecorderError.invalidEvent(
                    "AttachmentFinalization's parent \(event.parentID) is not an unfinalized Attachment")
            }
            guard !state.savingAttachments.contains(parentID) else {
                throw RecorderError.invalidEvent("attachment \(event.parentID) is being saved")
            }
        default:
            break
        }
    }

    private func encodeLine(_ event: Event) throws -> [UInt8] {
        try JSONCoding.encode(event.recorded(using: monotonicClock)) + [UInt8(ascii: "\n")]
    }

    /// Writes an event the channel creates itself, bypassing validation. Called with the lock held.
    private func append(_ event: Event, _ state: inout State) throws {
        try write([event], lines: try encodeLine(event), validating: false, &state)
    }

    /// Checks `events` if `validating`, writes `lines`, their encoding, in one write, then updates the
    /// bookkeeping for all of them. Called with the lock held.
    private func write(_ events: [Event], lines: [UInt8], validating: Bool, _ state: inout State) throws {
        var pending = Pending(nextOrder: state.nextOrder)
        for (index, event) in events.enumerated() {
            if validating {
                do {
                    try validate(event, state, pending)
                } catch RecorderError.invalidEvent(let message) where events.count > 1 {
                    throw RecorderError.invalidEvent("events[\(index)]: \(message)")
                }
            }
            note(event, &pending)
        }

        do {
            try lines.withUnsafeBytes { try RawFile.writeAll(state.fd, $0, path: eventFilePath) }
        } catch {
            throw RecorderError.io(error)
        }

        state.recordedIDs.formUnion(pending.ids)
        for (id, span) in pending.openSpans { state.openSpans[id] = span }
        for (id, attachment) in pending.attachments { state.unfinalizedAttachments[id] = attachment }
        state.nextOrder = pending.nextOrder
    }

    /// Adds the effect of recording `event` on span and attachment bookkeeping to `pending`.
    private func note(_ event: Event, _ pending: inout Pending) {
        guard let id = UUIDValue(event.id), let parent = UUIDValue(event.parentID) else { return }
        pending.ids.insert(id)

        guard event.id != channelID else { return }
        let order = pending.nextOrder
        pending.nextOrder += 1
        switch event.payloadType.components.first?.name {
        case "Start":
            pending.openSpans[id] = .some(OpenSpan(id: event.id, order: order))
        case "Completion":
            pending.openSpans[parent] = .some(nil)
        case "Attachment":
            if let attachment = Self.payload(Attachment.self, in: event.payload) {
                pending.attachments[id] = .some(
                    PendingAttachment(id: event.id, fileName: attachment.fileName, order: order))
            }
        case "AttachmentFinalization":
            pending.attachments[parent] = .some(nil)
        default:
            break
        }
    }

    /// Checks that `payload`'s chain of extensions, by type and by value, ends at `RootPayload` without
    /// repeating, and that `payload` isn't itself a `RootPayload`.
    private static func requireWellFormedPayload(_ payload: any Payload) throws {
        let payloadType = type(of: payload)
        guard let components = payloadType.resolvedPayloadType?.components else {
            throw RecorderError.invalidEvent("\(payloadType) extends itself, directly or through its bases")
        }
        guard !components.isEmpty else {
            throw RecorderError.invalidEvent("a RootPayload is a placeholder for an absent base, not a payload")
        }
        // Each level of the type chain accounts for one `base`, so the chain of values has the same length.
        // This is defensive: with the type chain checked above, a conforming payload can't fail it, but a
        // `base` that returns something other than its declared `Base` chain would otherwise loop forever
        // in `payload(_:in:)`.
        var current = payload
        for _ in components { current = current.base }
        guard current is RootPayload else {
            throw RecorderError.invalidEvent("\(payloadType)'s base payloads don't end at a RootPayload")
        }
    }

    /// The payload of type `type` at the root of `payload`'s chain of extensions, if any.
    ///
    /// `payload` must have passed `requireWellFormedPayload`.
    private static func payload<T: Payload>(_ type: T.Type, in payload: any Payload) -> T? {
        var current = payload
        while true {
            if let match = current as? T { return match }
            if current is RootPayload { return nil }
            current = current.base
        }
    }
}
