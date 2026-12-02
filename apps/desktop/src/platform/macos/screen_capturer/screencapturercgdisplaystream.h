#ifndef CROSSDESK_SCREENCAPTURERCGDISPLAYSTREAM_H
#define CROSSDESK_SCREENCAPTURERCGDISPLAYSTREAM_H

#include <memory>

#include "screen_capturer.h"

namespace crossdesk {

class ScreenCapturerCgDisplayStream final : public ScreenCapturer
{
public:
    ScreenCapturerCgDisplayStream();
    ~ScreenCapturerCgDisplayStream() override;

    int Init(int fps, cb_desktop_data callback) override;
    void SetCaptureFrameRate(int fps) override;
    int Start(bool showCursor) override;
    int Stop() override;
    int Destroy() override;
    int Pause(int monitorIndex) override;
    int Resume(int monitorIndex) override;
    int SwitchTo(int monitorIndex) override;
    int ResetToInitialMonitor() override;
    int GetCurrentMonitorIndex() const override;
    std::vector<DisplayInfo> GetDisplayInfoList() override;
    bool RefreshIdleDisplays(const std::function<bool(size_t)>& accept) override;

private:
    class Impl;
    std::unique_ptr<Impl> m_impl;
};

} // namespace crossdesk

#endif
