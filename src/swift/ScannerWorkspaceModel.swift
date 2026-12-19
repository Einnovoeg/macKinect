import Foundation
import Combine
import simd

enum ScannerStep: String, CaseIterable, Identifiable {
    case capture
    case cleanup
    case export

    var id: String { rawValue }
    var title: String {
        switch self {
        case .capture: return "Capture"
        case .cleanup: return "Clean up"
        case .export: return "Export"
        }
    }
}

enum ScanRenderContent: String, CaseIterable, Identifiable {
    case pointCloud
    case mesh

    var id: String { rawValue }
    var title: String { self == .pointCloud ? "Points" : "Mesh" }
}

enum ScanColorStyle: String, CaseIterable, Identifiable {
    case color
    case clay
    case depth

    var id: String { rawValue }
    var title: String {
        switch self {
        case .color: return "Color"
        case .clay: return "Clay"
        case .depth: return "Height"
        }
    }
}

struct ScanCropBox: Equatable {
    var minX: Double
    var maxX: Double
    var minY: Double
    var maxY: Double
    var minZ: Double
    var maxZ: Double

    init(min: SIMD3<Float>, max: SIMD3<Float>) {
        minX = Double(min.x)
        maxX = Double(max.x)
        minY = Double(min.y)
        maxY = Double(max.y)
        minZ = Double(min.z)
        maxZ = Double(max.z)
    }

    var lower: SIMD3<Float> {
        SIMD3<Float>(Float(min(minX, maxX)), Float(min(minY, maxY)), Float(min(minZ, maxZ)))
    }

    var upper: SIMD3<Float> {
        SIMD3<Float>(Float(max(minX, maxX)), Float(max(minY, maxY)), Float(max(minZ, maxZ)))
    }
}

struct ScanFrameRecord: Codable {
    let index: Int
    var accepted: Bool
    var pointCount: Int
    var meanAlignmentError: Double?
    let timestamp: String
}

struct ScanProjectManifest: Codable {
    let app: String
    let createdAt: String
    let generation: Int
    let acceptedFrames: Int
    let rejectedFrames: Int
    let pointCount: Int
    let triangleCount: Int
    let boundsMillimeters: [Float]?
    let cleanupSteps: [String]
    let frames: [ScanFrameRecord]
}

/// Lightweight summary of a scan session folder shown in the scanner's
/// "Saved scans" list. The cloud itself is loaded only when the user opens it.
struct SavedScanSession: Identifiable {
    let id: String
    let name: String
    let url: URL
    let modified: Date
    let acceptedFrames: Int
    let rejectedFrames: Int
    let pointCount: Int
}

final class ScannerWorkspaceModel: ObservableObject {
    @Published var cloud = PointCloud(points: [])
    @Published var mesh: ScanMesh?
    @Published var step: ScannerStep = .capture
    @Published var displayContent: ScanRenderContent = .pointCloud
    @Published var colorStyle: ScanColorStyle = .color
    @Published var showGrid = true
    @Published var cloudRevision = 0
    @Published var meshRevision = 0

    @Published var isScanning = false
    @Published var isProcessingFrame = false
    @Published var operationBusy = false
    @Published var busyLabel = ""
    @Published var status = "Connect a Kinect and start streaming to scan an object."
    @Published var frameCount = 0
    @Published var rejectedFrameCount = 0
    @Published var lastAlignmentError = 0.0
    @Published var sessionPath = ""
    @Published var savedSessions: [SavedScanSession] = []
    @Published var isLoadingSession = false
    @Published var exportedFiles: [URL] = []
    @Published var canUndo = false
    @Published var canRedo = false

    @Published var minimumDepthMM = 400
    @Published var maximumDepthMM = 2200
    @Published var pixelStride = 1
    @Published var autoCaptureInterval = 1.0
    @Published var autoAlign = true
    @Published var frameVoxelMM = 6.0
    @Published var targetVoxelMM = 4.0
    @Published var outlierRadiusMM = 25.0
    @Published var minNeighbors = 6
    @Published var clusterVoxelMM = 14.0
    @Published var planeThresholdMM = 12.0
    @Published var meshResolutionMM = 6.0
    @Published var meshSmoothIterations = 2
    @Published var exportContent: ScanExportContent = .pointCloud
    @Published var exportFormat: ScanExportFormat = .plyBinary
    @Published var exportUnit: ScanExportUnit = .meters
    @Published var includeColor = true
    @Published var cropBox: ScanCropBox?
    @Published var isCropEditing = false

    private let pipelineQueue = DispatchQueue(label: "com.mackinect.scanner.pipeline", qos: .userInitiated)
    private var undoStack: [PointCloud] = []
    private var redoStack: [PointCloud] = []
    private let historyLimit = 8
    private var cleanupSteps: [String] = []
    private var frameRecords: [ScanFrameRecord] = []
    private var pendingManualCapture = false
    private var nextAutoCapture = Date.distantPast
    private var generation = 1
    private var currentSessionURL: URL?

    init() {
        resetExportFormatForContent()
    }

    var pointCount: Int { cloud.count }
    var triangleCount: Int { mesh?.triangleCount ?? 0 }
    var hasScan: Bool { !cloud.isEmpty }
    var hasMesh: Bool { mesh?.isEmpty == false }
    var bounds: ScanBounds? { cloud.bounds }
    var canCaptureMore: Bool {
        !isProcessingFrame && !operationBusy
    }
    var captureButtonTitle: String { isScanning ? "Pause" : "Start scan" }

    func resetExportFormatForContent() {
        let formats = ScanExportFormat.formats(for: exportContent)
        if !formats.contains(exportFormat), let first = formats.first {
            exportFormat = first
        }
    }

    // MARK: - Live capture

    func setScanning(_ enabled: Bool) {
        guard enabled != isScanning else { return }
        isScanning = enabled
        if enabled {
            pendingManualCapture = false
            nextAutoCapture = Date()
            status = hasScan
                ? "Scanning. Keep moving slowly and overlap each view."
                : "Scanning. Hold the sensor steady for the first frame."
        } else {
            status = "Scan paused. Capture another frame or stop and clean up."
            // Persist the frames captured so far when a scan is paused by the
            // user, by leaving the workspace, or by a stopped stream.
            if hasScan {
                saveSessionSnapshot()
            }
        }
    }

    func requestManualCapture() {
        guard canCaptureMore else { return }
        pendingManualCapture = true
        status = "Capturing the next frame..."
    }

    func handleLiveFrame(_ frame: KinectFrame, generation: Int) {
        // Never capture frames in the background while the user is working
        // in Clean up or Export.
        guard step == .capture else { return }
        guard !operationBusy, !isProcessingFrame else { return }
        guard pendingManualCapture || (isScanning && Date() >= nextAutoCapture) else { return }
        guard let snapshot = KinectFrameSnapshot(frame: frame) else { return }
        let pixelCount = snapshot.width * snapshot.height
        guard snapshot.depth.count >= pixelCount * 2 else {
            if pendingManualCapture {
                pendingManualCapture = false
                status = "No complete depth frame is available yet."
            }
            return
        }

        pendingManualCapture = false
        if isScanning {
            nextAutoCapture = Date().addingTimeInterval(max(0.35, autoCaptureInterval))
        }
        self.generation = generation
        capture(snapshot: snapshot, generation: generation)
    }

    private func capture(snapshot: KinectFrameSnapshot, generation: Int) {
        isProcessingFrame = true
        let previousCloud = cloud
        let isFirst = previousCloud.isEmpty
        if isFirst {
            beginSessionIfNeeded()
        }
        let minDepth = minimumDepthMM
        let maxDepth = maximumDepthMM
        let stride = pixelStride
        let frameVoxel = max(1.0, frameVoxelMM) / 1000.0
        let targetVoxel = max(1.0, targetVoxelMM) / 1000.0
        let shouldAlign = autoAlign && !isFirst
        let frameIndex = frameCount + rejectedFrameCount

        pipelineQueue.async { [weak self] in
            var record = ScanFrameRecord(
                index: frameIndex,
                accepted: false,
                pointCount: 0,
                meanAlignmentError: nil,
                timestamp: Self.isoTimestamp()
            )
            do {
                let raw = try KinectScanner.shared.buildPointCloud(
                    snapshot: snapshot,
                    generation: generation,
                    minimumDepthMillimeters: minDepth,
                    maximumDepthMillimeters: maxDepth,
                    pixelStride: stride
                )
                let frameCloud = ScanCleanup.voxelDownsample(raw, voxelSize: frameVoxel)
                record.pointCount = frameCloud.count
                guard frameCloud.count >= 60 else {
                    throw NSError(domain: "macKinectScanner", code: 7001, userInfo: [NSLocalizedDescriptionKey: "Too few depth points in this frame. Check the depth range and move closer."])
                }

                var aligned = frameCloud
                var alignmentError: Double? = nil
                var didRegister = false
                if shouldAlign {
                    let targetSample = ScanCleanup.voxelDownsample(previousCloud, voxelSize: 0.018)
                    let sourceSample = ScanCleanup.voxelDownsample(frameCloud, voxelSize: 0.018)
                    var config = ICPConfig()
                    config.maxIterations = 30
                    config.tolerance = 1e-5
                    config.distanceThreshold = 0.14
                    config.sampleSize = 1600
                    if let registered = PointCloudMerger.register(source: sourceSample, target: targetSample, config: config),
                       registered.meanError <= 0.055 {
                        aligned = PointCloudMerger.applyTransform(
                            frameCloud,
                            rotation: registered.transform.rotation,
                            translation: registered.transform.translation
                        )
                        alignmentError = registered.meanError
                        didRegister = true
                    }
                }
                if shouldAlign && !didRegister {
                    record.meanAlignmentError = alignmentError
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.isProcessingFrame = false
                        self.rejectedFrameCount += 1
                        self.frameRecords.append(record)
                        self.status = "Frame \(frameIndex + 1) did not align. Move slower and keep at least half the object in view."
                    }
                    return
                }

                let merged = PointCloud(points: previousCloud.points + aligned.points)
                let reduced = ScanCleanup.voxelDownsample(merged, voxelSize: targetVoxel)
                record.accepted = true
                record.meanAlignmentError = alignmentError

                DispatchQueue.main.async {
                    guard let self else { return }
                    self.cloud = reduced
                    self.mesh = nil
                    self.displayContent = .pointCloud
                    self.frameCount += 1
                    self.lastAlignmentError = alignmentError ?? 0
                    self.frameRecords.append(record)
                    self.cloudRevision += 1
                    self.meshRevision += 1
                    self.cropBox = reduced.bounds.map { ScanCropBox(min: $0.min, max: $0.max) }
                    self.isProcessingFrame = false
                    let delta = aligned.count
                    self.status = didRegister
                        ? "Frame \(self.frameCount) aligned · \(delta) new points · \(reduced.count) total"
                        : "Frame \(self.frameCount) captured · \(reduced.count) points"
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isProcessingFrame = false
                    self.rejectedFrameCount += 1
                    self.frameRecords.append(record)
                    self.status = error.localizedDescription
                }
            }
        }
    }

    func finishScan() {
        guard hasScan, !isProcessingFrame else { return }
        isScanning = false
        step = .cleanup
        status = "Scan stopped. Clean up the cloud, then build or export."
        saveSessionSnapshot()
    }

    func resetScan() {
        isScanning = false
        pendingManualCapture = false
        isProcessingFrame = false
        operationBusy = false
        busyLabel = ""
        cloud = PointCloud(points: [])
        mesh = nil
        frameCount = 0
        rejectedFrameCount = 0
        lastAlignmentError = 0
        frameRecords = []
        cleanupSteps = []
        undoStack = []
        redoStack = []
        canUndo = false
        canRedo = false
        exportedFiles = []
        cropBox = nil
        isCropEditing = false
        currentSessionURL = nil
        sessionPath = ""
        step = .capture
        displayContent = .pointCloud
        exportContent = .pointCloud
        resetExportFormatForContent()
        cloudRevision += 1
        meshRevision += 1
        status = "New scan ready. Start scanning when the Kinect is streaming."
    }

    // MARK: - Saved sessions

    /// Root folder that holds saved scan sessions. Each session is a folder
    /// with `session.json` and `scan-point-cloud.ply`.
    var sessionsDirectoryURL: URL { Self.sessionsRootURL }

    private static var sessionsRootURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Pictures", isDirectory: true)
            .appendingPathComponent("KinectCaptures", isDirectory: true)
    }

    /// Refresh the list of reopenable sessions without blocking the UI. A
    /// session appears only when both its manifest and cloud file exist.
    func refreshSavedSessions() {
        let root = Self.sessionsRootURL
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let fileManager = FileManager.default
            let folders = (try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            let decoder = JSONDecoder()
            var sessions: [SavedScanSession] = []
            for folder in folders {
                let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                guard values?.isDirectory == true else { continue }
                let manifestURL = folder.appendingPathComponent("session.json")
                let cloudURL = folder.appendingPathComponent("scan-point-cloud.ply")
                guard fileManager.fileExists(atPath: cloudURL.path),
                      let manifestData = try? Data(contentsOf: manifestURL),
                      let manifest = try? decoder.decode(ScanProjectManifest.self, from: manifestData) else { continue }
                let modified = values?.contentModificationDate ?? .distantPast
                sessions.append(SavedScanSession(
                    id: folder.path,
                    name: folder.lastPathComponent,
                    url: folder,
                    modified: modified,
                    acceptedFrames: manifest.acceptedFrames,
                    rejectedFrames: manifest.rejectedFrames,
                    pointCount: manifest.pointCount
                ))
            }
            sessions.sort { $0.modified > $1.modified }
            DispatchQueue.main.async {
                self?.savedSessions = sessions
            }
        }
    }

    /// Load a saved session back into the scanner. The restored cloud keeps
    /// its session folder so later cleanup steps save back into the same
    /// session, and the workflow moves to Clean up so the user can continue
    /// without scanning again.
    func openSession(at sessionURL: URL) {
        guard !operationBusy, !isProcessingFrame, !isScanning, !isLoadingSession else { return }
        let folder = sessionURL.standardizedFileURL
        let manifestURL = folder.appendingPathComponent("session.json")
        let cloudURL = folder.appendingPathComponent("scan-point-cloud.ply")
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: manifestURL.path),
              fileManager.fileExists(atPath: cloudURL.path) else {
            status = "Could not open saved scan: choose a session folder that contains session.json and scan-point-cloud.ply."
            return
        }

        isLoadingSession = true
        status = "Opening saved scan \(folder.lastPathComponent)..."
        pipelineQueue.async { [weak self] in
            do {
                let manifestData = try Data(contentsOf: manifestURL)
                let manifest = try JSONDecoder().decode(ScanProjectManifest.self, from: manifestData)
                let loaded = try KinectScanner.shared.loadPointCloud(from: cloudURL)
                guard !loaded.isEmpty else {
                    throw NSError(
                        domain: "macKinectScanner",
                        code: 7101,
                        userInfo: [NSLocalizedDescriptionKey: "This saved session contains no points."]
                    )
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isLoadingSession = false
                    self.pendingManualCapture = false
                    self.cloud = loaded
                    self.mesh = nil
                    self.step = .cleanup
                    self.displayContent = .pointCloud
                    self.colorStyle = .color
                    self.frameCount = manifest.acceptedFrames
                    self.rejectedFrameCount = manifest.rejectedFrames
                    self.generation = manifest.generation
                    self.frameRecords = manifest.frames
                    self.cleanupSteps = manifest.cleanupSteps
                    self.lastAlignmentError = 0
                    self.undoStack = []
                    self.redoStack = []
                    self.canUndo = false
                    self.canRedo = false
                    self.exportedFiles = []
                    self.isCropEditing = false
                    self.cropBox = loaded.bounds.map { ScanCropBox(min: $0.min, max: $0.max) }
                    self.exportContent = .pointCloud
                    self.resetExportFormatForContent()
                    self.currentSessionURL = folder
                    self.sessionPath = folder.path
                    self.cloudRevision += 1
                    self.meshRevision += 1
                    self.status = "Opened \(folder.lastPathComponent) · \(loaded.count.formatted()) points. Continue cleaning, then build a mesh or export."
                    self.refreshSavedSessions()
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isLoadingSession = false
                    self.status = "Could not open saved scan: \(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - Cleanup

    func beginCropEditing() {
        guard let bounds else { return }
        if cropBox == nil {
            cropBox = ScanCropBox(min: bounds.min, max: bounds.max)
        }
        isCropEditing = true
        status = "Adjust the crop box, then apply the crop."
    }

    func cancelCropEditing() {
        isCropEditing = false
        cropBox = bounds.map { ScanCropBox(min: $0.min, max: $0.max) }
    }

    func applyCrop() {
        guard !operationBusy, !isProcessingFrame, let cropBox else { return }
        isCropEditing = false
        let box = cropBox
        runCleanup(label: "Crop box") { cloud in
            ScanCleanup.crop(cloud, min: box.lower, max: box.upper)
        }
    }

    func downsample() {
        let voxel = max(1.0, targetVoxelMM) / 1000.0
        runCleanup(label: "Downsample") { cloud in
            ScanCleanup.voxelDownsample(cloud, voxelSize: voxel)
        }
    }

    func removeOutliers() {
        let radius = max(5.0, outlierRadiusMM) / 1000.0
        let neighbors = max(2, minNeighbors)
        runCleanup(label: "Remove isolated points") { cloud in
            ScanCleanup.removeOutliers(cloud, radius: radius, minNeighbors: neighbors)
        }
    }

    func keepLargestPart() {
        let voxel = max(4.0, clusterVoxelMM) / 1000.0
        runCleanup(label: "Keep largest part") { cloud in
            ScanCleanup.keepLargestComponent(cloud, voxelSize: voxel).cloud
        }
    }

    func removeFloor() {
        let threshold = max(3.0, planeThresholdMM) / 1000.0
        runCleanup(label: "Remove floor") { cloud in
            ScanCleanup.removeDominantPlane(cloud, threshold: threshold).cloud
        }
    }

    private func runCleanup(label: String, transform: @escaping (PointCloud) -> PointCloud) {
        guard hasScan, !operationBusy, !isProcessingFrame else { return }
        let before = cloud
        operationBusy = true
        busyLabel = label
        status = "\(label)..."
        pipelineQueue.async { [weak self] in
            let after = transform(before)
            DispatchQueue.main.async {
                guard let self else { return }
                self.operationBusy = false
                self.busyLabel = ""
                guard !after.isEmpty, after.count != before.count else {
                    self.status = after.isEmpty ? "\(label) would remove every point. Nothing changed." : "\(label): no points were removed."
                    return
                }
                self.pushUndo(before)
                self.applyCleanCloud(after)
                self.cleanupSteps.append(label)
                self.status = "\(label): \(before.count - after.count) points removed · \(after.count) remain."
                self.saveSessionSnapshot()
            }
        }
    }

    private func applyCleanCloud(_ newCloud: PointCloud) {
        cloud = newCloud
        mesh = nil
        displayContent = .pointCloud
        cropBox = newCloud.bounds.map { ScanCropBox(min: $0.min, max: $0.max) }
        cloudRevision += 1
        meshRevision += 1
    }

    private func pushUndo(_ snapshot: PointCloud) {
        undoStack.append(snapshot)
        if undoStack.count > historyLimit {
            undoStack.removeFirst(undoStack.count - historyLimit)
        }
        redoStack.removeAll()
        canUndo = true
        canRedo = false
    }

    func undo() {
        guard !operationBusy, !isProcessingFrame, let previous = undoStack.popLast() else { return }
        redoStack.append(cloud)
        applyCleanCloud(previous)
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        status = "Undid the last cleanup step."
        saveSessionSnapshot()
    }

    func redo() {
        guard !operationBusy, !isProcessingFrame, let next = redoStack.popLast() else { return }
        undoStack.append(cloud)
        applyCleanCloud(next)
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        status = "Redid the cleanup step."
        saveSessionSnapshot()
    }

    // MARK: - Mesh

    func buildMesh() {
        guard hasScan, !operationBusy, !isProcessingFrame else { return }
        let source = cloud
        let resolution = max(2.0, meshResolutionMM) / 1000.0
        operationBusy = true
        busyLabel = "Build mesh"
        status = "Building surface mesh..."
        pipelineQueue.async { [weak self] in
            let built = ScanMeshBuilder.build(from: source, voxelSize: resolution, maxResolution: 104)
            DispatchQueue.main.async {
                guard let self else { return }
                self.operationBusy = false
                self.busyLabel = ""
                if let built {
                    self.mesh = built
                    self.displayContent = .mesh
                    self.exportContent = .mesh
                    self.resetExportFormatForContent()
                    self.meshRevision += 1
                    self.status = "Mesh built: \(built.vertices.count) vertices, \(built.triangleCount) triangles."
                } else {
                    self.status = "Mesh could not be built from this cloud. Clean up outliers or capture more views."
                }
            }
        }
    }

    func smoothMesh() {
        guard let current = mesh, !current.isEmpty, !operationBusy else { return }
        let iterations = max(1, min(meshSmoothIterations, 6))
        operationBusy = true
        busyLabel = "Smooth mesh"
        status = "Smoothing mesh..."
        pipelineQueue.async { [weak self] in
            let smoothed = ScanMeshBuilder.smooth(current, iterations: iterations, strength: 0.35)
            DispatchQueue.main.async {
                guard let self else { return }
                self.operationBusy = false
                self.busyLabel = ""
                self.mesh = smoothed
                self.meshRevision += 1
                self.status = "Mesh smoothed (\(iterations) \(iterations == 1 ? "pass" : "passes"))."
            }
        }
    }

    func clearMesh() {
        mesh = nil
        displayContent = .pointCloud
        exportContent = .pointCloud
        resetExportFormatForContent()
        meshRevision += 1
        status = "Mesh cleared. The point cloud is unchanged."
    }

    // MARK: - Export

    func suggestedExportFilename() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = "mackinect-\(exportContent == .mesh ? "mesh" : "cloud")-\(formatter.string(from: Date()))"
        return "\(base).\(exportFormat.fileExtension)"
    }

    func export(to url: URL) {
        guard !operationBusy, !isProcessingFrame else { return }
        let cloudSnapshot = cloud
        let meshSnapshot = mesh
        let content = exportContent
        let format = exportFormat
        let unit = exportUnit
        let color = includeColor
        guard (content == .pointCloud && !cloudSnapshot.isEmpty) || (content == .mesh && meshSnapshot?.isEmpty == false) else {
            status = content == .mesh ? "Build a mesh before exporting." : "Capture a scan before exporting."
            return
        }
        operationBusy = true
        busyLabel = "Export"
        status = "Exporting \(format.title)..."
        pipelineQueue.async { [weak self] in
            do {
                try ScanExporter.write(
                    cloud: cloudSnapshot,
                    mesh: meshSnapshot,
                    content: content,
                    format: format,
                    unit: unit,
                    includeColor: color,
                    to: url
                )
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.operationBusy = false
                    self.busyLabel = ""
                    if !self.exportedFiles.contains(url) {
                        self.exportedFiles.insert(url, at: 0)
                    }
                    self.status = "Exported \(url.lastPathComponent)."
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.operationBusy = false
                    self.busyLabel = ""
                    self.status = "Export failed: \(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - Session storage

    private func beginSessionIfNeeded() {
        guard currentSessionURL == nil else { return }
        let root = Self.sessionsRootURL
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        var directory = root.appendingPathComponent("scan-\(formatter.string(from: Date()))", isDirectory: true)
        if FileManager.default.fileExists(atPath: directory.path) {
            directory = root.appendingPathComponent(
                "scan-\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(6).lowercased())",
                isDirectory: true
            )
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            currentSessionURL = directory
            sessionPath = directory.path
        } catch {
            sessionPath = ""
        }
    }

    /// Write the current cloud and manifest to the active session folder.
    /// Called when capture finishes and after every cleanup change so a
    /// reopened scan keeps the cleanup progress made in an earlier run.
    private func saveSessionSnapshot() {
        guard let sessionURL = currentSessionURL else { return }
        let cloudSnapshot = cloud
        guard !cloudSnapshot.isEmpty else { return }
        let meshTriangles = mesh?.triangleCount ?? 0
        let boundsValues: [Float]? = cloudSnapshot.bounds.map { b in
            [b.size.x, b.size.y, b.size.z]
        }
        let manifest = ScanProjectManifest(
            app: "macKinect 3D Scanner",
            createdAt: Self.isoTimestamp(),
            generation: generation,
            acceptedFrames: frameCount,
            rejectedFrames: rejectedFrameCount,
            pointCount: cloudSnapshot.count,
            triangleCount: meshTriangles,
            boundsMillimeters: boundsValues,
            cleanupSteps: cleanupSteps,
            frames: frameRecords
        )
        pipelineQueue.async { [weak self] in
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(manifest)
                try data.write(to: sessionURL.appendingPathComponent("session.json"), options: .atomic)
                let cloudURL = sessionURL.appendingPathComponent("scan-point-cloud.ply")
                try ScanExporter.write(
                    cloud: cloudSnapshot,
                    mesh: nil,
                    content: .pointCloud,
                    format: .plyBinary,
                    unit: .meters,
                    includeColor: true,
                    to: cloudURL
                )
                DispatchQueue.main.async {
                    guard let self else { return }
                    if self.status.hasPrefix("Scan stopped.") {
                        self.status = "Scan saved to \(sessionURL.lastPathComponent). Clean up, then build or export."
                    }
                    self.refreshSavedSessions()
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.status = "Scan is in memory, but the session file could not be saved: \(error.localizedDescription)"
                }
            }
        }
    }

    private static func isoTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        return formatter.string(from: Date())
    }
}
