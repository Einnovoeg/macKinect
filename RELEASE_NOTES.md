# Release Notes

## macKinect 2.5.1

Release date: 2026-12-21

### Fixes

- Re-enabled Kinect v1 tilt motor and status LED controls. The backend claims the motor subdevice again and reports motor and LED support to the UI.

### Verification summary

- CMake build and CLI smoke checks pass.
- Packaged ZIP, DMG and SHA256 checksum assets are attached to this release; verify them in the downloads folder with `shasum -a 256 -c`.

---

## macKinect 2.5.0

Release date: 2026-12-21

### UI and 3D Scanner revamp

- New native sidebar with six focused workspaces: Live, Capture, 3D Scanner, Tracking, Camera & Device and System. Shared adaptive surfaces, semantic status items, device toolbar and a global status bar make the app feel like one tool.
- New dedicated 3D Scanner workspace with Capture, Clean up and Export steps. It includes a Metal 3D viewport with orbit, pan, zoom, fit, floor grid, crop box overlay, measurement strip, and Points/Mesh views with Color, Clay and Height styles.
- Full scanning pipeline: depth-aligned color and undistorted scan buffers for Kinect v1 and v2, automatic ICP frame alignment, cleanup tools (downsample, remove outliers, remove floor, keep largest part, crop box), undo/redo, surface-nets meshing, mesh smoothing, and export to PLY binary/ASCII, OBJ, STL binary and XYZ in meters, millimeters or centimeters.
- Live scan sessions save a manifest, aligned frame records and a point-cloud snapshot under `Pictures/KinectCaptures`.
- Saved scan sessions can be reopened from the 3D Scanner. Choose **Open scan…** or pick a session under **Saved scans** to restore its cloud and cleanup history and continue cleaning, meshing and exporting without scanning again. Cleanup changes save back to the session folder.
- The Capture workspace now has a real live viewfinder with RGB, infrared and depth selection, optional composition guides, status badges, still and video controls, a capture summary and a last-capture preview.
- The 3D Scanner Capture step shows a live Color or Depth viewfinder before scanning and a live picture-in-picture sensor inset beside the 3D cloud while scanning. Added a Quick start checklist, clickable Color and Depth thumbnails and scan progress status.
- Reopened sessions keep their accepted-view JPEG previews, and the **Saved scans** list shows preview strips for each session. Older sessions without preview files still open.
- Built and smoothed meshes now save to the session as `scan-mesh.bin`. Reopening restores the mesh, Mesh view, mesh export content and triangle count without a rebuild. Cleanup changes and Clear mesh remove the stale mesh file.
- Launch now restores the last workspace, scanner step and active session. A missing or damaged session clears the stale path and falls back to an empty Capture step.

### Bug fixes and hardening

- Late session saves no longer reactivate an old session after New scan or opening another session.
- New scan, reset and Clear mesh are blocked while a session load or background operation is running.
- Mesh session files validate counts, finite vertex data, triangle lists and index ranges. Missing, corrupt or outside-folder mesh paths fall back to the point cloud.
- Saved-session file paths must stay inside the session folder. Older manifests without preview or mesh fields remain compatible.
- Packaging removes build-only files and excluded Kinect v1 `audios.bin` firmware before signing, so the staged app keeps a valid code signature.

### Removed legacy paths

- Removed the old C++ preview and OpenGL control apps. The Swift app is the only supported app.
- Removed the legacy `KinectCameraDAL.plugin` from the build, package and install script. The app and docs mark it unsupported; use the camera extension or OBS Virtual Camera.
- Removed `package-installer.sh` and the unsigned `.pkg` installer path. Use the ZIP/DMG app package.
- Added `--doctor` for privacy-safe macOS, app, signing, backend, plugin and device state in bug reports.

### Verification summary

- CMake build and CLI smoke checks pass (`--help`, `--version`, `--list`, `--integration-status`, `--doctor`).
- Scanner session flows were checked with saved-session fixtures: mesh build and save, quit and relaunch restore, thumbnail restore, broken mesh fallback, outside-folder path rejection and missing-session fallback.
- Packaged ZIP, DMG and SHA256 checksum assets are attached to this release; verify them in the downloads folder with `shasum -a 256 -c`.

### Known limitations and help wanted

- Native camera publishing needs a paid Apple Developer identity, provisioning profile and user approval. Ad hoc builds may stay inactive; use OBS Virtual Camera until the camera extension reports active.
- Kinect v1 audio needs a user-supplied `audios.bin`; Kinect v2 has no audio path. Kinect v1 motor and LED controls stay disabled because the libfreenect/libusb path can crash.
- Live Kinect hardware validation is still incomplete, especially depth return on Kinect v1, camera extension approval, microphone capture, OSC receivers and scan quality on physical sensors.
- Tracking uses Apple Vision on RGB with optional depth fusion; it is not a native Kinect skeleton. 3D frame alignment is best-effort and can drift or reject frames on fast motion or poor overlap.
- Release assets are ad hoc signed unless built with a signing identity and are not notarized.
- Help is wanted. Please test with real sensors, report bugs and macOS versions, attach `--doctor` and `--integration-status` output, and open issues or pull requests for fixes and improvements.

---

## macKinect 2.0.0

Release date: 2026-12-15

### Bug fixes in this rebuilt release

- Fixed ICP point cloud registration: KD-tree child indices now use global node positions, and rigid transforms use a proper Kabsch SVD with rank guards. Large point clouds no longer recurse out of bounds.
- Fixed scanner exports and session loading: OBJ and XYZ files use the right extension, merged sessions load any supported format, binary little-endian PLY is readable, and `registered` only reports success when registration succeeds.
- Wired OSC tracker export end to end: the Tracking workspace now has host, port, head-tracker, depth-fusion and estimated-tracker controls, and packets are sent only while tracking and OSC export are enabled.
- Fixed capture folder collisions with millisecond timestamps and UUID suffixes.
- Fixed Kinect v1 stability: motor subdevice is not selected, stream switching is atomic, and stale video frames are cleared when switching between RGB and IR.
- Fixed the audio HAL so it retries capture in the background when the Kinect is busy at first `StartIO`, instead of staying silent until coreaudiod restarts.
- Fixed ad hoc installs: both the app and `install-system-integration.sh` install into `~/Library` without sudo, while signed builds use `/Library` with sudo. Signature checks validate the path that actually exists.
- Corrected the System tab microphone note to point at Control Center.
- Release packaging writes bare asset filenames into the SHA256 checksum file so it verifies directly in the downloads folder.

### Highlights

- **OBS full-frame streaming:** Virtual Camera now streams the complete Kinect frame at 1920×1080 with scale-inner rendering; no cropping or black bars; `launchOBSVirtualCamera` uses `--startvirtualcam` for auto-start
- **Control Center prominence:** `Launch OBS Virtual Camera` and microphone toggle moved to Control tab as always-visible prominent cards; System 4-button row split to prevent overflow; no Settings menu (12-line `WindowGroup`)
- **UI alignment:** `infoTile` flexible width prevents left-edge clipping; badge wrapping prevents overflow; System row split into two `HStack` rows
- **Code quality grade A+ (100/100):** Fixed Skylos quality gate — `build_icon` refactored, unused import removed, repo policies added (`mypy`, `ruff`, `skylos.gate`, `pre-commit`)

### What changed in 2.0

- `KinectManager.swift`: `ensureOBSSceneCollection` scaled to 1920×1080 with `bounds_type:2` (scale-inner, complete frame); `launchOBSVirtualCamera` uses `--startvirtualcam`, removed AppleScript fallback
- `ContentView.swift`: Restored polished 724f671 layout; `obsProminentCard` + `micProminentCard` fixed above `ScrollView` in Control; `infoTile` flexible width; System 4-button row split; no Settings scene
- `KinectApp.swift`: Kept at 12 lines, no Settings duplicate
- `OBSSyphonPublisher.mm`: Vertical flip preserved for right-side-up frames
- `resources/generate_app_icon.py`: Removed `math` import; split 106-line `build_icon` into 8 helpers (`_create_background`, `_create_scan_grid`, `_create_sensor_shadow`, `_create_sensor`, `_create_beam`, `_create_point_cloud`, `_create_lens_glow`, `_create_lens_layer`); suppressed intentional `SKY-P403` nested-loop and `SKY-L009` prints
- `pyproject.toml` / `.pre-commit-config.yaml`: Added `mypy`, `ruff`, `skylos.gate`, `pre-commit` policies for `SKY-R101`–`SKY-R104`
- `VERSION`: `1.1.1` → `2.0.0`; `pyproject.toml` version `1.1.0` → `2.0.0`

### Verification summary

- Built and packaged on a GitHub-hosted macOS 26 (Apple Silicon) runner with the project's `package-app.sh` script.
- The packaged ZIP, DMG and SHA256 checksum are attached to this release.
- Real Kinect hardware, camera extension approval, microphone capture and OSC receivers still need validation on physical devices.

### Known limitations

- Camera Extension activation needs a valid Apple Developer identity, provisioning profile and user approval; use OBS Virtual Camera as the reliable camera path until the extension is active.
- Ad hoc signed DAL/HAL bundles may be ignored by macOS even when installed in `~/Library`.
- Kinect v1 audio requires a user-supplied `audios.bin`; Kinect v2 audio is not implemented.
- Kinect v1 motor and LED controls are disabled because the libfreenect/libusb path can crash.
- Tracking uses Apple Vision on RGB with optional depth fusion and estimated trackers; it is not a native Kinect skeleton and OSC export needs real-receiver testing.
- 3D scanning needs a clear depth view and overlapping views. Automatic frame alignment is best-effort and can reject or drift on fast motion, repeated textures or large viewpoint changes. Full object scans need views from around the object; sparse or one-sided clouds can produce rough meshes or holes. Point cloud and mesh export formats are implemented, but live scan quality and alignment still need validation on more physical sensors.
- Release assets are ad hoc signed unless built with a signing identity and are not notarized; the optional `.pkg` is unsigned unless `MACOS_PKG_SIGN_IDENTITY` is set.
- Help is wanted: please report hardware results, macOS version, `--integration-status` output and any bugs via GitHub issues or pull requests.

---

## macKinect 1.2.0

Release date: 2026-09-04

### Highlights

- Native macOS Kinect control center for Kinect v1 and Kinect v2
- Live RGB, infrared, and depth preview with still and video capture and Vision overlay
- Scan bundle export with point-cloud output and full ICP registration
- Apple Vision 3D skeletal tracking with VRChat OSC export (RGB and IR, depth-fused)
- System microphone (HAL) and camera (DAL/Camera Extension plus OBS fallback), with user-domain fallback for ad hoc builds
- Stable left-panel layout with throttled high-frequency state and isolated transactions
- Public repository cleanup for licensing, privacy, packaging and release documentation

### What changed in 1.2

- **Comprehensive UI jitter fix:** `ContentView.onReceive` now uses `withTransaction(disablesAnimations:true)` for 30Hz polling. `audioLevel` (5Hz, quantized), `recordingVideoSeconds` (4Hz) and `recentDiagnostics` (3Hz) are throttled in `KinectManager`. The 1.1.0 fixes for `infoTile`, `header` and `picker` layout remain in place.
- **Ad hoc system integration:** HAL firmware search includes `~/Library/Audio/...`. Integration status checks both `/Library` and `~/Library` for HAL and DAL. Install Integration no longer blocks on ad hoc signing; it warns and continues. Signature messages now route to OBS Virtual Camera when OBS is installed.
- **HAL:** Added user-domain firmware candidates in `KinectAudioHALPlugin.cpp`.

### Verification summary

- Rebuilt with the local Xcode toolchain and Homebrew CMake for `arm64`.
- `macKinect --version` reports 1.2.0 and `codesign --verify --deep` passes (ad hoc).
- CLI smoke checks pass: `--help`, `--version`, `--list`, `--integration-status` (HAL and DAL bundled, OBS Virtual Camera published).
- PII scan clean, third-party licenses preserved, app copied to `~/Applications`.

### Known limitations

- Camera Extension still requires Apple signing, a provisioning profile and user approval. On ad hoc builds, OBS Virtual Camera is the reliable webcam path (install OBS.app, then System > Launch OBS Virtual Camera).
- HAL and DAL bundles installed system-wide prefer Apple-issued identities. Ad hoc system-wide installs are ignored by `coreaudiod` and `CMIO`; the user-domain fallback may still be ignored on macOS 12.1 and newer. Use OBS as the fallback.
- `audios.bin` is still user-supplied for the Kinect v1 microphone. ICP tuning still needs broader real-scan testing.

### Help wanted

- Test HAL and DAL through `~/Library` on clean ad hoc installs. Report `log stream --predicate 'subsystem=="com.mackinect.audiohal"'`, `systemextensionsctl list` and `ffmpeg -f avfoundation -list_devices true -i ""` output.
- Test OBS fallback latency and compare the microphone array with processed mono.

---

## macKinect 1.1.1

Release date: 2026-09-03

### What changed in 1.1.1

- **OBS flipped fix:** `OBSSyphonPublisher.mm` now flips the CoreGraphics context vertically before `replaceRegion`, so OBS Virtual Camera receives right-side-up frames.
- **System mic and camera ad hoc:** Audio HAL and camera DAL search both `/Library` and `~/Library`. Ad hoc builds are no longer blocked, and signature warnings suggest the OBS fallback.
- **UI jitter fix:** Throttled audio, recording and diagnostics updates to 30Hz. Stabilized `infoTile`, `header` and `picker` layout with `animation(nil)` and `lineLimit` fixes.

### Known limitations

- Camera Extension activation depends on valid Apple signing, entitlements, provisioning and user approval. Use OBS Virtual Camera until `systemextensionsctl list` shows `*[activated enabled]`.
- DAL publishing is a compatibility fallback and may be blocked by macOS 12.1 and newer security policies.
- Kinect v1 audio requires a user-supplied `audios.bin` firmware blob.
- ICP registration benefits from more tuning on real scans.
- Hardware-dependent features need broader real-device validation.

---

## macKinect 1.1.0

Release date: 2026-09-03

### Highlights

- Native macOS Kinect control center for Kinect v1 and v2
- Live RGB, infrared, and depth preview with still and video capture + Vision overlay
- Simple scan bundle export with point-cloud output + full ICP registration
- Apple Vision 3D skeletal tracking with VRChat OSC export (RGB+IR, depth-fused)
- System microphone and camera integration paths, with OBS Virtual Camera fallback
- Stable left-panel layout: no more text moving/shrinking when app is open
- Public repository cleanup for licensing, privacy, packaging, and release documentation
- First-party app icon integrated into the app bundle and packaged release assets

### What changed in 1.1

- Fixed left-panel jitter: `infoTile` height, `lineLimit(1)` + truncation, `animation(nil)` disabled; picker stabilized
- Replaced flat point-cloud concatenation with ICP (50 iter, KD-tree, centroid pre-align) in `PointCloudMerger.swift`
- Resolved Kinect v1 `libusb` crashes (motor subdevice excluded, audio subdevice claimed)
- Enabled image controls (Mirror, Exposure, White Balance, Near Mode, IR Brightness) for both v1 and v2
- Added Vision tracking pipeline + `KinectScanner`/`TrackingService`/`OSCTrackerSender` modules
- Added coordinator/security comments in `KinectManager.swift` and `ContentView.swift`
- Centralized reusable dependencies in a shared local directory outside the repository (linked, gitignored)
- Rewrote `README.md` / `DEPENDENCIES.md` for centralized-deps and ICP; updated `.gitignore`

### Known limitations

- Camera Extension activation depends on valid Apple signing, entitlements, provisioning, and user approval; use OBS Virtual Camera until `systemextensionsctl list` shows `*[activated enabled]`
- DAL publishing is a compatibility fallback and may be blocked by macOS 12.1+ security policies
- Kinect v1 audio requires user-supplied `audios.bin` firmware blob
- ICP registration implemented but benefits from further tuning on real scans
- `.pkg` wrapper remains unsigned unless `MACOS_PKG_SIGN_IDENTITY` is configured during packaging
- Hardware-dependent features need broader real-device validation

---

## macKinect 1.0.0

Release date: 2026-04-12

### Highlights

- First public release: Kinect v1 and v2 discovery, preview, capture, and recording
- 3D scan bundle export with point-cloud output
- System microphone and camera integration paths, with OBS Virtual Camera fallback
- Third-party licensing, dependency, and attribution documentation
- Installer staging and signing flows with secure temp directories and verification
- First-party content cleaned of machine-specific paths and personal identifiers
- App icon integrated into bundle; `Buy Me a Coffee` support link added

### Verification summary

- successful CMake configure
- successful `macKinect` app build
- CLI smoke tests: `--help`, `--version`, `--list`, `--integration-status`
- PII scan, license audit, packaging, icon verification

### Known limitations

- Camera Extension activation depends on valid Apple signing, entitlements, provisioning, and user approval
- DAL publishing is not reliable on all modern macOS versions
- Kinect v1 image-control writes disabled because the underlying `libfreenect` control-transfer path can crash in `libusb`
- Kinect v1 audio still requires a user-supplied `audios.bin` firmware blob
- The `.pkg` wrapper remains unsigned unless `MACOS_PKG_SIGN_IDENTITY` is configured during packaging
- Hardware-dependent features need broader real-device validation