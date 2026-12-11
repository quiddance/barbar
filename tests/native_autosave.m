#import "../native/settings.m"
#include <assert.h>
const unsigned char BARBAR_APP_ICON[] = {0};
const size_t BARBAR_APP_ICON_LEN = 0;

static NSUInteger writes, themeWrites;
static NSDictionary *requestedWeatherLocation;
void bb_weather_use_location(NSDictionary *options) { requestedWeatherLocation=options; }
static NSDictionary *stored = @{@"bar":@{@"height":@32}};
static NSString *revision = @"initial";
char *barbar_settings_request(const char *json) {
    NSDictionary *request = [NSJSONSerialization JSONObjectWithData:[[NSString stringWithUTF8String:json] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    BOOL theme = [request[@"action"] isEqual:@"save_theme"];
    BOOL valid = theme || ([request[@"revision"] isEqual:revision] && [request[@"document"][@"bar"][@"height"] doubleValue] >= 16);
    if (valid) {
        if (theme) themeWrites++;
        else { assert([request[@"revision"] isEqual:revision]); stored = request[@"document"]; writes++; revision = [NSString stringWithFormat:@"%lu",writes]; }
    }
    NSDictionary *result = valid ? @{@"ok":@YES,@"data":@{@"document":stored,@"effective":stored,@"revision":revision,
        @"themes":@[@{@"name":@"test",@"document":request[@"document"],@"revision":@"theme-saved"}]}} : @{@"ok":@NO,@"error":@"Height must be at least 16"};
    return strdup([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:result options:0 error:nil] encoding:NSUTF8StringEncoding].UTF8String);
}
void barbar_settings_free(char *value) { free(value); }
void barbar_event(const char *json) {}

@interface AutosaveCheck : BBSettings
@end
@implementation AutosaveCheck
- (instancetype)init {
    if ((self = [super initWithWindow:nil])) {
        self.backendQueue = dispatch_queue_create("autosave-check", DISPATCH_QUEUE_SERIAL);
        self.draft = copyJSON(stored); self.configRevision = revision;
        self.invalidFields = [NSMutableSet new]; self.status = [NSTextField new];
        self.themeName = @"test"; self.themeDraft = [NSMutableDictionary new]; self.selectedTheme = @{@"revision":@""};
    }
    return self;
}
- (void)refreshButtons {}
- (void)render {}
- (void)stopLivePreview {}
- (void)updateThemePreview {}
@end
static void waitUntil(BOOL (^condition)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
    while (!condition() && deadline.timeIntervalSinceNow > 0) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    assert(condition());
}
static NSView *findControl(NSView *view, Class type) {
    if ([view isKindOfClass:type]) return view;
    for (NSView *child in view.subviews) { NSView *found = findControl(child,type); if (found) return found; }
    return nil;
}
@interface WindowChromeCheck : BBSettings
@end
@implementation WindowChromeCheck
- (void)request:(NSDictionary *)request themeSave:(BOOL)themeSave {}
@end
@interface StructureCheck : AutosaveCheck
@property NSDictionary *captured;
@end
@implementation StructureCheck
- (void)request:(NSDictionary *)request themeSave:(BOOL)themeSave { self.captured=request; }
@end
static NSControl *namedControl(NSView *view, NSString *name) {
    if ([view isKindOfClass:NSControl.class] && [view.accessibilityLabel isEqual:name]) return (NSControl *)view;
    for (NSView *child in view.subviews) { NSControl *found=namedControl(child,name); if (found) return found; }
    return nil;
}
int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        assert(validAppIdentifier(@"com.example.App") && !validAppIdentifier(@"") && !validAppIdentifier(@"bad app") && !validAppIdentifier(@"bad\nid"));
        NSString *testDirectory=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSString *appPath=[testDirectory stringByAppendingPathComponent:@"Picker Test.app"];
        NSString *contents=[appPath stringByAppendingPathComponent:@"Contents"];
        assert([NSFileManager.defaultManager createDirectoryAtPath:contents withIntermediateDirectories:YES attributes:nil error:nil]);
        assert(([@{@"CFBundleIdentifier":@"io.barbar.picker-test",@"CFBundleName":@"Picker Test",@"CFBundlePackageType":@"APPL"} writeToFile:[contents stringByAppendingPathComponent:@"Info.plist"] atomically:YES]));
        __block NSUInteger appChanges=0;
        BBApplicationPicker *picker=[[BBApplicationPicker alloc] initWithIdentifier:nil changed:^(NSString *identifier){assert([identifier isEqual:@"io.barbar.picker-test"]);appChanges++;}];
        assert([picker.choose.title isEqual:@"Choose App…"]);
        assert([picker selectApplication:[NSURL fileURLWithPath:appPath]] && appChanges==1);
        assert([picker.appIdentifier isEqual:@"io.barbar.picker-test"]);
        assert(![picker selectApplication:[NSURL fileURLWithPath:testDirectory]] && appChanges==1);
        assert(![picker selectApplication:[NSURL fileURLWithPath:@"/does-not-exist.app"]] && appChanges==1);
        NSButton *confirm=[NSButton new]; picker.confirmIdentifier=confirm;
        NSTextField *manual=[NSTextField textFieldWithString:@"bad app"];
        [picker controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:manual]];assert(!confirm.enabled);
        manual.stringValue=@"org.example.Uninstalled";
        [picker controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:manual]];assert(confirm.enabled);
        assert([NSFileManager.defaultManager removeItemAtPath:testDirectory error:nil]);
        NSString *iconPath = [[[NSString stringWithUTF8String:__FILE__] stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"../native/assets/Barbar.icns"];
        NSImage *icon = [[NSImage alloc] initWithContentsOfFile:iconPath];
        assert(icon.valid && icon.representations.count > 0);
        WindowChromeCheck *chrome = [WindowChromeCheck new];
        for (NSValue *size in @[[NSValue valueWithSize:NSMakeSize(880,720)], [NSValue valueWithSize:chrome.window.minSize]]) {
            [chrome.window setFrame:NSMakeRect(0,0,size.sizeValue.width,size.sizeValue.height) display:NO];
            [chrome.window.contentView layoutSubtreeIfNeeded];
            assert(chrome.window.titleVisibility == NSWindowTitleHidden);
            NSSplitViewController *split = (NSSplitViewController *)chrome.window.contentViewController;
            NSView *sidebar = split.splitViewItems.firstObject.viewController.view;
            NSButton *close = chrome.window.accessibilityCloseButton;
            NSRect closeFrame = [close convertRect:close.bounds toView:sidebar];
            assert(close.enabled && NSContainsRect(sidebar.bounds,closeFrame));
            assert([close isDescendantOf:sidebar]);
            assert([chrome.window standardWindowButton:NSWindowCloseButton].hidden);
            assert(close.target == chrome.window && close.action == @selector(performClose:));
            assert(NSMinX([chrome.heading convertRect:chrome.heading.bounds toView:chrome.window.contentView]) > NSMaxX(sidebar.frame));
            if (@available(macOS 26.0, *)) {
                NSGlassEffectView *glass = (NSGlassEffectView *)findControl(sidebar,NSGlassEffectView.class);
                assert(glass && NSContainsRect(glass.bounds,[close convertRect:close.bounds toView:glass]));
                NSRect buttonFrame = [close convertRect:close.bounds toView:glass.contentView];
                assert(fabs(NSMinX(buttonFrame)-22) < 1);
                assert(fabs(NSHeight(glass.contentView.bounds)-NSMaxY(buttonFrame)-20) < 1);
                assert(fabs(NSMinX(glass.frame)-8) < 1 && fabs(NSWidth(sidebar.bounds)-NSMaxX(glass.frame)-8) < 1);
            } else {
                NSVisualEffectView *material = (NSVisualEffectView *)findControl(sidebar,NSVisualEffectView.class);
                assert(material.material == NSVisualEffectMaterialSidebar);
            }
        }
        settings = chrome;
        bb_settings_show();
        waitUntil(^BOOL { return NSApp.activationPolicy == NSApplicationActivationPolicyRegular && chrome.window.visible; });
        [chrome.window performClose:nil];
        waitUntil(^BOOL { return NSApp.activationPolicy == NSApplicationActivationPolicyAccessory && !chrome.window.visible; });
        bb_settings_show();
        waitUntil(^BOOL { return NSApp.activationPolicy == NSApplicationActivationPolicyRegular && chrome.window.visible; });
        [chrome.window performClose:nil]; settings = nil;
        puts("App icon checks passed: ICNS decoding, Dock visibility follows Settings, reopening");
        puts("Settings chrome checks passed: hidden title, traffic lights inside sidebar, minimum window size");
        AutosaveCheck *editor = [AutosaveCheck new];
        settings = editor; actions = [BBSettingsActions new]; editor.busy = YES;
        assert(bb_settings_should_terminate() == NSTerminateCancel);
        editor.busy = NO; editor.quitAfterSave = NO;
        assert(bb_settings_should_terminate() == NSTerminateNow);
        settings = nil;
        [editor setValue:@40 path:@[@"bar",@"height"]];
        [editor setValue:@41 path:@[@"bar",@"height"]];
        waitUntil(^BOOL { return !editor.dirty && !editor.busy; });
        assert(writes == 1 && [stored[@"bar"][@"height"] intValue] == 41);
        [editor setValue:@42 path:@[@"bar",@"height"]]; [editor savePending];
        [editor setValue:@43 path:@[@"bar",@"height"]];
        waitUntil(^BOOL { return !editor.dirty && !editor.busy; });
        assert(writes == 3 && [stored[@"bar"][@"height"] intValue] == 43);
        [editor setValue:@1 path:@[@"bar",@"height"]];
        waitUntil(^BOOL { return editor.saveFailed && !editor.busy; });
        assert(editor.dirty && writes == 3 && [editor.draft[@"bar"][@"height"] intValue] == 1);
        [editor setValue:@44 path:@[@"bar",@"height"]];
        waitUntil(^BOOL { return !editor.dirty && !editor.busy; });
        assert(!editor.saveFailed && writes == 4);
        editor.page = 3; [editor setValue:@"#abcdef" path:@[@"palette",@"accent"]];
        waitUntil(^BOOL { return !editor.themeDirty && !editor.busy; });
        assert(themeWrites == 1 && [editor.selectedTheme[@"revision"] isEqual:@"theme-saved"]);
        editor.page = 0; [editor setValue:@45 path:@[@"bar",@"height"]];
        assert(![editor windowShouldClose:[NSWindow new]] && editor.closeAfterSave);
        waitUntil(^BOOL { return !editor.dirty && !editor.busy; });
        assert(writes == 5 && !editor.closeAfterSave);
        editor.page = 2; editor.widgetPage = 1; editor.widgetName = @"zulu";
        editor.snapshot = @{@"widget_catalog":@[@{@"item":@{@"name":@"zulu"}},@{@"item":@{@"name":@"alpha"}}]};
        assert([[editor currentWidget][@"name"] isEqual:@"zulu"]);
        editor.snapshot = @{@"widget_catalog":@[@{@"item":@{@"name":@"alpha"}},@{@"item":@{@"name":@"zulu"}}]};
        assert([[editor currentWidget][@"name"] isEqual:@"zulu"]);
        editor.draft[@"widgets"] = copyJSON(@{@"zulu":@{@"position":@"right",@"drawing":@NO,@"background":@"#abcdef"}});
        [editor resetWidgetAppearance:@"zulu"];
        assert([editor.draft[@"widgets"][@"zulu"] isEqual:(@{@"position":@"right",@"drawing":@NO})]);
        waitUntil(^BOOL { return !editor.dirty && !editor.busy; });
        NSTextField *invalid = [NSTextField textFieldWithString:@"invalid"];
        objc_setAssociatedObject(invalid,&bindingKey,@{@"path":@[@"items",@0,@"samples",@0],@"type":@"number"},OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [editor fieldChanged:invalid]; assert(editor.invalidFields.count == 1);
        NSSegmentedControl *mode = [NSSegmentedControl segmentedControlWithLabels:@[@"Layout",@"Appearance",@"Static items"] trackingMode:NSSegmentSwitchTrackingSelectOne target:nil action:nil];
        mode.selectedSegment = 0; [editor widgetModeChanged:mode]; assert(editor.widgetPage == 1 && mode.selectedSegment == 1);
        [editor.invalidFields removeAllObjects];
        NSStackView *fields = [NSStackView new];
        [editor field:@"interval_ms" value:@10000 path:@[@"plugins",@0,@"interval_ms"] to:fields];
        NSStepper *stepper = (NSStepper *)findControl(fields,NSStepper.class);
        assert(stepper.doubleValue == 10000 && stepper.maxValue > 10000 && stepper.increment == 100);
        editor.draft[@"plugins"] = copyJSON(@[@{@"interval_ms":@10000}]);
        NSTextField *interval = objc_getAssociatedObject(stepper,&bindingKey);
        interval.stringValue = @"100000000"; [editor fieldChanged:interval];
        assert(stepper.doubleValue == 100000000 && stepper.maxValue >= 100000000);
        waitUntil(^BOOL { return !editor.dirty && !editor.busy; });
        editor.page = 3; editor.selectedTheme = @{@"preview":@{@"palette":@{@"accent":@"#0000ff"}}};
        fields = [NSStackView new];
        [editor field:@"background" value:@"@accent" path:@[@"bar",@"background"] to:fields];
        NSColorWell *well = (NSColorWell *)findControl(fields,NSColorWell.class);
        assert([well.color isEqual:hexColor(@"#0000ff")]);
        editor.draftPreview = @{@"palette":@{@"accent":@"#00ff00"}}; [editor refreshThemeSwatches:fields];
        assert([well.color isEqual:hexColor(@"#00ff00")]);
        editor.page = 0; [editor setValue:@46 path:@[@"bar",@"height"]];
        editor.page = 3; [editor setValue:@"#123456" path:@[@"palette",@"accent"]];
        NSString *originalRevision = editor.configRevision; NSUInteger beforeConflict = writes;
        revision = @"external-edit"; stored = @{@"bar":@{@"height":@64}};
        [editor savePending];
        waitUntil(^BOOL { return editor.saveFailed && !editor.busy; });
        assert(writes == beforeConflict && [editor.configRevision isEqual:originalRevision]);
        assert([stored[@"bar"][@"height"] intValue] == 64 && [editor.draft[@"bar"][@"height"] intValue] == 46);
        StructureCheck *structure=[StructureCheck new]; structure.body=[NSStackView new]; structure.effective=copyJSON(@{@"bar":@{@"height":@32},@"plugins":@[]});
        structure.page=5;
        structure.draft=copyJSON(@{@"wm":@{@"enabled":@NO,@"remember_app_workspaces":@YES,@"workspaces":@[@"1",@"2"],@"workspace_monitors":@{},@"gaps":@{@"inner":@8,@"outer":@8},@"borders":@{@"enabled":@YES,@"width":@2,@"radius":@10,@"active_color":@"#0088ff",@"inactive_color":@"#444444"},@"mode":@{@"main":@{@"binding":@{@"alt-h":@"focus right"}}},@"key_mapping":@{@"preset":@"qwerty",@"aliases":@{}},@"rules":@[]}});
        structure.effective=copyJSON(structure.draft);
        [structure renderWM]; assert(structure.body.arrangedSubviews.count>=5);
        [structure wmPreset:nil];
        assert(![structure.draft[@"wm"][@"enabled"] boolValue]);
        assert([structure.draft[@"wm"][@"mode"][@"main"][@"binding"][@"alt-h"] isEqual:@"focus right"]);
        assert([structure.draft[@"wm"][@"mode"][@"main"][@"binding"][@"alt-2"] isEqual:@"workspace 2"]);
        assert([structure.draft[@"wm"][@"mode"][@"resize"][@"binding"][@"esc"] isEqual:@"mode main"]);
        puts("Window manager Settings checks passed: disabled controls render, shortcuts preserve custom bindings and keep WM disabled");
        structure.effective=copyJSON(@{@"bar":@{@"height":@32},@"plugins":@[]});
        structure.page=3; structure.themeName=@"new"; structure.themeDraft=copyJSON(@{@"bar":@{@"background":@"#123456"}});
        structure.draft=copyJSON(@{@"bar":@{@"height":@32,@"padding_top":@8,@"background":@"#abcdef",@"display_overrides":@{@"2":@{@"height":@40,@"background":@"#ffffff"}}}});
        [structure applyTheme:nil];
        assert(!structure.captured[@"document"][@"bar"][@"background"]);
        assert([structure.captured[@"document"][@"bar"][@"height"] intValue]==32);
        assert([structure.captured[@"document"][@"bar"][@"display_overrides"][@"2"][@"height"] intValue]==40);
        assert(!structure.captured[@"document"][@"bar"][@"display_overrides"][@"2"][@"background"]);
        assert([structure.themeDraft[@"bar"][@"background"] isEqual:@"#123456"]);
        structure.page=1; structure.displayID=@"99"; structure.effective=copyJSON(@{@"bar":@{@"height":@32,@"font_size":@13,@"display_overrides":@{@"99":@{@"height":@40}}}}); structure.draft=copyJSON(@{@"bar":@{@"display_overrides":@{@"99":@{@"height":@40}}}});
        [structure resetDisplay:nil]; [structure renderBar]; assert(!structure.displayID);
        assert(!structure.draft[@"bar"][@"height"] && !structure.draft[@"bar"][@"display_overrides"][@"99"]);
        structure.page=2; structure.body=[NSStackView new];
        structure.draft=copyJSON(@{@"plugins":@[@{@"name":@"custom",@"source":@"github:owner/repo",@"settings":@{@"path":@"/tmp",@"format":@"json",@"city":@"Town"}}]});
        [structure renderPluginAdvanced:0];
        assert(namedControl(structure.body,@"Disk path") && namedControl(structure.body,@"Format") && namedControl(structure.body,@"Location"));
        NSStackView *typography=[NSStackView new];
        [structure field:@"Text size" value:NSNull.null path:@[@"widgets",@"clock",@"label_style",@"size"] to:typography];
        NSStepper *sizeStepper=(NSStepper *)findControl(typography,NSStepper.class); assert(sizeStepper.doubleValue==13);
        NSTextField *size=(NSTextField *)namedControl(typography,@"Text size"); size.stringValue=@"14"; [structure fieldChanged:size];
        assert([structure.draft[@"widgets"][@"clock"][@"label_style"][@"size"] isKindOfClass:NSNumber.class]);
        size.stringValue=@""; [structure fieldChanged:size]; assert(!structure.draft[@"widgets"][@"clock"][@"label_style"][@"size"]);
        structure.widgetName=@"clock"; structure.inspectorPlugin=nil; structure.snapshot=@{@"widget_catalog":@[@{@"item":@{@"name":@"clock"},@"plugin":@"custom"}]};
        assert([structure selectedPluginIndex]==0);
        structure.draft[@"plugins"]=copyJSON(@[@{@"name":@"other"},@{@"name":@"custom"}]); assert([structure selectedPluginIndex]==1);
        structure.draft[@"plugins"]=copyJSON(@[@{@"name":@"date",@"source":@"builtin:date",@"settings":@{@"calendar_app":@7}},@{@"name":@"clocks",@"source":@"builtin:world_clocks",@"settings":@{@"zones":@7}}]);
        [structure renderPluginOptions:0]; [structure renderPluginOptions:1];
        structure.body=[NSStackView new];
        structure.draft[@"plugins"]=copyJSON(@[@{@"name":@"forecast",@"source":@"builtin:weather",@"settings":@{@"city":@"Paris",@"item":@"local-weather",@"fahrenheit":@YES}}]);
        [structure renderPluginOptions:0];
        NSButton *location=(NSButton *)findControl(structure.body,NSButton.class);
        assert([location.title isEqual:@"Use Current Location…"]);
        [structure useWeatherLocation:location];
        assert([structure.draft[@"plugins"][0][@"settings"][@"city"] isEqual:@""] && structure.dirty);
        assert([requestedWeatherLocation[@"item"] isEqual:@"local-weather"] && [requestedWeatherLocation[@"fahrenheit"] boolValue]);
        assert([requestedWeatherLocation[@"city"] isEqual:@""]);
        structure.draft[@"wm"]=copyJSON(@{@"floating":@{@"automatic":@NO,@"apps":@[@"example.A"],@"tiled_apps":@[]}});
        [structure setFloatingApp:@"example.A" tiled:YES];
        assert(![structure.draft[@"wm"][@"floating"][@"automatic"] boolValue]);
        assert([structure.draft[@"wm"][@"floating"][@"apps"] count]==0);
        assert([structure.draft[@"wm"][@"floating"][@"tiled_apps"] isEqual:@[@"example.A"]]);
        [structure setFloatingApp:@"example.A" tiled:YES];
        assert([structure.draft[@"wm"][@"floating"][@"tiled_apps"] count]==1);
        [structure setFloatingApp:@"bad app" tiled:NO];
        assert([structure.draft[@"wm"][@"floating"][@"apps"] count]==0);
        BBApplicationPicker *calendar=[structure applicationPicker:@"com.apple.iCal" path:@[@"calendar_app"]];
        calendar.changed(@"org.example.Calendar");assert([structure.draft[@"calendar_app"] isEqual:@"org.example.Calendar"] && structure.dirty);
        puts("App picker checks passed: bundle extraction, invalid selection, manual identifiers, calendar binding, atomic floating exceptions");
        structure.invalidFields=[NSMutableSet setWithObject:[NSTextField new]]; requestedWeatherLocation=nil;
        [structure useWeatherLocation:location]; assert(!requestedWeatherLocation);
        [structure.autosaveTimer invalidate];
        puts("Settings structure checks passed: appearance-only theme adoption, sparse display reset, custom options, nullable sizes, stable ownership, malformed options");
        puts("Council regressions passed: stable selection, appearance-only reset, invalid array input, mode guard, interval stepper, theme swatches, external edit conflict");
        puts("Native autosave checks passed: debounce, edits during save, failed saves, theme edits, close flush");
    }
}
