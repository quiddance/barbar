#import <AppKit/AppKit.h>
#import <unistd.h>
@interface WMFixture : NSObject <NSApplicationDelegate>
@property NSMutableArray<NSWindow *> *windows;
@end
@implementation WMFixture
- (void)newWindow:(id)sender {
    NSUInteger number=self.windows.count+1;
    NSWindow *window=[[NSWindow alloc] initWithContentRect:NSMakeRect(120+number*30,240,420,320) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable|NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
    window.title=[NSString stringWithFormat:@"%@ — %lu",NSBundle.mainBundle.infoDictionary[@"CFBundleName"],(unsigned long)number];
    window.minSize=NSMakeSize(100,100);window.releasedWhenClosed=NO;
    NSTextField *label=[NSTextField labelWithString:window.title];label.font=[NSFont systemFontOfSize:28];label.frame=NSMakeRect(24,100,370,44);[window.contentView addSubview:label];
    [self.windows addObject:window];[window makeKeyAndOrderFront:nil];
}
- (void)activateOtherTestApp:(id)sender {
    NSString *other=[NSBundle.mainBundle.bundleIdentifier isEqual:@"io.barbar.wm-test-a"]?@"io.barbar.wm-test-b":@"io.barbar.wm-test-a";
    [[NSRunningApplication runningApplicationsWithBundleIdentifier:other].firstObject activateWithOptions:0];
}
- (void)toggleTransparentWindow:(id)sender { NSWindow *window=self.windows.firstObject; window.alphaValue=window.alphaValue==0?1:0; }
- (void)focusFirstWindow:(id)sender {[self.windows.firstObject makeKeyAndOrderFront:nil];}
- (void)focusLastWindow:(id)sender {[self.windows.lastObject makeKeyAndOrderFront:nil];}
- (void)moveTestWindow:(id)sender {
    NSWindow *window=NSApp.keyWindow;NSRect frame=window.frame;
    frame.origin.x+=80;frame.origin.y-=40;[window setFrame:frame display:YES];
}
- (void)resizeTestWindow:(id)sender {
    NSWindow *window=NSApp.keyWindow;NSRect frame=window.frame;
    frame.size=NSMakeSize(600,420);[window setFrame:frame display:YES];
}
- (void)restoreWindows:(id)sender {for(NSWindow *window in self.windows)if(window.miniaturized)[window deminiaturize:nil];}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    self.windows=[NSMutableArray new];
    NSMenu *menu=[NSMenu new];NSMenuItem *item=[NSMenuItem new];NSMenu *appMenu=[NSMenu new];
    [appMenu addItemWithTitle:@"Toggle Transparent Test Window" action:@selector(toggleTransparentWindow:) keyEquivalent:@"t"];
    [appMenu addItemWithTitle:@"Hide Test App" action:@selector(hide:) keyEquivalent:@"h"];
    [appMenu addItemWithTitle:@"New Test Window" action:@selector(newWindow:) keyEquivalent:@"n"];
    [appMenu addItemWithTitle:@"Restore Test Windows" action:@selector(restoreWindows:) keyEquivalent:@"r"];
    [appMenu addItemWithTitle:@"Activate Other Test App" action:@selector(activateOtherTestApp:) keyEquivalent:@"a"];
    [appMenu addItemWithTitle:@"Focus First Test Window" action:@selector(focusFirstWindow:) keyEquivalent:@"1"];
    [appMenu addItemWithTitle:@"Focus Last Test Window" action:@selector(focusLastWindow:) keyEquivalent:@"2"];
    [appMenu addItemWithTitle:@"Move Test Window" action:@selector(moveTestWindow:) keyEquivalent:@"m"];
    [appMenu addItemWithTitle:@"Resize Test Window" action:@selector(resizeTestWindow:) keyEquivalent:@"e"];
    [appMenu addItemWithTitle:@"Quit Test App" action:@selector(terminate:) keyEquivalent:@"q"];
    item.submenu=appMenu;[menu addItem:item];NSApp.mainMenu=menu;
    [self newWindow:nil];[self newWindow:nil];[NSApp activateIgnoringOtherApps:YES];
    [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer){
        NSMutableDictionary *frames=[NSMutableDictionary new];CGFloat top=NSMaxY(NSScreen.screens.firstObject.frame);
        for(NSWindow *window in self.windows){NSRect f=window.frame;frames[@(window.windowNumber).stringValue]=@{@"x":@(f.origin.x),@"y":@(top-NSMaxY(f)),@"width":@(f.size.width),@"height":@(f.size.height),@"minimized":@(window.miniaturized),@"visible":@(window.visible)};}
        NSData *data=[NSJSONSerialization dataWithJSONObject:frames options:0 error:nil];
        [data writeToFile:[NSString stringWithFormat:@"/tmp/barbar-wm-test-%d-frames.json",getpid()] atomically:YES];
    }];
}
@end
int main(void){@autoreleasepool{[NSApplication sharedApplication];[NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];WMFixture *delegate=[WMFixture new];NSApp.delegate=delegate;[NSApp run];}return 0;}
