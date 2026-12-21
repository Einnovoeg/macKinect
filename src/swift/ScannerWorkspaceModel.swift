import Foundation
import Combine
import simd
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// UserDefaults keys shared by the scanner model and ContentView so launch
/// can restore the previous workspace, scanner step and active session.
enum AppPersistenceKeys {
    static let workspace = "macKinect.workspace"
    static let scannerStep = "macKinect.scannerStep"
    static let activeScanSessionPath = "macKinect.activeScanSessionPath"
}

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
    var thumbnailFile: String?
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
    let meshFile: String?
    let boundsMillimeters: [Float]?
    let cleanupSteps: [String]
    let frames: [ScanFrameRecord]
}

/// Preview image for one accepted scan view. The URL points to a small JPEG
/// stored beside the session manifest so saved scans can show their views.
struct ScanViewThumbnail: Identifiable, Equatable {
    let id: String
    let viewNumber: Int
    let url: URL
    let pointCount: Int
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
    let viewThumbnails: [ScanViewThumbnail]
}

final class ScannerWorkspaceModel: ObservableObject {
    @Published var cloud = PointCloud(points: [])
    @Published var mesh: ScanMesh?
    @Published var step: ScannerStep = .capture {
        didSet {
            guard step != oldValue else { return }
            persistStep(step)
        }
    }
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
    @Published var viewThumbnails: [ScanViewThumbnail] = []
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
    private var didAttemptLaunchRestore = false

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
        // Capture the folder on the main thread so the pipeline can save the
        // accepted view's thumbnail without racing session changes.
        let sessionFolder = currentSessionURL

        pipelineQueue.async { [weak self] in
            var record = ScanFrameRecord(
                index: frameIndex,
                accepted: false,
                pointCount: 0,
                meanAlignmentError: nil,
                thumbnailFile: nil,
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

                // Save one compact preview for each accepted view. The file
                // lives in the session folder so the manifest can point to it
                // after the app quits and the session is reopened.
                if let sessionFolder {
                    let relativePath = "views/view-\(String(format: "%03d", frameIndex + 1)).jpg"
                    let thumbnailURL = sessionFolder.appendingPathComponent(relativePath)
                    if Self.writeViewThumbnail(snapshot: snapshot, to: thumbnailURL) {
                        record.thumbnailFile = relativePath
                    }
                }

                DispatchQueue.main.async {
                    guard let self else { return }
                    self.cloud = reduced
                    self.mesh = nil
                    self.displayContent = .pointCloud
                    self.frameCount += 1
                    self.lastAlignmentError = alignmentError ?? 0
                    self.frameRecords.append(record)
                    if let relativePath = record.thumbnailFile, let sessionFolder {
                        let acceptedCount = self.frameRecords.reduce(0) { $0 + ($1.accepted ? 1 : 0) }
                        self.viewThumbnails.append(
                            ScanViewThumbnail(
                                id: "\(sessionFolder.lastPathComponent)-\(record.index)",
                                viewNumber: acceptedCount,
                                url: sessionFolder.appendingPathComponent(relativePath),
                                pointCount: record.pointCount
                            )
                        )
                    }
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
        guard !isLoadingSession, !operationBusy, !isProcessingFrame else { return }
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
        viewThumbnails = []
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
        clearActiveSessionPersistence()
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
                    pointCount: manifest.pointCount,
                    viewThumbnails: Self.viewThumbnails(from: manifest.frames, sessionFolder: folder)
                ))
            }
            sessions.sort { $0.modified > $1.modified }
            DispatchQueue.main.async {
                self?.savedSessions = sessions
            }
        }
    }

    /// Reopen the last saved scan once on launch and restore the scanner step
    /// that was active when the app quit. Missing or unreadable sessions fall
    /// back to an empty Capture step instead of leaving a broken workspace.
    func restoreActiveSessionIfNeeded() {
        guard !didAttemptLaunchRestore else { return }
        didAttemptLaunchRestore = true
        let defaults = UserDefaults.standard
        guard let savedPath = defaults.string(forKey: AppPersistenceKeys.activeScanSessionPath),
              !savedPath.isEmpty else {
            resetScannerStepToCapture()
            return
        }
        let folder = URL(fileURLWithPath: savedPath).standardizedFileURL
        let fileManager = FileManager.default
        let manifestURL = folder.appendingPathComponent("session.json")
        let cloudURL = folder.appendingPathComponent("scan-point-cloud.ply")
        guard fileManager.fileExists(atPath: manifestURL.path),
              fileManager.fileExists(atPath: cloudURL.path) else {
            clearActiveSessionPersistence()
            resetScannerStepToCapture()
            return
        }
        let restoredStep = defaults.string(forKey: AppPersistenceKeys.scannerStep)
            .flatMap { ScannerStep(rawValue: $0) } ?? .capture
        openSession(at: folder, restoredStep: restoredStep, clearActiveOnFailure: true)
    }

    /// Load a saved session back into the scanner. The restored cloud keeps
    /// its session folder so later cleanup steps save back into the same
    /// session. Manual opens move to Clean up; launch restore can pass the
    /// saved step so Capture or Export is restored as well.
    func openSession(
        at sessionURL: URL,
        restoredStep: ScannerStep? = nil,
        clearActiveOnFailure: Bool = false
    ) {
        guard !operationBusy, !isProcessingFrame, !isScanning, !isLoadingSession else { return }
        let folder = sessionURL.standardizedFileURL
        let manifestURL = folder.appendingPathComponent("session.json")
        let cloudURL = folder.appendingPathComponent("scan-point-cloud.ply")
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: manifestURL.path),
              fileManager.fileExists(atPath: cloudURL.path) else {
            if clearActiveOnFailure {
                clearActiveSessionPersistence()
                resetScannerStepToCapture()
            }
            status = "Could not open saved scan: choose a session folder that contains session.json and scan-point-cloud.ply."
            return
        }

        let targetStep = restoredStep ?? .cleanup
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
                // Restore a saved mesh when present. A missing or damaged mesh
                // file is non-fatal: the cloud still opens without a mesh.
                var meshToRestore: ScanMesh? = nil
                if let meshFile = manifest.meshFile,
                   let meshURL = Self.resolvedSessionFileURL(meshFile, in: folder),
                   let loadedMesh = try? ScanMesh.loadSessionFile(from: meshURL),
                   !loadedMesh.isEmpty {
                    meshToRestore = loadedMesh
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isLoadingSession = false
                    self.pendingManualCapture = false
                    self.cloud = loaded
                    self.mesh = meshToRestore
                    self.step = targetStep
                    self.displayContent = meshToRestore == nil ? .pointCloud : .mesh
                    self.colorStyle = .color
                    self.frameCount = manifest.acceptedFrames
                    self.rejectedFrameCount = manifest.rejectedFrames
                    self.generation = manifest.generation
                    self.frameRecords = manifest.frames
                    self.cleanupSteps = manifest.cleanupSteps
                    self.viewThumbnails = Self.viewThumbnails(from: manifest.frames, sessionFolder: folder)
                    self.lastAlignmentError = 0
                    self.undoStack = []
                    self.redoStack = []
                    self.canUndo = false
                    self.canRedo = false
                    self.exportedFiles = []
                    self.isCropEditing = false
                    self.cropBox = loaded.bounds.map { ScanCropBox(min: $0.min, max: $0.max) }
                    self.exportContent = meshToRestore == nil ? .pointCloud : .mesh
                    self.resetExportFormatForContent()
                    self.currentSessionURL = folder
                    self.sessionPath = folder.path
                    self.persistActiveSession(path: folder.path)
                    self.persistStep(targetStep)
                    self.cloudRevision += 1
                    self.meshRevision += 1
                    let meshStatus = meshToRestore.map { " · mesh \($0.triangleCount.formatted()) triangles" } ?? ""
                    self.status = "Opened \(folder.lastPathComponent) · \(loaded.count.formatted()) points\(meshStatus). Continue cleaning, then build a mesh or export."
                    self.refreshSavedSessions()
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isLoadingSession = false
                    if clearActiveOnFailure {
                        self.clearActiveSessionPersistence()
                        self.resetScannerStepToCapture()
                    }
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
                    // Persist the built mesh and updated manifest so reopening
                    // the session restores it without another build.
                    self.saveSessionSnapshot()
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
                self.saveSessionSnapshot()
            }
        }
    }

    func clearMesh() {
        guard !operationBusy, !isProcessingFrame else { return }
        mesh = nil
        displayContent = .pointCloud
        exportContent = .pointCloud
        resetExportFormatForContent()
        meshRevision += 1
        status = "Mesh cleared. The point cloud is unchanged."
        saveSessionSnapshot()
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
        let savedMesh: ScanMesh? = (mesh?.isEmpty == false) ? mesh : nil
        let meshTriangles = savedMesh?.triangleCount ?? 0
        let meshFile = savedMesh == nil ? nil : ScanMesh.sessionFileName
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
            meshFile: meshFile,
            boundsMillimeters: boundsValues,
            cleanupSteps: cleanupSteps,
            frames: frameRecords
        )
        pipelineQueue.async { [weak self] in
            do {
                let sessionMeshURL = sessionURL.appendingPathComponent(ScanMesh.sessionFileName)
                if let savedMesh {
                    try savedMesh.writeSessionFile(to: sessionMeshURL)
                } else {
                    // Removing a stale mesh file keeps the session consistent
                    // after a cleanup change or Clear mesh.
                    try? FileManager.default.removeItem(at: sessionMeshURL)
                }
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
                    // Ignore a late save from a session the user already reset
                    // or replaced. Refresh the list because the folder exists.
                    if self.currentSessionURL?.standardizedFileURL == sessionURL.standardizedFileURL {
                        // Mark this session as active only after its manifest
                        // and cloud exist on disk, so the next launch can reopen it.
                        self.persistActiveSession(path: sessionURL.path)
                        if self.status.hasPrefix("Scan stopped.") {
                            self.status = "Scan saved to \(sessionURL.lastPathComponent). Clean up, then build or export."
                        }
                    }
                    self.refreshSavedSessions()
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard self.currentSessionURL?.standardizedFileURL == sessionURL.standardizedFileURL else { return }
                    self.status = "Scan is in memory, but the session file could not be saved: \(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - Launch persistence

    /// Reset the scanner to Capture after a missing or unreadable active
    /// session. Persist even when the in-memory step already is Capture so the
    /// saved step cannot stay stale from the previous run.
    private func resetScannerStepToCapture() {
        if step != .capture {
            step = .capture
        } else {
            persistStep(.capture)
        }
    }

    private func persistActiveSession(path: String) {
        UserDefaults.standard.set(path, forKey: AppPersistenceKeys.activeScanSessionPath)
    }

    private func clearActiveSessionPersistence() {
        UserDefaults.standard.removeObject(forKey: AppPersistenceKeys.activeScanSessionPath)
    }

    private func persistStep(_ step: ScannerStep) {
        UserDefaults.standard.set(step.rawValue, forKey: AppPersistenceKeys.scannerStep)
    }

    // MARK: - View thumbnails

    /// Build the ordered list of accepted-view previews for a session. Older
    /// manifests have no `thumbnailFile` entries and simply return an empty
    /// list, so previously saved scans stay readable.
    private static func viewThumbnails(from frames: [ScanFrameRecord], sessionFolder: URL) -> [ScanViewThumbnail] {
        var thumbnails: [ScanViewThumbnail] = []
        var acceptedNumber = 0
        for frame in frames where frame.accepted {
            acceptedNumber += 1
            guard let relativePath = frame.thumbnailFile,
                  let url = resolvedSessionFileURL(relativePath, in: sessionFolder) else { continue }
            thumbnails.append(ScanViewThumbnail(
                id: "\(sessionFolder.lastPathComponent)-\(frame.index)",
                viewNumber: acceptedNumber,
                url: url,
                pointCount: frame.pointCount
            ))
        }
        return thumbnails
    }

    /// Resolve a stored relative session file path (thumbnail or mesh) and
    /// reject paths that escape the session folder.
    private static func resolvedSessionFileURL(_ relativePath: String, in folder: URL) -> URL? {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/") else { return nil }
        let root = folder.standardizedFileURL.path
        let url = folder.appendingPathComponent(relativePath).standardizedFileURL
        guard url.path.hasPrefix(root + "/"),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Write a compact JPEG preview for one accepted scan view. Color frames
    /// are preferred, with infrared and depth previews as fallbacks when a
    /// sensor produces no color buffer.
    private static func writeViewThumbnail(snapshot: KinectFrameSnapshot, to url: URL) -> Bool {
        let source: CGImage?
        if let rgb = snapshot.rgb.rgbCGImage(width: snapshot.width, height: snapshot.height) {
            source = rgb
        } else if let ir = snapshot.ir.grayCGImage(width: snapshot.width, height: snapshot.height) {
            source = ir
        } else {
            source = snapshot.depth.depthCGImage(width: snapshot.width, height: snapshot.height)
        }
        guard let source else { return false }

        let maxWidth = 192.0
        let scale = min(1.0, maxWidth / Double(max(source.width, 1)))
        let targetWidth = max(1, Int((Double(source.width) * scale).rounded()))
        let targetHeight = max(1, Int((Double(source.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return false }
        context.interpolationQuality = .medium
        context.draw(source, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        guard let thumbnail = context.makeImage() else { return false }

        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            guard let destination = CGImageDestinationCreateWithURL(
                url as CFURL,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else { return false }
            let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.82]
            CGImageDestinationAddImage(destination, thumbnail, options as CFDictionary)
            return CGImageDestinationFinalize(destination)
        } catch {
            return false
        }
    }

    private static func isoTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        return formatter.string(from: Date())
    }
}
