/*
 * Based on static decompilation of macOS Tahoe 26.0 beta 3 Dock.app
 * Launchpad, adapted and fixed up by a frontier coding agent.
 * See Bringup/REPRODUCTION.md and Bringup/SUBAGENT_BATCHES.md
 * to reproduce this pipeline with your favorite agent.
 */

#import "LPAccessibilitySheetController.h"
#import <ApplicationServices/ApplicationServices.h>
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

NSString * const LPAccessSettingsURL = @"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility";
static NSString * const LPAccessLinkScheme = @"lp-shortcut-access";

NSString *LPLocalized(NSString *key, NSString *fallback) {
    NSString *val = [[NSBundle mainBundle] localizedStringForKey:key value:fallback table:@"LaunchpadRevived"];
    if (!val || [val isEqualToString:key]) return fallback;
    return val;
}

LPAccessKind LPAccessCurrentKind(void) {
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    if (v.majorVersion < 27) return LPAccessKindAccessibility;
    if (v.majorVersion == 27 && v.minorVersion < 3) return LPAccessKindDeviceControl;
    return LPAccessKindProtectionOverride;
}

static NSAttributedString *LPInlineImage(NSImage *image, NSSize size, NSFont *font) {
    if (!image) return [NSAttributedString new];
    NSTextAttachment *attachment = [NSTextAttachment new];
    attachment.image = image;
    attachment.bounds = NSMakeRect(0, round((font.capHeight - size.height) / 2.0), size.width, size.height);
    return [NSAttributedString attributedStringWithAttachment:attachment];
}

static NSAttributedString *LPInlineSymbol(NSString *name, CGFloat pointSize, NSFontWeight weight, NSColor *color, NSFont *font) {
    NSImage *symbol = [[NSImage imageWithSystemSymbolName:name accessibilityDescription:nil]
                       imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:pointSize weight:weight]];
    if (!symbol) return [NSAttributedString new];
    NSImage *tinted = [NSImage imageWithSize:symbol.size flipped:NO drawingHandler:^BOOL(NSRect rect) {
        [symbol drawInRect:rect];
        [color set];
        NSRectFillUsingOperation(rect, NSCompositingOperationSourceIn);
        return YES;
    }];
    return LPInlineImage(tinted, symbol.size, font);
}

static NSAttributedString *LPAccessArrow(NSFont *font) {
    return LPInlineSymbol(@"arrow.up.right", font.pointSize - 2.0, NSFontWeightSemibold, NSColor.controlAccentColor, font);
}

static CGFloat LPPixelAligned(CGFloat value) {
    return round(value * 2.0) / 2.0;
}

// Draws inline in the text view itself rather than as a prerendered image so vector shapes and text stay sharp.
@interface LPInlineDrawingCell : NSTextAttachmentCell
@property NSSize size;
@property CGFloat baselineOffset;
@property (copy) void (^draw)(NSRect rect);
@end

@implementation LPInlineDrawingCell
- (NSSize)cellSize { return self.size; }
- (NSPoint)cellBaselineOffset { return NSMakePoint(0, self.baselineOffset); }
- (BOOL)wantsToTrackMouse { return NO; }
- (void)drawWithFrame:(NSRect)frame inView:(NSView *)view {
    NSRect aligned = [view backingAlignedRect:frame options:NSAlignAllEdgesNearest];
    CGContextRef context = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(context);
    CGContextTranslateCTM(context, NSMinX(aligned), view.isFlipped ? NSMinY(aligned) + self.size.height : NSMinY(aligned));
    if (view.isFlipped) CGContextScaleCTM(context, 1, -1);
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:context flipped:NO];
    if (self.draw) self.draw(NSMakeRect(0, 0, self.size.width, self.size.height));
    [NSGraphicsContext restoreGraphicsState];
    CGContextRestoreGState(context);
}
- (void)drawWithFrame:(NSRect)frame inView:(NSView *)view characterIndex:(NSUInteger)index layoutManager:(NSLayoutManager *)layoutManager {
    (void)index; (void)layoutManager;
    [self drawWithFrame:frame inView:view];
}
@end

static NSAttributedString *LPInlineDrawing(NSSize size, NSString *label, NSFont *font, void (^draw)(NSRect rect)) {
    LPInlineDrawingCell *cell = [LPInlineDrawingCell new];
    cell.size = size;
    cell.baselineOffset = round((font.capHeight - size.height) / 2.0);
    cell.draw = draw;
    cell.accessibilityLabel = label;
    NSTextAttachment *attachment = [NSTextAttachment new];
    attachment.attachmentCell = cell;
    return [NSAttributedString attributedStringWithAttachment:attachment];
}

static NSAttributedString *LPInlineChip(NSImage *icon, NSString *title, NSColor *color, CGFloat fill, CGFloat height,
                                        CGFloat leading, CGFloat gap, CGFloat trailing, CGFloat radius, NSFont *font) {
    NSDictionary *attributes = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: color };
    NSSize textSize = [title sizeWithAttributes:attributes];
    CGFloat iconSide = icon ? 16.0 : 0.0;
    if (!icon) gap = 0.0;
    NSSize size = NSMakeSize(ceil(leading + iconSide + gap + textSize.width + trailing), height);
    return LPInlineDrawing(size, title, font, ^(NSRect rect) {
        [[NSColor.labelColor colorWithAlphaComponent:fill] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] fill];
        if (icon) [icon drawInRect:NSMakeRect(leading, LPPixelAligned((NSHeight(rect) - iconSide) / 2.0), iconSide, iconSide)];
        [title drawAtPoint:NSMakePoint(leading + iconSide + gap, LPPixelAligned((NSHeight(rect) - textSize.height) / 2.0)) withAttributes:attributes];
    });
}

static NSAttributedString *LPInlineSystemButton(NSString *title, BOOL destructive, NSFont *font) {
    return LPInlineChip(nil, title, destructive ? NSColor.systemRedColor : NSColor.labelColor, 0.06, 22, 8, 0, 8, 5, font);
}

// The exact 24pt corner-rounded + button at the bottom-left of a System Settings list.
static NSAttributedString *LPInlineAddButton(NSFont *font) {
    return LPInlineDrawing(NSMakeSize(24, 24), LPLocalized(@"gesture-access.system.add", @"Add"), font, ^(NSRect rect) {
        CGFloat radius = 12.0;
        NSBezierPath *shape = [NSBezierPath bezierPath];
        [shape moveToPoint:NSMakePoint(NSMinX(rect) + radius, NSMinY(rect))];
        [shape lineToPoint:NSMakePoint(NSMaxX(rect), NSMinY(rect))];
        [shape lineToPoint:NSMakePoint(NSMaxX(rect), NSMaxY(rect))];
        [shape lineToPoint:NSMakePoint(NSMinX(rect), NSMaxY(rect))];
        [shape lineToPoint:NSMakePoint(NSMinX(rect), NSMinY(rect) + radius)];
        [shape appendBezierPathWithArcFromPoint:NSMakePoint(NSMinX(rect), NSMinY(rect))
                                        toPoint:NSMakePoint(NSMinX(rect) + radius, NSMinY(rect))
                                         radius:radius];
        [shape closePath];
        [[NSColor.labelColor colorWithAlphaComponent:0.06] setFill];
        [shape fill];
        [[NSColor.labelColor colorWithAlphaComponent:0.1] setFill];
        NSRectFillUsingOperation(NSMakeRect(0, NSMaxY(rect) - 0.5, NSWidth(rect), 0.5), NSCompositingOperationSourceOver);
        CGFloat centerX = 11.75, centerY = 12.25, arm = 10.5, stroke = 1.0;
        [[NSColor.labelColor colorWithAlphaComponent:0.7] setFill];
        NSRectFillUsingOperation(NSMakeRect(centerX - arm / 2.0, centerY - stroke / 2.0, arm, stroke), NSCompositingOperationSourceOver);
        NSRectFillUsingOperation(NSMakeRect(centerX - stroke / 2.0, centerY - arm / 2.0, stroke, arm / 2.0 - stroke / 2.0), NSCompositingOperationSourceOver);
        NSRectFillUsingOperation(NSMakeRect(centerX - stroke / 2.0, centerY + stroke / 2.0, stroke, arm / 2.0 - stroke / 2.0), NSCompositingOperationSourceOver);
    });
}

NSImage *LPAccessListIcon(void) {
    static NSImage *icon;
    if (icon) return icon;
    UTType *type = [UTType typeWithIdentifier:@"com.apple.settings.PrivacySecurity.extension.privacy-autonomous-control"]
        ?: [UTType typeWithIdentifier:@"com.apple.graphic-icon.accessibility"];
    if (type) return icon = [NSWorkspace.sharedWorkspace iconForContentType:type];
    NSURL *settings = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.apple.systempreferences"];
    return icon = settings ? [NSWorkspace.sharedWorkspace iconForFile:settings.path] : [NSImage imageNamed:NSImageNameApplicationIcon];
}

static NSAttributedString *LPAttributedFormat(NSString *format, NSDictionary *attributes, NSArray<NSAttributedString *> *arguments) {
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:format attributes:attributes];
    for (NSUInteger i = 0; i < arguments.count; i++) {
        NSRange token = [text.string rangeOfString:[NSString stringWithFormat:@"%%%lu$@", (unsigned long)i + 1]];
        if (token.location != NSNotFound) [text replaceCharactersInRange:token withAttributedString:arguments[i]];
    }
    return text;
}

@interface LPInlineLinkText : NSTextView
@end

@implementation LPInlineLinkText {
    id _pressedLink;
}
- (instancetype)initWithText:(NSAttributedString *)text {
    if ((self = [super initWithFrame:NSZeroRect])) {
        self.editable = NO;
        self.selectable = NO;
        self.drawsBackground = NO;
        self.textContainerInset = NSZeroSize;
        self.textContainer.lineFragmentPadding = 0;
        self.verticallyResizable = NO;
        self.horizontallyResizable = NO;
        self.linkTextAttributes = @{ NSForegroundColorAttributeName: NSColor.controlAccentColor };
        [self.textStorage setAttributedString:text];
    }
    return self;
}
- (NSSize)intrinsicContentSize {
    [self.layoutManager ensureLayoutForTextContainer:self.textContainer];
    return NSMakeSize(NSViewNoIntrinsicMetric, ceil([self.layoutManager usedRectForTextContainer:self.textContainer].size.height));
}
- (void)setFrameSize:(NSSize)size {
    BOOL widthChanged = size.width != NSWidth(self.frame);
    [super setFrameSize:size];
    if (widthChanged) [self invalidateIntrinsicContentSize];
    [self.window invalidateCursorRectsForView:self];
}
- (id)linkAtPoint:(NSPoint)point index:(NSUInteger *)index {
    NSLayoutManager *layout = self.layoutManager;
    NSUInteger glyph = [layout glyphIndexForPoint:point inTextContainer:self.textContainer fractionOfDistanceThroughGlyph:NULL];
    if (glyph >= layout.numberOfGlyphs ||
        !NSPointInRect(point, [layout boundingRectForGlyphRange:NSMakeRange(glyph, 1) inTextContainer:self.textContainer])) {
        return nil;
    }
    NSUInteger character = [layout characterIndexForGlyphAtIndex:glyph];
    if (index) *index = character;
    return [self.textStorage attribute:NSLinkAttributeName atIndex:character effectiveRange:NULL];
}
- (void)mouseDown:(NSEvent *)event {
    _pressedLink = [self linkAtPoint:[self convertPoint:event.locationInWindow fromView:nil] index:NULL];
}
- (void)mouseUp:(NSEvent *)event {
    NSUInteger index = 0;
    id link = [self linkAtPoint:[self convertPoint:event.locationInWindow fromView:nil] index:&index];
    BOOL same = link && [link isEqual:_pressedLink];
    _pressedLink = nil;
    if (!same) return;
    id<NSTextViewDelegate> delegate = self.delegate;
    if ([delegate respondsToSelector:@selector(textView:clickedOnLink:atIndex:)] &&
        [delegate textView:self clickedOnLink:link atIndex:index]) {
        return;
    }
    if ([link isKindOfClass:NSURL.class]) [NSWorkspace.sharedWorkspace openURL:link];
}
- (void)resetCursorRects {
    NSLayoutManager *layout = self.layoutManager;
    [self.textStorage enumerateAttribute:NSLinkAttributeName
                                 inRange:NSMakeRange(0, self.textStorage.length)
                                 options:0
                              usingBlock:^(id link, NSRange range, BOOL *stop) {
        (void)stop;
        if (!link) return;
        NSRange glyphs = [layout glyphRangeForCharacterRange:range actualCharacterRange:NULL];
        [layout enumerateEnclosingRectsForGlyphRange:glyphs
                            withinSelectedGlyphRange:NSMakeRange(NSNotFound, 0)
                                     inTextContainer:self.textContainer
                                          usingBlock:^(NSRect rect, BOOL *innerStop) {
            (void)innerStop;
            [self addCursorRect:rect cursor:NSCursor.pointingHandCursor];
        }];
    }];
}
@end

@interface LPAccordionClip : NSView
@property NSLayoutConstraint *height;
@end

@implementation LPAccordionClip
- (BOOL)isFlipped { return YES; }
@end

@implementation LPAccessibilitySheetController {
    NSMutableArray<NSButton *> *_questions;
    NSMutableArray<LPAccordionClip *> *_answers;
    NSArray<NSString *> *_questionTitles;
    NSMutableArray<NSNumber *> *_answerHeights;
    CGFloat _closedHeight;
    NSPopover *_help;
    NSInteger _openIndex;
}

static const CGFloat LPSheetWidth = 520.0;
static const CGFloat LPSheetInset = 24.0;
static const CGFloat LPAnswerIndent = 22.0;
static const CGFloat LPHelpWidth = 400.0;
static const CGFloat LPHelpInset = 16.0;

- (instancetype)init {
    return [self initWithFeature:LPAccessFeatureTrackpadPinch];
}

- (instancetype)initWithFeature:(LPAccessFeature)feature {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, LPSheetWidth, 400)
                                                   styleMask:NSWindowStyleMaskTitled
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
    if (!(self = [super initWithWindow:window])) return nil;
    window.title = @"";
    window.titleVisibility = NSWindowTitleHidden;
    window.releasedWhenClosed = NO;
    _openIndex = -1;

    CGFloat contentWidth = LPSheetWidth - 2.0 * LPSheetInset;
    NSFont *bodyFont = [NSFont systemFontOfSize:13.0];

    BOOL isF4 = (feature == LPAccessFeatureF4Key);
    BOOL isFourFingerSwipeBlock = (feature == LPAccessFeatureFourFingerSwipeBlock);
    NSString *titleString = isF4
        ? LPLocalized(@"gesture-access.f4.title", @"Use the F4 key with Launchpad")
        : (isFourFingerSwipeBlock
            ? LPLocalized(@"gesture-access.four-finger-swipe.title", @"Block four-finger system swipes while Launchpad is open")
            : LPLocalized(@"gesture-access.pinch.title", @"Use trackpad gestures with Launchpad"));

    NSString *subtitle = nil;
    switch (LPAccessCurrentKind()) {
        case LPAccessKindAccessibility:
            subtitle = isF4
                ? LPLocalized(@"gesture-access.f4.subtitle.accessibility",
                              @"Enable Accessibility access for Launchpad to open Launchpad with the F4 key.")
                : (isFourFingerSwipeBlock
                    ? LPLocalized(@"gesture-access.four-finger-swipe.subtitle.accessibility",
                                  @"Enable Accessibility access so Launchpad can block four-finger Mission Control, App Exposé, and Space-switching swipes while it is open.")
                    : LPLocalized(@"gesture-access.pinch.subtitle.accessibility",
                                  @"Enable Accessibility access for Launchpad to use five-finger trackpad pinch gestures without conflicting with system gestures."));
            break;
        case LPAccessKindDeviceControl:
            subtitle = isF4
                ? LPLocalized(@"gesture-access.f4.subtitle.device-control",
                              @"Enable Device Control and Data Access for Launchpad to open Launchpad with the F4 key.")
                : (isFourFingerSwipeBlock
                    ? LPLocalized(@"gesture-access.four-finger-swipe.subtitle.device-control",
                                  @"Enable Device Control and Data Access so Launchpad can block four-finger Mission Control, App Exposé, and Space-switching swipes while it is open.")
                    : LPLocalized(@"gesture-access.pinch.subtitle.device-control",
                                  @"Enable Device Control and Data Access for Launchpad to use five-finger trackpad pinch gestures without conflicting with system gestures."));
            break;
        case LPAccessKindProtectionOverride:
            subtitle = isF4
                ? LPLocalized(@"gesture-access.f4.subtitle.protection-override",
                              @"Add Launchpad to System & App Protection Override to open Launchpad with the F4 key.")
                : (isFourFingerSwipeBlock
                    ? LPLocalized(@"gesture-access.four-finger-swipe.subtitle.protection-override",
                                  @"Add Launchpad to System & App Protection Override so it can block four-finger Mission Control, App Exposé, and Space-switching swipes while it is open.")
                    : LPLocalized(@"gesture-access.pinch.subtitle.protection-override",
                                  @"Add Launchpad to System & App Protection Override to use five-finger trackpad pinch gestures without conflicting with system gestures."));
            break;
    }

    LPInlineLinkText *setup = [[LPInlineLinkText alloc] initWithText:[self setupStepsWithFont:[NSFont systemFontOfSize:NSFont.systemFontSize]]];
    setup.delegate = self;
    [setup setFrameSize:NSMakeSize(contentWidth, 0)];
    setup.linkTextAttributes = @{ NSCursorAttributeName: NSCursor.pointingHandCursor };
    [setup.widthAnchor constraintEqualToConstant:contentWidth].active = YES;

    NSImageView *icon = [NSImageView imageViewWithImage:LPAccessListIcon()];
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    [icon.widthAnchor constraintEqualToConstant:56.0].active = YES;
    [icon.heightAnchor constraintEqualToConstant:56.0].active = YES;

    CGFloat textWidth = contentWidth - 56.0 - 14.0;
    NSTextField *title = [self label:titleString
                                font:[NSFont systemFontOfSize:17.0 weight:NSFontWeightBold]
                               color:NSColor.labelColor
                               width:textWidth];
    NSTextField *summary = [self label:subtitle font:bodyFont color:NSColor.secondaryLabelColor width:textWidth];
    NSStackView *titles = [NSStackView stackViewWithViews:@[title, summary]];
    titles.orientation = NSUserInterfaceLayoutOrientationVertical;
    titles.alignment = NSLayoutAttributeLeading;
    titles.spacing = 4.0;

    NSStackView *header = [NSStackView stackViewWithViews:@[icon, titles]];
    header.alignment = NSLayoutAttributeTop;
    header.spacing = 14.0;

    NSStackView *body = [NSStackView stackViewWithViews:@[header, setup]];
    body.orientation = NSUserInterfaceLayoutOrientationVertical;
    body.alignment = NSLayoutAttributeLeading;
    body.spacing = 18.0;
    body.edgeInsets = NSEdgeInsetsMake(LPSheetInset, LPSheetInset, 18.0, LPSheetInset);

    NSBox *line = [NSBox new];
    line.boxType = NSBoxSeparator;

    BOOL showHelpButton = (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27);

    NSButton *cancel = [NSButton buttonWithTitle:LPLocalized(@"common.cancel", @"Cancel") target:self action:@selector(dismiss:)];
    cancel.keyEquivalent = @"\e";
    cancel.bezelStyle = NSBezelStyleRounded;
    [cancel.widthAnchor constraintGreaterThanOrEqualToConstant:80.0].active = YES;

    NSView *footer = [NSView new];
    cancel.translatesAutoresizingMaskIntoConstraints = NO;
    [footer addSubview:cancel];
    NSMutableArray<NSLayoutConstraint *> *footerConstraints = [NSMutableArray arrayWithArray:@[
        [footer.heightAnchor constraintEqualToConstant:52.0],
        [cancel.trailingAnchor constraintEqualToAnchor:footer.trailingAnchor constant:-LPSheetInset],
        [cancel.centerYAnchor constraintEqualToAnchor:footer.centerYAnchor],
    ]];
    if (showHelpButton) {
        NSButton *help = [NSButton buttonWithTitle:@"" target:self action:@selector(showHelp:)];
        help.bezelStyle = NSBezelStyleHelpButton;
        help.accessibilityLabel = LPLocalized(@"gesture-access.help", @"Questions about this permission");
        help.translatesAutoresizingMaskIntoConstraints = NO;
        [footer addSubview:help];
        [footerConstraints addObjectsFromArray:@[
            [help.leadingAnchor constraintEqualToAnchor:footer.leadingAnchor constant:LPSheetInset],
            [help.centerYAnchor constraintEqualToAnchor:footer.centerYAnchor],
        ]];
    }
    [NSLayoutConstraint activateConstraints:footerConstraints];

    NSStackView *root = [NSStackView stackViewWithViews:@[body, line, footer]];
    root.orientation = NSUserInterfaceLayoutOrientationVertical;
    root.alignment = NSLayoutAttributeLeading;
    root.spacing = 0.0;
    for (NSView *view in @[body, line, footer]) {
        [view.widthAnchor constraintEqualToConstant:LPSheetWidth].active = YES;
    }

    window.contentView = root;
    [root layoutSubtreeIfNeeded];
    [window setContentSize:NSMakeSize(LPSheetWidth, ceil(root.fittingSize.height))];
    return self;
}

- (void)showHelp:(NSButton *)sender {
    if (_help.shown) {
        [_help close];
        return;
    }
    if (!_help) _help = [self helpPopover];
    [self showAnswer:0 animated:NO];
    [_help showRelativeToRect:sender.bounds ofView:sender preferredEdge:NSRectEdgeMaxX];
}

- (NSPopover *)helpPopover {
    NSFont *bodyFont = [NSFont systemFontOfSize:13.0];
    CGFloat contentWidth = LPHelpWidth - 2.0 * LPHelpInset;
    CGFloat answerWidth = contentWidth - LPAnswerIndent;

    NSMutableArray<NSArray *> *sections = [NSMutableArray array];
    [sections addObject:@[
        LPLocalized(@"gesture-access.question.granular", @"Why isn’t this more granular?"),
        LPLocalized(@"gesture-access.answer.granular",
                    @"macOS may ask you to confirm a broad set of permissions that Launchpad Revived never uses. We know this is not ideal, but macOS does not provide a more granular permission for intercepting trackpad pinch gestures.")
    ]];
    [sections addObject:@[
        LPLocalized(@"gesture-access.question.safe", @"Is Launchpad Revived safe?"),
        LPLocalized(@"gesture-access.answer.safe",
                    @"Launchpad Revived is open source, and you can ask your favorite coding agent to inspect its source code to confirm it’s safe."),
        LPLocalized(@"gesture-access.view-source-code", @"View Source Code")
    ]];
    [sections addObject:@[
        LPLocalized(@"gesture-access.question.without", @"Can I use Launchpad Revived without it?"),
        LPLocalized(@"gesture-access.answer.without",
                    @"Yes, you can. Clicking the menu bar icon, hot corners, and your custom hotkey still work, but five-finger trackpad pinch needs this permission to prevent macOS from triggering Show Desktop or Apps at the same time.")
    ]];

    _questions = [NSMutableArray array];
    _answers = [NSMutableArray array];
    _answerHeights = [NSMutableArray array];
    NSMutableArray<NSString *> *questionTitles = [NSMutableArray array];

    NSStackView *accordion = [NSStackView new];
    accordion.orientation = NSUserInterfaceLayoutOrientationVertical;
    accordion.alignment = NSLayoutAttributeLeading;
    accordion.spacing = 0.0;

    for (NSUInteger i = 0; i < sections.count; i++) {
        NSArray *section = sections[i];
        [questionTitles addObject:section[0]];

        NSButton *question = [NSButton buttonWithTitle:section[0] target:self action:@selector(toggleQuestion:)];
        question.bordered = NO;
        [question setButtonType:NSButtonTypeMomentaryChange];
        question.alignment = NSTextAlignmentLeft;
        question.tag = (NSInteger)i;
        question.attributedTitle = [self question:section[0] open:NO];
        [question.widthAnchor constraintEqualToConstant:contentWidth].active = YES;
        [question.heightAnchor constraintEqualToConstant:32.0].active = YES;

        NSView *body = [self label:section[1] font:bodyFont color:NSColor.secondaryLabelColor width:answerWidth];
        NSMutableArray<NSView *> *parts = [NSMutableArray arrayWithObject:body];
        if (section.count > 2) {
            NSMutableAttributedString *link = [[NSMutableAttributedString alloc]
                                               initWithString:[section[2] stringByAppendingString:@"\u2009"]
                                               attributes:@{ NSFontAttributeName: bodyFont }];
            [link appendAttributedString:LPAccessArrow(bodyFont)];
            [link addAttribute:NSLinkAttributeName
                         value:[NSURL URLWithString:@"https://github.com/nfzerox/LaunchpadRevived"]
                         range:NSMakeRange(0, link.length)];
            LPInlineLinkText *source = [[LPInlineLinkText alloc] initWithText:link];
            [source setFrameSize:NSMakeSize(answerWidth, 0)];
            [source.widthAnchor constraintEqualToConstant:answerWidth].active = YES;
            [parts addObject:source];
        }

        NSStackView *content = [NSStackView stackViewWithViews:parts];
        content.orientation = NSUserInterfaceLayoutOrientationVertical;
        content.alignment = NSLayoutAttributeLeading;
        content.spacing = 6.0;
        content.translatesAutoresizingMaskIntoConstraints = NO;

        LPAccordionClip *answer = [LPAccordionClip new];
        answer.wantsLayer = YES;
        answer.layer.masksToBounds = YES;
        [answer addSubview:content];
        [NSLayoutConstraint activateConstraints:@[
            [content.topAnchor constraintEqualToAnchor:answer.topAnchor],
            [content.leadingAnchor constraintEqualToAnchor:answer.leadingAnchor constant:LPAnswerIndent],
            [answer.widthAnchor constraintEqualToConstant:contentWidth],
        ]];
        answer.height = [answer.heightAnchor constraintEqualToConstant:0];
        answer.height.active = YES;

        [_answerHeights addObject:@(ceil(content.fittingSize.height) + 10.0)];
        [accordion addArrangedSubview:question];
        [accordion addArrangedSubview:answer];
        [_questions addObject:question];
        [_answers addObject:answer];
    }
    _questionTitles = questionTitles;

    accordion.edgeInsets = NSEdgeInsetsMake(8, LPHelpInset, 8, LPHelpInset);
    LPAccordionClip *container = [LPAccordionClip new];
    accordion.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:accordion];
    [NSLayoutConstraint activateConstraints:@[
        [accordion.topAnchor constraintEqualToAnchor:container.topAnchor],
        [accordion.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [accordion.widthAnchor constraintEqualToConstant:LPHelpWidth],
    ]];
    [accordion layoutSubtreeIfNeeded];

    _closedHeight = ceil(accordion.fittingSize.height);
    CGFloat maxAns = [[_answerHeights valueForKeyPath:@"@max.doubleValue"] doubleValue];
    container.frame = NSMakeRect(0, 0, LPHelpWidth, _closedHeight + maxAns);

    NSViewController *controller = [NSViewController new];
    controller.view = container;
    NSPopover *popover = [NSPopover new];
    popover.behavior = NSPopoverBehaviorTransient;
    popover.animates = YES;
    popover.contentViewController = controller;
    popover.contentSize = container.frame.size;
    return popover;
}

- (NSTextField *)label:(NSString *)text font:(NSFont *)font color:(NSColor *)color width:(CGFloat)width {
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    paragraph.lineSpacing = 2.0;
    NSTextField *label = [NSTextField wrappingLabelWithString:@""];
    label.selectable = NO;
    label.attributedStringValue = [[NSAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
        NSParagraphStyleAttributeName: paragraph
    }];
    label.preferredMaxLayoutWidth = width;
    [label.widthAnchor constraintEqualToConstant:width].active = YES;
    return label;
}

- (NSAttributedString *)question:(NSString *)text open:(BOOL)open {
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    paragraph.tabStops = @[[[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft location:LPAnswerIndent options:@{}]];
    NSMutableAttributedString *title = [[NSMutableAttributedString alloc] initWithString:open ? @"−" : @"+" attributes:@{
        NSFontAttributeName: [NSFont systemFontOfSize:16.0],
        NSForegroundColorAttributeName: NSColor.labelColor,
        NSBaselineOffsetAttributeName: @(-1)
    }];
    [title appendAttributedString:[[NSAttributedString alloc] initWithString:[@"\t" stringByAppendingString:text] attributes:@{
        NSFontAttributeName: [NSFont systemFontOfSize:13.0 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: NSColor.labelColor
    }]];
    [title addAttribute:NSParagraphStyleAttributeName value:paragraph range:NSMakeRange(0, title.length)];
    return title;
}

- (void)showAnswer:(NSInteger)index animated:(BOOL)animated {
    _openIndex = index;
    for (NSUInteger i = 0; i < _answers.count; i++) {
        _questions[i].attributedTitle = [self question:_questionTitles[i] open:((NSInteger)i == index)];
    }
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = animated ? 0.25 : 0.0;
        context.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        for (NSUInteger i = 0; i < self->_answers.count; i++) {
            NSLayoutConstraint *height = self->_answers[i].height;
            CGFloat value = ((NSInteger)i == index) ? self->_answerHeights[i].doubleValue : 0.0;
            if (animated) height.animator.constant = value;
            else height.constant = value;
        }
    }];
}

- (void)toggleQuestion:(NSButton *)sender {
    if (sender.tag != _openIndex) [self showAnswer:sender.tag animated:YES];
}

- (NSAttributedString *)setupStepsWithFont:(NSFont *)font {
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    paragraph.tabStops = @[[[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft location:28.0 options:@{}]];
    paragraph.headIndent = 28.0;
    paragraph.lineSpacing = 5.0;
    paragraph.paragraphSpacing = 10.0;
    NSDictionary *plain = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: NSColor.labelColor };

    LPAccessKind kind = LPAccessCurrentKind();
    NSString *list = nil;
    switch (kind) {
        case LPAccessKindAccessibility:
            list = LPLocalized(@"gesture-access.step.list.accessibility", @"Accessibility");
            break;
        case LPAccessKindDeviceControl:
            list = LPLocalized(@"gesture-access.step.list.device-control", @"Device Control and Data Access");
            break;
        case LPAccessKindProtectionOverride:
            list = LPLocalized(@"gesture-access.step.list.protection-override", @"System & App Protection Override");
            break;
    }

    NSMutableAttributedString *link = [NSMutableAttributedString new];
    [link appendAttributedString:LPInlineImage(LPAccessListIcon(), NSMakeSize(16, 16), font)];
    [link addAttribute:NSKernAttributeName value:@2 range:NSMakeRange(0, link.length)];
    [link appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"\u2009%@\u2009", list] attributes:plain]];
    [link appendAttributedString:LPAccessArrow(font)];

    NSURL *request = [NSURL URLWithString:[LPAccessLinkScheme stringByAppendingString:@"://request"]];
    [link addAttributes:@{
        NSLinkAttributeName: request,
        NSForegroundColorAttributeName: NSColor.controlAccentColor,
        NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle)
    } range:NSMakeRange(0, link.length)];

    NSAttributedString *(^toSettings)(NSAttributedString *) = ^NSAttributedString *(NSAttributedString *drawing) {
        NSMutableAttributedString *linked = [drawing mutableCopy];
        [linked addAttribute:NSLinkAttributeName value:request range:NSMakeRange(0, linked.length)];
        return linked;
    };

    NSString *appName = NSRunningApplication.currentApplication.localizedName ?: @"Launchpad";
    NSAttributedString *app = LPInlineChip(NSApp.applicationIconImage, appName, NSColor.labelColor, 0.04, 20, 3, 3, 6, 5, font);

    NSMutableArray<NSAttributedString *> *steps = [NSMutableArray array];
    [steps addObject:LPAttributedFormat(LPLocalized(@"gesture-access.step.open", @"Open %1$@"), plain, @[link])];

    if (kind == LPAccessKindProtectionOverride) {
        [steps addObject:LPAttributedFormat(LPLocalized(@"gesture-access.step.add", @"Click %1$@ and choose %2$@"), plain,
                                            @[toSettings(LPInlineAddButton(font)), toSettings(app)])];
        [steps addObject:LPAttributedFormat(LPLocalized(@"gesture-access.step.click", @"Click %1$@"), plain,
                                            @[toSettings(LPInlineSystemButton(LPLocalized(@"gesture-access.system.override-system-protections", @"Override System Protections"), NO, font))])];
        [steps addObject:LPAttributedFormat(LPLocalized(@"gesture-access.step.click-each-section", @"Click %1$@ at the end of each section"), plain,
                                            @[toSettings(LPInlineSystemButton(LPLocalized(@"gesture-access.system.ok", @"OK"), YES, font))])];
        [steps addObject:LPAttributedFormat(LPLocalized(@"gesture-access.step.click", @"Click %1$@"), plain,
                                            @[toSettings(LPInlineSystemButton(LPLocalized(@"gesture-access.system.allow-override", @"Allow System & App Protection Override"), YES, font))])];
    } else {
        [steps addObject:LPAttributedFormat(LPLocalized(@"gesture-access.step.toggle", @"Turn on the switch next to %1$@"), plain,
                                            @[toSettings(app)])];
    }

    NSMutableAttributedString *text = [NSMutableAttributedString new];
    for (NSUInteger i = 0; i < steps.count; i++) {
        if (i) [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:plain]];
        [text appendAttributedString:LPInlineSymbol([NSString stringWithFormat:@"%lu.circle.fill", (unsigned long)i + 1],
                                                    font.pointSize + 4.0, NSFontWeightRegular, NSColor.secondaryLabelColor, font)];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"\t" attributes:plain]];
        [text appendAttributedString:steps[i]];
    }
    [text addAttribute:NSParagraphStyleAttributeName value:paragraph range:NSMakeRange(0, text.length)];
    return text;
}

- (BOOL)textView:(NSTextView *)textView clickedOnLink:(id)link atIndex:(NSUInteger)charIndex {
    (void)charIndex;
    if (![link isKindOfClass:NSURL.class] || ![[link scheme] isEqualToString:LPAccessLinkScheme]) return NO;
    [self requestAccess:textView];
    return YES;
}

- (void)requestAccess:(id)sender {
    (void)sender;
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{ (__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES });
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:LPAccessSettingsURL]];
}

- (void)dismiss:(id)sender {
    (void)sender;
    if (self.window.sheetParent) {
        [self.window.sheetParent endSheet:self.window];
    } else {
        [self.window close];
    }
}

- (void)cancelOperation:(id)sender {
    [self dismiss:sender];
}

@end
