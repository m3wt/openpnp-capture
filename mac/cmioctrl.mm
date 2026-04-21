/*

    OpenPnp-Capture: a video capture subsystem.

    OSX platform code
    CoreMediaIO-based camera property controller.

    Copyright (c) 2017 Jason von Nieda, Niels Moseley.

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.

*/

#include "cmioctrl.h"
#include "../common/logging.h"

#include <algorithm>
#include <cstring>
#include <vector>

// UVC brightness and hue are defined as signed 16-bit integers in the USB
// Video Class spec; every other UVC processing-unit and camera-terminal
// control we care about is unsigned. CMIO returns them as Float32, but the
// bit pattern reflects the underlying signedness — so for BRIGHTNESS and
// HUE we reinterpret as int16 to recover negative values.
static bool propIsSigned16(uint32_t propID)
{
    return propID == CAPPROPID_BRIGHTNESS || propID == CAPPROPID_HUE;
}

// CAPPROPID_* → CMIO feature-control class ID.
static uint32_t classIDForPropID(uint32_t propID)
{
    switch (propID)
    {
    case CAPPROPID_EXPOSURE:      return kCMIOExposureControlClassID;
    case CAPPROPID_FOCUS:         return kCMIOFocusControlClassID;
    case CAPPROPID_ZOOM:          return kCMIOZoomControlClassID;
    case CAPPROPID_WHITEBALANCE:  return kCMIOTemperatureControlClassID;
    case CAPPROPID_GAIN:          return kCMIOGainControlClassID;
    case CAPPROPID_BRIGHTNESS:    return kCMIOBrightnessControlClassID;
    case CAPPROPID_CONTRAST:      return kCMIOContrastControlClassID;
    case CAPPROPID_SATURATION:    return kCMIOSaturationControlClassID;
    case CAPPROPID_GAMMA:         return kCMIOGammaControlClassID;
    case CAPPROPID_HUE:           return kCMIOHueControlClassID;
    case CAPPROPID_SHARPNESS:     return kCMIOSharpnessControlClassID;
    case CAPPROPID_BACKLIGHTCOMP: return kCMIOBacklightCompensationControlClassID;
    case CAPPROPID_POWERLINEFREQ: return kCMIOPowerLineFrequencyControlClassID;
    default:                      return 0;
    }
}

// Properties that expose a CMIO auto/manual toggle
// (kCMIOFeatureControlPropertyAutomaticManual). EXPOSURE, FOCUS, and
// WHITEBALANCE are the standard UVC camera-terminal auto-capable
// controls. Per-camera blocklists (quirks table below) suppress writes
// on hardware that advertises the control but can't actually be written.
static bool propSupportsAuto(uint32_t propID)
{
    return propID == CAPPROPID_EXPOSURE
        || propID == CAPPROPID_FOCUS
        || propID == CAPPROPID_WHITEBALANCE;
}

// Per-camera quirks: bitmask of CAPPROPID_* whose writes must be
// suppressed because the hardware advertises the control but the
// firmware rejects SET_CUR, and on macOS 14+ that rejection propagates
// up through the CMIO + AVFoundation bridge and destabilises the
// AVCaptureSession (frames stop arriving, or the device becomes
// unrecordable). Look up by USB VID/PID parsed out of
// AVCaptureDevice.modelID.
struct CameraQuirk
{
    uint16_t vid;
    uint16_t pid;
    uint32_t blockedProps;
};

static const CameraQuirk kCameraQuirks[] = {
    // LumenPnP UVC cameras (Opulo) — fixed-focus hardware, but the UVC
    // descriptor advertises a focus control. Writing it kills the
    // capture session on macOS 14+.
    { 0x058F, 0x0363, (1u << CAPPROPID_FOCUS) },
};

static uint32_t blockedPropsForVidPid(uint16_t vid, uint16_t pid)
{
    for (size_t i = 0; i < sizeof(kCameraQuirks) / sizeof(kCameraQuirks[0]); ++i)
    {
        if (kCameraQuirks[i].vid == vid && kCameraQuirks[i].pid == pid)
        {
            return kCameraQuirks[i].blockedProps;
        }
    }
    return 0;
}

// Parse USB VID and PID out of AVCaptureDevice.modelID. AVFoundation
// formats the string as "UVC Camera VendorID_<decimal> ProductID_<decimal>"
// on macOS for external USB devices. Not all devices follow this format
// (built-in cameras, Continuity Camera, etc.) — callers should treat
// vid=0,pid=0 as "no quirk lookup possible".
static void parseVidPidFromModelID(NSString *modelID, uint16_t *vid, uint16_t *pid)
{
    *vid = 0;
    *pid = 0;
    if (modelID == nil) return;

    NSRange vr = [modelID rangeOfString:@"VendorID_"];
    if (vr.length > 0 && vr.location + vr.length < modelID.length)
    {
        NSUInteger start = vr.location + vr.length;
        NSUInteger len = MIN((NSUInteger)5, modelID.length - start);
        *vid = (uint16_t)[[modelID substringWithRange:NSMakeRange(start, len)] intValue];
    }

    NSRange pr = [modelID rangeOfString:@"ProductID_"];
    if (pr.length > 0 && pr.location + pr.length < modelID.length)
    {
        NSUInteger start = pr.location + pr.length;
        NSUInteger len = MIN((NSUInteger)5, modelID.length - start);
        *pid = (uint16_t)[[modelID substringWithRange:NSMakeRange(start, len)] intValue];
    }
}

static bool readFloat32Prop(CMIOObjectID obj, CMIOObjectPropertySelector sel, Float32 *out)
{
    CMIOObjectPropertyAddress addr = {
        sel, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain
    };
    UInt32 size = sizeof(*out);
    OSStatus st = CMIOObjectGetPropertyData(obj, &addr, 0, nullptr, size, &size, out);
    return st == 0 && size == sizeof(*out);
}

static OSStatus writeFloat32Prop(CMIOObjectID obj, CMIOObjectPropertySelector sel, Float32 v)
{
    CMIOObjectPropertyAddress addr = {
        sel, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain
    };
    return CMIOObjectSetPropertyData(obj, &addr, 0, nullptr, sizeof(v), &v);
}

static bool readU32Prop(CMIOObjectID obj, CMIOObjectPropertySelector sel, uint32_t *out)
{
    CMIOObjectPropertyAddress addr = {
        sel, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain
    };
    UInt32 size = sizeof(*out);
    OSStatus st = CMIOObjectGetPropertyData(obj, &addr, 0, nullptr, size, &size, out);
    return st == 0 && size == sizeof(*out);
}

static bool writeU32Prop(CMIOObjectID obj, CMIOObjectPropertySelector sel, uint32_t v)
{
    CMIOObjectPropertyAddress addr = {
        sel, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain
    };
    return CMIOObjectSetPropertyData(obj, &addr, 0, nullptr, sizeof(v), &v) == 0;
}

struct CMIORange { Float64 min; Float64 max; };

static bool readRangeProp(CMIOObjectID obj, CMIOObjectPropertySelector sel, CMIORange *out)
{
    CMIOObjectPropertyAddress addr = {
        sel, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain
    };
    AudioValueRange r = {};
    UInt32 size = sizeof(r);
    OSStatus st = CMIOObjectGetPropertyData(obj, &addr, 0, nullptr, size, &size, &r);
    if (st != 0) return false;
    out->min = r.mMinimum;
    out->max = r.mMaximum;
    return true;
}

static std::vector<CMIOObjectID> readOwned(CMIOObjectID obj)
{
    CMIOObjectPropertyAddress addr = {
        kCMIOObjectPropertyOwnedObjects,
        kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain
    };
    UInt32 size = 0;
    if (CMIOObjectGetPropertyDataSize(obj, &addr, 0, nullptr, &size) != 0 || size == 0)
    {
        return {};
    }
    std::vector<CMIOObjectID> v(size / sizeof(CMIOObjectID));
    if (CMIOObjectGetPropertyData(obj, &addr, 0, nullptr, size, &size, v.data()) != 0)
    {
        return {};
    }
    return v;
}

static NSString *readUniqueID(CMIOObjectID dev)
{
    CMIOObjectPropertyAddress addr = {
        kCMIODevicePropertyDeviceUID,
        kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain
    };
    CFStringRef cf = nullptr;
    UInt32 size = sizeof(cf);
    OSStatus st = CMIOObjectGetPropertyData(dev, &addr, 0, nullptr, size, &size, &cf);
    if (st != 0 || cf == nullptr)
    {
        return nil;
    }
    return (__bridge_transfer NSString *)cf;
}

// Interpret a CMIO Float32 value as a 32-bit int, sign-extending int16 for
// UVC controls that are natively signed (BRIGHTNESS, HUE). Everything else
// is treated as an unsigned integer.
static int32_t cmioToInt(uint32_t propID, Float32 cmio)
{
    if (propIsSigned16(propID))
    {
        return (int32_t)(int16_t)(uint16_t)cmio;
    }
    return (int32_t)(uint32_t)cmio;
}

CMIOController::CMIOController(AVCaptureDevice *device)
    : m_avDevice(device), m_deviceID(kCMIOObjectUnknown), m_blockedProps(0)
{
    std::memset(m_controls, 0, sizeof(m_controls));
    if (device == nil)
    {
        return;
    }

    // Resolve per-camera quirks from the USB VID/PID, so we can refuse
    // writes that would destabilise the session without needing to
    // attempt them first.
    uint16_t vid = 0, pid = 0;
    parseVidPidFromModelID(device.modelID, &vid, &pid);
    m_blockedProps = blockedPropsForVidPid(vid, pid);
    if (m_blockedProps != 0)
    {
        LOG(LOG_DEBUG, "CMIOController: VID=%04X PID=%04X blockedProps=0x%08X\n",
            (unsigned)vid, (unsigned)pid, m_blockedProps);
    }

    m_deviceID = findCMIODevice(device.uniqueID);
    if (m_deviceID == kCMIOObjectUnknown)
    {
        LOG(LOG_WARNING, "CMIOController: no CMIO device matching uniqueID %s\n",
            device.uniqueID.UTF8String);
        return;
    }

    cacheFeatureControls();

    int recognised = 0;
    for (uint32_t i = 0; i < CAPPROPID_LAST; ++i)
    {
        if (m_controls[i] != kCMIOObjectUnknown) ++recognised;
    }
    LOG(LOG_DEBUG, "CMIOController: device id=%u matched; %d recognised feature control(s)\n",
        m_deviceID, recognised);
}

CMIOController::~CMIOController()
{
}

CMIOObjectID CMIOController::findCMIODevice(NSString *uniqueID)
{
    if (uniqueID == nil)
    {
        return kCMIOObjectUnknown;
    }

    CMIOObjectPropertyAddress addr = {
        kCMIOHardwarePropertyDevices,
        kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain
    };
    UInt32 size = 0;
    if (CMIOObjectGetPropertyDataSize(kCMIOObjectSystemObject, &addr, 0, nullptr, &size) != 0
        || size == 0)
    {
        return kCMIOObjectUnknown;
    }

    std::vector<CMIOObjectID> devs(size / sizeof(CMIOObjectID));
    if (CMIOObjectGetPropertyData(kCMIOObjectSystemObject, &addr, 0, nullptr,
            size, &size, devs.data()) != 0)
    {
        return kCMIOObjectUnknown;
    }

    for (CMIOObjectID d : devs)
    {
        NSString *uid = readUniqueID(d);
        if (uid != nil && [uid isEqualToString:uniqueID])
        {
            return d;
        }
    }
    return kCMIOObjectUnknown;
}

void CMIOController::cacheFeatureControls()
{
    std::vector<CMIOObjectID> owned = readOwned(m_deviceID);
    for (CMIOObjectID o : owned)
    {
        uint32_t classID = 0;
        if (!readU32Prop(o, kCMIOObjectPropertyClass, &classID))
        {
            continue;
        }
        for (uint32_t propID = 1; propID < CAPPROPID_LAST; ++propID)
        {
            if (classIDForPropID(propID) == classID)
            {
                m_controls[propID] = o;
                break;
            }
        }
    }
}

CMIOObjectID CMIOController::controlForPropID(uint32_t propID) const
{
    if (propID == 0 || propID >= CAPPROPID_LAST)
    {
        return kCMIOObjectUnknown;
    }
    return m_controls[propID];
}

bool CMIOController::setProperty(uint32_t propID, int32_t value)
{
    if (propID < 32 && (m_blockedProps & (1u << propID)) != 0)
    {
        return false;
    }

    CMIOObjectID ctl = controlForPropID(propID);
    if (ctl == kCMIOObjectUnknown)
    {
        return false;
    }

    // Keep the call surface minimal while AVFoundation is streaming —
    // every auxiliary CMIO query (IsPropertySettable, NativeData fallback,
    // etc.) observed so far has made things worse on macOS 14+, either
    // poisoning the CMIO reference for subsequent writes or destabilising
    // the underlying AVCaptureSession entirely.
    //
    // Take the AVCaptureDevice configuration lock as the sanctioned
    // handshake, attempt one NativeValue write, release. Anything else
    // (auto toggling, NativeData, etc.) has to be handled by the caller.
    NSError *lockErr = nil;
    bool locked = (m_avDevice != nil)
        && [m_avDevice lockForConfiguration:&lockErr];

    OSStatus st = writeFloat32Prop(ctl, kCMIOFeatureControlPropertyNativeValue,
        (Float32)value);

    if (locked) [m_avDevice unlockForConfiguration];

    if (st == 0)
    {
        return true;
    }

    // Silent failure on write errors. Writing the log would spam the
    // console once per slider move for properties the camera doesn't
    // accept (e.g. Focus on fixed-focus hardware).
    return false;
}

bool CMIOController::getProperty(uint32_t propID, int32_t *value)
{
    if (value == nullptr) return false;
    CMIOObjectID ctl = controlForPropID(propID);
    if (ctl == kCMIOObjectUnknown) return false;

    Float32 v = 0;
    if (!readFloat32Prop(ctl, kCMIOFeatureControlPropertyNativeValue, &v))
    {
        return false;
    }
    *value = cmioToInt(propID, v);
    return true;
}

bool CMIOController::setAutoProperty(uint32_t propID, bool enabled)
{
    if (propID < 32 && (m_blockedProps & (1u << propID)) != 0) return false;
    if (!propSupportsAuto(propID)) return false;
    CMIOObjectID ctl = controlForPropID(propID);
    if (ctl == kCMIOObjectUnknown) return false;

    NSError *lockErr = nil;
    bool locked = (m_avDevice != nil)
        && [m_avDevice lockForConfiguration:&lockErr];

    uint32_t v = enabled ? 1 : 0;
    bool ok = writeU32Prop(ctl, kCMIOFeatureControlPropertyAutomaticManual, v);

    if (locked) [m_avDevice unlockForConfiguration];

    return ok;
}

bool CMIOController::getAutoProperty(uint32_t propID, bool *enabled)
{
    if (enabled == nullptr) return false;
    // Match getPropertyLimits: report blocklisted controls as unsupported
    // so the auto checkbox is hidden alongside the slider.
    if (propID < 32 && (m_blockedProps & (1u << propID)) != 0) return false;
    CMIOObjectID ctl = controlForPropID(propID);
    if (ctl == kCMIOObjectUnknown) return false;

    uint32_t v = 0;
    if (!readU32Prop(ctl, kCMIOFeatureControlPropertyAutomaticManual, &v))
    {
        return false;
    }
    *enabled = (v != 0);
    return true;
}

bool CMIOController::getPropertyLimits(uint32_t propID, int32_t *emin,
    int32_t *emax, int32_t *dValue)
{
    if (emin == nullptr || emax == nullptr || dValue == nullptr) return false;
    // Report blocklisted properties as unsupported so the UI grays out
    // the slider rather than presenting one that silently no-ops.
    if (propID < 32 && (m_blockedProps & (1u << propID)) != 0) return false;
    CMIOObjectID ctl = controlForPropID(propID);
    if (ctl == kCMIOObjectUnknown) return false;

    CMIORange r = {};
    if (!readRangeProp(ctl, kCMIOFeatureControlPropertyNativeRange, &r)) return false;

    // Some controls are present but don't actually expose a range
    // (Temperature / WhiteBalance on the LumenPnP cameras reports [0..0]).
    // Treat as unsupported so callers don't render nonsense UI.
    if (r.min == 0.0 && r.max == 0.0) return false;

    *emin = cmioToInt(propID, (Float32)r.min);
    *emax = cmioToInt(propID, (Float32)r.max);
    if (*emin > *emax)
    {
        std::swap(*emin, *emax);
    }
    // CMIO doesn't report factory defaults; midpoint is a reasonable proxy.
    *dValue = (*emin + *emax) / 2;
    return true;
}
