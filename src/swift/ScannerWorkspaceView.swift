import SwiftUI
import AppKit

struct ScannerWorkspaceView: View {
    @ObservedObject var manager: KinectManager
    @ObservedObject var model: ScannerWorkspaceModel
    let liveRgb: CGImage?
    let liveDepth: CGImage?

    @State private var resetViewToken = 0
    @State private var showResetConfirmation = false
    @State private var liveSensorFeed: LiveSensorFeed = .color
    @State private var showLiveInset = true
    @State private var showViewfinderGuides = true
    @State private var pendingOpenSession: SavedScanSession?
    @State private var openPanelAfterConfirmation = false
    @State private var showOpenConfirmation = false

    /// Selects which live sensor stream fills the main viewfinder and the
    /// small picture-in-picture inset while a scan is being captured.
    private enum LiveSensorFeed: String, CaseIterable, Identifiable {
        case color = "Color"
        case depth = "Depth"

        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            HStack(spacing: 0) {
                viewportArea
                Divider()
                inspector
            }
        }
        .background(AppTheme.canvas)
        .onAppear {
            model.refreshSavedSessions()
            if model.step == .capture {
                syncStatusWithStreamState()
            }
        }
        .onDisappear {
            if model.isScanning {
                model.setScanning(false)
            }
        }
        .onChange(of: model.step) { newStep in
            // Leaving the Capture step must stop automatic frame capture so
            // cleanup and export never race with incoming sensor frames.
            if newStep != .capture, model.isScanning {
                model.setScanning(false)
            }
        }
        .confirmationDialog("Open a saved scan?", isPresented: $showOpenConfirmation) {
            Button("Open saved scan") {
                confirmOpenSavedScan()
            }
            Button("Cancel", role: .cancel) {
                pendingOpenSession = nil
                openPanelAfterConfirmation = false
            }
        } message: {
            Text("The current cloud and mesh will be replaced. The current session folder stays on disk.")
        }
        .onChange(of: manager.streaming) { streaming in
            // Keep the scanner status line honest when the user connects or
            // stops the stream from the shared toolbar instead of the scanner.
            if streaming {
                syncStatusWithStreamState()
            } else {
                if model.isScanning {
                    model.setScanning(false)
                }
                if !model.isLoadingSession {
                    syncStatusWithStreamState()
                }
            }
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 12) {
            Picker("Workflow step", selection: $model.step) {
                ForEach(ScannerStep.allCases) { step in
                    Text(step.title).tag(step)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 290)
            .help("Switch between Capture, Clean up and Export.")

            if model.isScanning {
                StatusItem(symbol: "record.circle.fill", text: "Capturing every \(intervalText)", color: AppTheme.capture)
            } else if model.isProcessingFrame {
                ProgressView().controlSize(.small)
                Text("Aligning frame")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            } else if model.isLoadingSession {
                ProgressView().controlSize(.small)
                Text("Opening saved scan")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            } else if model.operationBusy, !model.busyLabel.isEmpty {
                ProgressView().controlSize(.small)
                Text(model.busyLabel)
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }

            Spacer(minLength: 8)

            if model.hasScan {
                Button("New scan") {
                    showResetConfirmation = true
                }
                .buttonStyle(.bordered)
                .disabled(model.isLoadingSession || model.operationBusy || model.isProcessingFrame)
                .help("Clear the current cloud, mesh and cleanup history.")
            }

            if model.step == .capture {
                if !model.hasScan {
                    Button("Open scan…") {
                        requestOpenScanPanel()
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.isLoadingSession || model.operationBusy)
                    .help("Open a saved scan session to continue cleaning, meshing, or exporting.")
                }

                Button("Capture frame") {
                    captureFrame()
                }
                .buttonStyle(.bordered)
                .disabled(!canRequestFrame || !hasReadyStream || model.isProcessingFrame || model.operationBusy)
                .opacity((!canRequestFrame || !hasReadyStream || model.isProcessingFrame || model.operationBusy) ? 0.68 : 1)
                .help("Capture one depth and color frame and align it to the scan.")

                Button(model.isScanning ? "Pause scan" : "Start scan") {
                    toggleScan()
                }
                .buttonStyle(.borderedProminent)
                .tint(model.isScanning ? AppTheme.capture : AppTheme.accent)
                .disabled(!model.isScanning && (!hasReadyStream || !canRequestFrame || model.isProcessingFrame || model.operationBusy))
                .opacity(!model.isScanning && (!hasReadyStream || !canRequestFrame || model.isProcessingFrame || model.operationBusy) ? 0.68 : 1)
                .help("Capture frames continuously while you move slowly around the object.")

                if model.hasScan {
                    Button("Finish scan") {
                        model.finishScan()
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.isProcessingFrame)
                    .help("Stop capture and move to cleanup.")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(AppTheme.canvas)
        .confirmationDialog("Start a new scan?", isPresented: $showResetConfirmation) {
            Button("Discard current scan", role: .destructive) {
                model.resetScan()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The current cloud, mesh and cleanup history will be cleared.")
        }
    }

    // MARK: - Viewport

    private var viewportArea: some View {
        ZStack {
            AppTheme.viewport

            if isShowingLiveSensor {
                liveSensorStage
            } else {
                PointCloudMetalView(
                    cloud: model.cloud,
                    mesh: model.mesh,
                    content: model.displayContent,
                    colorStyle: model.colorStyle,
                    showGrid: model.showGrid,
                    cropBox: model.isCropEditing ? model.cropBox : nil,
                    dataRevision: model.cloudRevision,
                    meshRevision: model.meshRevision,
                    resetViewToken: resetViewToken
                )
                .help("Drag to orbit. Right-drag to pan. Scroll or pinch to zoom. Press F to fit.")

                if !model.hasScan {
                    viewportEmptyState
                }
            }

            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 8) {
                    viewportStatusOverlay
                    Spacer(minLength: 8)
                    viewportTools
                }
                .padding(12)

                Spacer(minLength: 0)

                HStack(alignment: .bottom, spacing: 8) {
                    if model.step == .capture, model.hasScan, showLiveInset, liveSensorImage != nil {
                        liveSensorInset
                    } else if model.isCropEditing {
                        cropOverlay
                    }
                    Spacer(minLength: 8)
                    measurementStrip
                }
                .padding(12)
            }
            .allowsHitTesting(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// True while the Capture step has no scan points yet and the stream is
    /// running. The main viewport shows the selected sensor feed, including a
    /// waiting state when that feed has not delivered a usable frame yet.
    private var isShowingLiveSensor: Bool {
        !model.hasScan && model.step == .capture && manager.streaming
    }

    private var liveSensorImage: CGImage? {
        switch liveSensorFeed {
        case .color: return liveRgb
        case .depth: return liveDepth
        }
    }

    private var liveSensorStage: some View {
        ZStack {
            AppTheme.viewport
            if let image = liveSensorImage {
                FittedSensorImage(image: image, showsGuides: showViewfinderGuides)
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Waiting for a \(liveSensorFeed.rawValue) frame")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(AppTheme.viewportText)
                    Text("The stream is running. Choose the other sensor feed if it has frames.")
                        .font(.callout)
                        .foregroundStyle(AppTheme.viewportMuted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                }
                .padding(24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Live sensor viewfinder")
    }

    /// Picture-in-picture live feed shown beside the 3D point cloud while a
    /// scan is in progress. Ignores hit testing so the viewport still orbits.
    private var liveSensorInset: some View {
        ZStack(alignment: .topLeading) {
            if let image = liveSensorImage {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 168, height: 126)
                    .clipped()
            }
            HStack(spacing: 4) {
                Image(systemName: "video.fill")
                    .foregroundStyle(AppTheme.accent)
                Text("Live \(liveSensorFeed.rawValue)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AppTheme.viewportText)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 4))
            .padding(6)
        }
        .frame(width: 168, height: 126)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.white.opacity(0.22), lineWidth: 1)
        )
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Live \(liveSensorFeed.rawValue) sensor inset")
    }

    private var viewportEmptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "cube.transparent")
                .font(.largeTitle.weight(.light))
                .foregroundStyle(AppTheme.viewportMuted)
            Text(emptyStateTitle)
                .font(.title3.weight(.semibold))
                .foregroundStyle(AppTheme.viewportText)
            Text(emptyStateMessage)
                .font(.callout)
                .foregroundStyle(AppTheme.viewportMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)

            if !manager.connected {
                Button("Connect Kinect") {
                    connectForScanning()
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.accent)
                .disabled(manager.selectedDeviceID.isEmpty)
            } else if !manager.streaming {
                Button("Start stream") {
                    manager.startStreaming()
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.accent)
            } else if !model.isScanning && canRequestFrame {
                Button("Capture first frame") {
                    captureFrame()
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.accent)
                .disabled(model.isProcessingFrame || model.operationBusy)
            }

            Button("Open saved scan…") {
                requestOpenScanPanel()
            }
            .buttonStyle(.bordered)
            .disabled(model.isLoadingSession || model.operationBusy || model.isScanning)
            .help("Open a saved scan session to continue cleaning, meshing, or exporting.")
        }
        .padding(24)
    }

    private var emptyStateTitle: String {
        if !manager.connected { return "No scan yet" }
        if !manager.streaming { return "Stream is stopped" }
        if model.isScanning { return "Waiting for the first frame" }
        return "Ready to scan"
    }

    private var emptyStateMessage: String {
        if !manager.connected {
            return "Connect a Kinect and start scanning, or open a saved scan to continue where you stopped."
        }
        if !manager.streaming {
            return "Start the live stream, then capture overlapping views as you move around the object."
        }
        if model.isScanning && model.rejectedFrameCount > 0 {
            let near = Double(model.minimumDepthMM) / 1000.0
            let far = Double(model.maximumDepthMM) / 1000.0
            return String(format: "Recent frames had too few depth points. Check that the object is between %.2f and %.2f m from the sensor.", near, far)
        }
        if model.isScanning {
            return "Hold the Kinect at the object and move slowly so each view overlaps the last."
        }
        return "Point the Kinect at the object, then start a scan or capture one frame."
    }

    @ViewBuilder
    private var viewportStatusOverlay: some View {
        if model.isScanning {
            ViewportStatusPill(
                symbol: "record.circle.fill",
                text: scanningStatusText,
                color: AppTheme.capture
            )
        } else if isShowingLiveSensor {
            ViewportStatusPill(
                symbol: "video.fill",
                text: liveSensorStatusText,
                color: AppTheme.accent
            )
        } else if model.hasScan {
            ViewportStatusPill(
                symbol: model.displayContent == .mesh ? "cube.fill" : "cube.transparent",
                text: model.displayContent == .mesh ? "Mesh view" : "Point cloud view",
                color: AppTheme.accent
            )
        }
    }

    private var scanningStatusText: String {
        var text = "Capturing live"
        if let bounds = model.bounds {
            text += " · \(formatMM(bounds.dimensionsMillimeters.x)) × \(formatMM(bounds.dimensionsMillimeters.y)) × \(formatMM(bounds.dimensionsMillimeters.z)) mm"
        }
        return text
    }

    private var liveSensorStatusText: String {
        if let image = liveSensorImage {
            return "Live sensor · \(liveSensorFeed.rawValue) · \(image.width) × \(image.height)"
        }
        return "Live sensor · \(liveSensorFeed.rawValue) · waiting for frame"
    }

    private var viewportTools: some View {
        HStack(spacing: 8) {
            if isShowingLiveSensor {
                Picker("Sensor feed", selection: $liveSensorFeed) {
                    ForEach(LiveSensorFeed.allCases) { feed in
                        Text(feed.rawValue).tag(feed)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 132)
                .help("Choose the Color or Depth feed in the live viewfinder.")

                Button {
                    showViewfinderGuides.toggle()
                } label: {
                    Image(systemName: "grid")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(showViewfinderGuides ? "Hide composition guides." : "Show composition guides.")
                .accessibilityLabel(showViewfinderGuides ? "Hide composition guides" : "Show composition guides")
            } else {
                if model.hasMesh {
                    Picker("Display", selection: $model.displayContent) {
                        ForEach(ScanRenderContent.allCases) { content in
                            Text(content.title).tag(content)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 126)
                    .help("Show the point cloud or the generated surface mesh.")
                }

                Picker("Color", selection: $model.colorStyle) {
                    ForEach(ScanColorStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 84)
                .help("Choose how the viewport colors the scan.")

                Button {
                    model.showGrid.toggle()
                } label: {
                    Image(systemName: "grid")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(model.showGrid ? "Hide the floor grid." : "Show the floor grid.")
                .accessibilityLabel(model.showGrid ? "Hide floor grid" : "Show floor grid")

                if model.step == .capture, model.hasScan, liveSensorImage != nil {
                    Button {
                        showLiveInset.toggle()
                    } label: {
                        Image(systemName: showLiveInset ? "pip.fill" : "pip")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(showLiveInset ? "Hide the live sensor inset." : "Show the live sensor inset.")
                    .accessibilityLabel(showLiveInset ? "Hide live sensor inset" : "Show live sensor inset")
                }

                Button {
                    resetViewToken += 1
                } label: {
                    Image(systemName: "viewfinder")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Fit the scan in the viewport.")
                .accessibilityLabel("Fit scan in viewport")
            }
        }
        .padding(6)
        .background(Color.black.opacity(0.54), in: RoundedRectangle(cornerRadius: 8))
        .colorScheme(.dark)
    }

    private var cropOverlay: some View {
        HStack(spacing: 6) {
            Image(systemName: "crop")
                .foregroundStyle(AppTheme.capture)
            Text("Crop box active")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.viewportText)
            Text("· adjust the box, then apply")
                .font(.caption)
                .foregroundStyle(AppTheme.viewportMuted)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 7))
    }

    private var measurementStrip: some View {
        HStack(spacing: 14) {
            metric(title: "Frames", value: "\(model.frameCount)")
            if model.rejectedFrameCount > 0 {
                metric(title: "Skipped", value: "\(model.rejectedFrameCount)")
            }
            metric(title: "Points", value: model.pointCount.formatted())
            if model.hasMesh {
                metric(title: "Triangles", value: model.triangleCount.formatted())
            }
            if let bounds = model.bounds {
                metric(
                    title: "Size",
                    value: "\(formatMM(bounds.dimensionsMillimeters.x)) × \(formatMM(bounds.dimensionsMillimeters.y)) × \(formatMM(bounds.dimensionsMillimeters.z)) mm"
                )
            }
            if model.lastAlignmentError > 0 {
                metric(title: "Align error", value: String(format: "%.1f mm", model.lastAlignmentError * 1000))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 8))
    }

    private func metric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.caption)
                .foregroundStyle(AppTheme.viewportMuted)
            Text(value)
                .font(.callout.monospacedDigit().weight(.semibold))
                .foregroundStyle(AppTheme.viewportText)
                .lineLimit(1)
        }
    }

    // MARK: - Inspector

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                inspectorHeader
                switch model.step {
                case .capture:
                    captureInspector
                case .cleanup:
                    if model.hasScan {
                        cleanupInspector
                    } else {
                        EmptyStatePanel(
                            symbol: "wand.and.rays",
                            title: "Nothing to clean up",
                            message: "Capture a scan first. Cleanup tools work on the merged point cloud."
                        )
                        .frame(minHeight: 300)
                    }
                case .export:
                    if model.hasScan {
                        exportInspector
                    } else {
                        EmptyStatePanel(
                            symbol: "square.and.arrow.up",
                            title: "Nothing to export",
                            message: "Capture and clean a scan, then build a mesh or export the point cloud."
                        )
                        .frame(minHeight: 300)
                    }
                }
            }
            .padding(16)
        }
        .background(AppTheme.surface)
        .frame(width: 336)
    }

    private var inspectorHeader: some View {
        HStack(spacing: 8) {
            StatusItem(
                symbol: manager.connected ? "checkmark.circle.fill" : "circle.dashed",
                text: manager.connected ? (manager.streaming ? "Streaming" : "Connected") : "Not connected",
                color: manager.connected ? (manager.streaming ? .green : .orange) : .secondary
            )
            if manager.connected, !manager.supportsDepth {
                StatusItem(symbol: "exclamationmark.triangle.fill", text: "No depth", color: .orange)
            }
            Spacer()
            Text(selectedDeviceLabel)
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryText)
                .lineLimit(1)
        }
    }

    private var captureInspector: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !model.hasScan {
                InspectorSection(title: "Quick start") {
                    VStack(alignment: .leading, spacing: 10) {
                        quickStartRow(
                            number: 1,
                            title: "Connect the Kinect",
                            detail: manager.connected ? "Sensor is connected and ready." : "Use Connect in the toolbar or the viewfinder.",
                            done: manager.connected
                        )
                        quickStartRow(
                            number: 2,
                            title: "Start the live stream",
                            detail: manager.streaming ? "Live sensor view is ready." : "Start streaming to see what the Kinect sees.",
                            done: manager.streaming
                        )
                        quickStartRow(
                            number: 3,
                            title: "Frame the object and capture",
                            detail: model.frameCount > 0 ? "\(model.frameCount) frame\(model.frameCount == 1 ? "" : "s") captured." : "Keep the object inside the guides, then start a scan.",
                            done: model.frameCount > 0
                        )
                        quickStartRow(
                            number: 4,
                            title: "Move slowly around the object",
                            detail: "Overlap each view so the next frame can align with the last.",
                            done: model.frameCount >= 3
                        )
                    }
                }
                InspectorDivider()
            } else {
                InspectorSection(title: "Scan progress") {
                    VStack(alignment: .leading, spacing: 10) {
                        StatusGrid {
                            StatusItem(
                                symbol: "checkmark.circle.fill",
                                text: "\(model.frameCount) frame\(model.frameCount == 1 ? "" : "s")",
                                color: model.frameCount > 0 ? .green : .secondary
                            )
                            if model.rejectedFrameCount > 0 {
                                StatusItem(
                                    symbol: "exclamationmark.triangle.fill",
                                    text: "\(model.rejectedFrameCount) skipped",
                                    color: .orange
                                )
                            }
                            StatusItem(
                                symbol: model.autoAlign ? "checkmark.circle.fill" : "minus.circle",
                                text: model.autoAlign ? "Auto align on" : "Auto align off",
                                color: model.autoAlign ? .green : .secondary
                            )
                        }
                        Text("Keep moving around the object. Capture the top, sides and back, then choose Clean up.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !model.viewThumbnails.isEmpty {
                    InspectorDivider()
                    InspectorSection(title: "Captured views") {
                        capturedViewsGrid
                    }
                }
                InspectorDivider()
            }

            if model.hasScan && (!manager.connected || !manager.streaming) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(manager.connected ? "Start the live stream to scan." : "Connect a Kinect to scan an object.")
                        .font(.callout)
                        .foregroundStyle(AppTheme.secondaryText)
                    if manager.connected {
                        Button("Start stream") { manager.startStreaming() }
                            .buttonStyle(.borderedProminent)
                            .tint(AppTheme.accent)
                    } else {
                        Button("Connect Kinect") { connectForScanning() }
                            .buttonStyle(.borderedProminent)
                            .tint(AppTheme.accent)
                            .disabled(manager.selectedDeviceID.isEmpty)
                    }
                }
                InspectorDivider()
            }

            InspectorSection(title: "Saved scans") {
                VStack(alignment: .leading, spacing: 8) {
                    if model.savedSessions.isEmpty {
                        Text("Finished scans are saved automatically. Press Finish scan to keep one for later.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ForEach(model.savedSessions.prefix(6)) { session in
                            savedSessionRow(session)
                        }
                        if model.savedSessions.count > 6 {
                            Text("+\(model.savedSessions.count - 6) more in the sessions folder.")
                                .font(.caption2)
                                .foregroundStyle(AppTheme.secondaryText)
                        }
                    }
                    Button(model.hasScan ? "Open another scan…" : "Open scan folder…") {
                        requestOpenScanPanel()
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.isScanning || model.isLoadingSession || model.operationBusy || model.isProcessingFrame)
                    .help("Browse for a saved scan session folder to reopen it.")
                }
            }

            InspectorDivider()

            InspectorSection(title: "Sensor view") {
                HStack(spacing: 8) {
                    scannerThumbnail(title: "Color", image: liveRgb, feed: .color)
                    scannerThumbnail(title: "Depth", image: liveDepth, feed: .depth)
                }
                Text("Select Color or Depth to change the live viewfinder. The scanner uses depth for geometry and color for point colors.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            InspectorDivider()

            InspectorSection(title: "Scan range") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Near")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Text(String(format: "%.2f m", Double(model.minimumDepthMM) / 1000))
                            .font(.callout.monospacedDigit())
                    }
                    Slider(value: Binding(
                        get: { Double(model.minimumDepthMM) },
                        set: { model.minimumDepthMM = Int($0.rounded()) }
                    ), in: 250...2000, step: 25)
                    HStack {
                        Text("Far")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Text(String(format: "%.2f m", Double(model.maximumDepthMM) / 1000))
                            .font(.callout.monospacedDigit())
                    }
                    Slider(value: Binding(
                        get: { Double(model.maximumDepthMM) },
                        set: { model.maximumDepthMM = Int($0.rounded()) }
                    ), in: 500...5000, step: 50)
                    Text("Points outside this distance are ignored. Keep the object inside the range and the background outside it.")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            InspectorDivider()

            InspectorSection(title: "Capture") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Auto capture")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Picker("Auto capture interval", selection: $model.autoCaptureInterval) {
                            Text("0.5 s").tag(0.5)
                            Text("1.0 s").tag(1.0)
                            Text("1.5 s").tag(1.5)
                            Text("2.0 s").tag(2.0)
                        }
                        .labelsHidden()
                        .frame(width: 96)
                    }
                    HStack {
                        Text("Cloud detail")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Picker("Point detail", selection: Binding(
                            get: { model.targetVoxelMM },
                            set: { value in
                                model.targetVoxelMM = value
                                model.frameVoxelMM = max(4.0, value * 1.5)
                            }
                        )) {
                            Text("Fine · 2 mm").tag(2.0)
                            Text("High · 3 mm").tag(3.0)
                            Text("Standard · 4 mm").tag(4.0)
                            Text("Light · 6 mm").tag(6.0)
                            Text("Draft · 8 mm").tag(8.0)
                        }
                        .labelsHidden()
                        .frame(width: 140)
                    }
                    Toggle("Align frames automatically", isOn: $model.autoAlign)
                        .help("Register each new frame to the existing cloud with ICP. Turn off only for a fixed sensor and a single view.")
                    Text("Move slowly around the object. Keep at least half of it in view between frames so the next frame can align.")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !model.sessionPath.isEmpty {
                InspectorDivider()
                InspectorSection(title: "Session") {
                    HStack(spacing: 8) {
                        Image(systemName: "folder")
                            .foregroundStyle(AppTheme.secondaryText)
                        Text((model.sessionPath as NSString).lastPathComponent)
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Reveal") {
                            revealPath(model.sessionPath)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

        }
    }

    /// Grid of captured view thumbnails shown while scanning and after a
    /// saved session is reopened, with each view's accepted ordinal visible.
    private var capturedViewsGrid: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 86), spacing: 8, alignment: .leading)],
            alignment: .leading,
            spacing: 10
        ) {
            ForEach(model.viewThumbnails) { view in
                ScanViewThumbnailTile(thumbnail: view, height: 62)
            }
        }
    }

    /// One saved-session row with its folder name, capture summary and an Open
    /// button. Accepted view thumbnails sit below the row so the Saved scans
    /// list shows what each session contains before it is opened.
    private func savedSessionRow(_ session: SavedScanSession) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: session.viewThumbnails.isEmpty ? "folder" : "photo.on.rectangle")
                    .foregroundStyle(AppTheme.secondaryText)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.name)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(AppTheme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(savedSessionDetail(session))
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .help("Saved \(session.modified.formatted(date: .abbreviated, time: .shortened)) · \(session.pointCount.formatted()) points")
                Spacer(minLength: 4)
                Button("Open") {
                    requestOpenSavedSession(session)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.isScanning || model.isLoadingSession || model.operationBusy || model.isProcessingFrame)
                .help("Open \(session.name) in the 3D Scanner to continue cleaning, meshing, or exporting.")
            }
            if !session.viewThumbnails.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(session.viewThumbnails) { view in
                            ScanViewThumbnailTile(
                                thumbnail: view,
                                width: 54,
                                height: 40,
                                showsCaption: false
                            )
                        }
                    }
                    .padding(.horizontal, 1)
                }
                .frame(height: 42)
            }
        }
    }

    private func savedSessionDetail(_ session: SavedScanSession) -> String {
        var detail = "\(session.acceptedFrames) frame\(session.acceptedFrames == 1 ? "" : "s") · \(session.pointCount.formatted()) points"
        if session.rejectedFrames > 0 {
            detail += " · \(session.rejectedFrames) skipped"
        }
        return detail
    }

    private var cleanupInspector: some View {
        VStack(alignment: .leading, spacing: 16) {
            InspectorSection(title: "Cloud") {
                VStack(alignment: .leading, spacing: 6) {
                    FieldLabel(title: "Points", value: model.pointCount.formatted())
                    if let bounds = model.bounds {
                        FieldLabel(
                            title: "Bounds",
                            value: "\(formatMM(bounds.dimensionsMillimeters.x)) × \(formatMM(bounds.dimensionsMillimeters.y)) × \(formatMM(bounds.dimensionsMillimeters.z)) mm"
                        )
                    }
                    HStack(spacing: 8) {
                        Button("Undo") { model.undo() }
                            .buttonStyle(.bordered)
                            .disabled(!model.canUndo || model.operationBusy || model.isProcessingFrame)
                        Button("Redo") { model.redo() }
                            .buttonStyle(.bordered)
                            .disabled(!model.canRedo || model.operationBusy || model.isProcessingFrame)
                    }
                }
            }

            InspectorDivider()

            if !model.viewThumbnails.isEmpty {
                InspectorSection(title: "Views") {
                    capturedViewsGrid
                }
                InspectorDivider()
            }

            InspectorSection(title: "Remove noise") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Isolated points are small floating fragments around the object.")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Text("Neighbor radius")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Text(String(format: "%.0f mm", model.outlierRadiusMM))
                            .font(.callout.monospacedDigit())
                    }
                    Slider(value: $model.outlierRadiusMM, in: 5...60, step: 1)
                    Stepper("Minimum neighbors: \(model.minNeighbors)", value: $model.minNeighbors, in: 3...16)
                        .font(.callout)
                    Button("Remove isolated points") { model.removeOutliers() }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .disabled(model.operationBusy || model.isProcessingFrame)
                }
            }

            InspectorDivider()

            InspectorSection(title: "Isolate the object") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Remove the surface under the object and keep its main connected part.")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Text("Floor thickness")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Text(String(format: "%.0f mm", model.planeThresholdMM))
                            .font(.callout.monospacedDigit())
                    }
                    Slider(value: $model.planeThresholdMM, in: 3...40, step: 1)
                    Button("Remove floor") { model.removeFloor() }
                        .buttonStyle(.bordered)
                        .disabled(model.operationBusy || model.isProcessingFrame)

                    HStack {
                        Text("Part gap")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Text(String(format: "%.0f mm", model.clusterVoxelMM))
                            .font(.callout.monospacedDigit())
                    }
                    Slider(value: $model.clusterVoxelMM, in: 4...40, step: 1)
                    Button("Keep largest part") { model.keepLargestPart() }
                        .buttonStyle(.bordered)
                        .disabled(model.operationBusy || model.isProcessingFrame)
                }
            }

            InspectorDivider()

            InspectorSection(title: "Crop box") {
                VStack(alignment: .leading, spacing: 10) {
                    if model.isCropEditing, let box = model.cropBox, let bounds = model.bounds {
                        let lowerBound = bounds.min
                        let upperBound = bounds.max
                        cropAxisRow(
                            label: "X",
                            minValue: box.minX,
                            maxValue: box.maxX,
                            rangeMin: Double(lowerBound.x),
                            rangeMax: Double(upperBound.x),
                            setMin: { value in
                                var next = box; next.minX = value; model.cropBox = next
                            },
                            setMax: { value in
                                var next = box; next.maxX = value; model.cropBox = next
                            }
                        )
                        cropAxisRow(
                            label: "Y",
                            minValue: box.minY,
                            maxValue: box.maxY,
                            rangeMin: Double(lowerBound.y),
                            rangeMax: Double(upperBound.y),
                            setMin: { value in
                                var next = box; next.minY = value; model.cropBox = next
                            },
                            setMax: { value in
                                var next = box; next.maxY = value; model.cropBox = next
                            }
                        )
                        cropAxisRow(
                            label: "Z",
                            minValue: box.minZ,
                            maxValue: box.maxZ,
                            rangeMin: Double(lowerBound.z),
                            rangeMax: Double(upperBound.z),
                            setMin: { value in
                                var next = box; next.minZ = value; model.cropBox = next
                            },
                            setMax: { value in
                                var next = box; next.maxZ = value; model.cropBox = next
                            }
                        )
                        HStack(spacing: 8) {
                            Button("Apply crop") { model.applyCrop() }
                                .buttonStyle(.borderedProminent)
                                .tint(AppTheme.accent)
                                .disabled(model.operationBusy || model.isProcessingFrame)
                            Button("Cancel") { model.cancelCropEditing() }
                                .buttonStyle(.bordered)
                        }
                    } else {
                        Text("Trim away stray points with an axis-aligned box. The box is drawn in the viewport.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Edit crop box") { model.beginCropEditing() }
                            .buttonStyle(.bordered)
                            .disabled(model.operationBusy || model.isProcessingFrame || model.bounds == nil)
                    }
                }
            }

            InspectorDivider()

            InspectorSection(title: "Density") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Voxel size")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Text(String(format: "%.1f mm", model.targetVoxelMM))
                            .font(.callout.monospacedDigit())
                    }
                    Slider(value: $model.targetVoxelMM, in: 1.5...12, step: 0.5)
                    Button("Downsample cloud") { model.downsample() }
                        .buttonStyle(.bordered)
                        .disabled(model.operationBusy || model.isProcessingFrame)
                    Text("Larger voxels reduce point count and make alignment and export faster.")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            InspectorDivider()

            Button {
                model.step = .export
            } label: {
                Label("Continue to mesh and export", systemImage: "arrow.right")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(AppTheme.accent)
            .disabled(model.operationBusy || model.isProcessingFrame)
        }
    }

    private func cropAxisRow(
        label: String,
        minValue: Double,
        maxValue: Double,
        rangeMin: Double,
        rangeMax: Double,
        setMin: @escaping (Double) -> Void,
        setMax: @escaping (Double) -> Void
    ) -> some View {
        let safeRangeMax = Swift.max(rangeMax, rangeMin + 0.0001)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.callout.weight(.semibold))
                    .frame(width: 16, alignment: .leading)
                Text("min \(formatMM(Float(minValue) * 1000)) mm")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(AppTheme.secondaryText)
                Spacer()
                Text("max \(formatMM(Float(maxValue) * 1000)) mm")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(AppTheme.secondaryText)
            }
            HStack(spacing: 8) {
                Slider(value: Binding(get: { minValue }, set: { setMin(Swift.min($0, maxValue)) }), in: rangeMin...safeRangeMax)
                    .help("Minimum \(label) bound")
                Slider(value: Binding(get: { maxValue }, set: { setMax(Swift.max($0, minValue)) }), in: rangeMin...safeRangeMax)
                    .help("Maximum \(label) bound")
            }
        }
    }

    private var exportInspector: some View {
        VStack(alignment: .leading, spacing: 16) {
            InspectorSection(title: "Surface mesh") {
                VStack(alignment: .leading, spacing: 10) {
                    if let mesh = model.mesh, !mesh.isEmpty {
                        FieldLabel(title: "Vertices", value: mesh.vertices.count.formatted())
                        FieldLabel(title: "Triangles", value: mesh.triangleCount.formatted())
                    } else {
                        Text("The point cloud is ready to export. Build a mesh for OBJ, PLY face and STL output.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Text("Mesh detail")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Text(String(format: "%.1f mm", model.meshResolutionMM))
                            .font(.callout.monospacedDigit())
                    }
                    Slider(value: $model.meshResolutionMM, in: 2...15, step: 0.5)
                    Button(model.hasMesh ? "Rebuild mesh" : "Build mesh") {
                        model.buildMesh()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.accent)
                    .disabled(!model.hasScan || model.operationBusy || model.isProcessingFrame)

                    if model.hasMesh {
                        Stepper("Smooth passes: \(model.meshSmoothIterations)", value: $model.meshSmoothIterations, in: 1...5)
                            .font(.callout)
                        HStack(spacing: 8) {
                            Button("Smooth mesh") { model.smoothMesh() }
                                .buttonStyle(.bordered)
                                .disabled(model.operationBusy || model.isProcessingFrame)
                            Button("Clear mesh") { model.clearMesh() }
                                .buttonStyle(.bordered)
                                .disabled(model.operationBusy || model.isProcessingFrame)
                        }
                        Text("Smoothing softens depth noise. Use one or two passes to keep the object shape.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            InspectorDivider()

            InspectorSection(title: "Export file") {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Content", selection: $model.exportContent) {
                        ForEach(ScanExportContent.allCases) { content in
                            Text(content.title).tag(content)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: model.exportContent) { _ in
                        model.resetExportFormatForContent()
                    }

                    HStack {
                        Text("Format")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Picker("Export format", selection: $model.exportFormat) {
                            ForEach(ScanExportFormat.formats(for: model.exportContent)) { format in
                                Text(format.title).tag(format)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 158)
                    }

                    HStack {
                        Text("Units")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Picker("Export units", selection: $model.exportUnit) {
                            ForEach(ScanExportUnit.allCases) { unit in
                                Text(unit.title).tag(unit)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 130)
                    }

                    Toggle("Include vertex color", isOn: $model.includeColor)
                        .disabled(model.exportFormat == .stl)
                        .help("STL files do not store color. Use PLY or OBJ to keep color.")

                    Text(exportNote)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    Button("Export…") {
                        presentExportPanel()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.accent)
                    .disabled(!canExport || model.operationBusy || model.isProcessingFrame)
                }
            }

            if !model.exportedFiles.isEmpty {
                InspectorDivider()
                InspectorSection(title: "Exported files") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.exportedFiles, id: \.self) { url in
                            HStack(spacing: 8) {
                                Image(systemName: "doc")
                                    .foregroundStyle(AppTheme.secondaryText)
                                Text(url.lastPathComponent)
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.text)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button("Reveal") {
                                    NSWorkspace.shared.activateFileViewerSelecting([url])
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }

            if !model.sessionPath.isEmpty {
                InspectorDivider()
                InspectorSection(title: "Session folder") {
                    HStack(spacing: 8) {
                        Image(systemName: "folder")
                            .foregroundStyle(AppTheme.secondaryText)
                        Text((model.sessionPath as NSString).lastPathComponent)
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Reveal") { revealPath(model.sessionPath) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }
        }
    }

    private var exportNote: String {
        if model.exportContent == .mesh && !model.hasMesh {
            return "Build a mesh first. Mesh export includes surface faces."
        }
        if model.exportFormat == .stl {
            return "STL stores triangles only. Set Units to Millimeters for 3D printing."
        }
        if model.exportFormat == .obj {
            return "OBJ keeps vertices and optional vertex color. Use PLY for the widest colored point-cloud support."
        }
        return "Coordinates use the selected units. The original scan stays unchanged."
    }

    private var canExport: Bool {
        model.exportContent == .pointCloud ? model.hasScan : model.hasMesh
    }

    private var canRequestFrame: Bool {
        manager.connected && manager.streaming && manager.supportsDepth
    }

    private var hasReadyStream: Bool {
        manager.connected && manager.streaming
    }

    private var selectedDeviceLabel: String {
        guard let device = manager.devices.first(where: { $0.id == manager.selectedDeviceID }) else {
            return manager.connected ? "Connected" : "No device"
        }
        return device.generationLabel
    }

    private var intervalText: String {
        String(format: "%.1f s", model.autoCaptureInterval)
    }

    /// Update the scanner status line when the user arrives with an active
    /// stream or connects from the shared toolbar. Never overwrite an active
    /// scan, session load, or long-running cleanup operation.
    private func syncStatusWithStreamState() {
        guard !model.isScanning, !model.isLoadingSession, !model.operationBusy, !model.isProcessingFrame else { return }
        if manager.streaming {
            model.status = model.hasScan
                ? "Connected and streaming. Keep moving slowly and capture overlapping views."
                : "Ready to scan. Point the Kinect at the object and start a scan."
        } else if manager.connected {
            model.status = model.hasScan
                ? "Live stream stopped. Start streaming to add more scan frames."
                : "Connected. Start the live stream to scan an object."
        } else {
            model.status = model.hasScan
                ? "Live stream stopped. Start streaming to add more scan frames."
                : "Connect a Kinect and start streaming to scan an object."
        }
    }

    // MARK: - Actions

    private func toggleScan() {
        if model.isScanning {
            model.setScanning(false)
            return
        }
        guard connectForScanning() else { return }
        model.setScanning(true)
    }

    private func captureFrame() {
        guard connectForScanning() else { return }
        model.requestManualCapture()
    }

    @discardableResult
    private func connectForScanning() -> Bool {
        if !manager.connected {
            guard !manager.selectedDeviceID.isEmpty else {
                model.status = "No Kinect is selected. Refresh devices, then connect a Kinect."
                return false
            }
            manager.connectSelectedDevice()
            if !manager.connected {
                model.status = manager.status
                return false
            }
        }
        if !manager.streaming {
            manager.startStreaming()
        }
        guard manager.connected, manager.streaming else {
            model.status = manager.status
            return false
        }
        guard manager.supportsDepth else {
            model.status = "This device did not report depth support, so it cannot scan."
            return false
        }
        if manager.streamType != .rgb {
            manager.streamType = .rgb
        }
        model.status = model.hasScan
            ? "Connected and streaming. Keep moving slowly and capture overlapping views."
            : "Ready to scan. Point the Kinect at the object and start a scan."
        return true
    }

    /// Ask before replacing the active cloud when a scan is already loaded.
    /// The existing session stays on disk either way.
    private func requestOpenScanPanel() {
        guard !model.isScanning, !model.isLoadingSession, !model.operationBusy, !model.isProcessingFrame else { return }
        if model.hasScan {
            pendingOpenSession = nil
            openPanelAfterConfirmation = true
            showOpenConfirmation = true
        } else {
            presentOpenSessionPanel()
        }
    }

    private func requestOpenSavedSession(_ session: SavedScanSession) {
        guard !model.isScanning, !model.isLoadingSession, !model.operationBusy, !model.isProcessingFrame else { return }
        if model.hasScan {
            pendingOpenSession = session
            openPanelAfterConfirmation = false
            showOpenConfirmation = true
        } else {
            model.openSession(at: session.url)
        }
    }

    private func confirmOpenSavedScan() {
        if let session = pendingOpenSession {
            model.openSession(at: session.url)
        } else if openPanelAfterConfirmation {
            presentOpenSessionPanel()
        }
        pendingOpenSession = nil
        openPanelAfterConfirmation = false
    }

    private func presentOpenSessionPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open Saved Scan"
        panel.message = "Choose a saved scan session folder to continue cleaning, meshing, or exporting."
        panel.prompt = "Open Scan"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        if FileManager.default.fileExists(atPath: model.sessionsDirectoryURL.path) {
            panel.directoryURL = model.sessionsDirectoryURL
        }
        if panel.runModal() == .OK, let url = panel.url {
            model.openSession(at: url)
        }
    }

    private func presentExportPanel() {
        let panel = NSSavePanel()
        panel.title = "Export \(model.exportContent.title)"
        panel.message = "Choose where to save the \(model.exportFormat.title) file."
        panel.nameFieldStringValue = model.suggestedExportFilename()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if panel.runModal() == .OK, let url = panel.url {
            model.export(to: url)
        }
    }

    private func revealPath(_ path: String) {
        guard !path.isEmpty else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return }
        if isDirectory.boolValue {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }

    private func formatMM(_ value: Float) -> String {
        if value >= 100 {
            return String(format: "%.0f", value)
        }
        return String(format: "%.1f", value)
    }

    /// One numbered step in the scanner's capture checklist. Completed steps
    /// show a green check; pending steps show their step number.
    private func quickStartRow(number: Int, title: String, detail: String, done: Bool) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle")
                .font(.callout.weight(.semibold))
                .foregroundStyle(done ? .green : AppTheme.secondaryText)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(AppTheme.text)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Interactive sensor thumbnail. Clicking it switches both the main live
    /// viewfinder and the picture-in-picture inset to that feed.
    private func scannerThumbnail(title: String, image: CGImage?, feed: LiveSensorFeed) -> some View {
        let selected = liveSensorFeed == feed
        return Button {
            liveSensorFeed = feed
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.black.opacity(0.88))
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: "video.slash")
                            .font(.title3)
                        Text("Waiting")
                            .font(.caption2)
                    }
                    .foregroundStyle(AppTheme.viewportMuted)
                }
                VStack {
                    HStack {
                        Spacer()
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(AppTheme.accent)
                                .padding(5)
                        }
                    }
                    Spacer()
                    HStack {
                        Text(title)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(AppTheme.viewportText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 4))
                            .padding(5)
                        Spacer()
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 104)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(selected ? AppTheme.accent : AppTheme.separator.opacity(0.7), lineWidth: selected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .help("Show the \(title.lowercased()) feed in the live viewfinder and inset.")
        .accessibilityLabel("\(title) sensor preview")
    }
}

/// Small in-memory cache so scrolling the Saved scans list or redrawing the
/// view grid does not decode the same thumbnail JPEG on every SwiftUI update.
private final class ScanThumbnailImageCache {
    static let shared = ScanThumbnailImageCache()
    private let cache = NSCache<NSURL, NSImage>()

    func image(for url: URL) -> NSImage? {
        let key = url as NSURL
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = NSImage(contentsOf: url) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}

/// One saved-view thumbnail with an optional caption. Used at small size in
/// the Saved scans list and at larger size in the reopened session's Views grid.
private struct ScanViewThumbnailTile: View {
    let thumbnail: ScanViewThumbnail
    var width: CGFloat? = nil
    let height: CGFloat
    var showsCaption: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .bottomLeading) {
                if let image = ScanThumbnailImageCache.shared.image(for: thumbnail.url) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        Color.black.opacity(0.55)
                        Image(systemName: "photo")
                            .foregroundStyle(AppTheme.viewportMuted)
                    }
                }
                Text("\(thumbnail.viewNumber)")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 3))
                    .padding(4)
            }
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? CGFloat.infinity : nil)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(AppTheme.separator.opacity(0.8), lineWidth: 1)
            )
            if showsCaption {
                Text("View \(thumbnail.viewNumber)")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)
                Text("\(thumbnail.pointCount.formatted()) pts")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineLimit(1)
            }
        }
        .help("Captured view \(thumbnail.viewNumber) · \(thumbnail.pointCount.formatted()) points")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Captured view \(thumbnail.viewNumber), \(thumbnail.pointCount.formatted()) points")
    }
}
