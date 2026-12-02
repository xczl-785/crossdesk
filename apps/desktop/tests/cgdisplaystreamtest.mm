#include <CoreGraphics/CoreGraphics.h>
#include <CoreMedia/CoreMedia.h>
#include <CoreVideo/CoreVideo.h>
#include <VideoToolbox/VideoToolbox.h>

#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>
#include <stdexcept>
#include <thread>
#include <vector>

#include "rd_log.h"
#include "screencapturercgdisplaystream.h"

namespace crossdesk
{
std::shared_ptr<spdlog::logger> get_logger()
{
    return spdlog::default_logger();
}
}

namespace
{
using namespace std::chrono_literals;

void Check(bool condition, const char* message)
{
    if (!condition)
    {
        throw std::runtime_error(message);
    }
}

class FrameObservation
{
public:
    ~FrameObservation()
    {
        if (m_held.owner)
        {
            m_held.release(m_held.owner);
        }
    }

    void Receive(int size, int width, int height, const char* stream,
        const MiniRtcNativeVideoFrame* native)
    {
        std::lock_guard lock(m_mutex);
        ++m_callbacks;
        if (size == crossdesk::ScreenCapturer::kBackendReset ||
            size == crossdesk::ScreenCapturer::kDisplayTopologyChanged)
        {
            return;
        }

        const bool hasDescriptor = native && native->struct_size >= sizeof(*native) &&
            native->type == MiniRtcNativeVideoFrameCVPixelBuffer && native->owner &&
            native->retain && native->release && native->copy_to_nv12 &&
            native->payload.cv_pixel_buffer;
        const bool hasDimensions = width > 0 && height > 0 &&
            (width & 1) == 0 && (height & 1) == 0 &&
            static_cast<uint64_t>(width) * height <= 3840ULL * 2160 &&
            size == static_cast<int64_t>(width) * height * 3 / 2;
        bool hasNativeDimensions = false;
        if (hasDescriptor)
        {
            const auto image = static_cast<CVPixelBufferRef>(native->payload.cv_pixel_buffer);
            const OSType format = CVPixelBufferGetPixelFormatType(image);
            hasNativeDimensions = native->width == width && native->height == height &&
                CVPixelBufferGetWidth(image) == width && CVPixelBufferGetHeight(image) == height &&
                CVPixelBufferIsPlanar(image) && CVPixelBufferGetPlaneCount(image) == 2 &&
                (format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
                    format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange);
        }

        if (!hasDescriptor || !hasDimensions || !hasNativeDimensions || !stream || !*stream)
        {
            ++m_invalid;
            m_changed.notify_all();
            return;
        }

        if (!m_held.owner)
        {
            m_held = *native;
            m_held.retain(m_held.owner);
        }
        ++m_frames;
        m_changed.notify_all();
    }

    bool WaitFor(unsigned minimum)
    {
        std::unique_lock lock(m_mutex);
        return m_changed.wait_for(lock, 5s, [&]
        {
            return m_frames >= minimum || m_invalid > 0;
        }) && m_frames >= minimum && m_invalid == 0;
    }

    unsigned Count()
    {
        std::lock_guard lock(m_mutex);
        return m_frames;
    }

    unsigned Invalid()
    {
        std::lock_guard lock(m_mutex);
        return m_invalid;
    }

    unsigned Callbacks()
    {
        std::lock_guard lock(m_mutex);
        return m_callbacks;
    }

    MiniRtcNativeVideoFrame Held()
    {
        std::lock_guard lock(m_mutex);
        return m_held;
    }

private:
    std::mutex m_mutex;
    std::condition_variable m_changed;
    unsigned m_frames = 0;
    unsigned m_invalid = 0;
    unsigned m_callbacks = 0;
    MiniRtcNativeVideoFrame m_held{};
};

class EncodeObservation
{
public:
    static void Output(void* context, void*, OSStatus status, VTEncodeInfoFlags,
        CMSampleBufferRef sample)
    {
        auto* observation = static_cast<EncodeObservation*>(context);
        std::lock_guard lock(observation->m_mutex);
        observation->m_status = status;
        if (status == noErr && sample && CMSampleBufferDataIsReady(sample))
        {
            CMBlockBufferRef data = CMSampleBufferGetDataBuffer(sample);
            observation->m_bytes += data ? CMBlockBufferGetDataLength(data) : 0;
        }
        observation->m_completed = true;
        observation->m_changed.notify_all();
    }

    bool WaitForOutput()
    {
        std::unique_lock lock(m_mutex);
        return m_changed.wait_for(lock, 5s, [&] { return m_completed; }) &&
            m_status == noErr && m_bytes > 0;
    }

    size_t Bytes()
    {
        std::lock_guard lock(m_mutex);
        return m_bytes;
    }

private:
    std::mutex m_mutex;
    std::condition_variable m_changed;
    bool m_completed = false;
    OSStatus m_status = noErr;
    size_t m_bytes = 0;
};

void CheckHevc(const MiniRtcNativeVideoFrame& native)
{
    EncodeObservation observation;
    const void* key = kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder;
    const void* value = kCFBooleanTrue;
    CFDictionaryRef specification = CFDictionaryCreate(kCFAllocatorDefault, &key, &value, 1,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    VTCompressionSessionRef session = nullptr;
    OSStatus status = VTCompressionSessionCreate(kCFAllocatorDefault, native.width,
        native.height, kCMVideoCodecType_HEVC, specification, nullptr, nullptr,
        &EncodeObservation::Output, &observation, &session);
    CFRelease(specification);
    Check(status == noErr && session, "hardware HEVC session creation failed");

    VTSessionSetProperty(session, kVTCompressionPropertyKey_RealTime, kCFBooleanTrue);
    VTSessionSetProperty(session, kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse);
    status = VTCompressionSessionPrepareToEncodeFrames(session);
    CFTypeRef hardware = nullptr;
    const OSStatus hardwareStatus = VTSessionCopyProperty(session,
        kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
        kCFAllocatorDefault, &hardware);
    const bool usedHardware = hardwareStatus == noErr && hardware &&
        CFEqual(hardware, kCFBooleanTrue);
    if (hardware)
    {
        CFRelease(hardware);
    }

    if (status == noErr)
    {
        const auto image = static_cast<CVPixelBufferRef>(native.payload.cv_pixel_buffer);
        status = VTCompressionSessionEncodeFrame(session, image, CMTimeMake(0, 10),
            CMTimeMake(1, 10), nullptr, nullptr, nullptr);
    }

    if (status == noErr)
    {
        status = VTCompressionSessionCompleteFrames(session, kCMTimeInvalid);
    }

    const bool receivedOutput = status == noErr && observation.WaitForOutput();
    VTCompressionSessionInvalidate(session);
    CFRelease(session);
    Check(status == noErr && receivedOutput && usedHardware,
        "retained native frame did not produce hardware HEVC output");
    std::printf("hevc_hardware=true encoded_bytes=%zu saved_media=false\n", observation.Bytes());
}

void CheckLifecycle(bool shouldEncode)
{
    auto observation = std::make_shared<FrameObservation>();
    MiniRtcNativeVideoFrame held{};
    std::vector<uint8_t> before;
    {
        crossdesk::ScreenCapturerCgDisplayStream capture;
        Check(capture.Start(false) != 0, "Start before Init must fail");
        Check(capture.Init(10, {}) != 0, "Init without callback must fail");
        Check(capture.Init(10, [observation](unsigned char*, int size, int width, int height,
            const char* stream, const MiniRtcNativeVideoFrame* native)
        {
            observation->Receive(size, width, height, stream, native);
        }) == 0, "capture Init failed");

        const auto displays = capture.GetDisplayInfoList();
        Check(!displays.empty(), "no current display was enumerated");
        Check(capture.SwitchTo(-1) != 0, "negative display index must fail");
        Check(capture.SwitchTo(static_cast<int>(displays.size())) != 0,
            "past-end display index must fail");
        const int current = capture.GetCurrentMonitorIndex();
        Check(current >= 0 && current < static_cast<int>(displays.size()),
            "current display index is invalid");
        Check(capture.Start(false) == 0, "capture Start failed");
        Check(observation->WaitFor(1), "no valid NV12 native frame within five seconds");
        held = observation->Held();
        before.resize(static_cast<size_t>(held.width) * held.height * 3 / 2);
        Check(held.copy_to_nv12(held.owner, before.data(), before.size()) == 0,
            "retained native frame could not be copied before Stop");

        unsigned count = observation->Count();
        Check(capture.SwitchTo(current) == 0, "same-display SwitchTo failed");
        Check(observation->WaitFor(count + 1), "capture stalled after same-display SwitchTo");
        count = observation->Count();
        capture.SetCaptureFrameRate(5);
        Check(observation->WaitFor(count + 1), "capture stalled after frame-rate change");
        Check(capture.Pause(current) == 0, "Pause failed");
        Check(capture.Resume(current) == 0, "Resume failed");
        count = observation->Count();
        Check(observation->WaitFor(count + 1), "capture stalled after Pause/Resume");
        Check(capture.Stop() == 0, "Stop failed");
        count = observation->Count();
        unsigned callbacks = observation->Callbacks();
        std::this_thread::sleep_for(300ms);
        Check(observation->Callbacks() == callbacks, "callback arrived after Stop returned");

        std::vector<uint8_t> after(before.size());
        Check(held.copy_to_nv12(held.owner, after.data(), after.size()) == 0,
            "retained frame could not be copied after Stop");
        Check(before == after, "producer overwrote a retained native frame");
        Check(capture.Start(false) == 0, "restart failed");
        Check(observation->WaitFor(count + 1), "no valid frame after restart");
        Check(capture.Stop() == 0, "Stop after restart failed");
        Check(capture.Destroy() == 0, "Destroy failed");
        count = observation->Count();
        callbacks = observation->Callbacks();
        std::this_thread::sleep_for(300ms);
        Check(observation->Callbacks() == callbacks, "callback arrived after Destroy");
    }

    std::vector<uint8_t> afterDestroy(before.size());
    Check(held.copy_to_nv12(held.owner, afterDestroy.data(), afterDestroy.size()) == 0,
        "retained frame could not be copied after capture destruction");
    Check(before == afterDestroy, "retained frame changed after capture destruction");
    Check(observation->Invalid() == 0, "invalid native frame was delivered");
    std::printf("lifecycle=pass frames=%u invalid_frames=%u width=%u height=%u "
        "retained_after_stop=true retained_after_destroy=true callbacks_after_stop=0\n",
        observation->Count(), observation->Invalid(), held.width, held.height);

    if (shouldEncode)
    {
        CheckHevc(held);
    }
}
}

int main(int argc, char** argv)
{
    std::setvbuf(stdout, nullptr, _IOLBF, 0);
    const bool shouldEncode = argc == 2 && std::strcmp(argv[1], "--hevc") == 0;
    if (argc > 2 || (argc == 2 && !shouldEncode))
    {
        std::fprintf(stderr, "Usage: cgdisplaystreamtest [--hevc]\n");
        return 64;
    }

    if (!CGPreflightScreenCaptureAccess())
    {
        std::fprintf(stderr, "SKIP: caller lacks screen recording permission; no prompt requested.\n");
        return 77;
    }

    try
    {
        CheckLifecycle(shouldEncode);
        return 0;
    }
    catch (const std::exception& error)
    {
        std::fprintf(stderr, "FAIL: %s\n", error.what());
        return 1;
    }
}
