#import "../native/bar.m"
#include <assert.h>

void barbar_event(const char *json) {}
// Standalone drawing checks never start the daemon's settings controller.
char *barbar_settings_request(const char *request) { abort(); }
void barbar_settings_free(char *value) { abort(); }

@interface MeasuredView : BBView
@property NSUInteger measurements;
@end
@implementation MeasuredView
- (CGFloat)width:(NSDictionary *)item { self.measurements++; return [super width:item]; }
@end

static NSDictionary *snapshot(NSString *foreground, BOOL scrolling) {
    return @{@"bar":@{@"font":@"Helvetica", @"font_size":@12, @"foreground":foreground,
        @"background":@"#00000000", @"position":@"top", @"height":@32, @"gap":@6, @"padding":@10},
        @"items":@[@{@"name":@"cpu", @"position":@"left", @"icon":@"symbol:cpu",
            @"label":scrolling ? @"A long scrolling label that exceeds the item width" : @"32%",
            @"drawing":@YES, @"opacity":@1, @"image_size":@18, @"width":scrolling ? @60 : @0,
            @"padding_left":@8, @"padding_right":@8, @"icon_style":@{},
            @"label_style":@{@"scroll":@(scrolling)}}], @"animations":@[]};
}

static void paint(BBView *view) {
    NSImage *canvas = [[NSImage alloc] initWithSize:view.bounds.size];
    [canvas lockFocusFlipped:YES];
    [view drawRect:view.bounds];
    [canvas unlockFocus];
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        BOOL reducedMotion = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
        NSDictionary *bar = snapshot(@"#ff0000", NO)[@"bar"];
        NSDictionary *red = textAttributes(@{}, bar, NSColor.redColor);
        NSDictionary *blue = textAttributes(@{@"color":@"#0000ff", @"size":@24, @"align":@"right"}, bar, NSColor.redColor);
        assert([red[NSForegroundColorAttributeName] isEqual:NSColor.redColor]);
        assert([blue[NSForegroundColorAttributeName] isEqual:color(@"#0000ff")]);
        assert([blue[NSFontAttributeName] pointSize] == 24);
        assert([blue[NSParagraphStyleAttributeName] alignment] == NSTextAlignmentRight);
        assert([red[NSFontAttributeName] pointSize] == 12);
        assert([red[NSParagraphStyleAttributeName] alignment] == NSTextAlignmentLeft);

        MeasuredView *view = [[MeasuredView alloc] initWithFrame:NSMakeRect(0, 0, 360, 32)];
        [view setTarget:snapshot(@"#ff0000", NO)];
        assert(view.measurements == 1);
        assert(!view.scrolling && !view.frameTimer);
        paint(view);
        NSImage *redIcon = [view.images objectForKey:@[@"symbol:cpu", color(@"#ff0000")]];
        assert(redIcon);
        paint(view);
        assert(([view.images objectForKey:@[@"symbol:cpu", color(@"#ff0000")]] == redIcon));
        [view setTarget:snapshot(@"#0000ff", NO)];
        paint(view);
        NSImage *blueIcon = [view.images objectForKey:@[@"symbol:cpu", color(@"#0000ff")]];
        assert(blueIcon && blueIcon != redIcon);
        [view setTarget:snapshot(@"#0000ff", YES)];
        assert(view.scrolling && (view.frameTimer != nil) == !reducedMotion);
        [view setTarget:snapshot(@"#0000ff", NO)];
        assert(!view.scrolling && !view.frameTimer);
        NSMutableDictionary *animated = [snapshot(@"#0000ff", NO) mutableCopy];
        NSDictionary *item = animated[@"items"][0];
        NSMutableDictionary *target = [item mutableCopy]; target[@"label"] = @"80%";
        animated[@"animations"] = @[@{@"id":@1, @"item":@"cpu", @"from":item, @"to":target,
            @"duration_ms":@100, @"easing":@"linear", @"queue":@NO}];
        [view setTarget:animated];
        assert((view.transitions.count > 0) == !reducedMotion && (view.frameTimer != nil) == !reducedMotion);
        [view setTarget:snapshot(@"#0000ff", NO)];
        assert(!view.transitions.count && !view.frameTimer);
        puts("Native render checks passed: theme changes, symbol reuse, layout measurement, timers, and animations");
    }
}
