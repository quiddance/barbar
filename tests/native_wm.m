#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include <assert.h>
#include <stdatomic.h>
static NSMutableDictionary *fakeFrames;
static BOOL fakeMinimized, failMinimizedRead;
static BOOL failWrites, ignoreSize, enhancedMode, failRestore;
static NSUInteger writes, borderQueries;
static NSArray *fakeWindowDescriptions;
static NSArray *queriedWindowIDs;
static dispatch_semaphore_t borderQueryEntered, borderQueryRelease;
static CFArrayRef testWindowDescriptions(CFArrayRef ids) {
    borderQueries++;
    NSMutableArray *values=[NSMutableArray new];
    for(CFIndex i=0;i<CFArrayGetCount(ids);i++)[values addObject:@((CGWindowID)(uintptr_t)CFArrayGetValueAtIndex(ids,i))];
    queriedWindowIDs=values;
    if(borderQueryEntered){dispatch_semaphore_signal(borderQueryEntered);dispatch_semaphore_wait(borderQueryRelease,DISPATCH_TIME_FOREVER);}
    return fakeWindowDescriptions ? CFRetain((__bridge CFArrayRef)fakeWindowDescriptions) : NULL;
}
static NSDictionary *nativeEvent;
static AXUIElementRef fakeFocusedWindow;
static CGWindowID fakeFocusedID;
static AXError focusReadError;
static NSUInteger focusQueries, focusEvents;
static AXError testWindowID(AXUIElementRef element,CGWindowID *wid){*wid=fakeFocusedID;return kAXErrorSuccess;}
static bool captureEvent(const char *json) { nativeEvent=[NSJSONSerialization JSONObjectWithData:[[NSString stringWithUTF8String:json] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];if([nativeEvent[@"type"] isEqual:@"focus"])focusEvents++;return true; }
static AXError testSet(AXUIElementRef window,CFStringRef key,CFTypeRef value){
    if(CFEqual(key,CFSTR("AXEnhancedUserInterface"))){if(failRestore&&CFBooleanGetValue(value))return kAXErrorCannotComplete;enhancedMode=CFBooleanGetValue(value);return kAXErrorSuccess;}
    if(failWrites)return kAXErrorCannotComplete;writes++;NSValue *identity=[NSValue valueWithPointer:window];CGRect r=[fakeFrames[identity] rectValue];
    if(CFEqual(key,kAXPositionAttribute))AXValueGetValue(value,kAXValueCGPointType,&r.origin);
    if(CFEqual(key,kAXSizeAttribute)&&!ignoreSize){AXValueGetValue(value,kAXValueCGSizeType,&r.size);r.size.height=MIN(r.size.height,800-r.origin.y);}
    fakeFrames[identity]=[NSValue valueWithRect:r];return kAXErrorSuccess;
}
static AXError testGet(AXUIElementRef window,CFStringRef key,CFTypeRef *value){
    if(CFEqual(key,kAXFocusedWindowAttribute)){focusQueries++;*value=focusReadError?NULL:CFRetain(fakeFocusedWindow);return focusReadError;}
    if(CFEqual(key,kAXMinimizedAttribute)){if(failMinimizedRead){*value=NULL;return kAXErrorCannotComplete;}*value=CFRetain(fakeMinimized?kCFBooleanTrue:kCFBooleanFalse);return kAXErrorSuccess;}
    if(CFEqual(key,CFSTR("AXEnhancedUserInterface"))){*value=CFRetain(enhancedMode?kCFBooleanTrue:kCFBooleanFalse);return kAXErrorSuccess;}
    CGRect r=[fakeFrames[[NSValue valueWithPointer:window]] rectValue];
    if(CFEqual(key,kAXPositionAttribute)){*value=AXValueCreate(kAXValueCGPointType,&r.origin);return kAXErrorSuccess;}
    if(CFEqual(key,kAXSizeAttribute)){*value=AXValueCreate(kAXValueCGSizeType,&r.size);return kAXErrorSuccess;}
    *value=NULL;return kAXErrorNoValue;
}
#define AXUIElementSetAttributeValue testSet
#define AXUIElementCopyAttributeValue testGet
#define CGWindowListCreateDescriptionFromArray testWindowDescriptions
#import "../native/wm.m"
@interface BBWMFocusCheck:BBWMApp
@property NSUInteger scans;
@end
@implementation BBWMFocusCheck
- (void)scheduleScan {self.scans++;}
@end
@interface BBWMTestRunningApp:NSObject
@property pid_t processIdentifier;
@property(getter=isTerminated) BOOL terminated;
@end
@implementation BBWMTestRunningApp
@end
static void drain(BBWMApp *app){dispatch_sync(app.queue,^{});}
static void finishFocus(BBWMApp *app){
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:1];
    while(app.focusPending&&deadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
    assert(!app.focusPending);
}
int main(int argc,char **argv){@autoreleasepool{
    [NSApplication sharedApplication];
    if(argc>1){for(int i=1;i<argc;i++){NSNumber *radius=windowCornerRadius((CGWindowID)strtoul(argv[i],NULL,10));printf("window %s radius: %s\n",argv[i],radius?radius.stringValue.UTF8String:"fallback");}return 0;}
    assert(!radiusFromValues(nil)&&!radiusFromValues(@[])&&!radiusFromValues(@"16"));
    assert(!radiusFromValues(@[@"16"])&&!radiusFromValues(@[@YES])&&!radiusFromValues(@[@(-1)]));
    assert(!radiusFromValues(@[@(NAN)])&&!radiusFromValues(@[@(INFINITY)])&&!radiusFromValues(@[@1001]));
    assert([radiusFromValues(@[@0,@0,@0,@0]) isEqual:@0]);
    assert([radiusFromValues(@[@16.5,@16.5,@16.5,@16.5]) isEqual:@16.5]);
    assert(!windowCornerRadius(0));
    BBWMBorderView *borderView=[[BBWMBorderView alloc] initWithFrame:NSMakeRect(0,0,108,108)];borderView.width=4;borderView.radius=26;borderView.color=NSColor.whiteColor;
    NSBitmapImageRep *bitmap=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:108 pixelsHigh:108 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    [NSGraphicsContext saveGraphicsState];NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];[borderView drawRect:borderView.bounds];[NSGraphicsContext restoreGraphicsState];
    assert([bitmap colorAtX:10 y:10].alphaComponent>0.8); // Outer rounded edge.
    assert([bitmap colorAtX:12 y:12].alphaComponent<0.1); // No paint inside the window.
    assert([bitmap colorAtX:6 y:6].alphaComponent<0.1); // No square corner behind the curve.
    assert([bitmap colorAtX:1 y:50].alphaComponent>0.8);
    borderView.radius=0;
    [NSGraphicsContext saveGraphicsState];NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];[borderView drawRect:borderView.bounds];[NSGraphicsContext restoreGraphicsState];
    assert([bitmap colorAtX:2 y:2].alphaComponent>0.8&&[bitmap colorAtX:5 y:5].alphaComponent<0.1);
    puts("Border checks passed: radius validation, square corners, unavailable-window fallback, concentric rounded and square rendering");
    borders=[NSMutableDictionary new];borderRadii=[NSMutableDictionary new];
    borderQueue=dispatch_queue_create("test.borders",DISPATCH_QUEUE_SERIAL);
    NSWindow *host=[[NSWindow alloc] initWithContentRect:NSMakeRect(100,100,300,200) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];host.releasedWhenClosed=NO;
    NSNumber *hostID=@(host.windowNumber);NSDictionary *target=@{@"id":hostID,@"pid":@(getpid()),@"visible":@YES,@"focused":@YES};
    borderTargets=@{hostID:target};borderStyle=@{@"enabled":@YES,@"width":@4,@"radius":@10,@"active_color":@"#FFFFFF",@"inactive_color":@"#777777"};
    NSDictionary *capturedTargets=borderTargets;
    NSMutableDictionary *description=[@{(__bridge NSString *)kCGWindowNumber:hostID,(__bridge NSString *)kCGWindowOwnerPID:@(getpid()),(__bridge NSString *)kCGWindowIsOnscreen:@YES,(__bridge NSString *)kCGWindowAlpha:@1} mutableCopy];
    NSDictionary *known=@{hostID:@YES};
    assert(windowAvailability(nil,known,getpid(),NO)==nil);
    assert([windowAvailability(@[],known,getpid(),NO)[0][@"unavailable"] boolValue]);
    assert(![windowAvailability(@[description],known,getpid(),NO)[0][@"unavailable"] boolValue]);
    assert([windowAvailability(@[description],known,getpid(),YES)[0][@"unavailable"] boolValue]);
    description[(__bridge NSString *)kCGWindowIsOnscreen]=@NO;
    assert(![windowAvailability(@[description],known,getpid(),NO)[0][@"unavailable"] boolValue]);
    description[(__bridge NSString *)kCGWindowIsOnscreen]=@YES;
    description[(__bridge NSString *)kCGWindowAlpha]=@0;
    assert([windowAvailability(@[description],known,getpid(),NO)[0][@"unavailable"] boolValue]);
    description[(__bridge NSString *)kCGWindowAlpha]=@1;
    description[(__bridge NSString *)kCGWindowOwnerPID]=@(-1);
    assert([windowAvailability(@[description],known,getpid(),NO)[0][@"unavailable"] boolValue]);
    description[(__bridge NSString *)kCGWindowOwnerPID]=@(getpid());
    puts("Window availability checks passed: missing/transparent/hidden windows excluded, parked windows retained, query failures ignored, PID ownership checked");
    CGRect live=CGRectMake(150,160,300,200);description[(__bridge NSString *)kCGWindowBounds]=CFBridgingRelease(CGRectCreateDictionaryRepresentation(live));
    reconcileBorderFrames(@[description],capturedTargets);assert([borders[hostID] isVisible]);
    live=CGRectMake(340,280,450,330);description[(__bridge NSString *)kCGWindowBounds]=CFBridgingRelease(CGRectCreateDictionaryRepresentation(live));
    NSUInteger geometryWrites=writes;
    reconcileBorderFrames(@[description],capturedTargets);
    assert(NSEqualRects([borders[hostID] frame],NSMakeRect(336,screenTop-614,458,338)) && writes==geometryWrites);
    description[(__bridge NSString *)kCGWindowIsOnscreen]=@NO;reconcileBorderFrames(@[description],capturedTargets);assert(!borders[hostID]);
    description[(__bridge NSString *)kCGWindowIsOnscreen]=@YES;reconcileBorderFrames(@[description],capturedTargets);assert([borders[hostID] isVisible]);
    reconcileBorderFrames(@[],capturedTargets);assert(!borders[hostID]); // Closed window, even if AX/model still reports it.
    reconcileBorderFrames(@[description],capturedTargets);assert(borders[hostID]);
    description[(__bridge NSString *)kCGWindowOwnerPID]=@(-1);reconcileBorderFrames(@[description],capturedTargets);assert(!borders[hostID]); // Reused ID.
    description[(__bridge NSString *)kCGWindowOwnerPID]=@(getpid());
    description[(__bridge NSString *)kCGWindowAlpha]=@0;reconcileBorderFrames(@[description],capturedTargets);assert(!borders[hostID]);
    description[(__bridge NSString *)kCGWindowAlpha]=@1;
    fakeWindowDescriptions=@[description];
    borderQueryEntered=dispatch_semaphore_create(0);borderQueryRelease=dispatch_semaphore_create(0);
    refreshBorderFrames();assert(dispatch_semaphore_wait(borderQueryEntered,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0);
    refreshBorderFrames();assert(borderQueries==1 && [queriedWindowIDs isEqual:@[hostID]]);
    reconcileBorderFrames(@[description],capturedTargets);borderRefreshStarted=NSDate.timeIntervalSinceReferenceDate-1;
    refreshBorderFrames();assert(![borders[hostID] isVisible]); // Stalled WindowServer cannot leave a frozen border visible.
    updateBorderTargets(@{@"windows":@[],@"borders":borderStyle});assert(!borders.count && !borderTimer);
    dispatch_semaphore_signal(borderQueryRelease);dispatch_sync(borderQueue,^{});
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:1];
    while(borderRefreshPending && deadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
    assert(!borderRefreshPending && !borders.count); // Late result cannot revive a removed target.
    borderQueryEntered=nil;borderQueryRelease=nil;
    borderTargets=capturedTargets;reconcileBorderFrames(@[description],capturedTargets);assert(borders.count==1);
    reconcileBorderFrames(nil,capturedTargets);assert(!borders.count); // Failed query hides stale outlines.
    // Focus must bypass a blocked geometry/scan queue and must not wait for a border frame query.
    hostID=@12345; // Focus is mocked, including when headless AppKit has no window number.
    NSMutableDictionary *focusTarget=[target mutableCopy];focusTarget[@"id"]=hostID;
    capturedTargets=@{hostID:focusTarget};
    description[(__bridge NSString *)kCGWindowNumber]=hostID;
    borderTargets=capturedTargets;reconcileBorderFrames(@[description],capturedTargets);
    BBWMFocusCheck *focusApp=[BBWMFocusCheck new];focusApp.knownWindowIDs=[NSSet setWithObject:hostID];focusApp.pid=getpid();apps=[@{@(getpid()):focusApp} mutableCopy];
    atomic_store(&frontPID,getpid());atomic_store(&focusEpoch,0);atomic_store(&focusRequest,0);windowID=testWindowID;wmEmit=captureEvent;
    fakeFocusedWindow=AXUIElementCreateApplication(getpid());fakeFocusedID=hostID.unsignedIntValue;
    dispatch_semaphore_t scanBlocked=dispatch_semaphore_create(0),scanEntered=dispatch_semaphore_create(0);
    dispatch_async(focusApp.queue,^{dispatch_semaphore_signal(scanEntered);dispatch_semaphore_wait(scanBlocked,DISPATCH_TIME_FOREVER);});
    assert(dispatch_semaphore_wait(scanEntered,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0);
    updateBorderFocus(nil);assert(![(BBWMBorderView *)[borders[hostID] contentView] focused]);
    NSUInteger framesBefore=borderQueries;[focusApp scheduleFocus];finishFocus(focusApp);
    assert([borderFocusedWindow isEqual:hostID] && [(BBWMBorderView *)[borders[hostID] contentView] focused]);
    assert(borderQueries==framesBefore&&focusEvents==1);
    // Delayed layout plans must not repaint the old focus over a newer native observation.
    updateBorderFocus(nil);reconcileBorderFrames(@[description],capturedTargets);
    assert(![(BBWMBorderView *)[borders[hostID] contentView] focused]);
    changed(NULL,fakeFocusedWindow,kAXFocusedWindowChangedNotification,(__bridge void *)focusApp);finishFocus(focusApp);
    changed(NULL,fakeFocusedWindow,kAXMainWindowChangedNotification,(__bridge void *)focusApp);finishFocus(focusApp);
    BBWMTestRunningApp *running=[BBWMTestRunningApp new];running.processIdentifier=getpid();
    atomic_store(&frontPID,123);activateApp((NSRunningApplication *)running);finishFocus(focusApp);
    assert(focusApp.scans==0); // Known-window activation cannot queue enumeration ahead of layout.
    updateBorderFocus(nil);
    NSUInteger delivered=focusEvents;
    [focusApp scheduleFocus];dispatch_sync(focusApp.focusQueue,^{});
    atomic_fetch_add(&focusEpoch,1);finishFocus(focusApp);assert(!borderFocusedWindow&&focusEvents==delivered);
    // An event during an in-flight query leaves one follow-up, rather than waiting for the 5s poll.
    fakeFocusedID=hostID.unsignedIntValue;NSUInteger reads=focusQueries;
    [focusApp scheduleFocus];dispatch_sync(focusApp.focusQueue,^{});
    focusReadError=kAXErrorNoValue;
    for(int i=0;i<20;i++)[focusApp scheduleFocus];
    finishFocus(focusApp);assert(focusQueries==reads+2&&focusEvents==delivered+1&&!borderFocusedWindow);
    focusReadError=kAXErrorSuccess;
    [focusApp scheduleFocus];dispatch_sync(focusApp.focusQueue,^{});atomic_store(&frontPID,123);finishFocus(focusApp);
    assert(!borderFocusedWindow&&focusEvents==delivered+1); // Old app cannot steal the highlight back.
    atomic_store(&frontPID,getpid());focusReadError=kAXErrorCannotComplete;
    [focusApp scheduleFocus];finishFocus(focusApp);assert(!borderFocusedWindow&&focusEvents==delivered+1);
    focusReadError=kAXErrorSuccess;fakeFocusedID=hostID.unsignedIntValue+100;
    [focusApp scheduleFocus];finishFocus(focusApp);assert(focusApp.scans==1); // Unknown/new windows still get discovered.
    fakeFocusedID=hostID.unsignedIntValue;
    BBWMTestRunningApp *exited=[BBWMTestRunningApp new];exited.terminated=YES;
    previousFrontApp=(NSRunningApplication *)exited;
    [focusApp scheduleFocus];finishFocus(focusApp);
    assert([nativeEvent[@"after_quit"] boolValue]);
    atomic_fetch_add(&activationInput,1);
    activateApp((NSRunningApplication *)running);
    finishFocus(focusApp);
    assert(![nativeEvent[@"after_quit"] boolValue]);
    CFRelease(fakeFocusedWindow);fakeFocusedWindow=NULL;
    dispatch_semaphore_signal(scanBlocked);drain(focusApp);apps=[NSMutableDictionary new];borderFocusKnown=NO;
    puts("Focus checks passed: blocked scan bypass, immediate highlight, stale plan/epoch/app rejection, bounded trailing query, failed/no-window reads");
    for(NSNumber *wid in borders.allKeys)removeBorder(wid);
    borderTargets=nil;[host close];
    puts("Border tracking checks passed: actual geometry without AX writes, hidden/closed/transparent windows, reused IDs, bounded queries, stalled server, late-result cleanup");
    bindingLock=[NSObject new];wmEmit=captureEvent;
    if(NSScreen.screens.count){
        screens();
        assert([nativeEvent[@"type"] isEqual:@"screens"] && [nativeEvent[@"displays"] count]);
        for(NSDictionary *display in nativeEvent[@"displays"]) assert(CFGetTypeID((__bridge CFTypeRef)display[@"built_in"]) == CFBooleanGetTypeID());
        puts("Native display transport checks passed: JSON boolean, screen identity and bounds");
    }else{
        puts("Native display transport check skipped: no screen available");
    }
    journalPath=[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"barbar-wm-journal-%@.json",NSUUID.UUID.UUIDString]];
    journalQueue=dispatch_queue_create("test.journal",DISPATCH_QUEUE_SERIAL);journal=[NSMutableDictionary new];pendingRecovery=[NSMutableDictionary new];borders=[NSMutableDictionary new];
    BBWMApp *app=[BBWMApp new];app.pid=98765;app.bundle=@"test.barbar.fixture";NSObject *window=[NSObject new];app.windows[@1]=window;
    BOOL complete=YES;fakeMinimized=YES;
    assert([windowsIncludingMinimized(@[],app.windows,&complete) containsObject:window]&&complete);
    assert(windowsIncludingMinimized(@[window],app.windows,&complete).count==1);
    fakeMinimized=NO;assert(windowsIncludingMinimized(@[],app.windows,&complete).count==0);
    failMinimizedRead=YES;windowsIncludingMinimized(@[],app.windows,&complete);assert(!complete);failMinimizedRead=NO;
    CGRect original=CGRectMake(50,60,400,300),destination=CGRectMake(0,0,800,800);app.frames[@1]=rectJSON(original);fakeFrames=[NSMutableDictionary new];fakeFrames[[NSValue valueWithPointer:(__bridge void *)window]]=[NSValue valueWithRect:original];
    atomic_store(&focusEpoch,3);atomic_store(&focusRequest,2);
    assert(!focusSnapshotCurrent(2,0,1));assert(!focusSnapshotCurrent(3,2,1));assert(focusSnapshotCurrent(3,2,2));
    atomic_store(&focusRequest,0);assert(!focusSnapshotCurrent(3,2,1));assert(focusSnapshotCurrent(3,0,1));
    atomic_store(&generation,1);
    NSDictionary *(^plan)(CGRect)=^NSDictionary *(CGRect frame){return @{@"windows":@[@{@"id":@1,@"pid":@(app.pid),@"frame":rectJSON(frame),@"visible":@YES,@"focused":@NO}],@"borders":@{@"enabled":@NO},@"generation":@1};};
    [app scheduleApply:plan(destination)];drain(app);assert(writes==3);assert(CGRectEqualToRect([fakeFrames[[NSValue valueWithPointer:(__bridge void *)window]] rectValue],destination));
    NSDictionary *saved=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:journalPath] options:0 error:nil];assert(CGRectEqualToRect(jsonRect(saved[@"1"][@"frame"]),original));
    [app scheduleApply:plan(destination)];drain(app);assert(writes==3);
    CGRect delayed=CGRectMake(0,0,600,700);ignoreSize=YES;[app scheduleApply:plan(delayed)];drain(app);assert(writes==6);
    ignoreSize=NO;[app scheduleApply:plan(delayed)];drain(app);assert(writes==9);assert(sameFrame([fakeFrames[[NSValue valueWithPointer:(__bridge void *)window]] rectValue],delayed));
    ignoreSize=YES;[app scheduleApply:plan(destination)];drain(app);[app scheduleApply:plan(destination)];drain(app);NSUInteger bounded=writes;[app scheduleApply:plan(destination)];drain(app);assert(writes==bounded);ignoreSize=NO;
    CGRect retried=CGRectMake(900,500,400,300);
    failWrites=YES;[app scheduleApply:plan(retried)];drain(app);assert(app.applyRetryAfter>NSDate.timeIntervalSinceReferenceDate);
    [app restore];assert(journal[@"1"]!=nil);
    failWrites=NO;
    dispatch_semaphore_t retryApplied=dispatch_semaphore_create(0);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,350*NSEC_PER_MSEC),app.queue,^{dispatch_semaphore_signal(retryApplied);});
    assert(dispatch_semaphore_wait(retryApplied,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0);
    assert(!app.applyPending&&sameFrame([fakeFrames[[NSValue valueWithPointer:(__bridge void *)window]] rectValue],retried));
    [app restore];assert(CGRectEqualToRect([fakeFrames[[NSValue valueWithPointer:(__bridge void *)window]] rectValue],original)&&journal.count==0);
    BOOL pendingRestore=NO;enhancedMode=YES;assert(setFrame((__bridge AXUIElementRef)window,original,(__bridge AXUIElementRef)window,&pendingRestore)==kAXErrorSuccess&&enhancedMode);
    failWrites=YES;assert(setFrame((__bridge AXUIElementRef)window,original,(__bridge AXUIElementRef)window,&pendingRestore)!=kAXErrorSuccess&&enhancedMode);failWrites=NO;
    failRestore=YES;enhancedMode=YES;
    assert(setFrame((__bridge AXUIElementRef)window,original,(__bridge AXUIElementRef)window,&pendingRestore)!=kAXErrorSuccess&&pendingRestore&&!enhancedMode);
    NSUInteger beforeRestore=writes;
    assert(setFrame((__bridge AXUIElementRef)window,destination,(__bridge AXUIElementRef)window,&pendingRestore)!=kAXErrorSuccess&&writes==beforeRestore);
    failRestore=NO;assert(setFrame((__bridge AXUIElementRef)window,original,(__bridge AXUIElementRef)window,&pendingRestore)==kAXErrorSuccess&&!pendingRestore&&enhancedMode);
    NSString *validJournal=journalPath;journalPath=[validJournal stringByAppendingPathComponent:@"missing/journal.json"];
    app.applyRetryAfter=0;NSUInteger beforeJournal=writes;[app scheduleApply:plan(CGRectMake(12,12,300,300))];drain(app);assert(writes==beforeJournal&&journal.count==0);journalPath=validJournal;
    app.applyRetryAfter=0;writes=0;atomic_store(&generation,2);[app scheduleApply:plan(destination)];drain(app);assert(writes==0);
    dispatch_semaphore_t blocked=dispatch_semaphore_create(0),entered=dispatch_semaphore_create(0);
    dispatch_async(app.queue,^{dispatch_semaphore_signal(entered);dispatch_semaphore_wait(blocked,DISPATCH_TIME_FOREVER);});
    assert(dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0);
    BBWMApp *other=[BBWMApp new];dispatch_semaphore_t responsive=dispatch_semaphore_create(0);dispatch_async(other.queue,^{dispatch_semaphore_signal(responsive);});
    assert(dispatch_semaphore_wait(responsive,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0);dispatch_semaphore_signal(blocked);drain(app);
    // Dock activation may arrive before mouse-up: retain one latest layout without blocking the app queue.
    atomic_store(&generation,1);app.applyRetryAfter=0;writes=0;app.frames[@1]=rectJSON(original);[app.requested removeAllObjects];
    fakeFrames[[NSValue valueWithPointer:(__bridge void *)window]]=[NSValue valueWithRect:original];
    atomic_store(&leftMouseDown,true);[app scheduleApply:plan(destination)];drain(app);assert(writes==0&&app.applyPending);
    CGRect latest=CGRectMake(20,30,500,450);
    for(int i=0;i<20;i++)[app scheduleApply:plan(i==19?latest:destination)];
    drain(app);assert(writes==0&&app.applyPending);
    atomic_store(&leftMouseDown,false);
    dispatch_semaphore_t releaseApplied=dispatch_semaphore_create(0);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,80*NSEC_PER_MSEC),app.queue,^{dispatch_semaphore_signal(releaseApplied);});
    assert(dispatch_semaphore_wait(releaseApplied,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0);
    assert(writes==3&&!app.applyPending&&sameFrame([fakeFrames[[NSValue valueWithPointer:(__bridge void *)window]] rectValue],latest));
    atomic_store(&leftMouseDown,true);[app scheduleApply:plan(destination)];drain(app);atomic_store(&stopping,true);atomic_store(&leftMouseDown,false);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,80*NSEC_PER_MSEC),app.queue,^{dispatch_semaphore_signal(releaseApplied);});
    assert(dispatch_semaphore_wait(releaseApplied,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0);
    assert(writes==3&&!app.applyPending&&!app.desired);atomic_store(&stopping,false);
    puts("Dock activation checks passed: focus without enumeration, unknown-window discovery, latest layout applied on mouse-up, queue responsiveness, stop cancels retry");
    bindingLock=[NSObject new];displayFrames=@[[NSValue valueWithRect:CGRectMake(0,0,1000,800)]];
    CGRect recovered=recoverFrame(CGRectMake(3000,100,500,500));assert(CGRectContainsRect(CGRectMake(0,0,1000,800),recovered));
    [NSFileManager.defaultManager removeItemAtPath:journalPath error:nil];
    puts("Native WM checks passed: journal before movement, unchanged frames skipped, failed app backoff, recovery retained on failure, restoration, stale generation discarded, independent app queues, disconnected-display recovery (mock AX only)");
}return 0;}
