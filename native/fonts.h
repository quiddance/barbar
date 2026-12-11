#import <AppKit/AppKit.h>

static inline NSImage *bb_symbol(NSString *name) {
    NSUInteger wifiLevel = [@[@"wifi.level.0", @"wifi.level.1", @"wifi.level.2", @"wifi.level.3"] indexOfObject:name];
    if (wifiLevel != NSNotFound)
        return [NSImage imageWithSystemSymbolName:@"wifi" variableValue:wifiLevel / 3.0 accessibilityDescription:nil];
    NSArray *levels = @[@"battery.level.0", @"battery.level.1", @"battery.level.2", @"battery.level.3", @"battery.level.4", @"battery.level.5"];
    NSUInteger level = [levels indexOfObject:name];
    if (level != NSNotFound) {
        NSImage *image = [NSImage imageWithSize:NSMakeSize(28,14) flipped:NO drawingHandler:^BOOL(NSRect rect) {
            [NSColor.blackColor set];
            NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0.75,0.75,24.5,12.5) xRadius:2.5 yRadius:2.5];
            outline.lineWidth = 1.5; [outline stroke];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(26,4.5,2,5) xRadius:1 yRadius:1] fill];
            for (NSUInteger cell = 0; cell < level; cell++)
                [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(3 + cell * 4,3,3,8) xRadius:0.5 yRadius:0.5] fill];
            return YES;
        }];
        image.template = YES;
        return image;
    }
    return [name isEqual:@"bluetooth"] ? [NSImage imageNamed:NSImageNameBluetoothTemplate]
        : [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
}

// Accept both the family names shown in Font Book and PostScript face names.
static inline NSFont *bb_font(NSString *name, CGFloat size) {
    return [NSFont fontWithName:name size:size]
        ?: [NSFontManager.sharedFontManager fontWithFamily:name traits:0 weight:5 size:size]
        ?: [NSFont systemFontOfSize:size weight:NSFontWeightMedium];
}
