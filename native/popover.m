#import "popover.h"
#import <QuartzCore/QuartzCore.h>

static __weak BBPopover *activePopover;
static NSColor *popupColor(NSString *hex) {
    if (![hex isKindOfClass:NSString.class] || hex.length<7) return NSColor.windowBackgroundColor;
    unsigned long long value=0; [[NSScanner scannerWithString:[hex substringFromIndex:1]] scanHexLongLong:&value];
    if (hex.length==7) value=(value<<8)|255;
    return [NSColor colorWithSRGBRed:((value>>24)&255)/255. green:((value>>16)&255)/255. blue:((value>>8)&255)/255. alpha:(value&255)/255.];
}

@interface BBPopupPanel : NSPanel
@property (weak) BBPopover *popup;
@end
@implementation BBPopupPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (void)cancelOperation:(id)sender { [self.popup close]; }
@end

@interface BBPopupSurface : NSView
@property NSColor *fill;
@end
@implementation BBPopupSurface
- (void)drawRect:(NSRect)dirty { [self.fill setFill]; NSRectFillUsingOperation(self.bounds,NSCompositingOperationSourceOver); }
@end

@interface BBPopover ()
@property NSPanel *panel;
@property (weak) NSView *anchor;
@property NSRect anchorRect;
@property id localMonitor;
@property id globalMonitor;
@property NSTimer *exitTimer;
@end

@implementation BBPopover
- (BOOL)shown { return self.panel.visible; }
- (void)position {
    if (!self.anchor.window) return;
    NSRect anchor=[self.anchor.window convertRectToScreen:[self.anchor convertRect:self.anchorRect toView:nil]];
    NSRect screen=(self.anchor.window.screen ?: NSScreen.mainScreen).visibleFrame;
    NSSize size=self.contentSize;
    size.width=MIN(MAX(1,size.width),screen.size.width-8); size.height=MIN(MAX(1,size.height),screen.size.height-8);
    CGFloat x=MAX(NSMinX(screen)+4,MIN(NSMidX(anchor)-size.width/2,NSMaxX(screen)-size.width-4));
    CGFloat y=[self.bar[@"position"] isEqual:@"bottom"] ? NSMaxY(anchor)+6 : NSMinY(anchor)-size.height-6;
    y=MAX(NSMinY(screen)+4,MIN(y,NSMaxY(screen)-size.height-4));
    [self.panel setFrame:NSMakeRect(x,y,size.width,size.height) display:YES];
}
- (void)setContentSize:(NSSize)size { _contentSize=size; if (self.shown) { [self mountContent]; [self position]; } }
- (void)styleContent:(NSView *)view {
    if ([view isKindOfClass:NSButton.class]) [(NSButton *)view setContentTintColor:popupColor(self.bar[@"foreground"])];
    if ([view isKindOfClass:NSTextField.class] && ![(NSTextField *)view isEditable]) {
        NSTextField *text=(NSTextField *)view;
        BOOL secondary=[text.textColor isEqual:NSColor.secondaryLabelColor];
        text.textColor=secondary ? [popupColor(self.bar[@"foreground"]) colorWithAlphaComponent:0.72] : popupColor(self.bar[@"foreground"]);
    }
    for (NSView *child in view.subviews) [self styleContent:child];
}
- (void)mountContent {
    NSView *root=self.panel.contentView.subviews.firstObject, *view=self.contentViewController.view;
    for (NSView *child in root.subviews.copy) if (child!=view) [child removeFromSuperview];
    if (view.superview!=root) [root addSubview:view];
    view.frame=root.bounds; view.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;
    [self styleContent:view];
}
- (BOOL)containsMouse {
    NSPoint point=NSEvent.mouseLocation;
    if (NSPointInRect(point,self.panel.frame)) return YES;
    for (NSWindow *child in self.panel.childWindows) if (child.visible && NSPointInRect(point,child.frame)) return YES;
    NSRect anchor=[self.anchor.window convertRectToScreen:[self.anchor convertRect:self.anchorRect toView:nil]];
    return self.anchor.window.visible && NSPointInRect(point,anchor);
}
- (void)mouseMoved {
    if (!self.dismissOnMouseExit) return;
    if ([self containsMouse]) { [self.exitTimer invalidate]; self.exitTimer=nil; }
    else if (!self.exitTimer) {
        __weak BBPopover *weak=self;
        self.exitTimer=[NSTimer scheduledTimerWithTimeInterval:0.25 repeats:NO block:^(NSTimer *timer) {
            BBPopover *popup=weak; popup.exitTimer=nil;
            if (popup && ![popup containsMouse]) [popup close];
        }];
    }
}
- (void)showRelativeToRect:(NSRect)rect ofView:(NSView *)view {
    [activePopover close]; activePopover=self;
    [NSNotificationCenter.defaultCenter postNotificationName:@"BBPopoverWillOpen" object:self];
    self.anchor=view; self.anchorRect=rect;
    BBPopupPanel *panel=[[BBPopupPanel alloc] initWithContentRect:NSZeroRect styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    panel.popup=self; panel.opaque=NO; panel.backgroundColor=NSColor.clearColor; panel.hasShadow=YES; panel.hidesOnDeactivate=NO; panel.releasedWhenClosed=NO;
    panel.becomesKeyOnlyIfNeeded=YES; panel.acceptsMouseMovedEvents=YES;
    panel.level=view.window.level; panel.collectionBehavior=view.window.collectionBehavior;
    NSVisualEffectView *root=[NSVisualEffectView new]; root.wantsLayer=YES;
    root.material=NSVisualEffectMaterialHUDWindow; root.blendingMode=NSVisualEffectBlendingModeBehindWindow;
    root.state=[self.bar[@"blur"] boolValue] ? NSVisualEffectStateActive : NSVisualEffectStateInactive;
    root.layer.cornerRadius=[self.bar[@"corner_radius"] doubleValue]; root.layer.masksToBounds=YES;
    CGFloat radius=MAX(0,root.layer.cornerRadius);
    NSImage *mask=[NSImage imageWithSize:NSMakeSize(radius*2+1,radius*2+1) flipped:NO drawingHandler:^BOOL(NSRect rect) {
        [NSColor.blackColor setFill]; [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] fill]; return YES;
    }];
    mask.capInsets=NSEdgeInsetsMake(radius,radius,radius,radius); mask.resizingMode=NSImageResizingModeStretch;
    // The material mask also defines the window shadow; layer clipping only rounds the content.
    root.maskImage=mask;
    root.layer.borderWidth=[self.bar[@"border_width"] doubleValue]; root.layer.borderColor=popupColor(self.bar[@"border_color"]).CGColor;
    NSColor *background=popupColor(self.bar[@"background"]);
    panel.appearance=[NSAppearance appearanceNamed:(background.redComponent+background.greenComponent+background.blueComponent)/3>0.5 ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua];
    panel.contentView=root; self.panel=panel;
    BBPopupSurface *surface=[BBPopupSurface new]; surface.fill=popupColor(self.bar[@"background"]); surface.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable; [root addSubview:surface];
    if (NSEqualSizes(self.contentSize,NSZeroSize)) _contentSize=self.contentViewController.view.frame.size;
    [self position]; surface.frame=root.bounds; [self mountContent];
    [view.window addChildWindow:panel ordered:NSWindowAbove]; [panel orderFrontRegardless];
    if (!self.dismissOnMouseExit || NSApp.currentEvent.type==NSEventTypeKeyDown) [panel makeKeyWindow];
    __weak BBPopover *weak=self;
    self.localMonitor=[NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskMouseMoved|NSEventMaskLeftMouseDown|NSEventMaskRightMouseDown|NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
        BBPopover *popup=weak;
        if (event.type==NSEventTypeMouseMoved) [popup mouseMoved];
        else if (event.type==NSEventTypeKeyDown && event.keyCode==53) { [popup close]; return nil; }
        else if (event.type!=NSEventTypeKeyDown && ![popup containsMouse]) [popup close];
        return event;
    }];
    self.globalMonitor=[NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskMouseMoved|NSEventMaskLeftMouseDown|NSEventMaskRightMouseDown handler:^(NSEvent *event) {
        if (event.type==NSEventTypeMouseMoved) [weak mouseMoved]; else [weak close];
    }];
}
- (void)close {
    [self.exitTimer invalidate]; self.exitTimer=nil;
    if (self.localMonitor) [NSEvent removeMonitor:self.localMonitor]; self.localMonitor=nil;
    if (self.globalMonitor) [NSEvent removeMonitor:self.globalMonitor]; self.globalMonitor=nil;
    [self.panel.parentWindow removeChildWindow:self.panel]; [self.panel close]; self.panel=nil;
    self.anchor=nil;
    if (activePopover==self) activePopover=nil;
    void (^closed)(void)=self.didClose; self.didClose=nil; if (closed) closed();
}
+ (void)hoverWidget:(NSString *)name { if (activePopover && ![activePopover.owner isEqual:name]) [activePopover close]; }
- (void)dealloc { [self close]; }
@end
