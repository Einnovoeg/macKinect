#!/usr/bin/env bash
set -euo pipefail
umask 022

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="${SCRIPT_DIR}/build-control-center"
APP_BUNDLE=""

if [[ $# -gt 0 ]]; then
  if [[ -d "$1" && "$1" == *.app ]]; then
    APP_BUNDLE="$1"
  elif [[ -d "$1/macKinect.app" ]]; then
    APP_BUNDLE="$1/macKinect.app"
  fi
fi

if [[ -z "${APP_BUNDLE}" && -d "${SCRIPT_DIR}/macKinect.app" ]]; then
  APP_BUNDLE="${SCRIPT_DIR}/macKinect.app"
fi

if [[ -z "${APP_BUNDLE}" ]]; then
  APP_BUNDLE="${BUILD_DIR}/macKinect.app"
fi

HAL_SRC="${APP_BUNDLE}/Contents/PlugIns/HAL/KinectAudioHAL.driver"
if [[ ! -d "${HAL_SRC}" && -d "${BUILD_DIR}/KinectAudioHAL.driver" ]]; then
  HAL_SRC="${BUILD_DIR}/KinectAudioHAL.driver"
fi
if [[ ! -d "${HAL_SRC}" && -d "${APP_BUNDLE}/Contents/PlugIns/HAL/KinectAudioHAL.driver" ]]; then
  HAL_SRC="${APP_BUNDLE}/Contents/PlugIns/HAL/KinectAudioHAL.driver"
fi

DAL_SRC="${APP_BUNDLE}/Contents/PlugIns/DAL/KinectCameraDAL.plugin"
if [[ ! -d "${DAL_SRC}" && -d "${BUILD_DIR}/KinectCameraDAL.plugin" ]]; then
  DAL_SRC="${BUILD_DIR}/KinectCameraDAL.plugin"
fi
APP_FRAMEWORKS_DIR="${APP_BUNDLE}/Contents/Frameworks"
APP_FIRMWARE_PATH="${APP_BUNDLE}/Contents/Resources/libfreenect/audios.bin"
SYSTEM_CAMERA_STREAM="$(
  /usr/bin/defaults read com.mackinect.integration SystemCameraStream 2>/dev/null || echo 0
)"
SYSTEM_MIC_MODE="$(
  /usr/bin/defaults read com.mackinect.integration SystemMicrophoneMode 2>/dev/null || echo 0
)"
CODESIGN_IDENTITY="-"
IS_ADHOC=1

if [[ -d "${APP_BUNDLE}" ]]; then
  APP_AUTHORITY="$(/usr/bin/codesign -dv --verbose=2 "${APP_BUNDLE}" 2>&1 | /usr/bin/awk -F= '/^Authority=/{print $2; exit}')"
  if [[ -n "${APP_AUTHORITY}" ]]; then
    CODESIGN_IDENTITY="${APP_AUTHORITY}"
    IS_ADHOC=0
  fi
fi

if [[ "${CODESIGN_IDENTITY}" == "-" && -d "${HAL_SRC}" ]]; then
  HAL_AUTHORITY="$(/usr/bin/codesign -dv --verbose=2 "${HAL_SRC}" 2>&1 | /usr/bin/awk -F= '/^Authority=/{print $2; exit}')"
  if [[ -n "${HAL_AUTHORITY}" ]]; then
    CODESIGN_IDENTITY="${HAL_AUTHORITY}"
    IS_ADHOC=0
  fi
fi

CAN_PROMPT_SUDO=0
if [[ -t 0 && -t 1 ]]; then
  CAN_PROMPT_SUDO=1
fi

# Ad-hoc builds install into the current user's ~/Library, matching the app's
# Install Integration flow. Signed builds install into /Library with sudo.
if [[ "${IS_ADHOC}" -eq 1 ]]; then
  HAL_DST="${HOME}/Library/Audio/Plug-Ins/HAL/KinectAudioHAL.driver"
  DAL_DST="${HOME}/Library/CoreMediaIO/Plug-Ins/DAL/KinectCameraDAL.plugin"
  INTEGRATION_PREFS_PATH="${HOME}/Library/Preferences/com.mackinect.integration.plist"
else
  HAL_DST="/Library/Audio/Plug-Ins/HAL/KinectAudioHAL.driver"
  DAL_DST="/Library/CoreMediaIO/Plug-Ins/DAL/KinectCameraDAL.plugin"
  INTEGRATION_PREFS_PATH="/Library/Preferences/com.mackinect.integration.plist"
fi

run_install() {
  if [[ "${IS_ADHOC}" -eq 1 ]]; then
    "$@"
    return $?
  fi
  if [[ "${CAN_PROMPT_SUDO}" -eq 1 ]]; then
    sudo -- "$@"
    return $?
  fi
  return 1
}

TMP_HAL_ROOT=""
TMP_DAL_ROOT=""
cleanup() {
  [[ -n "${TMP_DAL_ROOT}" ]] && rm -rf "${TMP_DAL_ROOT}"
  [[ -n "${TMP_HAL_ROOT}" ]] && rm -rf "${TMP_HAL_ROOT}"
}
trap cleanup EXIT

if [[ ! -d "${HAL_SRC}" ]]; then
  echo "HAL source bundle not found." >&2
  echo "Checked app: ${APP_BUNDLE}" >&2
  echo "Checked fallback build path: ${BUILD_DIR}/KinectAudioHAL.driver" >&2
  exit 1
fi

if [[ "${IS_ADHOC}" -eq 0 && "${CAN_PROMPT_SUDO}" -ne 1 ]]; then
  echo "Cannot prompt for sudo in this non-interactive shell." >&2
  echo "Run this script from an interactive Terminal session so dependency fixups are applied:" >&2
  echo "  \"${SCRIPT_DIR}/install-system-integration.sh\" \"${APP_BUNDLE}\"" >&2
  exit 2
fi

if [[ "${IS_ADHOC}" -eq 1 ]]; then
  echo "Ad-hoc signed build: installing into ~/Library without sudo."
  echo "macOS may still ignore ad-hoc HAL/DAL bundles. Use OBS Virtual Camera as the camera fallback."
fi

echo "Installing Audio HAL:"
echo "  ${HAL_SRC}"
echo "  -> ${HAL_DST}"
echo "  signing identity: ${CODESIGN_IDENTITY}"
TMP_BASE_DIR="${TMPDIR:-/tmp}"
TMP_HAL_ROOT="$(mktemp -d "${TMP_BASE_DIR%/}/KinectAudioHAL-install.XXXXXX")"
TMP_HAL="${TMP_HAL_ROOT}/KinectAudioHAL.driver"
TMP_HAL_FRAMEWORKS="${TMP_HAL}/Contents/Frameworks"
TMP_HAL_BIN="${TMP_HAL}/Contents/MacOS/KinectAudioHAL"
/usr/bin/ditto "${HAL_SRC}" "${TMP_HAL}"

if [[ -d "${APP_FRAMEWORKS_DIR}" ]]; then
  mkdir -p "${TMP_HAL_FRAMEWORKS}"
  for pattern in "libfreenect*.dylib" "libusb-1.0*.dylib" "libturbojpeg*.dylib"; do
    for lib in "${APP_FRAMEWORKS_DIR}"/${pattern}; do
      [[ -e "${lib}" ]] || continue
      /usr/bin/ditto "${lib}" "${TMP_HAL_FRAMEWORKS}/$(basename "${lib}")"
    done
  done
fi

if [[ -f "${APP_FIRMWARE_PATH}" ]]; then
  mkdir -p "${TMP_HAL}/Contents/Resources/libfreenect"
  /usr/bin/ditto "${APP_FIRMWARE_PATH}" "${TMP_HAL}/Contents/Resources/libfreenect/audios.bin"
fi

if [[ -f "${TMP_HAL_BIN}" ]]; then
  /usr/bin/install_name_tool -add_rpath "@loader_path/../Frameworks" "${TMP_HAL_BIN}" >/dev/null 2>&1 || true
  for dep in "${TMP_HAL_FRAMEWORKS}"/libfreenect*.dylib "${TMP_HAL_FRAMEWORKS}"/libusb-1.0*.dylib "${TMP_HAL_FRAMEWORKS}"/libturbojpeg*.dylib; do
    [[ -e "${dep}" ]] || continue
    dep_base="$(basename "${dep}")"
    /usr/bin/install_name_tool -change "@executable_path/../Frameworks/${dep_base}" "@rpath/${dep_base}" "${TMP_HAL_BIN}" || true
  done
  /usr/bin/install_name_tool -change "/opt/homebrew/opt/libusb/lib/libusb-1.0.0.dylib" "@rpath/libusb-1.0.0.dylib" "${TMP_HAL_BIN}" || true
  /usr/bin/install_name_tool -change "/opt/homebrew/opt/jpeg-turbo/lib/libturbojpeg.0.dylib" "@rpath/libturbojpeg.0.dylib" "${TMP_HAL_BIN}" || true
fi

for lib in "${TMP_HAL_FRAMEWORKS}"/libfreenect*.dylib; do
  [[ -e "${lib}" ]] || continue
  base="$(basename "${lib}")"
  /usr/bin/install_name_tool -id "@loader_path/${base}" "${lib}" || true
  /usr/bin/install_name_tool -change "@executable_path/../Frameworks/libusb-1.0.0.dylib" "@loader_path/libusb-1.0.0.dylib" "${lib}" || true
done
for lib in "${TMP_HAL_FRAMEWORKS}"/libusb-1.0*.dylib "${TMP_HAL_FRAMEWORKS}"/libturbojpeg*.dylib; do
  [[ -e "${lib}" ]] || continue
  base="$(basename "${lib}")"
  /usr/bin/install_name_tool -id "@loader_path/${base}" "${lib}" || true
done

/usr/bin/codesign --force --deep --sign "${CODESIGN_IDENTITY}" --timestamp=none "${TMP_HAL}"
/usr/bin/codesign --verify --verbose=2 --deep "${TMP_HAL}"
run_install mkdir -p "$(dirname "${HAL_DST}")"
run_install rm -rf "${HAL_DST}"
run_install ditto "${TMP_HAL}" "${HAL_DST}"
rm -rf "${TMP_HAL_ROOT}"
TMP_HAL_ROOT=""

if [[ -d "${DAL_SRC}" ]]; then
  TMP_DAL_ROOT="$(mktemp -d "${TMP_BASE_DIR%/}/KinectCameraDAL-install.XXXXXX")"
  TMP_DAL="${TMP_DAL_ROOT}/KinectCameraDAL.plugin"
  TMP_DAL_FRAMEWORKS="${TMP_DAL}/Contents/Frameworks"
  TMP_DAL_BIN="${TMP_DAL}/Contents/MacOS/KinectCameraDAL"
  /usr/bin/ditto "${DAL_SRC}" "${TMP_DAL}"

  if [[ -d "${APP_FRAMEWORKS_DIR}" ]]; then
    mkdir -p "${TMP_DAL_FRAMEWORKS}"
    for pattern in "libfreenect.0*.dylib" "libfreenect2*.dylib" "libusb-1.0*.dylib" "libturbojpeg*.dylib"; do
      for lib in "${APP_FRAMEWORKS_DIR}"/${pattern}; do
        [[ -e "${lib}" ]] || continue
        /usr/bin/ditto "${lib}" "${TMP_DAL_FRAMEWORKS}/$(basename "${lib}")"
      done
    done
  fi

  if [[ -f "${TMP_DAL_BIN}" ]]; then
    /usr/bin/install_name_tool -add_rpath "@loader_path/../Frameworks" "${TMP_DAL_BIN}" >/dev/null 2>&1 || true
    /usr/bin/install_name_tool -change "/opt/homebrew/opt/libusb/lib/libusb-1.0.0.dylib" "@rpath/libusb-1.0.0.dylib" "${TMP_DAL_BIN}" || true
    /usr/bin/install_name_tool -change "/opt/homebrew/opt/jpeg-turbo/lib/libturbojpeg.0.dylib" "@rpath/libturbojpeg.0.dylib" "${TMP_DAL_BIN}" || true
  fi

  for lib in "${TMP_DAL_FRAMEWORKS}"/libfreenect*.dylib; do
    [[ -e "${lib}" ]] || continue
    base="$(basename "${lib}")"
    /usr/bin/install_name_tool -id "@loader_path/${base}" "${lib}" || true
    /usr/bin/install_name_tool -change "@executable_path/../Frameworks/libusb-1.0.0.dylib" "@loader_path/libusb-1.0.0.dylib" "${lib}" || true
  done
  for lib in "${TMP_DAL_FRAMEWORKS}"/libfreenect2*.dylib; do
    [[ -e "${lib}" ]] || continue
    base="$(basename "${lib}")"
    /usr/bin/install_name_tool -id "@loader_path/${base}" "${lib}" || true
    /usr/bin/install_name_tool -change "@executable_path/../Frameworks/libusb-1.0.0.dylib" "@loader_path/libusb-1.0.0.dylib" "${lib}" || true
    /usr/bin/install_name_tool -change "@executable_path/../Frameworks/libturbojpeg.0.dylib" "@loader_path/libturbojpeg.0.dylib" "${lib}" || true
  done
  for lib in "${TMP_DAL_FRAMEWORKS}"/libusb-1.0*.dylib "${TMP_DAL_FRAMEWORKS}"/libturbojpeg*.dylib; do
    [[ -e "${lib}" ]] || continue
    base="$(basename "${lib}")"
    /usr/bin/install_name_tool -id "@loader_path/${base}" "${lib}" || true
  done

  /usr/bin/codesign --force --deep --sign "${CODESIGN_IDENTITY}" --timestamp=none "${TMP_DAL}"
  /usr/bin/codesign --verify --verbose=2 --deep "${TMP_DAL}"

  echo "Installing Camera DAL plugin:"
  echo "  ${TMP_DAL}"
  echo "  -> ${DAL_DST}"
  run_install mkdir -p "$(dirname "${DAL_DST}")"
  run_install rm -rf "${DAL_DST}"
  run_install ditto "${TMP_DAL}" "${DAL_DST}"
  rm -rf "${TMP_DAL_ROOT}"
  TMP_DAL_ROOT=""
else
  echo "Camera DAL plugin not found at ${DAL_SRC}; skipping camera installation."
fi

echo "Writing shared integration preferences:"
echo "  camera stream: ${SYSTEM_CAMERA_STREAM}"
echo "  microphone mode: ${SYSTEM_MIC_MODE}"
run_install mkdir -p "$(dirname "${INTEGRATION_PREFS_PATH}")"
run_install /usr/bin/defaults write "${INTEGRATION_PREFS_PATH}" SystemCameraStream -int "${SYSTEM_CAMERA_STREAM}"
run_install /usr/bin/defaults write "${INTEGRATION_PREFS_PATH}" SystemMicrophoneMode -int "${SYSTEM_MIC_MODE}"

echo "Restarting audio/camera services..."
run_install killall coreaudiod || true
run_install killall VDCAssistant AppleCameraAssistant || true

if [[ "${IS_ADHOC}" -eq 1 ]]; then
  echo "Done. Log out or restart if CoreAudio does not pick up the user-domain plugin, then click 'Re-check integration status' in the app."
else
  echo "Done. Open the app and click 'Re-check integration status'."
fi
