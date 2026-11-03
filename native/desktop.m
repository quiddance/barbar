#import "desktop.h"
#import "sensors.h"
#import <ApplicationServices/ApplicationServices.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <CoreImage/CoreImage.h>
#import <dlfcn.h>

static dispatch_queue_t desktopQueue;
static dispatch_queue_t spacesQueue, brightnessQueue;
static NSObject *desktopDataLock;
static NSMutableDictionary *observers;
static _Atomic(bool) desktopActive;
static BOOL refreshPending;
static BOOL spacesPending;
static _Atomic(bool) wantsWindows, wantsSpaces, wantsBrightness;
static NSDictionary *windowOwners;
static NSDictionary *displayIndices;
static void *displayServices;
static CGError (*getBrightness)(uint32_t, float *);
static CGError (*registerBrightness)(uint32_t, uint32_t, void *);
static CGError (*unregisterBrightness)(uint32_t, uint32_t);
static int (*canBrightness)(uint32_t);
static NSMutableSet<NSNumber *> *brightnessDisplays;

static void publishBrightness(void) {
    if (!getBrightness || !registerBrightness || !unregisterBrightness || !canBrightness) return;
    NSMutableArray *values = [NSMutableArray new];
    for (NSNumber *display in brightnessDisplays) {
        float value = 0;
        if (getBrightness(display.unsignedIntValue, &value) == kCGErrorSuccess && isfinite(value)) [values addObject:@{@"display_id":display, @"value":@(MAX(0, MIN(1, value)))}];
    }
    bb_emit(@"brightness.changed", @{@"available":bb_bool(values.count > 0), @"displays":values});
}

static void brightnessChanged(void *center, uint32_t display, void *name, const void *sender, CFDictionaryRef info) {
    dispatch_async(brightnessQueue, ^{ if (desktopActive && wantsBrightness) publishBrightness(); });
}

static void refreshBrightness(void) {
    if (!getBrightness || !registerBrightness || !unregisterBrightness || !canBrightness) {
        bb_emit(@"brightness.changed", @{@"available":@NO, @"displays":@[]}); return;
    }
    CGDirectDisplayID active[32]; uint32_t count = 0;
    if (CGGetActiveDisplayList(32, active, &count) != kCGErrorSuccess) return;
    NSMutableSet *current = [NSMutableSet new];
    for (uint32_t i = 0; i < count; i++) {
        NSNumber *display = @(active[i]);
        if (!canBrightness(active[i])) continue;
        [current addObject:display];
        if (![brightnessDisplays containsObject:display] && registerBrightness(active[i], active[i], (void *)brightnessChanged) == kCGErrorSuccess) [brightnessDisplays addObject:display];
    }
    for (NSNumber *display in brightnessDisplays.allObjects) if (![current containsObject:display]) {
        unregisterBrightness(display.unsignedIntValue, display.unsignedIntValue); [brightnessDisplays removeObject:display];
    }
    publishBrightness();
}

static void observeWindows(pid_t pid, AXObserverRef observer, AXUIElementRef app) {
    CFArrayRef windows = NULL;
    if (AXUIElementCopyAttributeValue(app, kAXWindowsAttribute, (CFTypeRef *)&windows) != kAXErrorSuccess || !windows) return;
    for (id window in (__bridge NSArray *)windows) {
        AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)window, 0.05);
        AXObserverAddNotification(observer, (__bridge AXUIElementRef)window, kAXTitleChangedNotification, NULL);
        AXObserverAddNotification(observer, (__bridge AXUIElementRef)window, kAXUIElementDestroyedNotification, NULL);
    }
    CFRelease(windows);
}

static void windowEvent(AXObserverRef observer, AXUIElementRef element, CFStringRef notification, void *context) { bb_desktop_refresh(); }

static void registerApp(pid_t pid) {
    if (!AXIsProcessTrusted() || observers[@(pid)] || pid == getpid()) return;
    AXObserverRef observer = NULL;
    if (AXObserverCreate(pid, windowEvent, &observer) != kAXErrorSuccess) return;
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    AXUIElementSetMessagingTimeout(app, 0.05);
    AXObserverAddNotification(observer, app, kAXWindowCreatedNotification, NULL);
    AXObserverAddNotification(observer, app, kAXFocusedWindowChangedNotification, NULL);
    observeWindows(pid, observer, app);
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), kCFRunLoopCommonModes);
    observers[@(pid)] = @{@"observer":CFBridgingRelease(observer), @"app":CFBridgingRelease(app)};
}

static void publishWindows(void) {
    NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionAll | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    NSMutableArray *result = [NSMutableArray new];
    NSMutableDictionary *owners = [NSMutableDictionary new];
    for (NSDictionary *window in windows) {
        if ([window[(id)kCGWindowLayer] intValue] != 0 || [window[(id)kCGWindowOwnerPID] intValue] == getpid()) continue;
        if (window[(id)kCGWindowNumber] && window[(id)kCGWindowOwnerName]) owners[window[(id)kCGWindowNumber]] = window[(id)kCGWindowOwnerName];
        [result addObject:@{@"id":window[(id)kCGWindowNumber] ?: @0, @"pid":window[(id)kCGWindowOwnerPID] ?: @0,
            @"app":window[(id)kCGWindowOwnerName] ?: @"", @"title":window[(id)kCGWindowName] ?: @"",
            @"onscreen":window[(id)kCGWindowIsOnscreen] ?: @NO, @"bounds":window[(id)kCGWindowBounds] ?: @{}}];
    }
    @synchronized(desktopDataLock) { windowOwners = owners; }
    bb_emit(@"windows.changed", @{@"accessibility":bb_bool(AXIsProcessTrusted()), @"windows":result});
}

static void publishSpaces(void) {
    // shortcut: Space enumeration needs optional private APIs; recheck them on each macOS release.
    static void *skyLight;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL); });
    int (*connection)(void) = skyLight ? dlsym(skyLight, "SLSMainConnectionID") : NULL;
    CFArrayRef (*copySpaces)(int) = skyLight ? dlsym(skyLight, "SLSCopyManagedDisplaySpaces") : NULL;
    CFArrayRef (*copyWindows)(int, uint32_t, CFArrayRef, uint32_t, uint64_t *, uint64_t *) = skyLight ? dlsym(skyLight, "SLSCopyWindowsWithOptionsAndTags") : NULL;
    if (!connection || !copySpaces) { bb_emit(@"spaces.changed", @{@"available":@NO, @"spaces":@[]}); return; }
    NSArray *displays = CFBridgingRelease(copySpaces(connection()));
    NSDictionary *owners, *indices;
    @synchronized(desktopDataLock) { owners = windowOwners; indices = displayIndices; }
    NSMutableArray *result = [NSMutableArray new];
    for (NSDictionary *display in displays) {
        if (![display isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *currentSpace = [display[@"Current Space"] isKindOfClass:NSDictionary.class] ? display[@"Current Space"] : @{};
        NSNumber *current = currentSpace[@"ManagedSpaceID"] ?: currentSpace[@"id64"];
        NSArray *spaces = display[@"Spaces"];
        if (![spaces isKindOfClass:NSArray.class]) continue;
        for (NSDictionary *space in spaces) {
            if (![space isKindOfClass:NSDictionary.class]) continue;
            NSNumber *sid = space[@"ManagedSpaceID"] ?: space[@"id64"];
            if (![sid isKindOfClass:NSNumber.class]) continue;
            NSMutableSet *apps = [NSMutableSet new];
            if (copyWindows) {
                uint64_t include = 1, exclude = 0;
                NSArray *ids = CFBridgingRelease(copyWindows(connection(), 0, (__bridge CFArrayRef)@[sid], 2, &include, &exclude));
                for (NSNumber *wid in ids) if (owners[wid]) [apps addObject:owners[wid]];
            }
            [result addObject:@{@"id":sid, @"visible":bb_bool([sid isEqual:current]),
                @"display_uuid":display[@"Display Identifier"] ?: @"", @"display":indices[display[@"Display Identifier"] ?: @""] ?: @0,
                @"type":space[@"type"] ?: @0, @"apps":[apps.allObjects sortedArrayUsingSelector:@selector(localizedStandardCompare:)]}];
        }
    }
    bb_emit(@"spaces.changed", @{@"available":bb_bool(displays != nil), @"spaces":result});
}

@interface BBAlias : NSObject <SCStreamOutput, SCStreamDelegate>
@property SCStream *stream;
@property SCWindow *window;
@property NSImage *image;
@property NSString *name;
@property CIContext *context;
@property dispatch_queue_t queue;
- (void)stop;
@end

static NSMutableDictionary<NSString *, BBAlias *> *aliases;
static NSArray *aliasDefinitions;
static BOOL aliasRefreshPending;
static NSUInteger aliasGeneration;
static NSString *frameStatusKey;

@implementation BBAlias
- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)buffer ofType:(SCStreamOutputType)type {
    @autoreleasepool {
        if (type != SCStreamOutputTypeScreen || !CMSampleBufferIsValid(buffer)) return;
        NSArray *attachments = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(buffer, false);
        NSInteger status = attachments.count && frameStatusKey ? [attachments[0][frameStatusKey] integerValue] : SCFrameStatusComplete;
        if (status != SCFrameStatusComplete && status != SCFrameStatusStarted) return;
        CVImageBufferRef pixels = CMSampleBufferGetImageBuffer(buffer);
        if (!pixels) return;
        CIImage *ci = [NSClassFromString(@"CIImage") imageWithCVPixelBuffer:pixels];
        CGImageRef cg = [self.context createCGImage:ci fromRect:ci.extent];
        if (!cg) return;
        NSImage *image = [[NSImage alloc] initWithCGImage:cg size:self.window.frame.size];
        CGImageRelease(cg);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (aliases[self.name] != self) return;
            self.image = image;
            bb_alias_redraw(self.name);
        });
    }
}
- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        bb_emit(@"alias.status", @{@"item":self.name, @"available":@NO, @"error":error.localizedDescription});
        [self stop];
        if (aliases[self.name] == self) [aliases removeObjectForKey:self.name];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ bb_aliases_apply(aliasDefinitions ?: @[]); });
    });
}
- (void)stop {
    [self.stream removeStreamOutput:self type:SCStreamOutputTypeScreen error:nil];
    [self.stream stopCaptureWithCompletionHandler:^(NSError *error) {}];
    self.stream = nil;
}
@end

static void refreshAliases(void) {
    if (!aliasDefinitions.count || aliases.count == aliasDefinitions.count || aliasRefreshPending || !CGPreflightScreenCaptureAccess()) return;
    // Load capture frameworks only when an alias actually needs them.
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *capture = dlopen("/System/Library/Frameworks/ScreenCaptureKit.framework/ScreenCaptureKit", RTLD_LAZY | RTLD_LOCAL);
        dlopen("/System/Library/Frameworks/CoreImage.framework/CoreImage", RTLD_LAZY | RTLD_LOCAL);
        CFStringRef const *key = capture ? dlsym(capture, "SCStreamFrameInfoStatus") : NULL;
        if (key && *key) frameStatusKey = (__bridge NSString *)*key;
    });
    if (!NSClassFromString(@"SCStream") || !NSClassFromString(@"CIContext")) {
        bb_emit(@"alias.status", @{@"available":@NO, @"error":@"ScreenCaptureKit is unavailable"}); return;
    }
    aliasRefreshPending = YES;
    NSUInteger generation = aliasGeneration;
    [NSClassFromString(@"SCShareableContent") getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:NO completionHandler:^(SCShareableContent *content, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            aliasRefreshPending = NO;
            if (generation != aliasGeneration) { refreshAliases(); return; }
            if (error) { bb_emit(@"alias.status", @{@"available":@NO, @"error":error.localizedDescription}); return; }
            for (NSDictionary *item in aliasDefinitions) {
                NSString *name = item[@"name"];
                if (aliases[name]) continue;
                NSDictionary *selector = item[@"alias"];
                SCWindow *match = nil;
                for (SCWindow *window in content.windows) {
                    if ([selector[@"window_id"] unsignedIntValue]) {
                        if (window.windowID == [selector[@"window_id"] unsignedIntValue]) { match = window; break; }
                    } else {
                        BOOL owner = [selector[@"owner"] isEqual:window.owningApplication.bundleIdentifier] || [selector[@"owner"] isEqual:window.owningApplication.applicationName];
                        BOOL title = ![selector[@"title"] length] || [window.title isEqual:selector[@"title"]];
                        if (owner && title && window.windowLayer > 0 && window.frame.size.height <= 80 && window.frame.size.width <= 400) { match = window; break; }
                    }
                }
                if (!match) { bb_emit(@"alias.status", @{@"item":name, @"available":@NO, @"error":@"No matching menu-bar window"}); continue; }
                BBAlias *alias = [BBAlias new]; alias.name = name; alias.window = match; alias.context = [NSClassFromString(@"CIContext") contextWithOptions:nil];
                alias.queue = dispatch_queue_create("io.barbar.alias", DISPATCH_QUEUE_SERIAL);
                SCStreamConfiguration *config = [NSClassFromString(@"SCStreamConfiguration") new];
                config.width = MAX(1, MIN(1024, (size_t)ceil(match.frame.size.width * 2)));
                config.height = MAX(1, MIN(160, (size_t)ceil(match.frame.size.height * 2)));
                config.minimumFrameInterval = CMTimeMake(1, 10); config.showsCursor = NO; config.capturesAudio = NO;
                SCContentFilter *filter = [[NSClassFromString(@"SCContentFilter") alloc] initWithDesktopIndependentWindow:match];
                alias.stream = [[NSClassFromString(@"SCStream") alloc] initWithFilter:filter configuration:config delegate:alias];
                NSError *outputError = nil;
                if (![alias.stream addStreamOutput:alias type:SCStreamOutputTypeScreen sampleHandlerQueue:alias.queue error:&outputError]) { [alias stop]; continue; }
                aliases[name] = alias;
                [alias.stream startCaptureWithCompletionHandler:^(NSError *startError) {
                    if (startError) [alias stream:alias.stream didStopWithError:startError];
                    else bb_emit(@"alias.status", @{@"item":name, @"available":@YES});
                }];
            }
        });
    }];
}

void bb_aliases_apply(NSArray *items) {
    NSMutableArray *definitions = [NSMutableArray new];
    for (NSDictionary *item in items) if ([item[@"kind"] isEqual:@"alias"]) [definitions addObject:@{@"name":item[@"name"], @"kind":@"alias", @"alias":item[@"alias"]}];
    if (![aliasDefinitions isEqual:definitions]) {
        aliasDefinitions = definitions; aliasGeneration++;
        for (BBAlias *alias in aliases.allValues) [alias stop];
        aliases = [NSMutableDictionary new];
    }
    if (definitions.count && !CGPreflightScreenCaptureAccess()) bb_emit(@"alias.status", @{@"available":@NO, @"error":@"Screen Recording permission required; run barbar permissions screen-capture"});
    refreshAliases();
}

NSImage *bb_alias_image(NSString *name) { return aliases[name].image; }

void bb_alias_click(NSString *name) {
    BBAlias *alias = aliases[name];
    if (!alias || !AXIsProcessTrusted()) { bb_emit(@"alias.status", @{@"item":name, @"available":@NO, @"error":@"Accessibility permission required for forwarding clicks"}); return; }
    CGPoint point = CGPointMake(CGRectGetMidX(alias.window.frame), CGRectGetMidY(alias.window.frame));
    CGEventRef down = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseDown, point, kCGMouseButtonLeft);
    CGEventRef up = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseUp, point, kCGMouseButtonLeft);
    if (down && up) { CGEventPost(kCGSessionEventTap, down); CGEventPost(kCGSessionEventTap, up); }
    if (down) CFRelease(down); if (up) CFRelease(up);
}

void bb_desktop_refresh(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        refreshAliases();
        if (!desktopActive) return;
        if (!wantsWindows && !wantsSpaces && !wantsBrightness) return;
        NSMutableDictionary *indices = [NSMutableDictionary new];
        NSUInteger index = 0;
        for (NSScreen *screen in NSScreen.screens) {
            ++index;
            CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID([screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue]);
            if (uuid) { NSString *name = CFBridgingRelease(CFUUIDCreateString(NULL, uuid)); if (name) indices[name] = @(index); CFRelease(uuid); }
        }
        @synchronized(desktopDataLock) { displayIndices = indices; }
        if (wantsSpaces && !spacesPending) {
            spacesPending = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), spacesQueue, ^{
                if (desktopActive && wantsSpaces) publishSpaces();
                dispatch_async(dispatch_get_main_queue(), ^{ spacesPending = NO; });
            });
        }
        if (wantsBrightness) dispatch_async(brightnessQueue, ^{ if (desktopActive && wantsBrightness) refreshBrightness(); });
        if ((!wantsWindows && !wantsSpaces) || refreshPending) return;
        refreshPending = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), desktopQueue, ^{
            if (!desktopActive) return;
            @autoreleasepool {
                publishWindows();
                if (wantsWindows) for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) if (app.activationPolicy == NSApplicationActivationPolicyRegular) registerApp(app.processIdentifier);
                for (NSNumber *pid in observers.allKeys) {
                    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid.intValue];
                    NSDictionary *record = observers[pid];
                    AXObserverRef observer = (__bridge AXObserverRef)record[@"observer"];
                    if (!app || app.terminated) {
                        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), kCFRunLoopCommonModes);
                        [observers removeObjectForKey:pid];
                    } else observeWindows(pid.intValue, observer, (__bridge AXUIElementRef)record[@"app"]);
                }
                if (wantsSpaces) dispatch_async(spacesQueue, ^{ if (desktopActive && wantsSpaces) publishSpaces(); });
                dispatch_async(dispatch_get_main_queue(), ^{ refreshPending = NO; });
            }
        });
    });
}

void bb_desktop_start(NSArray *detectors) {
    if (!desktopQueue) desktopQueue = dispatch_queue_create("io.barbar.desktop", DISPATCH_QUEUE_SERIAL);
    if (!spacesQueue) spacesQueue = dispatch_queue_create("io.barbar.spaces", DISPATCH_QUEUE_SERIAL);
    if (!brightnessQueue) brightnessQueue = dispatch_queue_create("io.barbar.brightness", DISPATCH_QUEUE_SERIAL);
    if (!desktopDataLock) desktopDataLock = [NSObject new];
    wantsWindows = [detectors containsObject:@"windows"]; wantsSpaces = [detectors containsObject:@"spaces"]; wantsBrightness = [detectors containsObject:@"brightness"];
    observers = [NSMutableDictionary new]; refreshPending = NO; desktopActive = YES;
    brightnessDisplays = [NSMutableSet new];
    // shortcut: built-in brightness events need DisplayServices until macOS provides a public API.
    if (wantsBrightness && !displayServices) displayServices = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY | RTLD_LOCAL);
    if (displayServices) {
        getBrightness = dlsym(displayServices, "DisplayServicesGetBrightness");
        registerBrightness = dlsym(displayServices, "DisplayServicesRegisterForBrightnessChangeNotifications");
        unregisterBrightness = dlsym(displayServices, "DisplayServicesUnregisterForBrightnessChangeNotifications");
        canBrightness = dlsym(displayServices, "DisplayServicesCanChangeBrightness");
    }
    dispatch_async(desktopQueue, ^{
        if (wantsWindows) for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) if (app.activationPolicy == NSApplicationActivationPolicyRegular) registerApp(app.processIdentifier);
    });
    bb_desktop_refresh();
}

void bb_desktop_stop(void) {
    desktopActive = NO;
    dispatch_sync(brightnessQueue, ^{
        if (unregisterBrightness) for (NSNumber *display in brightnessDisplays) unregisterBrightness(display.unsignedIntValue, display.unsignedIntValue);
        [brightnessDisplays removeAllObjects];
    });
    dispatch_sync(spacesQueue, ^{});
    dispatch_sync(desktopQueue, ^{
        for (NSDictionary *record in observers.allValues) CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource((__bridge AXObserverRef)record[@"observer"]), kCFRunLoopCommonModes);
        [observers removeAllObjects];
    });
    for (BBAlias *alias in aliases.allValues) [alias stop];
    [aliases removeAllObjects]; aliasDefinitions = @[]; aliasGeneration++;
}

char *barbar_permissions(const char *request) {
    @autoreleasepool {
        NSString *kind = [NSString stringWithUTF8String:request];
        if (kind.length && !NSThread.isMainThread && !NSApp.isRunning) return strdup("{\"error\":\"Start the native app before requesting permissions; headless mode has no UI run loop\"}");
        if (kind.length && !NSThread.isMainThread && NSApp.isRunning) {
            NSString *requested = kind;
            dispatch_async(dispatch_get_main_queue(), ^{ char *reply = barbar_permissions(requested.UTF8String); free(reply); });
            kind = @"";
        }
        if ([kind isEqual:@"accessibility"]) AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge NSString *)kAXTrustedCheckOptionPrompt:@YES});
        if ([kind isEqual:@"screen-capture"]) CGRequestScreenCaptureAccess();
        NSMutableDictionary *status = [bb_system_permissions(kind) mutableCopy];
        if (NSThread.isMainThread && !NSApp.isRunning && ([kind isEqual:@"bluetooth"] || [kind isEqual:@"location"])) {
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30];
            NSString *key = [kind isEqual:@"bluetooth"] ? @"bluetooth_status" : @"location_status";
            while ([status[key] intValue] == 0 && deadline.timeIntervalSinceNow > 0) {
                [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
                [status addEntriesFromDictionary:bb_system_permissions(@"")];
            }
        }
        status[@"accessibility"] = bb_bool(AXIsProcessTrusted()); status[@"screen_capture"] = bb_bool(CGPreflightScreenCaptureAccess());
        NSData *data = [NSJSONSerialization dataWithJSONObject:status options:0 error:nil];
        return strdup([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
    }
}
