#!/usr/bin/env bash
# Linux Mint installer for patjak/facetimehd FaceTime HD camera support.
#
# Based on the patjak/facetimehd wiki:
#   - Installation: https://github.com/patjak/facetimehd/wiki/Installation
#   - Calibration:  https://github.com/patjak/facetimehd/wiki/Extracting-the-sensor-calibration-files
#
# What this script does:
#   1. Installs build/extraction dependencies on Linux Mint/Ubuntu/Debian.
#   2. Downloads, extracts, and installs facetimehd firmware.
#   3. Extracts sensor calibration .dat files from AppleCamera64.exe in this directory.
#   4. Builds and installs the facetimehd kernel module with DKMS.
#   5. Blacklists bdc_pci, loads facetimehd, and enables loading at boot.
#
# Usage:
#   bash ./install-facetimehd-mint.sh
#   bash ./install-facetimehd-mint.sh --without-apple-camera
#
# Optional environment variables:
#   APPLE_CAMERA_EXE=/path/to/AppleCamera64.exe  Override calibration source file.
#   LOG_FILE=/path/to/install.log                Override log file path.
#   WORKDIR=/tmp/facetimehd-build                Override temporary build directory.
#   KEEP_WORKDIR=1                               Keep build/extraction files after success.
#   SKIP_CALIBRATION=1                           Install firmware/driver without calibration.
#   ALLOW_BAD_CALIBRATION=1                      Copy calibration files even if md5 differs.

set -Eeuo pipefail

DRIVER_REPO="https://github.com/patjak/facetimehd.git"
FIRMWARE_REPO="https://github.com/patjak/facetimehd-firmware.git"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
APPLE_CAMERA_EXE="${APPLE_CAMERA_EXE:-$SCRIPT_DIR/AppleCamera64.exe}"
LOG_FILE="${LOG_FILE:-$SCRIPT_DIR/facetimehd-install-$(date +%Y%m%d-%H%M%S).log}"
if [[ -n "${WORKDIR:-}" ]]; then
  WORKDIR_CREATED=0
  mkdir -p -- "$WORKDIR"
else
  WORKDIR="$(mktemp -d -t facetimehd-install.XXXXXX)"
  WORKDIR_CREATED=1
fi
KEEP_WORKDIR="${KEEP_WORKDIR:-0}"
SKIP_CALIBRATION="${SKIP_CALIBRATION:-0}"
ALLOW_BAD_CALIBRATION="${ALLOW_BAD_CALIBRATION:-0}"

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33mWARN: %s\033[0m\n' "$*" >&2; }
die() { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

usage() {
  cat <<EOF_USAGE
Usage:
  bash ./install-facetimehd-mint.sh [options]

Options:
  --apple-camera-exe PATH    Use a specific AppleCamera64.exe file.
  --skip-calibration         Install driver/firmware without AppleCamera64.exe.
  --without-apple-camera     Same as --skip-calibration.
  --allow-bad-calibration    Install calibration files even if md5 check fails.
  --keep-workdir             Keep temporary build/extraction files.
  --log-file PATH            Write the install log to PATH.
  -h, --help                 Show this help.

By default, calibration is enabled and the script expects:
  $SCRIPT_DIR/AppleCamera64.exe
EOF_USAGE
}

parse_args() {
  while (($#)); do
    case "$1" in
      --apple-camera-exe)
        shift
        [[ $# -gt 0 ]] || die "--apple-camera-exe requires a path"
        APPLE_CAMERA_EXE="$1"
        ;;
      --apple-camera-exe=*)
        APPLE_CAMERA_EXE="${1#*=}"
        ;;
      --skip-calibration|--without-apple-camera|--no-calibration)
        SKIP_CALIBRATION=1
        ;;
      --allow-bad-calibration)
        ALLOW_BAD_CALIBRATION=1
        ;;
      --keep-workdir)
        KEEP_WORKDIR=1
        ;;
      --log-file)
        shift
        [[ $# -gt 0 ]] || die "--log-file requires a path"
        LOG_FILE="$1"
        ;;
      --log-file=*)
        LOG_FILE="${1#*=}"
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown option: $1"
        ;;
    esac
    shift
  done
}

setup_logging() {
  local log_dir
  log_dir="$(dirname -- "$LOG_FILE")"
  mkdir -p -- "$log_dir"
  touch -- "$LOG_FILE" || die "Cannot write log file: $LOG_FILE"

  # Mirror everything printed by the script and child commands to both the
  # console and a persistent file. Keep stdout/stderr ordering easy to read by
  # combining them into one stream before tee.
  exec > >(tee -a "$LOG_FILE") 2>&1
  log "Logging output to $LOG_FILE"
}

check_inputs() {
  log "Checking installer inputs"
  if [[ "$SKIP_CALIBRATION" == "1" ]]; then
    warn "Calibration is disabled; AppleCamera64.exe is not required."
    return 0
  fi

  if [[ ! -s "$APPLE_CAMERA_EXE" ]]; then
    die "AppleCamera64.exe not found at '$APPLE_CAMERA_EXE'. Put it next to this script, pass --apple-camera-exe /path/to/AppleCamera64.exe, or run with --without-apple-camera to skip calibration."
  fi

  log "Found AppleCamera64.exe at $APPLE_CAMERA_EXE"
}

cleanup() {
  if [[ "${KEEP_WORKDIR}" != "1" && "${WORKDIR_CREATED:-0}" == "1" && -n "${WORKDIR:-}" && -d "${WORKDIR}" ]]; then
    rm -rf -- "${WORKDIR}"
  fi
}
trap cleanup EXIT

run_sudo() {
  if [[ "${EUID}" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Required command not found after dependency install: $1"
}

firmware_base_dir() {
  if [[ -d /usr/lib/firmware ]]; then
    printf '%s\n' /usr/lib/firmware
  else
    printf '%s\n' /lib/firmware
  fi
}

check_platform() {
  log "Checking platform"
  [[ -r /etc/os-release ]] || die "Cannot read /etc/os-release"
  # shellcheck disable=SC1091
  . /etc/os-release

  case "${ID:-}:${ID_LIKE:-}" in
    linuxmint:*|ubuntu:*|debian:*|*:debian*|*:ubuntu*) ;;
    *) warn "This script is tuned for Linux Mint/Ubuntu/Debian, detected ID='${ID:-unknown}' ID_LIKE='${ID_LIKE:-unknown}'. Continuing anyway." ;;
  esac

  local kernel major minor
  kernel="$(uname -r)"
  major="${kernel%%.*}"
  minor="${kernel#*.}"
  minor="${minor%%.*}"
  if (( major < 4 || (major == 4 && minor < 4) )); then
    die "facetimehd requires Linux kernel 4.4 or newer; running ${kernel}"
  fi

  if command -v mokutil >/dev/null 2>&1 && mokutil --sb-state 2>/dev/null | grep -qi enabled; then
    warn "Secure Boot appears enabled. DKMS may build successfully but modprobe can fail unless you sign/enroll the module or disable Secure Boot."
  fi
}

install_dependencies() {
  log "Installing Linux Mint/Ubuntu build and extraction dependencies"
  need_cmd apt-get
  if [[ "${EUID}" -ne 0 ]]; then
    need_cmd sudo
  fi

  run_sudo apt-get update
  run_sudo apt-get install -y \
    ca-certificates \
    curl \
    xz-utils \
    cpio \
    git \
    make \
    gcc \
    build-essential \
    dkms \
    kmod \
    libssl-dev

  if ! run_sudo apt-get install -y "linux-headers-$(uname -r)"; then
    warn "Could not install exact headers linux-headers-$(uname -r); trying linux-headers-generic."
    run_sudo apt-get install -y linux-headers-generic || warn "Kernel headers still not installed. DKMS build may fail until matching headers are installed."
  fi

  if ! command -v unrar >/dev/null 2>&1; then
    if ! run_sudo apt-get install -y unrar; then
      warn "Package 'unrar' was not available; trying 'unar' as a fallback extractor."
      run_sudo apt-get install -y unar || true
    fi
  fi

  need_cmd git
  need_cmd make
  need_cmd dkms
  need_cmd curl
  need_cmd xzcat
  need_cmd cpio
}

clone_or_update() {
  local repo="$1"
  local dir="$2"

  if [[ -d "$dir/.git" ]]; then
    log "Updating $(basename "$dir")"
    git -C "$dir" fetch --depth 1 origin master
    git -C "$dir" reset --hard origin/master
  else
    log "Cloning $(basename "$dir")"
    git clone --depth 1 "$repo" "$dir"
  fi
}

install_firmware() {
  local dir="$WORKDIR/facetimehd-firmware"
  clone_or_update "$FIRMWARE_REPO" "$dir"

  log "Building FaceTimeHD firmware"
  make -C "$dir"

  log "Installing firmware.bin"
  run_sudo make -C "$dir" install

  local fw_dir
  fw_dir="$(firmware_base_dir)/facetimehd"
  [[ -s "$fw_dir/firmware.bin" ]] || die "firmware.bin was not installed to $fw_dir"
}

extract_apple_camera_sys() {
  local exe="$1"
  local out_dir="$2"
  local sys extract_status=0

  mkdir -p -- "$out_dir"

  if command -v unrar >/dev/null 2>&1; then
    unrar x -o+ "$exe" "$out_dir/" >/dev/null || extract_status=$?
  elif command -v unar >/dev/null 2>&1; then
    unar -f -o "$out_dir" "$exe" >/dev/null || extract_status=$?
  elif command -v bsdtar >/dev/null 2>&1; then
    bsdtar -xf "$exe" -C "$out_dir" || extract_status=$?
  elif command -v 7z >/dev/null 2>&1; then
    # Some p7zip builds cannot extract this old RAR SFX archive; keep this as last fallback.
    7z x -y -o"$out_dir" "$exe" >/dev/null || extract_status=$?
  else
    die "No extractor found. Install 'unrar' and rerun."
  fi

  if (( extract_status != 0 )); then
    warn "Extractor returned exit status $extract_status; checking whether AppleCamera.sys was still produced."
  fi

  sys="$(find "$out_dir" -type f -iname 'AppleCamera.sys' -print -quit)"
  [[ -n "$sys" && -s "$sys" ]] || die "Could not extract AppleCamera.sys from $exe. Install 'unrar' and rerun."
  printf '%s\n' "$sys"
}

install_calibration() {
  if [[ "$SKIP_CALIBRATION" == "1" ]]; then
    warn "Skipping calibration because SKIP_CALIBRATION=1"
    return 0
  fi

  log "Extracting sensor calibration files from AppleCamera64.exe"
  [[ -s "$APPLE_CAMERA_EXE" ]] || die "AppleCamera64.exe not found at '$APPLE_CAMERA_EXE'. Put it next to this script or set APPLE_CAMERA_EXE=/path/to/AppleCamera64.exe"

  local extract_dir cal_dir sys fw_dir bad=0
  extract_dir="$WORKDIR/applecamera-extract"
  cal_dir="$WORKDIR/calibration"
  mkdir -p -- "$cal_dir"

  sys="$(extract_apple_camera_sys "$APPLE_CAMERA_EXE" "$extract_dir")"

  # Offsets/checksums from the patjak calibration wiki page.
  dd bs=1 skip=1663920 count=33060 if="$sys" of="$cal_dir/9112_01XX.dat" status=none
  dd bs=1 skip=1644880 count=19040 if="$sys" of="$cal_dir/1771_01XX.dat" status=none
  dd bs=1 skip=1606800 count=19040 if="$sys" of="$cal_dir/1871_01XX.dat" status=none
  dd bs=1 skip=1625840 count=19040 if="$sys" of="$cal_dir/1874_01XX.dat" status=none

  log "Verifying calibration checksums"
  cat > "$cal_dir/expected.md5" <<'MD5'
a1831db76ebd83e45a016f8c94039406  1771_01XX.dat
017996a51c95c6e11bc62683ad1f356b  1871_01XX.dat
3c3cdc590e628fe3d472472ca4d74357  1874_01XX.dat
479ae9b2b7ab018d63843d777a3886d1  9112_01XX.dat
MD5

  if ! (cd "$cal_dir" && md5sum -c expected.md5); then
    bad=1
  fi

  if (( bad )) && [[ "$ALLOW_BAD_CALIBRATION" != "1" ]]; then
    die "Calibration checksum mismatch. Your AppleCamera64.exe may be a different version. Not installing .dat files. Set ALLOW_BAD_CALIBRATION=1 only if you know these files are correct."
  elif (( bad )); then
    warn "Calibration checksum mismatch ignored because ALLOW_BAD_CALIBRATION=1"
  fi

  fw_dir="$(firmware_base_dir)/facetimehd"
  log "Installing calibration .dat files to $fw_dir"
  run_sudo install -dm755 "$fw_dir"
  run_sudo install -m644 "$cal_dir"/*.dat "$fw_dir/"
}

install_driver_dkms() {
  local dir src module version
  dir="$WORKDIR/facetimehd"
  clone_or_update "$DRIVER_REPO" "$dir"

  module="$(awk -F= '/^PACKAGE_NAME=/{gsub(/\"/, "", $2); print $2}' "$dir/dkms.conf")"
  version="$(awk -F= '/^PACKAGE_VERSION=/{gsub(/\"/, "", $2); print $2}' "$dir/dkms.conf")"
  [[ -n "$module" && -n "$version" ]] || die "Could not read PACKAGE_NAME/PACKAGE_VERSION from dkms.conf"
  src="/usr/src/${module}-${version}"

  log "Installing $module $version with DKMS"
  if dkms status -m "$module" -v "$version" 2>/dev/null | grep -q "^${module}/${version}"; then
    warn "Removing existing DKMS registration for ${module}/${version} before reinstalling."
    run_sudo dkms remove -m "$module" -v "$version" --all || true
  fi

  run_sudo rm -rf -- "$src"
  run_sudo install -dm755 "$src"
  (cd "$dir" && tar --exclude .git -cf - .) | run_sudo tar -xf - -C "$src"

  run_sudo dkms add -m "$module" -v "$version"
  run_sudo dkms build -m "$module" -v "$version"
  run_sudo dkms install -m "$module" -v "$version"
  run_sudo depmod
}

configure_and_load() {
  log "Configuring module loading"
  printf 'blacklist bdc_pci\n' | run_sudo tee /etc/modprobe.d/blacklist-facetimehd.conf >/dev/null
  printf 'facetimehd\n' | run_sudo tee /etc/modules-load.d/facetimehd.conf >/dev/null

  log "Loading facetimehd module"
  run_sudo modprobe -r bdc_pci 2>/dev/null || true
  run_sudo modprobe -r facetimehd 2>/dev/null || true

  if ! run_sudo modprobe facetimehd; then
    warn "modprobe facetimehd failed. Recent kernel messages follow:"
    run_sudo dmesg | tail -80 >&2 || true
    die "Driver installed but did not load. Check Secure Boot/module signing, matching kernel headers, and dmesg output."
  fi

  log "Checking loaded module and video devices"
  lsmod | grep -E '^facetimehd\b' || warn "facetimehd is not visible in lsmod even though modprobe returned success."
  ls -l /dev/video* 2>/dev/null || warn "No /dev/video* device is visible yet. Try rebooting, then check: dmesg | grep -i facetimehd"
}

main() {
  parse_args "$@"
  setup_logging
  check_inputs
  check_platform
  install_dependencies
  install_firmware
  install_calibration
  install_driver_dkms
  configure_and_load

  cat <<EOF_DONE

FaceTimeHD install finished.

Suggested camera tests:
  sudo apt-get install -y cheese v4l-utils
  cheese
  v4l2-ctl --list-devices

If the camera is missing after reboot, inspect:
  dmesg | grep -i facetimehd
  dkms status facetimehd

Full installer log: $LOG_FILE
Build directory: $WORKDIR
EOF_DONE
}

main "$@"
