# Linux Mint FaceTimeHD installer

This directory contains `install-facetimehd-mint.sh`, a Linux Mint/Ubuntu/Debian installer for the Broadcom FaceTime HD webcam driver.

It follows the patjak wiki flow:

- Install/extract FaceTimeHD firmware.
- Extract sensor calibration `.dat` files from the local `AppleCamera64.exe`.
- Build/install the `facetimehd` driver with DKMS so it rebuilds on kernel updates.
- Blacklist `bdc_pci`, load `facetimehd`, and enable loading at boot.

## About `AppleCamera64.exe` and calibration

Keep `AppleCamera64.exe` next to `install-facetimehd-mint.sh`. The script checks
for it before installing anything, then extracts and installs calibration automatically.

To install without `AppleCamera64.exe` / calibration:

```bash
bash ./install-facetimehd-mint.sh --without-apple-camera
```

Reference: <https://github.com/patjak/facetimehd/wiki/Extracting-the-sensor-calibration-files>

## Run

```bash
bash ./install-facetimehd-mint.sh
```

If the Apple file is elsewhere:

```bash
APPLE_CAMERA_EXE=/path/to/AppleCamera64.exe bash ./install-facetimehd-mint.sh
```

The installer now writes a timestamped log next to the script while also printing the same output live in the terminal, for example `facetimehd-install-20260501-102030.log`. To choose a log path:

```bash
LOG_FILE=./facetimehd-install.log bash ./install-facetimehd-mint.sh
```

Useful options:

```bash
KEEP_WORKDIR=1 bash ./install-facetimehd-mint.sh          # keep temporary build files
SKIP_CALIBRATION=1 bash ./install-facetimehd-mint.sh      # install driver/firmware only
bash ./install-facetimehd-mint.sh --without-apple-camera # same, CLI option
ALLOW_BAD_CALIBRATION=1 bash ./install-facetimehd-mint.sh # override .dat md5 mismatch
```

## Test camera

After the script finishes:

```bash
sudo apt-get install -y cheese v4l-utils
cheese
v4l2-ctl --list-devices
```

If `sudo` reports that it needs a terminal to read your password, run the command
from a normal local terminal window instead of a non-interactive command runner.

If loading fails, check Secure Boot/module signing, matching kernel headers, and:

```bash
dmesg | grep -i facetimehd
dkms status facetimehd
```

## Sources

- https://github.com/patjak/facetimehd/wiki/Installation
- https://github.com/patjak/facetimehd/wiki/Extracting-the-sensor-calibration-files
- https://github.com/patjak/facetimehd
- https://github.com/patjak/facetimehd-firmware
