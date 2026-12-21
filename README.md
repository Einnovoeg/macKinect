# macKinect

macKinect is a native macOS control center for Microsoft Kinect v1 and Kinect v2. It gives you a single app to discover sensors, watch live RGB, infrared and depth streams, capture stills and video, run 3D scans, track bodies with Apple Vision, and optionally publish the Kinect camera and microphone to the rest of macOS. If you prefer a reliable webcam path on modern macOS, it can also stream frames to OBS over Syphon and let OBS expose them as a virtual camera.

This README starts from zero. If you clone this repository on a fresh Mac, follow the steps below in order and you will have a working build.

## Contents

* What the app does
* Requirements
* Quick start from a fresh clone
* Building from scratch in detail
* Running and verifying the build
* macOS build workflow checks
* Hardware validation checklist
* How to use the app
* System camera and microphone integration
* The OBS virtual camera path
* Audio firmware for Kinect v1
* Updating an existing clone
* Making a distributable build
* Troubleshooting
* Known limitations and help wanted
* How to contribute
* Licensing and support

## What the app does

* Finds Kinect v1 and Kinect v2 on USB and lets you pick which sensor to open
* Shows live preview for RGB, infrared and depth with Vision overlay when tracking is enabled
* Saves still images in JPEG, PNG or TIFF and records preview video to QuickTime movie files
* Includes a dedicated 3D Scanner workspace: capture aligned depth and color frames while you move around an object, clean the point cloud, build and smooth a surface mesh, save view previews and meshes with the session, restore them when you reopen the scan, and export PLY, OBJ, STL or XYZ files in meters, millimeters or centimeters
* Restores the last workspace, scanner step and saved scan session on launch when the session files still exist
* Runs Apple Vision face, body and hand tracking on the RGB stream, fuses depth for 3D positions, and streams results over OSC to VRChat or any OSC listener
* Controls tilt, LED, mirror, exposure, white balance, near mode and IR brightness where the hardware supports it
* Streams live preview frames to OBS through Syphon so OBS can publish them as a system webcam
* Can install optional system components so other macOS apps see a Kinect backed microphone or camera, when signing and provisioning allow it

## Requirements

### Hardware and system

* macOS 12.3 or newer, Apple Silicon or Intel
* Kinect v1 or Kinect v2 sensor with external power supply
* Stable USB connection, and USB 3 for Kinect v2

### Software for building

* Xcode Command Line Tools, which provides clang, Swift and the macOS SDK
* CMake 3.15 or newer
* Ninja is recommended, Make also works
* pkg-config
* libusb
* libjpeg-turbo, often called jpeg-turbo
* git

On macOS the easiest way to get the last four is Homebrew. If you do not use Homebrew, install them with your package manager of choice and make sure they are on PATH and pkg-config can find them.

## Quick start from a fresh clone

If you are in a hurry, these commands go from empty directory to running app, assuming the dependencies below are already available.

```bash
git clone https://github.com/Einnovoeg/macKinect.git
cd macKinect
./run-test.sh
open build-smoke/macKinect.app
```

`run-test.sh` configures with CMake, builds the app, and runs a smoke check that prints `--help`, `--version`, `--list`, `--integration-status` and `--doctor`. If that script passes, your toolchain is healthy and you can move on to the detailed steps.

## Building from scratch in detail

This section explains every step so a new machine can get from clone to app without guessing where files should live.

### 1. Install the toolchain

Install Xcode Command Line Tools if you have not already:

```bash
xcode-select --install
```

Install Homebrew from https://brew.sh if you do not have it, then install the build dependencies:

```bash
brew install cmake ninja pkg-config libusb jpeg-turbo
```

Verify the tools are available:

```bash
clang --version
swiftc --version
cmake --version
ninja --version
pkg-config --version
```

### 2. Get the Kinect libraries

This repository does not vendor prebuilt Kinect libraries. You need libfreenect for Kinect v1 and libfreenect2 for Kinect v2. Keep them outside this repository so you can reuse them for other projects.

Pick a location for shared libraries. Any directory you own works, for example `~/dev/kinect-deps` or `~/Library/kinect-deps`. Throughout this guide the placeholder `/path/to` is used to mean whatever directory you choose. Replace it with your real path.

Clone and build libfreenect:

```bash
mkdir -p ~/dev/kinect-deps
cd ~/dev/kinect-deps
git clone https://github.com/OpenKinect/libfreenect.git
mkdir libfreenect/build && cd libfreenect/build
cmake .. -DCMAKE_BUILD_TYPE=Release
make -j4
```

Clone and build libfreenect2. This also needs libusb and jpeg-turbo which you already installed:

```bash
cd ~/dev/kinect-deps
git clone https://github.com/OpenKinect/libfreenect2.git
mkdir libfreenect2/build && cd libfreenect2/build
cmake .. -DCMAKE_BUILD_TYPE=Release
make -j4
```

You do not need to install either library system wide. The macKinect build will find them if you point CMake at their source directories.

If you prefer to keep the libraries somewhere else, just remember the two directories that contain the built libraries and the `include` folders. You will pass them to the next step.

### 3. Clone macKinect and configure

```bash
cd ~
git clone https://github.com/Einnovoeg/macKinect.git
cd macKinect
```

Configure with CMake. If your libfreenect checkouts live in a custom place, pass their locations. If you built them in the default search paths, you can omit the `-D...ROOT` flags and CMake will try to find them automatically.

```bash
cmake -S . -B build-control-center -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DLIBFREENECT_ROOT=/path/to/libfreenect \
  -DKINECT_LIBFREENECT2_ROOT=/path/to/libfreenect2
```

Replace `/path/to/libfreenect` and `/path/to/libfreenect2` with the real directories that contain the libfreenect sources you just built. For example, if you used `~/dev/kinect-deps`, the flags would be `-DLIBFREENECT_ROOT=$HOME/dev/kinect-deps/libfreenect` and `-DKINECT_LIBFREENECT2_ROOT=$HOME/dev/kinect-deps/libfreenect2`.

If configuration succeeds, CMake prints a summary that includes whether Kinect v1 and v2 support are enabled and which SDK was used.

### 4. Build the app

```bash
cmake --build build-control-center --target macKinect -j4
```

When the build finishes, the app bundle is at `build-control-center/macKinect.app`. CMake also copies required dylibs into the bundle, fixes rpaths, and ad hoc signs the result so it can run locally.

## Running and verifying the build

Launch the app from Finder or from Terminal:

```bash
open build-control-center/macKinect.app
```

Or run the binary directly to see command line options:

```bash
build-control-center/macKinect.app/Contents/MacOS/macKinect --help
build-control-center/macKinect.app/Contents/MacOS/macKinect --version
build-control-center/macKinect.app/Contents/MacOS/macKinect --list
build-control-center/macKinect.app/Contents/MacOS/macKinect --integration-status
build-control-center/macKinect.app/Contents/MacOS/macKinect --doctor
```

* `--list` prints connected Kinect devices
* `--integration-status` reports whether the audio HAL, camera extension and OBS virtual camera are installed or published, and explains what needs approval
* `--doctor` prints macOS, app, signing, backend, plugin and device state. It hides device serials and personal paths so you can attach the output to a bug report.

The included smoke test runs the same checks:

```bash
./run-test.sh
```

This test does not require a Kinect to be plugged in. It confirms that CMake can configure, the app builds, and the binaries run without crashing.

## macOS build workflow checks

The GitHub Actions workflow in `.github/workflows/macos-build.yml` runs on pushes to `main`, pull requests that target `main`, and manual `workflow_dispatch`. It has read-only repository permissions (`contents: read`). It does not create or change releases, and it does not upload release assets. It stores one temporary workflow artifact named `macKinect-build-<run_number>` for 7 days.

The workflow runs on an Apple Silicon `macos-26` runner and does these checks:

1. Installs build tools with Homebrew: `cmake`, `ninja`, `pkg-config`, `libusb` and `jpeg-turbo`.
2. Clones `libfreenect` `v0.7.5` and builds it with `BUILD_EXAMPLES=OFF`, `BUILD_CPP=OFF` and `BUILD_C_SYNC=OFF`.
3. Clones `libfreenect2` `v0.2.1` source. `package-app.sh` builds it with the app.
4. Runs `./package-app.sh` to build and ad hoc sign `macKinect.app`, then creates the versioned ZIP, DMG and SHA256 checksum file.
5. Checks that there is exactly one ZIP, one DMG and one checksum file for the version in `VERSION`. It also checks that the checksum file lists bare filenames and passes `shasum -a 256 -c`.
6. Extracts the ZIP and checks the staged package: the app bundle exists, `Documentation/README.md` and the license files exist, `InstallSystemIntegration.command` is executable, the audio HAL plugin and camera extension exist, the app icon and `libfreenect`/`libfreenect2` dylibs exist, the old `DAL` directory is absent, and `audios.bin` is not included.
7. Verifies the app bundle with `codesign --verify --deep`, checks that the `Info.plist` version and `--version` output match `VERSION`, checks that the main binary contains the `arm64` architecture, and runs `--doctor` to check the required sections and reject `/Users/...` personal paths or unhidden serial fields.
8. Verifies the DMG checksum, mounts the DMG read-only, checks its app layout and docs, verifies its app signature, and compares the main binary hash with the app from the ZIP.
9. Uploads the ZIP, DMG and checksum as the temporary `macKinect-build-<run_number>` artifact.

The workflow has no Kinect hardware. It cannot verify device discovery, live streaming, still or video capture, 3D scans, tracking accuracy, audio capture, hardware controls, system microphone or camera publishing, or OBS/Syphon output. It also checks and packages the `arm64` build only. Use the checklist below on a Mac with a physical sensor to test those parts.

## Hardware validation checklist

Use this checklist after you build or install the app. Record the items that pass and the items that fail. Add your macOS version, Mac model, Kinect model, USB connection type, app commit or version and the output of `--list` and `--integration-status` to your report.

Before you start:

* [ ] Use a Kinect sensor with its external power supply connected. Use a stable USB connection; Kinect v2 needs USB 3.
* [ ] Close other apps that may use the Kinect. Turn off **Publish to macOS Apps** or click **Release Hardware** before you test direct preview.
* [ ] Run `macKinect --list`, `macKinect --integration-status` and `macKinect --doctor` and save the output.

### Kinect v1 checklist

* [ ] `--list` finds the Kinect v1 sensor and shows its serial.
* [ ] Connect to the sensor and start the RGB stream. The live preview updates without freezing.
* [ ] Switch between RGB, infrared and depth previews. The frame changes and no stale frame stays on screen.
* [ ] Capture a still image in JPEG, PNG and TIFF. Open each file and check the image.
* [ ] Record a short video. Open the `.mov` file and check playback and audio/video content.
* [ ] Open the 3D Scanner workspace, connect, start a scan, and move slowly around an object from overlapping views. Check that frames are accepted and aligned.
* [ ] Use Clean up to remove outliers, remove the floor, keep the largest part, crop, and downsample. Check Undo and Redo.
* [ ] In Export, build a mesh, smooth it, and export point cloud and mesh files in PLY, OBJ, STL and XYZ. Open each file and check dimensions and orientation.
* [ ] Quit and relaunch the app. Check that the saved workspace, scanner step, scan cloud, view previews, mesh and triangle count return without rebuilding.
* [ ] Turn on Apple Vision tracking for face, body and hand poses. Check that the overlay follows the subject. Test depth fusion and estimated trackers.
* [ ] Enable OSC export and send poses to an OSC listener or VRChat. Check that packets arrive while tracking is on and stop when tracking is off.
* [ ] Test the hardware controls that the backend exposes: mirror, auto exposure, auto white balance, near mode, manual exposure and IR brightness. Confirm the sensor changes as expected.
* [ ] Confirm that motor tilt and LED controls are marked unavailable and do not crash the app. These controls are disabled because the motor path can crash on current macOS/libusb setups.
* [ ] If you have a legal `audios.bin` in `firmware/audios.bin` or in the app resources, turn on the direct microphone, check the level meter, and confirm audio capture works. If you do not have the file, confirm that audio shows as unavailable without a crash.
* [ ] Install the audio HAL from the System workspace or `./install-system-integration.sh`. Run `--integration-status` and check that the HAL is installed. Restart or log out/in if needed, then check if the Kinect microphone appears to other apps and records audio.
* [ ] Test the camera extension path with a signed build and provisioning profile. Approve the extension in System Settings, enable publish, and check if other apps see the Kinect camera. Ad hoc builds are expected to stay inactive.
* [ ] Test the OBS fallback: launch OBS Virtual Camera from the app, keep the preview streaming, choose OBS Virtual Camera in another app, and check that the full frame is visible and not cropped.
* [ ] Toggle publish and release hardware several times. Reconnect the sensor and start a new stream to check recovery.

### Kinect v2 checklist

* [ ] Use a USB 3 port. Run `--list` and check that the Kinect v2 sensor and serial appear.
* [ ] Connect to the sensor and start the RGB stream. The live preview updates without freezing.
* [ ] Switch between RGB, infrared and depth previews. The frame changes and no stale frame stays on screen.
* [ ] Capture a still image in JPEG, PNG and TIFF. Open each file and check the image.
* [ ] Record a short video. Open the `.mov` file and check playback and content.
* [ ] Open the 3D Scanner workspace, start a scan, and move slowly around an object from overlapping views. Check that registered color and depth frames are accepted and aligned.
* [ ] Use Clean up to remove outliers, remove the floor, keep the largest part, crop, and downsample. Check Undo and Redo.
* [ ] In Export, build a mesh, smooth it, and export point cloud and mesh files in PLY, OBJ, STL and XYZ. Open each file and check dimensions and orientation.
* [ ] Turn on Apple Vision tracking for face, body and hand poses. Check the overlay, depth fusion, estimated trackers and OSC export with a real receiver.
* [ ] Test the hardware controls that the backend exposes on Kinect v2, including mirror, exposure, white balance and IR brightness, where the hardware supports them.
* [ ] Confirm that audio shows as unavailable and that toggling the microphone does not crash. Kinect v2 has no audio implementation in this backend.
* [ ] Install the audio HAL if the build bundles it and check `--integration-status`. Confirm the documented v2 audio limitation.
* [ ] Test the camera extension path with a signed build and provisioning profile. Approve the extension in System Settings, enable publish, and check if other apps see the Kinect camera. Ad hoc builds are expected to stay inactive.
* [ ] Test the OBS fallback: launch OBS Virtual Camera from the app, keep the preview streaming, choose OBS Virtual Camera in another app, and check the full frame.
* [ ] Toggle publish and release hardware several times. Reconnect the sensor after sleep/wake and start a new stream to check recovery.

If an item fails, open a GitHub issue with the checklist item, what you expected, what happened, the diagnostics log from the app, the `--doctor` output and the `--integration-status` output. Reports from different macOS versions, Macs and USB setups are very useful.

## How to use the app

The main window has a native sidebar for workspaces, a detail area, a toolbar with the device picker and Connect button, and a shared status bar at the bottom.

### Workspaces

The sidebar switches between six workspaces:

* **Live** for connecting to a sensor, starting a stream, and previewing RGB, infrared or depth. The top bar has Start stream, Capture image and Record video. The inspector shows the selected Kinect device, connection state, stream, microphone and OBS Virtual Camera controls.
* **Capture** for framing and capturing stills and video. The main area is a live viewfinder for the selected RGB, infrared or depth stream, with optional composition guides, status badges, Capture image, Record video and Start or Stop stream controls. The inspector sets still format and JPEG quality, video quality, and shows a preview of the last captured still.
* **3D Scanner** for the complete scan workflow in three steps: Capture, Clean up and Export. Before the first frame, the viewport shows a live Color or Depth sensor viewfinder. During capture, a live picture-in-picture sensor inset sits beside the 3D point cloud. The Capture inspector has a Quick start checklist, clickable Color and Depth thumbnails, scan range, cloud detail, auto capture interval and automatic frame alignment. Clean up has undo/redo, outlier removal, floor removal, largest-part isolation, crop box and voxel downsampling. Export builds and smooths a surface mesh, then writes PLY, OBJ, STL or XYZ files. Finished scans are saved under `Pictures/KinectCaptures`. Each accepted view saves a JPEG preview in `views/`, and the saved mesh is stored in `scan-mesh.bin` beside `session.json` and `scan-point-cloud.ply`. The **Saved scans** list shows accepted-view previews. Choose **Open scan…** or **Open** on a saved scan to reopen it later. Reopening restores the cloud, mesh, Mesh view, triangle count, frame counts, view previews and cleanup history. Manual opens start on Clean up; launch restore returns to the saved scanner step. Further cleanup and mesh changes save back to the same session folder so you can continue without scanning again.
* **Tracking** for Apple Vision face, body and hand tracking. When tracking is on, the app runs Vision on each RGB frame and, when depth is available, lifts 2D detections into 3D meter space. Results are drawn over the preview and can be sent over OSC.
* **Camera & Device** for camera controls such as Mirror, Auto Exposure, Auto White Balance, Near Mode, exposure and IR brightness where the hardware supports them.
* **System** for system integration status and actions, including publishing to macOS apps, installing integration, refreshing status, applying shared settings and releasing hardware.

The sidebar footer shows connection state and scanner state. The bottom status bar shows the active workspace status and the current scan session folder.

On launch, macKinect restores the last selected workspace, the saved scanner step and the last active scan session when `session.json` and `scan-point-cloud.ply` still exist. If the active folder is missing or cannot load, the scanner opens an empty Capture step and clears the stale session path.

### Workspaces and views

Each workspace uses the same layout: a top action bar, the main view or viewport, and a right inspector. The Live and Capture workspaces use a stream selector and preview buttons. The 3D Scanner workspace uses a dark Metal 3D viewport:

* Drag to orbit, right-drag to pan, scroll or pinch to zoom, and press F to fit the scan.
* The top-right tools switch between Points and Mesh, change the color style (Color, Clay or Height), show or hide the floor grid, and fit the view.
* The bottom measurement strip shows frames, skipped frames, points, triangles, object size in millimeters and alignment error.
* When crop editing is active, the crop box is drawn in the viewport and the inspector shows X, Y and Z bounds.

Use the stream selector in Live to switch between RGB, infrared and depth. Tracking works best with RGB. Infrared preview is converted to RGB for display so Vision can still run on it.

## System camera and microphone integration

macKinect can optionally make the Kinect available to other macOS apps. This is separate from the live preview inside macKinect.

There are two supported pieces:

* **KinectAudioHAL.driver** is a CoreAudio HAL plugin that publishes a Kinect microphone to the system. It works best with Kinect v1, which actually has a microphone array. Kinect v2 has no microphone in the current backend.
* **com.mackinect.app.cameraextension.systemextension** is the Camera Extension. This is the only supported native camera path, but it only activates when the app is signed with a valid Apple Developer certificate and a provisioning profile that includes the System Extension capability, and after the user approves it in System Settings under General, Login Items and Extensions, Camera Extensions.

The legacy CoreMediaIO DAL plugin (`KinectCameraDAL.plugin`) was removed. It is not built, bundled, or installed, and it is not supported. Use the camera extension or OBS Virtual Camera for camera apps.

On an ad hoc signed build, both the app and the install script install the audio HAL into your user library (`~/Library`) without sudo. macOS may still ignore ad hoc signed HAL bundles; the app will suggest using OBS Virtual Camera as the practical webcam path.

To install:

* Open the System workspace in the app and click Install Integration. Signed builds ask for administrator approval and copy to `/Library`; ad hoc builds copy to `~/Library` without a password. The installer stages a copy of the audio HAL to a secure temporary directory, fixes rpaths for bundled libraries, signs the bundle, verifies with `codesign --verify`, and then copies it into place.
* Or run `./install-system-integration.sh` from Terminal. It installs the audio HAL with the same rule: signed builds install to `/Library` with sudo, ad hoc builds install to `~/Library` without sudo.

To check status, look at the badges in the System tab or run:

```bash
build-control-center/macKinect.app/Contents/MacOS/macKinect --integration-status
```

If you turn on Publish to macOS Apps, the app releases its direct connection so the system plugins can claim the sensor. Turn that off again when you want to preview inside macKinect.

## The OBS virtual camera path

On macOS 13 and newer, the most reliable way to use Kinect video as a webcam is through OBS. macKinect publishes preview frames to OBS over Syphon, and OBS exposes its virtual camera to the system.

1. Install OBS from https://obsproject.com and make sure it is in `/Applications/OBS.app`.
2. In macKinect, open the Live workspace and click Launch OBS Virtual Camera in the inspector. This creates an OBS scene collection named macKinect with a single Syphon source called Kinect Camera, centered at 1920 by 1080 with scale inner so the whole frame is visible, and then launches OBS with `--startvirtualcam`.
3. Keep the Kinect preview streaming in macKinect so OBS keeps receiving frames.
4. In any other app that asks for a camera, choose OBS Virtual Camera.

You can also open the OBS scene collection manually at `~/Library/Application Support/obs-studio/basic/scenes/macKinect.json` to confirm the source is centered. If video appears flipped or cropped, check that the Syphon source bounds are 1920 by 1080 and that the source is aligned to the center.

## Audio firmware for Kinect v1

Kinect v1 audio needs a firmware file called `audios.bin`. This file is not included in the repository and is not redistributed with release builds unless you have verified you have the right to do so.

If you have the file, place it at `firmware/audios.bin` inside the cloned repository before building, or at `Contents/Resources/libfreenect/audios.bin` inside the built app bundle. The build and install scripts will stage it into the HAL bundle when present. Without it, audio will show as unavailable and the direct microphone toggle will stay off. Kinect v2 has no audio path in the current backend, so it will always show as unavailable.

See `DEPENDENCIES.md` for the full user supplied dependency note.

## Updating an existing clone

When you want to pull in new changes:

```bash
cd macKinect
git pull
```

If dependencies changed, rebuild them first, then rebuild the app:

```bash
cmake -S . -B build-control-center -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DLIBFREENECT_ROOT=/path/to/libfreenect \
  -DKINECT_LIBFREENECT2_ROOT=/path/to/libfreenect2
cmake --build build-control-center --target macKinect -j4
```

If you changed the `VERSION` file or switched branches, delete the old build folder first to avoid stale Info.plist caching:

```bash
rm -rf build-control-center
```

Then configure and build again as above.

## Making a distributable build

For a release style bundle that you can copy to another Mac:

```bash
./package-app.sh
```

This writes a DMG and a ZIP to `dist/` and a SHA256 checksum next to them. It signs the bundle if `MACOS_SIGN_IDENTITY` is set, otherwise it ad hoc signs.

A `.pkg` installer is not provided, and unsigned `.pkg` installer creation is not supported. Distribute the app package (ZIP or DMG).

Ad hoc signed builds run locally, but system extension activation and notarization require a real Apple Developer identity and provisioning.

## Troubleshooting

* **No Kinect detected** Make sure the sensor has external power, the USB cable is firmly seated, and try a different port. Kinect v2 must be on USB 3. Run `build-control-center/macKinect.app/Contents/MacOS/macKinect --list` to see if the backend finds anything at all.
* **Stream will not start** If Publish to macOS Apps is on, turn it off. That toggle hands the sensor to the system plugins and macKinect will not open it at the same time. Also try Refresh Devices and reconnect.
* **Scanner rejects frames or shows very few points** Check the Depth thumbnail in the scanner inspector. Keep the object inside the Near and Far scan range, usually 0.4 to 2.2 m. Frame alignment needs at least half of the object to overlap the previous view. If the Depth thumbnail stays black and all depth pixels are zero, check that the depth lens and IR projector are not blocked and reconnect the sensor.
* **Microphone stays off** Kinect v1 needs `audios.bin` in the right place. Kinect v2 has no microphone in this backend. Make sure the sensor is connected and streaming before toggling the microphone.
* **Camera extension shows Bundled but not Active** This is expected on ad hoc builds. It needs a paid Apple Developer program membership, a Camera Extension entitlement, and user approval in System Settings. Until then, use OBS Virtual Camera.
* **Build fails with missing libfreenect** CMake is not finding your checkouts. Pass `-DLIBFREENECT_ROOT` and `-DKINECT_LIBFREENECT2_ROOT` with absolute paths to the source directories, not the `build` subfolders, and delete the old build folder before reconfiguring.
* **Swift compiler cannot load standard library** Your Command Line Tools SDK is out of sync with the Swift toolchain. Run `xcode-select --install` again or set `SDKROOT` to the SDK that matches your tools, for example `/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk`.
* **`codesign --verify` fails with unsealed contents** Delete Finder metadata with `xattr -cr` on the bundle and rebuild. The package scripts already do this.

If you hit a bug that is not listed here, please open an issue with macOS version, Kinect model, how you built, and the output of `--integration-status`.

## Known limitations and help wanted

macKinect works well for local preview, capture and OBS virtual camera streaming, but several parts are incomplete or need more real-hardware testing. This section is honest about what does not work yet.

* **Native camera publishing needs signing and approval.** The camera extension only activates with a valid Apple Developer identity, provisioning profile and the Camera Extension entitlement, plus approval in System Settings. Ad hoc builds may be ignored by macOS even when the HAL is installed in `~/Library`. The legacy DAL plugin was removed and is unsupported. Use OBS Virtual Camera as the reliable camera path unless `--integration-status` reports the camera extension as active.
* **Kinect v1 audio needs a firmware file.** The direct microphone path and the system HAL need a user-supplied `audios.bin`. Kinect v2 has no audio implementation in this backend, so the microphone is unavailable on v2.
* **Kinect v1 motor and LED controls are disabled.** The motor subdevice can crash on current macOS/libusb setups, so the backend no longer claims `FREENECT_DEVICE_MOTOR`. Tilt and LED controls will not move the sensor until that libfreenect path is made reliable.
* **Tracking is not a native Kinect skeleton.** Face, body and hand poses come from Apple Vision on RGB. Depth fusion lifts 2D joints to 3D, and estimated trackers fill gaps when Vision misses body parts; accuracy is limited by the RGB view, lighting and calibration. OSC tracker export targets VRChat-style receivers but needs more testing with real avatars and OSC listeners.
* **3D scanning needs a clear depth view and overlapping views.** Automatic frame alignment is best-effort and can reject or drift on fast motion, repeated textures or large viewpoint changes. Full object scans need views from around the object; sparse or one-sided clouds can produce rough meshes or holes. Point cloud and mesh export formats are implemented, but live scan quality and alignment still need validation on more physical sensors.
* **Release signing is ad hoc unless a signing identity is provided.** Release ZIP/DMG assets are not notarized unless built with an Apple Developer identity. On another Mac, right-click Open or clear the quarantine flag if Gatekeeper blocks the app. No `.pkg` installer is built; unsigned `.pkg` installers are not supported.
* **Hardware coverage is small.** Kinect v1 and v2 behavior differs across macOS releases, USB controllers and firmware revisions. Several features are built from SDK expectations and need broader device testing.

Help is wanted. If you can test a sensor, fix one of these gaps, improve documentation or add a regression test, please open an issue or pull request. Bug reports with macOS version, Kinect model, steps to reproduce and `--integration-status` output are very useful.

## How to contribute

This is a hardware project and real device testing is the most valuable contribution.

* Try different Kinect models and macOS versions and report what works
* Test camera extension activation and microphone publishing end to end
* Try 3D scans and suggest ICP tuning improvements
* Compare tracking accuracy on RGB versus infrared and test OSC export with a real receiver
* If you fix something, please upstream it rather than keeping a local workaround

Before you contribute code, read `CONTRIBUTORS.md` and `THIRD_PARTY_NOTICES.md` so attribution stays correct.

## Licensing

First party project code is released under the MIT License, see `LICENSE`.

Bundled runtime libraries and any optional third party source checkouts keep their own licenses. See `THIRD_PARTY_NOTICES.md`, `DEPENDENCIES.md` and the `licenses` directory for libusb under LGPL 2.1 and libjpeg-turbo under IJG, BSD and zlib terms.

## Support

If this project is useful, you can support the maintainer at https://buymeacoffee.com/einnovoeg.

Support links are also listed in `README.md`, `CONTRIBUTORS.md` and `.github/FUNDING.yml`.
