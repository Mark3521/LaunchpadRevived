/*
 * Based on static decompilation of macOS Tahoe 26.0 beta 3 Dock.app
 * Launchpad, adapted and fixed up by a frontier coding agent.
 * See Bringup/REPRODUCTION.md and Bringup/SUBAGENT_BATCHES.md
 * to reproduce this pipeline with your favorite agent.
 */

#pragma once
#import "LaunchpadMaster.h"

// Exact recreation of Dock's DOCKGestureEvent for driving LPSpringboard's
// fluidGestureStart: / fluidGestureProgress: / fluidGestureEnd: directly!
@interface DOCKGestureEvent : NSObject
@property (nonatomic, copy) NSString *displayUUID;
@property (nonatomic, assign) BOOL canceled;
@property (nonatomic, assign) BOOL reversed;
@property (nonatomic, assign) BOOL movedEnough;
@property (nonatomic, assign) float progress;
@property (nonatomic, assign) float velocity;
@property (nonatomic, strong) id event;
@property (nonatomic, assign) long long gesture; // 6 = Show Launchpad (pinch in), 5 = Hide Launchpad (spread out)
- (float)intendedProgress;
@end

// Manages all standalone macOS triggers without SIP disable or Dock replacement:
// 1. 4/5-finger trackpad pinch & spread (MultitouchSupport + NSEventTypeGesture listen tap + active
//    CGEventTap swallowing CGEventType 30 system pinch/spread so "Apps" & "Show Desktop" never conflict!)
// 2. Hot Corners (reads macOS com.apple.dock wvous-*-corner == 11 + custom app corner prefs)
// 3. System F4 / Launchpad hardware key (active CGEventTap swallowing keycode 131 / 160)
// 4. Custom global Hotkey (Carbon RegisterEventHotKey — works even without Accessibility permission!)
@interface LPSystemTriggers : NSObject
@property (nonatomic, weak) LPSpringboard *springboard;
@property (nonatomic, assign) BOOL fiveFingerPinchEnabled;
@property (nonatomic, assign) BOOL fourFingerSwipeBlockingEnabled;
@property (nonatomic, assign) BOOL hotCornersEnabled;
@property (nonatomic, assign) BOOL launchpadKeyEnabled;
// Custom corner bitmask (bit 0=TL, bit 1=TR, bit 2=BL, bit 3=BR) in addition to macOS system wvous prefs
@property (nonatomic, assign) NSUInteger customHotCornersMask;
// Custom global hotkey (-1 = none). Default: Option+Space (keyCode=49, modifiers=NSEventModifierFlagOption)
@property (nonatomic, assign) NSInteger hotkeyKeyCode;
@property (nonatomic, assign) NSEventModifierFlags hotkeyModifiers;

- (instancetype)initWithSpringboard:(LPSpringboard *)springboard;
- (void)start;
- (void)stop;
- (void)reloadHotCornerPreferences;
- (void)refreshEventTaps;
- (void)setHotkeyKeyCode:(NSInteger)keyCode modifiers:(NSEventModifierFlags)modifiers;
@end
