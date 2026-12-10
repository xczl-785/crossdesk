#import <AppKit/AppKit.h>
#include <Carbon/Carbon.h>
#include <IOKit/hidsystem/IOHIDLib.h>
#include <IOKit/hidsystem/ev_keymap.h>

#include <iostream>
#include <vector>
#include <unistd.h>

namespace {
std::vector<CGEventRef> posted;
int lockWrites = 0;
void RecordPost(CGEventTapLocation, CGEventRef event)
{
    posted.push_back(CGEventCreateCopy(event));
}
kern_return_t ReadLock(io_connect_t, int, bool* locked)
{
    *locked = false;
    return KERN_SUCCESS;
}
kern_return_t WriteLock(io_connect_t, int, bool)
{
    ++lockWrites;
    return KERN_SUCCESS;
}
}

// Inspect the real injection path without posting to the user's session.
#define _RD_LOG_H_
#define LOG_ERROR(...) ((void)0)
#define CGEventPost RecordPost
#define IOHIDGetModifierLockState ReadLock
#define IOHIDSetModifierLockState WriteLock
#include "../src/platform/macos/input/keyboard/keyboard_capturer.cpp"
#undef CGEventPost
#undef IOHIDGetModifierLockState
#undef IOHIDSetModifierLockState

int main()
{
    @autoreleasepool
    {
        crossdesk::PlatformKeyboardCapturer capturer;
        bool ok = true;
        // An unmatched release and autorepeat must not introduce extra presses.
        capturer.SendKeyboardCommand(0x14, false);
        for (int press = 0; press < 3; ++press)
        {
            if (press == 2)
            {
                capturer.injected_modifier_state_.Update(0xA0, true);
            }
            ok &= capturer.SendKeyboardCommand(0x14, true) == 0;
            ok &= capturer.SendKeyboardCommand(0x14, true) == 0;
            ok &= capturer.SendKeyboardCommand(0x14, false) == 0;
            ok &= capturer.SendKeyboardCommand(0x14, false) == 0;
        }
        ok &= posted.size() == 6;
        for (size_t index = 0; index < posted.size(); ++index)
        {
            NSEvent* event = [NSEvent eventWithCGEvent:posted[index]];
            const int transition = index % 2 == 0 ? NX_KEYDOWN : NX_KEYUP;
            const bool shiftHeld = index >= 4;
            if (event.type != NSEventTypeSystemDefined ||
                event.subtype != NX_SUBTYPE_AUX_CONTROL_BUTTONS ||
                event.data1 != ((NX_KEYTYPE_CAPS_LOCK << 16) | (transition << 8)) ||
                !!(event.modifierFlags & NSEventModifierFlagShift) != shiftHeld ||
                CGEventGetIntegerValueField(posted[index], kCGEventSourceUserData) !=
                    crossdesk::kCrossDeskInjectedEvent ||
                CGEventGetIntegerValueField(posted[index], kCGEventSourceUnixProcessID) !=
                    getpid())
            {
                std::cerr << "Caps Lock must retain native press/release semantics\n";
                ok = false;
            }
            CFRelease(posted[index]);
        }
        if (lockWrites != 0)
        {
            std::cerr << "Caps Lock must not force the system's lock state\n";
            ok = false;
        }
        if (ok)
        {
            std::cout << "macOS native Caps Lock injection: PASS\n";
        }
        return ok ? 0 : 1;
    }
}
