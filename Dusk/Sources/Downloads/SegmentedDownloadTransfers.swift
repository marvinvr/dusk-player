import Foundation

/// The transfers of converted downloads that arrive as an HLS segment plan
/// (`HLSSegmentPlan`, Jellyfin; docs/jellyfin/04-architecture.md §15.2).
///
/// - Every segment is its own download task in a dedicated background
///   session (iOS). **Never more than one request may reach the server at a
///   time**: Jellyfin restarts its encoder for a segment ahead of the one it
///   is writing, and a request it has received still does so after the client
///   is gone (#114).
///   - `https://`: the next task is created when the last one ended, and a
///     failed segment is asked for again before any later one.
///     `httpMaximumConnectionsPerHost` is no help: over HTTP/2 one connection
///     carries every queued request at once.
///   - `http://`: all tasks are created up front, so the bytes keep moving
///     while Dusk is suspended. URLSession speaks HTTP/2 only over TLS, so the
///     one connection really sends them one after the other.
/// - iOS may hold back a background-session task created while Dusk is in the
///   background. While the downloads continued-processing task keeps Dusk
///   running there, segments use an in-process session (`setLive`).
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
    /// The same for a reverse proxy that gave up waiting (504, Cloudflare's
    /// 524, usually after 60 s): the server goes on encoding the segment, so
    /// asking again is how a slow server is waited for.
    static let maximumGatewayTimeouts = 15
    private static let retryDelay: TimeInterval = 2
    /// Jellyfin kills an encode it has not heard about for 60 s.
    static let keepAliveInterval: TimeInterval = 20

    static func owns(_ identifier: Int) -> Bool {
        identifier >= identifierBase
    }

    private struct Manifest: Codable {
        let globalKey: String
        let fingerprint: String
        let identifier: Int
        let segmentCount: Int
    }

    private struct RunningTask: Hashable {
        /// Task identifiers are only unique per session.
        let sessionIdentifier: String?
        let taskIdentifier: Int

        init(_ task: URLSessionTask, in session: URLSession) {
            sessionIdentifier = session.configuration.identifier
            taskIdentifier = task.taskIdentifier
        }
    }

    /// Mutable state is guarded by `lock` (`running`, `attempts`) or `fileQueue` (`isJoining`).
    private final class Job: @unchecked Sendable {
        let identifier: Int
        let globalKey: String
        let directory: URL
        let plan: HLSSegmentPlan
        let allowsExpensiveNetworkAccess: Bool
        let allowsConstrainedNetworkAccess: Bool
        /// Start order: the first job of a server finishes before the next begins.
        let order: Int
        let host: String
        /// `http://`: tasks may be created ahead (see the type comment).
        let allowsQueueing: Bool
        /// Created tasks that have not ended → segment index.
        var running: [RunningTask: Int] = [:]
        var attempts: [Int: Int] = [:]
        var isJoining = false

        init(identifier: Int, globalKey: String, directory: URL, plan: HLSSegmentPlan, order: Int,
             allowsExpensiveNetworkAccess: Bool, allowsConstrainedNetworkAccess: Bool) {
            self.identifier = identifier
            self.globalKey = globalKey
            self.directory = directory
            self.plan = plan
            self.order = order
            let url = plan.initSegment.url
            host = "\(url?.host ?? ""):\(url?.port ?? 0)"
            allowsQueueing = url?.scheme?.lowercased() == "http"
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
    /// Guarded by `lock`.
    private var startedJobs = 0
    /// Guarded by `lock`. New tasks go to `liveSession`.
    private var isLive = false
    /// On `fileQueue`. Failed segments waiting for their next attempt.
    private var pendingRetries = 0
    /// On `fileQueue`.
    private var isKeepingAlive = false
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
        return makeSession(configuration)
    }()

    /// In-process, for tasks created while Dusk runs in the background.
    private lazy var liveSession: URLSession = makeSession(.default)

    private func makeSession(_ configuration: URLSessionConfiguration) -> URLSession {
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true
        configuration.waitsForConnectivity = true
        configuration.httpMaximumConnectionsPerHost = 1
        // The first segment waits for the encoder to start (~25 s measured
        // for a 4K source); later ones for the encoder to reach them.
        configuration.timeoutIntervalForRequest = 300
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    init(directory: URL, eventHandler: @escaping @Sendable (DownloadTransferEvent) -> Void) {
        self.directory = directory
        self.eventHandler = eventHandler
        super.init()
        _ = liveSession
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
        lock.lock()
        startedJobs += 1
        let order = startedJobs
        lock.unlock()
        let job = Job(
            identifier: identifier, globalKey: globalKey, directory: jobDirectory, plan: plan, order: order,
            allowsExpensiveNetworkAccess: allowsExpensiveNetworkAccess,
            allowsConstrainedNetworkAccess: allowsConstrainedNetworkAccess
        )
        lock.lock()
        let previous = jobs.updateValue(job, forKey: globalKey)
        lock.unlock()

        // Tasks of an earlier plan (another server session, or a process iOS
        // relaunched) are replaced; a segment one of them already saved counts.
        cancelTasks(globalKey: globalKey) { [weak self] in
            guard let self else { return }
            if let previous, previous.plan.stop != job.plan.stop { self.send(previous.plan.stop) }
            self.fileQueue.async { self.advance(job) }
        }
        return identifier
    }

    /// Whether new tasks use the in-process session (see the type comment).
    func setLive(_ live: Bool) {
        lock.lock()
        isLive = live
        lock.unlock()
    }

    /// Dusk may be suspended now: an outstanding in-process request is asked
    /// for again in the background session. Call `setLive(false)` first.
    /// `completion` runs once the new task exists.
    func moveLiveTasksToBackgroundSession(completion: @escaping @Sendable () -> Void) {
        liveSession.getAllTasks { tasks in
            self.lock.lock()
            let live = Set(tasks.map(\.taskIdentifier))
            for job in self.jobs.values {
                job.running = job.running.filter {
                    $0.key.sessionIdentifier != nil || !live.contains($0.key.taskIdentifier)
                }
            }
            self.lock.unlock()
            tasks.forEach { $0.cancel() }
            self.fileQueue.async {
                self.pump()
                completion()
            }
        }
    }

    /// Stops the job's tasks and keeps its saved segments; reports `.paused`
    /// without resume data (the next `start` resumes from the segments).
    func pause(identifier: Int) {
        let job = removeJob(identifier: identifier)
        let globalKey = job?.globalKey ?? savedGlobalKey(identifier: identifier)
        end(job, globalKey: globalKey)
        eventHandler(.paused(taskIdentifier: identifier, globalKey: globalKey, resumeData: nil))
    }

    /// Stops the job and deletes its saved segments.
    func cancel(identifier: Int) {
        let job = removeJob(identifier: identifier)
        let globalKey = job?.globalKey ?? savedGlobalKey(identifier: identifier)
        end(job, globalKey: globalKey)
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
        end(job, globalKey: globalKey)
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

    /// On `fileQueue`. Reports progress, asks for what is missing, and joins
    /// when all are saved.
    private func advance(_ job: Job) {
        guard isCurrent(job), !job.isJoining else { return }
        let count = job.plan.segments.count
        let sizes = (-1..<count).compactMap { fileSize(segmentURL($0, in: job.directory)) }
        eventHandler(.progress(
            taskIdentifier: job.identifier,
            globalKey: job.globalKey,
            progress: Double(sizes.count) / Double(count + 1),
            downloadedBytes: sizes.reduce(0, +),
            totalBytes: 0
        ))
        pump()
        if sizes.count == count + 1 { joinSegments(of: job) }
    }

    /// On `fileQueue`. Creates the tasks that may exist now, the jobs in the
    /// order they started.
    ///
    /// Kept to plain loops over a snapshot: an earlier form (tuple
    /// destructuring, a closure over the loop variable) crashed Swift 6.4.4's
    /// CopyPropagation pass in Release builds.
    private func pump() {
        lock.lock()
        let ordered = jobs.values.sorted { $0.order < $1.order }
        var running: [Set<Int>] = []
        for job in ordered {
            running.append(Set(job.running.values))
        }
        let queuesAheadAllowed = !isLive
        lock.unlock()
        var busyHosts = Set<String>()
        for index in ordered.indices where !running[index].isEmpty {
            busyHosts.insert(ordered[index].host)
        }
        for index in ordered.indices {
            let job = ordered[index]
            guard !job.isJoining else { continue }
            let next = segmentsToRequest(
                for: job,
                running: running[index],
                queuesAhead: job.allowsQueueing && queuesAheadAllowed,
                isServerBusy: busyHosts.contains(job.host)
            )
            for segment in next {
                enqueue(segment, of: job)
            }
            if !next.isEmpty { busyHosts.insert(job.host) }
        }
        if !busyHosts.isEmpty { keepAlive() }
    }

    /// On `fileQueue`.
    private func segmentsToRequest(for job: Job, running: Set<Int>, queuesAhead: Bool, isServerBusy: Bool) -> [Int] {
        let directory = job.directory
        return Self.segmentsToRequest(
            count: job.plan.segments.count,
            running: running,
            queuesAhead: queuesAhead,
            isServerBusy: isServerBusy,
            isSaved: { [unowned self] segment in self.fileSize(self.segmentURL(segment, in: directory)) != nil }
        )
    }

    /// On `fileQueue`. Repeats the plans' keep-alive while segments are
    /// awaited (and Dusk is not suspended).
    private func keepAlive() {
        guard !isKeepingAlive else { return }
        isKeepingAlive = true
        fileQueue.asyncAfter(deadline: .now() + Self.keepAliveInterval) {
            self.isKeepingAlive = false
            self.lock.lock()
            let waiting = self.jobs.values.filter { !$0.running.isEmpty }
            self.lock.unlock()
            guard !waiting.isEmpty else { return }
            waiting.forEach { self.send($0.plan.keepAlive) }
            self.keepAlive()
        }
    }

    /// Which segments (-1 is the init segment) get a task now: every missing
    /// one without a task when `queuesAhead`; otherwise the lowest missing one,
    /// and only while nothing else is asked of the server.
    static func segmentsToRequest(
        count: Int, running: Set<Int>, queuesAhead: Bool, isServerBusy: Bool, isSaved: (Int) -> Bool
    ) -> [Int] {
        if queuesAhead { return (-1..<count).filter { !running.contains($0) && !isSaved($0) } }
        guard running.isEmpty, !isServerBusy else { return [] }
        return (-1..<count).first { !isSaved($0) }.map { [$0] } ?? []
    }

    private func enqueue(_ index: Int, of job: Job) {
        var request = index < 0 ? job.plan.initSegment : job.plan.segments[index]
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.allowsExpensiveNetworkAccess = job.allowsExpensiveNetworkAccess
        request.allowsConstrainedNetworkAccess = job.allowsConstrainedNetworkAccess
        lock.lock()
        let target = isLive ? liveSession : session
        lock.unlock()
        let task = target.downloadTask(with: request)
        task.taskDescription = TaskTag(
            fingerprintTag: Self.fingerprintTag(job.plan.fingerprint), index: index, globalKey: job.globalKey
        ).description
        lock.lock()
        let current = jobs[job.globalKey] === job
        if current { job.running[RunningTask(task, in: target)] = index }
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
        end(job, globalKey: job.globalKey)
        eventHandler(.failed(taskIdentifier: job.identifier, globalKey: job.globalKey, error: error))
    }

    /// Counts one more attempt at `index`; false once it has used them all.
    private func recordAttempt(_ index: Int, of job: Job, limit: Int = maximumAttempts) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let attempts = job.attempts[index, default: 0] + 1
        job.attempts[index] = attempts
        return attempts < limit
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
        // Dusk's own cancels give the task up first, so they end here.
        let wasOwned = job?.running.removeValue(forKey: RunningTask(task, in: session)) != nil
        lock.unlock()
        guard let job, wasOwned else { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        fileQueue.async {
            guard self.isCurrent(job) else { return }
            if self.fileSize(self.segmentURL(tag.index, in: job.directory)) != nil {
                self.advance(job)
            } else if self.recordAttempt(
                tag.index, of: job,
                limit: status == 504 || status == 524 ? Self.maximumGatewayTimeouts : Self.maximumAttempts
            ) {
                self.pendingRetries += 1
                self.fileQueue.asyncAfter(deadline: .now() + Self.retryDelay) {
                    self.pendingRetries -= 1
                    self.advance(job)
                }
            } else if let status, !(200...299).contains(status) {
                self.fail(job, error: status == 401 ? MediaServiceError.unauthorized : MediaServiceError.httpError(statusCode: status))
            } else {
                self.fail(job, error: error ?? MediaServiceError.networkError("The segment could not be downloaded."))
            }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        // Suspended with no task outstanding, the download would stand still:
        // the next one (a retry waits a moment) is created before iOS hears
        // that Dusk is done.
        let finish: @Sendable () -> Void = {
            self.eventHandler(.backgroundEventsFinished(sessionIdentifier: session.configuration.identifier ?? ""))
        }
        fileQueue.async {
            if self.pendingRetries > 0 {
                self.fileQueue.asyncAfter(deadline: .now() + Self.retryDelay + 0.5, execute: finish)
            } else {
                finish()
            }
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

    /// Cancels a removed job's request, then ends the server's encode (in
    /// that order: a request the server still works on can start a new one),
    /// and lets the next job begin.
    private func end(_ job: Job?, globalKey: String?) {
        cancelTasks(globalKey: globalKey) {
            self.send(job?.plan.stop)
            self.fileQueue.async { self.pump() }
        }
    }

    private func cancelTasks(globalKey: String?, completion: @escaping @Sendable () -> Void) {
        session.getAllTasks { tasks in
            self.liveSession.getAllTasks { liveTasks in
                for task in tasks + liveTasks where globalKey != nil && TaskTag(task.taskDescription)?.globalKey == globalKey {
                    task.cancel()
                }
                completion()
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
