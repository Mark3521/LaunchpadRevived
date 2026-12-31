/*
 * Based on static decompilation of macOS Tahoe 26.0 beta 3 Dock.app
 * Launchpad, adapted and fixed up by a frontier coding agent.
 * See Bringup/REPRODUCTION.md and Bringup/SUBAGENT_BATCHES.md
 * to reproduce this pipeline with your favorite agent.
 */

#import "LaunchpadMaster.h"
#import <dlfcn.h>
#import <time.h>

static NSString * const LPNativeSearchLayoutNotification = @"com.mac.launchpad.nativeSearchLayout";
static NSString * const LPNativeSearchValueNotification = @"com.mac.launchpad.nativeSearchValue";

typedef uint32_t (*LPCGSMainConnectionIDFn)(void);
typedef int32_t (*LPSLSSetMenuBarSystemOverrideAlphaFn)(uint32_t cid, uint64_t spaceID, float alpha);
typedef int32_t (*LPSLSResetMenuBarSystemOverrideAlphasFn)(uint32_t cid);
typedef int32_t (*LPCGSSetMenuBarInsetAndAlphaFn)(uint32_t cid, double inset, double unknown, float alpha);

static void LPResolveMenuBarFns(LPCGSMainConnectionIDFn *outCID,
                                LPSLSSetMenuBarSystemOverrideAlphaFn *outSetOverride,
                                LPSLSResetMenuBarSystemOverrideAlphasFn *outResetOverrides,
                                LPCGSSetMenuBarInsetAndAlphaFn *outFallback) {
    static LPCGSMainConnectionIDFn sMainCID = NULL;
    static LPSLSSetMenuBarSystemOverrideAlphaFn sSetOverride = NULL;
    static LPSLSResetMenuBarSystemOverrideAlphasFn sResetOverrides = NULL;
    static LPCGSSetMenuBarInsetAndAlphaFn sFallback = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
        if (sky) {
            sMainCID = (LPCGSMainConnectionIDFn)dlsym(sky, "SLSMainConnectionID");
            sSetOverride = (LPSLSSetMenuBarSystemOverrideAlphaFn)dlsym(sky, "SLSSetMenuBarSystemOverrideAlpha");
            sResetOverrides = (LPSLSResetMenuBarSystemOverrideAlphasFn)dlsym(sky, "SLSResetMenuBarSystemOverrideAlphas");
        }
        if (!sMainCID) sMainCID = (LPCGSMainConnectionIDFn)dlsym(RTLD_DEFAULT, "CGSMainConnectionID");
        sFallback = (LPCGSSetMenuBarInsetAndAlphaFn)dlsym(RTLD_DEFAULT, "CGSSetMenuBarInsetAndAlpha");
    });
    if (outCID) *outCID = sMainCID;
    if (outSetOverride) *outSetOverride = sSetOverride;
    if (outResetOverrides) *outResetOverrides = sResetOverrides;
    if (outFallback) *outFallback = sFallback;
}

static void LPSetSystemMenuBarAlpha(float alpha) {
    LPCGSMainConnectionIDFn getCID = NULL;
    LPSLSSetMenuBarSystemOverrideAlphaFn setOverride = NULL;
    LPCGSSetMenuBarInsetAndAlphaFn fallback = NULL;
    LPResolveMenuBarFns(&getCID, &setOverride, NULL, &fallback);
    if (!getCID) return;
    uint32_t cid = getCID();
    float clamped = alpha < 0.0f ? 0.0f : (alpha > 1.0f ? 1.0f : alpha);
    if (setOverride) {
        // SkyLight convention: spaceID = 0 (all spaces), >= 0.999 -> -1.0f (clears override)
        setOverride(cid, 0ULL, (clamped >= 0.999f) ? -1.0f : clamped);
    } else if (fallback) {
        // Exact CGSSetMenuBarInsetAndAlpha signature: (cid, inset=0.0, d1=1.0, float alpha)
        fallback(cid, 0.0, 1.0, clamped);
    }
}

static void LPResetSystemMenuBarAlpha(void) {
    LPCGSMainConnectionIDFn getCID = NULL;
    LPSLSSetMenuBarSystemOverrideAlphaFn setOverride = NULL;
    LPSLSResetMenuBarSystemOverrideAlphasFn resetOverrides = NULL;
    LPCGSSetMenuBarInsetAndAlphaFn fallback = NULL;
    LPResolveMenuBarFns(&getCID, &setOverride, &resetOverrides, &fallback);
    if (!getCID) return;
    uint32_t cid = getCID();
    if (setOverride) setOverride(cid, 0ULL, -1.0f);
    if (resetOverrides) resetOverrides(cid);
    if (!setOverride && fallback) fallback(cid, 0.0, 1.0, 1.0f);
}

// Custom borderless fullscreen NSWindow + NSView that hosts Springboard's root CALayer
// and bridges every AppKit NSEvent directly into Dock's original ECEvent / ECModalEventController / Springboard pipeline!

@interface LPFullscreenOverlayView : NSView <NSDraggingDestination, NSDraggingSource>
@property (nonatomic, weak) WALayerKitWindow *waWindow;
@end

@interface LPFullscreenOverlayWindow : NSWindow
@property (nonatomic, weak) WALayerKitWindow *waWindow;
@property (nonatomic, assign) BOOL isDragOverlay;
- (void)stopAppSwitcherWatch;
@end

@interface NSObject (LPAppDelegateCmdQReset)
- (void)resetCmdQGuard;
@end

@interface WALayerKitWindow (PrivateHost)
- (void)_dispatchAppKitEvent:(NSEvent *)nsEvent;
- (void)_setInternalWID:(unsigned int)w;
- (void)_setInternalFrame:(CGRect)f;
- (BOOL)_isExternalDockDragDeletable;
- (void)_handleExternalDockDragMoved;
- (void)_handleExternalDockDragEndedWithOperation:(NSDragOperation)operation;
- (BOOL)_shouldRouteKeyEventToNativeSearchField:(NSEvent *)event;
- (BOOL)_isNativeSearchFieldHitByEvent:(NSEvent *)event;
@end

static BOOL LPIsDockAppSwitcherVisible(void) {
    CFArrayRef winList = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
    if (!winList) return NO;
    BOOL found = NO;
    CFIndex count = CFArrayGetCount(winList);
    for (CFIndex i = 0; i < count; i++) {
        NSDictionary *info = (__bridge NSDictionary *)CFArrayGetValueAtIndex(winList, i);
        NSString *owner = info[(__bridge NSString *)kCGWindowOwnerName];
        if (![owner isEqualToString:@"Dock"]) continue;
        NSInteger layer = [info[(__bridge NSString *)kCGWindowLayer] integerValue];
        if (layer <= 20) continue;
        CGRect wb = CGRectZero;
        if (CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)info[(__bridge NSString *)kCGWindowBounds], &wb)) {
            wb = CGRectStandardize(wb);
            if (wb.size.width >= 100.0 && wb.size.height >= 80.0) {
                found = YES;
                break;
            }
        }
    }
    CFRelease(winList);
    return found;
}

@implementation LPFullscreenOverlayWindow {
    dispatch_source_t _cmdTabPollTimer;
}

- (void)dealloc {
    [self stopAppSwitcherWatch];
}

- (void)stopAppSwitcherWatch {
    if (_cmdTabPollTimer) {
        dispatch_source_cancel(_cmdTabPollTimer);
        _cmdTabPollTimer = nil;
    }
}

- (void)_startAppSwitcherWatch {
    if (_cmdTabPollTimer) return;
    __weak typeof(self) weakSelf = self;
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_MSEC), 50 * NSEC_PER_MSEC, 15 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(timer, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        Springboard *sb = gActiveSpringboard;
        if (!sb || ![sb visible]) {
            [strongSelf stopAppSwitcherWatch];
            return;
        }
        if ([sb hasActiveDeletionAction]) {
            return;
        }
        if (LPIsDockAppSwitcherVisible()) {
            [strongSelf stopAppSwitcherWatch];
            [sb dismissForReason:1];
        }
    });
    _cmdTabPollTimer = timer;
    dispatch_resume(timer);
}

- (BOOL)canBecomeKeyWindow {
    return !self.isDragOverlay;
}

- (BOOL)canBecomeMainWindow {
    return !self.isDragOverlay;
}

- (void)sendEvent:(NSEvent *)event {
    NSEventType t = event.type;
    if (t == NSEventTypeKeyDown ||
        t == NSEventTypeKeyUp ||
        t == NSEventTypeFlagsChanged) {
        if (t == NSEventTypeFlagsChanged) {
            if ((event.modifierFlags & NSEventModifierFlagCommand) != 0) {
                [self _startAppSwitcherWatch];
            } else {
                [self stopAppSwitcherWatch];
            }
        }
        // Any non-Cmd+Q key press resets the double-Cmd+Q guard so quitting requires two consecutive Cmd+Q presses
        if (t == NSEventTypeKeyDown) {
            id del = [NSApp delegate];
            if ([del respondsToSelector:@selector(resetCmdQGuard)]) {
                [del resetCmdQGuard];
            }
        }
        // Cmd+, while Launchpad is open -> dismiss Launchpad and open Settings
        // (guarantees Settings is always reachable even if the menu bar icon is hidden!)
        if (t == NSEventTypeKeyDown && event.keyCode == 43 /* , */) {
            NSEventModifierFlags mods = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption |
                                                               NSEventModifierFlagControl | NSEventModifierFlagShift);
            if (mods == NSEventModifierFlagCommand) {
                [self stopAppSwitcherWatch];
                [[NSNotificationCenter defaultCenter] postNotificationName:@"com.mac.launchpad.openSettings" object:nil];
                return;
            }
        }
        // Let AppKit's normal responder/input-method pipeline handle text editing once the
        // native Launchpad search field is active (or when the user starts typing).
        if ([self.waWindow _shouldRouteKeyEventToNativeSearchField:event]) {
            [super sendEvent:event];
            return;
        }
        // Preserve Dock's original key handling for Launchpad navigation and commands.
        [self.waWindow _dispatchAppKitEvent:event];
        return;
    }
    [super sendEvent:event];
    if (t == NSEventTypeLeftMouseDown ||
        t == NSEventTypeLeftMouseUp ||
        t == NSEventTypeLeftMouseDragged ||
        t == NSEventTypeRightMouseDown ||
        t == NSEventTypeRightMouseUp ||
        t == NSEventTypeRightMouseDragged ||
        t == NSEventTypeMouseMoved ||
        t == NSEventTypeScrollWheel ||
        t == NSEventTypeBeginGesture ||
        t == NSEventTypeEndGesture ||
        t == NSEventTypeGesture) {
        if (![self.waWindow _isNativeSearchFieldHitByEvent:event]) {
            [self.waWindow _dispatchAppKitEvent:event];
        }
    }
}

@end

@implementation LPFullscreenOverlayView

- (instancetype)initWithFrame:(NSRect)frameRect {
    if ((self = [super initWithFrame:frameRect])) {
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    }
    return self;
}

- (BOOL)acceptsFirstResponder {
    return YES;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    return YES;
}

- (BOOL)wantsUpdateLayer {
    return NO;
}

// Implement mouse/scroll responder methods so macOS touch-to-mouse emulation
// (NSIsTouchNative = false on touch displays / Sidecar) recognizes this view as
// mouse-interactive and forwards emulated taps, drags, and scrolls here.
- (void)mouseDown:(NSEvent *)event {
    [self.waWindow _dispatchAppKitEvent:event];
}

- (void)mouseDragged:(NSEvent *)event {
    [self.waWindow _dispatchAppKitEvent:event];
}

- (void)mouseUp:(NSEvent *)event {
    [self.waWindow _dispatchAppKitEvent:event];
}

- (void)rightMouseDown:(NSEvent *)event {
    [self.waWindow _dispatchAppKitEvent:event];
}

- (void)rightMouseDragged:(NSEvent *)event {
    [self.waWindow _dispatchAppKitEvent:event];
}

- (void)rightMouseUp:(NSEvent *)event {
    [self.waWindow _dispatchAppKitEvent:event];
}

- (void)scrollWheel:(NSEvent *)event {
    [self.waWindow _dispatchAppKitEvent:event];
}

- (NSArray<NSURL *> *)_importableURLsFromDraggingInfo:(id<NSDraggingInfo>)sender {
    NSPasteboard *pb = [sender draggingPasteboard];
    NSArray<NSURL *> *urls = [pb readObjectsForClasses:@[[NSURL class]]
                                               options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (urls.count == 0) return nil;
    NSMutableArray<NSURL *> *valid = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSURL *u in urls) {
        NSString *p = u.path;
        if (!p.length) continue;
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:p isDirectory:&isDir]) continue;
        BOOL isApp = [[[p pathExtension] lowercaseString] isEqualToString:@"app"];
        if (isApp || isDir) {
            [valid addObject:u];
        }
    }
    return valid.count > 0 ? valid : nil;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if ([sender draggingSource] == self) return NSDragOperationNone;
    return ([self _importableURLsFromDraggingInfo:sender].count > 0) ? NSDragOperationCopy : NSDragOperationNone;
}

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    if ([sender draggingSource] == self) return NSDragOperationNone;
    return ([self _importableURLsFromDraggingInfo:sender].count > 0) ? NSDragOperationCopy : NSDragOperationNone;
}

- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender {
    if ([sender draggingSource] == self) return NO;
    return ([self _importableURLsFromDraggingInfo:sender].count > 0);
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    if ([sender draggingSource] == self) return NO;
    NSArray<NSURL *> *urls = [self _importableURLsFromDraggingInfo:sender];
    if (urls.count == 0) return NO;
    if (gActiveSpringboard && [gActiveSpringboard respondsToSelector:@selector(importURLs:)]) {
        [gActiveSpringboard performSelector:@selector(importURLs:) withObject:urls];
        return YES;
    }
    return NO;
}

- (NSDragOperation)draggingSession:(NSDraggingSession *)session sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    (void)session;
    if (context == NSDraggingContextWithinApplication) {
        return NSDragOperationPrivate;
    }
    BOOL deletable = self.waWindow ? [self.waWindow _isExternalDockDragDeletable] : NO;
    return deletable ? (NSDragOperationPrivate | NSDragOperationDelete) : NSDragOperationPrivate;
}

- (void)draggingSession:(NSDraggingSession *)session movedToPoint:(NSPoint)screenPoint {
    (void)session;
    (void)screenPoint;
    [self.waWindow _handleExternalDockDragMoved];
}

- (void)draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)screenPoint operation:(NSDragOperation)operation {
    (void)session;
    (void)screenPoint;
    [self.waWindow _handleExternalDockDragEndedWithOperation:operation];
}

@end

static CGPoint LPCurrentMouseLocationCGS(void) {
    NSPoint appKitPt = [NSEvent mouseLocation];
    CGFloat primaryH = 0.0;
    NSArray<NSScreen *> *screens = [NSScreen screens];
    if (screens.count > 0) {
        primaryH = screens[0].frame.size.height;
    } else {
        primaryH = CGDisplayBounds(CGMainDisplayID()).size.height;
    }
    return CGPointMake(appKitPt.x, primaryH - appKitPt.y);
}

static CGRect CGSGlobalToAppKitRect(CGRect cgRect) {
    // Primary display height for AppKit (bottom-left origin) <-> CGS (top-left origin) conversion
    CGFloat primaryH = 0.0;
    NSArray<NSScreen *> *screens = [NSScreen screens];
    if (screens.count > 0) {
        primaryH = screens[0].frame.size.height;
    } else {
        primaryH = CGDisplayBounds(CGMainDisplayID()).size.height;
    }
    return CGRectMake(cgRect.origin.x,
                      primaryH - (cgRect.origin.y + cgRect.size.height),
                      cgRect.size.width,
                      cgRect.size.height);
}

@implementation WALayerKitWindow {
    LPFullscreenOverlayWindow *_nsWindow;
    LPFullscreenOverlayView *_hostView;
    CALayer *_rootLayer;
    float _scaleFactorValue;
    CGDirectDisplayID _displayID;
    int _windowLevel;
    BOOL _isDragOverlay;
    BOOL _orderedOn;
    BOOL _ownsMenuBarAlpha;
    float _currentMenuBarAlpha;
    dispatch_source_t _menuBarAnimTimer;
    __weak NSEvent *_lastDispatchedEvent;
    NSEvent *_lastMouseEvent;
    BOOL _inEventDispatch;
    NSDraggingSession *_activeExternalDragSession;
    BOOL _externalDragDeletable;
    NSSearchField *_nativeSearchField;
    NSDragOperation _lastExternalDragOperation;
    NSURL *_pendingExternalDragURL;
    BOOL _pendingExternalDragDeletable;
}

- (id)layer {
    return _rootLayer;
}

- (NSWindow *)nsWindow {
    return _nsWindow;
}

- (id)init {
    CGRect bounds = CGDisplayBounds(CGMainDisplayID());
    return [self initWithFrame:bounds connection:0 display:CGMainDisplayID() scaleFactor:LPDisplayScaleFactor(CGMainDisplayID()) tags:0 level:20];
}

- (id)initWithLocal:(unsigned int)arg1 frame:(CGRect)arg2 connection:(unsigned int)arg3 {
    return [self initWithFrame:arg2 connection:arg3 display:CGMainDisplayID() scaleFactor:LPDisplayScaleFactor(CGMainDisplayID()) tags:0 level:20];
}

- (id)initWithFrame:(CGRect)arg1 connection:(unsigned int)arg2 display:(unsigned int)arg3 tags:(unsigned long long)arg4 level:(int)arg5 {
    float scale = LPDisplayScaleFactor(arg3 ? arg3 : CGMainDisplayID());
    return [self initWithFrame:arg1 connection:arg2 display:arg3 scaleFactor:scale tags:arg4 level:arg5];
}

- (id)initWithFrame:(CGRect)arg1 connection:(unsigned int)arg2 display:(unsigned int)arg3 scaleFactor:(float)arg4 tags:(unsigned long long)arg5 level:(int)arg6 {
    if ((self = [super initWithLocal:0 frame:arg1 connection:arg2])) {
        _displayID = arg3 ? arg3 : CGMainDisplayID();
        _scaleFactorValue = (arg4 > 0.0f) ? arg4 : LPDisplayScaleFactor(_displayID);
        _windowLevel = arg6;
        _isDragOverlay = (arg6 > kCGDockWindowLevel);
        _orderedOn = NO;

        CGRect appKitFrame = CGSGlobalToAppKitRect(arg1);
        _nsWindow = [[LPFullscreenOverlayWindow alloc] initWithContentRect:NSRectFromCGRect(appKitFrame)
                                                                 styleMask:NSWindowStyleMaskBorderless
                                                                   backing:NSBackingStoreBuffered
                                                                     defer:NO];
        _nsWindow.waWindow = self;
        _nsWindow.isDragOverlay = _isDragOverlay;
        _nsWindow.animationBehavior = NSWindowAnimationBehaviorNone;
        _nsWindow.opaque = NO;
        _nsWindow.backgroundColor = [NSColor clearColor];
        _nsWindow.hasShadow = NO;
        _nsWindow.ignoresMouseEvents = _isDragOverlay;
        _nsWindow.acceptsMouseMovedEvents = !_isDragOverlay;
        _nsWindow.releasedWhenClosed = NO;
        // Main Launchpad window sits strictly BELOW the real macOS Dock (kCGDockWindowLevel = 20)
        // so the Dock stays visible and interactive on top of Launchpad.
        // The high-level drag window (_dragWindow, level 500) floats ABOVE the Dock while
        // ignoring mouse events so CoreDrag/AppKit delivers drag events straight to the Dock!
        _nsWindow.level = _isDragOverlay ? (NSWindowLevel)arg6 : (NSWindowLevel)(kCGDockWindowLevel - 1);
        _nsWindow.collectionBehavior = (NSWindowCollectionBehaviorCanJoinAllSpaces |
                                        NSWindowCollectionBehaviorFullScreenAuxiliary |
                                        NSWindowCollectionBehaviorStationary |
                                        NSWindowCollectionBehaviorIgnoresCycle);

        _hostView = [[LPFullscreenOverlayView alloc] initWithFrame:NSMakeRect(0, 0, arg1.size.width, arg1.size.height)];
        _hostView.waWindow = self;
        _hostView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        if (_isDragOverlay) {
            [_hostView unregisterDraggedTypes];
        }

        _rootLayer = [CALayer layer];
        _rootLayer.frame = CGRectMake(0, 0, arg1.size.width, arg1.size.height);
        _rootLayer.bounds = CGRectMake(0, 0, arg1.size.width, arg1.size.height);
        _rootLayer.contentsScale = _scaleFactorValue;
        _rootLayer.masksToBounds = YES;
        self->layer = _rootLayer;

        _hostView.layer = _rootLayer;
        _hostView.wantsLayer = YES;
        _nsWindow.contentView = _hostView;
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(_updateNativeSearchFieldLayout:) name:LPNativeSearchLayoutNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(_updateNativeSearchFieldValue:) name:LPNativeSearchValueNotification object:nil];
        _currentMenuBarAlpha = 1.0f;

        [self _setInternalWID:(unsigned int)_nsWindow.windowNumber];
        [self _setInternalFrame:arg1];
    }
    return self;
}

- (void)_cancelMenuBarAnimTimer {
    if (_menuBarAnimTimer) {
        dispatch_source_cancel(_menuBarAnimTimer);
        _menuBarAnimTimer = nil;
    }
}

- (void)_syncMenuBarCoverWallpaper {
    // No separate cover window needed: SLSSetMenuBarSystemOverrideAlpha fades the real menu bar directly!
}

- (void)setMenuBarCoverOpacity:(float)opacity
                      animated:(BOOL)animated
                      duration:(double)duration
                timingFunction:(CAMediaTimingFunction *)timing {
    (void)timing;
    _ownsMenuBarAlpha = YES;
    [self _cancelMenuBarAnimTimer];

    // Hard safety invariant: if Launchpad's window is NOT ordered on screen, ALWAYS restore menu bar!
    if (!_orderedOn) {
        _currentMenuBarAlpha = 1.0f;
        LPResetSystemMenuBarAlpha();
        return;
    }

    float clamped = opacity < 0.0f ? 0.0f : (opacity > 1.0f ? 1.0f : opacity);
    float targetMenuBarAlpha = 1.0f - clamped;

    if (animated && duration > 0.01) {
        float startAlpha = _currentMenuBarAlpha;
        double startTime = CACurrentMediaTime();
        BOOL easeIn = (targetMenuBarAlpha < startAlpha);
        __weak typeof(self) weakSelf = self;
        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 0), 16666666ULL, 2000000ULL);
        dispatch_source_set_event_handler(timer, ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            if (!strongSelf->_orderedOn) {
                [strongSelf _cancelMenuBarAnimTimer];
                strongSelf->_currentMenuBarAlpha = 1.0f;
                LPResetSystemMenuBarAlpha();
                return;
            }
            double t = (CACurrentMediaTime() - startTime) / duration;
            if (t >= 1.0) {
                [strongSelf _cancelMenuBarAnimTimer];
                strongSelf->_currentMenuBarAlpha = targetMenuBarAlpha;
                if (targetMenuBarAlpha >= 0.999f) {
                    LPResetSystemMenuBarAlpha();
                } else {
                    LPSetSystemMenuBarAlpha(targetMenuBarAlpha);
                }
                return;
            }
            if (t < 0.0) t = 0.0;
            // Smooth quadratic ease matching Springboard's EaseIn (enter) / EaseOut (exit)
            double eased = easeIn ? (t * t) : (1.0 - (1.0 - t) * (1.0 - t));
            float cur = startAlpha + (targetMenuBarAlpha - startAlpha) * (float)eased;
            strongSelf->_currentMenuBarAlpha = cur;
            LPSetSystemMenuBarAlpha(cur);
        });
        _menuBarAnimTimer = timer;
        dispatch_resume(timer);
    } else {
        _currentMenuBarAlpha = targetMenuBarAlpha;
        if (targetMenuBarAlpha >= 0.999f) {
            LPResetSystemMenuBarAlpha();
        } else {
            LPSetSystemMenuBarAlpha(targetMenuBarAlpha);
        }
    }
}



- (void)_updateNativeSearchFieldLayout:(NSNotification *)notification {
    if (_isDragOverlay || !_hostView) return;
    CALayer *searchLayer = notification.userInfo[@"layer"];
    if (![searchLayer isKindOfClass:[CALayer class]]) return;

    // Replace the old Launchpad control with a standard AppKit search field.
    // Use the original control's full frame; NSSearchField draws its own bezel,
    // loupe and clear button and owns all text/IME interaction.
    NSRect frame = NSRectFromCGRect([_rootLayer convertRect:searchLayer.bounds fromLayer:searchLayer]);
    if (!_nativeSearchField) {
        _nativeSearchField = [[NSSearchField alloc] initWithFrame:frame];
        _nativeSearchField.editable = YES;
        _nativeSearchField.selectable = YES;
        _nativeSearchField.cell.usesSingleLineMode = YES;
        _nativeSearchField.cell.scrollable = YES;
        ((NSSearchFieldCell *)_nativeSearchField.cell).sendsSearchStringImmediately = YES;
        _nativeSearchField.continuous = YES;
        _nativeSearchField.placeholderString = NSLocalizedString(@"Search", nil);
        // A translucent system-style search field lets the Launchpad wallpaper
        // subtly show through instead of presenting an opaque white capsule.
        NSSearchFieldCell *searchCell = (NSSearchFieldCell *)_nativeSearchField.cell;
        searchCell.drawsBackground = YES;
        searchCell.backgroundColor = [[NSColor windowBackgroundColor] colorWithAlphaComponent:0.68];
        _nativeSearchField.wantsLayer = YES;
        _nativeSearchField.layer.masksToBounds = YES;
        _nativeSearchField.alphaValue = _orderedOn ? 1.0 : 0.0;
        _nativeSearchField.target = self;
        _nativeSearchField.action = @selector(_nativeSearchFieldChanged:);
        _nativeSearchField.delegate = (id<NSTextFieldDelegate>)self;
        [_hostView addSubview:_nativeSearchField];
    }
    _nativeSearchField.frame = frame;
}

- (void)_animateNativeSearchFieldVisible:(BOOL)visible {
    if (!_nativeSearchField) return;
    // Match the soft Launchpad presentation without delaying its interactive
    // hit target: fade the native control in/out over the same short interval.
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = 0.28;
        context.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        _nativeSearchField.animator.alphaValue = visible ? 1.0 : 0.0;
    } completionHandler:^{
        if (!visible && !_orderedOn) {
            _nativeSearchField.alphaValue = 0.0;
        }
    }];
}

- (void)_updateNativeSearchFieldValue:(NSNotification *)notification {
    if (!_nativeSearchField || _isDragOverlay) return;
    NSString *value = notification.userInfo[@"value"];
    if (![value isKindOfClass:[NSString class]]) value = @"";
    if (![_nativeSearchField.stringValue isEqualToString:value]) {
        _nativeSearchField.stringValue = value;
    }
}

- (void)_nativeSearchFieldChanged:(id)sender {
    NSTextField *field = (NSTextField *)sender;
    [[NSNotificationCenter defaultCenter] postNotificationName:LPNativeSearchValueNotification
                                                        object:nil
                                                      userInfo:@{@"value": field.stringValue ?: @""}];
}

- (void)controlTextDidChange:(NSNotification *)notification {
    if (notification.object == _nativeSearchField) {
        [self _nativeSearchFieldChanged:_nativeSearchField];
    }
}

- (BOOL)_nativeSearchFieldIsFirstResponder {
    if (!_nativeSearchField || !_nsWindow) return NO;
    if (_nsWindow.firstResponder == _nativeSearchField) return YES;
    NSTextView *editor = (NSTextView *)[_nsWindow fieldEditor:NO forObject:_nativeSearchField];
    return editor && _nsWindow.firstResponder == editor;
}

- (BOOL)_shouldRouteKeyEventToNativeSearchField:(NSEvent *)event {
    if (_isDragOverlay || !_nativeSearchField || !_nsWindow.isVisible) return NO;
    if (event.type != NSEventTypeKeyDown && event.type != NSEventTypeKeyUp) return NO;
    // Keep Launchpad's established Return/Escape/Tab and Cmd+Q handling intact.
    if (event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 53 || event.keyCode == 48) return NO;
    if ((event.modifierFlags & NSEventModifierFlagCommand) && event.keyCode == 12 /* Q */) return NO;
    NSEventModifierFlags modifiers = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl);
    BOOL active = [self _nativeSearchFieldIsFirstResponder];
    if (!active && event.type == NSEventTypeKeyDown && modifiers == 0) {
        NSString *characters = event.charactersIgnoringModifiers;
        if (characters.length > 0) {
            unichar first = [characters characterAtIndex:0];
            if (![[NSCharacterSet controlCharacterSet] characterIsMember:first]) {
                // Becoming first responder alone does not always start NSTextField
                // editing when the key event is intercepted at the window level.
                // selectText: explicitly installs AppKit's shared field editor so
                // interpretKeyEvents: and the active input method receive this key.
                BOOL becameFirstResponder = [_nsWindow makeFirstResponder:_nativeSearchField];
                if (becameFirstResponder) {
                    [_nativeSearchField selectText:nil];
                    active = [self _nativeSearchFieldIsFirstResponder];
                }
            }
        }
    }
    return active;
}

- (BOOL)_isNativeSearchFieldHitByEvent:(NSEvent *)event {
    if (!_nativeSearchField || event.window != _nsWindow) return NO;
    NSView *hit = [_hostView hitTest:event.locationInWindow];
    for (NSView *view = hit; view; view = view.superview) {
        if (view == _nativeSearchField) return YES;
        if (view == _hostView) break;
    }
    return NO;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self name:LPNativeSearchLayoutNotification object:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:LPNativeSearchValueNotification object:nil];
    [self _cancelMenuBarAnimTimer];
    BOOL resetMenuBar = _ownsMenuBarAlpha;
    LPFullscreenOverlayWindow *win = _nsWindow;
    _nsWindow = nil;
    if (win) {
        void (^cleanup)(void) = ^{
            if (resetMenuBar) {
                LPResetSystemMenuBarAlpha();
            }
            [win orderOut:nil];
            [win close];
        };
        if ([NSThread isMainThread]) cleanup();
        else dispatch_async(dispatch_get_main_queue(), cleanup);
    }
}

- (void)setFrame:(CGRect)arg1 {
    [self _setInternalFrame:arg1];
    CGRect appKitFrame = CGSGlobalToAppKitRect(arg1);
    [_nsWindow setFrame:NSRectFromCGRect(appKitFrame) display:YES];
    _hostView.frame = NSMakeRect(0, 0, arg1.size.width, arg1.size.height);
    BOOL disabled = ECDisableActionsBegin();
    _rootLayer.frame = CGRectMake(0, 0, arg1.size.width, arg1.size.height);
    _rootLayer.bounds = CGRectMake(0, 0, arg1.size.width, arg1.size.height);
    ECDisableActionsEnd(disabled);
}

- (void)setFrame:(CGRect)arg1 with:(void *)arg2 {
    [self setFrame:arg1];
}

- (void)setSystemFrame:(CGRect)arg1 {
    [self setFrame:arg1];
}

- (void)setSystemAlpha:(float)arg1 {
    [super setSystemAlpha:arg1];
    _nsWindow.alphaValue = arg1;
}

- (void)order:(int)arg1 otherWindow:(unsigned int)arg2 {
    // CGSWindowOrderingMode: kCGSOrderOut = 0, kCGSOrderAbove = 1, kCGSOrderBelow = -1
    if (arg1 == 0) {
        _orderedOn = NO;
        [self _animateNativeSearchFieldVisible:NO];
        if (!_isDragOverlay) {
            [self _cancelMenuBarAnimTimer];
            [_nsWindow stopAppSwitcherWatch];
            _currentMenuBarAlpha = 1.0f;
            if (_ownsMenuBarAlpha) {
                LPResetSystemMenuBarAlpha();
                id del = [NSApp delegate];
                if ([del respondsToSelector:@selector(resetCmdQGuard)]) {
                    [del resetCmdQGuard];
                }
            }
        }
        [_nsWindow orderOut:nil];
    } else {
        _orderedOn = YES;
        if (!_isDragOverlay) {
            [self _animateNativeSearchFieldVisible:YES];
        }
        if (_isDragOverlay) {
            [_nsWindow orderFrontRegardless];
        } else {
            [NSApp activateIgnoringOtherApps:YES];
            [_nsWindow makeKeyAndOrderFront:nil];
            [_nsWindow makeFirstResponder:_hostView];
        }
        [self _setInternalWID:(unsigned int)_nsWindow.windowNumber];
    }
}

- (void)setColorSpace:(CGColorSpaceRef)arg1 {
    if (arg1) {
        NSColorSpace *cs = [[NSColorSpace alloc] initWithCGColorSpace:arg1];
        if (cs) _nsWindow.colorSpace = cs;
    }
}

- (CGRect)convertRectFromGlobal:(CGRect)arg1 {
    // Global CGS top-left -> window layer bottom-left
    CGRect wf = [self frame];
    CGFloat localX = arg1.origin.x - wf.origin.x;
    CGFloat localY = wf.size.height - ((arg1.origin.y - wf.origin.y) + arg1.size.height);
    return CGRectMake(localX, localY, arg1.size.width, arg1.size.height);
}

- (CGPoint)convertPointFromGlobal:(CGPoint)arg1 {
    CGRect wf = [self frame];
    return CGPointMake(arg1.x - wf.origin.x,
                       wf.size.height - (arg1.y - wf.origin.y));
}

- (CGPoint)convertPointToGlobal:(CGPoint)arg1 {
    CGRect wf = [self frame];
    return CGPointMake(wf.origin.x + arg1.x,
                       wf.origin.y + (wf.size.height - arg1.y));
}

- (CGRect)convertRectToGlobal:(CGRect)arg1 {
    CGRect wf = [self frame];
    CGFloat globalX = wf.origin.x + arg1.origin.x;
    CGFloat globalY = wf.origin.y + (wf.size.height - (arg1.origin.y + arg1.size.height));
    return CGRectMake(globalX, globalY, arg1.size.width, arg1.size.height);
}

- (void)updateResolutionForScaleFactor:(float)arg1 with:(void *)arg2 {
    if (arg1 > 0.0f) {
        _scaleFactorValue = arg1;
        _rootLayer.contentsScale = arg1;
    }
}

- (CGEventRef)_createSyntheticCGEventFromNSEvent:(NSEvent *)nsEvent {
    NSEventType t = nsEvent.type;
    NSPoint winPt = nsEvent.locationInWindow;
    CGPoint globalPt = [self convertPointToGlobal:CGPointMake(winPt.x, winPt.y)];

    CGEventType cgType = kCGEventNull;
    CGMouseButton button = kCGMouseButtonLeft;
    switch (t) {
        case NSEventTypeLeftMouseDown:     cgType = kCGEventLeftMouseDown;     button = kCGMouseButtonLeft;  break;
        case NSEventTypeLeftMouseUp:       cgType = kCGEventLeftMouseUp;       button = kCGMouseButtonLeft;  break;
        case NSEventTypeLeftMouseDragged:  cgType = kCGEventLeftMouseDragged;  button = kCGMouseButtonLeft;  break;
        case NSEventTypeRightMouseDown:    cgType = kCGEventRightMouseDown;    button = kCGMouseButtonRight; break;
        case NSEventTypeRightMouseUp:      cgType = kCGEventRightMouseUp;      button = kCGMouseButtonRight; break;
        case NSEventTypeRightMouseDragged: cgType = kCGEventRightMouseDragged; button = kCGMouseButtonRight; break;
        case NSEventTypeMouseMoved:        cgType = kCGEventMouseMoved;        button = kCGMouseButtonLeft;  break;
        case NSEventTypeScrollWheel: {
            CGScrollEventUnit unit = nsEvent.hasPreciseScrollingDeltas ? kCGScrollEventUnitPixel : kCGScrollEventUnitLine;
            CGEventRef scrollEv = CGEventCreateScrollWheelEvent2(NULL,
                                                                 unit,
                                                                 2,
                                                                 (int32_t)llround(nsEvent.scrollingDeltaY),
                                                                 (int32_t)llround(nsEvent.scrollingDeltaX),
                                                                 0);
            if (scrollEv) {
                CGEventSetLocation(scrollEv, globalPt);
                CGEventSetFlags(scrollEv, (CGEventFlags)nsEvent.modifierFlags);
                if (nsEvent.hasPreciseScrollingDeltas) {
                    // Populate exact 16.16 fixed-point deltas so ECEvent::deltaX * 2.0 matches
                    // scrollingDeltaX 1:1 without integer quantization or 1/10th pixel scaling.
                    CGEventSetIntegerValueField(scrollEv, kCGScrollWheelEventFixedPtDeltaAxis1,
                                                (int64_t)llround(nsEvent.scrollingDeltaY * 0.5 * 65536.0));
                    CGEventSetIntegerValueField(scrollEv, kCGScrollWheelEventFixedPtDeltaAxis2,
                                                (int64_t)llround(nsEvent.scrollingDeltaX * 0.5 * 65536.0));
                }
                CGEventSetIntegerValueField(scrollEv, kCGScrollWheelEventScrollPhase, (int64_t)nsEvent.phase);
                CGEventSetIntegerValueField(scrollEv, kCGScrollWheelEventMomentumPhase, (int64_t)nsEvent.momentumPhase);
                if (nsEvent.timestamp > 0.0) {
                    CGEventSetTimestamp(scrollEv, (uint64_t)(nsEvent.timestamp * 1e9));
                }
            }
            return scrollEv;
        }
        default:
            return NULL;
    }

    CGEventRef mouseEv = CGEventCreateMouseEvent(NULL, cgType, globalPt, button);
    if (mouseEv) {
        CGEventSetFlags(mouseEv, (CGEventFlags)nsEvent.modifierFlags);
        if (t == NSEventTypeLeftMouseDown || t == NSEventTypeLeftMouseUp ||
            t == NSEventTypeRightMouseDown || t == NSEventTypeRightMouseUp) {
            CGEventSetIntegerValueField(mouseEv, kCGMouseEventClickState, MAX(1, (int64_t)nsEvent.clickCount));
        }
        if (nsEvent.timestamp > 0.0) {
            CGEventSetTimestamp(mouseEv, (uint64_t)(nsEvent.timestamp * 1e9));
        }
    }
    return mouseEv;
}

- (BOOL)_startExternalDockDragNowWithURL:(NSURL *)url deletable:(BOOL)deletable event:(NSEvent *)dragEvent {
    if (_isDragOverlay || !url || !url.isFileURL || !_hostView) return NO;
    if (_activeExternalDragSession != nil) return YES;
    if (!dragEvent || dragEvent.window != _nsWindow) return NO;

    NSPasteboardItem *pbItem = [[NSPasteboardItem alloc] init];
    [pbItem setString:url.absoluteString forType:NSPasteboardTypeFileURL];
    NSDraggingItem *dragItem = [[NSDraggingItem alloc] initWithPasteboardWriter:pbItem];
    // Our authentic Dock ECSBItemLayer is already floating at level 500 in _dragWindow,
    // so keep the AppKit drag image empty (nil) to avoid drawing a duplicate icon.
    [dragItem setDraggingFrame:NSMakeRect(0.0, 0.0, 1.0, 1.0) contents:nil];

    _externalDragDeletable = deletable;
    _lastExternalDragOperation = NSDragOperationNone;

    NSDraggingSession *session = [_hostView beginDraggingSessionWithItems:@[dragItem]
                                                                    event:dragEvent
                                                                   source:_hostView];
    if (!session) return NO;
    session.draggingFormation = NSDraggingFormationNone;
    session.animatesToStartingPositionsOnCancelOrFail = NO;
    _activeExternalDragSession = session;
    return YES;
}

- (BOOL)beginExternalDockDragForURL:(NSURL *)url deletable:(BOOL)deletable {
    if (_isDragOverlay || !url || !url.isFileURL || !_hostView) return NO;
    if (_activeExternalDragSession != nil) return YES;
    NSEvent *dragEvent = _lastMouseEvent;
    if (!dragEvent || dragEvent.window != _nsWindow) return NO;
    if (_inEventDispatch) {
        // Defer until the current ECModalEventController dispatch finishes (same NSEvent & turn)
        // so NSDraggingSession never re-enters ECSBDragCapture::leftMouseDragged:.
        _pendingExternalDragURL = url;
        _pendingExternalDragDeletable = deletable;
        return YES;
    }
    return [self _startExternalDockDragNowWithURL:url deletable:deletable event:dragEvent];
}

- (BOOL)isExternalDockDragActive {
    return (_activeExternalDragSession != nil || _pendingExternalDragURL != nil);
}

- (NSDragOperation)lastExternalDockDragOperation {
    return _lastExternalDragOperation;
}

- (void)resetExternalDockDragState {
    _externalDragDeletable = NO;
    _lastExternalDragOperation = NSDragOperationNone;
    _pendingExternalDragURL = nil;
    _pendingExternalDragDeletable = NO;
    if (!_activeExternalDragSession) {
        _lastMouseEvent = nil;
    }
}

- (BOOL)_isExternalDockDragDeletable {
    return _externalDragDeletable;
}

- (void)_dispatchSyntheticMouseType:(CGEventType)cgType globalPoint:(CGPoint)globalPt {
    Springboard *sb = gActiveSpringboard;
    if (!sb || ![sb visible]) return;

    CGEventRef cgEv = CGEventCreateMouseEvent(NULL, cgType, globalPt, kCGMouseButtonLeft);
    if (!cgEv) return;
    CGEventSetFlags(cgEv, CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState));
    CGEventSetTimestamp(cgEv, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));

    CGPoint layerPt = [self convertPointFromGlobal:globalPt];
    CALayer *modalLayer = [sb modalEventLayer] ?: _rootLayer;
    CGPoint ptInModal = [_rootLayer convertPoint:layerPt toLayer:modalLayer];
    CALayer *hitLayer = [modalLayer hitTest:ptInModal] ?: modalLayer;

    BOOL prevInDispatch = _inEventDispatch;
    _inEventDispatch = YES;
    ECModalEventController *modal = [ECModalEventController sharedController];
    if (modal && [modal currentHandler] != nil) {
        __autoreleasing id winArr[1] = { self };
        __autoreleasing id layerArr[1] = { modalLayer };
        [modal handleEvent:(__bridge id)cgEv windows:winArr topLayers:layerArr windowCount:1];
    } else {
        ECEvent *ecEvent = [[ECEvent alloc] initWithEvent:(__bridge id)cgEv
                                                 hitLayer:hitLayer
                                                hitWindow:self
                                                  session:nil];
        if (ecEvent) {
            [sb handleEvent:ecEvent];
            [sb modalEventProcessed];
            [ecEvent invalidate];
        }
    }
    _inEventDispatch = prevInDispatch;
    CFRelease(cgEv);
}

- (void)_handleExternalDockDragMoved {
    if (!_activeExternalDragSession) return;
    CGPoint cgsPt = LPCurrentMouseLocationCGS();
    if (_inEventDispatch) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_activeExternalDragSession) {
                [self _dispatchSyntheticMouseType:kCGEventLeftMouseDragged globalPoint:cgsPt];
            }
        });
        return;
    }
    [self _dispatchSyntheticMouseType:kCGEventLeftMouseDragged globalPoint:cgsPt];
}

- (void)_handleExternalDockDragEndedWithOperation:(NSDragOperation)operation {
    _activeExternalDragSession = nil;
    _lastMouseEvent = nil;
    _lastExternalDragOperation = operation;
    CGPoint cgsPt = LPCurrentMouseLocationCGS();
    if (_inEventDispatch) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self _dispatchSyntheticMouseType:kCGEventLeftMouseUp globalPoint:cgsPt];
        });
        return;
    }
    [self _dispatchSyntheticMouseType:kCGEventLeftMouseUp globalPoint:cgsPt];
}

- (void)_dispatchAppKitEvent:(NSEvent *)nsEvent {
    if (!nsEvent || nsEvent == _lastDispatchedEvent) return;
    _lastDispatchedEvent = nsEvent;

    NSEventType evType = nsEvent.type;
    if (_activeExternalDragSession != nil &&
        (evType == NSEventTypeLeftMouseDragged || evType == NSEventTypeLeftMouseUp)) {
        // Active NSDraggingSession drives drag moves and completion via NSDraggingSource callbacks.
        return;
    }
    if (evType == NSEventTypeLeftMouseDown || evType == NSEventTypeLeftMouseDragged) {
        _lastMouseEvent = nsEvent;
    } else if (evType == NSEventTypeLeftMouseUp) {
        _lastMouseEvent = nil;
    }

    Springboard *sb = gActiveSpringboard;
    if (!sb || ![sb visible]) return;

    CGEventRef cgEv = [nsEvent CGEvent];
    CGEventRef syntheticEv = NULL;
    if (!cgEv) {
        // Touch-emulated AppKit mouse/scroll events (ProLED XDR / Sidecar) have no backing HID CGEvent;
        // synthesize a matching CGEvent so Dock's ECModalEventController handles them identically.
        syntheticEv = [self _createSyntheticCGEventFromNSEvent:nsEvent];
        cgEv = syntheticEv;
    }
    if (!cgEv) return;

    // Hit-test into Springboard's modalEventLayer / rootLayer using window-local coordinates (bottom-left)
    NSPoint winPt = nsEvent.locationInWindow;
    CGPoint layerPt = CGPointMake(winPt.x, winPt.y);

    CALayer *modalLayer = [sb modalEventLayer] ?: _rootLayer;
    CGPoint ptInModal = [_rootLayer convertPoint:layerPt toLayer:modalLayer];
    CALayer *hitLayer = [modalLayer hitTest:ptInModal] ?: modalLayer;

    BOOL prevInDispatch = _inEventDispatch;
    _inEventDispatch = YES;

    // Route directly through Dock's real ECModalEventController pipeline!
    ECModalEventController *modal = [ECModalEventController sharedController];
    if (modal && [modal currentHandler] != nil) {
        __autoreleasing id winArr[1] = { self };
        __autoreleasing id layerArr[1] = { modalLayer };
        [modal handleEvent:(__bridge id)cgEv windows:winArr topLayers:layerArr windowCount:1];
    } else {
        ECEvent *ecEvent = [[ECEvent alloc] initWithEvent:(__bridge id)cgEv
                                                 hitLayer:hitLayer
                                                hitWindow:self
                                                  session:nil];
        if (ecEvent) {
            [sb handleEvent:ecEvent];
            [sb modalEventProcessed];
            [ecEvent invalidate];
        }
    }
    _inEventDispatch = prevInDispatch;
    if (syntheticEv) CFRelease(syntheticEv);

    if (!prevInDispatch && _pendingExternalDragURL != nil) {
        NSURL *pendingURL = _pendingExternalDragURL;
        BOOL pendingDeletable = _pendingExternalDragDeletable;
        _pendingExternalDragURL = nil;
        _pendingExternalDragDeletable = NO;
        [self _startExternalDockDragNowWithURL:pendingURL deletable:pendingDeletable event:nsEvent];
    }
}

@end
