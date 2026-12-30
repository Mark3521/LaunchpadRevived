/*
 * Based on static decompilation of macOS Tahoe 26.0 beta 3 Dock.app
 * Launchpad, adapted and fixed up by a frontier coding agent.
 * See Bringup/REPRODUCTION.md and Bringup/SUBAGENT_BATCHES.md
 * to reproduce this pipeline with your favorite agent.
 */

#import "LPSystemTriggers.h"
#import <dlfcn.h>
#import <signal.h>
#import <Carbon/Carbon.h>
#import <ApplicationServices/ApplicationServices.h>

@implementation DOCKGestureEvent

- (float)intendedProgress {
    return self.reversed ? -self.progress : self.progress;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<DOCKGestureEvent gesture=%lld progress=%.3f velocity=%.3f canceled=%d reversed=%d movedEnough=%d>",
            self.gesture, self.progress, self.velocity, self.canceled, self.reversed, self.movedEnough];
}

@end

// Private CoreDock notification helper (used only in custom gesture fallback mode when system 4/5-finger pinch is disabled)
typedef void (*LPCoreDockSendNotificationFn)(CFStringRef notification, int flags);
static void LPTriggerSystemShowDesktop(void) {
    static LPCoreDockSendNotificationFn sSend = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sSend = (LPCoreDockSendNotificationFn)dlsym(RTLD_DEFAULT, "CoreDockSendNotification");
    });
    if (!sSend) return;
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    CFStringRef notif = (v.majorVersion >= 27) ? CFSTR("com.apple.showdesktop.set") : CFSTR("com.apple.showdesktop.awake");
    sSend(notif, 0);
}

// Private CoreGraphics Symbolic HotKey helpers: temporarily suppress WindowServer's
// in-memory F4 Search / Launchpad symbolic hotkeys while our F4 key tap is active
// (without touching ~/Library/Preferences/com.apple.symbolichotkeys.plist on disk)
// so F4 reaches kCGSessionEventTap instead of being consumed by Spotlight / Apps.
typedef bool (*LPCGSIsSymbolicHotKeyEnabledFn)(int hotKey);
typedef CGError (*LPCGSSetSymbolicHotKeyEnabledFn)(int hotKey, bool enabled);

static const int kLPSuppressedF4HotKeys[] = {
    187, // Apple Silicon F4 Search (Spotlight) key: vk=177 (0xB1), mods=Fn
    173, // Apple Keyboard F4 Launchpad key: vk=131 (0x83), mods=Fn
    174, // Apple Keyboard Shift+F4 Launchpad key: vk=131 (0x83), mods=Fn+Shift
};
static const size_t kLPSuppressedF4HotKeyCount = sizeof(kLPSuppressedF4HotKeys) / sizeof(kLPSuppressedF4HotKeys[0]);

static bool gLPSuppressedHotKeysActive = false;
static bool gLPSuppressedHotKeyOrigEnabled[3] = { false, false, false };
static NSString * const kLPPrefSuppressedF4HotKeys = @"LPRevivedSuppressedF4HotKeys";

static LPCGSIsSymbolicHotKeyEnabledFn LPGetCGSIsSymbolicHotKeyEnabled(void) {
    static LPCGSIsSymbolicHotKeyEnabledFn fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (LPCGSIsSymbolicHotKeyEnabledFn)dlsym(RTLD_DEFAULT, "CGSIsSymbolicHotKeyEnabled");
    });
    return fn;
}

static LPCGSSetSymbolicHotKeyEnabledFn LPGetCGSSetSymbolicHotKeyEnabled(void) {
    static LPCGSSetSymbolicHotKeyEnabledFn fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fn = (LPCGSSetSymbolicHotKeyEnabledFn)dlsym(RTLD_DEFAULT, "CGSSetSymbolicHotKeyEnabled");
    });
    return fn;
}

// Reads the unmodified on-disk user preference for a macOS Symbolic HotKey.
// Since we only ever modify WindowServer's in-memory state via CGSSetSymbolicHotKeyEnabled
// (never writing com.apple.symbolichotkeys.plist), this remains the source of truth even
// if a previous Launchpad process crashed or was killed with SIGKILL while suppressing F4.
static bool LPSystemSymbolicHotKeyUserEnabled(int hotKey) {
    CFPropertyListRef val = CFPreferencesCopyAppValue(CFSTR("AppleSymbolicHotKeys"),
                                                      CFSTR("com.apple.symbolichotkeys"));
    bool enabled = true; // macOS defaults F4 Search (187) & Launchpad (173/174) to enabled
    if (val) {
        if (CFGetTypeID(val) == CFDictionaryGetTypeID()) {
            NSDictionary *dict = (__bridge NSDictionary *)val;
            NSDictionary *entry = dict[[NSString stringWithFormat:@"%d", hotKey]];
            if ([entry isKindOfClass:[NSDictionary class]] && entry[@"enabled"] != nil) {
                enabled = [entry[@"enabled"] boolValue];
            }
        }
        CFRelease(val);
    }
    return enabled;
}

static void LPRestoreSystemF4SymbolicHotKeysOnExit(void) {
    if (!gLPSuppressedHotKeysActive) return;
    gLPSuppressedHotKeysActive = false;
    LPCGSSetSymbolicHotKeyEnabledFn setFn = LPGetCGSSetSymbolicHotKeyEnabled();
    if (!setFn) return;
    for (size_t i = 0; i < kLPSuppressedF4HotKeyCount; i++) {
        if (gLPSuppressedHotKeyOrigEnabled[i]) {
            setFn(kLPSuppressedF4HotKeys[i], true);
        }
    }
}

static void LPRestoreSystemF4SymbolicHotKeys(BOOL force) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    BOOL wasSaved = [ud boolForKey:kLPPrefSuppressedF4HotKeys];
    if (!gLPSuppressedHotKeysActive && !force && !wasSaved) return;
    gLPSuppressedHotKeysActive = false;
    [ud setBool:NO forKey:kLPPrefSuppressedF4HotKeys];
    LPCGSSetSymbolicHotKeyEnabledFn setFn = LPGetCGSSetSymbolicHotKeyEnabled();
    if (!setFn) return;
    for (size_t i = 0; i < kLPSuppressedF4HotKeyCount; i++) {
        int hk = kLPSuppressedF4HotKeys[i];
        if (gLPSuppressedHotKeyOrigEnabled[i] || LPSystemSymbolicHotKeyUserEnabled(hk)) {
            setFn(hk, true);
        }
        gLPSuppressedHotKeyOrigEnabled[i] = false;
    }
}

static void LPSuppressSystemF4SymbolicHotKeys(void) {
    if (gLPSuppressedHotKeysActive) return;
    LPCGSIsSymbolicHotKeyEnabledFn isFn = LPGetCGSIsSymbolicHotKeyEnabled();
    LPCGSSetSymbolicHotKeyEnabledFn setFn = LPGetCGSSetSymbolicHotKeyEnabled();
    if (!isFn || !setFn) return;

    static dispatch_source_t sTermSrc = nil;
    static dispatch_source_t sIntSrc = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        atexit(LPRestoreSystemF4SymbolicHotKeysOnExit);
        signal(SIGTERM, SIG_IGN);
        signal(SIGINT, SIG_IGN);
        sTermSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(sTermSrc, ^{
            LPRestoreSystemF4SymbolicHotKeysOnExit();
            _exit(0);
        });
        dispatch_resume(sTermSrc);
        sIntSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGINT, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(sIntSrc, ^{
            LPRestoreSystemF4SymbolicHotKeysOnExit();
            _exit(0);
        });
        dispatch_resume(sIntSrc);
    });

    for (size_t i = 0; i < kLPSuppressedF4HotKeyCount; i++) {
        int hk = kLPSuppressedF4HotKeys[i];
        bool curEnabled = isFn(hk);
        gLPSuppressedHotKeyOrigEnabled[i] = curEnabled || LPSystemSymbolicHotKeyUserEnabled(hk);
        if (curEnabled) {
            setFn(hk, false);
        }
    }
    gLPSuppressedHotKeysActive = true;
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kLPPrefSuppressedF4HotKeys];
}

// ---- System Dock / Mission Control / App Expose / Show Desktop State Detection ----

typedef NS_ENUM(NSInteger, LPSystemDockState) {
    LPSystemDockStateNormal = 0,
    LPSystemDockStateShowDesktop = 1,
    LPSystemDockStateMissionControl = 2,
    LPSystemDockStateAppExpose = 3,
};

static NSString *LPCopyAXStringAttr(AXUIElementRef el, CFStringRef attr) {
    CFTypeRef val = NULL;
    if (AXUIElementCopyAttributeValue(el, attr, &val) == kAXErrorSuccess && val) {
        if (CFGetTypeID(val) == CFStringGetTypeID()) {
            return CFBridgingRelease(val);
        }
        CFRelease(val);
    }
    return nil;
}

static LPSystemDockState LPInspectDockAXElement(AXUIElementRef el, int depth) {
    if (!el || depth > 1) return LPSystemDockStateNormal;

    NSString *role = LPCopyAXStringAttr(el, kAXRoleAttribute);
    NSString *subrole = LPCopyAXStringAttr(el, kAXSubroleAttribute);
    NSString *ident = LPCopyAXStringAttr(el, kAXIdentifierAttribute);

    for (NSString *s in @[role ?: @"", subrole ?: @"", ident ?: @""]) {
        if ([s isEqualToString:@"mc"] ||
            [s isEqualToString:@"AXMissionControlGroup"] ||
            [s isEqualToString:@"AXMissionControlSpacesBarGroup"]) {
            return LPSystemDockStateMissionControl;
        }
        if ([s isEqualToString:@"appexpose"] ||
            [s isEqualToString:@"AXExposeWindowGroup"]) {
            return LPSystemDockStateAppExpose;
        }
    }

    if (depth < 1) {
        CFTypeRef childrenRef = NULL;
        if (AXUIElementCopyAttributeValue(el, kAXChildrenAttribute, &childrenRef) == kAXErrorSuccess && childrenRef) {
            if (CFGetTypeID(childrenRef) == CFArrayGetTypeID()) {
                NSArray *children = (__bridge NSArray *)childrenRef;
                for (id childObj in children) {
                    LPSystemDockState st = LPInspectDockAXElement((__bridge AXUIElementRef)childObj, depth + 1);
                    if (st != LPSystemDockStateNormal) {
                        CFRelease(childrenRef);
                        return st;
                    }
                }
            }
            CFRelease(childrenRef);
        }
    }
    return LPSystemDockStateNormal;
}

static BOOL LPIsShowDesktopActiveForDockPID(pid_t dockPID) {
    NSScreen *mainScreen = [NSScreen mainScreen];
    if (!mainScreen) return NO;
    CGRect screenRect = CGRectStandardize(mainScreen.frame);

    CFArrayRef winList = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
    if (!winList) return NO;

    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    BOOL found = NO;

    if (v.majorVersion >= 27) {
        NSArray<NSRunningApplication *> *wmApps = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.WindowManager"];
        pid_t wmPID = wmApps.firstObject ? wmApps.firstObject.processIdentifier : -1;
        if (wmPID > 0) {
            CFIndex count = CFArrayGetCount(winList);
            for (CFIndex i = 0; i < count; i++) {
                NSDictionary *info = (__bridge NSDictionary *)CFArrayGetValueAtIndex(winList, i);
                pid_t ownerPID = [info[(__bridge NSString *)kCGWindowOwnerPID] intValue];
                if (ownerPID != wmPID) continue;
                NSInteger layer = [info[(__bridge NSString *)kCGWindowLayer] integerValue];
                if (layer != 18 && layer != 19) continue;
                CGRect wb = CGRectZero;
                if (CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)info[(__bridge NSString *)kCGWindowBounds], &wb)) {
                    wb = CGRectStandardize(wb);
                    if (fabs(wb.size.width - screenRect.size.width) < 1.0 &&
                        fabs(wb.size.height - screenRect.size.height) < 1.0) {
                        found = YES;
                        break;
                    }
                }
            }
        }
    } else {
        CFIndex count = CFArrayGetCount(winList);
        for (CFIndex i = 0; i < count; i++) {
            NSDictionary *info = (__bridge NSDictionary *)CFArrayGetValueAtIndex(winList, i);
            pid_t ownerPID = [info[(__bridge NSString *)kCGWindowOwnerPID] intValue];
            if (ownerPID != dockPID) continue;
            NSInteger layer = [info[(__bridge NSString *)kCGWindowLayer] integerValue];
            if (layer == 18) {
                found = YES;
                break;
            }
        }
    }

    CFRelease(winList);
    return found;
}

static LPSystemDockState LPCurrentSystemDockState(void) {
    NSArray<NSRunningApplication *> *dockApps = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.dock"];
    NSRunningApplication *dock = dockApps.firstObject;
    if (!dock) return LPSystemDockStateNormal;

    pid_t dockPID = dock.processIdentifier;
    AXUIElementRef dockEl = AXUIElementCreateApplication(dockPID);
    if (!dockEl) return LPSystemDockStateNormal;

    LPSystemDockState state = LPInspectDockAXElement(dockEl, 0);
    CFRelease(dockEl);

    if (state == LPSystemDockStateNormal && LPIsShowDesktopActiveForDockPID(dockPID)) {
        return LPSystemDockStateShowDesktop;
    }
    return state;
}

static BOOL LPSystemFourFingerPinchGestureEnabled(void) {
    CFPropertyListRef val = CFPreferencesCopyAppValue(CFSTR("TrackpadFourFingerPinchGesture"),
                                                      CFSTR("com.apple.AppleMultitouchTrackpad"));
    if (!val) {
        // Default on macOS when key is unset is enabled (2)
        return YES;
    }
    BOOL enabled = NO;
    if (CFGetTypeID(val) == CFNumberGetTypeID()) {
        enabled = ([(__bridge NSNumber *)val integerValue] == 2);
    }
    CFRelease(val);
    return enabled;
}

// Corner indices matching Dock's HotCorners.c
enum {
    LPCornerTL = 0,
    LPCornerTR = 1,
    LPCornerBL = 2,
    LPCornerBR = 3,
};

typedef NS_ENUM(NSInteger, LPSysGestureMode) {
    LPSysGestureIdle = 0,
    LPSysGestureHandling = 1,      // Intercepted and driving Launchpad fluid visibility
    LPSysGesturePassThrough = 2,   // Let macOS handle natively (e.g. Show Desktop)
    LPSysGestureSwallowOnly = 3,   // Swallow silently (e.g. Mission Control / already open)
};

typedef NS_ENUM(NSInteger, LPCustomGestureState) {
    LPCustomGestureIdle = 0,
    LPCustomGestureArmed = 1,      // >= 4 touches down, measuring initial spread
    LPCustomGestureActive = 2,     // Actively driving Launchpad fluid visibility
    LPCustomGestureIgnored = 3,    // Handled by system or ignored for remainder of touch
};

// UserDefaults keys
static NSString * const kLPPrefPinchEnabled = @"LPRevivedFiveFingerPinchEnabled";
static NSString * const kLPPrefFourFingerSwipeBlocking = @"LPRevivedFourFingerSwipeBlockingEnabled";
static NSString * const kLPPrefF4Enabled = @"LPRevivedF4KeyEnabled";
static NSString * const kLPPrefHotkeyKeyCode = @"LPRevivedHotkeyKeyCode";
static NSString * const kLPPrefHotkeyModifiers = @"LPRevivedHotkeyModifiers";
static NSString * const kLPPrefHotCornersMask = @"LPRevivedCustomHotCornersMask";

@interface LPSystemTriggers () {
@public
    // Active tap at kCGSessionEventTap (CGEventType 30 for 4/5-finger pinch + kCGEventKeyDown/Up & NSSystemDefined for F4)
    CFMachPortRef _activeEventTap;
    CFRunLoopSourceRef _activeEventTapSource;

    // Listen-only gesture tap (CGEventType 29 = NSEventTypeGesture, custom fallback when system pinch is disabled)
    CFMachPortRef _gestureListenTap;
    CFRunLoopSourceRef _gestureListenTapSource;

    BOOL _swallowedF4Down;
    uint16_t _swallowedF4KeyCode;
    BOOL _lastKnownAXTrusted;
    BOOL _swallowFourFingerSwipe;
}
- (BOOL)_handleSystemMagnifyCGEvent:(CGEventRef)cgEvent nsEvent:(NSEvent *)nsEvent;
- (void)_handleCustomGestureNSEvent:(NSEvent *)nsEvent;
- (void)_hotCornerEntered:(int)corner event:(NSEvent *)event windowFrame:(NSRect)windowFrame;
- (void)_hotCornerExited:(int)corner;
@end

@interface LPHotCornerWindow : NSWindow
@end

@implementation LPHotCornerWindow
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@interface LPHotCornerView : NSView
@property (nonatomic, assign) int corner;
@property (nonatomic, weak) LPSystemTriggers *triggers;
@end

@implementation LPHotCornerView

- (instancetype)initWithFrame:(NSRect)frameRect corner:(int)corner triggers:(LPSystemTriggers *)triggers {
    if ((self = [super initWithFrame:frameRect])) {
        _corner = corner;
        _triggers = triggers;
        self.wantsLayer = YES;
        CGColorRef hitColor = CGColorCreateGenericGray(0.0, 0.01);
        self.layer.backgroundColor = hitColor;
        CGColorRelease(hitColor);
        NSTrackingArea *area = [[NSTrackingArea alloc] initWithRect:self.bounds
                                                            options:(NSTrackingMouseEnteredAndExited |
                                                                     NSTrackingActiveAlways |
                                                                     NSTrackingInVisibleRect)
                                                              owner:self
                                                           userInfo:nil];
        [self addTrackingArea:area];
    }
    return self;
}

- (void)mouseEntered:(NSEvent *)event {
    [self.triggers _hotCornerEntered:_corner event:event windowFrame:self.window.frame];
}

- (void)mouseExited:(NSEvent *)event {
    (void)event;
    [self.triggers _hotCornerExited:_corner];
}

@end

static CGEventRef LPGestureListenTapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    (void)proxy;
    LPSystemTriggers *triggers = (__bridge LPSystemTriggers *)refcon;
    if (!triggers) return event;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (triggers->_gestureListenTap) CGEventTapEnable(triggers->_gestureListenTap, true);
        return event;
    }
    if ((uint32_t)type == 29 /* NSEventTypeGesture */ && triggers.fiveFingerPinchEnabled) {
        NSEvent *nsEv = [NSEvent eventWithCGEvent:event];
        if (nsEv) {
            [triggers _handleCustomGestureNSEvent:nsEv];
        }
    }
    return event;
}

static CGEventRef LPActiveEventTapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    (void)proxy;
    LPSystemTriggers *triggers = (__bridge LPSystemTriggers *)refcon;
    if (!triggers) return event;

    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (triggers->_activeEventTap) CGEventTapEnable(triggers->_activeEventTap, true);
        return event;
    }

    // 1. NSSystemDefined (CGEventType 14, subtype 8) special media/function key fallback (e.g. NX_KEYTYPE_LAUNCH_PANEL = 13).
    //    (Hardware F4 / Search / Launchpad virtual keycodes 177, 131, 130, 129 are handled via Carbon
    //    RegisterEventHotKey so macOS 27 never strips kCGEventKeyDown without Input Monitoring, and
    //    standard F4 / Fn+F4 [keyCode 118] is left untouched for apps and macOS.)
    if ((uint32_t)type == 14 /* NSEventTypeSystemDefined */ && triggers.launchpadKeyEnabled) {
        NSEvent *nsEv = [NSEvent eventWithCGEvent:event];
        if (nsEv && nsEv.subtype == 8) {
            NSInteger data1 = nsEv.data1;
            int keyCode = (int)((data1 & 0xFFFF0000) >> 16);
            int keyFlags = (int)(data1 & 0x0000FFFF);
            int keyState = (keyFlags & 0xFF00) >> 8; // 0x0A = down, 0x0B = up
            BOOL isRepeat = ((keyFlags & 0x1) != 0);
            if (keyState == 0x0A) {
                os_log_info(LPLogSpringboard(), "Session SystemDefined keyDown: nxKey=%d data1=0x%lx", keyCode, (long)data1);
            }
            if (keyCode == 13 /* NX_KEYTYPE_LAUNCH_PANEL */) {
                if (keyState == 0x0A && !isRepeat) {
                    BOOL slow = ((nsEv.modifierFlags & NSEventModifierFlagShift) != 0);
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [triggers.springboard toggleForReason:3 slow:slow];
                    });
                }
                return NULL;
            }
        }
    }

    // 2. System 4/5-finger trackpad pinch/spread event (CGEventType 30 = NSEventTypeMagnify)
    //    WindowServer delivers system 4/5-finger Launchpad/Show-Desktop pinch events with momentumPhase == 8
    //    (leaving 2-finger zoom [momentumPhase == 0] and 4-finger Mission Control / App Expose / Space swipes [momentumPhase == 4] untouched).
    if ((uint32_t)type == 30 /* NSEventTypeMagnify */ &&
        (triggers.fiveFingerPinchEnabled ||
         (triggers.fourFingerSwipeBlockingEnabled && [triggers.springboard visible]))) {
        NSEvent *nsEv = [NSEvent eventWithCGEvent:event];
        if (nsEv && [triggers _handleSystemMagnifyCGEvent:event nsEvent:nsEv]) {
            return NULL; // Intercepted & owned by Launchpad
        }
    }

    return event;
}

static OSStatus LPHotKeyHandler(EventHandlerCallRef nextHandler, EventRef theEvent, void *userData) {
    (void)nextHandler;
    LPSystemTriggers *triggers = (__bridge LPSystemTriggers *)userData;
    if (triggers && triggers.springboard) {
        EventHotKeyID hkID = {0, 0};
        GetEventParameter(theEvent, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof(hkID), NULL, &hkID);
        BOOL slow = (hkID.id >= 200 && hkID.id < 300);
        dispatch_async(dispatch_get_main_queue(), ^{
            [triggers.springboard toggleForReason:3 slow:slow];
        });
    }
    return noErr;
}

static UInt32 LPCarbonModifiersFromCocoa(NSEventModifierFlags flags) {
    UInt32 carbon = 0;
    if (flags & NSEventModifierFlagCommand) carbon |= cmdKey;
    if (flags & NSEventModifierFlagOption)  carbon |= optionKey;
    if (flags & NSEventModifierFlagControl) carbon |= controlKey;
    if (flags & NSEventModifierFlagShift)   carbon |= shiftKey;
    return carbon;
}

@implementation LPSystemTriggers {
    // System gesture state machine (driven directly by CGEventType 30, subtype 8)
    LPSysGestureMode _sysMode;
    int _sysDirection; // 0 = pinch IN (Show), 1 = spread OUT (Hide)
    double _sysBaseProgress;
    double _sysLastProgress;
    double _sysLastTimestamp;
    double _sysSmoothedVelocity;

    // Custom gesture fallback state machine (driven by CGEventType 29 when system 4/5-finger pinch is disabled)
    LPCustomGestureState _customState;
    int _customDirection; // 0 = pinch IN (Show), 1 = spread OUT (Hide)
    double _customInitialSpread;
    double _customInitialCentroidX;
    double _customInitialCentroidY;
    double _customLastProgress;
    double _customLastTimestamp;
    double _customSmoothedVelocity;
    BOOL _customShowDesktopFired;

    // Hot corners state (zero-CPU WindowServer tracking regions via tiny 6x6 click-through corner windows)
    uint32_t _cornerActions[4];
    uint32_t _cornerModifiers[4];
    NSMutableArray<NSWindow *> *_hotCornerWindows;
    NSArray<NSValue *> *_cachedScreenFrames;
    NSUInteger _builtCornersMask;
    BOOL _mouseInCorner;
    int _activeCorner;
    dispatch_source_t _cornerDwellTimer;
    float _cornerDelay;

    // Carbon custom HotKey + hardware F4/Search/Launchpad HotKeys state
    EventHotKeyRef _hotKeyRef;
    EventHotKeyRef _f4HotKeyRefs[8];
    EventHandlerRef _hotKeyHandlerRef;
}

- (instancetype)initWithSpringboard:(LPSpringboard *)springboard {
    if ((self = [super init])) {
        _springboard = springboard;
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

        if ([ud objectForKey:kLPPrefPinchEnabled] != nil) {
            _fiveFingerPinchEnabled = [ud boolForKey:kLPPrefPinchEnabled];
        } else {
            _fiveFingerPinchEnabled = NO;
        }

        if ([ud objectForKey:kLPPrefF4Enabled] != nil) {
            _launchpadKeyEnabled = [ud boolForKey:kLPPrefF4Enabled];
        } else {
            _launchpadKeyEnabled = NO;
        }

        // Block four-finger system swipes while Launchpad is visible by default.
        _fourFingerSwipeBlockingEnabled = ([ud objectForKey:kLPPrefFourFingerSwipeBlocking] != nil)
            ? [ud boolForKey:kLPPrefFourFingerSwipeBlocking]
            : YES;

        if ([ud objectForKey:kLPPrefHotkeyKeyCode] != nil) {
            _hotkeyKeyCode = [ud integerForKey:kLPPrefHotkeyKeyCode];
            _hotkeyModifiers = (NSEventModifierFlags)[ud integerForKey:kLPPrefHotkeyModifiers];
        } else {
            // Default Option+Space (works without Accessibility permission!)
            _hotkeyKeyCode = 49; // kVK_Space
            _hotkeyModifiers = NSEventModifierFlagOption;
        }

        _hotCornersEnabled = YES;
        _customHotCornersMask = (NSUInteger)[ud integerForKey:kLPPrefHotCornersMask];
        _cornerDelay = LPDockPrefFloat(@"wvous-corner-action-delay", 0.05f);
        if (_cornerDelay < 0.0f) _cornerDelay = 0.05f;
        _activeCorner = -1;
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

- (void)setFiveFingerPinchEnabled:(BOOL)enabled {
    _fiveFingerPinchEnabled = enabled;
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kLPPrefPinchEnabled];
    [self refreshEventTaps];
}

- (void)setFourFingerSwipeBlockingEnabled:(BOOL)enabled {
    _fourFingerSwipeBlockingEnabled = enabled;
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kLPPrefFourFingerSwipeBlocking];
    [self refreshEventTaps];
}

- (void)setLaunchpadKeyEnabled:(BOOL)enabled {
    _launchpadKeyEnabled = enabled;
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kLPPrefF4Enabled];
    [self refreshEventTaps];
}

- (void)setCustomHotCornersMask:(NSUInteger)mask {
    _customHotCornersMask = mask;
    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)mask forKey:kLPPrefHotCornersMask];
    [self _syncHotCornerMonitors];
}

- (void)setHotkeyKeyCode:(NSInteger)keyCode modifiers:(NSEventModifierFlags)modifiers {
    _hotkeyKeyCode = keyCode;
    _hotkeyModifiers = (modifiers & (NSEventModifierFlagCommand | NSEventModifierFlagOption |
                                     NSEventModifierFlagControl | NSEventModifierFlagShift));
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setInteger:_hotkeyKeyCode forKey:kLPPrefHotkeyKeyCode];
    [ud setInteger:(NSInteger)_hotkeyModifiers forKey:kLPPrefHotkeyModifiers];
    [self _registerCarbonHotKey];
}

- (void)start {
    [self _refreshCachedScreenFrames];
    [self reloadHotCornerPreferences];
    [self _registerCarbonHotKey];
    [self refreshEventTaps];
    [[NSDistributedNotificationCenter defaultCenter] addObserver:self
                                                        selector:@selector(_axPermissionChanged:)
                                                            name:@"com.apple.accessibility.api"
                                                          object:nil
                                              suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(_axPermissionChanged:)
                                                 name:NSApplicationDidBecomeActiveNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(_screenParamsChanged:)
                                                 name:NSApplicationDidChangeScreenParametersNotification
                                               object:nil];
}

- (void)stop {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [[NSDistributedNotificationCenter defaultCenter] removeObserver:self];
    [self _stopEventTaps];
    [self _unregisterCarbonHotKey];
    [self _stopHotCorners];
}

- (void)_axPermissionChanged:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        BOOL trusted = AXIsProcessTrusted();
        BOOL wantsActiveTap = (self->_launchpadKeyEnabled || self->_fiveFingerPinchEnabled || self->_fourFingerSwipeBlockingEnabled);
        BOOL tapMissing = (trusted && wantsActiveTap && self->_activeEventTap == NULL);
        if (trusted != self->_lastKnownAXTrusted || tapMissing) {
            [self refreshEventTaps];
        }
    });
}

#pragma mark - Active & Listen CGEventTaps

- (void)refreshEventTaps {
    [self _stopEventTaps];
    [self _resetSystemGestureState];
    [self _resetCustomGestureState];
    _swallowFourFingerSwipe = NO;

    // 1. Hardware F4 / Search / Launchpad keycodes (177, 131, 130, 129 + Shift slow-motion)
    //    via Carbon RegisterEventHotKey + in-memory symbolic hotkey suppression (187, 173, 174).
    //    Works cleanly without Accessibility or Input Monitoring; standard Fn+F4 (118) stays untouched.
    if (_launchpadKeyEnabled) {
        LPSuppressSystemF4SymbolicHotKeys();
        [self _registerF4CarbonHotKeys];
    } else {
        LPRestoreSystemF4SymbolicHotKeys(YES);
    }

    BOOL trusted = AXIsProcessTrusted();
    _lastKnownAXTrusted = trusted;

    // Strict AX gate for CGEventTap: without Accessibility permission, do NOT install taps or
    // handle 5-finger trackpad pinch so we never conflict with macOS system gestures.
    if (!trusted) {
        return;
    }

    // 2. Unified active event tap at kCGSessionEventTap (requires only Accessibility, NOT Input Monitoring):
    //    Handles NSSystemDefined (CGEventType 14, NX_KEYTYPE_LAUNCH_PANEL = 13) AND
    //    CGEventType 30 (NSEventTypeMagnify) system 4/5-finger pinch/spread.
    CGEventMask activeMask = 0;
    if (_launchpadKeyEnabled) activeMask |= (1ULL << 14);
    if (_fiveFingerPinchEnabled || _fourFingerSwipeBlockingEnabled) activeMask |= (1ULL << 30);

    if (activeMask != 0) {
        _activeEventTap = CGEventTapCreate(kCGSessionEventTap,
                                           kCGHeadInsertEventTap,
                                           kCGEventTapOptionDefault,
                                           activeMask,
                                           LPActiveEventTapCallback,
                                           (__bridge void *)self);
        if (_activeEventTap) {
            _activeEventTapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, _activeEventTap, 0);
            CFRunLoopAddSource(CFRunLoopGetMain(), _activeEventTapSource, kCFRunLoopCommonModes);
            CGEventTapEnable(_activeEventTap, true);
            os_log_info(LPLogSpringboard(), "Active CGEventTap installed at session (mask=0x%llx, pinch=%d, fourFingerSwipeBlock=%d, f4=%d)",
                        (unsigned long long)activeMask, _fiveFingerPinchEnabled, _fourFingerSwipeBlockingEnabled, _launchpadKeyEnabled);
        } else {
            os_log_error(LPLogSpringboard(), "Failed to create active CGEventTap (AXTrusted=%d)", trusted);
        }
    }

    // 2. Listen-only gesture tap on CGEventType 29 (NSEventTypeGesture):
    //    ONLY install when the user disabled macOS's built-in 4/5-finger pinch, because
    //    CGEventType 29 fires at 120Hz on every trackpad touch/scroll and wastes idle CPU!
    if (_fiveFingerPinchEnabled && _activeEventTap != NULL && !LPSystemFourFingerPinchGestureEnabled()) {
        _gestureListenTap = CGEventTapCreate(kCGSessionEventTap,
                                             kCGHeadInsertEventTap,
                                             kCGEventTapOptionListenOnly,
                                             (1ULL << 29),
                                             LPGestureListenTapCallback,
                                             (__bridge void *)self);
        if (_gestureListenTap) {
            _gestureListenTapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, _gestureListenTap, 0);
            CFRunLoopAddSource(CFRunLoopGetMain(), _gestureListenTapSource, kCFRunLoopCommonModes);
            CGEventTapEnable(_gestureListenTap, true);
        }
    }
}

- (void)_stopEventTaps {
    [self _unregisterF4CarbonHotKeys];
    LPRestoreSystemF4SymbolicHotKeys(NO);
    if (_activeEventTapSource) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), _activeEventTapSource, kCFRunLoopCommonModes);
        CFRelease(_activeEventTapSource);
        _activeEventTapSource = NULL;
    }
    if (_activeEventTap) {
        CGEventTapEnable(_activeEventTap, false);
        CFMachPortInvalidate(_activeEventTap);
        CFRelease(_activeEventTap);
        _activeEventTap = NULL;
    }
    if (_gestureListenTapSource) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), _gestureListenTapSource, kCFRunLoopCommonModes);
        CFRelease(_gestureListenTapSource);
        _gestureListenTapSource = NULL;
    }
    if (_gestureListenTap) {
        CGEventTapEnable(_gestureListenTap, false);
        CFMachPortInvalidate(_gestureListenTap);
        CFRelease(_gestureListenTap);
        _gestureListenTap = NULL;
    }
}

#pragma mark - System 4/5-Finger Pinch Interception (CGEventType 30, Subtype 8)

- (void)_resetSystemGestureState {
    _sysMode = LPSysGestureIdle;
    _sysDirection = 0;
    _sysBaseProgress = 0.0;
    _sysLastProgress = 0.0;
    _sysLastTimestamp = 0.0;
    _sysSmoothedVelocity = 0.0;
}

- (void)_finishSystemGestureCanceled:(BOOL)canceled {
    if (_sysMode != LPSysGestureHandling) {
        [self _resetSystemGestureState];
        return;
    }
    long long gType = (_sysDirection == 0) ? 6 : 5;
    double prog = _sysLastProgress;
    double vel = _sysSmoothedVelocity;
    [self _resetSystemGestureState];

    DOCKGestureEvent *ev = [[DOCKGestureEvent alloc] init];
    ev.gesture = gType;
    ev.progress = (float)prog;
    ev.velocity = (float)((gType == 5) ? -vel : vel);
    ev.reversed = (gType == 5);
    ev.canceled = canceled;
    ev.movedEnough = !canceled && (prog >= 0.25 || vel > 0.45);
    [self.springboard fluidGestureEnd:ev];
}

- (BOOL)_handleSystemMagnifyCGEvent:(CGEventRef)cgEvent nsEvent:(NSEvent *)nsEvent {
    NSEventPhase mp = nsEvent.momentumPhase;

    // WindowServer carries macOS's 4/5-finger Launchpad / Show Desktop pinch/spread in momentumPhase == 8.
    // momentumPhase == 4 is 4-finger Mission Control / App Expose / Space swipes, and 0 is normal 2-finger zoom.
    // Four-finger Mission Control, App Exposé, and Space swipes use momentumPhase == 4.
    // Capture the decision at gesture start and keep swallowing through Ended/Cancelled,
    // even if Launchpad's visibility changes before the gesture finishes.
    if (mp == 4) {
        BOOL isBegan = ((nsEvent.phase & NSEventPhaseBegan) != 0);
        BOOL isEnded = ((nsEvent.phase & NSEventPhaseEnded) != 0);
        BOOL isCancelled = ((nsEvent.phase & NSEventPhaseCancelled) != 0);
        if (isBegan) {
            _swallowFourFingerSwipe = self.fourFingerSwipeBlockingEnabled && [self.springboard visible];
        } else if (!_swallowFourFingerSwipe && self.fourFingerSwipeBlockingEnabled && [self.springboard visible]) {
            // Some macOS builds omit a separate Began event for this event family.
            _swallowFourFingerSwipe = YES;
        }
        BOOL swallow = _swallowFourFingerSwipe || (_customState == LPCustomGestureActive);
        if (isEnded || isCancelled) {
            _swallowFourFingerSwipe = NO;
        }
        return swallow;
    }

    // Only handle the 4/5-finger pinch/spread stream when that feature is enabled.
    // The event tap also receives type 30 for four-finger swipe suppression.
    if (mp != 8 || !self.fiveFingerPinchEnabled) {
        return NO;
    }

    // If custom gesture fallback is active, cancel it so system gesture takes over cleanly
    if (_customState != LPCustomGestureIdle && _customState != LPCustomGestureIgnored) {
        if (_customState == LPCustomGestureActive) {
            [self _finishCustomGestureCanceled:YES];
        } else {
            _customState = LPCustomGestureIgnored;
        }
    }

    // WindowServer encodes normalized progress in field 124 (0x7c) and direction sign in field 136 (0x88) bit 0:
    //   (flags136 & 1) != 0 -> +rawMag (Pinch IN / Show Launchpad)
    //   (flags136 & 1) == 0 -> -rawMag (Spread OUT / Hide Launchpad or Show Desktop)
    double rawMag = CGEventGetDoubleValueField(cgEvent, (CGEventField)124);
    int64_t flags136 = CGEventGetIntegerValueField(cgEvent, (CGEventField)136);
    if (!isfinite(rawMag)) {
        return NO;
    }
    double signedProgress = ((flags136 & 1) == 0) ? -rawMag : rawMag;

    NSEventPhase phase = nsEvent.phase;
    BOOL isBegan = ((phase & NSEventPhaseBegan) != 0);
    BOOL isEnded = ((phase & NSEventPhaseEnded) != 0);
    BOOL isCancelled = ((phase & NSEventPhaseCancelled) != 0);

    LPSpringboard *sb = self.springboard;
    if (!sb) return NO;

    if (isBegan) {
        // If a previous gesture never received Ended, finalize it before starting fresh
        if (_sysMode == LPSysGestureHandling) {
            [self _finishSystemGestureCanceled:YES];
        } else {
            [self _resetSystemGestureState];
        }

        // Direction: signedProgress >= 0.0 -> Pinch IN (0), signedProgress < 0.0 -> Spread OUT (1)
        int dir = (signedProgress < 0.0) ? 1 : 0;
        LPSystemDockState dockState = LPCurrentSystemDockState();
        double curVis = [sb visible] ? (double)[sb visibility] : 0.0;

        if (dockState == LPSystemDockStateShowDesktop) {
            // In Show Desktop: pass through both pinch-in and spread-out so user can exit Show Desktop natively
            _sysMode = LPSysGesturePassThrough;
            return NO;
        }

        if (dockState == LPSystemDockStateMissionControl || dockState == LPSystemDockStateAppExpose) {
            // In Mission Control or App Expose: swallow silently and do not open Launchpad
            _sysMode = LPSysGestureSwallowOnly;
            return YES;
        }

        // Normal desktop state:
        if (dir == 0 && curVis >= 0.99) {
            // Launchpad is already fully visible -> ignore pinch-in and swallow so macOS Apps doesn't pop up
            _sysMode = LPSysGestureSwallowOnly;
            return YES;
        }

        if (dir == 1 && curVis <= 0.01) {
            // Launchpad is hidden -> pass spread-out straight through so macOS Show Desktop works natively!
            _sysMode = LPSysGesturePassThrough;
            return NO;
        }

        // Launchpad owns this fluid gesture!
        _sysMode = LPSysGestureHandling;
        _sysDirection = dir;
        _sysBaseProgress = (dir == 0) ? curVis : (1.0 - curVis);
        _sysLastProgress = _sysBaseProgress;
        _sysLastTimestamp = CACurrentMediaTime();
        _sysSmoothedVelocity = 0.0;

        DOCKGestureEvent *startEv = [[DOCKGestureEvent alloc] init];
        startEv.gesture = (dir == 0) ? 6 : 5;
        startEv.progress = (float)_sysBaseProgress;
        startEv.velocity = 0.0f;
        startEv.reversed = (dir == 1);
        startEv.movedEnough = YES;
        if (![sb fluidGestureStart:startEv]) {
            _sysMode = LPSysGestureSwallowOnly;
            return YES;
        }
    }

    // Handle active / pass-through / swallow-only state for Began, Changed, Ended, Cancelled
    if (_sysMode == LPSysGesturePassThrough) {
        if (isEnded || isCancelled) {
            [self _resetSystemGestureState];
        }
        return NO;
    }

    if (_sysMode == LPSysGestureSwallowOnly) {
        if (isEnded || isCancelled) {
            [self _resetSystemGestureState];
        }
        return YES;
    }

    if (_sysMode != LPSysGestureHandling) {
        // Stray mid-stream event without Began (e.g. tap enabled mid-gesture): pass through safely
        if (isEnded || isCancelled) {
            [self _resetSystemGestureState];
        }
        return NO;
    }

    // Update fluid progress directly from WindowServer's normalized field 124
    if (fabs(rawMag) > 2.220446049250313e-16) {
        double dirMag = (_sysDirection == 0)
            ? ((signedProgress > 0.0) ? signedProgress : 0.0)
            : ((signedProgress < 0.0) ? -signedProgress : 0.0);
        double progress = fabs(dirMag) + _sysBaseProgress;
        if (progress > 1.0) progress = 1.0;
        if (progress < 0.0) progress = 0.0;

        double now = CACurrentMediaTime();
        double dt = now - _sysLastTimestamp;
        if (dt > 0.001) {
            double instVel = (progress - _sysLastProgress) / dt;
            _sysSmoothedVelocity = 0.65 * _sysSmoothedVelocity + 0.35 * instVel;
        }
        _sysLastProgress = progress;
        _sysLastTimestamp = now;

        DOCKGestureEvent *progEv = [[DOCKGestureEvent alloc] init];
        progEv.gesture = (_sysDirection == 0) ? 6 : 5;
        progEv.progress = (float)progress;
        progEv.velocity = (float)((_sysDirection == 1) ? -_sysSmoothedVelocity : _sysSmoothedVelocity);
        progEv.reversed = (_sysDirection == 1);
        progEv.movedEnough = YES;
        [sb fluidGestureProgress:progEv];
    }

    if (isEnded || isCancelled) {
        [self _finishSystemGestureCanceled:isCancelled];
    }

    return YES; // Swallow so macOS Apps / Show Desktop never conflict with Launchpad
}

#pragma mark - Custom Touch Fallback (CGEventType 29, ONLY when macOS 4/5-finger pinch is disabled)

- (void)_resetCustomGestureState {
    _customState = LPCustomGestureIdle;
    _customDirection = 0;
    _customInitialSpread = 0.0;
    _customInitialCentroidX = 0.0;
    _customInitialCentroidY = 0.0;
    _customLastProgress = 0.0;
    _customLastTimestamp = 0.0;
    _customSmoothedVelocity = 0.0;
    _customShowDesktopFired = NO;
}

- (void)_finishCustomGestureCanceled:(BOOL)canceled {
    if (_customState != LPCustomGestureActive) {
        [self _resetCustomGestureState];
        return;
    }
    long long gType = (_customDirection == 0) ? 6 : 5;
    double prog = _customLastProgress;
    double vel = _customSmoothedVelocity;
    [self _resetCustomGestureState];

    DOCKGestureEvent *ev = [[DOCKGestureEvent alloc] init];
    ev.gesture = gType;
    ev.progress = (float)prog;
    ev.velocity = (float)((gType == 5) ? -vel : vel);
    ev.reversed = (gType == 5);
    ev.canceled = canceled;
    ev.movedEnough = !canceled && (prog >= 0.25 || vel > 0.45);
    [self.springboard fluidGestureEnd:ev];
}

- (void)_handleCustomGestureNSEvent:(NSEvent *)nsEvent {
    // If macOS's built-in 4/5-finger pinch is enabled (default = 2), WindowServer delivers
    // CGEventType 30 subtype 8 and _handleSystemMagnifyCGEvent handles 100% of gestures cleanly.
    if (LPSystemFourFingerPinchGestureEnabled() || _sysMode != LPSysGestureIdle) {
        if (_customState == LPCustomGestureActive) {
            [self _finishCustomGestureCanceled:YES];
        } else {
            _customState = LPCustomGestureIdle;
        }
        return;
    }

    NSSet<NSTouch *> *touches = [nsEvent touchesMatchingPhase:NSTouchPhaseTouching inView:nil];
    NSUInteger count = touches.count;

    if (count < 4) {
        if (_customState == LPCustomGestureActive) {
            [self _finishCustomGestureCanceled:NO];
        } else {
            [self _resetCustomGestureState];
        }
        return;
    }

    if (_customState == LPCustomGestureIgnored) {
        return;
    }

    double cx = 0.0, cy = 0.0;
    for (NSTouch *t in touches) {
        NSPoint p = t.normalizedPosition;
        cx += p.x;
        cy += p.y;
    }
    cx /= (double)count;
    cy /= (double)count;

    double spread = 0.0;
    for (NSTouch *t in touches) {
        NSPoint p = t.normalizedPosition;
        spread += hypot(p.x - cx, p.y - cy);
    }
    spread /= (double)count;

    double now = CACurrentMediaTime();

    if (_customState == LPCustomGestureIdle) {
        _customState = LPCustomGestureArmed;
        _customInitialSpread = spread;
        _customInitialCentroidX = cx;
        _customInitialCentroidY = cy;
        _customLastProgress = 0.0;
        _customLastTimestamp = now;
        _customSmoothedVelocity = 0.0;
        _customShowDesktopFired = NO;
        return;
    }

    const double kStartThreshold = 0.025;
    const double kFullRange = 0.16;
    const double kMaxStep = 0.05;

    double delta = spread - _customInitialSpread; // negative = pinch IN, positive = spread OUT
    double centroidMove = hypot(cx - _customInitialCentroidX, cy - _customInitialCentroidY);

    if (_customState == LPCustomGestureArmed) {
        // Ignore 4-finger translational swipes (Mission Control / App Expose / Space swipes)
        if (centroidMove > fabs(delta) * 2.2 && centroidMove > 0.035) {
            _customState = LPCustomGestureIgnored;
            return;
        }
        if (fabs(delta) < kStartThreshold) {
            return;
        }

        LPSpringboard *sb = self.springboard;
        if (!sb) return;
        LPSystemDockState dockState = LPCurrentSystemDockState();
        double curVis = [sb visible] ? (double)[sb visibility] : 0.0;
        int dir = (delta < 0.0) ? 0 : 1; // 0 = pinch IN, 1 = spread OUT

        if (dockState == LPSystemDockStateMissionControl || dockState == LPSystemDockStateAppExpose) {
            _customState = LPCustomGestureIgnored;
            return;
        }
        if (dockState == LPSystemDockStateShowDesktop) {
            if (dir == 0 && !_customShowDesktopFired) {
                _customShowDesktopFired = YES;
                LPTriggerSystemShowDesktop();
            }
            _customState = LPCustomGestureIgnored;
            return;
        }
        if (dir == 0 && curVis >= 0.99) {
            _customState = LPCustomGestureIgnored;
            return;
        }
        if (dir == 1 && curVis <= 0.01) {
            if (!_customShowDesktopFired) {
                _customShowDesktopFired = YES;
                LPTriggerSystemShowDesktop();
            }
            _customState = LPCustomGestureIgnored;
            return;
        }

        _customState = LPCustomGestureActive;
        _customDirection = dir;
        _customInitialSpread = spread;
        _customLastProgress = 0.0;
        _customLastTimestamp = now;
        _customSmoothedVelocity = 0.0;

        DOCKGestureEvent *startEv = [[DOCKGestureEvent alloc] init];
        startEv.gesture = (dir == 0) ? 6 : 5;
        startEv.progress = 0.0f;
        startEv.velocity = 0.0f;
        startEv.reversed = (dir == 1);
        startEv.movedEnough = YES;
        if (![sb fluidGestureStart:startEv]) {
            _customState = LPCustomGestureIgnored;
        }
        return;
    }

    if (_customState == LPCustomGestureActive) {
        double rawProg = (_customDirection == 0)
            ? ((_customInitialSpread - spread) / kFullRange)
            : ((spread - _customInitialSpread) / kFullRange);
        if (rawProg < 0.0) rawProg = 0.0;
        if (rawProg > 1.0) rawProg = 1.0;

        // Clamp per-frame jump to kMaxStep (0.05) to eliminate single-frame touch jitter
        double diff = rawProg - _customLastProgress;
        double progress = (fabs(diff) > kMaxStep) ? (_customLastProgress + (diff > 0 ? kMaxStep : -kMaxStep)) : rawProg;
        if (progress < 0.0) progress = 0.0;
        if (progress > 1.0) progress = 1.0;

        double dt = now - _customLastTimestamp;
        if (dt > 0.001) {
            double instVel = (progress - _customLastProgress) / dt;
            _customSmoothedVelocity = 0.65 * _customSmoothedVelocity + 0.35 * instVel;
        }
        _customLastProgress = progress;
        _customLastTimestamp = now;

        DOCKGestureEvent *progEv = [[DOCKGestureEvent alloc] init];
        progEv.gesture = (_customDirection == 0) ? 6 : 5;
        progEv.progress = (float)progress;
        progEv.velocity = (float)((_customDirection == 1) ? -_customSmoothedVelocity : _customSmoothedVelocity);
        progEv.reversed = (_customDirection == 1);
        progEv.movedEnough = YES;
        [self.springboard fluidGestureProgress:progEv];
    }
}

#pragma mark - Carbon Global Hotkey (works with or without Accessibility permission)

- (void)_ensureCarbonHotKeyHandlerInstalled {
    if (_hotKeyHandlerRef) return;
    EventTypeSpec eventType;
    eventType.eventClass = kEventClassKeyboard;
    eventType.eventKind = kEventHotKeyPressed;
    InstallApplicationEventHandler(&LPHotKeyHandler, 1, &eventType, (__bridge void *)self, &_hotKeyHandlerRef);
}

- (void)_registerF4CarbonHotKeys {
    [self _unregisterF4CarbonHotKeys];
    [self _ensureCarbonHotKeyHandlerInstalled];

    static const UInt32 kF4VirtualKeys[4] = { 177, 131, 130, 129 };
    for (int i = 0; i < 4; i++) {
        EventHotKeyID idPlain = { 'LPRV', (UInt32)(100 + i) };
        RegisterEventHotKey(kF4VirtualKeys[i], 0, idPlain, GetApplicationEventTarget(), 0, &_f4HotKeyRefs[i]);

        EventHotKeyID idShift = { 'LPRV', (UInt32)(200 + i) };
        RegisterEventHotKey(kF4VirtualKeys[i], shiftKey, idShift, GetApplicationEventTarget(), 0, &_f4HotKeyRefs[4 + i]);
    }
}

- (void)_unregisterF4CarbonHotKeys {
    for (int i = 0; i < 8; i++) {
        if (_f4HotKeyRefs[i]) {
            UnregisterEventHotKey(_f4HotKeyRefs[i]);
            _f4HotKeyRefs[i] = NULL;
        }
    }
}

- (void)_registerCarbonHotKey {
    if (_hotKeyRef) {
        UnregisterEventHotKey(_hotKeyRef);
        _hotKeyRef = NULL;
    }
    if (_hotkeyKeyCode < 0) return;

    [self _ensureCarbonHotKeyHandlerInstalled];

    EventHotKeyID hotKeyID;
    hotKeyID.signature = 'LPRV';
    hotKeyID.id = 1;
    UInt32 carbonMods = LPCarbonModifiersFromCocoa(_hotkeyModifiers);
    RegisterEventHotKey((UInt32)_hotkeyKeyCode, carbonMods, hotKeyID, GetApplicationEventTarget(), 0, &_hotKeyRef);
}

- (void)_unregisterCarbonHotKey {
    [self _unregisterF4CarbonHotKeys];
    if (_hotKeyRef) {
        UnregisterEventHotKey(_hotKeyRef);
        _hotKeyRef = NULL;
    }
    if (_hotKeyHandlerRef) {
        RemoveEventHandler(_hotKeyHandlerRef);
        _hotKeyHandlerRef = NULL;
    }
}

#pragma mark - Hot Corners (reads macOS com.apple.dock wvous-*-corner + custom settings)

- (BOOL)_refreshCachedScreenFrames {
    NSMutableArray<NSValue *> *frames = [NSMutableArray array];
    for (NSScreen *screen in [NSScreen screens]) {
        [frames addObject:[NSValue valueWithRect:screen.frame]];
    }
    BOOL changed = !(_cachedScreenFrames && [_cachedScreenFrames isEqualToArray:frames]);
    _cachedScreenFrames = [frames copy];
    return changed;
}

- (void)_screenParamsChanged:(NSNotification *)note {
    (void)note;
    if ([self _refreshCachedScreenFrames]) {
        [self _rebuildHotCornerWindows];
    }
}

- (NSUInteger)_effectiveHotCornersMask {
    if (!_hotCornersEnabled) return 0;
    NSUInteger mask = (_customHotCornersMask & 0xFU);
    for (int i = 0; i < 4; i++) {
        if (_cornerActions[i] == 11) {
            mask |= (1UL << i);
        }
    }
    return mask;
}

- (void)_syncHotCornerMonitors {
    NSUInteger mask = [self _effectiveHotCornersMask];
    if (mask == 0) {
        [self _stopHotCorners];
        return;
    }
    if (_hotCornerWindows.count == 0 || _builtCornersMask != mask) {
        [self _rebuildHotCornerWindows];
    }
}

- (void)reloadHotCornerPreferences {
    // Apple's official Hot Corner action ID for Launchpad is 11
    _cornerActions[LPCornerTL] = (uint32_t)LPDockPrefInt(@"wvous-tl-corner", 0);
    _cornerActions[LPCornerTR] = (uint32_t)LPDockPrefInt(@"wvous-tr-corner", 0);
    _cornerActions[LPCornerBL] = (uint32_t)LPDockPrefInt(@"wvous-bl-corner", 0);
    _cornerActions[LPCornerBR] = (uint32_t)LPDockPrefInt(@"wvous-br-corner", 0);
    _cornerModifiers[LPCornerTL] = (uint32_t)LPDockPrefInt(@"wvous-tl-modifier", 0);
    _cornerModifiers[LPCornerTR] = (uint32_t)LPDockPrefInt(@"wvous-tr-modifier", 0);
    _cornerModifiers[LPCornerBL] = (uint32_t)LPDockPrefInt(@"wvous-bl-modifier", 0);
    _cornerModifiers[LPCornerBR] = (uint32_t)LPDockPrefInt(@"wvous-br-modifier", 0);
    [self _syncHotCornerMonitors];
}

- (BOOL)_isCornerConfiguredForLaunchpad:(int)corner modifiers:(NSEventModifierFlags)flags {
    if (corner < 0 || corner > 3) return NO;
    if ((_customHotCornersMask & (1UL << corner)) != 0) {
        return YES;
    }
    if (_cornerActions[corner] == 11) {
        uint32_t reqMod = _cornerModifiers[corner];
        uint32_t curMod = (uint32_t)(flags & NSEventModifierFlagDeviceIndependentFlagsMask);
        if (reqMod == 0 || (curMod & reqMod) == reqMod) {
            return YES;
        }
    }
    return NO;
}

- (void)_hotCornerEntered:(int)corner event:(NSEvent *)event windowFrame:(NSRect)windowFrame {
    if (!_hotCornersEnabled) return;
    NSEventModifierFlags mods = event ? event.modifierFlags : [NSEvent modifierFlags];
    if (![self _isCornerConfiguredForLaunchpad:corner modifiers:mods]) return;

    if (!_mouseInCorner || _activeCorner != corner) {
        _mouseInCorner = YES;
        _activeCorner = corner;
        [self _cancelCornerTimer];
        uint64_t delayNs = (uint64_t)(MAX(0.02, (double)_cornerDelay) * (double)NSEC_PER_SEC);
        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)delayNs), DISPATCH_TIME_FOREVER, 5000000ULL);
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(timer, ^{
            LPSystemTriggers *strongSelf = weakSelf;
            if (!strongSelf) return;
            [strongSelf _cancelCornerTimer];
            if (!strongSelf->_mouseInCorner || strongSelf->_activeCorner != corner) return;
            NSPoint curLoc = [NSEvent mouseLocation];
            if (NSPointInRect(curLoc, NSInsetRect(windowFrame, -2.0, -2.0))) {
                [strongSelf.springboard toggleForReason:1];
            }
        });
        dispatch_resume(timer);
        _cornerDwellTimer = timer;
    }
}

- (void)_hotCornerExited:(int)corner {
    if (_mouseInCorner && _activeCorner == corner) {
        _mouseInCorner = NO;
        _activeCorner = -1;
        [self _cancelCornerTimer];
    }
}

- (void)_cancelCornerTimer {
    if (_cornerDwellTimer) {
        dispatch_source_cancel(_cornerDwellTimer);
        _cornerDwellTimer = nil;
    }
}

- (void)_rebuildHotCornerWindows {
    [self _stopHotCorners];
    NSUInteger mask = [self _effectiveHotCornersMask];
    if (mask == 0) return;

    NSArray<NSValue *> *frames = _cachedScreenFrames;
    if (frames.count == 0) {
        [self _refreshCachedScreenFrames];
        frames = _cachedScreenFrames;
    }
    if (frames.count == 0) return;

    const CGFloat kCornerSize = 6.0;
    NSWindowLevel cornerLevel = (NSWindowLevel)(CGWindowLevelForKey(kCGStatusWindowLevelKey) + 1);
    _hotCornerWindows = [NSMutableArray array];
    _builtCornersMask = mask;

    for (NSValue *val in frames) {
        NSRect f = val.rectValue;
        for (int corner = 0; corner < 4; corner++) {
            if ((mask & (1UL << corner)) == 0) continue;
            NSRect rect;
            switch (corner) {
                case LPCornerTL: rect = NSMakeRect(NSMinX(f), NSMaxY(f) - kCornerSize, kCornerSize, kCornerSize); break;
                case LPCornerTR: rect = NSMakeRect(NSMaxX(f) - kCornerSize, NSMaxY(f) - kCornerSize, kCornerSize, kCornerSize); break;
                case LPCornerBL: rect = NSMakeRect(NSMinX(f), NSMinY(f), kCornerSize, kCornerSize); break;
                case LPCornerBR:
                default:         rect = NSMakeRect(NSMaxX(f) - kCornerSize, NSMinY(f), kCornerSize, kCornerSize); break;
            }
            LPHotCornerWindow *win = [[LPHotCornerWindow alloc] initWithContentRect:rect
                                                                          styleMask:NSWindowStyleMaskBorderless
                                                                            backing:NSBackingStoreBuffered
                                                                              defer:NO];
            win.opaque = NO;
            win.backgroundColor = [NSColor clearColor];
            win.hasShadow = NO;
            win.ignoresMouseEvents = YES;
            win.releasedWhenClosed = NO;
            win.sharingType = NSWindowSharingNone;
            win.level = cornerLevel;
            win.collectionBehavior = (NSWindowCollectionBehaviorCanJoinAllSpaces |
                                      NSWindowCollectionBehaviorFullScreenAuxiliary |
                                      NSWindowCollectionBehaviorStationary |
                                      NSWindowCollectionBehaviorIgnoresCycle);
            LPHotCornerView *view = [[LPHotCornerView alloc] initWithFrame:NSMakeRect(0.0, 0.0, kCornerSize, kCornerSize)
                                                                    corner:corner
                                                                  triggers:self];
            win.contentView = view;
            [win orderFrontRegardless];
            [_hotCornerWindows addObject:win];
        }
    }
}

- (void)_stopHotCorners {
    [self _cancelCornerTimer];
    _mouseInCorner = NO;
    _activeCorner = -1;
    _builtCornersMask = 0;
    if (_hotCornerWindows.count > 0) {
        for (NSWindow *win in _hotCornerWindows) {
            [win orderOut:nil];
            [win close];
        }
        [_hotCornerWindows removeAllObjects];
    }
}

@end
