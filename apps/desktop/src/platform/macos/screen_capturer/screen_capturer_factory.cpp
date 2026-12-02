#include "screen_capturer_factory.h"

#include "screen_capturer_sck.h"
#include "macoscapturebackend.h"
#include "screencapturercgdisplaystream.h"

namespace crossdesk {

ScreenCapturer* ScreenCapturerFactory::Create() {
  if (SelectedMacCaptureBackend() == MacCaptureBackend::CAPTURE_CGDISPLAYSTREAM)
  {
    return new ScreenCapturerCgDisplayStream();
  }
  return new ScreenCapturerSck();
}

}  // namespace crossdesk
