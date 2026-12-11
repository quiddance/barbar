#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import "sensors.h"
#import "desktop.h"
#import "settings.h"
#import "fonts.h"
#import "utilities.h"
#import "popover.h"
#import "thermal.h"

extern void barbar_event(const char *json);

NSNumber *bb_bool(BOOL value) { return value ? @YES : @NO; }

void bb_emit(NSString *name, NSDictionary *data) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:@{@"name":name, @"data":data} options:0 error:nil];
    if (json) barbar_event([[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
}
#define emit bb_emit

static BOOL imageIcon(NSString *icon) { return [icon hasPrefix:@"app:"] || [icon hasPrefix:@"symbol:"]; }

static NSRect centerSpan(NSArray *layout, CGFloat left, CGFloat right, CGFloat notchL, CGFloat notchR, CGFloat width, CGFloat gap, CGFloat midpoint) {
    NSMutableArray<NSValue *> *free = [NSMutableArray new];
    CGFloat leftEnd = MAX(left, MIN(right, notchL)), rightStart = MIN(right, MAX(left, notchR));
    if (leftEnd > left) [free addObject:[NSValue valueWithRect:NSMakeRect(left, 0, leftEnd-left, 1)]];
    if (right > rightStart) [free addObject:[NSValue valueWithRect:NSMakeRect(rightStart, 0, right-rightStart, 1)]];
    for (NSDictionary *entry in layout) {
        NSRect occupied = [entry[@"rect"] rectValue];
        CGFloat start = NSMinX(occupied)-gap, end = NSMaxX(occupied)+gap;
        NSMutableArray *remaining = [NSMutableArray new];
        for (NSValue *value in free) {
            NSRect span = value.rectValue;
            if (end <= NSMinX(span) || start >= NSMaxX(span)) [remaining addObject:value];
            else {
                if (start > NSMinX(span)) [remaining addObject:[NSValue valueWithRect:NSMakeRect(NSMinX(span),0,start-NSMinX(span),1)]];
                if (end < NSMaxX(span)) [remaining addObject:[NSValue valueWithRect:NSMakeRect(end,0,NSMaxX(span)-end,1)]];
            }
        }
        free = remaining;
    }
    NSRect best = NSMakeRect(left,0,0,1);
    CGFloat bestDistance = CGFLOAT_MAX;
    BOOL bestFits = NO;
    for (NSValue *value in free) {
        NSRect span = value.rectValue;
        BOOL fits = span.size.width >= width;
        CGFloat x = MAX(NSMinX(span), MIN(midpoint-width/2, NSMaxX(span)-width));
        CGFloat distance = fabs(x+width/2-midpoint);
        if ((fits && !bestFits) || (fits == bestFits && (fits ? distance < bestDistance : span.size.width > best.size.width))) {
            best = span; bestFits = fits; bestDistance = distance;
        }
    }
    return best;
}

void barbar_image_fit(double sourceWidth, double sourceHeight, double width, double height, double *result) {
    for (int i = 0; i < 4; i++) result[i] = 0;
    if (!isfinite(sourceWidth) || !isfinite(sourceHeight) || !isfinite(width) || !isfinite(height) || sourceWidth <= 0 || sourceHeight <= 0 || width <= 0 || height <= 0) return;
    double scale = MIN(width / sourceWidth, height / sourceHeight);
    result[2] = sourceWidth * scale; result[3] = sourceHeight * scale;
    result[0] = (width - result[2]) / 2; result[1] = (height - result[3]) / 2;
}

static NSRect imageFit(NSImage *image, NSRect bounds) {
    double fit[4];
    barbar_image_fit(image.size.width, image.size.height, bounds.size.width, bounds.size.height, fit);
    return NSMakeRect(bounds.origin.x + fit[0], bounds.origin.y + fit[1], fit[2], fit[3]);
}

static NSColor *color(NSString *hex) {
    if (![hex isKindOfClass:NSString.class] || hex.length < 7) return NSColor.clearColor;
    unsigned long long value = 0;
    [[NSScanner scannerWithString:[hex substringFromIndex:1]] scanHexLongLong:&value];
    if (hex.length == 7) value = (value << 8) | 255;
    return [NSColor colorWithSRGBRed:((value >> 24) & 255) / 255.0
                             green:((value >> 16) & 255) / 255.0
                              blue:((value >> 8) & 255) / 255.0 alpha:(value & 255) / 255.0];
}

static NSDictionary *textAttributes(NSDictionary *style, NSDictionary *bar, NSColor *fallback) {
    NSString *family = [style[@"font"] isKindOfClass:NSString.class] ? style[@"font"] : bar[@"font"];
    CGFloat size = [style[@"size"] isKindOfClass:NSNumber.class] ? [style[@"size"] doubleValue] : [bar[@"font_size"] doubleValue];
    NSColor *fg = [style[@"color"] isKindOfClass:NSString.class] ? color(style[@"color"]) : fallback;
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; cache.countLimit = 256; });
    NSArray *key = @[family, @(size), fg, style[@"align"] ?: @"left"];
    NSDictionary *attributes = [cache objectForKey:key];
    if (attributes) return attributes;
    NSFont *font = bb_font(family, size);
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    paragraph.lineBreakMode = NSLineBreakByTruncatingTail;
    paragraph.alignment = [style[@"align"] isEqual:@"center"] ? NSTextAlignmentCenter : [style[@"align"] isEqual:@"right"] ? NSTextAlignmentRight : NSTextAlignmentLeft;
    attributes = @{NSFontAttributeName:font, NSForegroundColorAttributeName:fg, NSParagraphStyleAttributeName:paragraph};
    [cache setObject:attributes forKey:key];
    return attributes;
}

static NSString *limitedText(NSString *text, NSDictionary *style) {
    NSUInteger maximum = [style[@"max_chars"] unsignedIntegerValue];
    if (!maximum) return text;
    __block NSUInteger count = 0, end = text.length;
    [text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *part, NSRange range, NSRange enclosing, BOOL *stop) {
        if (++count > maximum) { end = range.location; *stop = YES; }
    }];
    return end < text.length ? [[text substringToIndex:end] stringByAppendingString:@"…"] : text;
}

// Nerd Font glyphs can draw beyond their reported character advance.
static CGFloat iconTextWidth(NSString *icon, NSDictionary *style, NSDictionary *bar) {
    if (!icon.length) return 0;
    NSDictionary *attributes=textAttributes(style,bar,NSColor.whiteColor);
    static NSCache *cache; static dispatch_once_t once;
    dispatch_once(&once,^{ cache=[NSCache new]; cache.countLimit=256; });
    NSArray *key=@[icon,attributes[NSFontAttributeName]];
    NSNumber *cached=[cache objectForKey:key]; if (cached) return cached.doubleValue;
    CTLineRef line=CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:icon attributes:attributes]);
    CGRect ink=CTLineGetBoundsWithOptions(line,kCTLineBoundsUseGlyphPathBounds);
    CGFloat edge=CGRectGetMaxX(ink);
    CGFloat width=MAX([icon sizeWithAttributes:attributes].width,isfinite(edge) ? edge : 0); CFRelease(line);
    [cache setObject:@(width) forKey:key]; return width;
}

static CGFloat textScrollOffset(CGFloat overflow, CFTimeInterval elapsed) {
    if (overflow <= 0) return 0;
    const double pause = 1.2, speed = 28;
    double travel = overflow / speed;
    double phase = fmod(MAX(0, elapsed), 2 * (pause + travel));
    return phase < pause + travel ? MIN(overflow, MAX(0, phase - pause) * speed)
        : MAX(0, overflow - MAX(0, phase - 2 * pause - travel) * speed);
}

static void drawText(NSString *text, NSDictionary *style, NSDictionary *bar, NSColor *fg, NSRect rect, CFTimeInterval elapsed) {
    if (rect.size.width <= 0) return;
    BOOL scroll = [style[@"scroll"] boolValue];
    if (!scroll) text = limitedText(text, style);
    NSDictionary *attributes = textAttributes(style, bar, fg);
    NSFont *font = attributes[NSFontAttributeName];
    static NSLayoutManager *layout;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ layout = [NSLayoutManager new]; });
    NSSize size = [text sizeWithAttributes:attributes];
    rect.origin.y = NSMidY(rect) + font.capHeight / 2 - [layout defaultBaselineOffsetForFont:font] + [style[@"y_offset"] doubleValue];
    rect.size.height = size.height;
    CGFloat width = size.width;
    if (scroll && width > rect.size.width && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
        CGFloat offset = textScrollOffset(width - rect.size.width, elapsed);
        BOOL leading = offset > 0, trailing = offset < width - rect.size.width;
        NSMutableDictionary *movingAttributes = [attributes mutableCopy];
        NSMutableParagraphStyle *paragraph = [attributes[NSParagraphStyleAttributeName] mutableCopy];
        paragraph.lineBreakMode = NSLineBreakByClipping; paragraph.alignment = NSTextAlignmentLeft;
        movingAttributes[NSParagraphStyleAttributeName] = paragraph;
        CGFloat ellipsis = ceil([@"…" sizeWithAttributes:movingAttributes].width);
        if (rect.size.width <= 2 * (ellipsis + 2)) {
            [@"…" drawInRect:rect withAttributes:attributes]; return;
        }
        NSRect clip = rect;
        if (leading) { clip.origin.x += ellipsis + 2; clip.size.width -= ellipsis + 2; }
        if (trailing) clip.size.width -= ellipsis + 2;
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(clip);
        NSRect moving = rect; moving.origin.x -= offset; moving.size.width = width + 1;
        [text drawInRect:moving withAttributes:movingAttributes];
        [NSGraphicsContext restoreGraphicsState];
        if (leading) [@"…" drawInRect:NSMakeRect(rect.origin.x, rect.origin.y, ellipsis, rect.size.height) withAttributes:movingAttributes];
        if (trailing) [@"…" drawInRect:NSMakeRect(NSMaxX(rect) - ellipsis, rect.origin.y, ellipsis, rect.size.height) withAttributes:movingAttributes];
    } else [text drawInRect:rect withAttributes:attributes];
}

static NSRect detailRect(NSDictionary *item, NSDictionary *bar, NSRect *label) {
    NSString *text=item[@"detail"] ?: @"";
    CGFloat width=[text sizeWithAttributes:textAttributes(item[@"label_style"],bar,NSColor.whiteColor)].width;
    width=MIN(ceil(width),label->size.width/2);
    NSRect detail=NSMakeRect(NSMaxX(*label)-width,label->origin.y,width,label->size.height);
    label->size.width=MAX(0,label->size.width-width-10);
    return detail;
}

static void itemBackground(NSDictionary *item, NSRect rect, NSColor *fill) {
    CGFloat radius = [item[@"corner_radius"] doubleValue];
    [fill setFill];
    [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] fill];
    CGFloat width = [item[@"border_width"] doubleValue];
    width = MIN(width, MIN(rect.size.width, rect.size.height) / 2);
    if (width > 0) {
        [color(item[@"border_color"]) setStroke];
        NSBezierPath *border = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rect, width / 2, width / 2) xRadius:radius yRadius:radius];
        border.lineWidth = width; [border stroke];
    }
}

static NSMutableDictionary *resolvedItem(NSDictionary *item, NSDictionary *bar) {
    NSMutableDictionary *result = [item mutableCopy];
    NSString *foreground = [item[@"highlight"] boolValue] ? item[@"highlight_color"] : [item[@"color"] isKindOfClass:NSString.class] ? item[@"color"] : bar[@"foreground"];
    if (![result[@"color"] isKindOfClass:NSString.class]) result[@"color"] = foreground;
    if (![result[@"background"] isKindOfClass:NSString.class]) result[@"background"] = @"#00000000";
    for (NSString *name in @[@"icon_style", @"label_style", @"graph"]) {
        NSMutableDictionary *style = [item[name] mutableCopy];
        if (![style[@"color"] isKindOfClass:NSString.class]) style[@"color"] = foreground;
        if ([name isEqual:@"graph"]) { if (![style[@"fill_color"] isKindOfClass:NSString.class]) style[@"fill_color"] = @"#00000000"; }
        else if (![style[@"size"] isKindOfClass:NSNumber.class]) style[@"size"] = bar[@"font_size"];
        result[name] = style;
    }
    return result;
}

static id interpolate(id from, id to, double progress) {
    if ([to isKindOfClass:NSDictionary.class] && [from isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *result = [to mutableCopy];
        for (NSString *key in to) result[key] = interpolate(from[key], to[key], progress);
        return result;
    }
    if ([to isKindOfClass:NSNumber.class] && [from isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)to) != CFBooleanGetTypeID()) return @([from doubleValue] + ([to doubleValue] - [from doubleValue]) * progress);
    if ([to isKindOfClass:NSString.class] && [from isKindOfClass:NSString.class] && [to hasPrefix:@"#"] && [from hasPrefix:@"#"]) {
        NSColor *mixed = [color(from) blendedColorWithFraction:progress ofColor:color(to)];
        return [NSString stringWithFormat:@"#%02x%02x%02x%02x", (int)round(mixed.redComponent * 255), (int)round(mixed.greenComponent * 255), (int)round(mixed.blueComponent * 255), (int)round(mixed.alphaComponent * 255)];
    }
    return to ?: NSNull.null;
}

static double ease(double progress, NSString *easing) {
    if ([easing isEqual:@"ease_in"]) return progress * progress;
    if ([easing isEqual:@"ease_out"]) return 1 - (1 - progress) * (1 - progress);
    if ([easing isEqual:@"ease_in_out"]) return progress < 0.5 ? 2 * progress * progress : 1 - pow(-2 * progress + 2, 2) / 2;
    return progress;
}

@class BBView;
@interface BBOverflowButton : NSButton
@end
@implementation BBOverflowButton
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *area in self.trackingAreas) [self removeTrackingArea:area];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds options:NSTrackingMouseEnteredAndExited|NSTrackingActiveAlways|NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)event { [NSApp sendAction:self.action to:self.target from:self]; }
@end
@interface BBMenuButton : NSButton
@property NSDictionary *payload;
@property NSStackView *submenu;
@end
@implementation BBMenuButton
@end
@interface BBAccessible : NSAccessibilityElement
@property NSDictionary *item;
@property (weak) BBView *owner;
@end

@interface BBView : NSView
@property NSButton *settingsButton;
@property NSButton *overflowButton;
@property NSArray *overflowItems;
@property BBPopover *overflowPopover;
@property BBPopover *menuPopover;
@property BOOL reservingOverflow;
@property NSDictionary *snapshot;
@property NSScreen *screen;
@property NSUInteger screenIndex;
@property NSMutableArray<NSDictionary *> *layout;
@property NSCache *images;
@property NSMutableArray *accessible;
@property NSString *hovered;
@property NSArray *popupItems;
@property BOOL transparentBackground;
@property NSString *popupOwner;
@property NSTimer *frameTimer;
@property BOOL scrolling;
@property NSMutableDictionary<NSString *, NSNumber *> *textScrollStarts;
@property NSDictionary *targetSnapshot;
@property NSMutableDictionary *transitions;
@property NSMutableDictionary *seenAnimations;
- (void)rebuild;
- (void)click:(NSDictionary *)item event:(NSEvent *)event rect:(NSRect)rect;
@end

@implementation BBAccessible
- (BOOL)isAccessibilitySelectorAllowed:(SEL)selector {
    if (selector == @selector(accessibilityPerformPress)) return [self.item[@"clickable"] boolValue];
    if (selector == @selector(accessibilityPerformIncrement) || selector == @selector(accessibilityPerformDecrement)) return [self.item[@"kind"] isEqual:@"slider"];
    return [super isAccessibilitySelectorAllowed:selector];
}
- (BOOL)accessibilityPerformPress {
    if (![self.item[@"clickable"] boolValue]) return NO;
    [self.owner click:self.item event:nil rect:NSZeroRect];
    return YES;
}
- (BOOL)accessibilityPerformIncrement {
    if (![self.item[@"kind"] isEqual:@"slider"]) return NO;
    emit(@"slider.changed", @{@"item":self.item[@"name"], @"value":@(MIN(1, [self.item[@"value"] doubleValue] + 0.05))});
    return YES;
}
- (BOOL)accessibilityPerformDecrement {
    if (![self.item[@"kind"] isEqual:@"slider"]) return NO;
    emit(@"slider.changed", @{@"item":self.item[@"name"], @"value":@(MAX(0, [self.item[@"value"] doubleValue] - 0.05))});
    return YES;
}
@end

@implementation BBView
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _layout = [NSMutableArray new];
        _images = [NSCache new]; _images.countLimit = 128;
        _accessible = [NSMutableArray new];
        _textScrollStarts = [NSMutableDictionary new];
        _transitions = [NSMutableDictionary new]; _seenAnimations = [NSMutableDictionary new];
        NSImage *gear = [[NSImage imageWithSystemSymbolName:@"gearshape" accessibilityDescription:nil] imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:12 weight:NSFontWeightRegular]];
        _settingsButton = [NSButton buttonWithImage:gear target:self action:@selector(openSettings:)];
        _settingsButton.bezelStyle = NSBezelStyleRegularSquare;
        _settingsButton.showsBorderOnlyWhileMouseInside = YES;
        _settingsButton.imagePosition = NSImageOnly;
        _settingsButton.toolTip = @"Barbar Settings…";
        _settingsButton.accessibilityLabel = @"Barbar Settings";
        [self addSubview:_settingsButton];
        _overflowButton = [BBOverflowButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"ellipsis" accessibilityDescription:nil] target:self action:@selector(openOverflow:)];
        _overflowButton.bordered = NO; _overflowButton.hidden = YES;
        _overflowButton.toolTip = @"More widgets"; _overflowButton.accessibilityLabel = @"More widgets";
        [self addSubview:_overflowButton];
    }
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)setTarget:(NSDictionary *)snapshot {
    if (!self.snapshot) self.snapshot = @{@"bar":snapshot[@"bar"], @"items":@[]};
    NSMutableDictionary *targets = [NSMutableDictionary new], *current = [NSMutableDictionary new];
    for (NSDictionary *item in snapshot[@"items"]) targets[item[@"name"]] = item;
    for (NSDictionary *item in self.snapshot[@"items"]) current[item[@"name"]] = item;
    for (NSString *name in self.textScrollStarts.allKeys) if (!targets[name]) [self.textScrollStarts removeObjectForKey:name];
    for (NSString *name in targets) {
        NSDictionary *item = targets[name], *old = current[name];
        if (!self.textScrollStarts[name] || ![item[@"label"] isEqual:old[@"label"]] || ![item[@"icon"] isEqual:old[@"icon"]])
            self.textScrollStarts[name] = @(CACurrentMediaTime());
    }
    NSMutableSet *animated = [NSMutableSet new], *requests = [NSMutableSet new];
    for (NSDictionary *request in snapshot[@"animations"]) {
        NSString *name = request[@"item"];
        if (!targets[name]) continue;
        [animated addObject:name];
        [requests addObject:request[@"id"]];
        if (!self.seenAnimations[request[@"id"]]) {
            self.seenAnimations[request[@"id"]] = @YES;
            if (!NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
                NSMutableArray *timeline = [request[@"queue"] boolValue] ? self.transitions[name] : nil;
                if (!timeline) { timeline = [NSMutableArray new]; self.transitions[name] = timeline; }
                NSDictionary *previous = timeline.lastObject;
                NSMutableDictionary *from = resolvedItem(previous ? previous[@"to"] : current[name] ?: request[@"from"], snapshot[@"bar"]);
                NSMutableDictionary *to = resolvedItem(request[@"to"], snapshot[@"bar"]);
                if ([from[@"width"] doubleValue] == 0) from[@"width"] = @([self width:from]);
                if ([to[@"width"] doubleValue] == 0) to[@"width"] = @([self width:to]);
                double start = previous ? MAX(CACurrentMediaTime(), [previous[@"start"] doubleValue] + [previous[@"duration"] doubleValue]) : CACurrentMediaTime();
                [timeline addObject:@{@"id":request[@"id"], @"from":from, @"to":to, @"start":@(start), @"duration":@([request[@"duration_ms"] doubleValue] / 1000), @"easing":request[@"easing"]}];
            }
        }
    }
    for (NSString *name in self.transitions.allKeys) if (![animated containsObject:name]) [self.transitions removeObjectForKey:name];
    for (NSNumber *request in self.seenAnimations.allKeys) if (![requests containsObject:request]) [self.seenAnimations removeObjectForKey:request];
    if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
        [self.transitions removeAllObjects];
        for (NSDictionary *request in snapshot[@"animations"]) emit(@"animation.completed", @{@"item":request[@"item"], @"id":request[@"id"]});
    }
    self.targetSnapshot = snapshot;
    [self advance];
}
- (void)advance {
    if (!self.targetSnapshot) return;
    NSMutableDictionary *snapshot = [self.targetSnapshot mutableCopy];
    NSMutableArray *items = [NSMutableArray new];
    for (NSDictionary *item in self.targetSnapshot[@"items"]) {
        NSString *name = item[@"name"];
        NSMutableArray *timeline = self.transitions[name];
        NSDictionary *transition = timeline.firstObject;
        double progress = 1;
        while (transition) {
            progress = MAX(0, MIN(1, (CACurrentMediaTime() - [transition[@"start"] doubleValue]) / [transition[@"duration"] doubleValue]));
            if (progress < 1) break;
            emit(@"animation.completed", @{@"item":name, @"id":transition[@"id"]});
            [timeline removeObjectAtIndex:0]; transition = timeline.firstObject;
        }
        if (!transition) { [self.transitions removeObjectForKey:name]; [items addObject:item]; }
        else [items addObject:interpolate(transition[@"from"], transition[@"to"], ease(progress, transition[@"easing"]))];
    }
    snapshot[@"items"] = items; self.snapshot = snapshot;
    [self rebuild];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)isAccessibilityElement { return NO; }
- (NSArray *)accessibilityChildren {
    NSMutableArray *children = [self.accessible mutableCopy];
    if (!self.settingsButton.hidden) [children addObject:self.settingsButton];
    if (!self.overflowButton.hidden) [children addObject:self.overflowButton];
    return children;
}
- (void)openOverflow:(id)sender {
    if (self.overflowPopover.shown) return;
    if (!self.overflowItems.count) return;
    self.overflowPopover = [BBPopover new]; self.overflowPopover.bar=self.snapshot[@"bar"]; self.overflowPopover.owner=@"__barbar_overflow"; self.overflowPopover.dismissOnMouseExit=YES;
    NSViewController *controller = [NSViewController new];
    CGFloat width = MIN(400, (self.screen ?: NSScreen.mainScreen).visibleFrame.size.width - 40);
    for (NSString *name in self.overflowItems) for (NSDictionary *item in self.snapshot[@"items"]) if ([item[@"name"] isEqual:name] && [item[@"kind"] isEqual:@"group"]) {
        CGFloat natural=[self width:item]; width=MAX(width, natural-[self shrinkCapacity:item width:natural]+2*[self.snapshot[@"bar"][@"padding"] doubleValue]);
    }
    CGFloat height = self.overflowItems.count * [self.snapshot[@"bar"][@"height"] doubleValue] + 2 * [self.snapshot[@"bar"][@"padding"] doubleValue];
    BBView *view = [[BBView alloc] initWithFrame:NSMakeRect(0,0,width,height)];
    view.transparentBackground=YES;
    view.popupItems = self.overflowItems; view.screen = self.screen; view.screenIndex = self.screenIndex;
    [view setTarget:self.targetSnapshot];
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0,0,MIN(width,MIN(500,(self.screen ?: NSScreen.mainScreen).visibleFrame.size.width-40)),MIN(height,500))];
    scroll.hasVerticalScroller = YES; scroll.hasHorizontalScroller = YES; scroll.drawsBackground = NO; scroll.documentView = view;
    controller.view = scroll; self.overflowPopover.contentViewController = controller;
    [self.overflowPopover showRelativeToRect:self.overflowButton.bounds ofView:self.overflowButton];
}
- (NSFont *)font {
    NSDictionary *bar = self.snapshot[@"bar"];
    return bb_font(bar[@"font"], [bar[@"font_size"] doubleValue]);
}
- (NSString *)text:(NSDictionary *)item {
    NSString *icon = item[@"icon"];
    if (imageIcon(icon)) icon = @"";
    NSString *label = item[@"label"];
    NSString *text=icon.length && label.length ? [NSString stringWithFormat:@"%@  %@", icon, label] : icon.length ? icon : label;
    return [item[@"detail"] length] ? [NSString stringWithFormat:@"%@, %@",text,item[@"detail"]] : text;
}
- (NSArray *)groupMembers:(NSDictionary *)group {
    NSMutableArray *members = [NSMutableArray new];
    for (NSString *name in group[@"members"]) for (NSDictionary *item in self.snapshot[@"items"]) {
        NSUInteger display = [item[@"display"] unsignedIntegerValue];
        if ([item[@"name"] isEqual:name] && ![@[@"group",@"bracket"] containsObject:item[@"kind"]] && [item[@"drawing"] boolValue] && (!display || display == self.screenIndex)) [members addObject:item];
    }
    return members;
}
- (CGFloat)width:(NSDictionary *)item {
    if ([item[@"kind"] isEqual:@"group"]) {
        CGFloat width = [item[@"padding_left"] doubleValue] + [item[@"padding_right"] doubleValue];
        for (NSDictionary *member in [self groupMembers:item]) width += [self width:member];
        return width;
    }
    CGFloat fixed = [item[@"width"] doubleValue];
    if (fixed > 0) return fixed;
    if ([item[@"kind"] isEqual:@"alias"]) {
        NSImage *image = bb_alias_image(item[@"name"]);
        return image ? MIN(400, image.size.width + [item[@"padding_left"] doubleValue] + [item[@"padding_right"] doubleValue]) : 32;
    }
    if ([item[@"kind"] isEqual:@"graph"] || [item[@"kind"] isEqual:@"slider"]) return 90;
    NSDictionary *bar = self.snapshot[@"bar"];
    CGFloat image = imageIcon(item[@"icon"]) || [item[@"image"] length] ? [item[@"image_size"] doubleValue] + ([item[@"label"] length] ? 6 : 0) : 0;
    NSString *icon = imageIcon(item[@"icon"]) ? @"" : limitedText(item[@"icon"], item[@"icon_style"]);
    CGFloat iconWidth = iconTextWidth(icon, item[@"icon_style"], bar);
    CGFloat labelWidth = [limitedText(item[@"label"], item[@"label_style"]) sizeWithAttributes:textAttributes(item[@"label_style"], bar, NSColor.whiteColor)].width;
    BOOL iconColumn=icon.length || (!imageIcon(item[@"icon"]) && ![item[@"image"] length] && [item[@"icon_style"][@"width"] doubleValue]>0);
    if (iconColumn && [item[@"icon_style"][@"width"] doubleValue] > 0) iconWidth = [item[@"icon_style"][@"width"] doubleValue];
    if ([item[@"label_style"][@"width"] doubleValue] > 0) labelWidth = [item[@"label_style"][@"width"] doubleValue];
    CGFloat detail=[item[@"detail"] length] ? [item[@"detail"] sizeWithAttributes:textAttributes(item[@"label_style"],bar,NSColor.whiteColor)].width+10 : 0;
    return MIN(640, MAX(24, iconWidth + labelWidth + detail + image + (iconColumn && [item[@"label"] length] ? 6 : 0) + [item[@"padding_left"] doubleValue] + [item[@"padding_right"] doubleValue] + (iconColumn ? [item[@"icon_style"][@"padding"] doubleValue] * 2 : 0) + [item[@"label_style"][@"padding"] doubleValue] * 2));
}
- (CGFloat)shrinkCapacity:(NSDictionary *)item width:(CGFloat)width {
    if ([item[@"kind"] isEqual:@"group"]) {
        CGFloat capacity = 0;
        for (NSDictionary *member in [self groupMembers:item]) capacity += [self shrinkCapacity:member width:[self width:member]];
        return capacity;
    }
    return [item[@"width"] doubleValue] == 0 ? MAX(0, width - 24) : 0;
}
- (void)addLayoutItem:(NSDictionary *)item rect:(NSRect)rect {
    [self.layout addObject:@{@"item":item, @"rect":[NSValue valueWithRect:rect]}];
    if ([item[@"kind"] isEqual:@"group"]) return;
    BBAccessible *a = [BBAccessible new];
    a.owner = self;
    a.item = item;
    a.accessibilityParent = self;
    a.accessibilityRole = [item[@"kind"] isEqual:@"slider"] ? NSAccessibilitySliderRole : [item[@"clickable"] boolValue] ? NSAccessibilityButtonRole : NSAccessibilityStaticTextRole;
    a.accessibilityEnabled = YES;
    a.accessibilityLabel = [item[@"name"] isEqual:@"__barbar_plugin_updates"] ? @"Plugin updates available. Open Settings." : [self text:item];
    if (!a.accessibilityLabel.length) a.accessibilityLabel = bb_widget_display_title(item);
    a.accessibilityValue = [item[@"kind"] isEqual:@"slider"] ? item[@"value"] : ![item[@"clickable"] boolValue] ? [self text:item] : [item[@"highlight"] boolValue] ? @"selected" : @"";
    if ([item[@"kind"] isEqual:@"slider"]) { a.accessibilityMinValue = @0; a.accessibilityMaxValue = @1; }
    a.accessibilityFrame = [self.window convertRectToScreen:[self convertRect:rect toView:nil]];
    [self.accessible addObject:a];
}
- (void)rebuild {
    // shortcut: rebuild changed snapshots; cache layout when native profiling warrants it.
    [self.layout removeAllObjects];
    [self.accessible removeAllObjects];
    NSDictionary *bar = self.snapshot[@"bar"];
    CGFloat gap = [bar[@"gap"] doubleValue];
    CGFloat pad = [bar[@"padding"] doubleValue];
    CGFloat height = [bar[@"height"] doubleValue];
    CGFloat top = self.popupItems ? 0 : [bar[@"padding_top"] doubleValue];
    self.settingsButton.hidden = self.popupItems != nil || ![bar[@"show_settings_button"] boolValue];
    self.settingsButton.frame = NSMakeRect(self.bounds.size.width - pad - 24, top + (height - MIN(24, height)) / 2, 24, MIN(24, height));
    self.settingsButton.contentTintColor = [color(bar[@"foreground"]) colorWithAlphaComponent:0.65];
    CGFloat contentRight = self.bounds.size.width - pad - (self.settingsButton.hidden ? 0 : 24 + gap);
    self.overflowButton.hidden = self.popupItems != nil || !self.reservingOverflow;
    self.overflowButton.frame = NSMakeRect(contentRight - 24, top + (height - MIN(24,height))/2, 24, MIN(24,height));
    self.overflowButton.contentTintColor = color(bar[@"foreground"]);
    if (!self.overflowButton.hidden) contentRight -= 24 + gap;
    CGFloat notchL = -1, notchR = -1;
    if (!self.popupItems && [bar[@"position"] isEqual:@"top"] && self.screen.safeAreaInsets.top > 0 && [bar[@"offset"] doubleValue] < self.screen.safeAreaInsets.top) {
        notchL = NSMaxX(self.screen.auxiliaryTopLeftArea) - self.window.frame.origin.x - 6;
        notchR = NSMinX(self.screen.auxiliaryTopRightArea) - self.window.frame.origin.x + 6;
    }
    NSMutableDictionary<NSString *, NSMutableArray *> *groups = [NSMutableDictionary new];
    NSMutableDictionary<NSString *, NSNumber *> *widths = [NSMutableDictionary new];
    for (NSString *position in @[@"left", @"right", @"center", @"notch_left", @"notch_right"]) groups[position] = [NSMutableArray new];
    NSMutableArray *candidates = [NSMutableArray new];
    if (self.popupItems) {
        for (NSString *name in self.popupItems) for (NSDictionary *item in self.snapshot[@"items"]) if ([item[@"name"] isEqual:name]) [candidates addObject:item];
    } else [candidates addObjectsFromArray:self.snapshot[@"items"]];
    NSMutableSet *grouped = [NSMutableSet new];
    for (NSDictionary *item in candidates) if ([item[@"kind"] isEqual:@"group"]) [grouped addObjectsFromArray:item[@"members"]];
    for (NSDictionary *item in candidates) {
        if ([grouped containsObject:item[@"name"]] || ([item[@"kind"] isEqual:@"group"] && ![self groupMembers:item].count)) continue;
        if ([item[@"kind"] isEqual:@"bracket"] || (!self.popupItems && [item[@"position"] isEqual:@"popup"])) continue;
        NSUInteger display = [item[@"display"] unsignedIntegerValue];
        if (![item[@"drawing"] boolValue] || (display && display != self.screenIndex)) continue;
        BOOL collapsed=[item[@"collapsed"] boolValue];
        if ([item[@"kind"] isEqual:@"group"]) for (NSDictionary *member in [self groupMembers:item]) collapsed |= [member[@"collapsed"] boolValue];
        if (!self.popupItems && collapsed) continue;
        [groups[self.popupItems ? @"left" : item[@"position"]] addObject:item];
        widths[item[@"name"]] = @([self width:item]);
    }
    NSUInteger popupRow = 0;
    CGFloat left = pad, right = contentRight;
    CGFloat rightWidth = 0, centerWidth = 0;
    for (NSDictionary *item in groups[@"right"]) rightWidth += [widths[item[@"name"]] doubleValue] + gap;
    for (NSDictionary *item in groups[@"center"]) centerWidth += [widths[item[@"name"]] doubleValue] + gap;
    for (NSString *position in @[@"left", @"right", @"notch_left", @"notch_right", @"center"]) {
        NSArray *items = groups[position];
        CGFloat total = 0, capacity = 0;
        for (NSDictionary *item in items) {
            CGFloat width = [widths[item[@"name"]] doubleValue];
            total += width + gap;
            capacity += [self shrinkCapacity:item width:width];
        }
        total = MAX(0, total - gap);
        CGFloat available = total;
        NSRect center = NSZeroRect;
        if ([position isEqual:@"center"] && notchL >= 0) {
            center = centerSpan(self.layout, pad, contentRight, notchL, notchR, total, gap, self.bounds.size.width/2);
            available = center.size.width;
        }
        if ([position isEqual:@"left"]) {
            CGFloat edge = notchL >= 0 ? notchL : centerWidth > 0 ? (self.bounds.size.width - centerWidth) / 2 - gap : right - rightWidth;
            available = MAX(0, edge - pad);
        }
        if ([position isEqual:@"right"] && notchR >= 0) available = MAX(0, right - notchR);
        CGFloat reduction = capacity > 0 && [bar[@"overflow"] isEqual:@"shrink"] ? MIN(1, MAX(0, (total - available) / capacity)) : 0;
        total -= capacity * reduction;
        CGFloat x = left;
        if ([position isEqual:@"right"]) x = right - total;
        if ([position isEqual:@"center"]) {
            x = (self.bounds.size.width - total) / 2;
            if (notchL >= 0) x = MAX(NSMinX(center), MIN(x, NSMaxX(center)-total));
        }
        if ([position isEqual:@"notch_left"]) x = (notchL >= 0 ? notchL : self.bounds.size.width / 2) - total;
        if ([position isEqual:@"notch_right"]) x = notchR >= 0 ? notchR : self.bounds.size.width / 2;
        for (NSDictionary *item in items) {
            CGFloat width = self.popupItems ? self.bounds.size.width - 2 * pad : [widths[item[@"name"]] doubleValue];
            if (!self.popupItems) width -= [self shrinkCapacity:item width:width] * reduction;
            CGFloat rowHeight = self.popupItems ? [bar[@"height"] doubleValue] : height;
            CGFloat rowY = self.popupItems ? popupRow++ * rowHeight + pad : top;
            NSRect rect = NSMakeRect(self.popupItems ? pad : x, rowY + 3 + [item[@"y_offset"] doubleValue], width, rowHeight - 6);
            if (self.popupItems) x = pad;
            BOOL fits = x >= pad && NSMaxX(rect) <= contentRight;
            if (notchL >= 0 && NSMaxX(rect) > notchL && x < notchR) fits = NO;
            for (NSDictionary *entry in self.layout) {
                if (NSIntersectsRect(NSInsetRect(rect, -gap / 2, 0), [entry[@"rect"] rectValue])) fits = NO;
            }
            if (fits) {
                [self addLayoutItem:item rect:rect];
                if ([item[@"kind"] isEqual:@"group"]) {
                    CGFloat memberX = rect.origin.x + [item[@"padding_left"] doubleValue];
                    CGFloat memberReduction = reduction;
                    if (self.popupItems) {
                        CGFloat natural = [self width:item], capacity = [self shrinkCapacity:item width:natural];
                        memberReduction = capacity > 0 ? MIN(1, MAX(0, (natural - width) / capacity)) : 0;
                    }
                    for (NSDictionary *member in [self groupMembers:item]) {
                        CGFloat memberWidth = [self width:member];
                        memberWidth -= [self shrinkCapacity:member width:memberWidth] * memberReduction;
                        NSRect memberRect = NSMakeRect(memberX,rect.origin.y + [member[@"y_offset"] doubleValue],memberWidth,rect.size.height);
                        [self addLayoutItem:member rect:memberRect]; memberX += memberWidth;
                    }
                }
            }
            x += width + gap;
        }
        if ([position isEqual:@"left"]) left = x;
        if ([position isEqual:@"right"]) right -= total + gap;
    }
    if (!self.popupItems) {
        NSMutableArray *hidden = [NSMutableArray new];
        for (NSDictionary *item in candidates) {
            if ([grouped containsObject:item[@"name"]] || ![item[@"drawing"] boolValue] || [@[@"popup",@"bracket"] containsObject:item[@"position"]] || [item[@"kind"] isEqual:@"bracket"]) continue;
            if ([item[@"display"] unsignedIntegerValue] && [item[@"display"] unsignedIntegerValue] != self.screenIndex) continue;
            if ([item[@"kind"] isEqual:@"group"] && ![self groupMembers:item].count) continue;
            BOOL visible = NO;
            for (NSDictionary *entry in self.layout) if ([entry[@"item"][@"name"] isEqual:item[@"name"]]) { visible = YES; break; }
            if (!visible) [hidden addObject:item[@"name"]];
        }
        self.overflowItems = hidden;
        if (hidden.count && !self.reservingOverflow) {
            self.reservingOverflow = YES; [self rebuild]; self.reservingOverflow = NO; return;
        }
        if (self.overflowPopover.shown) {
            BBView *view = (BBView *)[(NSScrollView *)self.overflowPopover.contentViewController.view documentView];
            if (![view.popupItems isEqual:hidden]) [self.overflowPopover close];
            else [view setTarget:self.targetSnapshot];
        }
    }
    self.scrolling = NO;
    for (NSDictionary *entry in self.layout) {
        NSDictionary *item = entry[@"item"];
        if (![item[@"icon_style"][@"scroll"] boolValue] && ![item[@"label_style"][@"scroll"] boolValue]) continue;
        NSRect rect = [entry[@"rect"] rectValue];
        CGFloat available = MAX(0, rect.size.width - [item[@"padding_left"] doubleValue] - [item[@"padding_right"] doubleValue]);
        BOOL image = imageIcon(item[@"icon"]) || [item[@"image"] length];
        if (image) available = MAX(0, available - MIN([item[@"image_size"] doubleValue], MIN(available, rect.size.height)) - 6);
        NSString *icon = imageIcon(item[@"icon"]) ? @"" : item[@"icon"];
        CGFloat iconWidth = [item[@"icon_style"][@"width"] doubleValue];
        if (iconWidth <= 0) iconWidth = iconTextWidth(limitedText(icon, item[@"icon_style"]), item[@"icon_style"], bar);
        CGFloat iconPadding = [item[@"icon_style"][@"padding"] doubleValue];
        iconWidth = MIN(available, iconWidth + 2 * iconPadding);
        if (icon.length || (!image && [item[@"icon_style"][@"width"] doubleValue] > 0)) {
            if ([item[@"icon_style"][@"scroll"] boolValue] && iconTextWidth(icon, item[@"icon_style"], bar) > MAX(0, iconWidth - 2 * iconPadding)) self.scrolling = YES;
            available = MAX(0, available - iconWidth - 6);
        }
        NSRect label = NSMakeRect(0, 0, MAX(0, available - 2 * [item[@"label_style"][@"padding"] doubleValue]), rect.size.height);
        if ([item[@"detail"] length]) detailRect(item, bar, &label);
        if ([item[@"label_style"][@"width"] doubleValue] > 0) label.size.width = MIN(label.size.width, [item[@"label_style"][@"width"] doubleValue]);
        CGFloat labelWidth = [item[@"label"] sizeWithAttributes:textAttributes(item[@"label_style"], bar, NSColor.whiteColor)].width;
        if ([item[@"label_style"][@"scroll"] boolValue] && label.size.width > 0 && labelWidth > label.size.width) self.scrolling = YES;
    }
    [self updateFrameTimer];
    [self.window invalidateCursorRectsForView:self];
    [self setNeedsDisplay:YES];
}
- (void)updateFrameTimer {
    BOOL needed = (self.scrolling || self.transitions.count) && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion && ![self.snapshot[@"bar"][@"hidden"] boolValue];
    if (needed && !self.frameTimer) {
        __weak BBView *weak = self;
        self.frameTimer = [NSTimer timerWithTimeInterval:1.0 / 60 repeats:YES block:^(NSTimer *timer) {
            if (weak.transitions.count) [weak advance];
            else if (weak) [weak setNeedsDisplay:YES];
            else [timer invalidate];
        }];
        [NSRunLoop.mainRunLoop addTimer:self.frameTimer forMode:NSRunLoopCommonModes];
    } else if (!needed) { [self.frameTimer invalidate]; self.frameTimer = nil; }
}
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    NSDictionary *bar = self.snapshot[@"bar"];
    if (!self.transparentBackground) {
        [color(bar[@"background"]) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:[bar[@"corner_radius"] doubleValue] yRadius:[bar[@"corner_radius"] doubleValue]] fill];
        if ([bar[@"border_width"] doubleValue] > 0) itemBackground(@{@"corner_radius":bar[@"corner_radius"], @"border_width":bar[@"border_width"], @"border_color":bar[@"border_color"]}, self.bounds, NSColor.clearColor);
    }
    for (NSDictionary *group in self.snapshot[@"items"]) {
        if (![group[@"kind"] isEqual:@"bracket"] || ![group[@"drawing"] boolValue]) continue;
        NSUInteger display = [group[@"display"] unsignedIntegerValue];
        if (display && display != self.screenIndex) continue;
        NSRect bounds = NSZeroRect;
        for (NSDictionary *entry in self.layout) {
            if ([group[@"members"] containsObject:entry[@"item"][@"name"]]) {
                NSRect rect = [entry[@"rect"] rectValue];
                bounds = NSIsEmptyRect(bounds) ? rect : NSUnionRect(bounds, rect);
            }
        }
        if (!NSIsEmptyRect(bounds)) {
            itemBackground(group, bounds, color(group[@"background"]));
        }
    }
    for (NSDictionary *entry in self.layout) {
        NSDictionary *item = entry[@"item"];
        NSRect rect = [entry[@"rect"] rectValue];
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(rect);
        CGContextSetAlpha(NSGraphicsContext.currentContext.CGContext, [item[@"opacity"] doubleValue]);
        BOOL highlight = [item[@"highlight"] boolValue];
        BOOL hover = ([item[@"clickable"] boolValue] || [item[@"hoverable"] boolValue]) && [item[@"name"] isEqual:self.hovered];
        if (highlight || hover || [item[@"background"] isKindOfClass:NSString.class] || [item[@"border_width"] doubleValue] > 0) {
            NSColor *bg = color(highlight ? item[@"highlight_background"] : hover ? item[@"hover_color"] : item[@"background"]);
            itemBackground(item, rect, bg);
        }
        if ([item[@"kind"] isEqual:@"group"]) { [NSGraphicsContext restoreGraphicsState]; continue; }
        NSColor *fg = highlight ? color(item[@"highlight_color"]) : color([item[@"color"] isKindOfClass:NSString.class] ? item[@"color"] : bar[@"foreground"]);
        CFTimeInterval textElapsed = CACurrentMediaTime() - [self.textScrollStarts[item[@"name"]] doubleValue];
        NSRect textRect = rect;
        textRect.origin.x += [item[@"padding_left"] doubleValue];
        textRect.size.width = MAX(0, textRect.size.width - [item[@"padding_left"] doubleValue] - [item[@"padding_right"] doubleValue]);
        if ([item[@"kind"] isEqual:@"alias"]) {
            NSImage *image = bb_alias_image(item[@"name"]);
            if (image) [image drawInRect:imageFit(image, textRect) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
            else drawText(@"?", item[@"label_style"], bar, fg, textRect, textElapsed);
            [NSGraphicsContext restoreGraphicsState]; continue;
        }
        if ([item[@"kind"] isEqual:@"graph"]) {
            NSArray *samples = item[@"samples"];
            if (samples.count > 1) {
                NSBezierPath *path = [NSBezierPath bezierPath];
                for (NSUInteger i = 0; i < samples.count; i++) {
                    NSPoint p = NSMakePoint(NSMinX(textRect) + i * textRect.size.width / (samples.count - 1), NSMaxY(textRect) - 3 - [samples[i] doubleValue] * (textRect.size.height - 6));
                    if (i == 0) [path moveToPoint:p]; else [path lineToPoint:p];
                }
                NSDictionary *graph = item[@"graph"];
                if ([graph[@"fill_color"] isKindOfClass:NSString.class]) {
                    NSBezierPath *fill = [path copy];
                    [fill lineToPoint:NSMakePoint(NSMaxX(textRect), NSMaxY(textRect) - 3)];
                    [fill lineToPoint:NSMakePoint(NSMinX(textRect), NSMaxY(textRect) - 3)];
                    [fill closePath]; [color(graph[@"fill_color"]) setFill]; [fill fill];
                }
                NSColor *line = [graph[@"color"] isKindOfClass:NSString.class] ? color(graph[@"color"]) : fg;
                [line setStroke]; path.lineWidth = [graph[@"line_width"] doubleValue]; [path stroke];
            }
            [NSGraphicsContext restoreGraphicsState];
            continue;
        }
        if ([item[@"kind"] isEqual:@"slider"]) {
            NSRect track = NSMakeRect(textRect.origin.x, NSMidY(rect) - 2, textRect.size.width, 4);
            [[fg colorWithAlphaComponent:0.2] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:track xRadius:2 yRadius:2] fill];
            track.size.width *= [item[@"value"] doubleValue];
            [fg setFill]; [[NSBezierPath bezierPathWithRoundedRect:track xRadius:2 yRadius:2] fill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMaxX(track) - 4, NSMidY(rect) - 4, 8, 8)] fill];
            [NSGraphicsContext restoreGraphicsState];
            continue;
        }
        if (imageIcon(item[@"icon"]) || [item[@"image"] length]) {
            NSString *key = [item[@"image"] length] ? item[@"image"] : item[@"icon"];
            BOOL symbol = [key hasPrefix:@"symbol:"];
            NSColor *iconColor = [item[@"icon_style"][@"color"] isKindOfClass:NSString.class] ? color(item[@"icon_style"][@"color"]) : fg;
            id cacheKey = symbol ? (id)@[key, iconColor] : key;
            NSImage *image = [self.images objectForKey:cacheKey];
            if ([key isEqual:@"media.artwork"]) image = bb_media_artwork();
            else if (!image) {
                if ([key hasPrefix:@"app:"]) {
                    NSURL *url = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:[key substringFromIndex:4]];
                    if (url) image = [NSWorkspace.sharedWorkspace iconForFile:url.path];
                } else if ([key hasPrefix:@"symbol:"]) image = bb_symbol([key substringFromIndex:7]);
                else image = [[NSImage alloc] initWithContentsOfFile:key.stringByExpandingTildeInPath];
                if (symbol && ![key isEqual:@"symbol:bluetooth"] && ![key hasPrefix:@"symbol:battery.level."]) image = [image imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[iconColor]]];
                else if (symbol && image) {
                    NSImage *template = image;
                    image = [NSImage imageWithSize:template.size flipped:NO drawingHandler:^BOOL(NSRect rect) {
                        [template drawInRect:rect]; [iconColor setFill];
                        NSRectFillUsingOperation(rect, NSCompositingOperationSourceIn); return YES;
                    }];
                }
                if (image) [self.images setObject:image forKey:cacheKey];
            }
            CGFloat size = MIN([item[@"image_size"] doubleValue], MIN(textRect.size.width, textRect.size.height));
            [NSGraphicsContext saveGraphicsState];
            NSRect imageRect = NSMakeRect(textRect.origin.x, NSMidY(rect) - size / 2, size, size);
            if (!symbol) [[NSBezierPath bezierPathWithRoundedRect:imageRect xRadius:[item[@"corner_radius"] doubleValue] yRadius:[item[@"corner_radius"] doubleValue]] addClip];
            if (image) [image drawInRect:imageFit(image, imageRect) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
            [NSGraphicsContext restoreGraphicsState];
            textRect.origin.x += size + 6; textRect.size.width = MAX(0, textRect.size.width - size - 6);
        }
        NSString *icon = imageIcon(item[@"icon"]) ? @"" : item[@"icon"];
        CGFloat desiredIcon = [item[@"icon_style"][@"width"] doubleValue] > 0 ? [item[@"icon_style"][@"width"] doubleValue] : iconTextWidth(limitedText(icon, item[@"icon_style"]), item[@"icon_style"], bar);
        CGFloat iconWidth = MIN(textRect.size.width, desiredIcon + [item[@"icon_style"][@"padding"] doubleValue] * 2);
        if (icon.length || (!imageIcon(item[@"icon"]) && ![item[@"image"] length] && [item[@"icon_style"][@"width"] doubleValue]>0)) {
            drawText(icon, item[@"icon_style"], bar, fg, NSMakeRect(textRect.origin.x + [item[@"icon_style"][@"padding"] doubleValue], textRect.origin.y, MAX(0, iconWidth - [item[@"icon_style"][@"padding"] doubleValue] * 2), textRect.size.height), textElapsed);
            textRect.origin.x += iconWidth + 6; textRect.size.width = MAX(0, textRect.size.width - iconWidth - 6);
        }
        textRect = NSInsetRect(textRect, [item[@"label_style"][@"padding"] doubleValue], 0);
        if ([item[@"detail"] length]) {
            NSRect detail=detailRect(item,bar,&textRect);
            NSMutableDictionary *style=[item[@"label_style"] mutableCopy]; style[@"align"]=@"right"; style[@"color"]=NSNull.null; style[@"scroll"]=@NO; style[@"max_chars"]=@0;
            drawText(item[@"detail"],style,bar,[fg colorWithAlphaComponent:fg.alphaComponent*0.65],detail,0);
        }
        if ([item[@"label_style"][@"width"] doubleValue] > 0) textRect.size.width = MIN(textRect.size.width, [item[@"label_style"][@"width"] doubleValue]);
        drawText(item[@"label"], item[@"label_style"], bar, fg, textRect, textElapsed);
        [NSGraphicsContext restoreGraphicsState];
    }
}
- (NSDictionary *)hit:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    for (NSDictionary *entry in [self.layout reverseObjectEnumerator]) if (NSPointInRect(point, [entry[@"rect"] rectValue])) return entry;
    return nil;
}
- (void)click:(NSDictionary *)item event:(NSEvent *)event rect:(NSRect)rect {
    if (![item[@"clickable"] boolValue]) return;
    NSUInteger button = event ? event.buttonNumber : 0;
    if (button == 0 && [item[@"name"] isEqual:@"__barbar_plugin_updates"]) { bb_settings_show_plugins(); return; }
    if (button == 0 && [item[@"kind"] isEqual:@"alias"]) bb_alias_click(item[@"name"]);
    if (button == 1 && [item[@"popup_items"] count]) emit(@"popup.toggled", @{@"item":item[@"name"], @"display":@(self.screenIndex)});
    else if (button == 1 && [item[@"popup"] count]) {
        NSView *anchor=self;
        if (self.popupItems) anchor=bb_utility_anchor(item[@"name"],self.screenIndex,&rect) ?: self;
        NSStackView *menu = [self menu:item[@"popup"] item:item[@"name"] path:@[]];
        CGFloat width=MIN(MAX(240,[item[@"popup_width"] doubleValue]),(self.screen ?: NSScreen.mainScreen).visibleFrame.size.width-8);
        menu.edgeInsets=NSEdgeInsetsMake(10,10,10,10); [menu.widthAnchor constraintEqualToConstant:width].active=YES;
        [menu layoutSubtreeIfNeeded]; menu.frame=NSMakeRect(0,0,width,menu.fittingSize.height);
        NSScrollView *scroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(0,0,width,MIN(500,menu.frame.size.height))];
        scroll.drawsBackground=NO; scroll.hasVerticalScroller=YES; scroll.documentView=menu;
        NSViewController *controller=[NSViewController new]; controller.view=scroll;
        self.menuPopover=[BBPopover new]; self.menuPopover.bar=self.snapshot[@"bar"]; self.menuPopover.owner=item[@"name"]; self.menuPopover.contentViewController=controller;
        [self.menuPopover showRelativeToRect:rect ofView:anchor];
        [scroll.contentView scrollToPoint:NSMakePoint(0,MAX(0,menu.frame.size.height-scroll.contentView.bounds.size.height))];
    }
    NSMutableArray *modifiers = [NSMutableArray new];
    for (NSArray *pair in @[@[@(NSEventModifierFlagShift), @"shift"], @[@(NSEventModifierFlagControl), @"ctrl"], @[@(NSEventModifierFlagOption), @"alt"], @[@(NSEventModifierFlagCommand), @"cmd"]]) if (event.modifierFlags & [pair[0] unsignedIntegerValue]) [modifiers addObject:pair[1]];
    emit(@"mouse.clicked", @{@"item":item[@"name"], @"button":@(button), @"modifiers":@(event.modifierFlags), @"modifier_names":modifiers, @"display":@(self.screenIndex)});
}
- (NSStackView *)menu:(NSArray *)entries item:(NSString *)name path:(NSArray *)path {
    NSStackView *menu = [NSStackView new]; menu.orientation=NSUserInterfaceLayoutOrientationVertical; menu.alignment=NSLayoutAttributeLeading; menu.spacing=4;
    NSUInteger index = 0;
    for (id entry in entries) {
        NSDictionary *node = [entry isKindOfClass:NSString.class] ? @{@"label":entry, @"enabled":@YES, @"checked":@NO, @"children":@[]} : entry;
        NSArray *entryPath = [path arrayByAddingObject:@(index++)];
        if ([node[@"label"] isEqual:@"-"]) { NSBox *line=[NSBox new]; line.boxType=NSBoxSeparator; [menu addArrangedSubview:line]; [line.widthAnchor constraintEqualToAnchor:menu.widthAnchor constant:-20].active=YES; continue; }
        NSString *title=[NSString stringWithFormat:@"%@%@%@",[node[@"checked"] boolValue] ? @"✓  " : @"",node[@"label"],[node[@"children"] count] ? @"  ›" : @""];
        BBMenuButton *option=[BBMenuButton buttonWithTitle:title target:self action:@selector(menuAction:)]; option.bordered=NO; option.alignment=NSTextAlignmentLeft; option.enabled=[node[@"enabled"] boolValue];
        option.payload = @{@"item":name, @"index":entryPath.firstObject, @"path":entryPath};
        [menu addArrangedSubview:option]; [option.widthAnchor constraintEqualToAnchor:menu.widthAnchor constant:-20].active=YES;
        if ([node[@"children"] count]) { option.submenu=[self menu:node[@"children"] item:name path:entryPath]; option.submenu.hidden=YES; [menu addArrangedSubview:option.submenu]; [option.submenu.widthAnchor constraintEqualToAnchor:menu.widthAnchor constant:-20].active=YES; }
    }
    return menu;
}
- (void)menuAction:(BBMenuButton *)sender {
    if (sender.submenu) {
        sender.submenu.hidden=!sender.submenu.hidden;
        NSScrollView *scroll=(NSScrollView *)self.menuPopover.contentViewController.view;
        NSView *menu=scroll.documentView; [menu layoutSubtreeIfNeeded];
        NSSize size=NSMakeSize(menu.frame.size.width,menu.fittingSize.height); [menu setFrameSize:size]; size.height=MIN(500,size.height); self.menuPopover.contentSize=size;
        [sender setAccessibilityExpanded:!sender.submenu.hidden];
    } else { [self.menuPopover close]; emit(@"popup.selected", sender.payload); }
}
- (void)mouseUp:(NSEvent *)event {
    NSDictionary *entry = [self hit:event];
    if (entry) [self click:entry[@"item"] event:event rect:[entry[@"rect"] rectValue]];
}
- (void)openSettings:(id)sender { bb_settings_show(); }
- (void)rightMouseUp:(NSEvent *)event {
    NSDictionary *entry = [self hit:event];
    if (entry && !(event.modifierFlags & NSEventModifierFlagOption) && ![entry[@"item"][@"name"] isEqual:@"brand"]) { [self mouseUp:event]; return; }
    NSMenu *menu = [NSMenu new];
    NSMenuItem *settings = [[NSMenuItem alloc] initWithTitle:@"Barbar Settings…" action:@selector(openSettings:) keyEquivalent:@""];
    settings.target = self; [menu addItem:settings];
    [NSMenu popUpContextMenu:menu withEvent:event forView:self];
}
- (void)otherMouseUp:(NSEvent *)event { [self mouseUp:event]; }
- (void)mouseDown:(NSEvent *)event { [self mouseDragged:event]; }
- (void)mouseDragged:(NSEvent *)event {
    NSDictionary *entry = [self hit:event];
    if (entry) { NSPoint p = [self convertPoint:event.locationInWindow fromView:nil]; emit(@"mouse.dragged", @{@"item":entry[@"item"][@"name"], @"x":@(p.x), @"y":@(p.y), @"button":@(event.buttonNumber), @"display":@(self.screenIndex)}); }
    if ([entry[@"item"][@"kind"] isEqual:@"slider"]) {
        NSRect rect = [entry[@"rect"] rectValue];
        rect.origin.x += [entry[@"item"][@"padding_left"] doubleValue];
        rect.size.width -= [entry[@"item"][@"padding_left"] doubleValue] + [entry[@"item"][@"padding_right"] doubleValue];
        NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
        double value = MAX(0, MIN(1, (p.x - rect.origin.x) / MAX(1, rect.size.width)));
        emit(@"slider.changed", @{@"item":entry[@"item"][@"name"], @"value":@(value), @"x":@(p.x), @"y":@(p.y), @"display":@(self.screenIndex)});
    }
}
- (void)scrollWheel:(NSEvent *)event {
    if (self.enclosingScrollView && !(event.modifierFlags & NSEventModifierFlagOption)) { [super scrollWheel:event]; return; }
    NSDictionary *entry = [self hit:event];
    if (entry) emit(@"mouse.scrolled", @{@"item":entry[@"item"][@"name"], @"delta":@(event.scrollingDeltaY), @"display":@(self.screenIndex)});
}
- (void)resetCursorRects {
    [super resetCursorRects];
    for (NSDictionary *entry in self.layout) if ([entry[@"item"][@"clickable"] boolValue]) {
        [self addCursorRect:[entry[@"rect"] rectValue] cursor:[entry[@"item"][@"kind"] isEqual:@"slider"] ? NSCursor.resizeLeftRightCursor : NSCursor.pointingHandCursor];
    }
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *area in self.trackingAreas) [self removeTrackingArea:area];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)event { [self mouseMoved:event]; }
- (void)mouseMoved:(NSEvent *)event {
    NSString *name = [self hit:event][@"item"][@"name"] ?: self.popupOwner;
    if (!self.popupItems) {
        NSPoint point=[self convertPoint:event.locationInWindow fromView:nil];
        if (!self.overflowButton.hidden && NSPointInRect(point,self.overflowButton.frame)) { name=@"__barbar_overflow"; [self openOverflow:nil]; }
        [BBPopover hoverWidget:name];
    }
    if (![name isEqual:self.hovered]) {
        if (self.hovered) emit(@"mouse.exited", @{@"item":self.hovered, @"display":@(self.screenIndex)});
        self.hovered = name;
        if (name) emit(@"mouse.entered", @{@"item":name, @"display":@(self.screenIndex)});
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseExited:(NSEvent *)event {
    if (self.hovered) emit(@"mouse.exited", @{@"item":self.hovered, @"display":@(self.screenIndex)});
    self.hovered = nil;
    [self setNeedsDisplay:YES];
}
@end

@interface BBBarPanel : NSPanel
@end
@implementation BBBarPanel
// Bar placement uses the screen edge; AppKit must not reserve the menu bar's height.
- (NSRect)constrainFrameRect:(NSRect)frame toScreen:(NSScreen *)screen { return frame; }
@end

static BBView *content(NSPanel *panel) {
    if ([panel.contentView isKindOfClass:BBView.class]) return (BBView *)panel.contentView;
    for (NSView *view in panel.contentView.subviews) if ([view isKindOfClass:BBView.class]) return (BBView *)view;
    return nil;
}

static void material(NSPanel *panel, BOOL blurred, CGFloat radius) {
    BBView *view = content(panel);
    BOOL hasMaterial = [panel.contentView isKindOfClass:NSVisualEffectView.class];
    if (blurred && !hasMaterial) {
        NSVisualEffectView *effect = [[NSVisualEffectView alloc] initWithFrame:view.bounds];
        effect.blendingMode = NSVisualEffectBlendingModeBehindWindow;
        effect.material = NSVisualEffectMaterialHUDWindow;
        effect.state = NSVisualEffectStateActive;
        effect.wantsLayer = YES;
        panel.contentView = effect;
        view.frame = effect.bounds;
        view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [effect addSubview:view];
    } else if (!blurred && hasMaterial) {
        [view removeFromSuperview]; panel.contentView = view;
    }
    if ([panel.contentView isKindOfClass:NSVisualEffectView.class]) {
        panel.contentView.layer.cornerRadius = radius; panel.contentView.layer.masksToBounds = YES;
    }
}

static char presentationContext;

@interface BBApp : NSObject <NSApplicationDelegate>
@property NSDictionary *snapshot;
@property NSMutableArray<NSPanel *> *panels;
@property NSMutableDictionary<NSString *, NSPanel *> *popups;
@property id outsideMonitor;
@property id localMonitor;
@property NSArray *runningDetectors;
@property BOOL observingPresentation;
- (void)apply:(NSDictionary *)snapshot;
@end

@implementation BBApp
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    return bb_settings_should_terminate();
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    bb_settings_install_menu();
    self.runningDetectors = self.snapshot[@"detectors"];
    bb_sensors_start(self.runningDetectors);
    bb_desktop_start(self.runningDetectors);
    if ([self.runningDetectors containsObject:@"media"]) bb_media_start();
    bb_notifications_apply(self.snapshot[@"notifications"]);
    self.popups = [NSMutableDictionary new];
    __weak BBApp *weak = self;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(dismissPopups) name:@"BBPopoverWillOpen" object:nil];
    self.outsideMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown handler:^(NSEvent *event) { [weak dismissPopups]; }];
    self.localMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown handler:^NSEvent *(NSEvent *event) {
        if (![(NSArray *)weak.popups.allValues containsObject:event.window]) [weak dismissPopups];
        return event;
    }];
    NSNotificationCenter *workspace = NSWorkspace.sharedWorkspace.notificationCenter;
    [workspace addObserver:self selector:@selector(frontApp:) name:NSWorkspaceDidActivateApplicationNotification object:nil];
    [workspace addObserver:self selector:@selector(sleep:) name:NSWorkspaceWillSleepNotification object:nil];
    [workspace addObserver:self selector:@selector(wake:) name:NSWorkspaceDidWakeNotification object:nil];
    [workspace addObserver:self selector:@selector(space:) name:NSWorkspaceActiveSpaceDidChangeNotification object:nil];
    [workspace addObserver:self selector:@selector(screens:) name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
    [workspace addObserver:self selector:@selector(space:) name:NSWorkspaceDidLaunchApplicationNotification object:nil];
    [workspace addObserver:self selector:@selector(space:) name:NSWorkspaceDidTerminateApplicationNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(screens:) name:NSApplicationDidChangeScreenParametersNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(clock:) name:NSSystemClockDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(clock:) name:NSSystemTimeZoneDidChangeNotification object:nil];
    [NSApp addObserver:self forKeyPath:@"currentSystemPresentationOptions" options:NSKeyValueObservingOptionNew context:&presentationContext];
    self.observingPresentation = YES;
    [self apply:self.snapshot];
    NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
    emit(@"front_app.changed", @{@"name":app.localizedName ?: @"", @"bundle_id":app.bundleIdentifier ?: @""});
}
- (void)dismissPopups {
    for (NSString *name in self.popups) emit(@"popup.closed", @{@"item":name});
}
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context != &presentationContext) { [super observeValueForKeyPath:keyPath ofObject:object change:change context:context]; return; }
    dispatch_async(dispatch_get_main_queue(), ^{ if (self.observingPresentation) [self apply:self.snapshot]; });
}
- (void)frontApp:(NSNotification *)note {
    [self apply:self.snapshot];
    bb_desktop_refresh();
    NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
    emit(@"front_app.changed", @{@"name":app.localizedName ?: @"", @"bundle_id":app.bundleIdentifier ?: @""});
}
- (void)sleep:(NSNotification *)note { emit(@"system.sleep", @{}); }
- (void)wake:(NSNotification *)note { emit(@"system.woke", @{}); bb_desktop_refresh(); }
- (void)clock:(NSNotification *)note { emit(@"clock.changed", @{}); }
- (void)space:(NSNotification *)note { [self dismissPopups]; [self apply:self.snapshot]; emit(@"space.changed", @{}); bb_desktop_refresh(); }
- (void)screens:(NSNotification *)note { [self apply:self.snapshot]; emit(@"display.changed", @{}); bb_desktop_refresh(); }
- (void)apply:(NSDictionary *)snapshot {
    if (self.runningDetectors && ![self.runningDetectors isEqual:snapshot[@"detectors"]]) {
        bb_sensors_stop(); bb_desktop_stop(); bb_media_stop();
        self.runningDetectors = snapshot[@"detectors"];
        bb_sensors_start(self.runningDetectors); bb_desktop_start(self.runningDetectors);
        if ([self.runningDetectors containsObject:@"media"]) bb_media_start();
        bb_notifications_apply(snapshot[@"notifications"]);
    }
    if (![snapshot[@"notifications"] isEqual:self.snapshot[@"notifications"]]) bb_notifications_apply(snapshot[@"notifications"]);
    self.snapshot = snapshot;
    bb_utilities_apply(snapshot[@"items"]);
    bb_aliases_apply(snapshot[@"items"]);
    NSArray<NSScreen *> *screens = NSScreen.screens;
    NSDictionary *bar = snapshot[@"bar"];
    NSUInteger count = [bar[@"displays"] isEqual:@"main"] ? MIN(1, screens.count) : screens.count;
    if (!self.panels) self.panels = [NSMutableArray new];
    while (self.panels.count > count) { [self.panels.lastObject close]; [self.panels removeLastObject]; }
    while (self.panels.count < count) {
        NSPanel *panel = [[BBBarPanel alloc] initWithContentRect:NSZeroRect styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
        // Stay above app windows without covering notifications or system panels.
        panel.level = NSFloatingWindowLevel;
        panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenNone | NSWindowCollectionBehaviorStationary;
        panel.opaque = NO;
        panel.backgroundColor = NSColor.clearColor;
        panel.hasShadow = NO;
        panel.hidesOnDeactivate = NO;
        panel.releasedWhenClosed = NO;
        panel.acceptsMouseMovedEvents = YES;
        panel.contentView = [[BBView alloc] initWithFrame:NSZeroRect];
        panel.contentView.wantsLayer = YES;
        [self.panels addObject:panel];
    }
    for (NSUInteger i = 0; i < count; i++) {
        NSScreen *screen = screens[i];
        NSMutableDictionary *effectiveBar = [bar mutableCopy];
        NSDictionary *override = bar[@"display_overrides"][@(i + 1).stringValue];
        if (override) [effectiveBar addEntriesFromDictionary:override];
        NSMutableDictionary *effectiveSnapshot = [snapshot mutableCopy]; effectiveSnapshot[@"bar"] = effectiveBar;
        NSRect frame = screen.frame;
        CGFloat margin = [effectiveBar[@"margin"] doubleValue], height = [effectiveBar[@"height"] doubleValue] + [effectiveBar[@"padding_top"] doubleValue] + [effectiveBar[@"padding_bottom"] doubleValue], offset = [effectiveBar[@"offset"] doubleValue];
        CGFloat y = [effectiveBar[@"position"] isEqual:@"top"] ? NSMaxY(frame) - height - offset : NSMinY(frame) + offset;
        NSPanel *panel = self.panels[i];
        panel.hasShadow = [effectiveBar[@"shadow"] boolValue];
        BOOL showInFullscreen = [effectiveBar[@"show_in_fullscreen"] boolValue];
        panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary | (showInFullscreen ? NSWindowCollectionBehaviorFullScreenAuxiliary : NSWindowCollectionBehaviorFullScreenNone);
        BOOL fullscreen = (NSApp.currentSystemPresentationOptions & NSApplicationPresentationFullScreen) != 0;
        if ([effectiveBar[@"hidden"] boolValue] || (fullscreen && !showInFullscreen)) {
            [panel orderOut:nil];
            BBView *view = content(panel); view.targetSnapshot = effectiveSnapshot;
            [view.frameTimer invalidate]; view.frameTimer = nil; [view.transitions removeAllObjects];
            for (NSDictionary *request in snapshot[@"animations"]) emit(@"animation.completed", @{@"item":request[@"item"], @"id":request[@"id"]});
            continue;
        }
        [panel setFrame:NSMakeRect(NSMinX(frame) + margin, y, MAX(1, frame.size.width - 2 * margin), height) display:NO];
        material(panel, [effectiveBar[@"blur"] boolValue], [effectiveBar[@"corner_radius"] doubleValue]);
        BBView *view = content(panel);
        if (view.snapshot && ![snapshot[@"animations"] count] && [bar[@"animation_ms"] unsignedIntegerValue] && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
            CATransition *transition = [CATransition animation];
            transition.type = kCATransitionFade;
            transition.duration = [bar[@"animation_ms"] doubleValue] / 1000.0;
            [view.layer addAnimation:transition forKey:@"content"];
        }
        view.layer.cornerRadius = [effectiveBar[@"corner_radius"] doubleValue]; view.layer.masksToBounds = YES;
        view.screen = screen; view.screenIndex = i + 1;
        [view setTarget:effectiveSnapshot];
        if ([effectiveBar[@"hidden"] boolValue]) [panel orderOut:nil]; else [panel orderFrontRegardless];
    }
    NSMutableSet *open = [NSMutableSet new];
    NSMutableArray *popupParents=[NSMutableArray new];
    for (NSPanel *panel in self.panels) {
        BBView *view=content(panel); [popupParents addObject:view];
        if (view.overflowPopover.shown) [popupParents addObject:[(NSScrollView *)view.overflowPopover.contentViewController.view documentView]];
    }
    for (BBView *parentView in popupParents) {
        NSWindow *parent = parentView.window;
        if (!parent.isVisible) continue;
        NSDictionary *effectiveBar = parentView.snapshot[@"bar"];
        for (NSDictionary *entry in parentView.layout) {
            NSDictionary *item = entry[@"item"];
            if (![item[@"popup_open"] boolValue] || ![item[@"popup_items"] count]) continue;
            NSString *name = item[@"name"];
            if (([item[@"popup_display"] unsignedIntegerValue] && [item[@"popup_display"] unsignedIntegerValue] != parentView.screenIndex) || [open containsObject:name]) continue;
            [open addObject:name];
            NSPanel *panel = self.popups[name];
            if (!panel) {
                panel = [[NSPanel alloc] initWithContentRect:NSZeroRect styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
                panel.opaque = NO; panel.backgroundColor = NSColor.clearColor; panel.hasShadow = YES; panel.hidesOnDeactivate = NO; panel.releasedWhenClosed = NO;
                panel.level = parent.level;
                panel.collectionBehavior = parent.collectionBehavior;
                panel.contentView = [[BBView alloc] initWithFrame:NSZeroRect]; panel.contentView.wantsLayer = YES;
                self.popups[name] = panel;
            }
            panel.level = parent.level; panel.collectionBehavior = parent.collectionBehavior;
            if (panel.parentWindow != parent) { [panel.parentWindow removeChildWindow:panel]; [parent addChildWindow:panel ordered:NSWindowAbove]; }
            NSRect anchor = [parent convertRectToScreen:[parentView convertRect:[entry[@"rect"] rectValue] toView:nil]];
            NSRect available = parentView.screen.visibleFrame;
            CGFloat width = MIN([item[@"popup_width"] doubleValue], available.size.width - 8);
            CGFloat height = MIN([item[@"popup_items"] count] * [effectiveBar[@"height"] doubleValue] + 2 * [effectiveBar[@"padding"] doubleValue], available.size.height - 8);
            CGFloat x = MAX(NSMinX(available) + 4, MIN(NSMidX(anchor) - width / 2, NSMaxX(available) - width - 4));
            CGFloat y = [effectiveBar[@"position"] isEqual:@"top"] ? NSMinY(anchor) - height - 6 : NSMaxY(anchor) + 6;
            y = MAX(NSMinY(available) + 4, MIN(y, NSMaxY(available) - height - 4));
            [panel setFrame:NSMakeRect(x, y, width, height) display:NO];
            material(panel, [effectiveBar[@"blur"] boolValue], [effectiveBar[@"corner_radius"] doubleValue]);
            BBView *view = content(panel);
            view.popupItems = item[@"popup_items"]; view.popupOwner = name; view.screen = parentView.screen; view.screenIndex = parentView.screenIndex;
            view.layer.cornerRadius = [effectiveBar[@"corner_radius"] doubleValue]; view.layer.masksToBounds = YES;
            [view setTarget:parentView.targetSnapshot]; [panel orderFrontRegardless];
        }
    }
    for (NSString *name in self.popups.allKeys) if (![open containsObject:name]) { NSPanel *panel = self.popups[name]; [panel.parentWindow removeChildWindow:panel]; [panel close]; [self.popups removeObjectForKey:name]; emit(@"popup.closed", @{@"item":name}); }
}
@end

static BBApp *delegate;
NSDictionary *bb_utility_bar(NSView *anchor) { return [(BBView *)anchor snapshot][@"bar"]; }
NSView *bb_utility_anchor(NSString *item, NSUInteger display, NSRect *rect) {
    for (NSPanel *panel in delegate.panels) {
        if (!panel.visible) continue;
        BBView *view=content(panel);
        if (display && view.screenIndex!=display) continue;
        for (NSDictionary *entry in view.layout) if ([entry[@"item"][@"name"] isEqual:item]) { *rect=[entry[@"rect"] rectValue]; return view; }
        if ([view.overflowItems containsObject:item]) { [view.overflowPopover close]; *rect=view.overflowButton.frame; return view; }
    }
    return nil;
}
void bb_alias_redraw(NSString *name) {
    for (NSPanel *panel in [delegate.panels arrayByAddingObjectsFromArray:delegate.popups.allValues ?: @[]]) {
        if (!panel.isVisible) continue;
        BBView *view = content(panel);
        for (NSDictionary *entry in view.layout) if ([entry[@"item"][@"name"] isEqual:name] || [entry[@"item"][@"image"] isEqual:name]) {
            [view rebuild]; [view setNeedsDisplay:YES]; break;
        }
    }
}
static NSDictionary *decode(const char *json) {
    if (!json) return nil;
    NSData *data = [[NSString stringWithUTF8String:json] dataUsingEncoding:NSUTF8StringEncoding];
    return [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
}

void barbar_run(const char *json) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        delegate = [BBApp new];
        delegate.snapshot = decode(json);
        NSApp.delegate = delegate;
        [NSApp run];
        if (delegate.observingPresentation) { delegate.observingPresentation = NO; [NSApp removeObserver:delegate forKeyPath:@"currentSystemPresentationOptions" context:&presentationContext]; }
        bb_desktop_stop();
        bb_media_stop();
        bb_sensors_stop();
        for (NSPanel *panel in delegate.panels) [panel close];
        for (NSPanel *panel in delegate.popups.allValues) [panel close];
        if (delegate.outsideMonitor) [NSEvent removeMonitor:delegate.outsideMonitor];
        if (delegate.localMonitor) [NSEvent removeMonitor:delegate.localMonitor];
        [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:delegate];
        [NSNotificationCenter.defaultCenter removeObserver:delegate];
        delegate = nil;
    }
}

void barbar_update(const char *json) {
    @autoreleasepool {
        NSDictionary *snapshot = decode(json);
        dispatch_async(dispatch_get_main_queue(), ^{ if (delegate && snapshot) [delegate apply:snapshot]; });
    }
}

void barbar_stop(void) {
    bb_fans_close();
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp stop:nil];
        // Wake AppKit so stop also works when the event queue is idle.
        [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:YES];
    });
}
