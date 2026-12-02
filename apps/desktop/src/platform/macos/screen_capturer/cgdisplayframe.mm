#include "cgdisplayframe.h"

#import <Foundation/Foundation.h>

#include <cstring>
#include <limits>
#include <new>
#include <utility>

#include "sdr_color.h"

// VideoToolbox can keep only the pixel buffer after releasing the native owner.
// The lease therefore belongs to the pixel buffer, including its queue budget.
@interface CrossDeskCgSurfaceLease : NSObject
{
    IOSurfaceRef m_surface;
    std::shared_ptr<std::atomic<unsigned>> m_outstanding;
}
- (instancetype)initWithSurface:(IOSurfaceRef)surface
                    outstanding:(std::shared_ptr<std::atomic<unsigned>>)outstanding;
@end

@implementation CrossDeskCgSurfaceLease
- (instancetype)initWithSurface:(IOSurfaceRef)surface
                    outstanding:(std::shared_ptr<std::atomic<unsigned>>)outstanding
{
    self = [super init];
    if (self)
    {
        CFRetain(surface);
        m_surface = surface;
        IOSurfaceIncrementUseCount(surface);
        m_outstanding = std::move(outstanding);
    }

    return self;
}

- (void)dealloc
{
    if (m_surface)
    {
        IOSurfaceDecrementUseCount(m_surface);
        CFRelease(m_surface);
    }
    if (m_outstanding)
    {
        m_outstanding->fetch_sub(1, std::memory_order_release);
    }
}
@end

namespace crossdesk
{
namespace
{
constexpr unsigned MAXIMUM_OUTSTANDING_FRAMES = 3;

bool IsValidSurface(IOSurfaceRef surface)
{
    if (!surface)
    {
        return false;
    }

    const auto width = IOSurfaceGetWidth(surface);
    const auto height = IOSurfaceGetHeight(surface);
    const auto format = IOSurfaceGetPixelFormat(surface);
    if (width < 2 || height < 2 || ((width | height) & 1) ||
        width > static_cast<size_t>(std::numeric_limits<int>::max()) ||
        height > static_cast<size_t>(std::numeric_limits<int>::max()) ||
        width > static_cast<size_t>(std::numeric_limits<int>::max()) / (height + height / 2) ||
        (format != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange &&
         format != kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) ||
        IOSurfaceGetPlaneCount(surface) != 2)
    {
        return false;
    }

    return IOSurfaceGetWidthOfPlane(surface, 0) >= width &&
        IOSurfaceGetHeightOfPlane(surface, 0) >= height &&
        IOSurfaceGetWidthOfPlane(surface, 1) >= width / 2 &&
        IOSurfaceGetHeightOfPlane(surface, 1) >= height / 2 &&
        IOSurfaceGetBytesPerRowOfPlane(surface, 0) >= width &&
        IOSurfaceGetBytesPerRowOfPlane(surface, 1) >= width;
}
}

std::shared_ptr<CgDisplayFrame> CgDisplayFrame::Create(
    IOSurfaceRef surface, std::shared_ptr<std::atomic<unsigned>> outstanding)
{
    if (!outstanding || !IsValidSurface(surface))
    {
        return nullptr;
    }

    unsigned count = outstanding->load(std::memory_order_relaxed);
    do
    {
        if (count >= MAXIMUM_OUTSTANDING_FRAMES)
        {
            return nullptr;
        }
    } while (!outstanding->compare_exchange_weak(count, count + 1,
        std::memory_order_acq_rel, std::memory_order_relaxed));

    // Protect the surface before creating a wrapper or returning to the producer.
    CrossDeskCgSurfaceLease* lease = [[CrossDeskCgSurfaceLease alloc]
        initWithSurface:surface outstanding:outstanding];
    if (!lease)
    {
        outstanding->fetch_sub(1, std::memory_order_release);
        return nullptr;
    }

    CVPixelBufferRef pixelBuffer = nullptr;
    const auto result = CVPixelBufferCreateWithIOSurface(nullptr, surface, nullptr, &pixelBuffer);
    if (result != kCVReturnSuccess || !pixelBuffer ||
        CVPixelBufferGetWidth(pixelBuffer) != IOSurfaceGetWidth(surface) ||
        CVPixelBufferGetHeight(pixelBuffer) != IOSurfaceGetHeight(surface) ||
        CVPixelBufferGetPixelFormatType(pixelBuffer) != IOSurfaceGetPixelFormat(surface) ||
        !CVPixelBufferIsPlanar(pixelBuffer) || CVPixelBufferGetPlaneCount(pixelBuffer) != 2)
    {
        if (pixelBuffer)
        {
            CVPixelBufferRelease(pixelBuffer);
        }
        return nullptr;
    }

    const auto leaseKey = CFSTR("CrossDeskCGDisplaySurfaceLease");
    CVBufferSetAttachment(pixelBuffer, leaseKey, (__bridge CFTypeRef)lease,
        kCVAttachmentMode_ShouldNotPropagate);
    CFTypeRef attachedLease = CVBufferCopyAttachment(pixelBuffer, leaseKey, nullptr);
    const bool hasLease = attachedLease == (__bridge CFTypeRef)lease;
    if (attachedLease)
    {
        CFRelease(attachedLease);
    }
    if (!hasLease)
    {
        CVPixelBufferRelease(pixelBuffer);
        return nullptr;
    }

    auto* frame = new (std::nothrow) CgDisplayFrame(pixelBuffer);
    if (!frame)
    {
        CVPixelBufferRelease(pixelBuffer);
        return nullptr;
    }

    try
    {
        return std::shared_ptr<CgDisplayFrame>(frame, [](CgDisplayFrame* value)
        {
            Release(value);
        });
    }
    catch (const std::bad_alloc&)
    {
        // shared_ptr invokes its supplied deleter when control-block allocation fails.
        return nullptr;
    }
}

CgDisplayFrame::CgDisplayFrame(CVPixelBufferRef pixelBuffer)
    : m_pixelBuffer(pixelBuffer)
{
    m_native.struct_size = sizeof(m_native);
    m_native.type = MiniRtcNativeVideoFrameCVPixelBuffer;
    m_native.width = static_cast<uint32_t>(CVPixelBufferGetWidth(pixelBuffer));
    m_native.height = static_cast<uint32_t>(CVPixelBufferGetHeight(pixelBuffer));
    m_native.payload.cv_pixel_buffer = pixelBuffer;
    m_native.owner = this;
    m_native.retain = &Retain;
    m_native.release = &Release;
    m_native.copy_to_nv12 = &CopyToNv12;
}

CgDisplayFrame::~CgDisplayFrame()
{
    CVPixelBufferRelease(m_pixelBuffer);
}

const MiniRtcNativeVideoFrame* CgDisplayFrame::Native() const
{
    return &m_native;
}

void CgDisplayFrame::Retain(void* owner)
{
    if (owner)
    {
        static_cast<CgDisplayFrame*>(owner)->m_references.fetch_add(1, std::memory_order_relaxed);
    }
}

void CgDisplayFrame::Release(void* owner)
{
    if (!owner)
    {
        return;
    }

    auto* frame = static_cast<CgDisplayFrame*>(owner);
    if (frame->m_references.fetch_sub(1, std::memory_order_acq_rel) == 1)
    {
        delete frame;
    }
}

int CgDisplayFrame::CopyToNv12(void* owner, uint8_t* destination, size_t destinationSize)
{
    if (!owner || !destination)
    {
        return -1;
    }

    const auto* frame = static_cast<CgDisplayFrame*>(owner);
    const auto pixelBuffer = frame->m_pixelBuffer;
    const size_t width = frame->m_native.width;
    const size_t height = frame->m_native.height;
    const size_t required = width * height + width * (height / 2);
    if (destinationSize < required ||
        CVPixelBufferLockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess)
    {
        return -1;
    }

    const auto* yPlane = static_cast<const uint8_t*>(CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0));
    const auto* uvPlane = static_cast<const uint8_t*>(CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1));
    const size_t yStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0);
    const size_t uvStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1);
    if (!yPlane || !uvPlane || yStride < width || uvStride < width)
    {
        CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
        return -1;
    }

    for (size_t row = 0; row < height; ++row)
    {
        std::memcpy(destination + row * width, yPlane + row * yStride, width);
    }
    auto* uvDestination = destination + width * height;
    for (size_t row = 0; row < height / 2; ++row)
    {
        std::memcpy(uvDestination + row * width, uvPlane + row * uvStride, width);
    }
    CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);

    CFTypeRef matrix = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, nullptr);
    const minirtc::SdrColor color{
        CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        matrix && CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)};
    if (matrix)
    {
        CFRelease(matrix);
    }
    color.Normalize(destination, static_cast<int>(width), static_cast<int>(height));

    return 0;
}
}
