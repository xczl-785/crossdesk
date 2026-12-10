#ifndef CROSSDESK_MACOS_CAPS_LOCK_EVENT_H
#define CROSSDESK_MACOS_CAPS_LOCK_EVENT_H

#include <ApplicationServices/ApplicationServices.h>

namespace crossdesk
{
// The caller owns the returned event, or receives nullptr on failure.
CGEventRef CreateMacCapsLockEvent(bool isDown, CGEventFlags flags);
}

#endif
