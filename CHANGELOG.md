# Changelog

All notable changes to `macKinect` are documented in this file.

## 2.5.0 - 2026-12-21

- Re-enabled Kinect v1 tilt motor and status LED controls. The backend claims the motor subdevice again and reports motor and LED support to the UI.
- Fixed Connect being grayed out and ignored while **Publish to macOS apps** was on. Connect and Start stream now turn system publish off and take the Kinect back instead of staying disabled.
- Replaced the app icon with a new design that shows the Kinect sensor, depth scan grid and tracked hand.

- Removed the old C++ apps (`KinectMacOsApp` and `kinect-control-center`) and their OpenGL/GLUT build targets.
- Removed the legacy CoreMediaIO DAL plugin from the CMake build, app bundle, system integration install script and Swift UI. The UI and docs now mark the DAL path as unsupported.
- Removed `package-installer.sh`; unsigned `.pkg` installers are not supported.
- Updated the macOS build workflow to reject packages that still contain the legacy DAL plugin directory.
- Added `--doctor` to print macOS, app, signing, backend, plugin and device state with serials and personal paths hidden. The macOS build workflow now checks its output.
- **UI revamp:** Replaced the fixed control panel with a native sidebar and six workspaces: Live, Capture, 3D Scanner, Tracking, Camera & Device and System. Added a shared adaptive theme, device toolbar, per-workspace inspectors and a global status bar.
- **Dedicated 3D Scanner workspace:** Added a Capture, Clean up and Export workflow with a Metal 3D viewport (orbit, pan, zoom, fit, grid, crop box, measurement strip) and Points/Mesh display with Color, Clay and Height styles.
- **Scanner pipeline:** Added depth-aligned color and undistorted scan buffers for Kinect v1 and v2, automatic ICP frame alignment, voxel downsampling, outlier removal, dominant plane removal, largest-component isolation, crop box, undo/redo, surface-nets meshing, mesh smoothing, and PLY binary/ASCII, OBJ, STL binary and XYZ export with meter, millimeter or centimeter units.
- **Scanner UX fixes:** Export defaults to mesh after building, New scan asks before discarding work, panel controls show disabled states clearly, and empty-state guidance follows the current connection and sensor state.
- **Capture viewfinder:** The Capture workspace now shows a live viewfinder for RGB, infrared or depth with optional composition guides, status badges, still and video controls, a capture status summary and a last-capture thumbnail in the inspector.
- **Scanner live view:** The scanner Capture step now shows a live Color or Depth viewfinder before the first frame, and a live picture-in-picture sensor inset beside the 3D cloud during capture. Added a Quick start checklist, interactive Color and Depth sensor thumbnails, scan progress status and a guide-aligned viewfinder overlay.
- **Live-view hardening:** Shared the stream toolbar, status badges and preview-image selection between Live and Capture. The stream picker is locked while recording, and changing streams stops recording cleanly instead of dropping frames. Incomplete frames are bounds-checked, all-zero depth frames show a waiting state instead of black, the scanner pauses and saves capture when leaving the Capture step or losing the stream, and its live view shows a waiting state when one sensor feed has no frame yet.
- **Reopen saved scans:** The 3D Scanner can reopen saved scan sessions from **Open scan…**, the empty viewport or the **Saved scans** list in the Capture inspector. Reopening restores the point cloud, frame counts and cleanup history and switches to Clean up so you can continue meshing and exporting without scanning again. Cleanup and undo/redo changes save back to the session automatically. Fixed binary PLY loading, which previously tried to decode the whole binary file as ASCII and returned an empty cloud.
- **Launch restore:** The app saves the selected workspace, scanner step and active scan session path. On launch it restores the last valid workspace and session at the saved step. If the session folder is missing or cannot load, the active path is cleared and the scanner falls back to an empty Capture step.
- **Saved scan previews:** Each accepted scan frame writes a compact JPEG preview to the session's `views/` folder. The Saved scans list shows each session's accepted views, and reopened sessions show a Views grid in Capture and Clean up. Older manifests without preview files still open normally.
- **Mesh persistence:** Built and smoothed meshes save beside the session manifest as `scan-mesh.bin`, referenced by `meshFile` and `triangleCount`. Reopening restores the exact mesh, Mesh view, mesh export content and triangle count without rebuilding. Cleanup changes and Clear mesh remove the stale mesh file. A missing, damaged or outside-folder mesh file falls back to the point cloud.
- **Session save hardening:** Late saves from a reset or replaced session no longer mark the old session as active. New scan, reset and Clear mesh are blocked while a session load or background operation is running. The mesh file format validates counts, finite vertex values and index ranges, and old manifests stay readable.
- **Packaging fix:** `package-app.sh` removes build-only files and excluded Kinect v1 `audios.bin` firmware before signing, so the staged app keeps a valid code signature.

## 2.0.0 - 2026-12-15

### Bug fixes in the rebuilt 2.0.0 release

- **Point cloud ICP:** Fixed KD-tree child indexing (left/right nodes are now offset to their global positions instead of restarting at the subtree root), replacing the incorrect cross-product covariance and pseudo-SVD with a real Kabsch SVD solution and rank guards. Multi-point registration no longer recurses out of bounds.
- **Scanner formats and sessions:** `PointCloudFormat.fileExtension` now returns `ply`, `obj` or `xyz` instead of always `ply`; session merging finds `merged.ply`, `merged.obj` or `merged.xyz`; loading supports ASCII PLY, binary little-endian PLY, OBJ and XYZ; `registered` only reports true when registration actually succeeded.
- **Tracking and OSC:** Wired the existing `OSCTrackerSender` into the tracking pipeline, added OSC host/port/head and depth-fusion/estimated-tracker controls to the Tracking workspace, and stopped the sender when tracking or OSC export is off. OSC now sends real Vision tracker poses to VRChat-style receivers.
- **Capture collisions:** Capture folders use millisecond timestamps plus a short UUID suffix on collision, so rapid stills, videos and captures cannot overwrite each other.
- **Kinect v1 stability:** Removed `FREENECT_DEVICE_MOTOR` from `freenect_select_subdevices()` to match the crash workaround, made stream switching atomic, and clear stale RGB/IR frames when switching video modes.
- **Audio HAL recovery:** When the first `StartIO` cannot open the Kinect because another app holds it, the HAL now keeps returning silence and retries capture in the background every two seconds. Audio resumes when the sensor is released without restarting coreaudiod.
- **Ad hoc install path:** Both Install Integration and `install-system-integration.sh` now install HAL/DAL and preferences into `~/Library` without sudo for ad hoc builds, and into `/Library` with sudo for signed builds. Signature checks validate whichever installed path exists instead of always checking `/Library`.
- **UI text:** Corrected the System tab note that pointed to Hardware for direct microphone controls; those controls are in Control Center.
- **Release packaging:** `package-app.sh` now writes bare asset filenames in the SHA256 file so `shasum -a 256 -c *.sha256.txt` works in the downloads folder.

### Highlights

- **OBS full-frame streaming:** `ensureOBSSceneCollection` now uses 1920×1080 scale-inner (bounds_type:2) so the complete Kinect frame streams to OBS Virtual Camera without crop; `launchOBSVirtualCamera` uses `--startvirtualcam` for auto-start
- **Control Center prominence:** `Launch OBS Virtual Camera` moved from System to Control tab as always-visible `cardSection` with badges; microphone toggle moved from Hardware to Control with level meter; System 4-button row split into two rows to prevent overflow
- **UI alignment:** `infoTile` width changed from fixed `182` to `maxWidth:.infinity` to prevent left-edge clipping; `FlowBadgeRow` wraps badges; System hardware row split into two `HStack` rows
- **No Settings menu:** Reverted to 12-line `WindowGroup`; `KinectApp.swift` has no duplicate Settings scene
- **Code quality grade A+ (100/100):** `resources/generate_app_icon.py:7` removed unused `math`; refactored `build_icon` from 106 lines (complexity 19) into 8 focused helpers; suppressed intentional `nested_loop` and `print` with `skylos: ignore`; added `pyproject.toml:1` (`[tool.mypy]`, `[tool.ruff]`, `[tool.skylos.gate]`) and `.pre-commit-config.yaml:1` to satisfy `SKY-R101`–`SKY-R104` repo policies

## 1.2.0 - 2026-09-04

- **Comprehensive UI jitter fix:** Isolated 30Hz preview polling with `withTransaction(disablesAnimations:true)`, throttled `audioLevel` (5Hz, quantized to 0.1), `recordingVideoSeconds` (4Hz) and `recentDiagnostics` (3Hz) in `KinectManager.swift`. The fixed `infoTile` height and `animation(nil)` changes from 1.1.0 remain.
- **System mic and camera for ad hoc builds:** The HAL firmware search now includes `~/Library/Audio/Plug-Ins/HAL/.../Resources/libfreenect` for user-domain installs. Integration status checks both `/Library` and `~/Library` for HAL and DAL. Install Integration no longer blocks on ad hoc signing; it warns and continues to the user-domain fallback. Signature warning messages now suggest OBS Virtual Camera.
- **OBS fallback promoted:** When the HAL or DAL is ignored because of ad hoc signing and OBS is installed, system notes point to OBS Virtual Camera as the reliable camera path. `systemPublishNote` no longer reports a fatal ad hoc error when OBS is available.
- **Docs and version:** Bumped `VERSION` to 1.2.0. Verified the build, `codesign --verify` and CLI smoke tests (`--help`, `--version`, `--list`, `--integration-status`).

## 1.1.1 - 2026-09-03

- **OBS flipped fix:** `OBSSyphonPublisher.mm` now flips CoreGraphics context vertically before `replaceRegion` so OBS Virtual Camera receives right-side-up frames
- **System mic/camera ad-hoc:** Audio HAL and camera DAL search both `/Library` and `~/Library`; ad-hoc builds no longer blocked; signature warnings suggest OBS fallback
- **UI jitter comprehensive fix:** 30Hz throttling for audio/recording/diagnostics; `infoTile`/`header`/`picker` layout stabilized with `animation(nil)` and `lineLimit` fixes

## 1.1.0 - 2026-09-03

- **GUI polish:** Left-panel text jitter fixed; `infoTile` height 44, `lineLimit(1)` + truncation, `animation(nil)` disabled
- **3D scan registration:** Full ICP registration (50 iterations, SVD via power iteration, KD-tree, centroid pre-align fallback); stochastic sampling and convergence tolerance
- **Kinect v1 stability:** Excluded `FREENECT_DEVICE_MOTOR` from `freenect_select_subdevices()` to prevent libusb control transfer crash; claimed `FREENECT_DEVICE_AUDIO` subdevice to fix audio startup
- **Image controls:** Mirror, Auto Exposure, Auto White Balance, Near Mode, Manual Exposure, IR Brightness enabled for Kinect v1 and v2
- **Vision tracking:** Apple Vision face/body pipeline with depth-fusion to 3D meter-space, overlay, Tracking workspace, VRChat OSC export
- **Scanner refactoring:** Extracted `KinectScanner.swift`; multi-format export (PLY, OBJ, XYZ)
- **Code clarity:** Coordinator docs for `KinectManager` and `SystemExtensionRequestObserver`; security model documented (`shellQuote` + `mktemp` + `codesign --verify` before `ditto` + `trap cleanup`)
- **PII & hygiene:** No hardcoded `/Users/` or secrets in first-party sources; `AGENTS.md`/`session*.md`/`.kiro/` excluded via `.gitignore`; team ID email redacted
- **Docs:** Rewrote `README.md`; updated `DEPENDENCIES.md`; updated `.gitignore`
- **Library centralization:** Reusable dependencies live in a shared local directory outside the repository (libfreenect, libfreenect2), linked and gitignored
- **Build:** Verified CMake + macKinect build + CLI smoke tests (`--help`, `--version`, `--list`, `--integration-status`) via `run-test.sh`
- **Release:** VERSION bumped to 1.1.0; prepared for v1.1 GitHub release

## 1.0.0 - 2026-04-12

- First public release: Kinect v1/v2 discovery, preview, capture, recording, and 3D scan export
- System integration: CoreAudio HAL, Camera Extension, DAL fallback
- Third-party licensing, dependency, and attribution documentation
- Installer staging and signing flows with secure temp directories and verification
- First-party content cleaned of machine-specific paths and personal identifiers
- App icon integrated into bundle; `Buy Me a Coffee` support link added
- Build documented against shared local `libfreenect` / `libfreenect2` checkouts