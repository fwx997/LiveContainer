"""Exercise real transfer sampling, cancellation and synchronous file handoff."""
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
TRANSFER = ROOT / "LiveContainerSwiftUI/Utilities/LCDownloadTransfer.swift"
VIEW = ROOT / "LiveContainerSwiftUI/Views/AppList/LCDownloadView.swift"

PROGRAM = r'''
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Result<Void, Error>] = []
    private var updates: [LCDownloadTransfer] = []
    func complete(_ result: Result<Void, Error>) { lock.lock(); defer { lock.unlock() }; results.append(result) }
    func progress(_ value: LCDownloadTransfer) { lock.lock(); defer { lock.unlock() }; updates.append(value) }
    var count: Int { lock.lock(); defer { lock.unlock() }; return results.count }
    var updateCount: Int { lock.lock(); defer { lock.unlock() }; return updates.count }
    var last: Result<Void, Error>? { lock.lock(); defer { lock.unlock() }; return results.last }
}

func expectFailure(_ events: Events, cancelled: Bool = false) {
    precondition(events.count == 1)
    guard case .failure(let error)? = events.last else { preconditionFailure("Expected failure") }
    if cancelled { precondition(error is CancellationError) }
}

func sampling() {
    var value = LCDownloadTransfer(now: 0)
    precondition(value.phase == .connecting && value.fraction == nil)
    value.record(received: 500, expected: 1000, now: 0.5)
    precondition(value.speed(now: 0.5) == 1000 && value.fraction == 0.5)
    value.record(received: 500, expected: 1000, now: 4)
    precondition(value.isWaiting(now: 4) && value.speed(now: 4) == 0)
    value.record(received: 1000, expected: -1, now: 4.5)
    precondition(value.expected == 0 && value.fraction == nil && value.speed(now: 4.5) == 1000)
    value.record(received: -1, expected: -1, now: 5)
    precondition(value.received == 0 && value.speed(now: 5) == 0 && value.fraction == nil)
    value.record(received: 2000, expected: 1000, now: 6)
    precondition(value.fraction == 1 && value.speed(now: 6) == 2000)
    value.phase = .processing
    value.record(received: 999999, expected: 1, now: 7)
    precondition(value.received == 2000 && value.speed(now: 7) == 0 && !value.isWaiting(now: 10))
}

func replacementBeforeUICompletion() {
    var gate = LCDownloadCompletionGate()
    let oldID = gate.begin()
    // The old network delegate has already moved its file and queued success,
    // but its UI-actor completion has not run when another request starts.
    let queuedSuccess: Result<Void, Error> = .success(())
    let newID = gate.begin()
    let oldOutcome = gate.complete(id: oldID, result: queuedSuccess, cancelled: false)
    guard case .failure(let error) = oldOutcome, error is CancellationError else {
        preconditionFailure("A superseded success must not continue the old installer")
    }
    precondition(gate.activeID == newID, "An old completion must leave the replacement active")
    let latest = gate.complete(id: newID, result: .success(()), cancelled: false)
    guard case .success = latest else { preconditionFailure("The current request must finish normally") }
    precondition(gate.activeID == nil)
    let cancelledID = gate.begin()
    let lateCancel = gate.complete(id: cancelledID, result: .success(()), cancelled: true)
    guard case .failure(let error) = lateCancel, error is CancellationError else {
        preconditionFailure("Cancellation before UI delivery must override queued success")
    }
}

func operations(_ folder: URL) throws {
    let manager = FileManager.default
    let response = HTTPURLResponse(url: URL(string: "https://example.invalid/app.ipa")!, statusCode: 200,
                                   httpVersion: nil, headerFields: nil)!
    let oldEvents = Events()
    let oldFile = folder.appendingPathComponent("old-temporary.ipa")
    try Data("old download".utf8).write(to: oldFile)
    let oldDestination = folder.appendingPathComponent("old-destination.ipa")
    let old = LCDownloadOperation(id: UUID(), destination: oldDestination,
                                  progress: oldEvents.progress, completion: oldEvents.complete)
    old.cancel()
    old.cancel()
    old.receive(received: 100, expected: 100)
    old.acceptDownloadedFile(at: oldFile, response: response)
    expectFailure(oldEvents, cancelled: true)
    precondition(oldEvents.updateCount == 0 && old.snapshot() == nil)
    precondition(!manager.fileExists(atPath: oldDestination.path) && manager.fileExists(atPath: oldFile.path))

    let freshEvents = Events()
    let freshFile = folder.appendingPathComponent("current-temporary.ipa")
    let destination = folder.appendingPathComponent("current-destination.ipa")
    try Data("current download".utf8).write(to: freshFile)
    let current = LCDownloadOperation(id: UUID(), destination: destination,
                                      progress: freshEvents.progress, completion: freshEvents.complete)
    current.receive(received: 10, expected: -1)
    current.acceptDownloadedFile(at: freshFile, response: response)
    precondition(manager.fileExists(atPath: destination.path) && !manager.fileExists(atPath: freshFile.path),
                 "URLSession temporary file must be moved before its callback returns")
    precondition(try! Data(contentsOf: destination) == Data("current download".utf8))
    let session = URLSession(configuration: .ephemeral)
    let task = session.dataTask(with: response.url!)
    current.urlSession(session, task: task, didCompleteWithError: URLError(.cancelled))
    current.cancel()
    current.receive(received: 99999, expected: 1)
    session.invalidateAndCancel()
    precondition(freshEvents.count == 1 && freshEvents.updateCount == 2 && current.snapshot() == nil)
    guard case .success? = freshEvents.last else { preconditionFailure("Expected file handoff success") }
    old.acceptDownloadedFile(at: oldFile, response: response)
    precondition(try! Data(contentsOf: destination) == Data("current download".utf8))

    let badEvents = Events()
    let bad = LCDownloadOperation(id: UUID(), destination: destination,
                                  progress: badEvents.progress, completion: badEvents.complete)
    let rejected = HTTPURLResponse(url: response.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
    bad.acceptDownloadedFile(at: oldFile, response: rejected)
    expectFailure(badEvents)
    precondition(manager.fileExists(atPath: oldFile.path), "An HTTP error must not publish its response body")
    precondition(try! Data(contentsOf: destination) == Data("current download".utf8))

    let failedEvents = Events()
    let failed = LCDownloadOperation(id: UUID(), destination: destination,
                                     progress: failedEvents.progress, completion: failedEvents.complete)
    failed.acceptDownloadedFile(at: folder.appendingPathComponent("missing.ipa"), response: response)
    expectFailure(failedEvents)
    precondition(try! Data(contentsOf: destination) == Data("current download".utf8))
}

@main struct Main {
    static func main() throws {
        sampling()
        replacementBeforeUICompletion()
        try operations(URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
        print("Transfer sizes, speed/stall, cancellation, stale callbacks and synchronous file handoff passed.")
    }
}
'''


class DownloadTransferTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler is required")
    def test_known_unknown_stalled_and_cancelled_downloads(self):
        with tempfile.TemporaryDirectory(prefix="lc-download-tests-") as temporary:
            folder = Path(temporary)
            source, binary = folder / "Checks.swift", folder / "checks"
            source.write_text(PROGRAM, encoding="utf-8")
            subprocess.run(["swiftc", "-swift-version", "6", "-parse-as-library", str(TRANSFER), str(source),
                            "-o", str(binary)], check=True, timeout=90)
            subprocess.run([str(binary), str(folder)], check=True, timeout=20)

    @unittest.skipUnless(sys.platform == "darwin" and shutil.which("xcrun"), "iOS SDK is required")
    def test_real_alert_and_main_actor_state_object_typecheck(self):
        with tempfile.TemporaryDirectory(prefix="lc-download-ui-") as temporary:
            stub = Path(temporary) / "Preview.swift"
            stub.write_text('''import SwiftUI
extension String { var loc: String { self } }
struct DownloadParentPreview: View {
    @StateObject var helper = DownloadHelper()
    var body: some View { Color.clear.downloadAlert(helper: helper) }
}
''', encoding="utf-8")
            sdk = subprocess.check_output(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"], text=True).strip()
            arch = "arm64" if platform.machine() == "arm64" else "x86_64"
            subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-typecheck", "-sdk", sdk,
                            "-target", f"{arch}-apple-ios17.4-simulator", str(TRANSFER), str(VIEW), str(stub)],
                           check=True, timeout=120)


if __name__ == "__main__": unittest.main()
