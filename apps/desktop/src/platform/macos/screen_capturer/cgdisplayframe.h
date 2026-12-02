#ifndef CROSSDESK_CG_DISPLAY_FRAME_H
#define CROSSDESK_CG_DISPLAY_FRAME_H

#include <CoreVideo/CoreVideo.h>
#include <IOSurface/IOSurface.h>

#include <atomic>
#include <memory>

#include "minirtc.h"

namespace crossdesk
{
// A descriptor borrows this owner. MiniRTC's hooks extend both the object
// lifetime and the display stream surface's protection against producer reuse.
class CgDisplayFrame final
{
public:
    static std::shared_ptr<CgDisplayFrame> Create(
        IOSurfaceRef surface, std::shared_ptr<std::atomic<unsigned>> outstanding);
    const MiniRtcNativeVideoFrame* Native() const;

    CgDisplayFrame(const CgDisplayFrame&) = delete;
    CgDisplayFrame& operator=(const CgDisplayFrame&) = delete;

private:
    explicit CgDisplayFrame(CVPixelBufferRef pixelBuffer);
    ~CgDisplayFrame();
    static void Retain(void* owner);
    static void Release(void* owner);
    static int CopyToNv12(void* owner, uint8_t* destination, size_t destinationSize);

    std::atomic<unsigned> m_references{1};
    CVPixelBufferRef m_pixelBuffer;
    MiniRtcNativeVideoFrame m_native{};
};
}

#endif
