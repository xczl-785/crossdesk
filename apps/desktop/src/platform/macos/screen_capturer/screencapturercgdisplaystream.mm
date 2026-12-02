#include "screencapturercgdisplaystream.h"
#include "cgdisplayframe.h"

#include <CoreGraphics/CoreGraphics.h>
#include <CoreVideo/CoreVideo.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <limits>
#include <mutex>
#include <thread>
#include <utility>

#include "display_stream_id.h"
#include "rd_log.h"
#include "video_resolution_limit.h"

namespace crossdesk {
namespace {

using Clock = std::chrono::steady_clock;
constexpr int STOP_TIMEOUT_SECONDS = 3;
constexpr unsigned STREAM_QUEUE_DEPTH = 5;
char CAPTURE_QUEUE_KEY;

// Resolve both entry points and keys at runtime. An unused experimental backend
// must not add a load-time dependency on an API removed by a future macOS.
class DisplayStreamApi
{
public:
    using CreateFunction = CGDisplayStreamRef (*)(CGDirectDisplayID, size_t, size_t,
        int32_t, CFDictionaryRef, dispatch_queue_t, CGDisplayStreamFrameAvailableHandler);
    using StreamFunction = CGError (*)(CGDisplayStreamRef);

    DisplayStreamApi()
    {
        m_create = reinterpret_cast<CreateFunction>(
            dlsym(RTLD_DEFAULT, "CGDisplayStreamCreateWithDispatchQueue"));
        m_start = reinterpret_cast<StreamFunction>(dlsym(RTLD_DEFAULT, "CGDisplayStreamStart"));
        m_stop = reinterpret_cast<StreamFunction>(dlsym(RTLD_DEFAULT, "CGDisplayStreamStop"));
        m_cursor = Constant("kCGDisplayStreamShowCursor");
        m_interval = Constant("kCGDisplayStreamMinimumFrameTime");
        m_depth = Constant("kCGDisplayStreamQueueDepth");
        m_matrix = Constant("kCGDisplayStreamYCbCrMatrix");
        m_colorSpace = Constant("kCGDisplayStreamColorSpace");
    }

    bool Available() const
    {
        return m_create && m_start && m_stop && m_cursor && m_interval && m_depth &&
            m_matrix && m_colorSpace;
    }

    CreateFunction m_create = nullptr;
    StreamFunction m_start = nullptr;
    StreamFunction m_stop = nullptr;
    CFStringRef m_cursor = nullptr;
    CFStringRef m_interval = nullptr;
    CFStringRef m_depth = nullptr;
    CFStringRef m_matrix = nullptr;
    CFStringRef m_colorSpace = nullptr;

private:
    static CFStringRef Constant(const char* name)
    {
        auto address = static_cast<CFStringRef*>(dlsym(RTLD_DEFAULT, name));

        return address ? *address : nullptr;
    }
};

const DisplayStreamApi& Api()
{
    static const DisplayStreamApi api;

    return api;
}

class CaptureSession
{
public:
    CaptureSession(ScreenCapturer::cb_desktop_data callback, std::string streamId)
        : m_callback(std::move(callback)), m_streamId(std::move(streamId))
    {
        m_queue = dispatch_queue_create("crossdesk.cgdisplaystream.frames", nullptr);
        dispatch_queue_set_specific(m_queue, &CAPTURE_QUEUE_KEY, &CAPTURE_QUEUE_KEY, nullptr);
        m_stopped = dispatch_semaphore_create(0);
    }

    void Deliver(const std::shared_ptr<CgDisplayFrame>& image)
    {
        std::lock_guard lock(m_deliveryMutex);
        if (!m_accepting.load() || !m_callback)
        {
            return;
        }

        const auto* native = image->Native();
        if (m_resetPending.exchange(false))
        {
            m_callback(nullptr, ScreenCapturer::kBackendReset, 0, 0, "", nullptr);
        }

        m_callback(nullptr, static_cast<int>(size_t(native->width) * native->height * 3 / 2),
            native->width, native->height, m_streamId.c_str(), native);
        m_lastDelivery = Clock::now();
    }

    void Receive(CGDisplayStreamFrameStatus status, IOSurfaceRef surface)
    {
        if (status == kCGDisplayStreamFrameStatusStopped)
        {
            m_accepting = false;
            m_didStop = true;
            dispatch_semaphore_signal(m_stopped);
            ReleaseRetiredStream();
            return;
        }

        if (!m_accepting.load() || status != kCGDisplayStreamFrameStatusFrameComplete || !surface)
        {
            return;
        }

        auto image = CgDisplayFrame::Create(surface, m_outstanding);
        if (!image)
        {
            return;
        }

        m_latest = std::move(image);
        Deliver(m_latest);
    }

    void ReleaseRetiredStream()
    {
        // Both this and the timeout handoff run on m_queue. The stream cannot
        // release its callback storage until the stopped callback has returned.
        if (m_didStop && m_retiredStream)
        {
            auto stream = std::exchange(m_retiredStream, nullptr);
            dispatch_async(m_queue, ^{ CFRelease(stream); });
        }
    }

    dispatch_queue_t m_queue = nullptr;
    dispatch_semaphore_t m_stopped = nullptr;
    dispatch_source_t m_timer = nullptr;
    std::atomic<bool> m_accepting{true};
    std::atomic<bool> m_resetPending{true};
    std::mutex m_deliveryMutex;
    ScreenCapturer::cb_desktop_data m_callback;
    std::string m_streamId;
    std::shared_ptr<std::atomic<unsigned>> m_outstanding =
        std::make_shared<std::atomic<unsigned>>(0);
    std::shared_ptr<CgDisplayFrame> m_latest;
    Clock::time_point m_lastDelivery{};
    std::atomic<bool> m_didStop{false};
    CGDisplayStreamRef m_retiredStream = nullptr;
};

bool OnCaptureQueue()
{
    return dispatch_get_specific(&CAPTURE_QUEUE_KEY) != nullptr;
}

std::vector<DisplayInfo> EnumerateDisplays()
{
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(0, nullptr, &count) != kCGErrorSuccess || count == 0)
    {
        return {};
    }

    std::vector<CGDirectDisplayID> ids(count);
    if (CGGetOnlineDisplayList(count, ids.data(), &count) != kCGErrorSuccess)
    {
        return {};
    }

    std::vector<DisplayInfo> result;
    for (uint32_t index = 0; index < count; ++index)
    {
        const auto id = ids[index];
        if (CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay)
        {
            continue;
        }

        const auto bounds = CGDisplayBounds(id);
        result.emplace_back(reinterpret_cast<void*>(uintptr_t(id)),
            MakeDisplayStreamId(result.size()), CGDisplayIsMain(id),
            static_cast<int>(bounds.origin.x), static_cast<int>(bounds.origin.y),
            static_cast<int>(CGRectGetMaxX(bounds)), static_cast<int>(CGRectGetMaxY(bounds)));
    }

    return result;
}

std::pair<size_t, size_t> PixelSize(CGDirectDisplayID display)
{
    auto mode = CGDisplayCopyDisplayMode(display);
    if (!mode)
    {
        return {};
    }

    const auto width = CGDisplayModeGetPixelWidth(mode);
    const auto height = CGDisplayModeGetPixelHeight(mode);
    CGDisplayModeRelease(mode);

    return {width, height};
}

} // namespace

class ScreenCapturerCgDisplayStream::Impl
{
public:
    int Init(int fps, cb_desktop_data callback)
    {
        if (OnCaptureQueue() || !callback || !Api().Available() || !CGPreflightScreenCaptureAccess())
        {
            LOG_ERROR("CGDisplayStream initialization failed: API, permission or callback unavailable");
            return -1;
        }

        std::lock_guard lock(m_operationMutex);
        if (m_initialized)
        {
            return -1;
        }

        auto displays = EnumerateDisplays();
        if (displays.empty())
        {
            LOG_ERROR("CGDisplayStream requires an online display");
            return -1;
        }

        {
            std::lock_guard metadataLock(m_metadataMutex);
            m_displays = std::move(displays);
            m_currentMonitor = 0;
        }
        m_callback = std::move(callback);
        m_fps = std::clamp(fps, 1, 144);
        m_initialized = true;
        m_shutdown = false;
        m_monitor = std::thread([this] { Monitor(); });
        LOG_INFO("Experimental macOS capture backend selected: CGDisplayStream");

        return 0;
    }

    int Start(bool showCursor)
    {
        if (OnCaptureQueue())
        {
            return -1;
        }

        std::lock_guard lock(m_operationMutex);
        if (!m_initialized || m_stopFailed)
        {
            return -1;
        }

        m_requested = true;
        m_paused = false;
        if (m_stream && m_showCursor == showCursor)
        {
            return 0;
        }

        if (StopLocked() != 0)
        {
            return -1;
        }

        m_showCursor = showCursor;

        const int result = StartLocked();
        if (result != 0)
        {
            m_requested = false;
        }

        return result;
    }

    int Stop()
    {
        if (OnCaptureQueue())
        {
            return -1;
        }

        std::lock_guard lock(m_operationMutex);
        m_requested = false;
        m_paused = false;

        return StopLocked();
    }

    int Destroy()
    {
        if (OnCaptureQueue())
        {
            return -1;
        }

        m_shutdown = true;
        m_wake.notify_all();
        if (m_monitor.joinable())
        {
            m_monitor.join();
        }

        std::lock_guard lock(m_operationMutex);
        m_requested = false;
        m_paused = false;
        const int result = StopLocked();
        m_callback = {};
        m_initialized = false;

        return result;
    }

    int Select(int monitorIndex)
    {
        if (OnCaptureQueue())
        {
            return -1;
        }

        std::lock_guard lock(m_operationMutex);
        {
            std::lock_guard metadataLock(m_metadataMutex);
            if (monitorIndex < 0 || size_t(monitorIndex) >= m_displays.size())
            {
                return -1;
            }
            if (monitorIndex == m_currentMonitor)
            {
                return 0;
            }
        }

        if (StopLocked() != 0)
        {
            return -1;
        }

        {
            std::lock_guard metadataLock(m_metadataMutex);
            m_currentMonitor = monitorIndex;
        }

        return m_requested && !m_paused ? StartLocked() : 0;
    }

    int Pause(bool paused, int monitorIndex)
    {
        if (OnCaptureQueue())
        {
            return -1;
        }

        std::lock_guard lock(m_operationMutex);
        {
            std::lock_guard metadataLock(m_metadataMutex);
            if (monitorIndex != m_currentMonitor)
            {
                return -1;
            }
        }
        m_paused = paused;

        return paused ? StopLocked() : (m_requested && !m_stream ? StartLocked() : 0);
    }

    void SetRate(int fps)
    {
        if (OnCaptureQueue())
        {
            return;
        }

        std::lock_guard lock(m_operationMutex);
        fps = std::clamp(fps, 1, 144);
        if (fps == m_fps)
        {
            return;
        }

        m_fps = fps;
        if (m_requested && !m_paused && StopLocked() == 0)
        {
            StartLocked();
        }
    }

    std::vector<DisplayInfo> Displays() const
    {
        std::lock_guard lock(m_metadataMutex);
        auto displays = m_displays;
        for (auto& display : displays)
        {
            const auto id = static_cast<CGDirectDisplayID>(reinterpret_cast<uintptr_t>(display.handle));
            if (!CGDisplayIsOnline(id) || !CGDisplayIsActive(id))
            {
                display.handle = nullptr;
                display.left = display.top = display.right = display.bottom = 0;
                display.width = display.height = 0;
                continue;
            }

            const auto bounds = CGDisplayBounds(id);
            display.left = bounds.origin.x;
            display.top = bounds.origin.y;
            display.right = CGRectGetMaxX(bounds);
            display.bottom = CGRectGetMaxY(bounds);
            display.width = display.right - display.left;
            display.height = display.bottom - display.top;
        }

        return displays;
    }

    int CurrentMonitor() const
    {
        std::lock_guard lock(m_metadataMutex);

        return m_currentMonitor;
    }

    bool Refresh(const std::function<bool(size_t)>& accept)
    {
        if (OnCaptureQueue() || !accept)
        {
            return false;
        }

        std::lock_guard lock(m_operationMutex);
        if (m_requested || m_stream)
        {
            return false;
        }

        auto displays = EnumerateDisplays();
        if (displays.empty() || !accept(displays.size()))
        {
            return false;
        }

        std::lock_guard metadataLock(m_metadataMutex);
        if (displays == m_displays)
        {
            return false;
        }

        m_displays = std::move(displays);
        m_currentMonitor = 0;

        return true;
    }

private:
    CGDirectDisplayID SelectedDisplay() const
    {
        std::lock_guard lock(m_metadataMutex);
        if (m_currentMonitor < 0 || size_t(m_currentMonitor) >= m_displays.size())
        {
            return 0;
        }

        return static_cast<CGDirectDisplayID>(
            reinterpret_cast<uintptr_t>(m_displays[m_currentMonitor].handle));
    }

    int StartLocked()
    {
        if (m_stopFailed)
        {
            return -1;
        }

        const auto display = SelectedDisplay();
        const auto pixels = PixelSize(display);
        if (!display || !CGDisplayIsOnline(display) || !CGDisplayIsActive(display) ||
            pixels.first < 2 || pixels.second < 2 || pixels.first > 32768 || pixels.second > 32768)
        {
            return -1;
        }

        const auto size = minirtc::FitVideoResolution(pixels.first, pixels.second, 0, 0);
        const auto session = std::make_shared<CaptureSession>(m_callback,
            MakeDisplayStreamId(CurrentMonitor()));
        const double interval = 1.0 / m_fps;
        const int queueDepth = STREAM_QUEUE_DEPTH;
        auto frameTime = CFNumberCreate(nullptr, kCFNumberDoubleType, &interval);
        auto depth = CFNumberCreate(nullptr, kCFNumberIntType, &queueDepth);
        auto colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        const auto& api = Api();
        const void* keys[] = {api.m_cursor, api.m_interval, api.m_depth, api.m_matrix, api.m_colorSpace};
        const void* values[] = {m_showCursor ? kCFBooleanTrue : kCFBooleanFalse, frameTime,
            depth, kCGDisplayStreamYCbCrMatrix_ITU_R_601_4, colorSpace};
        auto properties = CFDictionaryCreate(nullptr, keys, values, 5,
            &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        auto stream = api.m_create(display, size.first, size.second,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, properties, session->m_queue,
            ^(CGDisplayStreamFrameStatus status, uint64_t, IOSurfaceRef surface, CGDisplayStreamUpdateRef)
            {
                @autoreleasepool
                {
                    try
                    {
                        session->Receive(status, surface);
                    }
                    catch (const std::exception& error)
                    {
                        LOG_ERROR("CGDisplayStream frame delivery failed: {}", error.what());
                    }
                }
            });
        CFRelease(properties);
        CFRelease(colorSpace);
        CFRelease(depth);
        CFRelease(frameTime);
        if (!stream)
        {
            LOG_ERROR("CGDisplayStream could not create an NV12 stream for display {}", display);
            return -1;
        }

        const auto error = api.m_start(stream);
        if (error != kCGErrorSuccess)
        {
            session->m_accepting = false;
            CFRelease(stream);
            LOG_ERROR("CGDisplayStream start failed: {}", static_cast<int>(error));
            return -1;
        }

        m_stream = stream;
        m_session = session;
        m_sourcePixels = pixels;
        session->m_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, session->m_queue);
        dispatch_source_set_timer(session->m_timer,
            dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, 10 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(session->m_timer, ^
        {
            if (session->m_accepting.load() && session->m_latest &&
                Clock::now() - session->m_lastDelivery >= ScreenCapturer::kIdleRefreshInterval)
            {
                session->Deliver(session->m_latest);
            }
        });
        dispatch_resume(session->m_timer);
        LOG_INFO("CGDisplayStream native NV12 capture started: display={}, {}x{}, fps={}",
            display, size.first, size.second, m_fps);

        return 0;
    }

    int StopLocked()
    {
        if (!m_stream)
        {
            return m_stopFailed ? -1 : 0;
        }

        const auto session = std::move(m_session);
        const auto stream = std::exchange(m_stream, nullptr);
        session->m_accepting = false;
        if (session->m_timer)
        {
            dispatch_source_cancel(session->m_timer);
            session->m_timer = nullptr;
        }

        // Returning from Stop must end every call into the owning application.
        // Late native callbacks only retain the disabled session, never this Impl.
        {
            std::lock_guard deliveryLock(session->m_deliveryMutex);
            session->m_callback = {};
        }
        const auto error = session->m_didStop.load() ? kCGErrorSuccess : Api().m_stop(stream);
        const bool stopped = dispatch_semaphore_wait(session->m_stopped,
            dispatch_time(DISPATCH_TIME_NOW, STOP_TIMEOUT_SECONDS * NSEC_PER_SEC)) == 0;
        if (stopped)
        {
            dispatch_sync(session->m_queue, ^{});
            CFRelease(stream);
        }
        else
        {
            // Hand off release to the native stopped event, including a stopped
            // event racing the timeout. Never free a still-running stream.
            dispatch_async(session->m_queue, ^
            {
                session->m_retiredStream = stream;
                session->ReleaseRetiredStream();
            });
        }
        if (!stopped || error != kCGErrorSuccess)
        {
            m_stopFailed = true;
            LOG_ERROR("CGDisplayStream stop failed: error={}, stopped={}; restart process before retry",
                static_cast<int>(error), stopped);
            return -1;
        }

        return 0;
    }

    void Monitor()
    {
        std::unique_lock waitLock(m_waitMutex);
        while (!m_wake.wait_for(waitLock, std::chrono::milliseconds(500),
            [this] { return m_shutdown.load(); }))
        {
            std::lock_guard lock(m_operationMutex);
            if (!m_requested || m_paused || m_stopFailed)
            {
                continue;
            }

            const auto display = SelectedDisplay();
            const bool available = display && CGDisplayIsActive(display) && CGDisplayIsOnline(display);
            const auto pixels = available ? PixelSize(display) : std::pair<size_t, size_t>{};
            if ((!available && m_stream) || (m_stream &&
                (pixels != m_sourcePixels || !m_session->m_accepting.load())))
            {
                StopLocked();
            }

            if (available && !m_stream && !m_stopFailed)
            {
                if (StartLocked() == 0)
                {
                    LOG_INFO("CGDisplayStream resumed after a display change");
                }
            }
        }
    }

    std::mutex m_operationMutex;
    mutable std::mutex m_metadataMutex;
    std::vector<DisplayInfo> m_displays;
    int m_currentMonitor = 0;
    int m_fps = 60;
    bool m_initialized = false;
    bool m_requested = false;
    bool m_paused = false;
    bool m_showCursor = false;
    bool m_stopFailed = false;
    cb_desktop_data m_callback;
    CGDisplayStreamRef m_stream = nullptr;
    std::shared_ptr<CaptureSession> m_session;
    std::pair<size_t, size_t> m_sourcePixels{};
    std::atomic<bool> m_shutdown{true};
    std::thread m_monitor;
    std::mutex m_waitMutex;
    std::condition_variable m_wake;
};

ScreenCapturerCgDisplayStream::ScreenCapturerCgDisplayStream() : m_impl(std::make_unique<Impl>()) {}
ScreenCapturerCgDisplayStream::~ScreenCapturerCgDisplayStream() { m_impl->Destroy(); }
int ScreenCapturerCgDisplayStream::Init(int fps, cb_desktop_data callback)
{
    return m_impl->Init(fps, std::move(callback));
}
void ScreenCapturerCgDisplayStream::SetCaptureFrameRate(int fps) { m_impl->SetRate(fps); }
int ScreenCapturerCgDisplayStream::Start(bool showCursor) { return m_impl->Start(showCursor); }
int ScreenCapturerCgDisplayStream::Stop() { return m_impl->Stop(); }
int ScreenCapturerCgDisplayStream::Destroy() { return m_impl->Destroy(); }
int ScreenCapturerCgDisplayStream::Pause(int index) { return m_impl->Pause(true, index); }
int ScreenCapturerCgDisplayStream::Resume(int index) { return m_impl->Pause(false, index); }
int ScreenCapturerCgDisplayStream::SwitchTo(int index) { return m_impl->Select(index); }
int ScreenCapturerCgDisplayStream::ResetToInitialMonitor() { return m_impl->Select(0); }
int ScreenCapturerCgDisplayStream::GetCurrentMonitorIndex() const { return m_impl->CurrentMonitor(); }
std::vector<DisplayInfo> ScreenCapturerCgDisplayStream::GetDisplayInfoList() { return m_impl->Displays(); }
bool ScreenCapturerCgDisplayStream::RefreshIdleDisplays(const std::function<bool(size_t)>& accept)
{
    return m_impl->Refresh(accept);
}

} // namespace crossdesk
