#include "macoscapturebackend.h"

#include <cassert>
#include <cstdio>
#include <cstdlib>
#include <string_view>
#include <thread>
#include <vector>

int main(int argc, char** argv)
{
    using crossdesk::MacCaptureBackend;
    using crossdesk::SelectedMacCaptureBackend;

    assert(argc == 2);
    const std::string_view scenario(argv[1]);
    const char* value = nullptr;
    auto expected = MacCaptureBackend::CAPTURE_SCK;
    if (scenario == "empty")
    {
        value = "";
    }
    else if (scenario == "sck")
    {
        value = "screencapturekit";
    }
    else if (scenario == "cgdisplaystream")
    {
        value = "cgdisplaystream";
        expected = MacCaptureBackend::CAPTURE_CGDISPLAYSTREAM;
    }
    else if (scenario == "unknown")
    {
        value = "CGDisplayStream";
    }
    else
    {
        assert(scenario == "unset");
    }

#if defined(CROSSDESK_RESEARCH_BUILD) && CROSSDESK_RESEARCH_BUILD
    if (scenario == "unset" || scenario == "empty")
    {
        expected = MacCaptureBackend::CAPTURE_CGDISPLAYSTREAM;
    }
#endif

    if (value)
    {
        assert(setenv("CROSSDESK_MACOS_CAPTURE_BACKEND", value, 1) == 0);
    }
    else
    {
        assert(unsetenv("CROSSDESK_MACOS_CAPTURE_BACKEND") == 0);
    }

    assert(SelectedMacCaptureBackend() == expected);
    const char* expectedRestriction = expected == MacCaptureBackend::CAPTURE_CGDISPLAYSTREAM
        ? "Privacy screen is unavailable with the experimental CGDisplayStream backend"
        : nullptr;
    const char* restriction = crossdesk::SelectedMacCapturePrivacyRestriction();
    assert((restriction == nullptr) == (expectedRestriction == nullptr));
    if (restriction)
    {
        assert(std::string_view(restriction) == expectedRestriction);
    }

    // Capture and privacy selection must agree even if another subsystem mutates
    // the process environment after the first selection.
    const char* otherValue = expected == MacCaptureBackend::CAPTURE_CGDISPLAYSTREAM
        ? "screencapturekit" : "cgdisplaystream";
    assert(setenv("CROSSDESK_MACOS_CAPTURE_BACKEND", otherValue, 1) == 0);
    std::vector<std::thread> workers;
    for (int index = 0; index < 8; ++index)
    {
        workers.emplace_back([expected, expectedRestriction]
        {
            assert(SelectedMacCaptureBackend() == expected);
            assert((crossdesk::SelectedMacCapturePrivacyRestriction() == nullptr) ==
                (expectedRestriction == nullptr));
        });
    }
    for (auto& worker : workers)
    {
        worker.join();
    }

    std::printf("selection scenario %s passed\n", argv[1]);
    return 0;
}
