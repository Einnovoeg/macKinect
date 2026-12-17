import Foundation
import Darwin

private enum BackendChoice {
    case auto
    case v1
    case v2
}

private struct CliOptions {
    var runGui = true
    var showHelp = false
    var showVersion = false
    var listDevices = false
    var showDoctor = false
    var runPreview = false
    var showIntegrationStatus = false
    var installIntegration = false
    var launchObsVirtualCamera = false
    var previewSeconds = 5
    var backend: BackendChoice = .auto
}

private func eprintln(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

private func printUsage(program: String) {
    print("""
Usage: \(program) [options]

Options:
  --gui               Run the graphical interface (default)
  --list              List connected devices
  --doctor            Print macOS, app, signing, backend, plugin and device state with serials and personal paths hidden
  --preview [sec]     Run a CLI preview for N seconds
  --version           Print the app version
  --integration-status  Show system camera/microphone integration status
  --install-integration Install bundled system integration components
  --launch-obs-virtualcam Launch OBS with the macKinect Syphon scene and Virtual Camera
  --backend [v1|v2]   Force a specific backend
  --help, -h          Show this help
""")
}

private func currentAppVersion() -> String {
    let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    let bundleVersion = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? shortVersion
    if bundleVersion == shortVersion {
        return shortVersion
    }
    return "\(shortVersion) (\(bundleVersion))"
}

private func parsePositiveInt(_ text: String) -> Int? {
    guard let parsed = Int(text), parsed > 0 else { return nil }
    return parsed
}

private func parseBackendChoice(_ raw: String) -> BackendChoice? {
    switch raw {
    case "auto": return .auto
    case "v1": return .v1
    case "v2": return .v2
    default: return nil
    }
}

private func parseOptions(arguments: [String]) -> CliOptions? {
    var options = CliOptions()
    var i = 0

    while i < arguments.count {
        let arg = arguments[i]

        if arg == "--help" || arg == "-h" {
            options.showHelp = true
            options.runGui = false
            i += 1
            continue
        }

        if arg == "--version" {
            options.showVersion = true
            options.runGui = false
            i += 1
            continue
        }

        if arg == "--gui" {
            options.runGui = true
            i += 1
            continue
        }

        if arg == "--list" {
            options.listDevices = true
            options.runGui = false
            i += 1
            continue
        }

        if arg == "--doctor" {
            options.showDoctor = true
            options.runGui = false
            i += 1
            continue
        }

        if arg == "--integration-status" {
            options.showIntegrationStatus = true
            options.runGui = false
            i += 1
            continue
        }

        if arg == "--install-integration" {
            options.installIntegration = true
            options.showIntegrationStatus = true
            options.runGui = false
            i += 1
            continue
        }

        if arg == "--launch-obs-virtualcam" {
            options.launchObsVirtualCamera = true
            options.showIntegrationStatus = true
            options.runGui = false
            i += 1
            continue
        }

        if arg == "--preview" {
            options.runPreview = true
            options.runGui = false
            if i + 1 < arguments.count, !arguments[i + 1].hasPrefix("-") {
                guard let secs = parsePositiveInt(arguments[i + 1]) else {
                    eprintln("Invalid preview seconds: \(arguments[i + 1])")
                    return nil
                }
                options.previewSeconds = secs
                i += 2
                continue
            }
            i += 1
            continue
        }

        if arg.hasPrefix("--preview=") {
            options.runPreview = true
            options.runGui = false
            let value = String(arg.dropFirst("--preview=".count))
            guard let secs = parsePositiveInt(value) else {
                eprintln("Invalid preview seconds: \(arg)")
                return nil
            }
            options.previewSeconds = secs
            i += 1
            continue
        }

        if arg == "--backend" {
            guard i + 1 < arguments.count else {
                eprintln("--backend expects one value: auto, v1, or v2")
                return nil
            }
            guard let choice = parseBackendChoice(arguments[i + 1]) else {
                eprintln("Invalid backend value: \(arguments[i + 1])")
                return nil
            }
            options.backend = choice
            i += 2
            continue
        }

        // Unknown flags are ignored for GUI launches to preserve app behavior.
        i += 1
    }

    return options
}

private func generationMatches(choice: BackendChoice, generation: Int) -> Bool {
    switch choice {
    case .auto:
        return true
    case .v1:
        return generation == 1
    case .v2:
        return generation == 2
    }
}

private func generationLabel(_ generation: Int) -> String {
    generation == 2 ? "Kinect v2" : "Kinect v1"
}

private func printIntegrationStatus(manager: KinectManager) {
    print("Integration:")
    print("  publish requested: \(manager.publishToSystem)")
    print("  camera extension bundled: \(manager.systemCameraExtensionAvailable)")
    print("  camera extension installed: \(manager.systemCameraExtensionInstalled)")
    print("  camera extension active: \(manager.systemCameraExtensionActive)")
    print("  legacy camera DAL: unsupported (removed)")
    print("  audio HAL installed: \(manager.systemAudioHalInstalled)")
    print("  microphone mode: \(manager.systemMicMode.title)")
    print("  camera published: \(manager.systemCameraPublished ? manager.systemPublishedCameraName : "no")")
    print("  microphone published: \(manager.systemMicPublished ? manager.systemPublishedMicName : "no")")
    print("  obs installed: \(manager.obsInstalled)")
    print("  obs-kinect plugin installed: \(manager.obsKinectPluginInstalled)")
    print("  obs virtual camera published: \(manager.obsVirtualCameraPublished ? manager.obsVirtualCameraName : "no")")
    print("  note: \(manager.systemPublishNote)")
    print("  obs note: \(manager.obsIntegrationNote)")
    if !manager.systemIntegrationInstallResult.isEmpty {
        print("  install result: \(manager.systemIntegrationInstallResult)")
    }
}

/// Removes the current user's home path and any other /Users/<name> path from
/// doctor output so reports do not leak local account names.
private func redactPersonalPaths(_ text: String) -> String {
    guard !text.isEmpty else { return text }
    var result = text
    let home = NSHomeDirectory()
    if !home.isEmpty {
        result = result.replacingOccurrences(of: home, with: "~")
    }
    if let regex = try? NSRegularExpression(pattern: "/Users/[^/\\s]+") {
        let range = NSRange(result.startIndex..., in: result)
        result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "~")
    }
    return result
}

private func printDoctorReport() {
    let manager = KinectManager()
    manager.refreshDevices()
    manager.refreshSystemIntegrationStatus()

    let bridge = KinectBridge.sharedInstance()
    let signing = manager.doctorSigningSummary()
    let backend = bridge.backendDiagnostics()

    #if arch(arm64)
    let architecture = "arm64"
    #elseif arch(x86_64)
    let architecture = "x86_64"
    #else
    let architecture = "unknown"
    #endif

    print("macKinect Doctor")
    print("macOS:")
    print("  version: \(redactPersonalPaths(ProcessInfo.processInfo.operatingSystemVersionString))")
    print("  architecture: \(architecture)")
    print("App:")
    print("  version: \(currentAppVersion())")
    print("  bundle id: \(Bundle.main.bundleIdentifier ?? "unknown")")
    print("Signing:")
    print("  app: \(signing["app"] ?? "unknown")")
    print("  app team identifier: \(signing["app_team"] ?? "missing")")
    print("  camera extension: \(signing["camera_extension"] ?? "unknown")")
    print("  camera extension team identifier: \(signing["camera_extension_team"] ?? "missing")")
    print("  camera extension activation: \(signing["camera_extension_activation"] ?? "unknown")")
    print("  audio HAL: \(signing["audio_hal"] ?? "unknown")")
    print("  audio HAL team identifier: \(signing["audio_hal_team"] ?? "missing")")
    print("Backend:")
    for (key, label) in [("v1", "Kinect v1"), ("v2", "Kinect v2")] {
        let entry = backend[key] as? [String: Any]
        let compiled = (entry?["compiled"] as? Bool) ?? false
        let ready = (entry?["ready"] as? Bool) ?? false
        let detail = redactPersonalPaths((entry?["detail"] as? String) ?? "not available")
        print("  \(label): compiled=\(compiled ? "yes" : "no") ready=\(ready ? "yes" : "no") detail=\(detail)")
    }

    let fileManager = FileManager.default
    let bundledHal = Bundle.main.builtInPlugInsPath.map {
        fileManager.fileExists(atPath: ($0 as NSString).appendingPathComponent("HAL/KinectAudioHAL.driver"))
    } ?? false
    let systemHal = fileManager.fileExists(atPath: "/Library/Audio/Plug-Ins/HAL/KinectAudioHAL.driver")
    let userHal = fileManager.fileExists(atPath: NSHomeDirectory() + "/Library/Audio/Plug-Ins/HAL/KinectAudioHAL.driver")
    let halDomain = systemHal ? "system" : (userHal ? "user" : "none")

    print("Plugins:")
    print("  audio HAL: bundled=\(bundledHal ? "yes" : "no") installed=\(halDomain) published=\(manager.systemMicPublished ? "yes" : "no")")
    print("  camera extension: bundled=\(manager.systemCameraExtensionAvailable ? "yes" : "no") installed=\(manager.systemCameraExtensionInstalled ? "yes" : "no") active=\(manager.systemCameraExtensionActive ? "yes" : "no") awaiting approval=\(manager.systemCameraExtensionAwaitingApproval ? "yes" : "no") published=\(manager.systemCameraPublished ? "yes" : "no")")
    print("  legacy camera DAL: unsupported (removed)")
    print("  OBS: installed=\(manager.obsInstalled ? "yes" : "no") plugin=\(manager.obsKinectPluginInstalled ? "yes" : "no") virtual camera=\(manager.obsVirtualCameraPublished ? "yes" : "no")")

    print("Devices:")
    let v1Devices = manager.devices.filter { $0.generation == 1 }
    let v2Devices = manager.devices.filter { $0.generation == 2 }
    print("  Kinect v1: \(v1Devices.count) device(s)")
    for index in v1Devices.indices {
        print("    - Kinect v1 #\(index + 1) (serial hidden)")
    }
    print("  Kinect v2: \(v2Devices.count) device(s)")
    for index in v2Devices.indices {
        print("    - Kinect v2 #\(index + 1) (serial hidden)")
    }
}

private func waitFor(timeout seconds: TimeInterval, until condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() {
            return true
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }
    return condition()
}

private func runCli(options: CliOptions) -> Int32 {
    if options.showVersion {
        print(currentAppVersion())
        return 0
    }

    if options.showDoctor {
        printDoctorReport()
        return 0
    }

    if options.showIntegrationStatus || options.installIntegration {
        let manager = KinectManager()
        manager.refreshSystemIntegrationStatus()

        if options.installIntegration {
            manager.installSystemIntegration()
            let finished = waitFor(timeout: 600) {
                !manager.systemIntegrationInstallInProgress
            }
            if !finished {
                eprintln("Timed out waiting for integration install to finish.")
                return 1
            }
            manager.refreshSystemIntegrationStatus()
        }

        if options.launchObsVirtualCamera {
            manager.launchOBSVirtualCamera()
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            manager.refreshSystemIntegrationStatus()
        }

        printIntegrationStatus(manager: manager)

        if options.installIntegration {
            let result = manager.systemIntegrationInstallResult.lowercased()
            if result.contains("failed") || result.contains("canceled") || result.contains("cancelled") {
                return 1
            }
        }
        return 0
    }

    let bridge = KinectBridge.sharedInstance()
    let allDevices = bridge.discoverDevices()
    let devices = allDevices.filter { entry in
        guard let generation = coerceInt(entry["generation"]) else { return false }
        return generationMatches(choice: options.backend, generation: generation)
    }

    if options.listDevices || options.runPreview {
        if devices.isEmpty {
            print("No matching Kinect devices found.")
        } else {
            print("Devices:")
            for entry in devices {
                let generation = coerceInt(entry["generation"]) ?? 1
                let serial = (entry["serial"] as? String) ?? ""
                let name = (entry["name"] as? String) ?? generationLabel(generation)
                print("  - \(name) (\(generationLabel(generation))) serial: \(serial)")
            }
        }
    }

    if options.runPreview {
        guard let first = devices.first else {
            eprintln("No device available for preview.")
            return 1
        }
        guard let generation = coerceInt(first["generation"]),
              let serial = first["serial"] as? String else {
            eprintln("Selected device info is invalid.")
            return 1
        }

        guard bridge.openDevice(withGeneration: generation, serial: serial) else {
            let err = bridge.lastError()
            eprintln("Failed to open device for preview. \(err)")
            return 1
        }

        bridge.setStreamType(0)
        bridge.startStream()

        let end = Date().addingTimeInterval(TimeInterval(options.previewSeconds))
        var colorFrames = 0
        var depthFrames = 0
        var irFrames = 0

        while Date() < end {
            if let frame = bridge.pollFrame() {
                if frame.rgbData.count > 0 { colorFrames += 1 }
                if frame.depthData.count > 0 { depthFrames += 1 }
                if frame.irData.count > 0 { irFrames += 1 }
            }
            usleep(10_000)
        }

        bridge.stopStream()
        print("Preview finished:")
        print("  color frames: \(colorFrames)")
        print("  depth frames: \(depthFrames)")
        print("  infrared frames: \(irFrames)")
    }

    return 0
}

private func resolveLaunchMode() -> Int32? {
    let program = (CommandLine.arguments.first as NSString?)?.lastPathComponent ?? "macKinect"
    let args = Array(CommandLine.arguments.dropFirst())
    guard let options = parseOptions(arguments: args) else {
        printUsage(program: program)
        return 2
    }

    if options.showHelp {
        printUsage(program: program)
        return 0
    }

    if !options.runGui {
        return runCli(options: options)
    }

    return nil
}

@main
enum KinectEntrypoint {
    static func main() {
        if let exitCode = resolveLaunchMode() {
            Darwin.exit(exitCode)
        }
        KinectAppUI.main()
    }
}
