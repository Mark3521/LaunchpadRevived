/*
 * Based on static decompilation of macOS Tahoe 26.0 beta 3 Dock.app
 * Launchpad, adapted and fixed up by a frontier coding agent.
 * See Bringup/REPRODUCTION.md and Bringup/SUBAGENT_BATCHES.md
 * to reproduce this pipeline with your favorite agent.
 */

#pragma once
#import <AppKit/AppKit.h>

typedef NS_ENUM(NSInteger, LPAccessKind) {
    LPAccessKindAccessibility,        // macOS 26 and earlier
    LPAccessKindDeviceControl,        // macOS 27.0–27.2
    LPAccessKindProtectionOverride,   // macOS 27.3 and later
};

typedef NS_ENUM(NSInteger, LPAccessFeature) {
    LPAccessFeatureTrackpadPinch = 0,
    LPAccessFeatureF4Key         = 1,
    LPAccessFeatureFourFingerSwipeBlock = 2,
};

FOUNDATION_EXTERN NSString *LPLocalized(NSString *key, NSString *fallback);
FOUNDATION_EXTERN LPAccessKind LPAccessCurrentKind(void);
FOUNDATION_EXTERN NSImage *LPAccessListIcon(void);
FOUNDATION_EXTERN NSString * const LPAccessSettingsURL;

// Accessibility permission onboarding sheet for Launchpad Revived.
@interface LPAccessibilitySheetController : NSWindowController <NSTextViewDelegate>
- (instancetype)init;
- (instancetype)initWithFeature:(LPAccessFeature)feature;
- (void)requestAccess:(id)sender;
@end
