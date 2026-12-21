# macKinect

macKinect is a macOS app for Microsoft Kinect v1 and Kinect v2 sensors. It handles live preview, image and video capture, 3D scanning, Apple Vision tracking with OSC output, and optional system audio and camera integration.

Current version: 2.5.0.

The app is usable for live preview, capture and OBS virtual camera streaming. Some hardware features are still incomplete. See [Known limitations and help wanted](#known-limitations-and-help-wanted).

## Features

- Connects to Kinect v1 and Kinect v2 over USB.
- Live preview of RGB, infrared and depth streams.
- Still capture as JPEG, PNG or TIFF, and video recording to `.mov`.
- 3D Scanner workspace: capture aligned depth and color frames, clean the point cloud, build and smooth a mesh, and export PLY, OBJ, STL or XYZ in meters, millimeters or centimeters.
- Saves scans under `Pictures/KinectCaptures` with preview images and mesh data. You can reopen a saved scan later and keep cleaning it.
- Restores the last workspace, scanner step and scan session on launch.
- Apple Vision face, body and hand tracking, with depth fusion and OSC output to VRChat or another OSC listener.
- Camera controls where the hardware supports them: mirror, exposure, white balance, near mode and IR brightness. Tilt and LED are disabled.
- OBS Virtual Camera output over Syphon.
- Optional system microphone (CoreAudio HAL) and camera (Camera Extension) publishing.

## Requirements

- macOS 12.3 or newer, Apple Silicon or Intel.
- A Kinect v1 or v2 sensor with its power supply. Kinect v2 needs a USB 3 port.
- For building: Xcode Command Line Tools, CMake 3.15 or newer, and `pkg-config`, `libusb` and `jpeg-turbo`. Ninja is recommended.

## Install a prebuilt app

Download the latest ZIP or DMG from the [Releases](https://github.com/Einnovoeg/macKinect/releases) page and check the SHA256 file in the same folder:

```bash
shasum -a 256 -c macKinect-*.sha256.txt
```

Unzip or mount the DMG, then copy `macKinect.app` to `/Applications` or `~/Applications`.

The release builds are ad hoc signed and not notarized. macOS may block the first launch. Right-click the app and choose Open, or clear the quarantine flag:

```bash
xattr -dr com.apple.quarantine /Applications/macKinect.app
```

The prebuilt release packages are arm64 only.

## Build from source

### 1. Install the build tools

```bash
xcode-select --install
brew install cmake ninja pkg-config libusb jpeg-turbo
```

### 2. Get libfreenect and libfreenect2

macKinect uses `libfreenect` for Kinect v1 and `libfreenect2` for Kinect v2. These are not stored in this repository. Clone them inside the project folder; git ignores both folders.

```bash
git clone https://github.com/Einnovoeg/macKinect.git
cd macKinect

git clone --depth 1 --branch v0.7.5 https://github.com/OpenKinect/libfreenect.git libfreenect
cmake -S libfreenect -B libfreenect/build -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_EXAMPLES=OFF -DBUILD_CPP=OFF -DBUILD_C_SYNC=OFF
cmake --build libfreenect/build -j4

git clone --depth 1 --branch v0.2.1 https://github.com/OpenKinect/libfreenect2.git libfreenect2
```

The main build compiles `libfreenect2` from its source tree.

If you keep the libraries somewhere else, pass their paths to CMake:

```bash
-DLIBFREENECT_ROOT=/path/to/libfreenect
-DKINECT_LIBFREENECT2_ROOT=/path/to/libfreenect2
```

### 3. Build and test

```bash
./run-test.sh
```

This configures CMake, builds `build-smoke/macKinect.app`, and runs `--help`, `--version`, `--list`, `--integration-status` and `--doctor`. No Kinect is needed for this check.

To build a normal local app and launch it:

```bash
./run-gui.sh
```

Or run the CMake steps by hand:

```bash
cmake -S . -B build-control-center -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build-control-center --target macKinect -j4
open build-control-center/macKinect.app
```

## Command line options

Run the binary inside the app bundle:

```bash
build-control-center/macKinect.app/Contents/MacOS/macKinect --help
build-control-center/macKinect.app/Contents/MacOS/macKinect --version
build-control-center/macKinect.app/Contents/MacOS/macKinect --list
build-control-center/macKinect.app/Contents/MacOS/macKinect --integration-status
build-control-center/macKinect.app/Contents/MacOS/macKinect --doctor
```

- `--list` shows connected Kinect devices.
- `--integration-status` shows the state of the audio HAL, camera extension and OBS virtual camera.
- `--doctor` prints macOS, app, signing, backend, plugin and device state. It hides serial numbers and personal paths, so you can attach the output to a bug report.

## Using the app

The window has a sidebar with six workspaces, a device picker and Connect button in the toolbar, and a status bar at the bottom.

- **Live**: connect a sensor and preview RGB, infrared or depth. Start a stream, capture an image or record video from the top bar. The inspector has device, stream, microphone and OBS Virtual Camera controls.
- **Capture**: a live viewfinder with optional composition guides, still and video controls, output format and quality settings, and a preview of the last capture.
- **3D Scanner**: three steps called Capture, Clean up and Export. Capture shows a live sensor view or a picture-in-picture inset beside the point cloud. Clean up has undo/redo, outlier removal, floor removal, largest-part isolation, crop box and voxel downsampling. Export builds and smooths a mesh and writes the result. Use **Open scan…** or the **Saved scans** list to reopen an earlier session.
- **Tracking**: Apple Vision face, body and hand tracking, with optional depth fusion, estimated trackers and OSC host, port and tracker controls.
- **Camera & Device**: hardware camera controls that the connected sensor supports.
- **System**: integration status, install integration, publish to macOS apps, refresh status, shared settings and release hardware.

In the scanner viewport, drag to orbit, right-drag to pan, scroll or pinch to zoom, and press F to fit the model. The top-right buttons switch between Points and Mesh, choose Color, Clay or Height style, toggle the grid and fit the view. When crop editing is on, the crop box appears in the viewport and the bounds are in the inspector.

Scans are saved under `Pictures/KinectCaptures`. Each session folder holds `session.json`, `scan-point-cloud.ply`, `scan-mesh.bin` when a mesh has been built, and a `views/` folder with JPEG previews of accepted frames.

## System camera and microphone

macKinect can publish the Kinect to other macOS apps. This is separate from the preview inside macKinect.

- **KinectAudioHAL.driver** is a CoreAudio HAL plugin. It provides a Kinect v1 microphone. Kinect v2 audio is not implemented.
- **com.mackinect.app.cameraextension.systemextension** is the Camera Extension. It only activates with an Apple Developer signing identity, a provisioning profile with the System Extension capability, and approval in System Settings under General > Login Items & Extensions > Camera Extensions.

The old CoreMediaIO DAL plugin is removed and unsupported. Use the Camera Extension or OBS Virtual Camera.

To install the audio HAL, open the System workspace and click Install Integration, or run:

```bash
./install-system-integration.sh
```

Signed builds install to `/Library` with administrator approval. Ad hoc builds install to `~/Library` without sudo, but macOS may ignore ad hoc signed plugins. Check status with `--integration-status`.

Turn off Publish to macOS Apps when you want to use the sensor directly in macKinect.

### Kinect v1 audio firmware

Kinect v1 audio needs `audios.bin`. This file is not included in the repository or release packages. If you have the right to use it, put it at `firmware/audios.bin` before building, or at `Contents/Resources/libfreenect/audios.bin` inside the built app. The build and install scripts copy it into the HAL bundle when it is present. Without it, audio stays unavailable.

See `DEPENDENCIES.md` and `THIRD_PARTY_NOTICES.md` for details.

## OBS Virtual Camera

OBS is the most reliable webcam path on current macOS versions.

1. Install [OBS Studio](https://obsproject.com) as `/Applications/OBS.app`.
2. In macKinect, open Live and click Launch OBS Virtual Camera. This creates an OBS scene collection named `macKinect` with a Syphon source named `Kinect Camera`, scaled to 1920x1080 with the full frame visible, and starts the OBS virtual camera.
3. Keep the macKinect preview streaming.
4. In another app, choose OBS Virtual Camera as the camera.

## Package a release build

```bash
./package-app.sh
```

This builds the app and writes a ZIP, a DMG and a SHA256 checksum file to `dist/`. The app is ad hoc signed unless `MACOS_SIGN_IDENTITY` is set. No `.pkg` installer is built.

## Troubleshooting

- **No Kinect detected**: check the power supply and USB cable, try another port, and use USB 3 for Kinect v2. Run `--list`.
- **Stream will not start**: turn off Publish to macOS Apps, refresh devices, and reconnect the sensor.
- **Scanner rejects frames or finds few points**: keep the object inside the scan range (about 0.4 to 2.2 m) and overlap each view with the previous one. Check the Depth thumbnail. If depth is fully black, check the lens and IR projector and reconnect the sensor.
- **Microphone stays off**: Kinect v1 needs `audios.bin`. Kinect v2 has no audio support.
- **Camera Extension shows Bundled but not Active**: this is normal for ad hoc builds. It needs an Apple Developer identity, provisioning profile and user approval. Use OBS Virtual Camera until it is active.
- **CMake cannot find libfreenect**: pass `-DLIBFREENECT_ROOT` and `-DKINECT_LIBFREENECT2_ROOT` as absolute paths to the source folders, delete the build folder, and configure again.
- **Build fails with Swift standard library errors**: run `xcode-select --install` again to sync the command line tools.
- **`codesign --verify` reports unsealed contents**: run `xattr -cr` on the app bundle and rebuild. The package scripts do this already.

## Known limitations and help wanted

- **Hardware testing is incomplete.** Live Kinect v1 depth returned no data on the test machine used for 2.5.0, while RGB and IR worked. Device discovery, streaming, capture, scanning, tracking, audio and system publishing still need testing on more real sensors, Macs and macOS versions.
- **Camera publishing needs signing and approval.** The Camera Extension needs a paid Apple Developer identity, a provisioning profile and user approval. Ad hoc signed HAL bundles may be ignored by macOS. Use OBS Virtual Camera until the extension is active.
- **Kinect v1 audio needs `audios.bin`.** Kinect v2 audio is not implemented.
- **Tilt and LED controls are disabled.** The motor path can crash with current libfreenect and libusb setups, so the backend does not claim the motor subdevice.
- **Tracking is not a native Kinect skeleton.** Poses come from Apple Vision on the RGB stream. Depth fusion adds 3D positions, and estimated trackers fill gaps. Results depend on lighting, framing and calibration. OSC output needs more testing with real receivers.
- **Scanning needs good overlapping views.** Frame alignment can reject frames or drift on fast movement, repeated textures or large viewpoint changes. One-sided or sparse scans can produce rough meshes or holes.
- **Release builds are ad hoc signed and not notarized.** Prebuilt packages are arm64 only.
- **The GitHub build check has no Kinect hardware.** It verifies the build, package layout, signatures, checksums and `--doctor` output only.

Help is wanted. Please test with a real sensor and report what works and what fails. Open an issue with your macOS version, Mac model, Kinect model, steps to reproduce, and the output of `--doctor` and `--integration-status`. Pull requests for fixes, tuning and tests are welcome.

## Credits and license

First-party code is released under the [MIT License](LICENSE).

Third-party components keep their own licenses and attribution. See `THIRD_PARTY_NOTICES.md`, `DEPENDENCIES.md`, `CONTRIBUTORS.md` and the `licenses` folder. Required credit for libfreenect, libfreenect2, libusb and libjpeg-turbo is listed there.

If this project is useful, you can support it at [buymeacoffee.com/einnovoeg](https://buymeacoffee.com/einnovoeg).
