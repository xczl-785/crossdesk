#include "macoscapslockevent.h"

#import <AppKit/AppKit.h>
#include <IOKit/hidsystem/ev_keymap.h>

namespace crossdesk
{
CGEventRef CreateMacCapsLockEvent(bool isDown, CGEventFlags flags)
{
    @autoreleasepool
    {
        // Native Caps Lock carries auxiliary down/up events. macOS uses their
        // duration for input-source switching and hold-to-lock behavior.
        const int transition = isDown ? NX_KEYDOWN : NX_KEYUP;
        NSEvent* event = [NSEvent otherEventWithType:NSEventTypeSystemDefined
            location:NSZeroPoint
            modifierFlags:static_cast<NSEventModifierFlags>(flags)
            timestamp:NSProcessInfo.processInfo.systemUptime
            windowNumber:0
            context:nil
            subtype:NX_SUBTYPE_AUX_CONTROL_BUTTONS
            data1:(NX_KEYTYPE_CAPS_LOCK << 16) | (transition << 8)
            data2:-1];
        CGEventRef nativeEvent = event.CGEvent;
        if (!nativeEvent)
        {
            return nullptr;
        }

        return CGEventCreateCopy(nativeEvent);
    }
}
}
