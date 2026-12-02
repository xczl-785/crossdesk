#include <CoreGraphics/CoreGraphics.h>
#include <CoreVideo/CoreVideo.h>
#include <IOSurface/IOSurface.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>

#include <atomic>
#include <cstdio>
#include <cstring>
#include <memory>

// This diagnostic counts frames without saving or encoding screen contents.
// Build for macOS 14: the SDK marks CGDisplayStream obsolete for 15+ targets.
int main(int argc, char** argv)
{
    const bool shouldCapture = argc == 2 && std::strcmp(argv[1], "--capture") == 0;
    if (argc > 2 || (argc == 2 && !shouldCapture))
    {
        std::fprintf(stderr, "Usage: cgdisplaystreamprobe [--capture]\n");
        return 64;
    }

    auto createStream = reinterpret_cast<decltype(&CGDisplayStreamCreateWithDispatchQueue)>(
        dlsym(RTLD_DEFAULT, "CGDisplayStreamCreateWithDispatchQueue"));
    auto startStream = reinterpret_cast<decltype(&CGDisplayStreamStart)>(
        dlsym(RTLD_DEFAULT, "CGDisplayStreamStart"));
    auto stopStream = reinterpret_cast<decltype(&CGDisplayStreamStop)>(
        dlsym(RTLD_DEFAULT, "CGDisplayStreamStop"));
    const bool hasApi = createStream && startStream && stopStream;
    const bool hasPermission = CGPreflightScreenCaptureAccess();
    std::printf("api_available=%s screen_capture_permission=%s\n",
                hasApi ? "true" : "false", hasPermission ? "true" : "false");

    if (!hasApi)
    {
        return 1;
    }

    if (!shouldCapture)
    {
        return 0;
    }

    if (!hasPermission)
    {
        std::fprintf(stderr, "Capture skipped: screen recording permission is required.\n");
        return 2;
    }

    constexpr size_t OUTPUT_WIDTH = 640;
    constexpr size_t OUTPUT_HEIGHT = 360;
    constexpr double MINIMUM_FRAME_TIME = 0.1;
    constexpr int CAPTURE_SECONDS = 5;
    auto frameCount = std::make_shared<std::atomic<unsigned>>(0);
    auto invalidCount = std::make_shared<std::atomic<unsigned>>(0);
    dispatch_queue_t queue = dispatch_queue_create("crossdesk.cgdisplaystream.probe", nullptr);
    dispatch_semaphore_t finished = dispatch_semaphore_create(0);
    dispatch_semaphore_t stopped = dispatch_semaphore_create(0);
    CFNumberRef minimumFrameTime = CFNumberCreate(
        kCFAllocatorDefault, kCFNumberDoubleType, &MINIMUM_FRAME_TIME);
    const void* keys[] = {kCGDisplayStreamShowCursor, kCGDisplayStreamMinimumFrameTime};
    const void* values[] = {kCFBooleanFalse, minimumFrameTime};
    CFDictionaryRef properties = CFDictionaryCreate(kCFAllocatorDefault, keys, values, 2,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CGDisplayStreamRef stream = createStream(CGMainDisplayID(), OUTPUT_WIDTH, OUTPUT_HEIGHT,
        kCVPixelFormatType_32BGRA, properties, queue,
        ^(CGDisplayStreamFrameStatus status, uint64_t, IOSurfaceRef surface, CGDisplayStreamUpdateRef)
        {
            if (status == kCGDisplayStreamFrameStatusStopped)
            {
                dispatch_semaphore_signal(stopped);
                return;
            }

            if (status != kCGDisplayStreamFrameStatusFrameComplete)
            {
                return;
            }

            if (!surface || IOSurfaceGetWidth(surface) != OUTPUT_WIDTH ||
                IOSurfaceGetHeight(surface) != OUTPUT_HEIGHT)
            {
                invalidCount->fetch_add(1);
                return;
            }

            // The borrowed surface is consumed inside this callback only.
            frameCount->fetch_add(1);
        });
    CFRelease(properties);
    CFRelease(minimumFrameTime);

    if (!stream)
    {
        std::fprintf(stderr, "stream_created=false\n");
        return 3;
    }

    const CGError startError = startStream(stream);
    std::printf("stream_created=true start_error=%d\n", startError);
    if (startError != kCGErrorSuccess)
    {
        CFRelease(stream);
        return 4;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, CAPTURE_SECONDS * NSEC_PER_SEC), queue,
        ^{ dispatch_semaphore_signal(finished); });
    const bool didFinish = dispatch_semaphore_wait(
        finished, dispatch_time(DISPATCH_TIME_NOW, (CAPTURE_SECONDS + 3) * NSEC_PER_SEC)) == 0;
    if (!didFinish)
    {
        std::fprintf(stderr, "Capture queue did not finish within the observation deadline.\n");
    }

    const CGError stopError = stopStream(stream);
    const bool didStop = dispatch_semaphore_wait(
        stopped, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)) == 0;
    std::printf("frames=%u invalid_frames=%u stop_error=%d stopped_callback=%s\n",
        frameCount->load(), invalidCount->load(), stopError, didStop ? "true" : "false");

    if (!didStop)
    {
        // Apple requires the stopped callback before releasing a running stream.
        // Let process teardown reclaim it if the callback never arrives.
        return 5;
    }

    dispatch_sync(queue, ^{});
    CFRelease(stream);

    return didFinish && frameCount->load() > 0 && invalidCount->load() == 0 &&
        stopError == kCGErrorSuccess ? 0 : 6;
}
