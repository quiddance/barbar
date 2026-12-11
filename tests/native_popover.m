#import "../native/popover.m"
#include <assert.h>

@interface HoverCheck : BBPopover
@property BOOL inside;
@end
@implementation HoverCheck
- (BOOL)containsMouse { return self.inside; }
@end
static void runFor(NSTimeInterval seconds) {
    NSDate *end=[NSDate dateWithTimeIntervalSinceNow:seconds];
    while (end.timeIntervalSinceNow>0) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
}
static void checkRoundedMask(NSPanel *panel) {
    NSVisualEffectView *root=(NSVisualEffectView *)panel.contentView;
    assert(panel.hasShadow && root.maskImage && root.maskImage.capInsets.top==root.layer.cornerRadius);
    NSImage *canvas=[[NSImage alloc] initWithSize:root.bounds.size];
    [canvas lockFocus]; [NSColor.clearColor setFill]; NSRectFillUsingOperation(root.bounds,NSCompositingOperationCopy);
    [root.maskImage drawInRect:root.bounds]; [canvas unlockFocus];
    NSBitmapImageRep *pixels=[[NSBitmapImageRep alloc] initWithData:canvas.TIFFRepresentation];
    NSInteger width=pixels.pixelsWide, height=pixels.pixelsHigh;
    assert([pixels colorAtX:0 y:0].alphaComponent<0.01 && [pixels colorAtX:width-1 y:height-1].alphaComponent<0.01);
    assert([pixels colorAtX:width/2 y:height/2].alphaComponent>0.99 && [pixels colorAtX:width/2 y:0].alphaComponent>0.99);
}
int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSRect screen=NSScreen.mainScreen.visibleFrame;
        NSPanel *host=[[NSPanel alloc] initWithContentRect:NSMakeRect(NSMinX(screen),NSMaxY(screen)-40,400,40) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        host.releasedWhenClosed=NO; [host orderFrontRegardless];
        NSViewController *(^controller)(void)=^{ NSViewController *c=[NSViewController new]; c.view=[[NSView alloc] initWithFrame:NSMakeRect(0,0,300,120)]; return c; };
        NSDictionary *bar=@{@"position":@"top",@"background":@"#181b24ee",@"foreground":@"#dce1ed",@"corner_radius":@12,@"blur":@YES};
        HoverCheck *first=[HoverCheck new]; first.bar=bar; first.owner=@"more"; first.dismissOnMouseExit=YES; first.contentViewController=controller();
        [first showRelativeToRect:NSMakeRect(10,0,24,24) ofView:host.contentView];
        assert(first.shown && first.panel.parentWindow==host);
        assert(NSMinX(first.panel.frame)>=NSMinX(screen) && NSMaxX(first.panel.frame)<=NSMaxX(screen));
        assert(first.panel.contentView.layer.cornerRadius==12);
        checkRoundedMask(first.panel);
        first.inside=NO; [first mouseMoved]; runFor(0.1);
        first.inside=YES; [first mouseMoved]; runFor(0.2); assert(first.shown);
        first.inside=NO; [first mouseMoved]; runFor(0.3); assert(!first.shown);
        [first showRelativeToRect:NSMakeRect(10,0,24,24) ofView:host.contentView];
        BBPopover *second=[BBPopover new]; NSMutableDictionary *opaqueBar=bar.mutableCopy; opaqueBar[@"blur"]=@NO;
        second.bar=opaqueBar; second.owner=@"volume"; second.contentViewController=controller();
        __block BOOL closed=NO; first.didClose=^{ closed=YES; };
        [second showRelativeToRect:NSMakeRect(40,0,24,24) ofView:host.contentView];
        assert(closed && !first.shown && second.shown);
        second.contentViewController.view=[[NSView alloc] initWithFrame:NSMakeRect(0,0,300,160)]; second.contentSize=NSMakeSize(300,160);
        assert(second.contentViewController.view.superview==second.panel.contentView.subviews.firstObject && second.panel.frame.size.height==160);
        checkRoundedMask(second.panel);
        [BBPopover hoverWidget:@"volume"]; assert(second.shown);
        [BBPopover hoverWidget:@"wifi"]; assert(!second.shown);
        [second showRelativeToRect:NSMakeRect(40,0,24,24) ofView:host.contentView];
        [(BBPopupPanel *)second.panel cancelOperation:nil]; assert(!second.shown);
        [host close];
        puts("Barbar popover checks passed: theme, rounded material/shadow masks with and without blur, screen bounds, exclusive panels, resize, hover grace/re-entry, Escape");
    }
}
