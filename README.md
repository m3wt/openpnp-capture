![OpenPNP Logo](https://raw.githubusercontent.com/openpnp/openpnp-logo/develop/logo_small.png)

# openpnp-capture
OpenPnP Capture is a cross platform video capture library for C with a focus on machine vision. Its goals are:

* Native camera access on Windows, Linux and Mac. Implemented with DirectShow, V4L2 and AVFoundation respectively.
* Named device enumeration.
* Strong, repeatable, unique IDs.
* Format control with support for at least YUV and MJPEG. Compressed formats such as MJPEG allow the use of multiple USB cameras on a hub or root controller.
* Auto and manual exposure control.
* Auto and manual focus control.
* Simple, common C wrapper for the listed APIs.


# Features
| Feature                  |  Windows   |    macOS     |     Linux      |
| ------------------------ |:----------:|:------------:|:--------------:|
| Platform API             | DirectShow | AVFoundation |      V4L2      |
| Named Device Enumeration |    Yes     |     Yes      |      Yes       |
| Capturing                |    Yes     |     Yes      |      Yes       |
| MJPEG formats            |    Yes     |  Yes (dmb1)  |      Yes       |
| YUV formats              |    Yes     |     Yes      | Yes, YUYV/YUV2 |
| Exposure control         |    Yes     |     Yes      |      Yes       |
| Focus control            |    Yes     |     Yes      |      Yes       |
| Zoom control             |    Yes     |     Yes      |      Yes       |
| Gain control             |    Yes     |     Yes      |      Yes       |
| White balance control    |    Yes     |     Yes      |      Yes       |
| Common C API             |    Yes     |     Yes      |      Yes       |
| Framerate control        |     No     |      No      |       No       |
| Re-Enumeration           |     No     |      No      |       No       |


# Getting Started
Packages and binaries are available in [releases](https://github.com/openpnp/openpnp-capture/releases).

Examples:
  - [QtCaptureTest](./QtCaptureTest/) is a cross platform test program for OpenPnP implemented with Qt.
  - openpnp-capture includes simple examples for [Mac](./mac/tests/), [Linux](./linux/tests/), and [Windows](./win/tests/).

See below for information about Building OpenPnP Capture. 

Documentation for openpnp-capture needs improvement. We would love your [help!](https://github.com/openpnp/openpnp-capture/edit/master/README.md)


# Building OpenPnP Capture
## Dependencies
* CMAKE 3.1 or better
* MAKE (osx, linux)
* Visual Studio 2013 + NMake or Ninja Build (windows)
* NASM for building libjpeg-turbo (linux)
* libgtk-3-dev (linux, test program)

## Build instructions (Windows)
Run the batch file 'bootstrap.bat' and choose the desired build system (VisualStudio/nmake or Ninja). Make sure the compiler (Visual Studio) is in the search path. 

Go to the build directory and run nmake or ninja to build the library and the test application.

## Build instructions (OSX)
Run 'bootstrap_osx.sh'. Run make.

## Build instructions (Linux)
Run 'bootstrap_linux.sh'. Run make.


# Supporting Other Platforms
* Implement all PlatformXXX classes, like in the win or linux directories.
* PlatformContext handles device and internal frame buffer format enumeration.
* PlatformStream is responsible for capturing and decoding the camera stream to a 8-bit per channel RGB frame buffer.
* Statically link external dependencies.


# Releases
Releases are built automatically for new tags on all supported platforms using [Github Actions](https://github.com/openpnp/openpnp-capture/blob/master/.github/workflows/build.yml). See https://github.com/openpnp/openpnp-capture/releases/latest to download the latest.

# Platform Notes

## MacOS

On MacOS as of 10.15 Camera permission is needed to open the camera. The library will automatically
execute the permission request, but an Info.plist is required to exist in the application bundle.
An example Info.plist is:

```
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>NSCameraUsageDescription</key>
	<string>openpnp-capture needs permission to access the camera to capture images.</string>
</dict>
</plist>
```

You can reset the camera permissions in MacOS for testing purposes by running ` tccutil reset Camera`.

### Camera property control on macOS 14+

On macOS 14 (Sonoma / Tahoe) and later the legacy IOKit USB path that
was previously used to send UVC control requests — exposure, focus,
white balance, etc. — interferes with AVFoundation's capture pipeline.
The result is that AVCaptureSession stops delivering frames, and
OpenPnP reports "failed to return an image" for every camera. To keep
capture working, the library disables the legacy path by default on
macOS 14+ and routes property reads/writes through **CoreMediaIO**
instead, which is the framework AVFoundation itself is built on.

Behaviour by macOS version:

| macOS | Capture path | Property control path |
| ------ | ------------ | --------------------- |
| ≤ 13   | AVFoundation | UVC / IOKit USB (`UVCCtrl`) |
| ≥ 14   | AVFoundation | CoreMediaIO (`CMIOController`) |

CoreMediaIO coverage of UVC properties depends on the camera's CMIO
bridge. On typical UVC webcams the following are available:

- Exposure, Focus, Brightness, Contrast, Saturation, Hue, Gamma,
  Sharpness, Backlight Compensation, Power-Line Frequency
- Auto/manual toggles on Exposure, Focus, and White Balance

Controls not exposed by CMIO (on cameras observed to date) and reported
as unsupported via `getPropertyLimits`:

- Gain
- Zoom
- White Balance Temperature (the CMIO `temp` control is often present
  but reports an empty range)

#### Quirks table for fake-control hardware

Some UVC cameras advertise controls in their descriptor that the
firmware doesn't actually support (for example, a fixed-focus camera
that still exposes a UVC focus control). Attempting to write such a
control through CoreMediaIO on macOS 14+ destabilises the capture
session. `CMIOController` keeps a small per-USB-VID/PID quirks table
in `mac/cmioctrl.mm` (`kCameraQuirks`) that suppresses writes for
known-problematic controls so they gray out in the UI instead. Add
entries there when new hardware exhibits the same pattern.

#### Diagnostic escape hatch

Setting the environment variable `OPENPNP_CAPTURE_ENABLE_UVC=1` on
macOS 14+ re-enables the legacy UVC / IOKit path instead of CMIO.
This is useful for diagnosing capture issues on cameras where the
CMIO bridge is missing properties and you want to compare. Note that
on most macOS 14+ systems this will break frame delivery — it's a
diagnostic flag, not a fallback for daily use.
