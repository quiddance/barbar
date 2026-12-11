#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <signal.h>
#import <unistd.h>
#import <stdatomic.h>
#import <libproc.h>
#import <fcntl.h>
#import <errno.h>
#import "wm_window_rules.h"

static bool (*wmEmit)(const char *);
static AXError (*windowID)(AXUIElementRef,CGWindowID *);
static NSMutableDictionary *apps, *journal, *pendingRecovery, *borders;
static NSString *journalPath;
static dispatch_queue_t journalQueue;
static NSArray *bindings;
static NSObject *bindingLock;
static CFMachPortRef keyTap;
static CFRunLoopRef keyLoop;
static atomic_bool stopping;
static atomic_bool leftMouseDown;
static atomic_int frontPID;
// Main-thread activation state, shared by focus notifications and app snapshots.
static NSRunningApplication *frontApp, *previousFrontApp;
static unsigned long frontInput;
static NSTimeInterval frontSettledAt;
static atomic_ulong generation;
static atomic_ulong focusRequest;
static atomic_int focusRequestPID, focusRequestOrigin;
static atomic_ulong focusEpoch, focusObservation;
static atomic_ulong activationInput, focusRequestInput, windowSelectionInput;
static pid_t parentPID;
static BOOL recoverOnly;
static NSTimer *pollTimer, *borderTimer;
// Main-thread border state; the query queue never waits on an application's AX server.
static NSDictionary *borderTargets, *borderStyle;
static NSNumber *borderFocusedWindow;
static BOOL borderFocusKnown;
static NSMutableDictionary *borderRadii;
static dispatch_queue_t borderQueue;
static BOOL borderRefreshPending;
static NSTimeInterval borderRefreshStarted;
static dispatch_source_t termination;
static CGFloat screenTop;
static NSArray<NSValue *> *displayFrames;
static BOOL focusSnapshotCurrent(unsigned long epoch,unsigned long pending,unsigned long focused){return epoch==atomic_load(&focusEpoch)&&(!pending||pending==focused)&&(!atomic_load(&focusRequest)||atomic_load(&focusRequest)==focused);}
static BOOL emit(NSDictionary *value) {if(recoverOnly)return YES;NSData *data=[NSJSONSerialization dataWithJSONObject:value options:0 error:nil];return data&&wmEmit&&wmEmit([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);}
static NSDictionary *rectJSON(CGRect r){return @{@"x":@(r.origin.x),@"y":@(r.origin.y),@"width":@(r.size.width),@"height":@(r.size.height)};}
static CGRect jsonRect(NSDictionary *r){return CGRectMake([r[@"x"] doubleValue],[r[@"y"] doubleValue],[r[@"width"] doubleValue],[r[@"height"] doubleValue]);}
static BOOL sameFrame(CGRect a,CGRect b){return fabs(a.origin.x-b.origin.x)<=1&&fabs(a.origin.y-b.origin.y)<=1&&fabs(a.size.width-b.size.width)<=1&&fabs(a.size.height-b.size.height)<=1;}
static NSColor *color(NSString *hex){unsigned long long n=0;[[NSScanner scannerWithString:[hex substringFromIndex:1]] scanHexLongLong:&n];if(hex.length==7)n=(n<<8)|255;return [NSColor colorWithSRGBRed:((n>>24)&255)/255. green:((n>>16)&255)/255. blue:((n>>8)&255)/255. alpha:(n&255)/255.];}
static BOOL writeJournal(void){
    NSData *data=[NSJSONSerialization dataWithJSONObject:journal options:0 error:nil];if(!data)return NO;
    NSString *temporary=[journalPath stringByAppendingFormat:@".%d.tmp",getpid()];int fd=open(temporary.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);if(fd<0)return NO;
    NSUInteger offset=0;BOOL ok=YES;while(offset<data.length){ssize_t count=write(fd,(const char *)data.bytes+offset,data.length-offset);if(count<0&&errno==EINTR)continue;if(count<=0){ok=NO;break;}offset+=count;}
    if(ok)ok=fsync(fd)==0;close(fd);if(ok)ok=rename(temporary.fileSystemRepresentation,journalPath.fileSystemRepresentation)==0;if(!ok)unlink(temporary.fileSystemRepresentation);return ok;
}
static BOOL remember(NSNumber *wid,pid_t pid,NSString *bundle,CGRect frame){__block BOOL ok=YES;dispatch_sync(journalQueue,^{NSString *key=wid.stringValue;if(!journal[key]){journal[key]=@{@"pid":@(pid),@"app_id":bundle,@"frame":rectJSON(frame)};ok=writeJournal();if(!ok)[journal removeObjectForKey:key];}});return ok;}
static CGRect recoverFrame(CGRect frame){
    NSArray *screens;@synchronized(bindingLock){screens=displayFrames;}if(!screens.count)return frame;
    for(NSValue *screen in screens){CGRect overlap=CGRectIntersection(frame,screen.rectValue);if(!CGRectIsNull(overlap)&&overlap.size.width>=40&&overlap.size.height>=40)return frame;}
    CGRect screen=[screens.firstObject rectValue];frame.size.width=MIN(frame.size.width,screen.size.width);frame.size.height=MIN(frame.size.height,screen.size.height);frame.origin=CGPointMake(screen.origin.x+(screen.size.width-frame.size.width)/2,screen.origin.y+(screen.size.height-frame.size.height)/2);return frame;
}
static AXError setFrame(AXUIElementRef window,CGRect frame,AXUIElementRef application,BOOL *pendingRestore){
    if(*pendingRestore){if(AXUIElementSetAttributeValue(application,CFSTR("AXEnhancedUserInterface"),kCFBooleanTrue)!=kAXErrorSuccess)return kAXErrorCannotComplete;*pendingRestore=NO;}
    // Enhanced AX mode can animate each geometry write; restore it after the adjustment.
    CFTypeRef enhanced=NULL;BOOL restore=NO;
    if(application&&!NSWorkspace.sharedWorkspace.voiceOverEnabled&&!NSWorkspace.sharedWorkspace.switchControlEnabled&&AXUIElementCopyAttributeValue(application,CFSTR("AXEnhancedUserInterface"),&enhanced)==kAXErrorSuccess&&enhanced&&CFGetTypeID(enhanced)==CFBooleanGetTypeID()&&CFBooleanGetValue(enhanced))restore=AXUIElementSetAttributeValue(application,CFSTR("AXEnhancedUserInterface"),kCFBooleanFalse)==kAXErrorSuccess;
    if(enhanced)CFRelease(enhanced);
    if(restore)*pendingRestore=YES;
    AXValueRef size=AXValueCreate(kAXValueCGSizeType,&frame.size),position=AXValueCreate(kAXValueCGPointType,&frame.origin);
    // AppKit constrains a resize against the old position, so move before resizing.
    AXError result=AXUIElementSetAttributeValue(window,kAXPositionAttribute,position);
    if(result==kAXErrorSuccess){result=AXUIElementSetAttributeValue(window,kAXSizeAttribute,size);if(result==kAXErrorSuccess||result==kAXErrorAttributeUnsupported||result==kAXErrorNotImplemented)result=AXUIElementSetAttributeValue(window,kAXPositionAttribute,position);}
    CFRelease(size);CFRelease(position);
    if(restore&&AXUIElementSetAttributeValue(application,CFSTR("AXEnhancedUserInterface"),kCFBooleanTrue)!=kAXErrorSuccess){fprintf(stderr,"WM: could not restore enhanced accessibility mode\n");return kAXErrorCannotComplete;}
    if(restore)*pendingRestore=NO;
    return result;
}
static BOOL readFrame(AXUIElementRef window,CGRect *frame){CFTypeRef p=NULL,s=NULL;BOOL ok=AXUIElementCopyAttributeValue(window,kAXPositionAttribute,&p)==kAXErrorSuccess&&AXUIElementCopyAttributeValue(window,kAXSizeAttribute,&s)==kAXErrorSuccess;
    ok=ok&&p&&s&&CFGetTypeID(p)==AXValueGetTypeID()&&CFGetTypeID(s)==AXValueGetTypeID()&&AXValueGetValue(p,kAXValueCGPointType,&frame->origin)&&AXValueGetValue(s,kAXValueCGSizeType,&frame->size);if(p)CFRelease(p);if(s)CFRelease(s);return ok;}

static NSNumber *radiusFromValues(id values){
    if(![values isKindOfClass:NSArray.class]||![values count])return nil;
    id value=values[0];if(![value isKindOfClass:NSNumber.class]||CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID())return nil;
    double radius=[value doubleValue];return isfinite(radius)&&radius>=0&&radius<=1000?@(radius):nil;
}
static NSNumber *windowCornerRadius(CGWindowID wid){
    static int (*connection)(void);
    static CFTypeRef (*queryWindows)(int,CFArrayRef,uint32_t),(*copyWindows)(CFTypeRef);
    static bool (*advance)(CFTypeRef);
    static CFArrayRef (*copyRadii)(CFTypeRef);
    static dispatch_once_t once;dispatch_once(&once,^{
        // Resolve optional SkyLight symbols at runtime so older macOS versions still work.
        void *lib=dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",RTLD_LAZY|RTLD_LOCAL);
        if(!lib)return;
        connection=dlsym(lib,"SLSMainConnectionID");queryWindows=dlsym(lib,"SLSWindowQueryWindows");
        copyWindows=dlsym(lib,"SLSWindowQueryResultCopyWindows");advance=dlsym(lib,"SLSWindowIteratorAdvance");
        copyRadii=dlsym(lib,"SLSWindowIteratorGetCornerRadii");
    });
    if(!connection||!queryWindows||!copyWindows||!advance||!copyRadii)return nil;
    CFTypeRef query=queryWindows(connection(),(__bridge CFArrayRef)@[@(wid)],0);if(!query)return nil;
    CFTypeRef iterator=copyWindows(query);NSNumber *radius=nil;
    if(iterator&&advance(iterator)){
        CFArrayRef values=copyRadii(iterator);radius=radiusFromValues((__bridge id)values);if(values)CFRelease(values);
    }
    if(iterator)CFRelease(iterator);CFRelease(query);return radius;
}
@interface BBWMBorderView:NSView
@property NSColor *color;@property CGFloat width;@property CGFloat radius;@property BOOL focused;
@end
@implementation BBWMBorderView
- (BOOL)isOpaque{return NO;}
- (void)drawRect:(NSRect)rect{[NSColor.clearColor setFill];NSRectFillUsingOperation(self.bounds,NSCompositingOperationCopy);[self.color setStroke];NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds,self.width/2,self.width/2) xRadius:self.radius+self.width/2 yRadius:self.radius+self.width/2];path.lineWidth=self.width;[path stroke];}
@end
static void showBorder(NSDictionary *item,NSDictionary *style,CGRect frame,NSNumber *radius){
    if(atomic_load(&stopping))return;NSNumber *wid=item[@"id"];NSPanel *panel=borders[wid];
    if(![item[@"visible"] boolValue]||![style[@"enabled"] boolValue]||[style[@"width"] doubleValue]<=0){[panel orderOut:nil];return;}
    CGFloat width=[style[@"width"] doubleValue];
    if(!panel){panel=[[NSPanel alloc] initWithContentRect:NSZeroRect styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];panel.opaque=NO;panel.backgroundColor=NSColor.clearColor;panel.hasShadow=NO;panel.ignoresMouseEvents=YES;panel.hidesOnDeactivate=NO;panel.releasedWhenClosed=NO;panel.collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces|NSWindowCollectionBehaviorStationary|NSWindowCollectionBehaviorIgnoresCycle;panel.contentView=[BBWMBorderView new];borders[wid]=panel;}
    BBWMBorderView *view=(id)panel.contentView;CGFloat corner=[radius?:style[@"radius"] doubleValue];BOOL focused=borderFocusKnown ? [borderFocusedWindow isEqual:wid] : [item[@"focused"] boolValue];
    NSColor *stroke=color(style[focused?@"active_color":@"inactive_color"]);
    BOOL redraw=view.width!=width||view.radius!=corner||![view.color isEqual:stroke];
    BOOL reorder=!panel.visible||view.focused!=focused;
    view.width=width;view.radius=corner;view.color=stroke;view.focused=focused;
    NSRect next=NSMakeRect(frame.origin.x-width,screenTop-frame.origin.y-frame.size.height-width,frame.size.width+width*2,frame.size.height+width*2);
    if(!NSEqualRects(panel.frame,next)){[panel setFrame:next display:NO];redraw=YES;reorder=YES;}
    if(redraw)view.needsDisplay=YES;
    if(reorder)[panel orderWindow:NSWindowBelow relativeTo:wid.integerValue];
}
static void updateBorderFocus(NSNumber *wid) {
    if(borderFocusKnown && (borderFocusedWindow==wid || [borderFocusedWindow isEqual:wid]))return;
    borderFocusKnown=YES;borderFocusedWindow=wid;
    for(NSNumber *key in borders) {
        NSPanel *panel=borders[key];BBWMBorderView *view=(id)panel.contentView;BOOL focused=[wid isEqual:key];
        if(view.focused==focused)continue;
        view.focused=focused;view.color=color(borderStyle[focused?@"active_color":@"inactive_color"]);view.needsDisplay=YES;
        if(panel.visible)[panel orderWindow:NSWindowBelow relativeTo:key.integerValue];
    }
}
static void removeBorder(NSNumber *wid) {
    [borders[wid] close]; [borders removeObjectForKey:wid];
}
static void reconcileBorderFrames(NSArray *windows,NSDictionary *queriedTargets) {
    NSMutableDictionary *infoByID=[NSMutableDictionary new];
    for(NSDictionary *info in windows)if(info[(__bridge NSString *)kCGWindowNumber])infoByID[info[(__bridge NSString *)kCGWindowNumber]]=info;
    for(NSNumber *wid in queriedTargets) {
        NSDictionary *item=borderTargets[wid],*info=infoByID[wid];
        // An old query cannot resurrect a border removed by a newer layout/workspace plan.
        if(!item||![item[@"pid"] isEqual:queriedTargets[wid][@"pid"]])continue;
        CGRect frame=CGRectZero;NSDictionary *bounds=info[(__bridge NSString *)kCGWindowBounds];
        BOOL visible=[info[(__bridge NSString *)kCGWindowIsOnscreen] boolValue]&&
            [info[(__bridge NSString *)kCGWindowOwnerPID] isEqual:item[@"pid"]]&&
            [info[(__bridge NSString *)kCGWindowAlpha] doubleValue]>0&&
            [bounds isKindOfClass:NSDictionary.class]&&CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)bounds,&frame)&&
            isfinite(frame.origin.x)&&isfinite(frame.origin.y)&&isfinite(frame.size.width)&&isfinite(frame.size.height)&&frame.size.width>0&&frame.size.height>0;
        NSNumber *radius=[borderRadii[wid][@"pid"] isEqual:item[@"pid"]]?borderRadii[wid][@"radius"]:nil;
        if(visible)showBorder(item,borderStyle,frame,radius);else removeBorder(wid);
    }
}
static void refreshBorderFrames(void) {
    if(atomic_load(&stopping)||!borderTargets.count)return;
    if(borderRefreshPending) {
        // Never leave a frozen outline behind if WindowServer stops answering.
        if(NSDate.timeIntervalSinceReferenceDate-borderRefreshStarted>0.25)for(NSPanel *panel in borders.allValues)[panel orderOut:nil];
        return;
    }
    borderRefreshPending=YES;borderRefreshStarted=NSDate.timeIntervalSinceReferenceDate;
    NSDictionary *targets=borderTargets.copy;
    dispatch_async(borderQueue,^{@autoreleasepool{
        // CGWindowID arrays contain raw IDs, not NSNumber/CFNumber objects.
        CFMutableArrayRef ids=CFArrayCreateMutable(NULL,targets.count,NULL);
        for(NSNumber *wid in targets)CFArrayAppendValue(ids,(const void *)(uintptr_t)wid.unsignedIntValue);
        NSArray *windows=CFBridgingRelease(CGWindowListCreateDescriptionFromArray(ids));CFRelease(ids);
        dispatch_async(dispatch_get_main_queue(),^{
            borderRefreshPending=NO;
            if(!atomic_load(&stopping))reconcileBorderFrames(windows,targets);
        });
    }});
}
static void updateBorderTargets(NSDictionary *plan) {
    NSMutableDictionary *targets=[NSMutableDictionary new];borderStyle=plan[@"borders"];
    if([borderStyle[@"enabled"] boolValue]&&[borderStyle[@"width"] doubleValue]>0)
        for(NSDictionary *item in plan[@"windows"])if([item[@"visible"] boolValue])targets[item[@"id"]]=item;
    borderTargets=targets;
    for(NSNumber *wid in borders.allKeys)if(!targets[wid])removeBorder(wid);
    if(targets.count&&!borderTimer) {
        borderTimer=[NSTimer timerWithTimeInterval:1./60. repeats:YES block:^(NSTimer *timer){refreshBorderFrames();}];
        [NSRunLoop.mainRunLoop addTimer:borderTimer forMode:NSRunLoopCommonModes];
    }else if(!targets.count){[borderTimer invalidate];borderTimer=nil;}
    refreshBorderFrames();
}

static NSDictionary *windowRuleInfo(AXUIElementRef window,AXUIElementRef application,CGWindowID wid,NSRunningApplication *app,NSString *subrole,NSString *title){
    NSArray *names=@[(__bridge NSString *)kAXCloseButtonAttribute,@"AXFullScreenButton",(__bridge NSString *)kAXMinimizeButtonAttribute,(__bridge NSString *)kAXZoomButtonAttribute,(__bridge NSString *)kAXIdentifierAttribute,(__bridge NSString *)kAXFocusedAttribute,(__bridge NSString *)kAXMainAttribute];
    CFArrayRef raw=NULL;if(AXUIElementCopyMultipleAttributeValues(window,(__bridge CFArrayRef)names,0,&raw)!=kAXErrorSuccess||!raw){if(raw)CFRelease(raw);return nil;}
    NSArray *values=CFBridgingRelease(raw);if(values.count!=names.count)return nil;
    for(id value in values){if(CFGetTypeID((__bridge CFTypeRef)value)==AXValueGetTypeID()&&AXValueGetType((__bridge AXValueRef)value)==kAXValueAXErrorType){AXError error=0;AXValueGetValue((__bridge AXValueRef)value,kAXValueAXErrorType,&error);if(error==kAXErrorCannotComplete)return nil;}}
    NSMutableDictionary *buttons=[NSMutableDictionary new];NSArray *keys=@[@"close",@"fullscreen",@"minimize",@"zoom"];
    for(NSUInteger i=0;i<keys.count;i++){
        if(CFGetTypeID((__bridge CFTypeRef)values[i])!=AXUIElementGetTypeID())continue;
        AXUIElementRef button=(__bridge AXUIElementRef)values[i];AXUIElementSetMessagingTimeout(button,0.03);
        CFTypeRef enabled=NULL;AXError error=AXUIElementCopyAttributeValue(button,kAXEnabledAttribute,&enabled);
        if(error==kAXErrorCannotComplete||error==kAXErrorInvalidUIElement){if(enabled)CFRelease(enabled);return nil;}
        buttons[keys[i]]=@(enabled&&CFGetTypeID(enabled)==CFBooleanGetTypeID()&&CFBooleanGetValue(enabled));if(enabled)CFRelease(enabled);
    }
    NSMutableDictionary *info=[@{@"buttons":buttons,@"subrole":subrole?:@"",@"title":title?:@"",@"accessory":@(app.activationPolicy==NSApplicationActivationPolicyAccessory)} mutableCopy];
    if([values[4] isKindOfClass:NSString.class])info[@"identifier"]=values[4];
    if([values[5] isKindOfClass:NSNumber.class])info[@"focused"]=values[5];
    if([values[6] isKindOfClass:NSNumber.class])info[@"main"]=values[6];
    CFTypeRef focused=NULL;AXError focusError=AXUIElementCopyAttributeValue(application,kAXFocusedWindowAttribute,&focused);
    if(focusError==kAXErrorCannotComplete){if(focused)CFRelease(focused);return nil;}
    info[@"app_focused"]=@(focused&&CFEqual(focused,window));if(focused)CFRelease(focused);
    NSArray *windows=CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionIncludingWindow,wid));
    NSNumber *level=windows.firstObject[(__bridge NSString *)kCGWindowLayer];if([level isKindOfClass:NSNumber.class])info[@"level"]=level;
    return info;
}
static NSArray *windowsIncludingMinimized(NSArray *listed,NSDictionary *known,BOOL *complete){
    NSMutableArray *result=listed.mutableCopy;
    for(id element in known.allValues){
        if([listed containsObject:element])continue;
        CFTypeRef value=NULL;AXError error=AXUIElementCopyAttributeValue((__bridge AXUIElementRef)element,kAXMinimizedAttribute,&value);
        if(error==kAXErrorSuccess&&value&&CFGetTypeID(value)==CFBooleanGetTypeID()){
            if(CFBooleanGetValue(value))[result addObject:element];
        }else if(error!=kAXErrorInvalidUIElement){*complete=NO;}
        if(value)CFRelease(value);
    }
    return result;
}
static NSArray *windowAvailability(NSArray *descriptions,NSDictionary *known,pid_t pid,BOOL hidden) {
    if(!descriptions&&!hidden)return nil;
    NSMutableDictionary *byID=[NSMutableDictionary new];
    for(NSDictionary *info in descriptions)if(info[(__bridge NSString *)kCGWindowNumber])byID[info[(__bridge NSString *)kCGWindowNumber]]=info;
    NSMutableArray *result=[NSMutableArray new];
    for(NSNumber *wid in known){
        NSDictionary *info=byID[wid];
        // Offscreen parking and ordinary occlusion are not evidence that a window is gone.
        BOOL unavailable=hidden||!info||[info[(__bridge NSString *)kCGWindowOwnerPID] intValue]!=pid||[info[(__bridge NSString *)kCGWindowAlpha] doubleValue]<=0;
        [result addObject:@{@"id":wid,@"unavailable":@(unavailable)}];
    }
    return result;
}
@interface BBWMApp:NSObject
@property pid_t pid;@property NSString *bundle;@property dispatch_queue_t queue;@property NSMutableDictionary *windows;@property NSMutableDictionary *frames;@property NSMutableDictionary *requested;@property NSMutableDictionary *cornerRadii;@property NSMutableDictionary *floatingDefaults;
@property NSSet *knownWindowIDs;
@property NSMutableSet *minimizing;
@property NSArray *lastAvailability;
@property dispatch_queue_t focusQueue;@property BOOL focusPending;@property unsigned long focusRevision;
@property NSUInteger focusRetries;
@property CGWindowID lastFocusedWindow;
@property BOOL closeFallback;
@property unsigned long closeInput, closeEpoch, closeSelection;
@property NSString *focusReason;
- (BOOL)focusAfterClose:(CGWindowID)wid;
@property NSDictionary *desired;@property BOOL restoreEnhanced;@property BOOL closePending;@property BOOL scanPending;@property BOOL applyPending;@property NSTimeInterval retryAfter;@property id observer;@property id element;
@property NSTimeInterval applyRetryAfter;
@property NSNumber *retriedGeneration;
- (void)scheduleScan;
- (void)checkAvailability;
- (void)scheduleFocus;
- (void)scheduleApply:(NSDictionary *)plan;
- (void)applyLatestPlan;
- (void)restore;
@end
static void trackFrontApp(NSRunningApplication *app) {
    pid_t pid=app.processIdentifier;
    if(atomic_exchange(&frontPID,pid)==pid)return;
    if(frontApp)previousFrontApp=frontApp;
    frontApp=app;
    // A fresh app selection must not inherit a prior visit's closed-window fallback.
    BBWMApp *entry=apps[@(pid)];
    if(!entry.closeFallback||entry.closeInput!=atomic_load(&activationInput)){
        entry.lastFocusedWindow=0;entry.closeFallback=NO;
    }
    // macOS can report the new foreground app just before the old app exits.
    frontSettledAt=previousFrontApp&&!previousFrontApp.terminated?NSProcessInfo.processInfo.systemUptime+0.06:0;
    frontInput=atomic_load(&activationInput);
    atomic_fetch_add(&focusObservation,1);
    NSNumber *oldBorderFocus=borderFocusedWindow;
    dispatch_async(dispatch_get_main_queue(),^{
        if(atomic_load(&frontPID)==pid&&borderFocusedWindow==oldBorderFocus)updateBorderFocus(nil);
    });
}
static BOOL frontAppAfterQuit(void) {
    if(!previousFrontApp)return NO;
    if(previousFrontApp.terminated)return YES;
    pid_t pid=previousFrontApp.processIdentifier;
    return pid>0&&kill(pid,0)!=0&&errno==ESRCH;
}
static void activateApp(NSRunningApplication *app) {
    if(atomic_load(&stopping))return;
    trackFrontApp(app);
    BBWMApp *entry=apps[@(app.processIdentifier)];
    if(!entry)return;
    unsigned long input=atomic_load(&activationInput);
    if(frontInput!=input){previousFrontApp=nil;frontInput=input;frontSettledAt=0;entry.closeFallback=NO;}
    NSTimeInterval wait=frontSettledAt-NSProcessInfo.processInfo.systemUptime;
    if(wait>0){
        pid_t pid=app.processIdentifier;
        NSTimeInterval settledAt=frontSettledAt;
        unsigned long epoch=atomic_load(&focusEpoch);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(wait*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            if(atomic_load(&frontPID)==pid&&frontSettledAt==settledAt&&epoch==atomic_load(&focusEpoch))activateApp(app);
        });
        return;
    }
    BOOL afterQuit=frontAppAfterQuit();
    unsigned long epoch=atomic_load(&focusEpoch),pending=atomic_load(&focusRequest);
    if(!afterQuit&&pending&&app.processIdentifier!=atomic_load(&focusRequestPID)){
        if(app.processIdentifier==atomic_load(&focusRequestOrigin)&&input==atomic_load(&focusRequestInput))return;
        atomic_compare_exchange_strong(&focusRequest,&pending,0);
    }
    emit(@{@"type":@"activated",@"pid":@(app.processIdentifier),@"focus_epoch":@(epoch),@"after_quit":@(afterQuit),@"after_close":@(entry.closeFallback),@"reason":@"activation",@"input":@(input),@"selection_input":@(atomic_load(&windowSelectionInput)),@"pending_focus":@(pending)});
    entry.focusReason=@"activation";
    entry.focusRetries=3;
    [entry scheduleFocus];
}
static void changed(AXObserverRef observer,AXUIElementRef element,CFStringRef name,void *context){
    BBWMApp *app=(__bridge BBWMApp *)context;
    if(CFEqual(name,kAXApplicationActivatedNotification)){
        NSRunningApplication *front=NSWorkspace.sharedWorkspace.frontmostApplication;
        if(front.processIdentifier==app.pid)activateApp(front);
        return;
    }
    if(CFEqual(name,kAXFocusedWindowChangedNotification)||CFEqual(name,kAXMainWindowChangedNotification)){app.focusReason=CFEqual(name,kAXFocusedWindowChangedNotification)?@"focused-window":@"main-window";[app scheduleFocus];return;}
    if(CFEqual(name,kAXUIElementDestroyedNotification)||CFEqual(name,kAXWindowMiniaturizedNotification)){app.focusReason=CFEqual(name,kAXUIElementDestroyedNotification)?@"destroyed":@"minimized";[app scheduleFocus];}
    [app scheduleScan];
}
@implementation BBWMApp
- (instancetype)init {if((self=[super init])){_queue=dispatch_queue_create("io.barbar.wm.application",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INITIATED,0));_focusQueue=dispatch_queue_create("io.barbar.wm.focus",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INTERACTIVE,0));_minimizing=[NSMutableSet new];_windows=[NSMutableDictionary new];_frames=[NSMutableDictionary new];_requested=[NSMutableDictionary new];_cornerRadii=[NSMutableDictionary new];_floatingDefaults=[NSMutableDictionary new];}return self;}
- (void)dealloc {if(self.observer)CFRunLoopRemoveSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource((__bridge AXObserverRef)self.observer),kCFRunLoopCommonModes);}
- (BOOL)focusAfterClose:(CGWindowID)wid {
    unsigned long input=atomic_load(&activationInput),epoch=atomic_load(&focusEpoch);
    // Removing the last local window also advances the epoch, without selecting a new one.
    if((self.closeInput!=input&&wid&&wid!=self.lastFocusedWindow)
        ||self.closeSelection!=atomic_load(&windowSelectionInput)
        ||(self.closeEpoch!=epoch&&atomic_load(&focusRequest)))self.closeFallback=NO;
    CGWindowID previous=self.lastFocusedWindow;
    if(previous&&previous!=wid){
        // A focused-window event can precede AX destruction and the complete app scan.
        const void *identifier=(const void *)(uintptr_t)previous;
        CFArrayRef ids=CFArrayCreate(NULL,&identifier,1,NULL);
        NSArray *descriptions=CFBridgingRelease(CGWindowListCreateDescriptionFromArray(ids));CFRelease(ids);
        if(descriptions&&!descriptions.count){
            self.closeFallback=YES;self.closeInput=input;self.closeEpoch=epoch;self.closeSelection=atomic_load(&windowSelectionInput);
            self.lastFocusedWindow=0;
        }
    }
    if(wid)self.lastFocusedWindow=wid;
    return self.closeFallback;
}
- (void)scheduleFocus {
    if(atomic_load(&stopping)||atomic_load(&frontPID)!=self.pid)return;
    self.focusRevision=atomic_fetch_add(&focusObservation,1)+1;
    if(self.focusPending)return;self.focusPending=YES;
    NSString *reason=self.focusReason?:@"query";
    unsigned long revision=self.focusRevision,epoch=atomic_load(&focusEpoch),pending=atomic_load(&focusRequest);
    dispatch_async(self.focusQueue,^{@autoreleasepool{
        // A separate AX connection keeps focus independent of slow window enumeration/geometry.
        AXUIElementRef application=AXUIElementCreateApplication(self.pid);AXUIElementSetMessagingTimeout(application,0.03);
        CFTypeRef focused=NULL;CGWindowID wid=0;AXError error=AXUIElementCopyAttributeValue(application,kAXFocusedWindowAttribute,&focused);
        BOOL valid=error==kAXErrorNoValue||(error==kAXErrorSuccess&&!focused);
        if(error==kAXErrorSuccess&&focused){AXUIElementSetMessagingTimeout((AXUIElementRef)focused,0.03);valid=windowID((AXUIElementRef)focused,&wid)==kAXErrorSuccess;}
        if(focused)CFRelease(focused);CFRelease(application);
        dispatch_async(dispatch_get_main_queue(),^{
            self.focusPending=NO;
            if(atomic_load(&stopping)||apps[@(self.pid)]!=self||atomic_load(&frontPID)!=self.pid)return;
            if(revision==atomic_load(&focusObservation)&&valid&&focusSnapshotCurrent(epoch,pending,wid)
                &&NSProcessInfo.processInfo.systemUptime>=frontSettledAt) {
                if(wid)self.focusRetries=0;
                CGWindowID previous=self.lastFocusedWindow;
                BOOL afterClose=[self focusAfterClose:wid];
                emit(@{@"type":@"focus",@"pid":@(self.pid),@"focused":wid?@(wid):NSNull.null,@"focus_epoch":@(epoch),@"after_quit":@(frontAppAfterQuit()),@"after_close":@(afterClose),@"reason":reason,@"previous_focus":@(previous),@"input":@(atomic_load(&activationInput)),@"selection_input":@(atomic_load(&windowSelectionInput)),@"pending_focus":@(atomic_load(&focusRequest))});
                updateBorderFocus(wid?@(wid):nil);
                if(wid&&![self.knownWindowIDs containsObject:@(wid)])[self scheduleScan];
            }
            if((!valid||!wid)&&revision==self.focusRevision&&self.focusRetries){
                NSUInteger delay=50U<<(3U-self.focusRetries--);
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,delay*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                    if(revision==self.focusRevision&&epoch==atomic_load(&focusEpoch)&&apps[@(self.pid)]==self)[self scheduleFocus];
                });
            }
            if(revision!=self.focusRevision)[self scheduleFocus];
        });
    }});
}
- (void)scheduleScan {
    @synchronized(self){if(self.scanPending||atomic_load(&stopping))return;self.scanPending=YES;}
    dispatch_async(self.queue,^{@autoreleasepool{if(NSDate.timeIntervalSinceReferenceDate>=self.retryAfter&&!atomic_load(&stopping))[self scan];@synchronized(self){self.scanPending=NO;}}});
}
- (void)checkAvailability {
    if(recoverOnly||atomic_load(&stopping)||!self.windows.count)return;
    CFMutableArrayRef ids=CFArrayCreateMutable(NULL,self.windows.count,NULL);
    for(NSNumber *wid in self.windows)CFArrayAppendValue(ids,(const void *)(uintptr_t)wid.unsignedIntValue);
    NSArray *descriptions=CFBridgingRelease(CGWindowListCreateDescriptionFromArray(ids));CFRelease(ids);
    NSArray *windows=windowAvailability(descriptions,self.windows,self.pid,[NSRunningApplication runningApplicationWithProcessIdentifier:self.pid].hidden);
    if(!windows||[windows isEqual:self.lastAvailability])return;self.lastAvailability=windows;
    dispatch_async(dispatch_get_main_queue(),^{
        if(atomic_load(&stopping)||apps[@(self.pid)]!=self)return;
        emit(@{@"type":@"availability",@"pid":@(self.pid),@"windows":windows});
        self.focusReason=@"availability";[self scheduleFocus];
    });
}
- (void)scan {
    [self checkAvailability];
    if(_restoreEnhanced){if(AXUIElementSetAttributeValue((__bridge AXUIElementRef)self.element,CFSTR("AXEnhancedUserInterface"),kCFBooleanTrue)!=kAXErrorSuccess)return;_restoreEnhanced=NO;}
    unsigned long observation=atomic_load(&focusObservation),epoch=atomic_load(&focusEpoch),requestedFocus=atomic_load(&focusRequest);
    if(!self.element){self.element=CFBridgingRelease(AXUIElementCreateApplication(self.pid));AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)self.element,0.03);AXObserverRef observer=NULL;
        if(!recoverOnly&&AXObserverCreate(self.pid,changed,&observer)==kAXErrorSuccess){self.observer=CFBridgingRelease(observer);for(NSString *name in @[(__bridge NSString *)kAXWindowCreatedNotification,(__bridge NSString *)kAXFocusedWindowChangedNotification,(__bridge NSString *)kAXMainWindowChangedNotification,(__bridge NSString *)kAXApplicationActivatedNotification])AXObserverAddNotification(observer,(__bridge AXUIElementRef)self.element,(__bridge CFStringRef)name,(__bridge void *)self);CFRunLoopAddSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),kCFRunLoopCommonModes);}}
    CFTypeRef result=NULL;AXError error=AXUIElementCopyAttributeValue((__bridge AXUIElementRef)self.element,kAXWindowsAttribute,&result);
    if(error!=kAXErrorSuccess||!result){self.retryAfter=NSDate.timeIntervalSinceReferenceDate+1.;if(result)CFRelease(result);return;}
    if(CFGetTypeID(result)!=CFArrayGetTypeID()){CFRelease(result);return;}BOOL complete=YES;NSArray *list=windowsIncludingMinimized(CFBridgingRelease(result),self.windows,&complete);
    NSMutableArray *snapshot=[NSMutableArray new];NSMutableSet *seen=[NSMutableSet new];
    NSArray *attributes=@[(__bridge NSString *)kAXPositionAttribute,(__bridge NSString *)kAXSizeAttribute,(__bridge NSString *)kAXSubroleAttribute,(__bridge NSString *)kAXMinimizedAttribute,@"AXFullScreen",(__bridge NSString *)kAXTitleAttribute,(__bridge NSString *)kAXDocumentAttribute];
    for(id element in list){if(seen.count>=256||atomic_load(&stopping)){complete=NO;break;}AXUIElementRef window=(__bridge AXUIElementRef)element;CGWindowID wid=0;if(windowID(window,&wid)!=kAXErrorSuccess||!wid)wid=[[self.windows allKeysForObject:element].firstObject unsignedIntValue];if(!wid)continue;
        NSNumber *key=@(wid);[seen addObject:key];AXUIElementSetMessagingTimeout(window,0.03);CFArrayRef values=NULL;
        if(AXUIElementCopyMultipleAttributeValues(window,(__bridge CFArrayRef)attributes,0,&values)!=kAXErrorSuccess||!values){complete=NO;self.retryAfter=NSDate.timeIntervalSinceReferenceDate+1.;break;}
        NSArray *v=CFBridgingRelease(values);if(v.count!=attributes.count){complete=NO;continue;}
        BOOL minimized=[v[3] isKindOfClass:NSNumber.class]&&[v[3] boolValue],fullscreen=[v[4] isKindOfClass:NSNumber.class]&&[v[4] boolValue];
        CGRect frame=jsonRect(self.frames[key]);CFTypeRef pos=(__bridge CFTypeRef)v[0],size=(__bridge CFTypeRef)v[1];
        if(!minimized&&(CFGetTypeID(pos)!=AXValueGetTypeID()||CFGetTypeID(size)!=AXValueGetTypeID()||!AXValueGetValue(pos,kAXValueCGPointType,&frame.origin)||!AXValueGetValue(size,kAXValueCGSizeType,&frame.size)||!isfinite(frame.origin.x)||!isfinite(frame.origin.y)||!isfinite(frame.size.width)||!isfinite(frame.size.height)||frame.size.width<=0||frame.size.height<=0)){complete=NO;continue;}
        BOOL floating=[self.floatingDefaults[key] boolValue];
        if(!self.windows[key]){
            if(minimized)continue;
            if(![v[2] isKindOfClass:NSString.class]){complete=NO;continue;}
            NSDictionary *info=windowRuleInfo(window,(__bridge AXUIElementRef)self.element,wid,[NSRunningApplication runningApplicationWithProcessIdentifier:self.pid],v[2],[v[5] isKindOfClass:NSString.class]?v[5]:@"");
            if(!info){complete=NO;self.retryAfter=NSDate.timeIntervalSinceReferenceDate+1.;continue;}
            BBWMWindowKind kind=classifyWindow(self.bundle,info);if(kind==BBWMIgnoreWindow)continue;
            floating=kind==BBWMFloatWindow;self.floatingDefaults[key]=@(floating);
        }
        if(!self.windows[key]&&self.observer){for(NSString *name in @[(__bridge NSString *)kAXUIElementDestroyedNotification,(__bridge NSString *)kAXWindowMovedNotification,(__bridge NSString *)kAXWindowResizedNotification,(__bridge NSString *)kAXWindowMiniaturizedNotification,(__bridge NSString *)kAXWindowDeminiaturizedNotification])AXObserverAddNotification((__bridge AXObserverRef)self.observer,window,(__bridge CFStringRef)name,(__bridge void *)self);}
        self.windows[key]=element;
        if(!recoverOnly)self.cornerRadii[key]=windowCornerRadius(wid);
        __block NSDictionary *recovery;dispatch_sync(journalQueue,^{recovery=pendingRecovery[key.stringValue];});
        if(!minimized&&recovery&&[recovery[@"pid"] intValue]==self.pid&&[recovery[@"app_id"] isEqual:self.bundle]){
            CGRect previous=recoverFrame(jsonRect(recovery[@"frame"]));if(setFrame(window,previous,(__bridge AXUIElementRef)self.element,&_restoreEnhanced)!=kAXErrorSuccess){complete=NO;self.retryAfter=NSDate.timeIntervalSinceReferenceDate+1.;continue;}frame=previous;dispatch_sync(journalQueue,^{[pendingRecovery removeObjectForKey:key.stringValue];});
        }
        if(self.frames[key]&&!CGRectEqualToRect(jsonRect(self.frames[key]),frame))[self.requested removeObjectForKey:key];
        self.frames[key]=rectJSON(frame);
        NSString *title=[v[5] isKindOfClass:NSString.class]?v[5]:@"",*document=[v[6] isKindOfClass:NSString.class]?v[6]:@"";
        [snapshot addObject:@{@"id":key,@"pid":@(self.pid),@"app_id":self.bundle,@"app_name":[NSRunningApplication runningApplicationWithProcessIdentifier:self.pid].localizedName?:self.bundle,@"title":[title substringToIndex:MIN(title.length,512)],@"document":[document substringToIndex:MIN(document.length,2048)],@"frame":rectJSON(frame),@"minimized":@(minimized),@"fullscreen":@(fullscreen),@"floating":@(floating)}];
    }
    if(complete){for(NSNumber *wid in self.windows.allKeys)if(![seen containsObject:wid]){[self.windows removeObjectForKey:wid];[self.frames removeObjectForKey:wid];[self.cornerRadii removeObjectForKey:wid];[self.floatingDefaults removeObjectForKey:wid];}}
    NSNumber *focused=nil;
    if(atomic_load(&frontPID)==self.pid){CFTypeRef focus=NULL;if(AXUIElementCopyAttributeValue((__bridge AXUIElementRef)self.element,kAXFocusedWindowAttribute,&focus)==kAXErrorSuccess&&focus){CGWindowID wid=0;windowID((AXUIElementRef)focus,&wid);if(wid)focused=@(wid);CFRelease(focus);}}
    if(complete)dispatch_sync(journalQueue,^{BOOL dirty=NO;for(NSString *wid in journal.allKeys){NSDictionary *entry=journal[wid];if([entry[@"pid"] intValue]==self.pid&&[entry[@"app_id"] isEqual:self.bundle]&&![seen containsObject:@(wid.longLongValue)]){[journal removeObjectForKey:wid];[pendingRecovery removeObjectForKey:wid];dirty=YES;}}if(dirty)writeJournal();});
    NSDictionary *radii=self.cornerRadii.copy;NSSet *known=[NSSet setWithArray:self.windows.allKeys];
    dispatch_async(dispatch_get_main_queue(),^{
        BOOL discovered=NO;
        if(apps[@(self.pid)]==self) {
            discovered=![known isSubsetOfSet:self.knownWindowIDs?:[NSSet set]];
            self.knownWindowIDs=known;
            for(NSNumber *wid in borderRadii.allKeys)if([borderRadii[wid][@"pid"] intValue]==self.pid&&!radii[wid])[borderRadii removeObjectForKey:wid];
            for(NSNumber *wid in radii)borderRadii[wid]=@{@"pid":@(self.pid),@"radius":radii[wid]};
        }
        BOOL current=observation==atomic_load(&focusObservation)&&atomic_load(&frontPID)==self.pid&&focusSnapshotCurrent(epoch,requestedFocus,focused.unsignedLongLongValue)
            &&NSProcessInfo.processInfo.systemUptime>=frontSettledAt;
        CGWindowID previous=self.lastFocusedWindow;
        BOOL afterClose=current&&[self focusAfterClose:focused.unsignedIntValue];
        if(apps[@(self.pid)]==self)emit(@{@"type":@"app",@"pid":@(self.pid),@"windows":snapshot,@"complete":@(complete),@"focus_epoch":@(epoch),@"focused":current&&focused?focused:NSNull.null,@"after_quit":@(current&&frontAppAfterQuit()),@"after_close":@(afterClose),@"reason":@"scan",@"previous_focus":@(previous),@"input":@(atomic_load(&activationInput)),@"selection_input":@(atomic_load(&windowSelectionInput)),@"pending_focus":@(atomic_load(&focusRequest))});
        if(discovered&&!(current&&focused)){self.focusReason=@"discovery";[self scheduleFocus];}
        if(current&&apps[@(self.pid)]==self&&focused)updateBorderFocus(focused);
    });
    [self checkAvailability];
}
- (void)scheduleApply:(NSDictionary *)plan {
    @synchronized(self){self.desired=plan;if(self.applyPending||atomic_load(&stopping))return;self.applyPending=YES;}
    dispatch_async(self.queue,^{[self applyLatestPlan];});
}
- (void)applyLatestPlan {
    @autoreleasepool{
        if(atomic_load(&stopping)){@synchronized(self){self.desired=nil;self.applyPending=NO;}return;}
        // Keep only the latest layout while a click/drag is held; apply it on release.
        if(atomic_load(&leftMouseDown)){
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,16*NSEC_PER_MSEC),self.queue,^{[self applyLatestPlan];});return;
        }
        NSTimeInterval wait=self.applyRetryAfter-NSDate.timeIntervalSinceReferenceDate;
        if(wait>0){
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(wait*NSEC_PER_SEC)),self.queue,^{[self applyLatestPlan];});return;
        }
        NSDictionary *next;@synchronized(self){next=self.desired;self.desired=nil;}
        if(next){
            for(NSDictionary *item in next[@"windows"]){
                if([next[@"generation"] unsignedLongLongValue]!=atomic_load(&generation))break;NSNumber *wid=item[@"id"];AXUIElementRef window=(__bridge AXUIElementRef)self.windows[wid];if(!window)continue;
                CGRect desired=jsonRect(item[@"frame"]),current=jsonRect(self.frames[wid]),last=jsonRect(self.requested[wid]?:self.frames[wid]);
                BOOL changed=!sameFrame(desired,last);NSUInteger attempts=[self.requested[wid][@"attempts"] unsignedIntegerValue];
                if(changed||(!sameFrame(desired,current)&&attempts<2)){
                    if(!remember(wid,self.pid,self.bundle,current)){fputs("WM: could not save recovery journal; refusing to move window\n",stderr);continue;}
                    AXError resizeError=setFrame(window,desired,(__bridge AXUIElementRef)self.element,&self->_restoreEnhanced);
                    if(resizeError!=kAXErrorSuccess){
                        fprintf(stderr,"WM: window %u geometry failed (AX %d)\n",wid.unsignedIntValue,resizeError);
                        self.applyRetryAfter=NSDate.timeIntervalSinceReferenceDate+0.25;
                        if(![self.retriedGeneration isEqual:next[@"generation"]]){
                            self.retriedGeneration=next[@"generation"];
                            @synchronized(self){if(!self.desired)self.desired=next;}
                        }
                        break;
                    }
                    current=desired;readFrame(window,&current);self.frames[wid]=rectJSON(current);
                    NSMutableDictionary *request=[rectJSON(desired) mutableCopy];request[@"attempts"]=@(changed?1:attempts+1);self.requested[wid]=request;
                    if([request[@"attempts"] unsignedIntegerValue]==2&&(fabs(desired.size.width-current.size.width)>2||fabs(desired.size.height-current.size.height)>2))fprintf(stderr,"WM: window %u constrained to %.0fx%.0f (requested %.0fx%.0f)\n",wid.unsignedIntValue,current.size.width,current.size.height,desired.size.width,desired.size.height);
                    // AX setters may return before AppKit commits the final size.
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[self scheduleScan];});
                }
                if(wid.unsignedLongLongValue==atomic_load(&focusRequest)){AXUIElementPerformAction(window,kAXRaiseAction);AXUIElementSetAttributeValue((__bridge AXUIElementRef)self.element,kAXFocusedWindowAttribute,window);dispatch_async(dispatch_get_main_queue(),^{if(!atomic_load(&stopping)&&wid.unsignedLongLongValue==atomic_load(&focusRequest)){[[NSRunningApplication runningApplicationWithProcessIdentifier:self.pid] activateWithOptions:0];atomic_store(&focusRequest,0);}});}
            }

        }
        BOOL again;@synchronized(self){again=self.desired!=nil;if(!again)self.applyPending=NO;}
        if(again)dispatch_async(self.queue,^{[self applyLatestPlan];});
    }
}
- (void)restore {
    for(NSNumber *wid in self.windows){__block NSDictionary *entry;dispatch_sync(journalQueue,^{entry=journal[wid.stringValue];});if(!entry||[entry[@"pid"] intValue]!=self.pid||![entry[@"app_id"] isEqual:self.bundle])continue;
        if(setFrame((__bridge AXUIElementRef)self.windows[wid],recoverFrame(jsonRect(entry[@"frame"])),(__bridge AXUIElementRef)self.element,&_restoreEnhanced)==kAXErrorSuccess){dispatch_sync(journalQueue,^{[journal removeObjectForKey:wid.stringValue];writeJournal();});}}
}
@end
static void screens(void){
    NSArray *screens=NSScreen.screens;if(!screens.count)return;screenTop=[screens.firstObject frame].size.height;NSMutableArray *displays=[NSMutableArray new],*frames=[NSMutableArray new];NSUInteger index=1;
    for(NSScreen *screen in screens){CGDirectDisplayID display=[screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];CFUUIDRef uuid=CGDisplayCreateUUIDFromDisplayID(display);NSString *name=uuid?CFBridgingRelease(CFUUIDCreateString(NULL,uuid)):[NSString stringWithFormat:@"%u",display];if(uuid)CFRelease(uuid);
        NSRect frame=screen.frame,visible=screen.visibleFrame;frame.origin.y=screenTop-NSMaxY(frame);visible.origin.y=screenTop-NSMaxY(visible);
        [frames addObject:[NSValue valueWithRect:visible]];
        [displays addObject:@{@"id":name,@"index":@(index++),@"name":screen.localizedName,@"built_in":CGDisplayIsBuiltin(display)?@YES:@NO,@"frame":rectJSON(frame),@"visible":rectJSON(visible)}];}
    @synchronized(bindingLock){displayFrames=frames.copy;}
    emit(@{@"type":@"screens",@"displays":displays});
}
static void refreshApps(void){
    if(atomic_load(&stopping))return;
    trackFrontApp(NSWorkspace.sharedWorkspace.frontmostApplication);
    NSMutableSet *seen=[NSMutableSet new];
    for(NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications){if((app.activationPolicy!=NSApplicationActivationPolicyRegular&&!(app.activationPolicy==NSApplicationActivationPolicyAccessory&&[app.bundleIdentifier isEqual:@"com.valvesoftware.steam.helper"]))||app.processIdentifier==getpid()||[app.bundleIdentifier isEqual:@"io.barbar.Barbar"])continue;NSNumber *pid=@(app.processIdentifier);[seen addObject:pid];BBWMApp *entry=apps[pid];if(!entry){entry=[BBWMApp new];entry.pid=app.processIdentifier;entry.bundle=app.bundleIdentifier?:app.executableURL.path?:@"unknown";apps[pid]=entry;[entry scheduleScan];}}
    dispatch_async(journalQueue,^{BOOL dirty=NO;for(NSString *key in journal.allKeys){int pid=[journal[key][@"pid"] intValue];if(kill(pid,0)!=0&&errno==ESRCH){[journal removeObjectForKey:key];[pendingRecovery removeObjectForKey:key];dirty=YES;}}if(dirty)writeJournal();});
    for(NSNumber *pid in apps.allKeys)if(![seen containsObject:pid]){[apps removeObjectForKey:pid];for(NSNumber *wid in borderRadii.allKeys)if([borderRadii[wid][@"pid"] isEqual:pid]){[borderRadii removeObjectForKey:wid];removeBorder(wid);}emit(@{@"type":@"terminated",@"pid":pid});}
}
static CGEventRef keyEvent(CGEventTapProxy proxy,CGEventType type,CGEventRef event,void *context){
    @autoreleasepool{
        if(type==kCGEventTapDisabledByTimeout||type==kCGEventTapDisabledByUserInput){atomic_store(&leftMouseDown,false);if(keyTap&&!atomic_load(&stopping))CGEventTapEnable(keyTap,true);return event;}
        if(type==kCGEventLeftMouseDown||type==kCGEventLeftMouseUp){
            atomic_store(&leftMouseDown,type==kCGEventLeftMouseDown);
            if(type==kCGEventLeftMouseDown)atomic_fetch_add(&activationInput,1);
            return event;
        }
        static BOOL pressed[128];uint64_t key=CGEventGetIntegerValueField(event,kCGKeyboardEventKeycode);if(key>=128)return event;
        if(type==kCGEventKeyUp){if(pressed[key]){pressed[key]=NO;return NULL;}return event;}
        uint64_t flags=CGEventGetFlags(event)&(kCGEventFlagMaskAlternate|kCGEventFlagMaskControl|kCGEventFlagMaskShift|kCGEventFlagMaskCommand);NSArray *current;@synchronized(bindingLock){current=bindings;}
        if((key==48||key==50)&&(flags&kCGEventFlagMaskCommand)){atomic_fetch_add(&activationInput,1);atomic_fetch_add(&windowSelectionInput,1);} // Command-Tab / window cycling
        for(NSDictionary *binding in current)if([binding[@"key"] unsignedLongLongValue]==key&&[binding[@"flags"] unsignedLongLongValue]==flags){if(CGEventGetIntegerValueField(event,kCGKeyboardEventAutorepeat)){for(NSString *command in binding[@"commands"])if(![command hasPrefix:@"focus "]&&![command hasPrefix:@"move "]&&![command hasPrefix:@"resize "])return NULL;}if(emit(@{@"type":@"commands",@"commands":binding[@"commands"]})){pressed[key]=YES;return NULL;}break;}
        return event;
    }
}
void bb_wm_apply(const char *json){
    @autoreleasepool{if(atomic_load(&stopping))return;NSData *data=[[NSString stringWithUTF8String:json] dataUsingEncoding:NSUTF8StringEncoding];NSDictionary *plan=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];if(!plan)return;
        NSNumber *reconcile=plan[@"reconcile_pid"];
        if(reconcile){
            unsigned long version=atomic_load(&generation);
            dispatch_async(dispatch_get_main_queue(),^{
                if(atomic_load(&stopping)||version!=atomic_load(&generation))return;
                NSMutableArray *windows=[NSMutableArray new];
                for(NSDictionary *window in plan[@"windows"])if([window[@"pid"] isEqual:reconcile])[windows addObject:window];
                if(windows.count)[apps[reconcile] scheduleApply:@{@"windows":windows,@"generation":@(version)}];
            });
            return;
        }
        if(plan[@"focus"]){
            unsigned long target=[plan[@"focus"] isKindOfClass:NSNumber.class]?[plan[@"focus"] unsignedLongLongValue]:0;
            pid_t pid=0;
            if(target)for(NSDictionary *window in plan[@"windows"]){
                if([window[@"id"] unsignedLongLongValue]==target){pid=[window[@"pid"] intValue];break;}
            }
            atomic_store(&focusEpoch,[plan[@"focus_epoch"] unsignedLongLongValue]);
            atomic_store(&focusRequestPID,pid);
            atomic_store(&focusRequestOrigin,atomic_load(&frontPID));
            atomic_store(&focusRequestInput,atomic_load(&activationInput));
            atomic_store(&focusRequest,pid?target:0);
        }
        unsigned long version=atomic_fetch_add(&generation,1)+1;
        @synchronized(bindingLock){bindings=plan[@"bindings"]?:@[];}
        dispatch_async(dispatch_get_main_queue(),^{if(atomic_load(&stopping))return;
            NSNumber *close=plan[@"close"];if([close isKindOfClass:NSNumber.class])for(BBWMApp *app in apps.allValues){
                @synchronized(app){if(app.closePending)continue;app.closePending=YES;}
                dispatch_async(app.queue,^{if(!atomic_load(&stopping)&&app.windows[close]){CFTypeRef button=NULL;if(AXUIElementCopyAttributeValue((__bridge AXUIElementRef)app.windows[close],kAXCloseButtonAttribute,&button)==kAXErrorSuccess&&button){AXUIElementPerformAction((AXUIElementRef)button,kAXPressAction);CFRelease(button);}}@synchronized(app){app.closePending=NO;}});
            }
            NSDictionary *minimize=plan[@"minimize"];
            if([minimize isKindOfClass:NSDictionary.class]) {
                BBWMApp *app=apps[minimize[@"pid"]];NSNumber *wid=minimize[@"id"];
                if(app&&![app.minimizing containsObject:wid]) {
                    [app.minimizing addObject:wid];
                    dispatch_async(app.queue,^{
                        AXUIElementRef window=(__bridge AXUIElementRef)app.windows[wid];
                        AXError error=kAXErrorInvalidUIElement;
                        if(!atomic_load(&stopping)&&window)error=AXUIElementSetAttributeValue(window,kAXMinimizedAttribute,kCFBooleanTrue);
                        dispatch_async(dispatch_get_main_queue(),^{
                            [app.minimizing removeObject:wid];
                            if(!atomic_load(&stopping)&&apps[@(app.pid)]==app)emit(@{@"type":@"window-action",@"pid":@(app.pid),@"id":wid,@"error":error==kAXErrorSuccess?NSNull.null:[NSString stringWithFormat:@"Could not minimize this window (macOS error %d).",error]});
                        });
                        [app checkAvailability];
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[app scheduleScan];});
                    });
                }
            }
            if(version!=atomic_load(&generation))return;NSMutableDictionary *byPID=[NSMutableDictionary new];
            for(NSDictionary *window in plan[@"windows"]){NSNumber *pid=window[@"pid"];if(!byPID[pid])byPID[pid]=[NSMutableArray new];[byPID[pid] addObject:window];}
            for(NSNumber *pid in byPID)[apps[pid] scheduleApply:@{@"windows":byPID[pid],@"borders":plan[@"borders"],@"close":plan[@"close"]?:NSNull.null,@"generation":@(version)}];
            if(plan[@"focus"])updateBorderFocus([plan[@"focus"] isKindOfClass:NSNumber.class]?plan[@"focus"]:nil);
            updateBorderTargets(plan);
        });
    }
}
void bb_wm_stop(void){dispatch_async(dispatch_get_main_queue(),^{
    if(atomic_exchange(&stopping,true))return;[pollTimer invalidate];[borderTimer invalidate];borderTimer=nil;borderTargets=nil;if(keyTap)CGEventTapEnable(keyTap,false);if(keyLoop)CFRunLoopStop(keyLoop);
    for(NSPanel *panel in borders.allValues)[panel close];[borders removeAllObjects];
    dispatch_group_t group=dispatch_group_create();for(BBWMApp *app in apps.allValues)dispatch_group_async(group,app.queue,^{[app restore];});
    void(^finish)(void)=^{[NSApp stop:nil];[NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:NO];};
    dispatch_group_notify(group,dispatch_get_main_queue(),finish);dispatch_after(dispatch_time(DISPATCH_TIME_NOW,6*NSEC_PER_SEC),dispatch_get_main_queue(),finish);
});}
static NSDictionary *environmentInfo(void) {
    NSMutableArray *conflicts=[NSMutableArray new];int count=proc_listallpids(NULL,0);BOOL checked=count>0;
    if(checked){NSMutableData *data=[NSMutableData dataWithLength:(count+128)*sizeof(pid_t)];pid_t *pids=data.mutableBytes;count=proc_listallpids(pids,(int)data.length);checked=count>0;
        for(int i=0;i<count;i++){char path[PROC_PIDPATHINFO_MAXSIZE];if(proc_pidpath(pids[i],path,sizeof(path))<=0)continue;NSString *name=[NSString stringWithUTF8String:path].lastPathComponent.lowercaseString;if([@[@"aerospace",@"yabai",@"borders"] containsObject:name]&&![conflicts containsObject:name])[conflicts addObject:name];}}
    return @{@"supported":@YES,@"accessibility":AXIsProcessTrusted()?@YES:@NO,@"process_check":@(checked),@"window_api":dlsym(RTLD_DEFAULT,"_AXUIElementGetWindow")?@YES:@NO,@"conflicts":conflicts};
}
char *bb_wm_environment(void){@autoreleasepool{NSData *data=[NSJSONSerialization dataWithJSONObject:environmentInfo() options:0 error:nil];return strdup([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);}}
int bb_wm_run(const char *json,bool(*callback)(const char *)){
    @autoreleasepool{
        [NSApplication sharedApplication];[NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];wmEmit=callback;atomic_store(&stopping,false);
        NSDictionary *config=[NSJSONSerialization JSONObjectWithData:[[NSString stringWithUTF8String:json] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        NSDictionary *environment=environmentInfo();
        if(![environment[@"accessibility"] boolValue]){fputs("WM: grant Barbar Accessibility access before enabling window management\n",stderr);return 1;}
        if([environment[@"conflicts"] count]||![environment[@"process_check"] boolValue]){fprintf(stderr,"WM: competing managers or process check failure: %s\n",[environment[@"conflicts"] description].UTF8String);return 2;}
        if(![environment[@"window_api"] boolValue]){fputs("WM: window ID API unavailable\n",stderr);return 3;}
        windowID=dlsym(RTLD_DEFAULT,"_AXUIElementGetWindow");recoverOnly=[config[@"recover_only"] boolValue];
        journalPath=config[@"recovery"];if([NSFileManager.defaultManager attributesOfItemAtPath:journalPath error:nil].fileSize>4*1024*1024)return 4;
        journalQueue=dispatch_queue_create("io.barbar.wm.recovery",DISPATCH_QUEUE_SERIAL);NSData *saved=[NSData dataWithContentsOfFile:journalPath];
        id loaded=saved?[NSJSONSerialization JSONObjectWithData:saved options:NSJSONReadingMutableContainers error:nil]:nil;
        if(saved&&(![loaded isKindOfClass:NSDictionary.class]||saved.length>4*1024*1024)){fputs("WM: invalid recovery journal; leaving windows untouched\n",stderr);return 4;}
        for(id key in loaded){id entry=loaded[key];if(![key isKindOfClass:NSString.class]||![entry isKindOfClass:NSDictionary.class]||![entry[@"pid"] isKindOfClass:NSNumber.class]||![entry[@"app_id"] isKindOfClass:NSString.class]||![entry[@"frame"] isKindOfClass:NSDictionary.class])return 4;
            for(NSString *axis in @[@"x",@"y",@"width",@"height"])if(![entry[@"frame"][axis] isKindOfClass:NSNumber.class]||!isfinite([entry[@"frame"][axis] doubleValue])||fabs([entry[@"frame"][axis] doubleValue])>1000000)return 4;
            if([key longLongValue]<=0||[entry[@"pid"] intValue]<=0||[entry[@"frame"][@"width"] doubleValue]<=0||[entry[@"frame"][@"height"] doubleValue]<=0)return 4;}
        journal=loaded?:[NSMutableDictionary new];pendingRecovery=journal.mutableCopy;apps=[NSMutableDictionary new];borders=[NSMutableDictionary new];borderRadii=[NSMutableDictionary new];borderQueue=dispatch_queue_create("io.barbar.wm.borders",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_USER_INTERACTIVE,0));bindingLock=[NSObject new];bindings=config[@"bindings"]?:@[];parentPID=[config[@"parent"] intValue];
        if(recoverOnly){
            if(!journal.count)return 0;
            screens();refreshApps();dispatch_group_t group=dispatch_group_create();for(BBWMApp *app in apps.allValues)dispatch_group_async(group,app.queue,^{[app restore];});
            dispatch_group_notify(group,dispatch_get_main_queue(),^{bb_wm_stop();});[NSApp run];
            __block BOOL remaining;dispatch_sync(journalQueue,^{remaining=journal.count>0;});return remaining?6:0;
        }
        dispatch_semaphore_t ready=dispatch_semaphore_create(0);
        [NSThread detachNewThreadWithBlock:^{@autoreleasepool{keyLoop=CFRunLoopGetCurrent();CFRetain(keyLoop);keyTap=CGEventTapCreate(kCGSessionEventTap,kCGHeadInsertEventTap,kCGEventTapOptionDefault,CGEventMaskBit(kCGEventKeyDown)|CGEventMaskBit(kCGEventKeyUp)|CGEventMaskBit(kCGEventLeftMouseDown)|CGEventMaskBit(kCGEventLeftMouseUp),keyEvent,NULL);if(keyTap){CFRunLoopSourceRef source=CFMachPortCreateRunLoopSource(NULL,keyTap,0);CFRunLoopAddSource(keyLoop,source,kCFRunLoopCommonModes);CFRelease(source);}dispatch_semaphore_signal(ready);if(keyTap)CFRunLoopRun();}}];
        dispatch_semaphore_wait(ready,DISPATCH_TIME_FOREVER);if(!keyTap){fputs("WM: keyboard event tap unavailable; leaving windows untouched\n",stderr);return 5;}
        signal(SIGTERM,SIG_IGN);termination=dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL,SIGTERM,0,dispatch_get_main_queue());dispatch_source_set_event_handler(termination,^{bb_wm_stop();});dispatch_resume(termination);
        [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){screens();refreshApps();}];
        for(NSString *name in @[NSWorkspaceDidLaunchApplicationNotification,NSWorkspaceDidTerminateApplicationNotification,NSWorkspaceDidHideApplicationNotification,NSWorkspaceDidUnhideApplicationNotification,NSWorkspaceDidWakeNotification])[NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){refreshApps();NSRunningApplication *application=note.userInfo[NSWorkspaceApplicationKey];BBWMApp *app=apps[@(application.processIdentifier)];if(app){dispatch_async(app.queue,^{[app checkAvailability];});[app scheduleScan];}}];
        [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
            NSRunningApplication *application=note.userInfo[NSWorkspaceApplicationKey];
            if(!apps[@(application.processIdentifier)])refreshApps();
            activateApp(application);
        }];
        screens();refreshApps();pollTimer=[NSTimer scheduledTimerWithTimeInterval:5. repeats:YES block:^(NSTimer *timer){if(getppid()!=parentPID){bb_wm_stop();return;}refreshApps();for(BBWMApp *app in apps.allValues)[app scheduleScan];}];
        [NSApp run];return 0;
    }
}
