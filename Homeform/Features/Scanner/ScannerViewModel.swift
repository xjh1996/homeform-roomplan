import Combine
import Foundation
import RoomPlan

@MainActor
final class ScannerViewModel: NSObject, ObservableObject, RoomCaptureSessionDelegate {
    @Published var capturedRoom: CapturedRoom?
    @Published var isScanning = false
    @Published var isProcessing = false
    @Published var trackingMessage = "将 iPhone 对准房间并缓慢移动"
    @Published var errorMessage: String?
    @Published var capturedKeyframeCount = 0
    @Published var coverage = LiveCoverageSnapshot.empty

    let captureView = RoomCaptureView(frame: .zero)
    let keyframeCollector = KeyframeCollector()
    private let coverageTracker = ScanCoverageTracker()
    private let builder = RoomBuilder(options: [.beautifyObjects])
    private var isCancelled = false
    private var coverageTimer: Timer?

    override init() {
        super.init()
        captureView.captureSession.delegate = self
    }

    func start() {
        guard RoomCaptureSession.isSupported else {
            errorMessage = "此设备不支持 RoomPlan。请在支持 LiDAR 的 iPhone 或 iPad 上使用。"
            return
        }
        isCancelled = false
        errorMessage = nil
        capturedRoom = nil
        capturedKeyframeCount = 0
        coverageTracker.reset()
        coverage = .empty

        var configuration = RoomCaptureSession.Configuration()
        configuration.isCoachingEnabled = true
        captureView.captureSession.run(configuration: configuration)
        isScanning = true

        keyframeCollector.start(
            session: captureView.captureSession.arSession,
            onCountChange: { [weak self] count in
                self?.capturedKeyframeCount = count
            },
            onKeyframeCaptured: { [weak self] transform, intrinsics, size in
                self?.coverageTracker.recordKeyframe(transform: transform, intrinsics: intrinsics, imageSize: size)
            }
        )

        coverageTimer?.invalidate()
        coverageTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isScanning else { return }
                let frame = self.captureView.captureSession.arSession.currentFrame
                self.coverage = self.coverageTracker.snapshot(for: frame)
            }
        }
    }

    func stop() {
        guard isScanning else { return }
        isScanning = false
        isProcessing = true
        coverageTimer?.invalidate()
        coverageTimer = nil
        keyframeCollector.stop()
        captureView.captureSession.stop(pauseARSession: true)
    }

    func cancel() {
        isCancelled = true
        isScanning = false
        isProcessing = false
        coverageTimer?.invalidate()
        coverageTimer = nil
        keyframeCollector.stop()
        captureView.captureSession.stop(pauseARSession: true)
    }

    nonisolated func captureSession(_ session: RoomCaptureSession, didUpdate room: CapturedRoom) {
        Task { @MainActor in
            guard !self.isCancelled, self.isScanning else { return }
            self.coverageTracker.updateRoom(room)
        }
    }

    nonisolated func captureSession(_ session: RoomCaptureSession, didProvide instruction: RoomCaptureSession.Instruction) {
        let message: String
        switch instruction {
        case .moveCloseToWall: message = "靠近墙面，捕捉更多细节"
        case .moveAwayFromWall: message = "稍微后退，完整扫描墙面"
        case .slowDown: message = "请缓慢移动 iPhone"
        case .turnOnLight: message = "光线较暗，请打开灯光"
        case .normal: message = "空间捕捉良好，继续环绕扫描"
        @unknown default: message = "缓慢移动，完整环绕房间"
        }
        Task { @MainActor in
            self.trackingMessage = message
        }
    }

    nonisolated func captureSession(_ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: Error?) {
        Task { @MainActor in
            guard !self.isCancelled else { return }
            self.coverageTimer?.invalidate()
            self.coverageTimer = nil
            self.keyframeCollector.stop()
            self.isScanning = false
            if let error {
                self.isProcessing = false
                self.errorMessage = "扫描没有完成：\(error.localizedDescription)"
                return
            }
            self.isProcessing = true
            do {
                let room = try await self.builder.capturedRoom(from: data)
                guard !self.isCancelled else { return }
                self.capturedRoom = room
                self.isProcessing = false
            } catch {
                self.isProcessing = false
                self.errorMessage = "无法整理扫描结果：\(error.localizedDescription)"
            }
        }
    }
}
