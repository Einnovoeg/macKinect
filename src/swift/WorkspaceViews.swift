import SwiftUI
import AppKit
import CoreGraphics

// MARK: - Shared layout

struct SettingsPage<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                content()
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(AppTheme.canvas)
    }
}

struct StatusGrid<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 150), spacing: 12, alignment: .leading)],
            alignment: .leading,
            spacing: 7
        ) {
            content()
        }
    }
}

// MARK: - Shared live preview components

extension KinectStreamType {
    /// Return the current frame for the selected sensor stream. Keeping this
    /// mapping in one place avoids the Live, Capture and recording paths
    /// drifting apart when a stream has no frame yet.
    func previewImage(rgb: CGImage?, ir: CGImage?, depth: CGImage?) -> CGImage? {
        switch self {
        case .rgb: return rgb
        case .ir: return ir
        case .depth: return depth
        }
    }
}

/// Shared stream selector and capture controls used by the Live and Capture
/// workspaces. The stream picker is disabled while a video is recording because
/// switching sensor format restarts the camera stream and would stop frames
/// from reaching the movie recorder.
struct StreamPreviewControls: View {
    @ObservedObject var manager: KinectManager
    let selectedImage: CGImage?
    var guides: Binding<Bool>? = nil

    var body: some View {
        // Use full labels when they fit and fall back to icon-only actions in
        // narrow windows so labels never truncate next to the inspector.
        ViewThatFits(in: .horizontal) {
            controlsRow(compact: false, pickerWidth: 180)
            controlsRow(compact: true, pickerWidth: 170)
        }
    }

    private func controlsRow(compact: Bool, pickerWidth: CGFloat) -> some View {
        HStack(spacing: 8) {
            streamPicker(width: pickerWidth)

            if let guides {
                Button {
                    guides.wrappedValue.toggle()
                } label: {
                    if compact {
                        Image(systemName: "grid")
                    } else {
                        Label("Guides", systemImage: "grid")
                    }
                }
                .buttonStyle(.bordered)
                .foregroundStyle(guides.wrappedValue ? AppTheme.accent : AppTheme.secondaryText)
                .help(guides.wrappedValue ? "Hide composition guides in the viewfinder." : "Show composition guides in the viewfinder.")
                .accessibilityLabel(guides.wrappedValue ? "Hide composition guides" : "Show composition guides")
            }

            Spacer(minLength: 8)

            streamToggleButton(compact: compact)
            captureImageButton(compact: compact)
            recordVideoButton(compact: compact)
        }
    }

    private func streamPicker(width: CGFloat) -> some View {
        Picker("Preview stream", selection: Binding(
            get: { manager.streamType },
            set: { manager.streamType = $0 }
        )) {
            ForEach(KinectStreamType.allCases) { stream in
                Text(stream.title).tag(stream)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: width)
        .disabled(manager.isRecordingVideo)
        .help(manager.isRecordingVideo
            ? "Stop recording before changing the preview stream."
            : "Choose RGB, infrared or depth for the preview and captures.")
    }

    @ViewBuilder
    private func streamToggleButton(compact: Bool) -> some View {
        let canStart = manager.connected
        if manager.streaming {
            Button {
                manager.stopStreaming()
            } label: {
                if compact {
                    Image(systemName: "stop.fill")
                } else {
                    Label("Stop stream", systemImage: "stop.fill")
                }
            }
            .buttonStyle(.bordered)
            .help("Stop the live Kinect stream.")
            .accessibilityLabel("Stop stream")
        } else {
            Button {
                manager.startStreaming()
            } label: {
                if compact {
                    Image(systemName: "play.fill")
                } else {
                    Label("Start stream", systemImage: "play.fill")
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(AppTheme.accent)
            .disabled(!canStart)
            .opacity(canStart ? 1 : 0.65)
            .help("Start the live Kinect stream.")
            .accessibilityLabel("Start stream")
        }
    }

    private func captureImageButton(compact: Bool) -> some View {
        Button {
            if let selectedImage {
                manager.captureStillImage(selectedImage, streamType: manager.streamType)
            }
        } label: {
            if compact {
                Image(systemName: "camera")
            } else {
                Label("Capture image", systemImage: "camera")
            }
        }
        .buttonStyle(.borderedProminent)
        .tint(AppTheme.accent)
        .disabled(selectedImage == nil)
        .opacity(selectedImage == nil ? 0.65 : 1)
        .help("Save the current preview frame as a still image.")
        .accessibilityLabel("Capture image")
    }

    private func recordVideoButton(compact: Bool) -> some View {
        let canRecord = manager.isRecordingVideo || (selectedImage != nil && manager.streaming)
        let symbol = manager.isRecordingVideo ? "stop.circle.fill" : "record.circle"
        return Button {
            toggleVideoRecording()
        } label: {
            if compact {
                Image(systemName: symbol)
            } else {
                Label(manager.isRecordingVideo ? "Stop recording" : "Record video", systemImage: symbol)
            }
        }
        .buttonStyle(.borderedProminent)
        .tint(manager.isRecordingVideo ? .red : AppTheme.capture)
        .disabled(!canRecord)
        .opacity(canRecord ? 1 : 0.65)
        .help("Start or stop recording the selected preview stream as a QuickTime movie.")
        .accessibilityLabel(manager.isRecordingVideo ? "Stop recording" : "Record video")
    }

    private func toggleVideoRecording() {
        if manager.isRecordingVideo {
            manager.stopVideoRecording()
            return
        }
        guard let selectedImage else { return }
        manager.startVideoRecording(selectedImage, streamType: manager.streamType)
    }
}

/// Shared top-left status pills for the Live and Capture preview stages.
struct StreamStatusBadges: View {
    @ObservedObject var manager: KinectManager
    let image: CGImage?
    var showsResolution: Bool = false
    var showsTracking: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            if manager.connected {
                ViewportStatusPill(
                    symbol: manager.streaming ? "dot.radiowaves.left.and.right" : "checkmark.circle.fill",
                    text: manager.streaming ? "Streaming \(manager.streamType.title)" : "Connected",
                    color: manager.streaming ? AppTheme.accent : .green
                )
            } else {
                ViewportStatusPill(symbol: "circle.dashed", text: "Not connected", color: .secondary)
            }
            if showsResolution, let image {
                ViewportStatusPill(
                    symbol: "rectangle",
                    text: "\(image.width) × \(image.height)",
                    color: AppTheme.viewportMuted
                )
            }
            if manager.isRecordingVideo {
                ViewportStatusPill(
                    symbol: "record.circle.fill",
                    text: String(format: "REC %.1fs", manager.recordingVideoSeconds),
                    color: .red
                )
            }
            if showsTracking, manager.trackingEnabled {
                ViewportStatusPill(symbol: "viewfinder", text: manager.trackingStatus, color: .green)
            }
        }
    }
}

// MARK: - Live workspace

struct LiveWorkspaceView: View {
    @ObservedObject var manager: KinectManager
    let rgbImage: CGImage?
    let irImage: CGImage?
    let depthImage: CGImage?

    var body: some View {
        HStack(spacing: 0) {
            previewColumn
            Divider()
            inspector
        }
        .background(AppTheme.canvas)
    }

    private var previewColumn: some View {
        VStack(spacing: 0) {
            StreamPreviewControls(manager: manager, selectedImage: selectedPreviewImage)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(AppTheme.canvas)

            Divider()

            ZStack {
                AppTheme.viewport

                if let image = selectedPreviewImage {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                    if manager.streamType == .rgb, manager.trackingEnabled, manager.trackingOverlayVisible {
                        TrackingOverlayView(
                            result: manager.trackingResult,
                            imageSize: CGSize(width: image.width, height: image.height)
                        )
                    }
                } else {
                    emptyPreview
                }

                VStack(alignment: .leading, spacing: 8) {
                    StreamStatusBadges(
                        manager: manager,
                        image: selectedPreviewImage,
                        showsTracking: true
                    )
                    .padding(12)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyPreview: some View {
        VStack(spacing: 10) {
            Image(systemName: "video.slash")
                .font(.largeTitle.weight(.light))
                .foregroundStyle(AppTheme.viewportMuted)
            Text(manager.connected ? "No \(manager.streamType.title) frame yet" : "Connect a Kinect to preview")
                .font(.title3.weight(.semibold))
                .foregroundStyle(AppTheme.viewportText)
            Text(manager.connected ? "Start the stream to see the live preview." : "Choose a device, connect, and start streaming.")
                .font(.callout)
                .foregroundStyle(AppTheme.viewportMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .padding(24)
    }

    private var inspector: some View {
        ScrollView { // unslop-anything-ignore: static inspector section, not a dynamic list
            VStack(alignment: .leading, spacing: 18) {
                InspectorSection(title: "Kinect device") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Device", selection: $manager.selectedDeviceID) {
                            if manager.devices.isEmpty {
                                Text("No Kinect detected").tag("")
                            }
                            ForEach(manager.devices) { device in
                                Text(device.serial.isEmpty ? device.generationLabel : "\(device.generationLabel) · \(device.serial)")
                                    .tag(device.id)
                            }
                        }
                        .labelsHidden()
                        .help("Choose which Kinect the app should open.")

                        HStack(spacing: 8) {
                            Button("Refresh") {
                                manager.refreshDevices()
                            }
                            .buttonStyle(.bordered)
                            .help("Re-scan USB devices.")

                            if manager.connected && manager.selectedDeviceID == manager.connectedDeviceID {
                                Button("Disconnect") {
                                    manager.disconnect()
                                }
                                .buttonStyle(.bordered)
                                .help("Close the session and release the Kinect.")
                            } else {
                                Button("Connect") {
                                    manager.connectSelectedDevice()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(AppTheme.accent)
                                .disabled(manager.selectedDeviceID.isEmpty)
                                .help("Open the selected Kinect and start streaming. This turns off system publish if it is on.")
                            }
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            FieldLabel(title: "Stream", value: manager.streaming ? manager.streamType.title : "Stopped")
                            FieldLabel(title: "Microphone", value: microphoneSummary)
                            FieldLabel(title: "System publish", value: systemSummary)
                        }

                        StatusGrid {
                            StatusItem(
                                symbol: manager.connected ? "checkmark.circle.fill" : "circle.dashed",
                                text: manager.connected ? "Connected" : "Disconnected",
                                color: manager.connected ? .green : .secondary
                            )
                            StatusItem(
                                symbol: manager.supportsDepth ? "checkmark.circle.fill" : "minus.circle",
                                text: manager.supportsDepth ? "Depth ready" : "No depth",
                                color: manager.supportsDepth ? .green : .secondary
                            )
                            StatusItem(
                                symbol: manager.supportsMotor ? "checkmark.circle.fill" : "minus.circle",
                                text: manager.supportsMotor ? "Tilt motor" : "Fixed sensor",
                                color: manager.supportsMotor ? AppTheme.accent : .secondary
                            )
                            StatusItem(
                                symbol: manager.supportsAudioInput ? "checkmark.circle.fill" : "minus.circle",
                                text: manager.supportsAudioInput ? "Audio input" : "No audio",
                                color: manager.supportsAudioInput ? .green : .secondary
                            )
                        }
                    }
                }

                InspectorDivider()

                InspectorSection(title: "Microphone") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Use Kinect microphone in macKinect", isOn: Binding(
                            get: { manager.audioEnabled },
                            set: { manager.setAudioEnabled($0) }
                        ))
                        .help("Use the direct Kinect microphone inside macKinect.")

                        HStack(spacing: 8) {
                            Text("Level")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryText)
                            ProgressView(value: min(max(Double(manager.audioLevel), 0), 1))
                            Text(String(format: "%.2f", manager.audioLevel))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(AppTheme.secondaryText)
                                .frame(width: 38, alignment: .trailing)
                        }
                        Text(manager.directMicrophoneSupportDetail)
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                InspectorDivider()

                InspectorSection(title: "OBS Virtual Camera") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Send the complete frame to OBS over Syphon while the preview streams.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        StatusGrid {
                            StatusItem(
                                symbol: manager.obsInstalled ? "checkmark.circle.fill" : "xmark.circle",
                                text: manager.obsInstalled ? "OBS installed" : "OBS missing",
                                color: manager.obsInstalled ? .green : .secondary
                            )
                            StatusItem(
                                symbol: manager.obsSyphonPublishingEnabled ? "dot.radiowaves.left.and.right" : "circle.dashed",
                                text: manager.obsSyphonPublishingEnabled ? "Bridge on" : "Bridge off",
                                color: manager.obsSyphonPublishingEnabled ? .green : .orange
                            )
                            StatusItem(
                                symbol: manager.obsVirtualCameraPublished ? "checkmark.circle.fill" : "circle.dashed",
                                text: manager.obsVirtualCameraPublished ? "Virtual camera on" : "Virtual camera off",
                                color: manager.obsVirtualCameraPublished ? .green : .secondary
                            )
                        }
                        Button {
                            manager.launchOBSVirtualCamera()
                        } label: {
                            Label("Launch OBS Virtual Camera", systemImage: "arrow.up.forward.app")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.accent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .disabled(!manager.obsInstalled)
                        .help("Launch OBS with the macKinect Syphon scene and start Virtual Camera.")

                        Text(manager.obsIntegrationNote)
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(16)
        }
        .background(AppTheme.surface)
        .frame(width: 336)
    }

    private var selectedPreviewImage: CGImage? {
        manager.streamType.previewImage(rgb: rgbImage, ir: irImage, depth: depthImage)
    }

    private var microphoneSummary: String {
        if manager.audioStreamActive { return "Active" }
        if manager.audioEnabled { return "Armed" }
        return manager.supportsAudioInput ? "Off" : "Unavailable"
    }

    private var systemSummary: String {
        if manager.systemCameraPublished || manager.systemMicPublished { return "Published" }
        if manager.systemAudioHalInstalled || manager.systemCameraExtensionInstalled { return "Installed" }
        return "Inactive"
    }

}

// MARK: - Capture workspace

struct CaptureWorkspaceView: View {
    @ObservedObject var manager: KinectManager
    let rgbImage: CGImage?
    let irImage: CGImage?
    let depthImage: CGImage?

    @State private var showGuides = true
    @State private var lastCapturePreview: NSImage?

    var body: some View {
        HStack(spacing: 0) {
            captureStage
            Divider()
            inspector
        }
        .background(AppTheme.canvas)
        .onAppear {
            refreshLastCapturePreview()
        }
        .onChange(of: manager.lastCapturePath) { _ in
            refreshLastCapturePreview()
        }
    }

    // MARK: - Viewfinder stage

    private var captureStage: some View {
        VStack(spacing: 0) {
            captureToolbar
            Divider()
            ZStack {
                AppTheme.viewport

                if let image = selectedPreviewImage {
                    FittedSensorImage(image: image, showsGuides: showGuides)
                    if manager.streamType == .rgb, manager.trackingEnabled, manager.trackingOverlayVisible {
                        TrackingOverlayView(
                            result: manager.trackingResult,
                            imageSize: CGSize(width: image.width, height: image.height)
                        )
                    }
                } else {
                    emptyViewfinder
                }

                VStack(alignment: .leading, spacing: 8) {
                    StreamStatusBadges(
                        manager: manager,
                        image: selectedPreviewImage,
                        showsResolution: true
                    )
                    .padding(12)

                    Spacer(minLength: 0)

                    if selectedPreviewImage != nil {
                        HStack(spacing: 6) {
                            Image(systemName: "camera.viewfinder")
                                .foregroundStyle(AppTheme.accent)
                            Text("Live viewfinder · \(manager.streamType.title) · \(stillFormatSummary)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(AppTheme.viewportText)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 7))
                        .padding(12)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var captureToolbar: some View {
        StreamPreviewControls(
            manager: manager,
            selectedImage: selectedPreviewImage,
            guides: $showGuides
        )
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(AppTheme.canvas)
    }

    private var emptyViewfinder: some View {
        VStack(spacing: 10) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(AppTheme.viewportMuted)
            Text(emptyViewfinderTitle)
                .font(.title3.weight(.semibold))
                .foregroundStyle(AppTheme.viewportText)
            Text(emptyViewfinderMessage)
                .font(.callout)
                .foregroundStyle(AppTheme.viewportMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)

            if !manager.connected {
                Button("Connect Kinect") {
                    manager.connectSelectedDevice()
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.accent)
                .disabled(manager.selectedDeviceID.isEmpty)
                .help("Open the selected Kinect and start streaming. This turns off system publish if it is on.")
            } else if !manager.streaming {
                Button("Start stream") {
                    manager.startStreaming()
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.accent)
                .disabled(!manager.connected)
                .help("Start the live Kinect stream. This turns off system publish if it is on.")
            }
        }
        .padding(24)
    }

    private var emptyViewfinderTitle: String {
        if !manager.connected { return "No live view yet" }
        if !manager.streaming { return "Stream is stopped" }
        return "Waiting for a \(manager.streamType.title) frame"
    }

    private var emptyViewfinderMessage: String {
        if !manager.connected {
            return "Connect a Kinect and start streaming to frame your still image or video."
        }
        if !manager.streaming {
            return "Start the live stream to see what the camera sees before you capture."
        }
        return "The viewfinder will appear as soon as the selected stream delivers a frame."
    }

    // MARK: - Inspector

    private var inspector: some View {
        ScrollView { // unslop-anything-ignore: static inspector sections, not a dynamic list
            VStack(alignment: .leading, spacing: 16) {
                InspectorSection(title: "Capture status") {
                    VStack(alignment: .leading, spacing: 10) {
                        StatusGrid {
                            StatusItem(
                                symbol: manager.connected ? "checkmark.circle.fill" : "circle.dashed",
                                text: manager.connected ? "Connected" : "Disconnected",
                                color: manager.connected ? .green : .secondary
                            )
                            StatusItem(
                                symbol: manager.streaming ? "dot.radiowaves.left.and.right" : "circle.dashed",
                                text: manager.streaming ? "Streaming \(manager.streamType.title)" : "Stream stopped",
                                color: manager.streaming ? AppTheme.accent : .secondary
                            )
                            StatusItem(
                                symbol: manager.isRecordingVideo ? "record.circle.fill" : "circle.dashed",
                                text: manager.isRecordingVideo ? String(format: "REC %.1fs", manager.recordingVideoSeconds) : "Not recording",
                                color: manager.isRecordingVideo ? .red : .secondary
                            )
                        }
                        FieldLabel(title: "Picture format", value: stillFormatSummary)
                        FieldLabel(title: "Video quality", value: manager.videoQualityPreset.title)
                        FieldLabel(title: "Frames in view", value: selectedPreviewImage.map { "\($0.width) × \($0.height)" } ?? "No frame")
                    }
                }

                InspectorDivider()

                InspectorSection(title: "Picture") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("The viewfinder uses the stream selected at the top. Format and quality are set here.")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        Picker("Picture format", selection: $manager.stillImageFormat) {
                            ForEach(StillImageFormat.allCases) { format in
                                Text(format.title).tag(format)
                            }
                        }
                        .pickerStyle(.segmented)
                        .help("Choose the file format for captured still images.")

                        if manager.stillImageFormat.supportsQuality {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("JPEG quality")
                                        .font(.callout)
                                        .foregroundStyle(AppTheme.secondaryText)
                                    Spacer()
                                    Text("\(Int(manager.stillImageQuality * 100))").font(.callout.monospacedDigit())
                                }
                                Slider(value: $manager.stillImageQuality, in: 0.1...1.0)
                                    .help("Adjust JPEG compression quality for still images.")
                            }
                        }
                    }
                }

                InspectorDivider()

                InspectorSection(title: "Video") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("QuickTime (.mov), H.264. Recording captures the live viewfinder stream.")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        Picker("Video quality", selection: $manager.videoQualityPreset) {
                            ForEach(VideoQualityPreset.allCases) { preset in
                                Text(preset.title).tag(preset)
                            }
                        }
                        .pickerStyle(.segmented)
                        .help("Choose the video bitrate preset.")

                        if !manager.lastVideoPath.isEmpty {
                            HStack(spacing: 8) {
                                FieldLabel(title: "Last video", value: (manager.lastVideoPath as NSString).lastPathComponent)
                                Button("Reveal") {
                                    revealPath(manager.lastVideoPath)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help("Reveal the last recorded video in Finder.")
                            }
                        }
                    }
                }

                InspectorDivider()

                InspectorSection(title: "Recent output") {
                    VStack(alignment: .leading, spacing: 10) {
                        if let preview = lastCapturePreview {
                            ZStack(alignment: .bottomLeading) {
                                Image(nsImage: preview)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 150)
                                    .clipped()
                                Text("Last capture")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(AppTheme.viewportText)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 4))
                                    .padding(6)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(AppTheme.separator.opacity(0.7), lineWidth: 1)
                            )
                            .accessibilityLabel("Preview of the last captured still image")
                        }
                        Text("Stills, video and scan sessions are saved under Pictures/KinectCaptures.")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Button("Reveal last capture") {
                                revealPath(manager.lastCapturePath.isEmpty ? captureRootPath : manager.lastCapturePath)
                            }
                            .buttonStyle(.bordered)
                            .disabled(manager.lastCapturePath.isEmpty)
                            .help("Reveal the newest capture folder in Finder.")
                            Button("Open captures folder") {
                                revealPath(captureRootPath)
                            }
                            .buttonStyle(.bordered)
                            .help("Open Pictures/KinectCaptures in Finder.")
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(AppTheme.surface)
        .frame(width: 336)
    }

    // MARK: - Capture state helpers

    private var selectedPreviewImage: CGImage? {
        manager.streamType.previewImage(rgb: rgbImage, ir: irImage, depth: depthImage)
    }

    private var stillFormatSummary: String {
        if manager.stillImageFormat.supportsQuality {
            return "\(manager.stillImageFormat.title) · \(Int(manager.stillImageQuality * 100))%"
        }
        return manager.stillImageFormat.title
    }

    /// Loads the newest still image from the last capture folder so the
    /// inspector can show a thumbnail after each capture without rescanning
    /// the folder on every SwiftUI body update.
    private func refreshLastCapturePreview() {
        let path = manager.lastCapturePath
        guard !path.isEmpty else {
            lastCapturePreview = nil
            return
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "tiff", "tif"]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let newestImage = files
            .filter { imageExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .first
        lastCapturePreview = newestImage.flatMap { NSImage(contentsOf: $0) }
    }

    private var captureRootPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Pictures", isDirectory: true)
            .appendingPathComponent("KinectCaptures", isDirectory: true)
            .path
    }
}

// MARK: - Tracking workspace

struct TrackingWorkspaceView: View {
    @ObservedObject var manager: KinectManager

    var body: some View {
        SettingsPage {
            InspectorSection(title: "Vision tracking") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Apple Vision detects faces, body pose and hand pose on the RGB stream. Kinect depth lifts body and hand joints into 3D.")
                        .font(.callout)
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    Toggle("Enable tracking", isOn: Binding(
                        get: { manager.trackingEnabled },
                        set: { manager.setTrackingEnabled($0) }
                    ))
                    Toggle("Fuse Kinect depth for 3D", isOn: $manager.trackingDepthFusionEnabled)
                        .disabled(!manager.trackingEnabled)
                    Toggle("Allow estimated trackers", isOn: $manager.trackingAllowEstimatedTrackers)
                        .disabled(!manager.trackingEnabled)
                        .help("Emit estimated head, hand or hip poses when Vision cannot see every joint.")
                    Toggle("Face tracking", isOn: $manager.trackingFacesEnabled)
                        .disabled(!manager.trackingEnabled)
                    Toggle("Body pose tracking", isOn: $manager.trackingBodyEnabled)
                        .disabled(!manager.trackingEnabled)
                    Toggle("Hand pose tracking", isOn: $manager.trackingHandsEnabled)
                        .disabled(!manager.trackingEnabled)
                    Toggle("Show overlay in preview", isOn: $manager.trackingOverlayVisible)
                        .disabled(!manager.trackingEnabled)

                    Divider()

                    StatusGrid {
                        StatusItem(
                            symbol: manager.trackingEnabled ? "viewfinder" : "circle.dashed",
                            text: "\(manager.trackingResult.faces.count) face",
                            color: manager.trackingResult.faces.isEmpty ? .secondary : .green
                        )
                        StatusItem(
                            symbol: manager.trackingEnabled ? "figure.stand" : "circle.dashed",
                            text: "\(manager.trackingResult.bodies.count) body",
                            color: manager.trackingResult.bodies.isEmpty ? .secondary : AppTheme.accent
                        )
                        StatusItem(
                            symbol: manager.trackingResult.trackers.isEmpty ? "circle.dashed" : "checkmark.circle.fill",
                            text: "\(manager.trackingResult.trackers.count) tracker",
                            color: manager.trackingResult.trackers.isEmpty ? .secondary : .green
                        )
                    }

                    Text(manager.trackingStatus)
                        .font(.callout)
                        .foregroundStyle(AppTheme.text)
                    Text("Overlay coordinates align to the RGB stream. Select RGB in Live when tuning tracking.")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            InspectorDivider()

            InspectorSection(title: "OSC tracker export") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Send trackers over OSC", isOn: Binding(
                        get: { manager.trackingOSCEnabled },
                        set: { manager.setTrackingOSCEnabled($0) }
                    ))
                    .help("Send VRChat-style tracker poses over UDP OSC while tracking is running.")
                    .disabled(!manager.trackingEnabled)

                    HStack(spacing: 8) {
                        Text("Host")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                        TextField("Host", text: $manager.trackingOSCHost)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 170)
                        Text("Port")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                        TextField("Port", value: $manager.trackingOSCPort, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 76)
                    }
                    .disabled(!manager.trackingOSCEnabled)

                    Toggle("Send head tracker", isOn: $manager.trackingOSCSendHead)
                        .disabled(!manager.trackingOSCEnabled)

                    Text("Default UDP port is 9000. Packets are sent only while tracking is enabled.")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                    Text(manager.trackingOSCStatus)
                        .font(.callout)
                        .foregroundStyle(AppTheme.text)
                }
            }
        }
    }
}

// MARK: - Device workspace

struct DeviceWorkspaceView: View {
    @ObservedObject var manager: KinectManager

    var body: some View {
        SettingsPage {
            InspectorSection(title: "Kinect device") {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Device", selection: $manager.selectedDeviceID) {
                        if manager.devices.isEmpty {
                            Text("No Kinect detected").tag("")
                        }
                        ForEach(manager.devices) { device in
                            Text(device.serial.isEmpty ? device.generationLabel : "\(device.generationLabel) · \(device.serial)")
                                .tag(device.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 420, alignment: .leading)

                    HStack(spacing: 8) {
                        Button("Refresh devices") { manager.refreshDevices() }
                            .buttonStyle(.bordered)
                        if manager.connected && manager.selectedDeviceID == manager.connectedDeviceID {
                            Button("Disconnect") { manager.disconnect() }
                                .buttonStyle(.bordered)
                        } else {
                            Button("Connect") { manager.connectSelectedDevice() }
                                .buttonStyle(.borderedProminent)
                                .tint(AppTheme.accent)
                                .disabled(manager.selectedDeviceID.isEmpty)
                        }
                    }
                }
            }

            InspectorDivider()

            InspectorSection(title: "Camera + motor") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Mirror preview and captured output", isOn: Binding(get: { manager.mirror }, set: { manager.setMirror($0) }))
                    Toggle("Auto exposure", isOn: Binding(get: { manager.autoExposure }, set: { manager.setAutoExposure($0) }))
                    Toggle("Auto white balance", isOn: Binding(get: { manager.autoWhiteBalance }, set: { manager.setAutoWhiteBalance($0) }))
                    Toggle("Near mode", isOn: Binding(get: { manager.nearMode }, set: { manager.setNearMode($0) }))
                        .help("Enable near mode for supported Kinect v1 depth devices.")

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Tilt")
                                .font(.callout)
                                .foregroundStyle(AppTheme.secondaryText)
                            Spacer()
                            Text("\(manager.tiltAngle)°")
                                .font(.callout.monospacedDigit())
                        }
                        Slider(value: Binding(get: { Double(manager.tiltAngle) }, set: { manager.setTilt(Int($0)) }), in: -30...30, step: 1)
                            .frame(maxWidth: 360)
                            .help("Adjust the Kinect tilt motor angle.")
                    }

                    HStack {
                        Text("Status LED")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Picker("LED mode", selection: Binding(get: { manager.ledMode }, set: { manager.setLed($0) })) {
                            ForEach(0...6, id: \.self) { mode in
                                Text(KinectManager.ledModeDisplayName(for: mode)).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 150)
                    }
                    .frame(maxWidth: 360)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Manual exposure")
                                .font(.callout)
                                .foregroundStyle(AppTheme.secondaryText)
                            Spacer()
                            Text(String(format: "%.0f ms", Double(manager.manualExposureUs) / 1000))
                                .font(.callout.monospacedDigit())
                        }
                        Slider(value: Binding(get: { Double(manager.manualExposureUs) }, set: { manager.setManualExposure(Int($0)) }), in: 1_000...200_000, step: 1_000)
                            .frame(maxWidth: 360)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("IR brightness")
                                .font(.callout)
                                .foregroundStyle(AppTheme.secondaryText)
                            Spacer()
                            Text("\(manager.irBrightness)")
                                .font(.callout.monospacedDigit())
                        }
                        Slider(value: Binding(get: { Double(manager.irBrightness) }, set: { manager.setIrBrightness(Int($0)) }), in: 1...50, step: 1)
                            .frame(maxWidth: 360)
                    }

                    if !manager.canApplyImageControls {
                        Text(manager.imageControlSupportDetail)
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

// MARK: - System workspace

struct SystemWorkspaceView: View {
    @ObservedObject var manager: KinectManager

    var body: some View {
        SettingsPage {
            InspectorSection(title: "Camera route") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Direct capture feeds this app. System publish exposes the Kinect to other macOS apps. Native camera publish is experimental until the camera extension is signed and active; OBS Virtual Camera is the reliable camera path.")
                        .font(.callout)
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    StatusGrid {
                        StatusItem(
                            symbol: manager.systemCameraExtensionActive ? "checkmark.circle.fill" : (manager.systemCameraExtensionAvailable ? "exclamationmark.circle" : "xmark.circle"),
                            text: "CamExt \(manager.systemCameraExtensionAvailable ? (manager.systemCameraExtensionActive ? "Active" : (manager.systemCameraExtensionInstalled ? "Installed" : "Bundled")) : "Missing")",
                            color: manager.systemCameraExtensionActive ? .green : (manager.systemCameraExtensionAvailable ? .orange : .secondary)
                        )
                        StatusItem(
                            symbol: "minus.circle",
                            text: "Legacy DAL unsupported",
                            color: .secondary
                        )
                        StatusItem(
                            symbol: manager.systemCameraPublished ? "checkmark.circle.fill" : "circle.dashed",
                            text: manager.systemCameraPublished ? "Camera published" : "Camera not published",
                            color: manager.systemCameraPublished ? .green : .orange
                        )
                    }

                    if !manager.systemCameraExtensionActive && !manager.systemCameraPublished {
                        Text("The native camera route is not active on this Mac. Use OBS Virtual Camera for camera apps.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            InspectorDivider()

            InspectorSection(title: "Microphone route") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("System publishing exposes the Kinect microphone to other apps. Direct microphone control lives in Live.")
                        .font(.callout)
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    StatusGrid {
                        StatusItem(
                            symbol: manager.systemAudioHalInstalled ? "checkmark.circle.fill" : "xmark.circle",
                            text: manager.systemAudioHalInstalled ? "HAL installed" : "HAL missing",
                            color: manager.systemAudioHalInstalled ? .green : .secondary
                        )
                        StatusItem(
                            symbol: manager.systemMicPublished ? "checkmark.circle.fill" : "circle.dashed",
                            text: manager.systemMicPublished ? "Mic published" : "Mic not published",
                            color: manager.systemMicPublished ? .green : .orange
                        )
                    }
                }
            }

            InspectorDivider()

            InspectorSection(title: "Publish to macOS apps") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Publish Kinect to the macOS device list", isOn: Binding(
                        get: { manager.publishToSystem },
                        set: { value in
                            DispatchQueue.main.async { manager.setSystemPublish(value) }
                        }
                    ))
                    .help("Publish the Kinect through the bundled system integration for other apps.")

                    HStack {
                        Text("Microphone mode")
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Picker("System microphone mode", selection: Binding(
                            get: { manager.systemMicMode },
                            set: { value in
                                DispatchQueue.main.async { manager.setSystemMicMode(value) }
                            }
                        )) {
                            ForEach(SystemMicMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 190)
                    }
                    .frame(maxWidth: 480)

                    Text(manager.systemMicMode.detail)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    if manager.systemCameraExtensionAvailable || manager.systemCameraPublished {
                        HStack {
                            Text("Camera stream")
                                .font(.callout)
                                .foregroundStyle(AppTheme.secondaryText)
                            Spacer()
                            Picker("System camera stream", selection: Binding(
                                get: { manager.systemCameraStreamType },
                                set: { value in
                                    DispatchQueue.main.async { manager.setSystemCameraStreamType(value) }
                                }
                            )) {
                                ForEach(KinectStreamType.allCases) { stream in
                                    Text(stream.title).tag(stream)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 190)
                        }
                        .frame(maxWidth: 480)

                        if !manager.systemCameraExtensionActive && !manager.systemCameraPublished {
                            Text("This camera setting is kept for future camera extension support.")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryText)
                        }
                    } else {
                        Text("Native camera publish is unavailable here. Use OBS Virtual Camera for camera apps.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                    }

                    Text(manager.systemPublishNote)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    if manager.systemCameraPublished || manager.systemMicPublished {
                        VStack(alignment: .leading, spacing: 3) {
                            if manager.systemCameraPublished {
                                Text("Camera device: \(manager.systemPublishedCameraName)")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondaryText)
                            }
                            if manager.systemMicPublished {
                                Text("Microphone device: \(manager.systemPublishedMicName)")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondaryText)
                            }
                        }
                    }
                }
            }

            InspectorDivider()

            InspectorSection(title: "OBS fallback") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("OBS is the reliable camera route here. The Bridge status turns on only while macKinect sends frames to OBS over Syphon.")
                        .font(.callout)
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    StatusGrid {
                        StatusItem(
                            symbol: manager.obsInstalled ? "checkmark.circle.fill" : "xmark.circle",
                            text: manager.obsInstalled ? "OBS installed" : "OBS missing",
                            color: manager.obsInstalled ? .green : .secondary
                        )
                        StatusItem(
                            symbol: (manager.obsKinectPluginInstalled || manager.obsSyphonPublishingEnabled) ? "checkmark.circle.fill" : "circle.dashed",
                            text: manager.obsKinectPluginInstalled ? "OBS plugin detected" : "OBS plugin optional",
                            color: (manager.obsKinectPluginInstalled || manager.obsSyphonPublishingEnabled) ? .green : .secondary
                        )
                        StatusItem(
                            symbol: manager.obsSyphonPublishingEnabled ? "dot.radiowaves.left.and.right" : "circle.dashed",
                            text: manager.obsSyphonPublishingEnabled ? "Bridge on" : "Bridge off",
                            color: manager.obsSyphonPublishingEnabled ? .green : .orange
                        )
                        StatusItem(
                            symbol: manager.obsVirtualCameraPublished ? "checkmark.circle.fill" : "circle.dashed",
                            text: manager.obsVirtualCameraPublished ? "Virtual camera on" : "Virtual camera off",
                            color: manager.obsVirtualCameraPublished ? .green : .orange
                        )
                    }

                    Text(manager.obsIntegrationNote)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    Button("Open OBS plugins folder") {
                        revealPath(manager.obsPluginsFolderPath)
                    }
                    .buttonStyle(.bordered)
                    .help("Open the user OBS plugins folder.")
                }
            }

            InspectorDivider()

            InspectorSection(title: "Integration setup") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Button(manager.systemIntegrationInstallInProgress ? "Installing…" : "Install integration") {
                            DispatchQueue.main.async { manager.installSystemIntegration() }
                        }
                        .buttonStyle(.bordered)
                        .disabled(manager.systemIntegrationInstallInProgress)

                        Button("Re-check") {
                            DispatchQueue.main.async { manager.refreshSystemIntegrationStatus() }
                        }
                        .buttonStyle(.bordered)

                        Button(manager.systemPreferenceApplyInProgress ? "Applying…" : "Apply system settings") {
                            DispatchQueue.main.async { manager.applySystemIntegrationPreferences() }
                        }
                        .buttonStyle(.bordered)
                        .disabled(manager.systemPreferenceApplyInProgress)

                        Button("Release hardware") {
                            DispatchQueue.main.async { manager.releaseHardwareForSystemIntegration() }
                        }
                        .buttonStyle(.bordered)
                        .help("Close the Kinect session so system integrations or OBS can use the device.")
                    }

                    if !manager.systemIntegrationInstallResult.isEmpty {
                        Text(manager.systemIntegrationInstallResult)
                            .font(.callout)
                            .foregroundStyle(AppTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            InspectorDivider()

            InspectorSection(title: "Diagnostics") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(manager.diagnosticsLogPath)
                            .font(.caption.monospaced())
                            .foregroundStyle(AppTheme.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Spacer()
                        Button("Reveal log") {
                            revealPath(manager.diagnosticsLogPath)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if manager.recentDiagnostics.isEmpty {
                        Text("No diagnostics captured yet.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(manager.recentDiagnostics.suffix(7).enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(AppTheme.text)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(10)
                        .background(AppTheme.field, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(AppTheme.separator.opacity(0.7), lineWidth: 1)
                        )
                    }
                }
            }
        }
    }
}

// MARK: - Helpers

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

extension Data {
    /// Build an RGB preview image only when the frame has complete, valid
    /// dimensions and enough bytes for three channels per pixel.
    func rgbCGImage(width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        let (pixelCount, pixelsOverflow) = width.multipliedReportingOverflow(by: height)
        let (expectedBytes, bytesOverflow) = pixelCount.multipliedReportingOverflow(by: 3)
        guard !pixelsOverflow, !bytesOverflow, count >= expectedBytes else { return nil }
        guard let provider = CGDataProvider(data: self as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 24,
            bytesPerRow: width * 3,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    /// Build an 8-bit grayscale image for infrared frames.
    func grayCGImage(width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        let (expectedBytes, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, count >= expectedBytes else { return nil }
        guard let provider = CGDataProvider(data: self as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    /// Convert a little-endian 16-bit millimetre depth frame into a grayscale
    /// preview. Returns nil for an all-zero frame so the viewfinder can show a
    /// clear waiting state instead of a black image when the depth stream has
    /// no signal. Samples are read byte by byte to avoid alignment traps on
    /// arbitrary Data buffers.
    func depthCGImage(width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        let (sampleCount, pixelsOverflow) = width.multipliedReportingOverflow(by: height)
        let (expectedBytes, bytesOverflow) = sampleCount.multipliedReportingOverflow(by: 2)
        guard !pixelsOverflow, !bytesOverflow, count >= expectedBytes else { return nil }
        var gray = [UInt8](repeating: 0, count: sampleCount)
        var hasSignal = false
        withUnsafeBytes { rawBuffer in
            for i in 0..<sampleCount {
                let offset = i * 2
                let low = UInt16(rawBuffer[offset])
                let high = UInt16(rawBuffer[offset + 1])
                let d = low | (high << 8)
                if d == 0 {
                    gray[i] = 0
                } else {
                    hasSignal = true
                    let t = Swift.max(0.0, Swift.min(1.0, (Double(d) - 400.0) / 5600.0))
                    gray[i] = UInt8((1.0 - t) * 255.0)
                }
            }
        }
        guard hasSignal else { return nil }
        return Data(gray).grayCGImage(width: width, height: height)
    }
}
