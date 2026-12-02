#include "cgdisplayframe.h"

#import <Foundation/Foundation.h>

#include <array>
#include <cstdio>
#include <cstring>
#include <thread>
#include <vector>

#define CHECK(expression) do \
{ \
    if (!(expression)) \
    { \
        std::fprintf(stderr, "Check failed at line %d: %s\n", __LINE__, #expression); \
        return false; \
    } \
} while (false)

namespace
{
constexpr size_t WIDTH = 8;
constexpr size_t HEIGHT = 4;
constexpr size_t STRIDE = 32;

class TestSurface
{
public:
    explicit TestSurface(OSType format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        size_t width = WIDTH, size_t height = HEIGHT)
    {
        NSDictionary* properties = @{
            (__bridge id)kIOSurfaceWidth: @(width),
            (__bridge id)kIOSurfaceHeight: @(height),
            (__bridge id)kIOSurfacePixelFormat: @(format),
            (__bridge id)kIOSurfaceBytesPerElement: @1,
            (__bridge id)kIOSurfaceBytesPerRow: @(STRIDE),
            (__bridge id)kIOSurfaceAllocSize: @(STRIDE * height * 3 / 2),
            (__bridge id)kIOSurfacePlaneInfo: @[
                @{
                    (__bridge id)kIOSurfacePlaneWidth: @(width),
                    (__bridge id)kIOSurfacePlaneHeight: @(height),
                    (__bridge id)kIOSurfacePlaneBytesPerElement: @1,
                    (__bridge id)kIOSurfacePlaneBytesPerRow: @(STRIDE),
                    (__bridge id)kIOSurfacePlaneOffset: @0,
                    (__bridge id)kIOSurfacePlaneSize: @(STRIDE * height)
                },
                @{
                    (__bridge id)kIOSurfacePlaneWidth: @(width / 2),
                    (__bridge id)kIOSurfacePlaneHeight: @(height / 2),
                    (__bridge id)kIOSurfacePlaneBytesPerElement: @2,
                    (__bridge id)kIOSurfacePlaneBytesPerRow: @(STRIDE),
                    (__bridge id)kIOSurfacePlaneOffset: @(STRIDE * height),
                    (__bridge id)kIOSurfacePlaneSize: @(STRIDE * height / 2)
                }
            ]
        };
        m_surface = IOSurfaceCreate((__bridge CFDictionaryRef)properties);
    }

    ~TestSurface()
    {
        if (m_surface)
        {
            CFRelease(m_surface);
        }
    }

    IOSurfaceRef Get() const
    {
        return m_surface;
    }

private:
    IOSurfaceRef m_surface = nullptr;
};

bool TestCopyAndOwnerLifetime()
{
    TestSurface surface;
    CHECK(surface.Get());
    CHECK(IOSurfaceGetPlaneCount(surface.Get()) == 2);
    CHECK(IOSurfaceGetBytesPerRowOfPlane(surface.Get(), 0) > WIDTH);
    CHECK(IOSurfaceLock(surface.Get(), 0, nullptr) == kIOReturnSuccess);
    auto* yPlane = static_cast<uint8_t*>(IOSurfaceGetBaseAddressOfPlane(surface.Get(), 0));
    auto* uvPlane = static_cast<uint8_t*>(IOSurfaceGetBaseAddressOfPlane(surface.Get(), 1));
    const auto yStride = IOSurfaceGetBytesPerRowOfPlane(surface.Get(), 0);
    const auto uvStride = IOSurfaceGetBytesPerRowOfPlane(surface.Get(), 1);
    for (size_t row = 0; row < HEIGHT; ++row)
    {
        std::memset(yPlane + row * yStride, 0xEE, yStride);
        for (size_t col = 0; col < WIDTH; ++col)
        {
            yPlane[row * yStride + col] = static_cast<uint8_t>(16 + row * WIDTH + col);
        }
    }
    for (size_t row = 0; row < HEIGHT / 2; ++row)
    {
        std::memset(uvPlane + row * uvStride, 0xEE, uvStride);
        for (size_t col = 0; col < WIDTH; ++col)
        {
            uvPlane[row * uvStride + col] = static_cast<uint8_t>(128 + row * WIDTH + col);
        }
    }
    CHECK(IOSurfaceUnlock(surface.Get(), 0, nullptr) == kIOReturnSuccess);

    auto outstanding = std::make_shared<std::atomic<unsigned>>(0);
    const auto baseline = IOSurfaceGetUseCount(surface.Get());
    auto owner = crossdesk::CgDisplayFrame::Create(surface.Get(), outstanding);
    CHECK(owner);
    CHECK(outstanding->load() == 1);
    CHECK(IOSurfaceGetUseCount(surface.Get()) > baseline);
    const auto native = *owner->Native();
    CHECK(native.width == WIDTH && native.height == HEIGHT);
    CHECK(native.type == MiniRtcNativeVideoFrameCVPixelBuffer);
    std::vector<uint8_t> packed(WIDTH * HEIGHT * 3 / 2 + 4, 0xDD);
    CHECK(native.copy_to_nv12(native.owner, packed.data(), WIDTH * HEIGHT * 3 / 2 - 1) < 0);
    CHECK(native.copy_to_nv12(nullptr, packed.data(), packed.size()) < 0);
    CHECK(native.copy_to_nv12(native.owner, nullptr, packed.size()) < 0);
    CHECK(native.copy_to_nv12(native.owner, packed.data(), packed.size()) == 0);
    for (size_t index = 0; index < WIDTH * HEIGHT; ++index)
    {
        CHECK(packed[index] == 16 + index);
    }
    for (size_t index = 0; index < WIDTH * HEIGHT / 2; ++index)
    {
        CHECK(packed[WIDTH * HEIGHT + index] == 128 + index);
    }
    CHECK(packed[WIDTH * HEIGHT * 3 / 2] == 0xDD);

    native.retain(native.owner);
    owner.reset();
    CHECK(outstanding->load() == 1);
    std::thread worker([native] { native.release(native.owner); });
    worker.join();
    CHECK(outstanding->load() == 0);
    CHECK(IOSurfaceGetUseCount(surface.Get()) == baseline);

    return true;
}

bool TestPixelBufferLeaseAndLimit()
{
    TestSurface surface;
    CHECK(surface.Get());
    auto outstanding = std::make_shared<std::atomic<unsigned>>(0);
    const auto baseline = IOSurfaceGetUseCount(surface.Get());
    CHECK(!crossdesk::CgDisplayFrame::Create(nullptr, outstanding));
    CHECK(!crossdesk::CgDisplayFrame::Create(surface.Get(), nullptr));
    CHECK(outstanding->load() == 0);
    std::array<std::shared_ptr<crossdesk::CgDisplayFrame>, 3> owners;
    for (auto& owner : owners)
    {
        owner = crossdesk::CgDisplayFrame::Create(surface.Get(), outstanding);
        CHECK(owner);
    }
    CHECK(outstanding->load() == 3);
    CHECK(!crossdesk::CgDisplayFrame::Create(surface.Get(), outstanding));
    auto retainedPixelBuffer = static_cast<CVPixelBufferRef>(owners[0]->Native()->payload.cv_pixel_buffer);
    CVPixelBufferRetain(retainedPixelBuffer);
    owners[0].reset();
    CHECK(outstanding->load() == 3);
    CHECK(!crossdesk::CgDisplayFrame::Create(surface.Get(), outstanding));
    CVPixelBufferRelease(retainedPixelBuffer);
    CHECK(outstanding->load() == 2);
    owners[0] = crossdesk::CgDisplayFrame::Create(surface.Get(), outstanding);
    CHECK(owners[0]);
    for (auto& owner : owners)
    {
        owner.reset();
    }
    CHECK(outstanding->load() == 0);
    CHECK(IOSurfaceGetUseCount(surface.Get()) == baseline);

    return true;
}

bool TestFullRangeNormalization()
{
    TestSurface surface(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange);
    CHECK(surface.Get());
    CHECK(IOSurfaceLock(surface.Get(), 0, nullptr) == kIOReturnSuccess);
    auto* yPlane = static_cast<uint8_t*>(IOSurfaceGetBaseAddressOfPlane(surface.Get(), 0));
    auto* uvPlane = static_cast<uint8_t*>(IOSurfaceGetBaseAddressOfPlane(surface.Get(), 1));
    for (size_t row = 0; row < HEIGHT; ++row)
    {
        std::memset(yPlane + row * IOSurfaceGetBytesPerRowOfPlane(surface.Get(), 0), 255, WIDTH);
    }
    for (size_t row = 0; row < HEIGHT / 2; ++row)
    {
        std::memset(uvPlane + row * IOSurfaceGetBytesPerRowOfPlane(surface.Get(), 1), 128, WIDTH);
    }
    CHECK(IOSurfaceUnlock(surface.Get(), 0, nullptr) == kIOReturnSuccess);
    auto outstanding = std::make_shared<std::atomic<unsigned>>(0);
    auto owner = crossdesk::CgDisplayFrame::Create(surface.Get(), outstanding);
    CHECK(owner);
    std::vector<uint8_t> packed(WIDTH * HEIGHT * 3 / 2);
    CHECK(owner->Native()->copy_to_nv12(owner->Native()->owner, packed.data(), packed.size()) == 0);
    CHECK(packed.front() == 235 && packed[WIDTH * HEIGHT] == 128);

    return true;
}

bool TestOddDimensionsRejected()
{
    auto outstanding = std::make_shared<std::atomic<unsigned>>(0);
    TestSurface oddWidth(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, 7, HEIGHT);
    TestSurface oddHeight(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, WIDTH, 3);
    CHECK(oddWidth.Get() && oddHeight.Get());
    CHECK(!crossdesk::CgDisplayFrame::Create(oddWidth.Get(), outstanding));
    CHECK(!crossdesk::CgDisplayFrame::Create(oddHeight.Get(), outstanding));
    CHECK(outstanding->load() == 0);

    return true;
}
}

int main()
{
    @autoreleasepool
    {
        if (!TestCopyAndOwnerLifetime() || !TestPixelBufferLeaseAndLimit() ||
            !TestFullRangeNormalization() || !TestOddDimensionsRejected())
        {
            return 1;
        }
    }

    std::puts("CGDisplayStream NV12 frame copy, ownership and budget tests passed");
    return 0;
}
