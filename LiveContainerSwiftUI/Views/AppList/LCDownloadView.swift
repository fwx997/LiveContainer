//
//  LCDownloadView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2025/1/22.
//

import SwiftUI

@MainActor
public final class DownloadHelper : ObservableObject {
    @Published var downloadProgress : Float = 0.0
    @Published var downloadedSize : Int64 = 0
    @Published var totalSize : Int64 = 0
    @Published var isDownloading = false
    @Published var cancelled = false
    @Published private(set) var phase = LCDownloadTransfer.Phase.connecting
    @Published private(set) var bytesPerSecond: Int64 = 0
    @Published private(set) var isWaiting = false
    private var completionGate = LCDownloadCompletionGate()
    private var operation: LCDownloadOperation?
    private var statusTimer: Timer?
    
    func download(url: URL, to: URL) async throws {
        let id = completionGate.begin()
        operation?.cancel()
        statusTimer?.invalidate()
        cancelled = false
        apply(LCDownloadTransfer())
        isDownloading = true
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let operation = makeOperation(id: id, destination: to, continuation: continuation)
                self.operation = operation
                if Task.isCancelled { operation.cancel(); return }
                let configuration = URLSessionConfiguration.background(withIdentifier: "com.livecontainer.download.\(id.uuidString)")
                operation.start(url: url, configuration: configuration)
                startStatusTimer(id: id)
            }
        }, onCancel: { [weak self] in
            Task { @MainActor in self?.cancel(id: id) }
        })
        try Task.checkCancellation()
    }

    private func makeOperation(id: UUID, destination: URL,
                               continuation: CheckedContinuation<Void, Error>) -> LCDownloadOperation {
        LCDownloadOperation(id: id, destination: destination, progress: { [weak self] value in
            Task { @MainActor in self?.apply(value, for: id) }
        }, completion: { [weak self] result in
            Task { @MainActor in
                let outcome = self?.finish(id: id, result: result) ?? result
                continuation.resume(with: outcome)
            }
        })
    }

    private func startStatusTimer(id: UUID) {
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.operation?.id == id, let value = self.operation?.snapshot() else { return }
                self.apply(value)
            }
        }
        statusTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func apply(_ value: LCDownloadTransfer, for id: UUID) {
        guard completionGate.activeID == id else { return }
        apply(value)
    }

    private func apply(_ value: LCDownloadTransfer) {
        let now = ProcessInfo.processInfo.systemUptime
        downloadProgress = value.fraction ?? 0
        downloadedSize = value.received
        totalSize = value.expected
        phase = value.phase
        bytesPerSecond = value.speed(now: now)
        isWaiting = value.isWaiting(now: now)
    }

    private func finish(id: UUID, result: Result<Void, Error>) -> Result<Void, Error> {
        let wasActive = completionGate.activeID == id
        let outcome = completionGate.complete(id: id, result: result, cancelled: cancelled)
        guard wasActive else { return outcome }
        statusTimer?.invalidate()
        statusTimer = nil
        operation = nil
        isDownloading = false
        if case .failure(let error) = outcome { cancelled = error is CancellationError }
        return outcome
    }

    private func cancel(id: UUID) {
        guard completionGate.activeID == id else { return }
        cancel()
    }

    func cancel() {
        cancelled = true
        operation?.cancel()
    }

    deinit { statusTimer?.invalidate(); operation?.cancel() }
}

struct DownloadAlert : View {
    @StateObject var helper : DownloadHelper
    var body: some View {
        
        Color.black.opacity(0.2) // Semi-transparent grey background
            .edgesIgnoringSafeArea(.all) // Covers entire screen
        
        VStack {
            Text(statusTitle)
                .font(.headline)
                .padding(.top)
            
            Group {
                if helper.totalSize > 0 { ProgressView(value: helper.downloadProgress, total: 1) }
                else { ProgressView() }
            }
            .padding()
            
            VStack(spacing: 4) {
                Text(sizeText).font(.subheadline).monospacedDigit()
                Text(transferText).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.bottom)
            
            Button(action: cancelDownload) {
                Text("lc.common.cancel".loc)
                    .foregroundColor(.red)
                    .padding(.bottom)
            }
        }
        .frame(width: 300)
        .background(Color(UIColor.secondarySystemBackground))
        .cornerRadius(12)
        .shadow(radius: 10)
        .padding()
    }

    private var statusTitle: String {
        switch helper.phase {
        case .connecting: return "lc.download.connecting".loc
        case .downloading: return "lc.download.downloading".loc
        case .processing: return "lc.download.processing".loc
        }
    }

    private var sizeText: String {
        let total = helper.totalSize > 0 ? formatBytes(helper.totalSize) : "lc.download.unknownTotal".loc
        return "\(formatBytes(helper.downloadedSize)) / \(total)"
    }

    private var transferText: String {
        if helper.phase == .processing { return "lc.download.processing".loc }
        let speed = (helper.bytesPerSecond == 0 ? "0 B" : formatBytes(helper.bytesPerSecond)) + "/s"
        return helper.isWaiting ? "\("lc.download.waiting".loc) · \(speed)" : speed
    }
    
    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB] // Allow KB, MB, and GB
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
    
    func cancelDownload() {
        helper.cancel()
    }
}

public struct DownloadAlertModifier: ViewModifier {
    @ObservedObject var helper : DownloadHelper
    @State var show = false
    
    public func body(content: Content) -> some View {

        ZStack {
            content
            if show {
                DownloadAlert(helper: helper)
                
            }
            
        }
        .onChange(of: helper.isDownloading) { newVal in
            withAnimation(.easeInOut(duration: 0.1)) {
                show = newVal
            }
        }
        .onAppear { show = helper.isDownloading }
    }
}

extension View {
    public func downloadAlert(helper: DownloadHelper) -> some View {
        self.modifier(DownloadAlertModifier(helper: helper))
    }
}
