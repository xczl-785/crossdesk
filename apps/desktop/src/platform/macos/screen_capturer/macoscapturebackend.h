#ifndef CROSSDESK_MACOS_CAPTURE_BACKEND_H
#define CROSSDESK_MACOS_CAPTURE_BACKEND_H

#include <cstdlib>
#include <cstring>

namespace crossdesk
{
enum class MacCaptureBackend
{
    CAPTURE_SCK,
    CAPTURE_CGDISPLAYSTREAM
};

inline MacCaptureBackend ParseMacCaptureBackend(const char* value)
{
    if (value && std::strcmp(value, "cgdisplaystream") == 0)
    {
        return MacCaptureBackend::CAPTURE_CGDISPLAYSTREAM;
    }

    return MacCaptureBackend::CAPTURE_SCK;
}

inline MacCaptureBackend SelectedMacCaptureBackend()
{
    // Both the capture factory and the privacy backend share this process-wide
    // choice. Environment mutation must not leave them on different backends.
    static const auto backend = ParseMacCaptureBackend(
        std::getenv("CROSSDESK_MACOS_CAPTURE_BACKEND"));

    return backend;
}

inline const char* SelectedMacCapturePrivacyRestriction()
{
    if (SelectedMacCaptureBackend() == MacCaptureBackend::CAPTURE_CGDISPLAYSTREAM)
    {
        return "Privacy screen is unavailable with the experimental CGDisplayStream backend";
    }

    return nullptr;
}
}

#endif
