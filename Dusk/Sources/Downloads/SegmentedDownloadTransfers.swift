import Foundation

/// The transfers of converted downloads that arrive as an HLS segment plan
/// (`HLSSegmentPlan`, Jellyfin; docs/jellyfin/04-architecture.md §15.2).
///
/// - Every segment is its own download task in a dedicated background
///   session (iOS), created in order when the download starts, so the server's
///   encoder is asked for them in sequence and the bytes keep moving while
///   Dusk is suspended. One connection, so requests never run ahead of the
///   encoder (Jellyfin's segment handler restarts the encode for a segment
///   far ahead of the one it is writing; read from its source, not measured).
///   A task waiting behind the connection limit does not time out (checked
///   for a default session, which Mac uses).
/// - Saved segments live in `Segments/{hash(globalKey)}/` next to a manifest
///   (global key, plan fingerprint, job identifier, segment count). No URL is
///   stored: the plan's requests carry the server token. A pause, relaunch or
///   new server session keeps every saved segment; the next `start` with a
///   plan of the same fingerprint fetches only the missing ones.
/// - When the last one is saved, `FragmentedMP4Joiner` writes the MP4 and the
///   job reports `.finished` like any other transfer.
///
/// Job identifiers start at `identifierBase`, above every URLSession task
/// identifier, so a record's `downloadTaskIdentifier` names its transfer kind.
/// Jobs exist in memory only for this process; after a relaunch the manager
/// requeues the record, and its new `start` picks the saved segments up.
final class SegmentedDownloadTransfers: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let sessionIdentifier = "com.dusk-player.app.downloads.segments"
    static let identifierBase = 1 << 40
    /// Attempts per segment before the download fails (its saved segments stay).
    static let maximumAttempts = 4

    static func owns(_ identifier: Int) -> Bool {
        identifier >= identifierBase
    }

    private struct Manifest: Codable {
        let globalKey: String
        let fingerprint: String
        let identifier: Int
        let segmentCount: Int
    }

    /// Mutable state is guarded by `lock` (`tasks`, `attempts`) or `fileQueue` (`isJoining`).
    private final class Job: @unchecked Sendable {
        let identifier: Int
        let globalKey: String
        let directory: URL
        let plan: HLSSegmentPlan
        let allowsExpensiveNetworkAccess: Bool
        let allowsConstrainedNetworkAccess: Bool
        /// Running tasks of this job: task identifier → segment index.
        var tasks: [Int: Int] = [:]
        var attempts: [Int: Int] = [:]
        var isJoining = false

        init(identifier: Int, globalKey: String, directory: URL, plan: HLSSegmentPlan,
             allowsExpensiveNetworkAccess: Bool, allowsConstrainedNetworkAccess: Bool) {
            self.identifier = identifier
            self.globalKey = globalKey
            self.directory = directory
            self.plan = plan
            self.allowsExpensiveNetworkAccess = allowsExpensiveNetworkAccess
            self.allowsConstrainedNetworkAccess = allowsConstrainedNetworkAccess
        }
    }

    /// `{tag}|{index}|{globalKey}`: the plan's fingerprint tag, the segment
    /// index (-1 for the init segment) and the record. Survives a relaunch.
    private struct TaskTag {
        let fingerprintTag: String
        let index: Int
        let globalKey: String

        var description: String { "\(fingerprintTag)|\(index)|\(globalKey)" }

        init(fingerprintTag: String, index: Int, globalKey: String) {
            self.fingerprintTag = fingerprintTag
            self.index = index
            self.globalKey = globalKey
        }

        init?(_ description: String?) {
            let parts = description?.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false) ?? []
            guard parts.count == 3, let index = Int(parts[1]) else { return nil }
            fingerprintTag = String(parts[0])
            self.index = index
            globalKey = String(parts[2])
        }
    }

    private let directory: URL
    private let eventHandler: @Sendable (DownloadTransferEvent) -> Void
    private let lock = NSLock()
    /// Guarded by `lock`. By global key.
    private var jobs: [String: Job] = [:]
    /// Files, manifests and joining. Serial, so a background wake's
    /// `backgroundEventsFinished` follows the join it triggered.
    private let fileQueue = DispatchQueue(label: "com.dusk.downloads.segments", qos: .utility)

    private lazy var session: URLSession = {
        #if os(iOS)
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        #else
        let configuration = URLSessionConfiguration.default
        #endif
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true
        configuration.waitsForConnectivity = true
        configuration.httpMaximumConnectionsPerHost = 1
        // The first segment waits for the encoder to start (~25 s measured
        // for a 4K source); later ones for the encoder to reach them.
        configuration.timeoutIntervalForRequest = 300
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    init(directory: URL, eventHandler: @escaping @Sendable (DownloadTransferEvent) -> Void) {
        self.directory = directory
        self.eventHandler = eventHandler
        super.init()
        // Saved jobs may have tasks iOS finished while Dusk was not running;
        // their events are only delivered to a session with this identifier.
        if !savedJobDirectories().isEmpty { _ = session }
    }

    // MARK: Control

    /// Starts (or continues) the download of `plan` for `globalKey` and returns
    /// the job identifier, the same one for every plan of the same fingerprint.
    func start(
        plan: HLSSegmentPlan,
        globalKey: String,
        allowsExpensiveNetworkAccess: Bool,
        allowsConstrainedNetworkAccess: Bool
    ) throws -> Int {
        guard !plan.segments.isEmpty else { throw MediaServiceError.invalidURL }
        for request in [plan.initSegment] + plan.segments {
            try TransportSecurity.validate(request)
        }
        let jobDirectory = directory(for: globalKey)
        let identifier: Int = try fileQueue.sync {
            if let manifest = loadManifest(in: jobDirectory), manifest.globalKey == globalKey,
               manifest.fingerprint == plan.fingerprint, manifest.segmentCount == plan.segments.count {
                return manifest.identifier
            }
            try? FileManager.default.removeItem(at: jobDirectory)
            try FileManager.default.createDirectory(at: jobDirectory, withIntermediateDirectories: true)
            let manifest = Manifest(
                globalKey: globalKey,
                fingerprint: plan.fingerprint,
                identifier: Self.identifierBase + Int.random(in: 0..<(1 << 30)),
                segmentCount: plan.segments.count
            )
            try JSONEncoder().encode(manifest).write(to: manifestURL(in: jobDirectory), options: .atomic)
            return manifest.identifier
        }
        let job = Job(
            identifier: identifier, globalKey: globalKey, directory: jobDirectory, plan: plan,
            allowsExpensiveNetworkAccess: allowsExpensiveNetworkAccess,
            allowsConstrainedNetworkAccess: allowsConstrainedNetworkAccess
        )
        lock.lock()
        let previous = jobs.updateValue(job, forKey: globalKey)
        lock.unlock()
        if let previous, previous.plan.stop != job.plan.stop { send(previous.plan.stop) }

        // Tasks of an earlier plan (another server session, or a process iOS
        // relaunched) are replaced; a segment one of them already saved counts.
        session.getAllTasks { [weak self] tasks in
            guard let self else { return }
            for task in tasks where TaskTag(task.taskDescription)?.globalKey == globalKey
                && !self.isOwned(task.taskIdentifier, by: job) {
                task.cancel()
            }
            self.fileQueue.async { self.advance(job) }
        }
        return identifier
    }

    /// Stops the job's tasks and keeps its saved segments; reports `.paused`
    /// without resume data (the next `start` resumes from the segments).
    func pause(identifier: Int) {
        let job = removeJob(identifier: identifier)
        let globalKey = job?.globalKey ?? savedGlobalKey(identifier: identifier)
        cancelTasks(globalKey: globalKey)
        send(job?.plan.stop)
        eventHandler(.paused(taskIdentifier: identifier, globalKey: globalKey, resumeData: nil))
    }

    /// Stops the job and deletes its saved segments.
    func cancel(identifier: Int) {
        let job = removeJob(identifier: identifier)
        let globalKey = job?.globalKey ?? savedGlobalKey(identifier: identifier)
        cancelTasks(globalKey: globalKey)
        send(job?.plan.stop)
        if let globalKey {
            let jobDirectory = directory(for: globalKey)
            fileQueue.async { try? FileManager.default.removeItem(at: jobDirectory) }
        }
        eventHandler(.cancelled(taskIdentifier: identifier, globalKey: globalKey))
    }

    /// The record of a saved job that is not running in this process (its
    /// background tasks may still be).
    private func savedGlobalKey(identifier: Int) -> String? {
        fileQueue.sync {
            savedJobDirectories().lazy.compactMap { self.loadManifest(in: $0) }.first { $0.identifier == identifier }?.globalKey
        }
    }

    /// Drops everything saved for `globalKey` (a deleted or restarted
    /// download), without an event.
    func discard(globalKey: String) {
        lock.lock()
        let job = jobs.removeValue(forKey: globalKey)
        lock.unlock()
        cancelTasks(globalKey: globalKey)
        send(job?.plan.stop)
        let jobDirectory = directory(for: globalKey)
        fileQueue.async { try? FileManager.default.removeItem(at: jobDirectory) }
    }

    /// Deletes saved jobs (and stray tasks) of records no longer in flight.
    func prune(keeping globalKeys: Set<String>) {
        fileQueue.async {
            let directories = self.savedJobDirectories()
            guard !directories.isEmpty else { return }
            for directory in directories {
                guard let manifest = self.loadManifest(in: directory), globalKeys.contains(manifest.globalKey) else {
                    try? FileManager.default.removeItem(at: directory)
                    continue
                }
            }
            self.session.getAllTasks { tasks in
                for task in tasks {
                    guard let tag = TaskTag(task.taskDescription), !globalKeys.contains(tag.globalKey) else { continue }
                    task.cancel()
                }
            }
        }
    }

    // MARK: Progress

    /// On `fileQueue`. Reports progress, creates the tasks for the segments
    /// still missing (none already running), and joins when all are saved.
    private func advance(_ job: Job) {
        guard isCurrent(job), !job.isJoining else { return }
        let count = job.plan.segments.count
        var missing: [Int] = []
        var bytes: Int64 = 0
        for index in -1..<count {
            if let size = fileSize(segmentURL(index, in: job.directory)) {
                bytes += size
            } else {
                missing.append(index)
            }
        }
        let saved = count + 1 - missing.count
        eventHandler(.progress(
            taskIdentifier: job.identifier,
            globalKey: job.globalKey,
            progress: Double(saved) / Double(count + 1),
            downloadedBytes: bytes,
            totalBytes: 0
        ))
        guard missing.isEmpty else {
            lock.lock()
            let running = Set(job.tasks.values)
            lock.unlock()
            for index in missing where !running.contains(index) {
                enqueue(index, of: job)
            }
            return
        }
        joinSegments(of: job)
    }

    private func enqueue(_ index: Int, of job: Job) {
        var request = index < 0 ? job.plan.initSegment : job.plan.segments[index]
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.allowsExpensiveNetworkAccess = job.allowsExpensiveNetworkAccess
        request.allowsConstrainedNetworkAccess = job.allowsConstrainedNetworkAccess
        let task = session.downloadTask(with: request)
        task.taskDescription = TaskTag(
            fingerprintTag: Self.fingerprintTag(job.plan.fingerprint), index: index, globalKey: job.globalKey
        ).description
        lock.lock()
        let current = jobs[job.globalKey] === job
        if current { job.tasks[task.taskIdentifier] = index }
        lock.unlock()
        guard current else {
            task.cancel()
            return
        }
        task.resume()
    }

    /// On `fileQueue`.
    private func joinSegments(of job: Job) {
        job.isJoining = true
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        do {
            try FragmentedMP4Joiner.join(
                initSegment: segmentURL(-1, in: job.directory),
                segments: job.plan.segments.indices.map { segmentURL($0, in: job.directory) },
                to: output
            )
        } catch {
            try? FileManager.default.removeItem(at: output)
            job.isJoining = false
            // A damaged segment is fetched again, within its attempts.
            let index: Int? = switch error as? FragmentedMP4Joiner.JoinError {
            case .invalidInitSegment: -1
            case let .invalidSegment(index): index
            case nil: nil
            }
            if let index, recordAttempt(index, of: job) {
                try? FileManager.default.removeItem(at: segmentURL(index, in: job.directory))
                advance(job)
            } else {
                fail(job, error: MediaServiceError.decodingError("The converted download could not be assembled."))
            }
            return
        }
        guard removeJob(job) else {
            try? FileManager.default.removeItem(at: output)
            return
        }
        try? FileManager.default.removeItem(at: job.directory)
        send(job.plan.stop)
        let size = fileSize(output) ?? 0
        eventHandler(.finished(
            taskIdentifier: job.identifier,
            globalKey: job.globalKey,
            temporaryURL: output,
            response: DownloadTransferResponse(statusCode: 200, mimeType: "video/mp4", expectedContentLength: size)
        ))
    }

    private func fail(_ job: Job, error: Error) {
        guard removeJob(job) else { return }
        cancelTasks(globalKey: job.globalKey)
        send(job.plan.stop)
        eventHandler(.failed(taskIdentifier: job.identifier, globalKey: job.globalKey, error: error))
    }

    /// Counts one more attempt at `index`; false once it has used them all.
    private func recordAttempt(_ index: Int, of job: Job) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let attempts = job.attempts[index, default: 0] + 1
        job.attempts[index] = attempts
        return attempts < Self.maximumAttempts
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let tag = TaskTag(downloadTask.taskDescription),
              let status = (downloadTask.response as? HTTPURLResponse)?.statusCode, (200...299).contains(status) else { return }
        let jobDirectory = directory(for: tag.globalKey)
        // `location` is gone once this returns: move it now.
        fileQueue.sync {
            guard let manifest = loadManifest(in: jobDirectory), manifest.globalKey == tag.globalKey,
                  Self.fingerprintTag(manifest.fingerprint) == tag.fingerprintTag,
                  tag.index >= -1, tag.index < manifest.segmentCount,
                  (fileSize(location) ?? 0) > 0 else { return }
            let target = segmentURL(tag.index, in: jobDirectory)
            try? FileManager.default.removeItem(at: target)
            try? FileManager.default.moveItem(at: location, to: target)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let tag = TaskTag(task.taskDescription) else { return }
        lock.lock()
        let job = jobs[tag.globalKey]
        let wasOwned = job?.tasks.removeValue(forKey: task.taskIdentifier) != nil
        lock.unlock()
        guard let job, wasOwned else { return }
        if (error as? URLError)?.code == .cancelled { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        fileQueue.async {
            guard self.isCurrent(job) else { return }
            if self.fileSize(self.segmentURL(tag.index, in: job.directory)) != nil {
                self.advance(job)
            } else if self.recordAttempt(tag.index, of: job) {
                self.fileQueue.asyncAfter(deadline: .now() + 2) { self.advance(job) }
            } else if let status, !(200...299).contains(status) {
                self.fail(job, error: status == 401 ? MediaServiceError.unauthorized : MediaServiceError.httpError(statusCode: status))
            } else {
                self.fail(job, error: error ?? MediaServiceError.networkError("The segment could not be downloaded."))
            }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        fileQueue.async {
            self.eventHandler(.backgroundEventsFinished(sessionIdentifier: session.configuration.identifier ?? ""))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(TransportSecurity.allowsRedirect(request, original: task.originalRequest) ? request : nil)
    }

    // MARK: Helpers

    private func isOwned(_ taskIdentifier: Int, by job: Job) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return job.tasks[taskIdentifier] != nil
    }

    private func isCurrent(_ job: Job) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return jobs[job.globalKey] === job
    }

    /// Removes `job` if it is still the current one for its key.
    private func removeJob(_ job: Job) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard jobs[job.globalKey] === job else { return false }
        jobs.removeValue(forKey: job.globalKey)
        return true
    }

    private func removeJob(identifier: Int) -> Job? {
        lock.lock()
        defer { lock.unlock() }
        guard let job = jobs.values.first(where: { $0.identifier == identifier }) else { return nil }
        jobs.removeValue(forKey: job.globalKey)
        return job
    }

    private func cancelTasks(globalKey: String?) {
        guard let globalKey else { return }
        session.getAllTasks { tasks in
            for task in tasks where TaskTag(task.taskDescription)?.globalKey == globalKey {
                task.cancel()
            }
        }
    }

    private func send(_ request: URLRequest?) {
        guard let request, (try? TransportSecurity.validate(request)) != nil else { return }
        TransportSecurity.session.dataTask(with: request).resume()
    }

    private func directory(for globalKey: String) -> URL {
        directory.appendingPathComponent(DownloadFileStore.hash(globalKey), isDirectory: true)
    }

    private func manifestURL(in jobDirectory: URL) -> URL {
        jobDirectory.appendingPathComponent("job.json")
    }

    private func segmentURL(_ index: Int, in jobDirectory: URL) -> URL {
        jobDirectory.appendingPathComponent(index < 0 ? "init.mp4" : String(format: "%05d.m4s", index))
    }

    private func loadManifest(in jobDirectory: URL) -> Manifest? {
        guard let data = try? Data(contentsOf: manifestURL(in: jobDirectory)) else { return nil }
        return try? JSONDecoder().decode(Manifest.self, from: data)
    }

    private func savedJobDirectories() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
    }

    private func fileSize(_ url: URL) -> Int64? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
              size.int64Value > 0 else { return nil }
        return size.int64Value
    }

    private static func fingerprintTag(_ fingerprint: String) -> String {
        String(DownloadFileStore.hash(fingerprint).prefix(12))
    }
}
