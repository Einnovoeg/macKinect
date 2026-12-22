import SwiftUI
import CoreGraphics
import AppKit
import Combine

struct ContentView: View {
    @StateObject private var manager = KinectManager()
    @StateObject private var scanner = ScannerWorkspaceModel()

    @State private var rgbImage: CGImage?
    @State private var irImage: CGImage?
    @State private var depthImage: CGImage?
    @State private var section: AppSection

    private let frameTimer = Timer.publish(every: 0.033, on: .main, in: .common)
    @State private var frameTimerConnection: Cancellable?

    private enum AppSection: String, CaseIterable, Identifiable {
        case live
        case capture
        case scanner
        case tracking
        case device
        case system

        var id: String { rawValue }

        var title: String {
            switch self {
            case .live: return "Live"
            case .capture: return "Capture"
            case .scanner: return "3D Scanner"
            case .tracking: return "Tracking"
            case .device: return "Camera & Device"
            case .system: return "System"
            }
        }

        var icon: String {
            switch self {
            case .live: return "video"
            case .capture: return "camera"
            case .scanner: return "cube.transparent"
            case .tracking: return "figure.stand"
            case .device: return "web.camera"
            case .system: return "gearshape.2"
            }
        }
    }

    init() {
        let saved = UserDefaults.standard.string(forKey: AppPersistenceKeys.workspace)
            .flatMap { AppSection(rawValue: $0) } ?? .live
        _section = State(initialValue: saved)
    }

    var body: some View {
        NavigationView {
            sidebar
            detail
        }
        .navigationViewStyle(.columns)
        .tint(AppTheme.accent)
        .frame(minWidth: 1180, minHeight: 780)
        .onAppear {
            manager.performInitialLoadIfNeeded()
            updateFrameTimerConnection()
            scanner.restoreActiveSessionIfNeeded()
        }
        .onDisappear {
            frameTimerConnection?.cancel()
            frameTimerConnection = nil
        }
        .onChange(of: section) { newSection in
            UserDefaults.standard.set(newSection.rawValue, forKey: AppPersistenceKeys.workspace)
        }
        .onChange(of: manager.streaming) { streaming in
            updateFrameTimerConnection()
            if !streaming {
                rgbImage = nil
                irImage = nil
                depthImage = nil
            }
        }
        .onReceive(frameTimer) { _ in
            processFrame()
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("macKinect")
                            .font(.headline)
                            .foregroundStyle(AppTheme.text)
                            .lineLimit(1)
                        Text("Kinect toolkit")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    StatusItem(
                        symbol: manager.connected ? (manager.streaming ? "dot.radiowaves.left.and.right" : "checkmark.circle.fill") : "circle.dashed",
                        text: manager.connected ? (manager.streaming ? "Streaming" : "Connected") : "Not connected",
                        color: manager.connected ? (manager.streaming ? AppTheme.accent : .green) : .secondary
                    )
                    Spacer()
                    Text("v\(appVersion)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(AppTheme.secondaryText)
                }
            }
            .padding(14)

            List(selection: $section) {
                ForEach(AppSection.allCases) { item in
                    Label(item.title, systemImage: item.icon)
                        .tag(item)
                }
            }
            .listStyle(.sidebar)

            Divider()
            HStack(spacing: 8) {
                Image(systemName: scanner.isScanning ? "record.circle.fill" : (scanner.hasScan ? "cube.fill" : "cube.transparent"))
                    .foregroundStyle(scanner.isScanning ? AppTheme.capture : AppTheme.secondaryText)
                VStack(alignment: .leading, spacing: 1) {
                    Text(scanner.isScanning ? "Scanning" : (scanner.hasScan ? "Scan ready" : "Scanner ready"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.text)
                    Text(scanner.hasScan ? "\(scanner.pointCount.formatted()) points" : "No scan yet")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(AppTheme.secondaryText)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(AppTheme.surface)
        .frame(minWidth: 216, idealWidth: 228, maxWidth: 250)
    }

    // MARK: - Detail

    private var detail: some View {
        VStack(spacing: 0) {
            Group {
                switch section {
                case .live:
                    LiveWorkspaceView(
                        manager: manager,
                        rgbImage: rgbImage,
                        irImage: irImage,
                        depthImage: depthImage
                    )
                case .capture:
                    CaptureWorkspaceView(
                        manager: manager,
                        rgbImage: rgbImage,
                        irImage: irImage,
                        depthImage: depthImage
                    )
                case .scanner:
                    ScannerWorkspaceView(
                        manager: manager,
                        model: scanner,
                        liveRgb: rgbImage,
                        liveDepth: depthImage
                    )
                case .tracking:
                    TrackingWorkspaceView(manager: manager)
                case .device:
                    DeviceWorkspaceView(manager: manager)
                case .system:
                    SystemWorkspaceView(manager: manager)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            statusBar
        }
        .background(AppTheme.canvas)
        .navigationTitle(section.title)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Picker("Kinect device", selection: $manager.selectedDeviceID) {
                    if manager.devices.isEmpty {
                        Text("No Kinect found").tag("")
                    }
                    ForEach(manager.devices) { device in
                        Text(device.generationLabel).tag(device.id)
                    }
                }
                .labelsHidden()
                .frame(minWidth: 96, maxWidth: 120)
                .help("Choose the Kinect used by the live view and scanner.")

                if manager.connected && manager.selectedDeviceID == manager.connectedDeviceID {
                    Button("Disconnect") {
                        manager.disconnect()
                    }
                    .help("Close the Kinect session and release the device.")
                } else {
                    Button("Connect") {
                        manager.connectSelectedDevice()
                    }
                    .disabled(manager.selectedDeviceID.isEmpty)
                    .help("Open the selected Kinect and start streaming. This turns off system publish if it is on.")
                }
            }
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            if scanner.isScanning {
                Image(systemName: "record.circle.fill")
                    .foregroundStyle(AppTheme.capture)
            } else if manager.isRecordingVideo {
                Image(systemName: "record.circle.fill")
                    .foregroundStyle(.red)
            } else if scanner.operationBusy || scanner.isProcessingFrame || scanner.isLoadingSession {
                ProgressView().controlSize(.small)
            }
            Text(section == .scanner ? scanner.status : manager.status)
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            if manager.isRecordingVideo {
                Text(String(format: "REC %.1fs", manager.recordingVideoSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.red)
            }
            if section == .scanner, !scanner.sessionPath.isEmpty {
                Text((scanner.sessionPath as NSString).lastPathComponent)
                    .font(.caption2.monospaced())
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(AppTheme.surface)
    }

    // MARK: - Frame polling

    private func updateFrameTimerConnection() {
        if manager.streaming {
            if frameTimerConnection == nil {
                frameTimerConnection = frameTimer.connect()
            }
        } else {
            frameTimerConnection?.cancel()
            frameTimerConnection = nil
        }
    }

    private func processFrame() {
        guard let frame = manager.pollFrame() else { return }
        var txn = Transaction()
        txn.animation = nil
        txn.disablesAnimations = true
        withTransaction(txn) {
            let rgbWidth = Int(frame.rgbWidth)
            let rgbHeight = Int(frame.rgbHeight)
            let depthWidth = Int(frame.depthWidth)
            let depthHeight = Int(frame.depthHeight)
            let irWidth = Int(frame.irWidth)
            let irHeight = Int(frame.irHeight)

            if rgbWidth > 0, rgbHeight > 0, !frame.rgbData.isEmpty {
                rgbImage = frame.rgbData.rgbCGImage(width: rgbWidth, height: rgbHeight)
            } else {
                rgbImage = nil
            }
            if irWidth > 0, irHeight > 0, !frame.irData.isEmpty {
                irImage = frame.irData.grayCGImage(width: irWidth, height: irHeight)
            } else {
                irImage = nil
            }
            if depthWidth > 0, depthHeight > 0, !frame.depthData.isEmpty {
                depthImage = frame.depthData.depthCGImage(width: depthWidth, height: depthHeight)
            } else {
                depthImage = nil
            }

            if let newRgb = rgbImage {
                let alignedDepth: Data? = (depthWidth == rgbWidth && depthHeight == rgbHeight) ? frame.depthData : nil
                manager.processTrackingFrame(
                    newRgb,
                    depthData: alignedDepth,
                    width: rgbWidth,
                    height: rgbHeight
                )
            }

            if let image = selectedPreviewImage {
                manager.appendPreviewFrameForRecording(image, streamType: manager.streamType)
                manager.publishPreviewFrameToOBS(image)
            }
        }

        scanner.handleLiveFrame(frame, generation: manager.connectedDeviceGeneration)
    }

    private var selectedPreviewImage: CGImage? {
        manager.streamType.previewImage(rgb: rgbImage, ir: irImage, depth: depthImage)
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }
}
