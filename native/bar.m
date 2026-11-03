#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

extern void barbar_event(const char *json);

static void emit(NSString *name, NSDictionary *data) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:@{@"name":name, @"data":data} options:0 error:nil];
    if (json) barbar_event([[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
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

@class BBView;
@interface BBAccessible : NSAccessibilityElement
@property NSDictionary *item;
@property (weak) BBView *owner;
@end

@interface BBView : NSView
@property NSDictionary *snapshot;
@property NSScreen *screen;
@property NSUInteger screenIndex;
@property NSMutableArray<NSDictionary *> *layout;
@property NSMutableDictionary<NSString *, NSImage *> *images;
@property NSMutableArray *accessible;
@property NSString *hovered;
- (void)rebuild;
- (void)click:(NSDictionary *)item event:(NSEvent *)event rect:(NSRect)rect;
@end

@implementation BBAccessible
- (BOOL)accessibilityPerformPress {
    [self.owner click:self.item event:nil rect:NSZeroRect];
    return YES;
}
@end

@implementation BBView
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _layout = [NSMutableArray new];
        _images = [NSMutableDictionary new];
        _accessible = [NSMutableArray new];
    }
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)isAccessibilityElement { return NO; }
- (NSArray *)accessibilityChildren { return self.accessible; }
- (NSFont *)font {
    NSDictionary *bar = self.snapshot[@"bar"];
    return [NSFont fontWithName:bar[@"font"] size:[bar[@"font_size"] doubleValue]]
        ?: [NSFont systemFontOfSize:[bar[@"font_size"] doubleValue] weight:NSFontWeightMedium];
}
- (NSString *)text:(NSDictionary *)item {
    NSString *icon = item[@"icon"];
    if ([icon hasPrefix:@"app:"]) icon = @"";
    NSString *label = item[@"label"];
    if (icon.length && label.length) return [NSString stringWithFormat:@"%@  %@", icon, label];
    return icon.length ? icon : label;
}
- (CGFloat)width:(NSDictionary *)item {
    CGFloat fixed = [item[@"width"] doubleValue];
    if (fixed > 0) return fixed;
    if (![item[@"kind"] isEqual:@"item"]) return 90;
    CGFloat image = [item[@"icon"] hasPrefix:@"app:"] ? 22 : 0;
    return MIN(320, MAX(24, [[self text:item] sizeWithAttributes:@{NSFontAttributeName:self.font}].width + 16 + image));
}
- (void)rebuild {
    // shortcut: rebuild changed snapshots; cache layout when native profiling warrants it.
    [self.layout removeAllObjects];
    [self.accessible removeAllObjects];
    NSDictionary *bar = self.snapshot[@"bar"];
    CGFloat gap = [bar[@"gap"] doubleValue];
    CGFloat pad = [bar[@"padding"] doubleValue];
    CGFloat height = self.bounds.size.height;
    CGFloat notchL = -1, notchR = -1;
    if ([bar[@"position"] isEqual:@"top"] && self.screen.safeAreaInsets.top > 0 && [bar[@"offset"] doubleValue] < self.screen.safeAreaInsets.top) {
        notchL = NSMaxX(self.screen.auxiliaryTopLeftArea) - self.window.frame.origin.x - 6;
        notchR = NSMinX(self.screen.auxiliaryTopRightArea) - self.window.frame.origin.x + 6;
    }
    NSMutableDictionary<NSString *, NSMutableArray *> *groups = [NSMutableDictionary new];
    for (NSString *position in @[@"left", @"right", @"center", @"notch_left", @"notch_right"]) groups[position] = [NSMutableArray new];
    for (NSDictionary *item in self.snapshot[@"items"]) {
        if ([item[@"kind"] isEqual:@"bracket"]) continue;
        NSUInteger display = [item[@"display"] unsignedIntegerValue];
        if (![item[@"drawing"] boolValue] || (display && display != self.screenIndex)) continue;
        [groups[item[@"position"]] addObject:item];
    }
    CGFloat left = pad, right = self.bounds.size.width - pad;
    CGFloat rightWidth = 0, centerWidth = 0;
    for (NSDictionary *item in groups[@"right"]) rightWidth += [self width:item] + gap;
    for (NSDictionary *item in groups[@"center"]) centerWidth += [self width:item] + gap;
    for (NSString *position in @[@"left", @"right", @"notch_left", @"notch_right", @"center"]) {
        NSArray *items = groups[position];
        CGFloat total = 0, capacity = 0;
        for (NSDictionary *item in items) {
            CGFloat width = [self width:item];
            total += width + gap;
            if ([item[@"width"] doubleValue] == 0) capacity += MAX(0, width - 24);
        }
        total = MAX(0, total - gap);
        CGFloat available = total;
        if ([position isEqual:@"left"]) {
            CGFloat edge = notchL >= 0 ? notchL : centerWidth > 0 ? (self.bounds.size.width - centerWidth) / 2 - gap : right - rightWidth;
            available = MAX(0, edge - pad);
        }
        if ([position isEqual:@"right"] && notchR >= 0) available = MAX(0, right - notchR);
        CGFloat reduction = capacity > 0 ? MIN(1, MAX(0, (total - available) / capacity)) : 0;
        total -= capacity * reduction;
        CGFloat x = left;
        if ([position isEqual:@"right"]) x = right - total;
        if ([position isEqual:@"center"]) {
            x = (self.bounds.size.width - total) / 2;
            if (notchL >= 0) x = (notchR + right - total) / 2;
        }
        if ([position isEqual:@"notch_left"]) x = (notchL >= 0 ? notchL : self.bounds.size.width / 2) - total;
        if ([position isEqual:@"notch_right"]) x = notchR >= 0 ? notchR : self.bounds.size.width / 2;
        for (NSDictionary *item in items) {
            CGFloat width = [self width:item];
            if ([item[@"width"] doubleValue] == 0) width -= MAX(0, width - 24) * reduction;
            NSRect rect = NSMakeRect(x, 3, width, height - 6);
            BOOL fits = x >= pad && NSMaxX(rect) <= self.bounds.size.width - pad;
            if (notchL >= 0 && NSMaxX(rect) > notchL && x < notchR) fits = NO;
            for (NSDictionary *entry in self.layout) {
                if (NSIntersectsRect(NSInsetRect(rect, -gap / 2, 0), [entry[@"rect"] rectValue])) fits = NO;
            }
            if (fits) {
                [self.layout addObject:@{@"item":item, @"rect":[NSValue valueWithRect:rect]}];
                BBAccessible *a = [BBAccessible new];
                a.owner = self;
                a.item = item;
                a.accessibilityParent = self;
                a.accessibilityRole = NSAccessibilityButtonRole;
                a.accessibilityEnabled = YES;
                a.accessibilityLabel = [self text:item];
                a.accessibilityValue = [item[@"highlight"] boolValue] ? @"selected" : @"";
                a.accessibilityFrame = [self.window convertRectToScreen:[self convertRect:rect toView:nil]];
                [self.accessible addObject:a];
            }
            x += width + gap;
        }
        if ([position isEqual:@"left"]) left = x;
        if ([position isEqual:@"right"]) right -= total + gap;
    }
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    NSDictionary *bar = self.snapshot[@"bar"];
    [color(bar[@"background"]) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:[bar[@"corner_radius"] doubleValue] yRadius:[bar[@"corner_radius"] doubleValue]] fill];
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
            [color(group[@"background"]) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:bounds xRadius:6 yRadius:6] fill];
        }
    }
    for (NSDictionary *entry in self.layout) {
        NSDictionary *item = entry[@"item"];
        NSRect rect = [entry[@"rect"] rectValue];
        BOOL highlight = [item[@"highlight"] boolValue];
        BOOL hover = [item[@"name"] isEqual:self.hovered];
        if (highlight || hover || [item[@"background"] isKindOfClass:NSString.class]) {
            NSColor *bg = highlight ? [color(bar[@"accent"]) colorWithAlphaComponent:0.2]
                : hover ? [NSColor.whiteColor colorWithAlphaComponent:0.06] : color(item[@"background"]);
            [bg setFill];
            [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:6 yRadius:6] fill];
        }
        NSColor *fg = highlight ? color(bar[@"accent"]) : color([item[@"color"] isKindOfClass:NSString.class] ? item[@"color"] : bar[@"foreground"]);
        NSRect textRect = NSInsetRect(rect, 8, 0);
        if ([item[@"kind"] isEqual:@"graph"]) {
            NSArray *samples = item[@"samples"];
            if (samples.count > 1) {
                NSBezierPath *path = [NSBezierPath bezierPath];
                for (NSUInteger i = 0; i < samples.count; i++) {
                    NSPoint p = NSMakePoint(NSMinX(textRect) + i * textRect.size.width / (samples.count - 1), NSMaxY(textRect) - 3 - [samples[i] doubleValue] * (textRect.size.height - 6));
                    if (i == 0) [path moveToPoint:p]; else [path lineToPoint:p];
                }
                [fg setStroke]; path.lineWidth = 1.5; [path stroke];
            }
            continue;
        }
        if ([item[@"kind"] isEqual:@"slider"]) {
            NSRect track = NSMakeRect(textRect.origin.x, NSMidY(rect) - 2, textRect.size.width, 4);
            [[fg colorWithAlphaComponent:0.2] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:track xRadius:2 yRadius:2] fill];
            track.size.width *= [item[@"value"] doubleValue];
            [fg setFill]; [[NSBezierPath bezierPathWithRoundedRect:track xRadius:2 yRadius:2] fill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMaxX(track) - 4, NSMidY(rect) - 4, 8, 8)] fill];
            continue;
        }
        if ([item[@"icon"] hasPrefix:@"app:"]) {
            NSString *bundle = [item[@"icon"] substringFromIndex:4];
            NSImage *image = self.images[bundle];
            if (!image) {
                NSURL *url = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:bundle];
                if (url) { image = [NSWorkspace.sharedWorkspace iconForFile:url.path]; self.images[bundle] = image; }
            }
            if (image) [image drawInRect:NSMakeRect(textRect.origin.x, NSMidY(rect) - 8, 16, 16) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
            textRect.origin.x += 22; textRect.size.width -= 22;
        }
        NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
        style.lineBreakMode = NSLineBreakByTruncatingTail;
        NSDictionary *attrs = @{NSFontAttributeName:self.font, NSForegroundColorAttributeName:fg, NSParagraphStyleAttributeName:style};
        textRect.origin.y = NSMidY(rect) - self.font.pointSize * 0.65;
        textRect.size.height = self.font.pointSize * 1.5;
        [[self text:item] drawInRect:textRect withAttributes:attrs];
    }
}
- (NSDictionary *)hit:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    for (NSDictionary *entry in self.layout) if (NSPointInRect(point, [entry[@"rect"] rectValue])) return entry;
    return nil;
}
- (void)click:(NSDictionary *)item event:(NSEvent *)event rect:(NSRect)rect {
    NSUInteger button = event ? event.buttonNumber : 0;
    if (button == 1 && [item[@"popup"] count]) {
        NSMenu *menu = [NSMenu new];
        NSUInteger index = 0;
        for (NSString *label in item[@"popup"]) {
            NSMenuItem *option = [[NSMenuItem alloc] initWithTitle:label action:@selector(menuAction:) keyEquivalent:@""];
            option.target = self;
            option.representedObject = @{@"item":item[@"name"], @"index":@(index++)};
            [menu addItem:option];
        }
        [NSMenu popUpContextMenu:menu withEvent:event forView:self];
    }
    emit(@"mouse.clicked", @{@"item":item[@"name"], @"button":@(button), @"modifiers":@(event.modifierFlags), @"display":@(self.screenIndex)});
}
- (void)menuAction:(NSMenuItem *)sender { emit(@"popup.selected", sender.representedObject); }
- (void)mouseUp:(NSEvent *)event {
    NSDictionary *entry = [self hit:event];
    if (entry) [self click:entry[@"item"] event:event rect:[entry[@"rect"] rectValue]];
}
- (void)rightMouseUp:(NSEvent *)event { [self mouseUp:event]; }
- (void)otherMouseUp:(NSEvent *)event { [self mouseUp:event]; }
- (void)mouseDown:(NSEvent *)event { [self mouseDragged:event]; }
- (void)mouseDragged:(NSEvent *)event {
    NSDictionary *entry = [self hit:event];
    if ([entry[@"item"][@"kind"] isEqual:@"slider"]) {
        NSRect rect = NSInsetRect([entry[@"rect"] rectValue], 8, 0);
        NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
        double value = MAX(0, MIN(1, (p.x - rect.origin.x) / MAX(1, rect.size.width)));
        emit(@"slider.changed", @{@"item":entry[@"item"][@"name"], @"value":@(value)});
    }
}
- (void)scrollWheel:(NSEvent *)event {
    NSDictionary *entry = [self hit:event];
    if (entry) emit(@"mouse.scrolled", @{@"item":entry[@"item"][@"name"], @"delta":@(event.scrollingDeltaY), @"display":@(self.screenIndex)});
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *area in self.trackingAreas) [self removeTrackingArea:area];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (void)mouseMoved:(NSEvent *)event {
    NSString *name = [self hit:event][@"item"][@"name"];
    if (![name isEqual:self.hovered]) {
        if (self.hovered) emit(@"mouse.exited", @{@"item":self.hovered});
        self.hovered = name;
        if (name) emit(@"mouse.entered", @{@"item":name});
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseExited:(NSEvent *)event {
    if (self.hovered) emit(@"mouse.exited", @{@"item":self.hovered});
    self.hovered = nil;
    [self setNeedsDisplay:YES];
}
@end

@interface BBApp : NSObject <NSApplicationDelegate>
@property NSDictionary *snapshot;
@property NSMutableArray<NSPanel *> *panels;
- (void)apply:(NSDictionary *)snapshot;
@end

@implementation BBApp
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSNotificationCenter *workspace = NSWorkspace.sharedWorkspace.notificationCenter;
    [workspace addObserver:self selector:@selector(frontApp:) name:NSWorkspaceDidActivateApplicationNotification object:nil];
    [workspace addObserver:self selector:@selector(sleep:) name:NSWorkspaceWillSleepNotification object:nil];
    [workspace addObserver:self selector:@selector(wake:) name:NSWorkspaceDidWakeNotification object:nil];
    [workspace addObserver:self selector:@selector(space:) name:NSWorkspaceActiveSpaceDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(screens:) name:NSApplicationDidChangeScreenParametersNotification object:nil];
    [self apply:self.snapshot];
    NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
    emit(@"front_app.changed", @{@"name":app.localizedName ?: @"", @"bundle_id":app.bundleIdentifier ?: @""});
}
- (void)frontApp:(NSNotification *)note {
    NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
    emit(@"front_app.changed", @{@"name":app.localizedName ?: @"", @"bundle_id":app.bundleIdentifier ?: @""});
}
- (void)sleep:(NSNotification *)note { emit(@"system.sleep", @{}); }
- (void)wake:(NSNotification *)note { emit(@"system.woke", @{}); }
- (void)space:(NSNotification *)note { emit(@"space.changed", @{}); }
- (void)screens:(NSNotification *)note { [self apply:self.snapshot]; emit(@"display.changed", @{}); }
- (void)apply:(NSDictionary *)snapshot {
    self.snapshot = snapshot;
    NSArray<NSScreen *> *screens = NSScreen.screens;
    NSDictionary *bar = snapshot[@"bar"];
    NSUInteger count = [bar[@"displays"] isEqual:@"main"] ? MIN(1, screens.count) : screens.count;
    if (!self.panels) self.panels = [NSMutableArray new];
    while (self.panels.count > count) { [self.panels.lastObject close]; [self.panels removeLastObject]; }
    while (self.panels.count < count) {
        NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSZeroRect styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
        panel.level = NSStatusWindowLevel;
        panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorStationary;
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
        NSRect frame = screen.frame;
        CGFloat margin = [bar[@"margin"] doubleValue], height = [bar[@"height"] doubleValue], offset = [bar[@"offset"] doubleValue];
        CGFloat y = [bar[@"position"] isEqual:@"top"] ? NSMaxY(frame) - height - offset : NSMinY(frame) + offset;
        NSPanel *panel = self.panels[i];
        [panel setFrame:NSMakeRect(NSMinX(frame) + margin, y, MAX(1, frame.size.width - 2 * margin), height) display:NO];
        BBView *view = (BBView *)panel.contentView;
        if (view.snapshot && [bar[@"animation_ms"] unsignedIntegerValue] && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
            CATransition *transition = [CATransition animation];
            transition.type = kCATransitionFade;
            transition.duration = [bar[@"animation_ms"] doubleValue] / 1000.0;
            [view.layer addAnimation:transition forKey:@"content"];
        }
        view.snapshot = snapshot; view.screen = screen; view.screenIndex = i + 1;
        [view rebuild];
        if ([bar[@"hidden"] boolValue]) [panel orderOut:nil]; else [panel orderFrontRegardless];
    }
}
@end

static BBApp *delegate;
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
        for (NSPanel *panel in delegate.panels) [panel close];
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
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp stop:nil];
        // Wake AppKit so stop also works when the event queue is idle.
        [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:YES];
    });
}
