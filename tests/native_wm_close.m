// Headless focus observations: no windows, activation, or real AX mutation.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include <assert.h>
static CGWindowID focusedID;
static AXError focusError;
static NSSet *existingWindows;
static BOOL failedDescriptions;
static NSDictionary *event;
static AXError readFocus(AXUIElementRef element, CFStringRef key, CFTypeRef *value) {
    *value = NULL;
    if (!CFEqual(key, kAXFocusedWindowAttribute)) return kAXErrorNoValue;
    if (focusError) return focusError;
    *value = AXUIElementCreateApplication(getpid());
    return kAXErrorSuccess;
}
static AXError readID(AXUIElementRef element, CGWindowID *wid) { *wid = focusedID; return kAXErrorSuccess; }
static CFArrayRef testDescriptions(CFArrayRef ids) {
    if (failedDescriptions) return NULL;
    NSMutableArray *result = [NSMutableArray new];
    for (CFIndex i = 0; i < CFArrayGetCount(ids); i++) {
        NSNumber *wid = @((CGWindowID)(uintptr_t)CFArrayGetValueAtIndex(ids, i));
        if ([existingWindows containsObject:wid]) [result addObject:@{(__bridge NSString *)kCGWindowNumber:wid, (__bridge NSString *)kCGWindowOwnerPID:@(getpid())}];
    }
    return CFRetain((__bridge CFArrayRef)result);
}
#define AXUIElementCopyAttributeValue readFocus
#define CGWindowListCreateDescriptionFromArray testDescriptions
#import "../native/wm.m"
@interface CloseFocusCheck : BBWMApp
@end
@implementation CloseFocusCheck
- (void)scheduleScan {}
@end
static bool capture(const char *json) {
    event = [NSJSONSerialization JSONObjectWithData:[[NSString stringWithUTF8String:json] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    return true;
}
static void observe(BBWMApp *app, CGWindowID wid) {
    event = nil; focusedID = wid; [app scheduleFocus];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:1];
    while (app.focusPending && deadline.timeIntervalSinceNow > 0) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
    assert(!app.focusPending && [event[@"type"] isEqual:@"focus"]);
}
int main(void) { @autoreleasepool {
    BBWMApp *app = [CloseFocusCheck new]; app.pid = getpid(); app.knownWindowIDs = [NSSet setWithArray:@[@100, @200]];
    apps = [@{@(getpid()):app} mutableCopy]; windowID = readID; wmEmit = capture;
    atomic_store(&frontPID, getpid());
    existingWindows = [NSSet setWithArray:@[@100, @200]];
    observe(app, 100); assert(![event[@"after_close"] boolValue]);
    // Traffic-light close: focus arrives before the destroyed-window notification/scan.
    atomic_fetch_add(&activationInput, 1); existingWindows = [NSSet setWithObject:@200];
    observe(app, 200); assert([event[@"after_close"] boolValue]);
    observe(app, 200); assert([event[@"after_close"] boolValue]);
    // An unrelated click followed by a periodic snapshot is not a window selection.
    atomic_fetch_add(&activationInput, 1);
    observe(app, 200); assert([event[@"after_close"] boolValue]);
    // A later explicit app/window selection must still reveal its workspace.
    atomic_fetch_add(&windowSelectionInput, 1);
    observe(app, 200); assert(![event[@"after_close"] boolValue]);
    // Cmd-W: no new app-activation event or input generation is required.
    existingWindows = [NSSet setWithArray:@[@100, @200]]; observe(app, 100);
    existingWindows = [NSSet setWithObject:@200];
    observe(app, 0); assert([event[@"after_close"] boolValue]);
    observe(app, 200); assert([event[@"after_close"] boolValue]);
    // Removing the last local window advances the epoch with no focus target.
    atomic_fetch_add(&focusEpoch, 1); observe(app, 200); assert([event[@"after_close"] boolValue]);
    // A WM command selecting a window supersedes fallback suppression.
    atomic_fetch_add(&focusEpoch, 1); atomic_store(&focusRequest, 200);
    observe(app, 200); assert(![event[@"after_close"] boolValue]);
    atomic_store(&focusRequest, 0);
    existingWindows = [NSSet setWithArray:@[@100, @200]];
    observe(app, 100); observe(app, 200); assert(![event[@"after_close"] boolValue]);
    // A failed WindowServer read is not proof of a close.
    failedDescriptions = YES; observe(app, 100); assert(![event[@"after_close"] boolValue]);
    puts("Close focus checks passed: mouse/keyboard close, delayed fallback, explicit selection, WM intent, live window and failed query");
    return 0;
} }
