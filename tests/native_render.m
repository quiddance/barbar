#import "../native/bar.m"
#import "../native/layout_settings.m"
#import "../native/icon_picker.m"
#include <assert.h>

void barbar_event(const char *json) {}
// Standalone drawing checks never start the daemon's settings controller.
char *barbar_settings_request(const char *request) { abort(); }
void barbar_settings_free(char *value) { abort(); }
const unsigned char BARBAR_APP_ICON[] = {0};
const size_t BARBAR_APP_ICON_LEN = 0;

@interface AnchorPanel : NSPanel
@end
@implementation AnchorPanel
- (BOOL)isVisible { return YES; }
@end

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
static NSBitmapImageRep *paintText(NSString *text, NSDictionary *style, CGFloat x, CGFloat width, double elapsed) {
    NSImage *canvas = [[NSImage alloc] initWithSize:NSMakeSize(216,40)];
    [canvas lockFocusFlipped:YES];
    drawText(text, style, @{@"font":@"Helvetica",@"font_size":@14}, NSColor.whiteColor, NSMakeRect(x,8,width,24), elapsed);
    [canvas unlockFocus];
    return [[NSBitmapImageRep alloc] initWithData:canvas.TIFFRepresentation];
}
static BOOL sameTextRegion(NSBitmapImageRep *a, NSBitmapImageRep *b, CGFloat x, CGFloat width) {
    CGFloat scale = a.pixelsWide / 216.;
    for (NSInteger px=ceil(x*scale); px<floor((x+width)*scale); px++)
        for (NSInteger py=0; py<a.pixelsHigh; py++)
            if (fabs([a colorAtX:px y:py].alphaComponent - [b colorAtX:px y:py].alphaComponent) > 0.01) return NO;
    return YES;
}
static NSColor *samplePaint(BBView *view, NSPoint point) {
    NSImage *canvas=[[NSImage alloc] initWithSize:view.bounds.size];
    [canvas lockFocusFlipped:YES]; [view drawRect:view.bounds]; [canvas unlockFocus];
    NSBitmapImageRep *pixels=[[NSBitmapImageRep alloc] initWithData:canvas.TIFFRepresentation];
    return [[pixels colorAtX:point.x*pixels.pixelsWide/view.bounds.size.width y:point.y*pixels.pixelsHigh/view.bounds.size.height] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
}

@interface NotchedScreen : NSObject
@end
@implementation NotchedScreen
- (NSEdgeInsets)safeAreaInsets { return NSEdgeInsetsMake(32,0,0,0); }
- (NSRect)auxiliaryTopLeftArea { return NSMakeRect(0,0,460,32); }
- (NSRect)auxiliaryTopRightArea { return NSMakeRect(540,0,460,32); }
@end

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        BOOL reducedMotion = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
        {
            assert(textScrollOffset(280,0)==0 && textScrollOffset(280,1.2)==0);
            assert(textScrollOffset(280,6.2)==140);
            assert(textScrollOffset(280,11.2)==280 && textScrollOffset(280,12)==280);
            assert(fabs(textScrollOffset(280,17.4)-140)<0.001);
            assert(textScrollOffset(280,22.4)==0 && textScrollOffset(0,100)==0);
            NSDictionary *style=@{@"scroll":@YES,@"max_chars":@4};
            NSString *title=@"Artist · A long title with emoji 🎵 and a final ending";
            NSDictionary *attributes=textAttributes(style,@{@"font":@"Helvetica",@"font_size":@14},NSColor.whiteColor);
            CGFloat overflow=[title sizeWithAttributes:attributes].width-200;
            CGFloat ellipsis=ceil([@"…" sizeWithAttributes:attributes].width);
            NSBitmapImageRep *start=paintText(title,style,8,200,0);
            NSBitmapImageRep *middle=paintText(title,style,8,200,1.2+overflow/56);
            NSBitmapImageRep *end=paintText(title,style,8,200,1.2+overflow/28);
            NSBitmapImageRep *left=paintText(@"…",@{},8,ellipsis,0), *right=paintText(@"…",@{},208-ellipsis,ellipsis,0);
            if (!reducedMotion) {
                assert(!sameTextRegion(start,left,8,ellipsis) && sameTextRegion(start,right,208-ellipsis,ellipsis));
                assert(sameTextRegion(middle,left,8,ellipsis) && sameTextRegion(middle,right,208-ellipsis,ellipsis));
                assert(sameTextRegion(end,left,8,ellipsis) && !sameTextRegion(end,right,208-ellipsis,ellipsis));
                assert(!sameTextRegion(start,end,8,200));
            } else assert(sameTextRegion(start,end,8,200));
            assert(sameTextRegion(paintText(@"Short",style,8,200,0),paintText(@"Short",style,8,200,7),8,200));
            paintText(title,style,8,8,7);
            puts("Text scrolling checks passed: endpoint pauses, reverse travel, clipped-edge ellipses, full title, short labels and narrow bounds");
        }
        assert(iconTextWidth(@"", @{}, @{@"font":@"Helvetica",@"font_size":@12})==0);
        assert(isfinite(iconTextWidth(@" ", @{}, @{@"font":@"Helvetica",@"font_size":@12})));
        NSFont *nerd=[NSFont fontWithName:@"FiraCodeNF-Bold" size:16];
        if (nerd) {
            NSDictionary *style=@{@"font":@"FiraCodeNF-Bold",@"size":@16};
            for (NSString *icon in @[@"",@"",@""]) {
                CGFloat measured=iconTextWidth(icon,style,@{});
                CTLineRef line=CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:icon attributes:@{NSFontAttributeName:nerd}]);
                assert(measured >= CGRectGetMaxX(CTLineGetBoundsWithOptions(line,kCTLineBoundsUseGlyphPathBounds)));
                assert(measured > [icon sizeWithAttributes:@{NSFontAttributeName:nerd}].width);
                CFRelease(line);
            }
        }

        __block NSDictionary *layoutChange;
        BBLayoutEditor *editor = (BBLayoutEditor *)bb_layout_settings_view(@[
            @{@"item":@{@"name":@"clock",@"position":@"right"},@"order":@0},
            @{@"item":@{@"name":@"cpu",@"position":@"right"},@"order":@1},
            @{@"item":@{@"name":@"popup",@"position":@"popup"},@"order":@2}],
            @{@"cpu":@{@"drawing":@NO}}, @[@"cpu",@"clock"], nil, ^(NSDictionary *change) { layoutChange = change; });
        assert(editor.lanes[@"right"].count == 2 && editor.tables.count == 5);
        assert([editor.lanes[@"right"][0][@"name"] isEqual:@"cpu"] && ![editor.lanes[@"right"][0][@"visible"] boolValue]);
        [editor move:@"clock" to:@"left" row:0];
        assert([layoutChange[@"position"] isEqual:@"left"] && [layoutChange[@"layout"] isEqual:(@[@"clock",@"cpu"])]);
        [editor move:@"clock" to:@"right" row:2];
        [editor move:@"cpu" to:@"right" row:2];
        assert([layoutChange[@"layout"] isEqual:(@[@"clock",@"cpu"])] && editor.lanes[@"right"].count == 2);
        NSButton *show = [NSButton checkboxWithTitle:@"" target:nil action:nil]; show.identifier = @"cpu"; show.state = NSControlStateValueOn;
        [editor toggleWidget:show]; assert(layoutChange[@"drawing"] == NSNull.null);
        assert(editor.notchRow.hidden);
        [editor move:@"cpu" to:@"notch_left" row:0];
        assert(!editor.notchRow.hidden && editor.lanes[@"notch_left"].count == 1);
        [editor editAppearance:nil]; assert([layoutChange[@"selected"] isEqual:@"cpu"] && [layoutChange[@"edit"] boolValue]);
        BBIconPicker *picker = [BBIconPicker new]; picker.search.stringValue = @"clock"; [picker filter];
        assert(picker.results.count > 0 && [picker.results[0][@"icon"] isEqual:@"symbol:clock"]);
        [picker collectionView:picker.collection didSelectItemsAtIndexPaths:[NSSet setWithObject:[NSIndexPath indexPathForItem:0 inSection:0]]];
        assert(picker.use.enabled);
        BBIconCell *cell = (BBIconCell *)[picker collectionView:picker.collection itemForRepresentedObjectAtIndexPath:[NSIndexPath indexPathForItem:0 inSection:0]];
        assert([cell.button accessibilityPerformPress]);
        assert([cell.button accessibilityPerformPress] && cell.button.state == NSControlStateValueOn);
        assert([picker.selection[@"icon"] isEqual:@"symbol:clock"] && picker.collection.selectionIndexPaths.count == 1);
        picker.search.stringValue = @"bluetooth"; [picker filter];
        assert([picker.results[0][@"icon"] isEqual:@"symbol:bluetooth"] && bb_symbol(@"bluetooth"));
        cell = (BBIconCell *)[picker collectionView:picker.collection itemForRepresentedObjectAtIndexPath:[NSIndexPath indexPathForItem:0 inSection:0]];
        assert(cell.button.image && [cell.button accessibilityPerformPress] && picker.use.enabled);
        for (NSUInteger index=1; index<picker.source.numberOfItems; index++) {
            [picker.source selectItemAtIndex:index]; picker.search.stringValue = @""; [picker sourceChanged:nil];
            assert(picker.results.count > 0 && picker.results[0][@"font"]);
            NSData *glyph = [picker.results[0][@"icon"] dataUsingEncoding:NSUTF32LittleEndianStringEncoding];
            assert(glyph.length == 4);
        }
        puts("Native Settings checks passed: layout order, cross-column moves, visibility, SF Symbols, installed font glyphs");
        NSDictionary *bar = snapshot(@"#ff0000", NO)[@"bar"];
        NSDictionary *red = textAttributes(@{}, bar, NSColor.redColor);
        NSDictionary *blue = textAttributes(@{@"color":@"#0000ff", @"size":@24, @"align":@"right"}, bar, NSColor.redColor);
        assert([red[NSForegroundColorAttributeName] isEqual:NSColor.redColor]);
        assert([blue[NSForegroundColorAttributeName] isEqual:color(@"#0000ff")]);
        assert([blue[NSFontAttributeName] pointSize] == 24);
        assert([blue[NSParagraphStyleAttributeName] alignment] == NSTextAlignmentRight);
        assert([red[NSFontAttributeName] pointSize] == 12);
        assert([red[NSParagraphStyleAttributeName] alignment] == NSTextAlignmentLeft);
        {
            BBView *view=[[BBView alloc] initWithFrame:NSMakeRect(0,0,320,52)];
            NSMutableDictionary *data=[snapshot(@"#ffffff",NO) mutableCopy];
            NSMutableDictionary *row=[data[@"items"][0] mutableCopy];
            row[@"name"]=@"wifi.network.1"; row[@"icon"]=@"✓"; row[@"label"]=@"A very long network name that needs truncation"; row[@"detail"]=@"-42 dBm";
            row[@"icon_style"]=@{@"width":@14,@"font":@"Helvetica"}; row[@"clickable"]=@NO; row[@"hoverable"]=@YES; row[@"hover_color"]=@"#ffffff40"; row[@"corner_radius"]=@0;
            data[@"bar"]=[data[@"bar"] mutableCopy]; data[@"bar"][@"background"]=@"#000000";
            data[@"items"]=@[row]; view.popupItems=@[row[@"name"]]; [view setTarget:data];
            CGFloat checked=[view width:row]; row[@"icon"]=@""; assert([view width:row]==checked);
            NSRect label=NSMakeRect(28,0,270,32); NSRect detail=detailRect(row,data[@"bar"],&label);
            assert(NSMaxX(detail)==298 && NSMaxX(label)+10<=NSMinX(detail));
            row[@"detail"]=@"-100 dBm"; NSRect secondLabel=NSMakeRect(28,0,270,32); NSRect secondDetail=detailRect(row,data[@"bar"],&secondLabel);
            assert(NSMaxX(secondDetail)==NSMaxX(detail));
            NSColor *before=samplePaint(view,NSMakePoint(13,26)); view.hovered=row[@"name"];
            NSColor *after=samplePaint(view,NSMakePoint(13,26)); assert(after.redComponent>before.redComponent+0.15);
            assert([view.accessible.firstObject accessibilityRole]==NSAccessibilityStaticTextRole);
            assert([[view text:row] containsString:@"-100 dBm"]);
            puts("Wi-Fi row checks passed: fixed checkmark column, trailing detail alignment, passive hover highlight, accessible signal strength");
        }


        {
            BBView *overflow=[[BBView alloc] initWithFrame:NSMakeRect(0,0,180,32)];
            NSMutableDictionary *data=[snapshot(@"#ffffff",NO) mutableCopy];
            NSMutableDictionary *a=[data[@"items"][0] mutableCopy]; a[@"name"]=@"a"; a[@"width"]=@90;
            NSMutableDictionary *b=[a mutableCopy]; b[@"name"]=@"b";
            NSMutableDictionary *c=[a mutableCopy]; c[@"name"]=@"c"; c[@"collapsed"]=@YES;
            data[@"items"]=@[a,b,c]; [overflow setTarget:data];
            assert(!overflow.overflowButton.hidden && [overflow.overflowItems containsObject:@"b"] && [overflow.overflowItems containsObject:@"c"]);
            assert([overflow.overflowButton isKindOfClass:BBOverflowButton.class]);
            NSStackView *menu=[overflow menu:@[@{@"label":@"Choices",@"enabled":@YES,@"children":@[@{@"label":@"Disabled",@"enabled":@NO,@"checked":@YES}]}] item:@"a" path:@[]];
            BBMenuButton *parent=(BBMenuButton *)menu.arrangedSubviews.firstObject;
            BBMenuButton *child=(BBMenuButton *)parent.submenu.arrangedSubviews.firstObject;
            assert(parent.submenu.hidden && !child.enabled && [child.title hasPrefix:@"✓"]);
            assert(([child.payload[@"path"] isEqual:@[@0,@0]]));
            NSPanel *hoverHost=[[NSPanel alloc] initWithContentRect:NSMakeRect(100,100,180,32) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
            hoverHost.releasedWhenClosed=NO; hoverHost.contentView=overflow; [hoverHost orderFrontRegardless];
            NSEvent *enter=[NSEvent enterExitEventWithType:NSEventTypeMouseEntered location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:hoverHost.windowNumber context:nil eventNumber:0 trackingNumber:0 userData:NULL];
            [overflow.overflowButton mouseEntered:enter]; assert(overflow.overflowPopover.shown);
            [overflow.overflowPopover close]; [hoverHost close];
            [overflow setFrameSize:NSMakeSize(500,32)]; [overflow rebuild];
            assert([overflow.overflowItems isEqual:@[@"c"]]);
            c[@"drawing"]=@NO; [overflow setTarget:data]; assert(overflow.overflowButton.hidden);
            NSMutableDictionary *group=[a mutableCopy]; group[@"name"]=@"group"; group[@"kind"]=@"group"; group[@"width"]=@0; group[@"members"]=@[@"a",@"b"]; group[@"collapsed"]=@YES;
            c[@"drawing"]=@YES; data[@"items"]=@[group,a,b,c]; [overflow setTarget:data];
            assert(([overflow.overflowItems isEqual:@[@"group",@"c"]]));
            BBView *drawer=[[BBView alloc] initWithFrame:NSMakeRect(0,0,400,84)]; drawer.popupItems=overflow.overflowItems;
            [drawer setTarget:data]; assert(drawer.layout.count==4);
            NSRect secondRow=[drawer.layout.lastObject[@"rect"] rectValue]; assert(NSMaxY(secondRow)<=84);
            assert([[drawer.layout.lastObject[@"item"] objectForKey:@"name"] isEqual:@"c"]);
            BBApp *savedDelegate=delegate; delegate=[BBApp new];
            AnchorPanel *panel1=[AnchorPanel new], *panel2=[AnchorPanel new];
            BBView *first=[[BBView alloc] initWithFrame:NSMakeRect(0,0,500,32)]; first.screenIndex=1; [first setTarget:data]; panel1.contentView=first;
            BBView *second=[[BBView alloc] initWithFrame:NSMakeRect(0,0,500,32)]; second.screenIndex=2; [second setTarget:data]; panel2.contentView=second;
            delegate.panels=[@[panel1,panel2] mutableCopy]; NSRect anchor;
            assert(bb_utility_anchor(@"c",2,&anchor)==second);
            assert(NSEqualRects(anchor,second.overflowButton.frame));
            delegate=savedDelegate;
            puts("Overflow checks passed: automatic, manual, resize, hidden exclusion, grouped row spacing");
        }
        {
            BBView *padded = [[BBView alloc] initWithFrame:NSMakeRect(0,0,360,48)];
            NSMutableDictionary *data = [snapshot(@"#ffffff",NO) mutableCopy];
            NSMutableDictionary *bar = [data[@"bar"] mutableCopy]; data[@"bar"] = bar;
            bar[@"padding_top"] = @8; bar[@"padding_bottom"] = @8; bar[@"show_settings_button"] = @YES;
            [padded setTarget:data];
            NSRect box = [padded.layout[0][@"rect"] rectValue];
            assert(box.origin.y == 11 && box.size.height == 26);
            assert(NSMidY(padded.settingsButton.frame) == 24 && NSMidY(padded.overflowButton.frame) == 24);
            // Unequal outer padding moves the row without stretching its backgrounds.
            padded.frame = NSMakeRect(0,0,360,60); bar[@"padding_top"] = @20;
            [padded setTarget:data]; box = [padded.layout[0][@"rect"] rectValue];
            assert(box.origin.y == 23 && box.size.height == 26);
            assert(NSMidY(padded.settingsButton.frame) == 36);
            padded.popupItems = @[@"cpu"]; [padded rebuild];
            box = [padded.layout[0][@"rect"] rectValue];
            assert(box.origin.y == 13 && box.size.height == 26);
            puts("Vertical padding checks passed: stable widget height, asymmetric spacing, controls, popup rows");
        }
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
        NSMutableDictionary *radioSnapshot = [snapshot(@"#ff0000",NO) mutableCopy];
        NSMutableDictionary *radio = [radioSnapshot[@"items"][0] mutableCopy];
        radio[@"name"] = @"bluetooth"; radio[@"display_name"] = @"Bluetooth";
        radio[@"icon"] = @"symbol:bluetooth"; radio[@"label"] = @""; radio[@"clickable"] = @YES;
        radioSnapshot[@"items"] = @[radio];
        [view setTarget:radioSnapshot]; paint(view);
        assert(([view.images objectForKey:@[@"symbol:bluetooth",color(@"#ff0000")]]));
        assert([view.accessible[0] accessibilityLabel] && [[view.accessible[0] accessibilityLabel] isEqual:@"Bluetooth"]);
        assert([view width:radio] == 34); // 18-point icon and two 8-point paddings, without a phantom text gap.
        NSData *lastWifi = nil;
        for (NSUInteger level = 0; level <= 3; level++) {
            radio[@"icon"] = [NSString stringWithFormat:@"symbol:wifi.level.%lu", (unsigned long)level];
            [view setTarget:radioSnapshot]; paint(view);
            NSImage *wifi = [view.images objectForKey:@[radio[@"icon"],color(@"#ff0000")]];
            NSData *pixels = wifi.TIFFRepresentation;
            assert(pixels && ![pixels isEqual:lastWifi]); lastWifi = pixels;
        }
        NSData *lastBattery = nil;
        for (NSUInteger level = 0; level <= 5; level++) {
            NSString *symbol = [NSString stringWithFormat:@"battery.level.%lu", (unsigned long)level];
            NSImage *battery = bb_symbol(symbol); assert(battery && battery.isTemplate);
            NSData *pixels = battery.TIFFRepresentation; assert(pixels && ![pixels isEqual:lastBattery]); lastBattery = pixels;
            radio[@"icon"] = [@"symbol:" stringByAppendingString:symbol];
            [view setTarget:radioSnapshot]; paint(view);
            assert(([view.images objectForKey:@[radio[@"icon"],color(@"#ff0000")]]));
        }
        [view setTarget:snapshot(@"#0000ff", YES)];
        assert(view.scrolling && (view.frameTimer != nil) == !reducedMotion);
        {
            BBView *music=[[BBView alloc] initWithFrame:NSMakeRect(0,0,360,32)];
            NSMutableDictionary *data=[snapshot(@"#ffffff",NO) mutableCopy];
            NSMutableDictionary *item=[data[@"items"][0] mutableCopy];
            item[@"label_style"]=@{@"width":@0,@"max_chars":@28,@"scroll":@YES};
            item[@"label"]=@"Short title"; data[@"items"]=@[item];
            [music setTarget:data]; assert(!music.scrolling && !music.frameTimer);
            CGFloat width=[music.layout[0][@"rect"] rectValue].size.width;
            item=[item mutableCopy];
            item[@"label"]=@"Artist · A much longer title that must scroll without moving the playback controls";
            data=[data mutableCopy]; data[@"items"]=@[item];
            [music setTarget:data];
            CGFloat cappedWidth=[music.layout[0][@"rect"] rectValue].size.width;
            assert(music.scrolling && cappedWidth>width);
            CGFloat measured=[limitedText(item[@"label"],item[@"label_style"]) sizeWithAttributes:textAttributes(item[@"label_style"],data[@"bar"],NSColor.whiteColor)].width;
            assert(fabs(cappedWidth-(measured+18+6+16))<0.001);
            item=[item mutableCopy]; item[@"label"]=[item[@"label"] stringByAppendingString:@" with an even longer ending"];
            data=[data mutableCopy]; data[@"items"]=@[item]; [music setTarget:data];
            assert([music.layout[0][@"rect"] rectValue].size.width==cappedWidth);
            assert([[music.accessible[0] accessibilityLabel] containsString:item[@"label"]]);
            item=[item mutableCopy]; item[@"label"]=@"Spotify";
            data=[data mutableCopy]; data[@"items"]=@[item]; [music setTarget:data];
            assert([music.layout[0][@"rect"] rectValue].size.width<width && !music.scrolling && !music.frameTimer);
            [music.frameTimer invalidate];
        }
        NSNumber *scrollStart=view.textScrollStarts[@"cpu"];
        [view setTarget:snapshot(@"#ff0000", YES)];
        assert(view.textScrollStarts[@"cpu"]==scrollStart);
        [view setTarget:snapshot(@"#ff0000", NO)];
        assert(view.textScrollStarts[@"cpu"]!=scrollStart && !view.frameTimer);
        [view setTarget:snapshot(@"#0000ff", YES)];
        {
            BBView *notched = [[BBView alloc] initWithFrame:NSMakeRect(0,0,1000,32)];
            notched.screen = (NSScreen *)[NotchedScreen new];
            NSMutableDictionary *data = [snapshot(@"#ffffff",NO) mutableCopy];
            NSMutableDictionary *style = [data[@"bar"] mutableCopy]; style[@"overflow"] = @"shrink"; data[@"bar"] = style;
            NSMutableDictionary *left = [data[@"items"][0] mutableCopy]; left[@"name"] = @"left"; left[@"width"] = @100;
            NSMutableDictionary *right = [left mutableCopy]; right[@"name"] = @"right"; right[@"position"] = @"right"; right[@"width"] = @350;
            NSMutableDictionary *middle = [left mutableCopy]; middle[@"name"] = @"spotify"; middle[@"position"] = @"center"; middle[@"width"] = @200;
            data[@"items"] = @[left,right,middle]; [notched setTarget:data];
            assert(notched.layout.count == 3);
            NSRect centered = [notched.layout.lastObject[@"rect"] rectValue];
            assert(NSMaxX(centered) <= 454 && NSMinX(centered) >= 110);
            left[@"width"] = @350; right[@"width"] = @100; [notched setTarget:data];
            centered = [notched.layout.lastObject[@"rect"] rectValue];
            assert(notched.layout.count == 3 && NSMinX(centered) >= 546 && NSMaxX(centered) <= 890);
            middle[@"width"] = @0; middle[@"label"] = [@"Long track title " stringByPaddingToLength:200 withString:@"Long track title " startingAtIndex:0];
            [notched setTarget:data]; centered = [notched.layout.lastObject[@"rect"] rectValue];
            assert(notched.layout.count == 3 && NSMinX(centered) >= 546 && NSMaxX(centered) <= 890);
            NSMutableDictionary *group = [middle mutableCopy]; group[@"name"] = @"spotify.group"; group[@"kind"] = @"group";
            group[@"members"] = @[@"spotify",@"previous",@"playpause",@"next"];
            NSMutableArray *groupItems = [NSMutableArray arrayWithArray:@[left,right,group,middle]];
            for (NSString *name in @[@"previous",@"playpause",@"next"]) {
                NSMutableDictionary *control = [middle mutableCopy]; control[@"name"] = name; control[@"width"] = @28;
                control[@"label"] = @""; control[@"icon"] = @"symbol:play.fill"; control[@"clickable"] = @YES;
                [groupItems addObject:control];
            }
            data[@"items"] = groupItems; [notched setTarget:data];
            assert(notched.layout.count == 7);
            NSRect groupRect = [notched.layout[2][@"rect"] rectValue];
            assert(NSMinX(groupRect) >= 546 && NSMaxX(groupRect) <= 890);
            for (NSUInteger i = 4; i < 7; i++) {
                NSRect control = [notched.layout[i][@"rect"] rectValue];
                assert(control.size.width == 28 && NSContainsRect(groupRect,control));
            }
            style[@"offset"] = @32; middle[@"width"] = @200; data[@"items"] = @[middle]; [notched setTarget:data];
            assert(fabs(NSMidX([notched.layout[0][@"rect"] rectValue])-500) < 1);
            style[@"offset"] = @0; notched.screen = nil; [notched setTarget:data];
            assert(fabs(NSMidX([notched.layout[0][@"rect"] rectValue])-500) < 1);
            NSArray *reserved = @[@{@"rect":[NSValue valueWithRect:NSMakeRect(380,0,74,32)]}, @{@"rect":[NSValue valueWithRect:NSMakeRect(546,0,100,32)]}];
            NSRect free = centerSpan(reserved,10,990,454,546,200,6,500);
            assert(NSMaxX(free) <= 374 || NSMinX(free) >= 652);
            puts("Notch checks passed: choose either side, respect reserved widgets, shrink, below-notch and notch-free centering");
        }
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
        {
            BBView *groupView = [[BBView alloc] initWithFrame:NSMakeRect(0,0,360,32)]; groupView.screenIndex = 1;
            NSMutableDictionary *a = [snapshot(@"#ffffff",NO)[@"items"][0] mutableCopy];
            a[@"name"] = @"space.1"; a[@"width"] = @30; a[@"display"] = @1; a[@"clickable"] = @YES; a[@"position"] = @"right";
            NSMutableDictionary *b = [a mutableCopy]; b[@"name"] = @"space.2";
            NSMutableDictionary *remote = [a mutableCopy]; remote[@"name"] = @"space.3"; remote[@"display"] = @2;
            NSMutableDictionary *group = [a mutableCopy]; group[@"name"] = @"aerospace.spaces"; group[@"kind"] = @"group"; group[@"width"] = @0; group[@"display"] = @0; group[@"position"] = @"left"; group[@"clickable"] = @NO;
            group[@"members"] = @[@"space.1",@"space.2",@"space.3"]; group[@"background"] = @"#123456"; group[@"padding_left"] = @4; group[@"padding_right"] = @6;
            NSMutableDictionary *groupSnapshot = [snapshot(@"#ffffff",NO) mutableCopy]; groupSnapshot[@"items"] = @[a,group,b,remote];
            [groupView setTarget:groupSnapshot];
            assert(groupView.layout.count == 3 && groupView.accessible.count == 2);
            NSRect outer = [groupView.layout[0][@"rect"] rectValue], first = [groupView.layout[1][@"rect"] rectValue], second = [groupView.layout[2][@"rect"] rectValue];
            assert(outer.size.width == 70 && first.origin.x == outer.origin.x + 4 && second.origin.x == NSMaxX(first));
            NSEvent *click = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:NSMakePoint(NSMidX(first),NSMidY(first)) modifierFlags:0 timestamp:0 windowNumber:0 context:nil eventNumber:0 clickCount:1 pressure:1];
            assert([[groupView hit:click][@"item"][@"name"] isEqual:@"space.1"]);
            paint(groupView);
            groupView.screenIndex = 2; [groupView rebuild]; assert(groupView.layout.count == 2 && groupView.accessible.count == 1);
            group[@"drawing"] = @NO; [groupView setTarget:groupSnapshot]; assert(groupView.layout.count == 0);
            assert([bb_widget_title(@"my_custom-widget") isEqual:@"My Custom Widget"]);
            puts("Grouped widget checks passed: contiguous layout, padding, display filtering, child hit targets, group visibility, readable names");
        }
        puts("Native render checks passed: theme changes, symbol reuse, layout measurement, timers, and animations");
    }
}
