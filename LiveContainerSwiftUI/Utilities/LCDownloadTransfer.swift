import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct LCDownloadTransfer: Sendable {
    enum Phase: Sendable { case connecting, downloading, processing }
    var phase = Phase.connecting
    private(set) var received: Int64 = 0
    private(set) var expected: Int64 = 0
    private(set) var bytesPerSecond: Double = 0
    private var sampleBytes: Int64 = 0
    private var sampleTime: TimeInterval
    private var lastDataTime: TimeInterval

    init(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        sampleTime = now
        lastDataTime = now
    }

    var fraction: Float? {
        guard expected > 0 else { return nil }
        return min(1, max(0, Float(received) / Float(expected)))
    }

    mutating func record(received: Int64, expected: Int64, now: TimeInterval) {
        guard phase != .processing else { return }
        let bytes = max(0, received)
        if bytes > self.received { lastDataTime = now }
        if bytes < sampleBytes {
            sampleTime = now
            sampleBytes = bytes
            bytesPerSecond = 0
        }
        self.received = bytes
        self.expected = max(0, expected)
        phase = .downloading
        let elapsed = now - sampleTime
        guard elapsed >= 0.35 else { return }
        bytesPerSecond = max(0, Double(bytes - sampleBytes) / elapsed)
        sampleTime = now
        sampleBytes = bytes
    }

    func isWaiting(now: TimeInterval) -> Bool {
        phase == .downloading && now - lastDataTime >= 3
    }

    func speed(now: TimeInterval) -> Int64 {
        guard phase == .downloading && !isWaiting(now: now) else { return 0 }
        return Int64(min(1_000_000_000_000_000, max(0, bytesPerSecond)))
    }
}

/// Network success is still conditional on the caller owning the active request
/// when its queued completion reaches the UI actor.
struct LCDownloadCompletionGate {
    private(set) var activeID: UUID?

    mutating func begin() -> UUID {
        let id = UUID()
        activeID = id
        return id
    }

    mutating func complete(id: UUID, result: Result<Void, Error>, cancelled: Bool) -> Result<Void, Error> {
        guard activeID == id else { return .failure(CancellationError()) }
        activeID = nil
        return cancelled ? .failure(CancellationError()) : result
    }
}

/// Each operation owns its completion and destination. Cancellation makes later
/// delegate callbacks inert, including a late temporary-file callback.
final class LCDownloadOperation: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let id: UUID
    private let destination: URL
    private let lock = NSLock()
    private var transfer = LCDownloadTransfer()
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var completion: (@Sendable (Result<Void, Error>) -> Void)?
    private let progress: @Sendable (LCDownloadTransfer) -> Void

    init(id: UUID, destination: URL,
         progress: @escaping @Sendable (LCDownloadTransfer) -> Void,
         completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        self.id = id
        self.destination = destination
        self.progress = progress
        self.completion = completion
    }

    func start(url: URL, configuration: URLSessionConfiguration) {
        lock.lock()
        defer { lock.unlock() }
        guard completion != nil, session == nil else { return }
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
        self.session = session
        task = session.downloadTask(with: url)
        task?.resume()
    }

    func snapshot() -> LCDownloadTransfer? {
        lock.lock()
        defer { lock.unlock() }
        return completion == nil ? nil : transfer
    }

    func cancel() { resolve { .failure(CancellationError()) } }

    func receive(received: Int64, expected: Int64, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.lock()
        guard completion != nil else { lock.unlock(); return }
        transfer.record(received: received, expected: expected, now: now)
        let value = transfer
        lock.unlock()
        progress(value)
    }

    func acceptDownloadedFile(at location: URL, response: URLResponse?) {
        lock.lock()
        guard completion != nil else { lock.unlock(); return }
        transfer.phase = .processing
        let value = transfer
        lock.unlock()
        progress(value)
        resolve {
            guard let response = response as? HTTPURLResponse else { return .failure(URLError(.badServerResponse)) }
            guard (200...299).contains(response.statusCode) else {
                return .failure(NSError(domain: "LCDownloadHTTP", code: response.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: String(format: NSLocalizedString("HTTP Error: %d", comment: "Download error"), response.statusCode)]))
            }
            do {
                try FileManager.default.moveItem(at: location, to: destination)
                return .success(())
            } catch { return .failure(error) }
        }
    }

    private func resolve(_ result: () -> Result<Void, Error>) {
        lock.lock()
        guard let completion else { lock.unlock(); return }
        // File handoff and cancellation compete under one lock, so a cancelled
        // operation can never publish a file after its replacement has started.
        let outcome = result()
        self.completion = nil
        let session = self.session
        self.session = nil
        task = nil
        lock.unlock()
        if case .success = outcome { session?.finishTasksAndInvalidate() }
        else { session?.invalidateAndCancel() }
        completion(outcome)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        receive(received: totalBytesWritten, expected: totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // URLSession removes this temporary URL when the delegate returns.
        acceptDownloadedFile(at: location, response: downloadTask.response)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        resolve { .failure(error ?? URLError(.cannotCreateFile)) }
    }
}
