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

#ifndef mac_cmioctrl_h
#define mac_cmioctrl_h

#import <AVFoundation/AVFoundation.h>
#import <CoreMediaIO/CoreMediaIO.h>

#include <stdint.h>

#include "../include/openpnp-capture.h"

/** Camera property controller backed by CoreMediaIO feature controls.
    Used on macOS 14+ in place of UVCCtrl, which interferes with
    AVFoundation's capture pipeline on Tahoe.

    CoreMediaIO exposes UVC properties as first-class "feature control"
    objects, each addressable by CAPPROPID_* → CMIO class ID (e.g.
    CAPPROPID_EXPOSURE → kCMIOExposureControlClassID). Reads/writes go
    through CMIOObject{Get,Set}PropertyData, coexisting with AVFoundation
    capture because AVFoundation itself is built on CoreMediaIO.

    Not every UVC property is exposed by every camera through CMIO. On the
    LumenPnP cameras (UVC VID 0x058F PID 0x0363) all the processor-unit
    controls are covered (brightness, contrast, saturation, gamma, hue,
    sharpness, backlight comp, power-line freq) plus exposure and focus.
    Gain, zoom, and white-balance temperature are not exposed and return
    false from set/get.

    Ownership: does not own the AVCaptureDevice; caches a CMIOObjectID
    resolved from the device's uniqueID at construction time.
*/
class CMIOController
{
public:
    explicit CMIOController(AVCaptureDevice *device);
    ~CMIOController();

    bool setProperty(uint32_t propID, int32_t value);
    bool getProperty(uint32_t propID, int32_t *value);
    bool setAutoProperty(uint32_t propID, bool enabled);
    bool getAutoProperty(uint32_t propID, bool *enabled);
    bool getPropertyLimits(uint32_t propID, int32_t *emin, int32_t *emax, int32_t *dValue);

protected:
    CMIOObjectID findCMIODevice(NSString *uniqueID);
    void cacheFeatureControls();
    CMIOObjectID controlForPropID(uint32_t propID) const;

    AVCaptureDevice *m_avDevice;             ///< retained via ARC; used for lockForConfiguration: around CMIO writes
    CMIOObjectID m_deviceID;
    CMIOObjectID m_controls[CAPPROPID_LAST]; ///< indexed by CAPPROPID_*; 0 = not exposed
    uint32_t m_blockedProps;                 ///< bitmask of CAPPROPID_* whose writes are unsafe on this hardware
};

#endif
