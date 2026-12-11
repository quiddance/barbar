#import "settings.h"
#import "fonts.h"
#import "utilities.h"
#import <objc/runtime.h>

extern char *barbar_settings_request(const char *request);
extern void barbar_settings_free(char *value);
extern const unsigned char BARBAR_APP_ICON[];
extern const size_t BARBAR_APP_ICON_LEN;
static char bindingKey;

static id copyJSON(id value) {
    return [NSJSONSerialization JSONObjectWithData:[NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingFragmentsAllowed error:nil]
                                         options:NSJSONReadingMutableContainers | NSJSONReadingFragmentsAllowed error:nil];
}
static id at(id value, NSArray *path) {
    for (id key in path) {
        if ([key isKindOfClass:NSNumber.class]) {
            if (![value isKindOfClass:NSArray.class] || [key unsignedIntegerValue] >= [value count]) return nil;
            value = value[[key unsignedIntegerValue]];
        } else {
            if (![value isKindOfClass:NSDictionary.class]) return nil;
            value = value[key];
        }
    }
    return value;
}
static void merge(NSMutableDictionary *base, NSDictionary *overrides) {
    for (NSString *key in overrides) {
        if ([base[key] isKindOfClass:NSDictionary.class] && [overrides[key] isKindOfClass:NSDictionary.class]) merge(base[key], overrides[key]);
        else base[key] = copyJSON(overrides[key]);
    }
}
static NSString *title(id rawKey) {
    NSString *key = [rawKey description];
    NSDictionary *names = @{
        @"auto_reload":@"Reload external changes", @"calendar_app":@"Calendar application",
        @"displays":@"Show on", @"all":@"All displays", @"main":@"Main display",
        @"show_in_fullscreen":@"Show in full screen", @"animation_ms":@"Animation duration",
        @"font_size":@"Text size", @"corner_radius":@"Corner radius", @"offset":@"Distance from edge",
        @"margin":@"Side margins", @"gap":@"Space between items", @"padding":@"Horizontal padding", @"height":@"Content height",
        @"padding_top":@"Top padding", @"padding_bottom":@"Bottom padding",
        @"blur":@"Blur background", @"shadow":@"Drop shadow", @"foreground":@"Text color",
        @"city":@"Location", @"fahrenheit":@"Use Fahrenheit", @"show_time":@"Show first clock in the bar", @"collapsed":@"Keep in overflow",
        @"hide_empty":@"Hide empty workspaces", @"show_apps":@"Show app names", @"full_name":@"Show full language name", @"show_label":@"Show label", @"graph":@"Show graph", @"path":@"Disk path", @"format":@"Format", @"fullscreen":@"Include full-screen spaces",
        @"drawing":@"Show widget", @"clickable":@"Enable click actions", @"kind":@"Item type",
        @"percent":@"Percentage", @"bytes":@"Memory used", @"free":@"Free space", @"shrink":@"Shorten labels, then overflow", @"hide":@"Move to overflow",
        @"label_style":@"Label typography", @"icon_style":@"Icon typography",
        @"interval_ms":@"Refresh interval", @"display_overrides":@"Per-display settings",
        @"y_offset":@"Vertical offset", @"max_chars":@"Character limit", @"wifi":@"Wi-Fi",
        @"cpu":@"CPU", @"input_source":@"Keyboard input", @"detectors":@"System events",
        @"automatic":@"Detect dialogs & utility windows", @"remember_app_workspaces":@"Remember workspaces & layouts", @"active_color":@"Focused window", @"inactive_color":@"Other windows", @"accordion_padding":@"Accordion spacing", @"inner":@"Between windows", @"outer":@"Screen edges",
        @"show_settings_button":@"Settings shortcut in bar", @"show_icon":@"Show icon", @"widget_text_color":@"Text color", @"widget_icon_color":@"Icon color", @"widget_background":@"Widget background", @"widget_text_font":@"Text font", @"widget_icon_font":@"Icon font", @"padding_left":@"Left padding", @"padding_right":@"Right padding", @"name":@"Name", @"notch_left":@"Left of notch", @"notch_right":@"Right of notch"
    };
    if (names[key]) return names[key];
    NSString *words = [key stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    return words.length ? [[[words substringToIndex:1] uppercaseString] stringByAppendingString:[words substringFromIndex:1]] : @"";
}
static NSArray *orderedKeys(NSDictionary *object) {
    NSArray *order = @[@"name",@"label",@"icon",@"kind",@"position",@"displays",@"height",@"margin",@"offset",@"gap",@"padding",@"padding_top",@"padding_bottom",@"corner_radius",@"drawing",@"clickable",@"auto_reload",@"calendar_app",@"font",@"font_size",@"background",@"foreground",@"accent",@"muted",@"border",@"blur",@"shadow",@"border_color",@"border_width",@"show_in_fullscreen",@"hidden",@"overflow",@"animation_ms"];
    NSMutableArray *keys = [NSMutableArray new];
    for (NSString *key in order) if (object[key]) [keys addObject:key];
    for (NSString *key in [object.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) if (![keys containsObject:key]) [keys addObject:key];
    return keys;
}
static NSDictionary *subset(NSDictionary *object, NSArray *keys) {
    NSMutableDictionary *result = [NSMutableDictionary new];
    for (NSString *key in keys) if (object[key]) result[key] = object[key];
    return result;
}
static NSTextField *label(NSString *text, CGFloat size, NSFontWeight weight) {
    NSTextField *view = [NSTextField wrappingLabelWithString:text ?: @""];
    view.font = [NSFont systemFontOfSize:size weight:weight];
    return view;
}
@interface BBSettingsStack : NSStackView
@end
@implementation BBSettingsStack
- (BOOL)isFlipped { return YES; }
@end
@interface BBSettingsSplitView : NSSplitView
@end
@implementation BBSettingsSplitView
- (void)drawDividerInRect:(NSRect)rect {}
@end
static NSStackView *stack(BOOL horizontal) {
    NSStackView *view = [BBSettingsStack new];
    view.orientation = horizontal ? NSUserInterfaceLayoutOrientationHorizontal : NSUserInterfaceLayoutOrientationVertical;
    view.alignment = horizontal ? NSLayoutAttributeCenterY : NSLayoutAttributeLeading;
    view.spacing = horizontal ? 12 : 10;
    return view;
}
static NSColor *hexColor(NSString *hex) {
    if (![hex isKindOfClass:NSString.class] || ![hex hasPrefix:@"#"] || (hex.length != 7 && hex.length != 9)) return NSColor.controlAccentColor;
    unsigned long long value = 0;
    [[NSScanner scannerWithString:[hex substringFromIndex:1]] scanHexLongLong:&value];
    if (hex.length == 7) value = (value << 8) | 255;
    return [NSColor colorWithSRGBRed:((value >> 24) & 255)/255. green:((value >> 16) & 255)/255. blue:((value >> 8)&255)/255. alpha:(value&255)/255.];
}

static BOOL validAppIdentifier(NSString *identifier) {
    return identifier.length && [identifier lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 256 &&
        [identifier rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location == NSNotFound &&
        [identifier rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound;
}
static NSString *applicationName(NSString *identifier) {
    NSURL *url=identifier.length ? [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:identifier] : nil;
    return url ? [[NSFileManager.defaultManager displayNameAtPath:url.path] stringByDeletingPathExtension] : identifier;
}
@interface BBApplicationPicker : NSStackView <NSTextFieldDelegate>
@property(nonatomic,copy) NSString *appIdentifier;
@property NSButton *choose;
@property(weak) NSButton *confirmIdentifier;
@property(copy) void (^changed)(NSString *);
- (instancetype)initWithIdentifier:(NSString *)identifier changed:(void (^)(NSString *))changed;
- (BOOL)selectApplication:(NSURL *)url;
@end
@implementation BBApplicationPicker
- (instancetype)initWithIdentifier:(NSString *)identifier changed:(void (^)(NSString *))changed {
    if ((self=[super initWithFrame:NSZeroRect])) {
        self.orientation=NSUserInterfaceLayoutOrientationHorizontal; self.alignment=NSLayoutAttributeCenterY; self.spacing=8;
        self.changed=changed;
        self.choose=[NSButton buttonWithTitle:@"Choose App…" target:self action:@selector(chooseApplication:)];
        self.choose.imagePosition=NSImageLeft; self.choose.imageScaling=NSImageScaleProportionallyDown;
        self.choose.lineBreakMode=NSLineBreakByTruncatingMiddle;
        [self.choose.widthAnchor constraintLessThanOrEqualToConstant:240].active=YES;
        [self addArrangedSubview:self.choose];
        NSButton *manual=[NSButton buttonWithTitle:@"Identifier…" target:self action:@selector(enterIdentifier:)];
        manual.bordered=NO; manual.controlSize=NSControlSizeSmall; manual.font=[NSFont systemFontOfSize:11];
        manual.contentTintColor=NSColor.secondaryLabelColor;
        manual.accessibilityLabel=@"Enter application identifier";
        manual.toolTip=@"Use an identifier for an app you can’t locate.";
        [self addArrangedSubview:manual]; self.appIdentifier=identifier?:@"";
    }
    return self;
}
- (void)setAppIdentifier:(NSString *)identifier {
    _appIdentifier=[identifier copy];
    NSURL *url=identifier.length ? [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:identifier] : nil;
    self.choose.title=identifier.length ? applicationName(identifier) : @"Choose App…";
    NSImage *icon=url ? [[NSWorkspace.sharedWorkspace iconForFile:url.path] copy] : nil; icon.size=NSMakeSize(18,18);
    self.choose.image=icon; self.choose.toolTip=identifier.length?identifier:@"Choose an application from any folder.";
    self.choose.accessibilityLabel=[NSString stringWithFormat:@"Choose application: %@",self.choose.title];
}
- (BOOL)selectApplication:(NSURL *)url {
    NSString *identifier=[NSBundle bundleWithURL:url].bundleIdentifier;
    if (![url.pathExtension.lowercaseString isEqual:@"app"] || !validAppIdentifier(identifier)) return NO;
    self.appIdentifier=identifier; if(self.changed)self.changed(identifier); return YES;
}
- (void)chooseApplication:(id)sender {
    NSOpenPanel *panel=[NSOpenPanel openPanel]; panel.canChooseDirectories=NO; panel.canChooseFiles=YES;
    panel.allowsMultipleSelection=NO; panel.treatsFilePackagesAsDirectories=NO;
    panel.directoryURL=[NSURL fileURLWithPath:@"/Applications"]; panel.prompt=@"Choose App";
    panel.message=@"Choose an application. You can browse to any folder.";
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if(response!=NSModalResponseOK)return;
        if(![self selectApplication:panel.URL]) {
            NSAlert *error=[NSAlert new]; error.messageText=@"Choose an application";
            error.informativeText=@"Select an .app with an application identifier.";
            [error beginSheetModalForWindow:self.window completionHandler:nil];
        }
    }];
}
- (void)enterIdentifier:(id)sender {
    NSAlert *alert=[NSAlert new]; alert.messageText=@"Application Identifier";
    alert.informativeText=@"For apps you can’t locate in a folder.";
    NSTextField *field=[NSTextField textFieldWithString:self.appIdentifier]; field.frame=NSMakeRect(0,0,320,24);
    field.placeholderString=@"com.example.App"; field.accessibilityLabel=@"Application identifier"; field.delegate=self;
    alert.accessoryView=field; self.confirmIdentifier=[alert addButtonWithTitle:@"Use Identifier"];
    self.confirmIdentifier.enabled=validAppIdentifier(field.stringValue); [alert addButtonWithTitle:@"Cancel"];
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if(response==NSAlertFirstButtonReturn && validAppIdentifier(field.stringValue)) {
            self.appIdentifier=field.stringValue; if(self.changed)self.changed(self.appIdentifier);
        }
    }];
    [alert.window makeFirstResponder:field];
}
- (void)controlTextDidChange:(NSNotification *)notification {
    self.confirmIdentifier.enabled=validAppIdentifier([(NSTextField *)notification.object stringValue]);
}
@end

@interface BBThemePreview : NSView
@property NSDictionary *theme;
@end
@implementation BBThemePreview
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    NSDictionary *bar = self.theme[@"bar"];
    [NSColor.controlBackgroundColor setFill];
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:10 yRadius:10] fill];
    NSRect rect = NSInsetRect(self.bounds, 18, 22);
    CGFloat totalHeight = (bar[@"height"] ? [bar[@"height"] doubleValue] : 32) + [bar[@"padding_top"] doubleValue] + [bar[@"padding_bottom"] doubleValue];
    CGFloat height = MIN(54, MAX(28, totalHeight));
    rect.origin.y = (self.bounds.size.height-height)/2; rect.size.height = height;
    CGFloat radius = bar[@"corner_radius"] ? [bar[@"corner_radius"] doubleValue] : 10;
    [hexColor(bar[@"background"]) setFill];
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius]; [shape fill];
    if ([bar[@"border_width"] doubleValue] > 0) { [hexColor(bar[@"border_color"]) setStroke]; shape.lineWidth = MIN(4,[bar[@"border_width"] doubleValue]); [shape stroke]; }
    CGFloat size = bar[@"font_size"] ? [bar[@"font_size"] doubleValue] : 12;
    NSFont *font = bb_font(bar[@"font"] ?: @"", MIN(20,size));
    NSDictionary *attributes = @{NSFontAttributeName:font, NSForegroundColorAttributeName:hexColor(bar[@"foreground"])};
    CGFloat centerY = NSMidY(rect) + ([bar[@"padding_top"] doubleValue] - [bar[@"padding_bottom"] doubleValue]) * height / totalHeight / 2;
    CGFloat y = centerY-font.pointSize/2-2;
    [@"◈  barbar" drawAtPoint:NSMakePoint(NSMinX(rect)+14,y) withAttributes:attributes];
    NSString *right = @"♫   72%   10:09";
    [right drawAtPoint:NSMakePoint(NSMaxX(rect)-14-[right sizeWithAttributes:attributes].width,y) withAttributes:attributes];
    [hexColor(bar[@"accent"]) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(NSMidX(rect)-24,centerY-9,48,18) xRadius:5 yRadius:5] fill];
    [@"1   2" drawAtPoint:NSMakePoint(NSMidX(rect)-15,centerY-7) withAttributes:@{NSFontAttributeName:[NSFont systemFontOfSize:11 weight:NSFontWeightSemibold], NSForegroundColorAttributeName:hexColor(bar[@"background"])}];
}
@end

@interface BBThemeCard : NSButton
@property NSDictionary *theme;
@property BOOL selected;
@property BOOL active;
@end
@implementation BBThemeCard
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    NSRect bounds = NSInsetRect(self.bounds, 2, 2);
    [NSColor.controlBackgroundColor setFill];
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:bounds xRadius:10 yRadius:10]; [shape fill];
    [(self.selected ? NSColor.controlAccentColor : NSColor.separatorColor) setStroke];
    shape.lineWidth = self.selected ? 2 : 0.5; [shape stroke];
    NSDictionary *bar = self.theme[@"preview"][@"bar"];
    NSRect sample = NSMakeRect(14,14,self.bounds.size.width-28,30);
    [hexColor(bar[@"background"]) setFill]; [[NSBezierPath bezierPathWithRoundedRect:sample xRadius:6 yRadius:6] fill];
    [@"◈  barbar" drawAtPoint:NSMakePoint(23,22) withAttributes:@{NSFontAttributeName:[NSFont systemFontOfSize:10 weight:NSFontWeightMedium],NSForegroundColorAttributeName:hexColor(bar[@"foreground"])}];
    [hexColor(bar[@"accent"]) setFill]; [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(NSMaxX(sample)-26,25,14,5) xRadius:2 yRadius:2] fill];
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new]; paragraph.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.title drawInRect:NSMakeRect(14,54,self.bounds.size.width-28,18) withAttributes:@{NSFontAttributeName:[NSFont systemFontOfSize:12 weight:NSFontWeightSemibold],NSForegroundColorAttributeName:NSColor.labelColor,NSParagraphStyleAttributeName:paragraph}];
    NSString *caption = self.active ? @"Current theme" : self.theme[@"error"] ? @"Needs attention" : @"Select to customize";
    [caption drawAtPoint:NSMakePoint(14,76) withAttributes:@{NSFontAttributeName:[NSFont systemFontOfSize:10],NSForegroundColorAttributeName:self.active ? NSColor.controlAccentColor : NSColor.secondaryLabelColor}];
}
@end

static NSArray *barAppearanceKeys(void) { return @[@"background",@"foreground",@"accent",@"font",@"font_size",@"corner_radius",@"blur",@"shadow",@"border_color",@"border_width",@"animation_ms"]; }
static NSArray *barLayoutKeys(void) { return @[@"position",@"height",@"margin",@"offset",@"padding",@"padding_top",@"padding_bottom",@"gap",@"hidden",@"show_in_fullscreen",@"overflow"]; }
static NSDictionary *pluginOptionDefaults(void) {
return @{
        @"aerospace":@{@"hide_empty":@NO,@"show_apps":@YES}, @"spaces":@{@"show_apps":@NO,@"fullscreen":@NO},
        @"cpu":@{@"graph":@NO},@"memory":@{@"graph":@NO,@"format":@"percent"},@"disc":@{@"path":@"/",@"format":@"percent"},
        @"wifi":@{@"show_label":@NO},@"bluetooth":@{@"show_label":@NO},@"input_source":@{@"full_name":@NO},
        @"weather":@{@"city":@"",@"fahrenheit":@NO},@"temperature":@{@"fahrenheit":@NO},
        @"world_clocks":@{@"show_time":@NO},@"clock":@{@"format":@"%a %d %b  %H:%M"},@"time":@{@"format":@"%H:%M"},@"date":@{@"format":@"%a %d %b"}};
}
static NSDictionary *pluginNames(void) {
return @{@"wm":@"Window Manager Workspaces",@"temperature":@"CPU Temperature & Fans",@"network":@"Network Traffic",@"awake":@"Keep Awake",@"timer":@"Timer",@"weather":@"Weather",@"world_clocks":@"World Clocks",@"volume":@"Volume & Audio Devices",@"date":@"Date & Calendar",@"spotify":@"Spotify",@"cpu":@"CPU",@"memory":@"Memory",@"disc":@"Disk",@"battery":@"Battery",@"wifi":@"Wi-Fi",@"bluetooth":@"Bluetooth",@"time":@"Clock",@"clock":@"Date & Time",@"input_source":@"Input Source",@"aerospace":@"AeroSpace",@"spaces":@"Spaces",@"media":@"Now Playing"};
}
@interface BBPlacementPreview : NSView
@property NSDictionary *bar;
@end
@implementation BBPlacementPreview
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    NSRect screen=NSInsetRect(self.bounds,22,10);
    [NSColor.controlBackgroundColor setFill]; [[NSBezierPath bezierPathWithRoundedRect:screen xRadius:12 yRadius:12] fill];
    [NSColor.separatorColor setStroke]; NSBezierPath *edge=[NSBezierPath bezierPathWithRoundedRect:screen xRadius:12 yRadius:12]; edge.lineWidth=0.5; [edge stroke];
    CGFloat scale=0.5, margin=MIN(70,[self.bar[@"margin"] doubleValue]*scale), offset=MIN(22,[self.bar[@"offset"] doubleValue]*scale);
    CGFloat height=MIN(40,MAX(10,([self.bar[@"height"] doubleValue]+[self.bar[@"padding_top"] doubleValue]+[self.bar[@"padding_bottom"] doubleValue])*scale));
    BOOL bottom=[self.bar[@"position"] isEqual:@"bottom"];
    NSRect bar=NSMakeRect(screen.origin.x+8+margin,bottom ? NSMaxY(screen)-8-offset-height : screen.origin.y+8+offset,screen.size.width-16-2*margin,height);
    [[NSColor.controlAccentColor colorWithAlphaComponent:0.18] setFill]; [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:5 yRadius:5] fill];
    [NSColor.controlAccentColor setFill];
    for (NSUInteger i=0;i<3;i++) [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(bar.origin.x+9+i*14,NSMidY(bar)-3,9,6) xRadius:2 yRadius:2] fill];
    for (NSUInteger i=0;i<3;i++) [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(NSMaxX(bar)-21-i*22,NSMidY(bar)-3,15,6) xRadius:2 yRadius:2] fill];
    [[NSColor.separatorColor colorWithAlphaComponent:0.3] setFill];
    NSRect app=NSMakeRect(screen.origin.x+30,bottom ? screen.origin.y+16 : NSMaxY(bar)+10,screen.size.width-60,36);
    [[NSBezierPath bezierPathWithRoundedRect:app xRadius:5 yRadius:5] fill];
}
@end

@interface BBSettings : NSWindowController <NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate, NSTextFieldDelegate, NSComboBoxDelegate>
@property NSTableView *sidebar;
@property NSStackView *body;
@property NSScrollView *scroll;
@property NSMutableSet *expandedGroups;
@property NSMutableDictionary *scrollPositions;
@property NSInteger renderedPage;
@property BBThemePreview *themePreview;
@property NSTextField *previewStatus;
@property NSUInteger previewGeneration;
@property NSDictionary *draftPreview;
@property BOOL applyAfterSave;
@property NSProgressIndicator *progress;
@property NSButton *applyButton;
@property NSTextField *heading;
@property NSTextField *status;
@property NSButton *saveButton;
@property NSDictionary *snapshot;
@property NSMutableDictionary *draft;
@property NSMutableDictionary *effective;
@property NSMutableDictionary *themeDraft;
@property NSDictionary *selectedTheme;
@property NSString *themeName;
@property NSString *configRevision;
@property NSMutableSet *invalidFields;
@property NSInteger page;
@property NSInteger itemIndex;
@property NSInteger pluginIndex;
@property BOOL dirty;
@property BOOL themeDirty;
@property BOOL busy;
@property BOOL standalone;
@property NSInteger widgetPage;
@property NSString *widgetName;
@property NSString *inspectorPlugin;
@property NSString *displayID;
@property BBPlacementPreview *placementPreview;
@property BOOL catalogStale;
@property NSString *renderedContext;
@property NSPopover *fontHelpPopover;
@property dispatch_queue_t backendQueue;
@property NSString *liveSession;
@property NSButton *liveToggle;
@property NSTextField *liveStatus;
@property NSTimer *liveTimer;
@property NSUInteger liveGeneration;
@property BOOL liveRequestPending;
@property NSTimer *autosaveTimer;
@property BOOL autosaving;
@property BOOL saveFailed;
@property NSUInteger editGeneration;
@property NSUInteger themeGeneration;
@property BOOL closeAfterSave;
@property BOOL quitAfterSave;
@property NSString *pendingTheme;
@property NSString *wmMode;
@end
static BBSettings *settings;

@implementation BBSettings
- (instancetype)init {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 880, 720)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
        backing:NSBackingStoreBuffered defer:NO];
    if (!(self = [super initWithWindow:window])) return nil;
    self.invalidFields = [NSMutableSet new];
    self.backendQueue = dispatch_queue_create("io.barbar.settings", DISPATCH_QUEUE_SERIAL);
    self.liveSession = NSUUID.UUID.UUIDString;
    NSImage *appIcon = [[NSImage alloc] initWithData:[NSData dataWithBytes:BARBAR_APP_ICON length:BARBAR_APP_ICON_LEN]];
    if (appIcon) NSApp.applicationIconImage = appIcon;
    self.expandedGroups = [NSMutableSet new]; self.scrollPositions = [NSMutableDictionary new]; self.renderedPage = -1;
    window.title = @"Barbar Settings";
    window.minSize = NSMakeSize(820, 560);
    window.releasedWhenClosed = NO;
    window.delegate = self;
    window.titlebarAppearsTransparent = YES;
    window.titleVisibility = NSWindowTitleHidden;
    window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    window.toolbarStyle = NSWindowToolbarStyleUnifiedCompact;
    window.toolbar = [[NSToolbar alloc] initWithIdentifier:@"SettingsWindow"];
    [window standardWindowButton:NSWindowMiniaturizeButton].enabled = NO;
    [window standardWindowButton:NSWindowZoomButton].enabled = NO;
    window.collectionBehavior = NSWindowCollectionBehaviorFullScreenNone;
    self.page = MIN(5,MAX(0,[NSUserDefaults.standardUserDefaults integerForKey:@"SettingsPane"]));
    self.widgetPage = 0;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(pluginsChanged:) name:@"BBPluginsChanged" object:nil];
    [window setFrameAutosaveName:@"BarbarSettings"];
    [window center];
    NSSplitViewController *splitController = [NSSplitViewController new];
    splitController.splitView = [BBSettingsSplitView new];
    NSSplitView *split = splitController.splitView;
    split.vertical = YES; split.dividerStyle = NSSplitViewDividerStyleThin;
    split.frame = window.contentView.bounds;
    split.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    NSViewController *sidebarController = [NSViewController new];
    NSView *sidebarHost = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 210, 700)];
    NSView *sidebar;
    NSView *sidebarSurface;
    CGFloat sidebarInset = 0;
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *glass = [NSGlassEffectView new];
        glass.cornerRadius = 16;
        // Keep the glass shadow from creating a differently colored strip behind the sidebar.
        glass.clipsToBounds = YES;
        sidebar = [NSView new]; glass.contentView = sidebar;
        sidebarSurface = glass;
        sidebarInset = 8;
    } else {
        NSVisualEffectView *material = [NSVisualEffectView new];
        material.material = NSVisualEffectMaterialSidebar;
        material.blendingMode = NSVisualEffectBlendingModeBehindWindow;
        sidebar = material; sidebarSurface = material;
    }
    sidebarSurface.translatesAutoresizingMaskIntoConstraints = NO;
    [sidebarHost addSubview:sidebarSurface];
    [NSLayoutConstraint activateConstraints:@[
        [sidebarSurface.leadingAnchor constraintEqualToAnchor:sidebarHost.leadingAnchor constant:sidebarInset],
        [sidebarSurface.trailingAnchor constraintEqualToAnchor:sidebarHost.trailingAnchor constant:-sidebarInset],
        [sidebarSurface.topAnchor constraintEqualToAnchor:sidebarHost.topAnchor constant:sidebarInset],
        [sidebarSurface.bottomAnchor constraintEqualToAnchor:sidebarHost.bottomAnchor constant:-sidebarInset]
    ]];
    sidebarController.view = sidebarHost;
    // Keep the glass full-height so the native window buttons sit inside the sidebar.
    NSSplitViewItem *sidebarItem = [NSSplitViewItem splitViewItemWithViewController:sidebarController];
    sidebarItem.canCollapse = NO;
    sidebarItem.minimumThickness = 210; sidebarItem.maximumThickness = 260;
    sidebarItem.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    NSScrollView *navigation = [NSScrollView new]; navigation.translatesAutoresizingMaskIntoConstraints = NO;
    navigation.drawsBackground = NO;
    self.sidebar = [NSTableView new];
    self.sidebar.headerView = nil; self.sidebar.backgroundColor = NSColor.clearColor;
    self.sidebar.style = NSTableViewStyleInset; self.sidebar.rowHeight = 36;
    self.sidebar.dataSource = self; self.sidebar.delegate = self;
    [self.sidebar addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"section"]];
    navigation.documentView = self.sidebar;
    NSStackView *brand = stack(YES); brand.spacing = 10; brand.translatesAutoresizingMaskIntoConstraints = NO;
    if (appIcon) {
        NSImageView *icon = [NSImageView imageViewWithImage:appIcon];
        icon.imageScaling = NSImageScaleProportionallyUpOrDown;
        icon.accessibilityElement = NO;
        [brand addArrangedSubview:icon];
        [icon.widthAnchor constraintEqualToConstant:44].active = YES;
        [icon.heightAnchor constraintEqualToConstant:44].active = YES;
    }
    NSStackView *brandText = stack(NO); brandText.spacing = 3;
    [brandText addArrangedSubview:label(@"Barbar", 19, NSFontWeightSemibold)];
    NSTextField *caption = label(@"Settings", 11, NSFontWeightRegular); caption.textColor = NSColor.secondaryLabelColor;
    [brandText addArrangedSubview:caption]; [brand addArrangedSubview:brandText]; [sidebar addSubview:brand];
    [NSLayoutConstraint activateConstraints:@[[brand.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:22], [brand.topAnchor constraintEqualToAnchor:sidebar.topAnchor constant:60]]];
    [sidebar addSubview:navigation];
    [NSLayoutConstraint activateConstraints:@[[navigation.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:8], [navigation.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-8], [navigation.topAnchor constraintEqualToAnchor:brand.bottomAnchor constant:22], [navigation.bottomAnchor constraintEqualToAnchor:sidebar.bottomAnchor constant:-12]]];
    [splitController addSplitViewItem:sidebarItem];
    NSView *detail = [[NSView alloc] initWithFrame:NSMakeRect(211, 0, 689, 700)];
    NSViewController *detailController = [NSViewController new]; detailController.view = detail;
    NSSplitViewItem *detailItem = [NSSplitViewItem splitViewItemWithViewController:detailController];
    detailItem.minimumThickness = 580;
    [splitController addSplitViewItem:detailItem];
    sidebarItem.holdingPriority = NSLayoutPriorityDefaultHigh;
    window.contentViewController = splitController;
    NSStackView *windowControls = stack(YES); windowControls.spacing = 8;
    windowControls.translatesAutoresizingMaskIntoConstraints = NO;
    for (NSNumber *kind in @[@(NSWindowCloseButton), @(NSWindowMiniaturizeButton), @(NSWindowZoomButton)]) {
        [window standardWindowButton:kind.integerValue].hidden = YES;
        NSButton *button = [NSWindow standardWindowButton:kind.integerValue forStyleMask:window.styleMask];
        button.enabled = kind.integerValue == NSWindowCloseButton;
        button.target = window;
        if (kind.integerValue == NSWindowCloseButton) {
            button.action = @selector(performClose:); window.accessibilityCloseButton = button;
        } else if (kind.integerValue == NSWindowMiniaturizeButton) {
            button.action = @selector(performMiniaturize:); window.accessibilityMinimizeButton = button;
        } else {
            button.action = @selector(performZoom:); window.accessibilityZoomButton = button;
        }
        NSSize size = button.frame.size;
        [windowControls addArrangedSubview:button];
        [button.widthAnchor constraintEqualToConstant:size.width].active = YES;
        [button.heightAnchor constraintEqualToConstant:size.height].active = YES;
    }
    [sidebar addSubview:windowControls];
    [NSLayoutConstraint activateConstraints:@[
        [windowControls.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:22],
        [windowControls.topAnchor constraintEqualToAnchor:sidebar.topAnchor constant:20]
    ]];
    self.heading = label(@"General", 22, NSFontWeightSemibold);
    self.heading.translatesAutoresizingMaskIntoConstraints = NO;
    [detail addSubview:self.heading];
    NSScrollView *scroll = [NSScrollView new]; self.scroll = scroll; scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.hasVerticalScroller = YES; scroll.drawsBackground = NO;
    self.body = stack(NO); self.body.translatesAutoresizingMaskIntoConstraints = NO;
    self.body.edgeInsets = NSEdgeInsetsMake(2, 0, 24, 0); self.body.spacing = 16;
    scroll.documentView = self.body;
    [detail addSubview:scroll];
    self.status = label(@"Loading settings…", 11, NSFontWeightRegular);
    self.status.textColor = NSColor.secondaryLabelColor;
    [self.status setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.status.maximumNumberOfLines = 2; self.status.lineBreakMode = NSLineBreakByTruncatingTail;
    self.status.translatesAutoresizingMaskIntoConstraints = NO;
    [detail addSubview:self.status];
    self.saveButton = [self button:@"Retry Save" action:@selector(save:) data:nil];
    self.saveButton.bezelColor = NSColor.controlAccentColor;
    self.saveButton.keyEquivalent = @"s"; self.saveButton.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    NSStackView *footer = stack(YES);
    self.progress = [NSProgressIndicator new]; self.progress.style = NSProgressIndicatorStyleSpinning; self.progress.controlSize = NSControlSizeSmall; self.progress.displayedWhenStopped = NO;
    [self.status removeFromSuperview];
    [footer addArrangedSubview:self.status];
    NSView *footerSpace = [NSView new]; [footer addArrangedSubview:footerSpace];
    [footerSpace.widthAnchor constraintGreaterThanOrEqualToConstant:8].active = YES;
    [footer addArrangedSubview:self.progress];
    [footer addArrangedSubview:self.saveButton];
    footer.translatesAutoresizingMaskIntoConstraints = NO;
    [detail addSubview:footer];
    [NSLayoutConstraint activateConstraints:@[
        [self.heading.leadingAnchor constraintEqualToAnchor:detail.leadingAnchor constant:28],
        [self.heading.topAnchor constraintEqualToAnchor:detail.topAnchor constant:22],
        [scroll.leadingAnchor constraintEqualToAnchor:detail.leadingAnchor constant:28],
        [scroll.trailingAnchor constraintEqualToAnchor:detail.trailingAnchor constant:-28],
        [scroll.topAnchor constraintEqualToAnchor:self.heading.bottomAnchor constant:20],
        [scroll.bottomAnchor constraintEqualToAnchor:footer.topAnchor constant:-12],
        [self.body.widthAnchor constraintEqualToAnchor:scroll.contentView.widthAnchor],
        [footer.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
        [footer.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
        [footer.bottomAnchor constraintEqualToAnchor:detail.bottomAnchor constant:-18]
    ]];
    [self.sidebar selectRowIndexes:[NSIndexSet indexSetWithIndex:self.page] byExtendingSelection:NO];
    [self request:@{@"action":@"load"} themeSave:NO];
    return self;
}
- (NSButton *)button:(NSString *)text action:(SEL)action data:(id)data {
    NSButton *button = [NSButton buttonWithTitle:text target:self action:action];
    if (data) objc_setAssociatedObject(button, &bindingKey, data, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return button;
}
- (void)add:(NSView *)view to:(NSStackView *)parent {
    [parent addArrangedSubview:view];
    [view.widthAnchor constraintEqualToAnchor:parent.widthAnchor].active = YES;
}
- (NSStackView *)card:(NSString *)name to:(NSStackView *)parent {
    if (name.length) [parent addArrangedSubview:label(name, 13, NSFontWeightSemibold)];
    NSBox *box = [NSBox new]; box.boxType = NSBoxCustom; box.titlePosition = NSNoTitle;
    box.fillColor = NSColor.controlBackgroundColor; box.borderColor = [NSColor.separatorColor colorWithAlphaComponent:0.45];
    box.borderWidth = 0.5; box.cornerRadius = 12;
    NSStackView *content = stack(NO); content.spacing = 14; content.translatesAutoresizingMaskIntoConstraints = NO;
    [box.contentView addSubview:content];
    [NSLayoutConstraint activateConstraints:@[[content.leadingAnchor constraintEqualToAnchor:box.contentView.leadingAnchor constant:14],
        [content.trailingAnchor constraintEqualToAnchor:box.contentView.trailingAnchor constant:-14],
        [content.topAnchor constraintEqualToAnchor:box.contentView.topAnchor constant:14],
        [content.bottomAnchor constraintEqualToAnchor:box.contentView.bottomAnchor constant:-14]]];
    [self add:box to:parent]; return content;
}
- (void)group:(NSString *)name fields:(NSDictionary *)fields path:(NSArray *)path {
    [self form:fields path:path to:[self card:name to:self.body]];
}
- (NSStackView *)disclosure:(NSString *)name key:(NSString *)key to:(NSStackView *)parent {
    NSString *identity = [NSString stringWithFormat:@"%ld/%ld/%@/%@",self.page,self.page == 2 ? self.itemIndex : self.page == 4 ? self.pluginIndex : 0,self.page == 3 ? self.themeName ?: @"" : @"",key];
    NSStackView *section = stack(NO); section.spacing = 12;
    BOOL open = [self.expandedGroups containsObject:identity];
    NSButton *button = [self button:[NSString stringWithFormat:@"%@  %@",open ? @"▾" : @"▸",name] action:@selector(disclose:) data:@{@"section":section,@"key":identity,@"title":name}];
    button.bordered = NO; button.alignment = NSTextAlignmentLeft; button.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    [button setAccessibilityLabel:name]; [button setAccessibilityValue:open ? @"Expanded" : @"Collapsed"];
    [self add:button to:parent]; [self add:section to:parent]; section.hidden = !open;
    return section;
}
- (void)note:(NSString *)text {
    NSTextField *field = label(text, 12, NSFontWeightRegular); field.textColor = NSColor.secondaryLabelColor;
    [self add:field to:self.body];
}
- (void)request:(NSDictionary *)request themeSave:(BOOL)themeSave {
    [self.autosaveTimer invalidate]; self.autosaveTimer = nil;
    [self stopLivePreview];
    BOOL automatic = self.autosaving;
    NSUInteger editGeneration = self.editGeneration, themeGeneration = self.themeGeneration;
    request = copyJSON(request);
    self.busy = YES;
    [self refreshButtons];
    self.status.stringValue = [request[@"action"] isEqual:@"load"] ? @"Loading settings…" : @"Saving changes…";
    [self.progress startAnimation:nil];
    // File validation and daemon reloads must never block AppKit's main thread.
    dispatch_async(self.backendQueue, ^{
        NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
        char *response = barbar_settings_request([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
        NSDictionary *result = [NSJSONSerialization JSONObjectWithData:[[NSString stringWithUTF8String:response] dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingMutableContainers error:nil];
        barbar_settings_free(response);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.busy = NO; self.autosaving = NO; [self.progress stopAnimation:nil];
            if ([result[@"ok"] boolValue]) {
                self.snapshot = result[@"data"];
                self.saveFailed = NO;
                self.effective = copyJSON(self.snapshot[@"effective"]);
                if (!themeSave || !self.dirty) self.configRevision = self.snapshot[@"revision"];
                if ((!themeSave || !self.dirty) && editGeneration == self.editGeneration) {
                    self.draft = copyJSON(self.snapshot[@"document"]);
                    self.dirty = NO;
                }
                if ((themeSave && themeGeneration == self.themeGeneration) || [request[@"action"] isEqual:@"load"]) self.themeDirty = NO;
                if (!automatic || self.catalogStale) {
                    self.catalogStale=NO;
                    if (!self.themeDirty) [self selectThemeNamed:themeSave ? request[@"name"] : self.themeName ?: self.draft[@"theme"] ?: @"default"];
                    [self render];
                } else if (themeSave) {
                    for (NSDictionary *theme in self.snapshot[@"themes"]) if ([theme[@"name"] isEqual:self.themeName]) self.selectedTheme = theme;
                }
                self.status.stringValue = (self.dirty || self.themeDirty) ? @"Saving automatically…" : self.snapshot[@"message"] ?: @"All changes saved";
            } else {
                self.status.stringValue = result[@"error"] ?: @"Unable to load settings.";
                self.saveFailed = YES; self.closeAfterSave = NO; self.quitAfterSave = NO; self.pendingTheme = nil;
                NSAlert *alert = [NSAlert new]; alert.messageText = @"Settings couldn’t be saved or loaded";
                alert.informativeText = self.status.stringValue;
                self.applyAfterSave = NO;
                if (!automatic) [alert beginSheetModalForWindow:self.window completionHandler:nil];
            }
            if ([result[@"ok"] boolValue] && themeSave && self.applyAfterSave) {
                self.applyAfterSave = NO; [self applyTheme:nil]; return;
            }
            self.status.toolTip = self.status.stringValue;
            [self refreshButtons];
            if ([result[@"ok"] boolValue]) {
                if (self.dirty || self.themeDirty) [self scheduleAutosave];
                else {
                    [self scheduleLivePreview];
                    if (self.pendingTheme) { NSString *name = self.pendingTheme; self.pendingTheme = nil; [self selectThemeNamed:name]; [self render]; }
                    if (self.quitAfterSave) { self.quitAfterSave = NO; [NSApp terminate:nil]; }
                    else if (self.closeAfterSave) { self.closeAfterSave = NO; [self.window performClose:nil]; }
                }
            }
        });
    });
}
- (void)refreshButtons {
    self.saveButton.hidden = !self.saveFailed;
    self.saveButton.enabled = !self.busy && !self.invalidFields.count && (self.dirty || self.themeDirty);
    self.status.toolTip = self.status.stringValue;
    self.sidebar.enabled = (!self.busy || self.autosaving) && !self.invalidFields.count;
    self.window.documentEdited = self.dirty || self.themeDirty || self.invalidFields.count;
    // Automatic saves retain newer edits and keep the field editor in place.
    [self enableView:self.body enabled:!self.busy || self.autosaving];
    if (self.page == 3 && self.applyButton) {
        BOOL active = [self.themeName isEqual:self.draft[@"theme"] ?: @"default"] && ![self hasBarAppearanceOverrides];
        self.applyButton.title = active ? @"Current Theme" : @"Use Theme";
        self.applyButton.enabled = !self.busy && !self.invalidFields.count && (self.themeDirty || !active);
    }
}
- (void)enableView:(NSView *)view enabled:(BOOL)enabled {
    if ([view isKindOfClass:NSScroller.class]) return;
    if ([view isKindOfClass:NSControl.class]) {
        BOOL next = enabled && (!self.invalidFields.count || ![view isKindOfClass:NSButton.class]);
        if ([(NSControl *)view isEnabled] != next) [(NSControl *)view setEnabled:next];
    }
    for (NSView *child in view.subviews) [self enableView:child enabled:enabled];
    if ([view conformsToProtocol:@protocol(BBSettingsControlGroup)]) [(id<BBSettingsControlGroup>)view setSettingsEnabled:enabled];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return 6; }
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    NSArray *names = @[@"General", @"Bar", @"Widgets", @"Themes", @"Plugins", @"Windows"];
    NSArray *icons = @[@"gearshape", @"menubar.rectangle", @"square.grid.2x2", @"paintpalette", @"puzzlepiece.extension", @"rectangle.split.2x2"];
    NSTableCellView *cell = [NSTableCellView new];
    NSImageView *icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:icons[row] accessibilityDescription:names[row]]];
    icon.contentTintColor = NSColor.controlAccentColor;
    NSTextField *text = label(names[row], 13, NSFontWeightMedium);
    NSStackView *line = stack(YES); line.translatesAutoresizingMaskIntoConstraints = NO;
    [line addArrangedSubview:icon]; [line addArrangedSubview:text];
    [cell addSubview:line]; cell.textField = text;
    [NSLayoutConstraint activateConstraints:@[[line.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:8], [line.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor], [icon.widthAnchor constraintEqualToConstant:20]]];
    return cell;
}
- (void)tableViewSelectionDidChange:(NSNotification *)note {
    [self.window makeFirstResponder:nil];
    if (self.invalidFields.count && self.sidebar.selectedRow != self.page) {
        [self.sidebar selectRowIndexes:[NSIndexSet indexSetWithIndex:self.page] byExtendingSelection:NO]; return;
    }
    self.page = MAX(0, self.sidebar.selectedRow);
    [NSUserDefaults.standardUserDefaults setInteger:self.page forKey:@"SettingsPane"];
    [self render];
}
- (void)setValue:(id)value path:(NSArray *)path {
    NSMutableDictionary *root = self.page == 3 ? self.themeDraft : self.draft;
    if (value ? [at(root,path) isEqual:value] : !at(root,path)) {
        if (!self.dirty && !self.themeDirty && !self.invalidFields.count) self.status.stringValue = @"All changes saved";
        [self refreshButtons]; [self scheduleAutosave]; return;
    }
    id container = root;
    for (NSUInteger index = 0; index + 1 < path.count; index++) {
        id key = path[index]; id next = at(container, @[key]);
        if (!next || next == NSNull.null) {
            id fallback = self.page == 3 ? nil : at(self.effective, [path subarrayWithRange:NSMakeRange(0, index + 1)]);
            next = [path[index + 1] isKindOfClass:NSNumber.class] ? copyJSON(fallback ?: @[]) : [NSMutableDictionary new];
            if ([key isKindOfClass:NSNumber.class]) container[[key unsignedIntegerValue]] = next;
            else container[key] = next;
        }
        container = next;
    }
    id key = path.lastObject;
    if ([key isKindOfClass:NSNumber.class]) container[[key unsignedIntegerValue]] = value;
    else if (value) container[key] = value;
    else [container removeObjectForKey:key];
    if (self.page == 3) { self.themeDirty = YES; self.themeGeneration++; [self updateThemePreview]; }
    else { self.dirty = YES; self.editGeneration++; }
    self.saveFailed = NO;
    if (self.page==1 && self.placementPreview) {
        NSMutableDictionary *bar=copyJSON([self displayDocument][@"bar"]);
        if (self.displayID) merge(bar,bar[@"display_overrides"][self.displayID] ?: @{});
        self.placementPreview.bar=bar; self.placementPreview.needsDisplay=YES;
    }
    self.status.stringValue = @"Saving automatically…";
    [self refreshButtons];
    [self scheduleAutosave];
}
- (NSDictionary *)displayDocument {
    if (self.page == 3) return self.themeDraft;
    NSMutableDictionary *value = copyJSON(self.effective);
    merge(value, self.draft);
    value[@"bar"][@"display_overrides"]=copyJSON(self.draft[@"bar"][@"display_overrides"] ?: @{});
    return value;
}
- (void)scheduleAutosave {
    [self.autosaveTimer invalidate]; self.autosaveTimer = nil;
    if (self.busy || self.saveFailed || self.invalidFields.count || (!self.dirty && !self.themeDirty)) return;
    __weak BBSettings *weak = self;
    self.autosaveTimer = [NSTimer scheduledTimerWithTimeInterval:0.6 repeats:NO block:^(NSTimer *timer) { [weak savePending]; }];
}
- (void)savePending {
    [self.autosaveTimer invalidate]; self.autosaveTimer = nil;
    if (self.busy || self.invalidFields.count || (!self.dirty && !self.themeDirty)) return;
    self.autosaving = YES;
    if (self.themeDirty) [self request:@{@"action":@"save_theme",@"name":self.themeName,@"document":self.themeDraft,@"revision":self.selectedTheme[@"revision"] ?: @""} themeSave:YES];
    else [self request:@{@"action":@"save",@"document":self.draft,@"revision":self.configRevision} themeSave:NO];
}
- (NSString *)themePreviewMessage {
    if ([self.themeName isEqual:self.draft[@"theme"] ?: @"default"] && ![self hasBarAppearanceOverrides]) return @"Current theme · Edits save automatically";
    return self.liveToggle.state == NSControlStateValueOn ? @"Preview only · Use Theme to make it current" : @"Preview is off · Use Theme to make it current";
}
- (void)toggleLivePreview:(NSButton *)button {
    [NSUserDefaults.standardUserDefaults setBool:button.state != NSControlStateValueOn forKey:@"BarbarPreviewOff"];
    if (button.state == NSControlStateValueOn) [self scheduleLivePreview]; else [self stopLivePreview];
}
- (void)scheduleLivePreview {
    BOOL themeSelected = self.page == 3 && self.themeName && (![self.themeName isEqual:self.draft[@"theme"] ?: @"default"] || [self hasBarAppearanceOverrides]);
    if (self.page != 3 || self.liveToggle.state != NSControlStateValueOn || self.busy || !themeSelected) {
        if (self.liveTimer) [self stopLivePreview];
        return;
    }
    NSUInteger generation = ++self.liveGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,250*NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (generation != self.liveGeneration || self.invalidFields.count || !self.window.visible) return;
        if (!self.liveTimer) {
            __weak BBSettings *weak = self;
            self.liveTimer = [NSTimer scheduledTimerWithTimeInterval:5 repeats:YES block:^(NSTimer *timer) { [weak sendLivePreview]; }];
        }
        [self sendLivePreview];
    });
}
- (void)sendLivePreview {
    if (self.busy || self.liveRequestPending || self.invalidFields.count || !self.window.visible || self.liveToggle.state != NSControlStateValueOn) return;
    NSMutableDictionary *document = copyJSON(self.draft);
    NSMutableDictionary *request = [@{@"action":@"preview_appearance",@"session":self.liveSession,@"document":document,@"revision":self.configRevision ?: @""} mutableCopy];
    if (self.page == 3 && self.themeDraft) { document[@"theme"] = self.themeName; [document[@"bar"] removeObjectsForKeys:barAppearanceKeys()]; for (NSMutableDictionary *patch in [document[@"bar"][@"display_overrides"] allValues]) [patch removeObjectsForKeys:barAppearanceKeys()]; request[@"theme"] = copyJSON(self.themeDraft); }
    NSUInteger generation = self.liveGeneration; self.liveRequestPending = YES;
    dispatch_async(self.backendQueue, ^{
        NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
        char *response = barbar_settings_request([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
        NSDictionary *result = [NSJSONSerialization JSONObjectWithData:[[NSString stringWithUTF8String:response] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        barbar_settings_free(response);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.liveRequestPending = NO;
            if (generation != self.liveGeneration) { if (self.liveTimer) [self scheduleLivePreview]; return; }
            if ([result[@"ok"] boolValue]) self.liveStatus.stringValue = @"Previewing theme · Use Theme to keep it";
            else { [self stopLivePreview]; self.liveStatus.stringValue = @"Preview unavailable"; self.liveStatus.toolTip = result[@"error"]; }
            [self refreshButtons];
        });
    });
}
- (void)stopLivePreview {
    self.liveGeneration++;
    [self.liveTimer invalidate]; self.liveTimer = nil;
    self.liveStatus.stringValue = [self themePreviewMessage];
    NSString *session = self.liveSession;
    dispatch_async(self.backendQueue, ^{
        NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"action":@"preview_appearance",@"session":session,@"document":NSNull.null} options:0 error:nil];
        char *response = barbar_settings_request([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
        barbar_settings_free(response);
    });
}
- (void)fieldChanged:(NSControl *)control {
    NSDictionary *binding = objc_getAssociatedObject(control, &bindingKey);
    id value;
    [self.invalidFields removeObject:control];
    if ([control isKindOfClass:NSTextField.class]) [(NSTextField *)control setTextColor:NSColor.labelColor];
    if ([binding[@"nullable"] boolValue] && !control.stringValue.length) {
        [self setValue:nil path:binding[@"path"]]; return;
    }
    if ([control isKindOfClass:NSSwitch.class]) value = [(NSSwitch *)control state] == NSControlStateValueOn ? @YES : @NO;
    else if ([control isKindOfClass:NSPopUpButton.class]) value = [(NSPopUpButton *)control selectedItem].representedObject;
    else if ([binding[@"type"] isEqual:@"number"]) {
        NSScanner *scanner = [NSScanner scannerWithString:control.stringValue]; double number;
        if (![scanner scanDouble:&number] || !scanner.isAtEnd || !isfinite(number)) {
            self.status.stringValue = [NSString stringWithFormat:@"%@ needs a valid number.", title([binding[@"path"] lastObject])];
            [(NSTextField *)control setTextColor:NSColor.systemRedColor];
            [self.invalidFields addObject:control]; [self refreshButtons]; return;
        }
        value = floor(number) == number && fabs(number) < 9e15 ? @((long long)number) : @(number);
    } else value = control.stringValue;
    for (NSView *sibling in control.superview.subviews) {
        if ([sibling isKindOfClass:NSStepper.class] && [value isKindOfClass:NSNumber.class]) {
            NSStepper *stepper = (NSStepper *)sibling;
            stepper.minValue = MIN(stepper.minValue,[value doubleValue]); stepper.maxValue = MAX(stepper.maxValue,[value doubleValue]);
            stepper.doubleValue = [value doubleValue];
        }
        if ([sibling isKindOfClass:NSColorWell.class] && [value isKindOfClass:NSString.class] && ([value length] == 7 || [value length] == 9)) [(NSColorWell *)sibling setColor:hexColor(value)];
    }
    [self setValue:value path:binding[@"path"]];
}
- (void)comboBoxSelectionDidChange:(NSNotification *)note {
    NSComboBox *combo = note.object;
    if (combo.objectValueOfSelectedItem) combo.stringValue = [combo.objectValueOfSelectedItem description];
    [self fieldChanged:combo];
}
- (void)refreshFontChoices:(NSComboBox *)combo {
    NSString *value = combo.stringValue;
    combo.delegate = nil;
    [combo removeAllItems];
    [combo addItemsWithObjectValues:[NSFontManager.sharedFontManager.availableFontFamilies sortedArrayUsingSelector:@selector(localizedStandardCompare:)]];
    combo.stringValue = value;
    combo.delegate = self;
}
- (void)comboBoxWillPopUp:(NSNotification *)note {
    [self refreshFontChoices:note.object];
}
- (void)controlTextDidChange:(NSNotification *)note {
    [self fieldChanged:note.object];
}
- (NSArray *)choices:(NSString *)key path:(NSArray *)path {
    if ([path containsObject:@"settings"]) {
        if ([key isEqual:@"format"] && path.count>1) {
            NSString *source=at([self displayDocument],@[path[0],path[1],@"source"]);
            NSDictionary *formats=@{@"builtin:clock":@[@"%a %d %b  %H:%M",@"%a %d %b, %I:%M %p",@"%H:%M",@"%I:%M %p"],@"builtin:time":@[@"%H:%M",@"%I:%M %p",@"%H:%M:%S"],@"builtin:date":@[@"%a %d %b",@"%A, %B %d",@"%Y-%m-%d"]};
            if (formats[source]) {
                NSMutableArray *choices=[formats[source] mutableCopy]; NSString *current=at([self displayDocument],path);
                if ([current isKindOfClass:NSString.class] && ![choices containsObject:current]) [choices addObject:current]; return choices;
            }
            if ([source isEqual:@"builtin:memory"]) return @[@"percent",@"bytes"];
            if ([source isEqual:@"builtin:disc"]) return @[@"percent",@"free"];
        }
        return nil;
    }
    if ([path.firstObject isEqual:@"palette"]) return nil;
    if ([key isEqual:@"position"]) return [path.firstObject isEqual:@"bar"] ? @[@"top", @"bottom"] : @[@"left", @"center", @"right", @"notch_left", @"notch_right", @"popup"];
    if ([key isEqual:@"displays"]) return @[@"all", @"main"];
    if ([key isEqual:@"preset"] && [path containsObject:@"key_mapping"]) return @[@"qwerty",@"dvorak"];
    if ([key isEqual:@"overflow"]) return @[@"shrink", @"hide"];
    if ([key isEqual:@"align"]) return @[@"left", @"center", @"right"];
    if ([key isEqual:@"kind"]) return @[@"item", @"graph", @"slider", @"bracket", @"group", @"space", @"alias"];
    return nil;
}
- (void)field:(NSString *)key value:(id)value path:(NSArray *)path to:(NSStackView *)parent {
    if ([@[@"calendar_app",@"app_id",@"bundle_id"] containsObject:key]) {
        NSStackView *row=stack(YES); [row addArrangedSubview:label(title(key),13,NSFontWeightRegular)];
        [row addArrangedSubview:[self applicationPicker:[value isKindOfClass:NSString.class]?value:nil path:path]];
        [self add:row to:parent]; return;
    }
    value = value ?: NSNull.null;
    NSStackView *row = stack(YES); row.spacing = 10;
    NSStackView *caption = stack(NO); caption.spacing = 3;
    BOOL borderRadius=[key isEqual:@"radius"]&&[path containsObject:@"wm"]&&[path containsObject:@"borders"];
    NSTextField *name = label(borderRadius?@"Fallback corner radius":title(key), 13, NSFontWeightRegular);
    if(borderRadius)name.toolTip=@"Borders follow each window’s corners automatically. Used when macOS cannot report the radius.";
    [caption addArrangedSubview:name];
    NSDictionary *hints = @{
        @"auto_reload":@"Pick up changes made outside Settings.",
        @"show_settings_button":@"A small gear at the right edge of the bar.",
        @"automatic":@"Keep dialogs and utility windows floating automatically.",
        @"show_in_fullscreen":@"Keep the bar visible above full-screen apps.",
        @"overflow":@"What happens when items don’t fit.",
        @"hidden":@"Hide the entire bar.",
        @"interval_ms":@"0 uses event-driven updates."
    };
    if ([key isEqual:@"height"] && ![path containsObject:@"settings"]) {
        NSTextField *hint = label(@"Widget row, before vertical padding", 11, NSFontWeightRegular); hint.textColor = NSColor.secondaryLabelColor;
        [caption addArrangedSubview:hint]; [hint.widthAnchor constraintLessThanOrEqualToConstant:240].active = YES;
    }
    [caption.widthAnchor constraintGreaterThanOrEqualToConstant:170].active = YES;
    [row addArrangedSubview:caption];
    NSView *space = [NSView new]; [row addArrangedSubview:space];
    [space.widthAnchor constraintGreaterThanOrEqualToConstant:0].active = YES;
    NSControl *control;
    NSArray *choices = [self choices:key path:path];
    BOOL boolean = CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
    BOOL numeric = !boolean && ([value isKindOfClass:NSNumber.class] || (value == NSNull.null && [path.lastObject isEqual:@"size"]));
    BOOL color = [key hasSuffix:@"color"] || [key isEqual:@"widget_background"] || [@[@"background",@"foreground",@"accent"] containsObject:key] || [path.firstObject isEqual:@"palette"];
    if (boolean) {
        NSSwitch *toggle = [NSSwitch new]; toggle.controlSize = NSControlSizeSmall;
        toggle.state = [value boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
        control = toggle;
    } else if (choices) {
        NSPopUpButton *popup = [NSPopUpButton new];
        for (NSString *choice in choices) {
            NSString *name=title(choice);
            if ([key isEqual:@"format"] && [choice containsString:@"%"] ) {
                time_t now=time(NULL); struct tm local; localtime_r(&now,&local); char text[256];
                if (strftime(text,sizeof(text),choice.UTF8String,&local)) name=[NSString stringWithUTF8String:text];
            }
            [popup addItemWithTitle:name]; popup.lastItem.representedObject = choice;
        }
        [popup selectItemAtIndex:[choices indexOfObject:value] == NSNotFound ? 0 : [choices indexOfObject:value]];
        control = popup;
    } else if ([path.lastObject isEqual:@"font"]) {
        NSComboBox *fonts = [NSComboBox new]; fonts.completes = YES; fonts.numberOfVisibleItems = 12;
        [self refreshFontChoices:fonts];
        fonts.stringValue = value == NSNull.null ? @"" : [value description]; fonts.placeholderString = @"Use bar font";
        fonts.delegate = self; fonts.toolTip = @"Choose an installed font family, including Nerd Fonts, or type a PostScript face name.";
        [fonts.widthAnchor constraintEqualToConstant:220].active = YES; control = fonts;
    } else {
        NSTextField *text = [NSTextField textFieldWithString:value == NSNull.null ? @"" : [value description]];
        text.placeholderString = value == NSNull.null ? @"Automatic" : @"";
        text.delegate = self;
        text.font = color ? [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular] : [NSFont systemFontOfSize:13];
        if (numeric) text.alignment = NSTextAlignmentRight;
        [text.widthAnchor constraintEqualToConstant:numeric ? 72 : color ? 126 : 220].active = YES;
        control = text;
    }
    control.target = self; control.action = @selector(fieldChanged:); control.toolTip=hints[key];
    [control setAccessibilityLabel:title(key)];
    BOOL optionalStyle = [@[@"icon_style",@"label_style",@"graph"] containsObject:path.count > 1 ? path[path.count-2] : @""] && [@[@"color",@"fill_color",@"font",@"size"] containsObject:path.lastObject];
    objc_setAssociatedObject(control, &bindingKey, @{@"path":path, @"type":numeric ? @"number" : @"string", @"nullable":@(optionalStyle || value == NSNull.null || [key hasPrefix:@"widget_"])}, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [row addArrangedSubview:control];
    if ([key isEqual:@"icon"]) [row addArrangedSubview:[self button:@"Choose…" action:@selector(chooseIcon:) data:path]];
    BOOL builtIn = ![path containsObject:@"settings"];
    if (numeric && builtIn) {
        NSArray *pixels = @[@"height",@"margin",@"offset",@"padding",@"padding_top",@"padding_bottom",@"gap",@"corner_radius",@"border_width",@"font_size",@"size",@"width",@"image_size",@"padding_left",@"padding_right",@"y_offset",@"popup_width",@"line_width"];
        NSString *unit = [pixels containsObject:path.lastObject] ? @"pt" : [key hasSuffix:@"_ms"] ? @"ms" : @"";
        if (unit.length) { NSTextField *units = label(unit,11,NSFontWeightRegular); units.textColor = NSColor.secondaryLabelColor; [row addArrangedSubview:units]; }
        NSStepper *stepper = [NSStepper new]; stepper.controlSize = NSControlSizeSmall;
        stepper.minValue = [key isEqual:@"y_offset"] ? -128 : 0; stepper.maxValue = 4096;
        stepper.increment = [key hasSuffix:@"_ms"] ? 100 : [@[@"opacity",@"value",@"line_width",@"border_width"] containsObject:key] ? 0.1 : 1;
        if ([key isEqual:@"height"] && [path.firstObject isEqual:@"bar"]) { stepper.minValue = 20; stepper.maxValue = 128; }
        if ([@[@"padding_top",@"padding_bottom"] containsObject:key]) stepper.maxValue = 256;
        if ([@[@"font_size",@"size"] containsObject:path.lastObject]) { stepper.minValue = 6; stepper.maxValue = 64; }
        if ([@[@"opacity",@"value"] containsObject:key]) stepper.maxValue = 1;
        if ([key isEqual:@"animation_ms"]) stepper.maxValue = 2000;
        if ([key hasSuffix:@"_ms"] && ![key isEqual:@"animation_ms"]) stepper.maxValue = 86400000;
        if ([value isKindOfClass:NSNumber.class]) { stepper.minValue = MIN(stepper.minValue,[value doubleValue]); stepper.maxValue = MAX(stepper.maxValue,[value doubleValue]); }
        double inherited = [path.lastObject isEqual:@"size"] ? [[[self displayDocument] objectForKey:@"bar"][@"font_size"] doubleValue] : stepper.minValue;
        if (inherited < stepper.minValue) inherited = [path.lastObject isEqual:@"size"] ? 12 : stepper.minValue;
        stepper.doubleValue = value == NSNull.null ? inherited : [value doubleValue];
        stepper.valueWraps = NO; stepper.target = self; stepper.action = @selector(stepperChanged:);
        stepper.accessibilityLabel = [@"Adjust " stringByAppendingString:title(key)];
        objc_setAssociatedObject(stepper, &bindingKey, control, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [row addArrangedSubview:stepper];
    }
    if (color) {
        NSString *resolved = [value isKindOfClass:NSString.class] ? value : nil;
        NSArray *reference = [resolved hasPrefix:@"@"] ? [[resolved substringFromIndex:1] componentsSeparatedByString:@"/"] : nil;
        if (reference) {
            NSDictionary *palette;
            if (self.page == 3) palette = (self.draftPreview ?: self.selectedTheme[@"preview"])[@"palette"];
            else for (NSDictionary *theme in self.snapshot[@"themes"]) if ([theme[@"name"] isEqual:self.draft[@"theme"] ?: @"default"]) palette = theme[@"preview"][@"palette"];
            resolved = palette[reference.firstObject];
        }
        NSColorWell *well = [NSColorWell new]; well.color = resolved ? hexColor(resolved) : [key containsString:@"background"] ? NSColor.clearColor : hexColor(self.effective[@"bar"][@"foreground"]);
        if (reference.count == 2) well.color = [well.color colorWithAlphaComponent:[reference[1] doubleValue]/100.];
        NSColorPanel.sharedColorPanel.showsAlpha = YES;
        well.target = self; well.action = @selector(colorChanged:);
        [well.widthAnchor constraintEqualToConstant:28].active = YES;
        [well.heightAnchor constraintEqualToConstant:24].active = YES;
        objc_setAssociatedObject(well, &bindingKey, @{@"path":path, @"field":control}, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [well setAccessibilityLabel:[NSString stringWithFormat:@"%@ color", title(key)]];
        [row addArrangedSubview:well];
    }
    [self add:row to:parent];
}
- (void)stepperChanged:(NSStepper *)stepper {
    NSTextField *field = objc_getAssociatedObject(stepper, &bindingKey);
    field.stringValue = [NSString stringWithFormat:@"%g",stepper.doubleValue];
    [self fieldChanged:field];
}
- (void)colorChanged:(NSColorWell *)well {
    NSColor *color = [well.color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    NSString *hex = [NSString stringWithFormat:@"#%02x%02x%02x%02x", (int)round(color.redComponent*255), (int)round(color.greenComponent*255), (int)round(color.blueComponent*255), (int)round(color.alphaComponent*255)];
    NSDictionary *binding = objc_getAssociatedObject(well, &bindingKey);
    [binding[@"field"] setStringValue:hex];
    [self setValue:hex path:binding[@"path"]];
}
- (void)form:(NSDictionary *)object path:(NSArray *)path to:(NSStackView *)parent {
    for (NSString *key in orderedKeys(object)) {
        id value = object[key]; NSArray *fieldPath = [path arrayByAddingObject:key];
        if ([value isKindOfClass:NSDictionary.class] || [value isKindOfClass:NSArray.class]) {
            NSStackView *section = [self disclosure:title(key) key:fieldPath.description to:parent];
            if ([value isKindOfClass:NSDictionary.class]) {
                [self form:value path:fieldPath to:section];
                if ([key isEqual:@"settings"] || [key isEqual:@"display_overrides"] || [key isEqual:@"palette"]) {
                    [section addArrangedSubview:[self button:@"Add Property…" action:@selector(addProperty:) data:fieldPath]];
                }
            } else {
                [self array:value path:fieldPath to:section];
            }
        } else [self field:key value:value path:fieldPath to:parent];
    }
}
- (void)disclose:(NSButton *)button {
    NSDictionary *binding = objc_getAssociatedObject(button, &bindingKey);
    NSView *section = binding[@"section"]; section.hidden = !section.hidden;
    if (section.hidden) [self.expandedGroups removeObject:binding[@"key"]]; else [self.expandedGroups addObject:binding[@"key"]];
    button.title = [NSString stringWithFormat:@"%@  %@",section.hidden ? @"▸" : @"▾",binding[@"title"]];
    [button setAccessibilityValue:section.hidden ? @"Collapsed" : @"Expanded"];
}
- (void)array:(NSArray *)array path:(NSArray *)path to:(NSStackView *)parent {
    for (NSUInteger i = 0; i < array.count; i++) {
        NSArray *entryPath = [path arrayByAddingObject:@(i)];
        if ([array[i] isKindOfClass:NSDictionary.class]) [self form:array[i] path:entryPath to:parent];
        else [self field:[NSString stringWithFormat:@"Entry %lu", i+1] value:array[i] path:entryPath to:parent];
        [parent addArrangedSubview:[self button:@"Remove Entry" action:@selector(removeEntry:) data:entryPath]];
    }
    [parent addArrangedSubview:[self button:@"Add Entry" action:@selector(addEntry:) data:path]];
}
- (void)addEntry:(NSButton *)button {
    NSArray *path = objc_getAssociatedObject(button, &bindingKey);
    NSMutableArray *array = copyJSON(at([self displayDocument], path) ?: @[]);
    NSString *key = path.lastObject;
    id entry = [key isEqual:@"notifications"] ? @{@"name":@"",@"event":@""} : [key isEqual:@"samples"] ? @0 : @"";
    [array addObject:copyJSON(entry)]; [self setValue:array path:path]; [self render];
}
- (void)removeEntry:(NSButton *)button {
    NSArray *path = objc_getAssociatedObject(button, &bindingKey);
    NSArray *parent = [path subarrayWithRange:NSMakeRange(0, path.count-1)];
    NSMutableArray *array = copyJSON(at([self displayDocument], parent));
    [array removeObjectAtIndex:[path.lastObject unsignedIntegerValue]];
    [self setValue:array path:parent]; [self render];
}
- (void)addProperty:(NSButton *)button {
    NSArray *path = objc_getAssociatedObject(button, &bindingKey);
    NSAlert *alert = [NSAlert new]; alert.messageText = @"Add a property";
    alert.informativeText = @"Choose a property name and value type.";
    NSStackView *accessory = stack(NO); accessory.frame = NSMakeRect(0, 0, 300, 76);
    NSTextField *name = [NSTextField textFieldWithString:@""]; name.placeholderString = @"Property name";
    NSPopUpButton *type = [NSPopUpButton new]; [type addItemsWithTitles:@[@"Text", @"Number", @"Switch", @"Group"]];
    [accessory addArrangedSubview:name]; [accessory addArrangedSubview:type]; alert.accessoryView = accessory;
    [alert addButtonWithTitle:@"Add"]; [alert addButtonWithTitle:@"Cancel"];
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response != NSAlertFirstButtonReturn || !name.stringValue.length) return;
        if (at([self displayDocument], [path arrayByAddingObject:name.stringValue])) { self.status.stringValue = @"That property already exists."; return; }
        id value = @[@"", @0, @NO, @{}][type.indexOfSelectedItem];
        if ([path.lastObject isEqual:@"display_overrides"]) value = self.snapshot[@"bar_defaults"];
        [self setValue:copyJSON(value) path:[path arrayByAddingObject:name.stringValue]];
        [self render];
    }];
}
- (void)openPane:(NSButton *)sender {
    [self.window makeFirstResponder:nil]; if (self.invalidFields.count) return;
    [self.sidebar selectRowIndexes:[NSIndexSet indexSetWithIndex:sender.tag] byExtendingSelection:NO];
}
- (void)backToWidgets:(id)sender { [self.window makeFirstResponder:nil]; if (self.invalidFields.count) return; self.widgetPage=0; self.inspectorPlugin=nil; [self render]; }
- (void)displaySelected:(NSPopUpButton *)sender {
    [self.window makeFirstResponder:nil]; if (self.invalidFields.count) return;
    self.displayID=sender.selectedItem.representedObject; [self render];
}
- (void)resetDisplay:(id)sender {
    if (!self.displayID) return;
    NSMutableDictionary *patch=copyJSON(self.draft[@"bar"][@"display_overrides"][self.displayID] ?: @{});
    [patch removeObjectsForKeys:barLayoutKeys()];
    [self setValue:patch.count ? patch : nil path:@[@"bar",@"display_overrides",self.displayID]]; [self render];
}

- (void)renderWM {
    NSDictionary *wm=[self displayDocument][@"wm"];
    NSStackView *general=[self card:@"Window management" to:self.body];
    [self field:@"enabled" value:wm[@"enabled"] path:@[@"wm",@"enabled"] to:general];
    [self field:@"remember_app_workspaces" value:wm[@"remember_app_workspaces"] path:@[@"wm",@"remember_app_workspaces"] to:general];
    [general addArrangedSubview:label(@"Requires Accessibility access. Stop other window managers before enabling.",11,NSFontWeightRegular)];
    [general addArrangedSubview:[self button:@"Accessibility Settings…" action:@selector(wmAccessibility:) data:nil]];
    NSStackView *spacing=[self card:@"Spacing" to:self.body];
    [self field:@"inner" value:wm[@"gaps"][@"inner"] path:@[@"wm",@"gaps",@"inner"] to:spacing];
    [self field:@"outer" value:wm[@"gaps"][@"outer"] path:@[@"wm",@"gaps",@"outer"] to:spacing];
    [self field:@"accordion_padding" value:wm[@"accordion_padding"]?:@30 path:@[@"wm",@"accordion_padding"] to:spacing];
    NSStackView *edges=[self disclosure:@"Screen edges" key:@"wm-edges" to:spacing];
    for(NSString *edge in @[@"top",@"bottom",@"left",@"right"])[self field:edge value:wm[@"gaps"][edge]?:wm[@"gaps"][@"outer"] path:@[@"wm",@"gaps",edge] to:edges];
    NSArray *overrides=wm[@"gaps"][@"monitors"]?:@[];
    for(NSUInteger i=0;i<overrides.count;i++){
        [edges addArrangedSubview:label(overrides[i][@"monitor"],12,NSFontWeightMedium)];
        [self field:@"top" value:overrides[i][@"top"] path:@[@"wm",@"gaps",@"monitors",@(i),@"top"] to:edges];
    }

    [self group:@"Window borders" fields:wm[@"borders"] path:@[@"wm",@"borders"]];
    NSStackView *floating=[self card:@"Floating windows" to:self.body];
    NSDictionary *exceptions=wm[@"floating"]?:@{};
    [self field:@"automatic" value:exceptions[@"automatic"]?:@YES path:@[@"wm",@"floating",@"automatic"] to:floating];
    NSTextField *hint=label(@"System Settings, Calculator and dialogs float automatically. Window rules take priority over app exceptions.",12,NSFontWeightRegular);
    hint.textColor=NSColor.secondaryLabelColor; [self add:hint to:floating];
    for(NSString *key in @[@"apps",@"tiled_apps"]) {
        NSArray *apps=exceptions[key]?:@[];
        for(NSUInteger i=0;i<apps.count;i++) {
            NSString *identifier=apps[i]; NSStackView *row=stack(YES);
            NSURL *url=[NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:identifier];
            NSImageView *icon=[NSImageView new]; icon.image=url?[NSWorkspace.sharedWorkspace iconForFile:url.path]:[NSImage imageWithSystemSymbolName:@"app" accessibilityDescription:nil];
            [icon.widthAnchor constraintEqualToConstant:20].active=YES;[icon.heightAnchor constraintEqualToConstant:20].active=YES;[row addArrangedSubview:icon];
            NSTextField *name=label(applicationName(identifier),13,NSFontWeightRegular);name.toolTip=identifier;[row addArrangedSubview:name];[row addArrangedSubview:[NSView new]];
            NSPopUpButton *layout=[NSPopUpButton new];[layout addItemsWithTitles:@[@"Always float",@"Always tile"]];[layout selectItemAtIndex:[key isEqual:@"apps"]?0:1];
            layout.accessibilityLabel=[@"Window behavior for " stringByAppendingString:applicationName(identifier)];
            layout.target=self;layout.action=@selector(wmFloatingLayout:);objc_setAssociatedObject(layout,&bindingKey,identifier,OBJC_ASSOCIATION_COPY_NONATOMIC);[row addArrangedSubview:layout];
            [row addArrangedSubview:[self button:@"Remove" action:@selector(removeEntry:) data:@[@"wm",@"floating",key,@(i)]]];[self add:row to:floating];
        }
    }
    [floating addArrangedSubview:[self button:@"Add App…" action:@selector(wmFloatingAdd:) data:nil]];
    NSStackView *rules=[self card:@"Window rules" to:self.body];
    NSArray *entries=wm[@"rules"];
    if(!entries.count)[rules addArrangedSubview:label(@"Workspace rules apply at launch. Layout rules apply to every new window.",12,NSFontWeightRegular)];
    for(NSUInteger i=0;i<entries.count;i++){NSDictionary *rule=entries[i];NSStackView *row=stack(YES);[row addArrangedSubview:label([NSString stringWithFormat:@"%@ → %@",applicationName(rule[@"app_id"]),rule[@"workspace"]?[NSString stringWithFormat:@"%@ at launch",rule[@"workspace"]]:@"Remembered at launch"],13,NSFontWeightRegular)];[row addArrangedSubview:[NSView new]];[row addArrangedSubview:[self button:@"Edit…" action:@selector(wmRule:) data:@(i)]];[row addArrangedSubview:[self button:@"Remove" action:@selector(removeEntry:) data:@[@"wm",@"rules",@(i)]]];[self add:row to:rules];}
    [rules addArrangedSubview:[self button:@"Add Rule…" action:@selector(wmRule:) data:@(-1)]];
    NSStackView *workspaces=[self card:@"Workspaces" to:self.body];
    for(NSString *name in wm[@"workspaces"]){
        NSStackView *row=stack(YES);[row addArrangedSubview:label(name,13,NSFontWeightMedium)];[row addArrangedSubview:[NSView new]];
        NSPopUpButton *monitor=[NSPopUpButton new];[monitor addItemWithTitle:@"Automatic display"];monitor.lastItem.representedObject=@"";
        for(NSUInteger i=0;i<NSScreen.screens.count;i++){NSScreen *screen=NSScreen.screens[i];CFUUIDRef uuid=CGDisplayCreateUUIDFromDisplayID([screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue]);NSString *identity=uuid?CFBridgingRelease(CFUUIDCreateString(NULL,uuid)):@(i+1).stringValue;if(uuid)CFRelease(uuid);[monitor addItemWithTitle:screen.localizedName];monitor.lastItem.representedObject=identity;}
        NSString *selected=wm[@"workspace_monitors"][name];BOOL found=!selected;
        for(NSMenuItem *item in monitor.itemArray)if([item.representedObject isEqual:selected]){[monitor selectItem:item];found=YES;}
        if(!found){[monitor addItemWithTitle:[selected isEqual:@"main"]?@"Main display":[selected isEqual:@"built-in"]?@"Built-in display":[selected hasPrefix:@"name:"]?[selected substringFromIndex:5]:@"Saved display · disconnected"];monitor.lastItem.representedObject=selected;[monitor selectItem:monitor.lastItem];}
        monitor.target=self;monitor.action=@selector(wmMonitor:);objc_setAssociatedObject(monitor,&bindingKey,name,OBJC_ASSOCIATION_RETAIN_NONATOMIC);[row addArrangedSubview:monitor];
        [row addArrangedSubview:[self button:@"Remove" action:@selector(wmRemoveWorkspace:) data:name]];[self add:row to:workspaces];
    }
    [workspaces addArrangedSubview:[self button:@"Add Workspace…" action:@selector(wmAddWorkspace:) data:nil]];
    NSStackView *shortcuts=[self card:@"Shortcuts" to:self.body];NSStackView *toolbar=stack(YES);NSPopUpButton *mode=[NSPopUpButton new];
    for(NSString *name in [wm[@"mode"] allKeys]){[mode addItemWithTitle:name];mode.lastItem.representedObject=name;}
    if(!wm[@"mode"][self.wmMode?:@""])self.wmMode=@"main";[mode selectItemWithTitle:self.wmMode];mode.target=self;mode.action=@selector(wmSelectMode:);[toolbar addArrangedSubview:label(@"Mode",13,NSFontWeightRegular)];[toolbar addArrangedSubview:mode];[toolbar addArrangedSubview:[self button:@"Add Mode…" action:@selector(wmAddMode:) data:nil]];[self add:toolbar to:shortcuts];
    NSDictionary *bindings=wm[@"mode"][self.wmMode][@"binding"];
    for(NSString *key in [bindings.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)]){
        NSStackView *row=stack(YES);NSTextField *shortcut=label([[key componentsSeparatedByString:@"-"] componentsJoinedByString:@" + "],12,NSFontWeightMedium);[shortcut.widthAnchor constraintEqualToConstant:160].active=YES;[row addArrangedSubview:shortcut];
        id value=bindings[key];[row addArrangedSubview:label([value isKindOfClass:NSArray.class]?([value count]?[value componentsJoinedByString:@" → "]:@"Blocked"):value,12,NSFontWeightRegular)];[row addArrangedSubview:[NSView new]];
        [row addArrangedSubview:[self button:@"Edit…" action:@selector(wmBinding:) data:key]];[row addArrangedSubview:[self button:@"Remove" action:@selector(wmRemoveBinding:) data:key]];[self add:row to:shortcuts];
    }
    [shortcuts addArrangedSubview:[self button:@"Add Shortcut…" action:@selector(wmBinding:) data:@""]];
    [shortcuts addArrangedSubview:[self button:@"Add Common Shortcuts" action:@selector(wmPreset:) data:nil]];
    [self field:@"preset" value:wm[@"key_mapping"][@"preset"] path:@[@"wm",@"key_mapping",@"preset"] to:shortcuts];
    NSStackView *aliases=[self disclosure:@"Key aliases" key:@"wm-key-aliases" to:shortcuts];
    for(NSString *key in [wm[@"key_mapping"][@"aliases"] allKeys]){[self field:key value:wm[@"key_mapping"][@"aliases"][key] path:@[@"wm",@"key_mapping",@"aliases",key] to:aliases];[aliases addArrangedSubview:[self button:@"Remove Alias" action:@selector(wmRemoveAlias:) data:key]];}
    [aliases addArrangedSubview:[self button:@"Add Alias…" action:@selector(wmAddAlias:) data:nil]];

}
- (void)setFloatingApp:(NSString *)identifier tiled:(BOOL)tiled {
    if(!validAppIdentifier(identifier))return;
    NSMutableDictionary *exceptions=copyJSON([self displayDocument][@"wm"][@"floating"]?:@{@"automatic":@YES});
    for(NSString *key in @[@"apps",@"tiled_apps"]) {
        NSMutableArray *apps=copyJSON(exceptions[key]?:@[]);[apps removeObject:identifier];exceptions[key]=apps;
    }
    [exceptions[tiled?@"tiled_apps":@"apps"] addObject:identifier];
    [self setValue:exceptions path:@[@"wm",@"floating"]];[self render];
}
- (void)wmFloatingLayout:(NSPopUpButton *)sender {
    [self setFloatingApp:objc_getAssociatedObject(sender,&bindingKey) tiled:sender.indexOfSelectedItem==1];
}
- (void)wmFloatingAdd:(id)sender {
    NSAlert *alert=[NSAlert new];alert.messageText=@"App Exception";
    NSStackView *form=stack(NO);form.frame=NSMakeRect(0,0,360,82);
    NSButton *add=[alert addButtonWithTitle:@"Add"];add.enabled=NO;[alert addButtonWithTitle:@"Cancel"];
    BBApplicationPicker *app=[[BBApplicationPicker alloc] initWithIdentifier:nil changed:^(NSString *identifier){add.enabled=validAppIdentifier(identifier);}];
    [form addArrangedSubview:app];NSPopUpButton *layout=[NSPopUpButton new];[layout addItemsWithTitles:@[@"Always float",@"Always tile"]];layout.accessibilityLabel=@"Window behavior";[form addArrangedSubview:layout];alert.accessoryView=form;
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response){
        if(response==NSAlertFirstButtonReturn)[self setFloatingApp:app.appIdentifier tiled:layout.indexOfSelectedItem==1];
    }];
}
- (void)wmPreset:(id)sender {
    NSMutableDictionary *modes=copyJSON([self displayDocument][@"wm"][@"mode"]);NSMutableDictionary *main=copyJSON(modes[@"main"][@"binding"]?:@{});
    NSDictionary *defaults=@{@"alt-h":@"focus left",@"alt-j":@"focus down",@"alt-k":@"focus up",@"alt-l":@"focus right",@"alt-shift-h":@"move left",@"alt-shift-j":@"move down",@"alt-shift-k":@"move up",@"alt-shift-l":@"move right",@"alt-ctrl-h":@"join left",@"alt-ctrl-l":@"join right",@"alt-shift-u":@"detach right",@"alt-f":@"fullscreen",@"alt-r":@"mode resize",@"alt-space":@"layout toggle",@"alt-shift-space":@"layout floating",@"alt-ctrl-space":@"layout tiling"};
    for(NSString *key in defaults)if(!main[key])main[key]=defaults[key];NSArray *spaces=[self displayDocument][@"wm"][@"workspaces"];
    for(NSUInteger i=0;i<MIN(spaces.count,9);i++){NSString *key=[NSString stringWithFormat:@"alt-%lu",i+1],*move=[NSString stringWithFormat:@"alt-shift-%lu",i+1];if(!main[key])main[key]=[@"workspace " stringByAppendingString:spaces[i]];if(!main[move])main[move]=[@"move-to-workspace " stringByAppendingString:spaces[i]];}
    modes[@"main"]=@{@"binding":main};if(!modes[@"resize"])modes[@"resize"]=@{@"binding":@{@"h":@"resize width -40",@"l":@"resize width 40",@"j":@"resize height 40",@"k":@"resize height -40",@"esc":@"mode main",@"enter":@"mode main"}};
    [self setValue:modes path:@[@"wm",@"mode"]];[self render];
}
- (void)wmAccessibility:(id)sender {[NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];}
- (void)wmSelectMode:(NSPopUpButton *)sender {self.wmMode=sender.selectedItem.representedObject;[self render];}
- (void)wmMonitor:(NSPopUpButton *)sender {NSString *name=objc_getAssociatedObject(sender,&bindingKey),*monitor=sender.selectedItem.representedObject;[self setValue:monitor.length?monitor:nil path:@[@"wm",@"workspace_monitors",name]];}
- (void)wmRemoveWorkspace:(NSButton *)sender {
    NSString *name=objc_getAssociatedObject(sender,&bindingKey);NSMutableDictionary *wm=copyJSON([self displayDocument][@"wm"]);NSMutableArray *spaces=wm[@"workspaces"];
    if(spaces.count<=1){self.status.stringValue=@"Keep at least one workspace.";return;}
    for(NSDictionary *rule in wm[@"rules"])if([rule[@"workspace"] isEqual:name]){self.status.stringValue=@"Remove this workspace from its window rules first.";return;}
    for(NSDictionary *mode in [wm[@"mode"] allValues])for(id value in [mode[@"binding"] allValues]){NSArray *commands=[value isKindOfClass:NSArray.class]?value:@[value];for(NSString *command in commands)if([command isEqual:[@"workspace " stringByAppendingString:name]]||[command isEqual:[@"move-to-workspace " stringByAppendingString:name]]){self.status.stringValue=@"Remove this workspace from its shortcuts first.";return;}}
    [spaces removeObject:name];[wm[@"workspace_monitors"] removeObjectForKey:name];[self setValue:wm path:@[@"wm"]];[self render];
}
- (void)wmNameSheet:(NSString *)heading completion:(void(^)(NSString *))completion {
    NSAlert *alert=[NSAlert new];alert.messageText=heading;NSTextField *name=[NSTextField textFieldWithString:@""];name.frame=NSMakeRect(0,0,300,24);name.placeholderString=@"Name";alert.accessoryView=name;[alert addButtonWithTitle:@"Add"];[alert addButtonWithTitle:@"Cancel"];
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response){if(response==NSAlertFirstButtonReturn&&name.stringValue.length)completion(name.stringValue);}];
}
- (void)wmAddWorkspace:(id)sender {[self wmNameSheet:@"Add Workspace" completion:^(NSString *name){NSMutableArray *spaces=copyJSON([self displayDocument][@"wm"][@"workspaces"]);if([spaces containsObject:name])return;[spaces addObject:name];[self setValue:spaces path:@[@"wm",@"workspaces"]];[self render];}];}
- (void)wmAddMode:(id)sender {[self wmNameSheet:@"Add Shortcut Mode" completion:^(NSString *name){if([self displayDocument][@"wm"][@"mode"][name])return;[self setValue:@{@"binding":@{@"esc":@"mode main"}} path:@[@"wm",@"mode",name]];self.wmMode=name;[self render];}];}
- (void)wmAddAlias:(id)sender {[self wmNameSheet:@"Add Key Alias" completion:^(NSString *name){[self setValue:@"esc" path:@[@"wm",@"key_mapping",@"aliases",name]];[self render];}];}
- (void)wmRemoveAlias:(NSButton *)sender {[self setValue:nil path:@[@"wm",@"key_mapping",@"aliases",objc_getAssociatedObject(sender,&bindingKey)]];[self render];}
- (void)wmRemoveBinding:(NSButton *)sender {[self setValue:nil path:@[@"wm",@"mode",self.wmMode,@"binding",objc_getAssociatedObject(sender,&bindingKey)]];[self render];}
- (void)wmBinding:(NSButton *)sender {
    NSString *old=objc_getAssociatedObject(sender,&bindingKey),*mode=self.wmMode;id value=[self displayDocument][@"wm"][@"mode"][mode][@"binding"][old];
    NSAlert *alert=[NSAlert new];alert.messageText=old.length?@"Edit Shortcut":@"Add Shortcut";alert.informativeText=@"Use key names such as alt-shift-h. One command per line; leave empty to block the key.";
    NSStackView *form=stack(NO);form.frame=NSMakeRect(0,0,420,150);NSTextField *key=[NSTextField textFieldWithString:old];key.placeholderString=@"alt-h";[key.widthAnchor constraintEqualToConstant:420].active=YES;[form addArrangedSubview:key];
    NSScrollView *scroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(0,0,420,110)];[scroll.widthAnchor constraintEqualToConstant:420].active=YES;[scroll.heightAnchor constraintEqualToConstant:110].active=YES;scroll.hasVerticalScroller=YES;scroll.borderType=NSBezelBorder;NSTextView *commands=[[NSTextView alloc] initWithFrame:scroll.bounds];commands.richText=NO;commands.font=[NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];commands.string=[value isKindOfClass:NSArray.class]?[value componentsJoinedByString:@"\n"]:value?:@"focus left";scroll.documentView=commands;[form addArrangedSubview:scroll];alert.accessoryView=form;[alert addButtonWithTitle:@"Save"];[alert addButtonWithTitle:@"Cancel"];
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response){if(response!=NSAlertFirstButtonReturn||!key.stringValue.length)return;NSMutableArray *lines=[NSMutableArray new];for(NSString *line in [commands.string componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]){NSString *trim=[line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];if(trim.length)[lines addObject:trim];}NSMutableDictionary *bindings=copyJSON([self displayDocument][@"wm"][@"mode"][mode][@"binding"]);if(![old isEqual:key.stringValue]&&bindings[key.stringValue]){self.status.stringValue=@"That shortcut already exists.";return;}[bindings removeObjectForKey:old];bindings[key.stringValue]=lines.count==1?lines.firstObject:lines;[self setValue:bindings path:@[@"wm",@"mode",mode,@"binding"]];[self render];}];
}
- (void)wmRule:(NSButton *)sender {
    NSInteger index=[objc_getAssociatedObject(sender,&bindingKey) integerValue];NSArray *rules=[self displayDocument][@"wm"][@"rules"];NSDictionary *rule=index>=0?rules[index]:@{};
    NSAlert *alert=[NSAlert new];alert.messageText=index>=0?@"Edit Window Rule":@"Add Window Rule";
    NSStackView *form=stack(NO);form.frame=NSMakeRect(0,0,360,170);
    BBApplicationPicker *app=[[BBApplicationPicker alloc] initWithIdentifier:rule[@"app_id"] changed:nil];[form addArrangedSubview:app];
    NSTextField *pattern=[NSTextField textFieldWithString:rule[@"title"]?:@""];pattern.placeholderString=@"Window title pattern · optional";[pattern.widthAnchor constraintEqualToConstant:360].active=YES;[form addArrangedSubview:pattern];
    NSPopUpButton *destination=[NSPopUpButton new];[destination addItemWithTitle:@"Launch in remembered workspace"];destination.lastItem.representedObject=@"";for(NSString *name in [self displayDocument][@"wm"][@"workspaces"]){[destination addItemWithTitle:[NSString stringWithFormat:@"Launch in workspace %@",name]];destination.lastItem.representedObject=name;if([rule[@"workspace"] isEqual:name])[destination selectItem:destination.lastItem];}[form addArrangedSubview:destination];
    NSPopUpButton *layout=[NSPopUpButton new];[layout addItemsWithTitles:@[@"Default layout",@"Floating",@"Tiling"]];[layout selectItemAtIndex:rule[@"floating"]?([rule[@"floating"] boolValue]?1:2):0];[form addArrangedSubview:layout];alert.accessoryView=form;[alert addButtonWithTitle:@"Save"];[alert addButtonWithTitle:@"Cancel"];
    NSButton *save=alert.buttons.firstObject;save.enabled=validAppIdentifier(app.appIdentifier);app.changed=^(NSString *identifier){save.enabled=validAppIdentifier(identifier);};
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response){if(response!=NSAlertFirstButtonReturn||!validAppIdentifier(app.appIdentifier))return;NSMutableDictionary *entry=[@{@"app_id":app.appIdentifier} mutableCopy];if(pattern.stringValue.length)entry[@"title"]=pattern.stringValue;if([destination.selectedItem.representedObject length])entry[@"workspace"]=destination.selectedItem.representedObject;if(layout.indexOfSelectedItem)entry[@"floating"]=@(layout.indexOfSelectedItem==1);NSMutableArray *next=copyJSON([self displayDocument][@"wm"][@"rules"]);if(index>=0)next[index]=entry;else[next addObject:entry];[self setValue:next path:@[@"wm",@"rules"]];[self render];}];
}

- (void)renderBar {
    NSDictionary *doc=[self displayDocument];
    NSStackView *destination=stack(YES); [destination addArrangedSubview:label(@"Layout for",13,NSFontWeightRegular)];
    NSPopUpButton *display=[NSPopUpButton new]; display.accessibilityLabel=@"Layout for display";
    [display addItemWithTitle:@"All Displays"]; display.lastItem.representedObject=nil;
    NSMutableSet *connected=[NSMutableSet new];
    for (NSUInteger i=0;i<NSScreen.screens.count;i++) {
        NSString *identifier=@(i+1).stringValue; [connected addObject:identifier];
        [display addItemWithTitle:[NSString stringWithFormat:@"%@ · %lu",NSScreen.screens[i].localizedName,i+1]];
        display.lastItem.representedObject=identifier;
    }
    for (NSString *identifier in [doc[@"bar"][@"display_overrides"] allKeys]) if (![connected containsObject:identifier]) {
        [display addItemWithTitle:[NSString stringWithFormat:@"Display %@ · Not connected",identifier]]; display.lastItem.representedObject=identifier;
    }
    for (NSMenuItem *item in display.itemArray) if ([item.representedObject isEqual:self.displayID]) [display selectItem:item];
    self.displayID=display.selectedItem.representedObject;
    display.target=self; display.action=@selector(displaySelected:); [destination addArrangedSubview:display];
    [self add:destination to:self.body];
    NSMutableDictionary *bar=copyJSON(doc[@"bar"]); NSArray *path=@[@"bar"];
    if (self.displayID) {
        merge(bar,doc[@"bar"][@"display_overrides"][self.displayID] ?: @{}); path=@[@"bar",@"display_overrides",self.displayID];
        NSStackView *inherit=stack(YES);
        NSString *message=[doc[@"bar"][@"display_overrides"][self.displayID] count] ? @"Custom layout" : @"Uses All Displays layout";
        NSTextField *caption=label(message,12,NSFontWeightRegular); caption.textColor=NSColor.secondaryLabelColor; [inherit addArrangedSubview:caption];
        [inherit addArrangedSubview:[self button:@"Use Shared Layout" action:@selector(resetDisplay:) data:nil]];
        [self add:inherit to:self.body];
    }
    self.placementPreview=[BBPlacementPreview new]; self.placementPreview.bar=bar;
    [self.placementPreview.heightAnchor constraintEqualToConstant:140].active=YES;
    self.placementPreview.accessibilityElement=YES; self.placementPreview.accessibilityRole=NSAccessibilityImageRole; self.placementPreview.accessibilityLabel=@"Bar placement preview";
    [self add:self.placementPreview to:self.body];
    NSStackView *placement=[self card:@"Placement" to:self.body];
    if (!self.displayID) [self field:@"displays" value:bar[@"displays"] path:@[@"bar",@"displays"] to:placement];
    [self form:subset(bar,@[@"position",@"offset",@"margin"]) path:path to:placement];
    [self group:@"Spacing" fields:subset(bar,@[@"height",@"padding_top",@"padding_bottom",@"padding",@"gap"]) path:path];
    [self group:@"Visibility" fields:subset(bar,@[@"show_in_fullscreen",@"hidden",@"overflow"]) path:path];
    NSButton *theme=[self button:@"Colors, fonts & corners…" action:@selector(openPane:) data:nil]; theme.tag=3; theme.bordered=NO; theme.contentTintColor=NSColor.controlAccentColor; [self.body addArrangedSubview:theme];
}
- (NSInteger)selectedPluginIndex {
    NSString *owner=self.inspectorPlugin;
    if (!owner) for (NSDictionary *entry in self.snapshot[@"widget_catalog"]) if ([entry[@"item"][@"name"] isEqual:self.widgetName]) { owner=entry[@"plugin"]; break; }
    NSArray *plugins=[self displayDocument][@"plugins"];
    for (NSUInteger i=0;i<plugins.count;i++) if ([plugins[i][@"name"] isEqual:owner]) return i;
    return NSNotFound;
}
- (void)configurePlugin:(NSButton *)sender {
    [self.window makeFirstResponder:nil]; if (self.invalidFields.count) return;
    self.inspectorPlugin=objc_getAssociatedObject(sender,&bindingKey); self.widgetName=nil;
    for (NSDictionary *entry in self.snapshot[@"widget_catalog"]) if ([entry[@"plugin"] isEqual:self.inspectorPlugin]) { self.widgetName=entry[@"item"][@"name"]; break; }
    self.widgetPage=1;
    if (self.page==2) [self render]; else [self.sidebar selectRowIndexes:[NSIndexSet indexSetWithIndex:2] byExtendingSelection:NO];
}
- (BBApplicationPicker *)applicationPicker:(NSString *)identifier path:(NSArray *)path {
    __weak BBSettings *weakSelf=self;
    return [[BBApplicationPicker alloc] initWithIdentifier:identifier changed:^(NSString *selected) {
        [weakSelf setValue:selected path:path]; [weakSelf render];
    }];
}
- (void)clearCalendarApplication:(NSButton *)sender {
    [self setValue:nil path:objc_getAssociatedObject(sender,&bindingKey)]; [self render];
}
- (void)useWeatherLocation:(NSButton *)sender {
    [self.window makeFirstResponder:nil]; if (self.invalidFields.count) return;
    NSArray *path=objc_getAssociatedObject(sender,&bindingKey);
    NSDictionary *plugin=at([self displayDocument],path);
    NSMutableDictionary *options=copyJSON(plugin[@"settings"] ?: @{});
    options[@"city"]=@"";
    options[@"item"]=[options[@"item"] isKindOfClass:NSString.class] ? options[@"item"] : plugin[@"name"];
    [self setValue:@"" path:[path arrayByAddingObjectsFromArray:@[@"settings",@"city"]]];
    bb_weather_use_location(options);
    [self render];
}
- (void)renderPluginOptions:(NSInteger)index {
    NSDictionary *plugin=[self displayDocument][@"plugins"][index], *options=plugin[@"settings"] ?: @{};
    NSString *source=plugin[@"source"], *kind=[source hasPrefix:@"builtin:"] ? [source substringFromIndex:8] : @"";
    NSArray *path=@[@"plugins",@(index),@"settings"];
    NSMutableDictionary *fields=copyJSON(pluginOptionDefaults()[kind] ?: @{});
    for (NSString *key in fields.allKeys) if (options[key]) fields[key]=options[key];
    BOOL calendar=[@[@"clock",@"date",@"time"] containsObject:kind];
    if (fields.count || calendar || [kind isEqual:@"world_clocks"]) {
        NSStackView *card=[self card:@"Options" to:self.body];
        if ([kind isEqual:@"weather"]) {
            [self field:@"city" value:fields[@"city"] path:[path arrayByAddingObject:@"city"] to:card];
            for (NSView *row in card.arrangedSubviews) for (NSView *v in row.subviews) if ([v isKindOfClass:NSTextField.class] && [(NSTextField *)v isEditable]) [(NSTextField *)v setPlaceholderString:@"Current location"];
            [card addArrangedSubview:[self button:@"Use Current Location…" action:@selector(useWeatherLocation:) data:@[@"plugins",@(index)]]];
            [fields removeObjectForKey:@"city"];
        }
        [self form:fields path:path to:card];
        if (calendar) {
            NSStackView *row=stack(YES); [row addArrangedSubview:label(@"On click",13,NSFontWeightRegular)];
            NSString *app=[options[@"calendar_app"] isKindOfClass:NSString.class] ? options[@"calendar_app"] : nil;
            if(!app)[row addArrangedSubview:label(@"Calendar popover",13,NSFontWeightRegular)];
            [row addArrangedSubview:[self applicationPicker:app path:[path arrayByAddingObject:@"calendar_app"]]];
            if (app) [row addArrangedSubview:[self button:@"Use Popover" action:@selector(clearCalendarApplication:) data:[path arrayByAddingObject:@"calendar_app"]]];
            [card addArrangedSubview:row];
            NSStackView *application=stack(YES); [application addArrangedSubview:label(@"Calendar app",13,NSFontWeightRegular)];
            [application addArrangedSubview:[self applicationPicker:[self displayDocument][@"calendar_app"]?:@"com.apple.iCal" path:@[@"calendar_app"]]];
            if (!app) [card addArrangedSubview:application];
        }
        if ([kind isEqual:@"world_clocks"]) {
            NSString *zones=[options[@"zones"] isKindOfClass:NSString.class] ? options[@"zones"] : @"";
            NSArray *parts=zones.length ? [zones componentsSeparatedByString:@","] : @[];
            for (NSUInteger i=0;i<parts.count;i++) {
                NSStackView *row=stack(YES); NSTextField *name=label([parts[i] stringByReplacingOccurrencesOfString:@"=" withString:@" · "],13,NSFontWeightRegular);
                [row addArrangedSubview:name]; [row addArrangedSubview:[self button:@"Remove" action:@selector(removeClock:) data:@{@"path":@[@"plugins",@(index)],@"index":@(i)}]]; [self add:row to:card];
            }
            [card addArrangedSubview:[self button:@"Add Time Zone…" action:@selector(addClock:) data:@[@"plugins",@(index)]]];
        }
    }
 }
- (void)renderPluginAdvanced:(NSInteger)index {
    NSDictionary *plugin=[self displayDocument][@"plugins"][index], *options=plugin[@"settings"] ?: @{};
    NSString *source=plugin[@"source"], *kind=[source hasPrefix:@"builtin:"] ? [source substringFromIndex:8] : @"";
    NSArray *path=@[@"plugins",@(index),@"settings"];
    NSMutableDictionary *advanced=copyJSON(options); [advanced removeObjectsForKeys:[pluginOptionDefaults()[kind] allKeys] ?: @[]];
    if ([kind isEqual:@"world_clocks"]) [advanced removeObjectForKey:@"zones"];
    if ([@[@"clock",@"date",@"time"] containsObject:kind]) [advanced removeObjectForKey:@"calendar_app"];
    if (kind.length) [advanced removeObjectForKey:@"show_icon"];
    NSStackView *more=[self disclosure:@"Advanced" key:@"widget-plugin-advanced" to:self.body];
    if ([@[@"clock",@"date",@"time"] containsObject:kind]) [self field:@"Custom date format" value:options[@"format"] ?: pluginOptionDefaults()[kind][@"format"] path:[path arrayByAddingObject:@"format"] to:more];
    [self field:@"interval_ms" value:plugin[@"interval_ms"] ?: @0 path:@[@"plugins",@(index),@"interval_ms"] to:more];
    if (advanced.count) [self form:advanced path:path to:more];
    [self form:subset(plugin,@[@"name",@"source"]) path:@[@"plugins",@(index)] to:more];
    if (!kind.length) [more addArrangedSubview:[self button:@"Add Plugin Option…" action:@selector(addProperty:) data:path]];
}
- (void)renderPlugins {
    [self add:bb_plugin_settings_view() to:[self card:@"Discover & update" to:self.body]];
    NSStackView *installed=[self card:@"Installed" to:self.body];
    NSArray *plugins=[self displayDocument][@"plugins"] ?: @[];
    for (NSUInteger i=0;i<plugins.count;i++) {
        NSDictionary *plugin=plugins[i]; NSString *source=plugin[@"source"] ?: @"";
        NSString *kind=[source hasPrefix:@"builtin:"] ? [source substringFromIndex:8] : @"";
        NSStackView *row=stack(YES); NSStackView *caption=stack(NO); caption.spacing=2;
        [caption addArrangedSubview:label(pluginNames()[kind] ?: bb_widget_title(plugin[@"name"]),13,NSFontWeightMedium)];
        NSTextField *detail=label(kind.length ? @"Built-in" : source,11,NSFontWeightRegular); detail.textColor=NSColor.secondaryLabelColor; [caption addArrangedSubview:detail];
        [row addArrangedSubview:caption]; NSView *spacer=[NSView new]; [row addArrangedSubview:spacer];
        [row addArrangedSubview:[self button:@"Configure…" action:@selector(configurePlugin:) data:plugin[@"name"]]];
        NSButton *remove=[self button:@"Remove…" action:@selector(removeRecord:) data:@[@"plugins",@(i)]]; [row addArrangedSubview:remove]; [self add:row to:installed];
    }
}
- (void)pluginsChanged:(NSNotification *)notification {
    if (self.dirty || self.themeDirty || self.busy) { self.catalogStale=YES; return; }
    [self request:@{@"action":@"load"} themeSave:NO];
}

- (void)render {
    [self.fontHelpPopover close];
    if (self.renderedContext) self.scrollPositions[self.renderedContext]=[NSValue valueWithPoint:self.scroll.contentView.bounds.origin];
    NSString *scrollContext=[NSString stringWithFormat:@"%ld/%ld/%@",self.page,self.page==2 ? self.widgetPage : 0,self.page==2 && self.widgetPage==1 ? self.widgetName ?: self.inspectorPlugin ?: @"" : self.page==1 ? self.displayID ?: @"all" : @""];
    self.renderedContext=scrollContext;
    self.renderedPage = self.page;
    self.applyButton = nil; self.themePreview = nil; self.previewStatus = nil; self.placementPreview=nil;
    [self.invalidFields removeAllObjects];
    for (NSView *view in self.body.arrangedSubviews.copy) { [self.body removeArrangedSubview:view]; [view removeFromSuperview]; }
    self.heading.stringValue = @[@"General", @"Bar", @"Widgets", @"Themes", @"Plugins", @"Windows"][self.page];
    self.window.title = [self.heading.stringValue stringByAppendingString:@" — Barbar Settings"];
    if (!self.snapshot) return;
    NSDictionary *doc = [self displayDocument];
    self.liveToggle = nil; self.liveStatus = nil;
    if (self.page == 3) {
        NSStackView *preview = stack(YES); preview.spacing = 10;
        self.liveToggle = [NSButton checkboxWithTitle:@"Preview on bar" target:self action:@selector(toggleLivePreview:)];
        self.liveToggle.state = [[NSUserDefaults.standardUserDefaults objectForKey:@"BarbarPreviewOff"] boolValue] ? NSControlStateValueOff : NSControlStateValueOn;
        self.liveStatus = label([self themePreviewMessage],11,NSFontWeightRegular); self.liveStatus.textColor = NSColor.secondaryLabelColor;
        [preview addArrangedSubview:self.liveToggle]; [preview addArrangedSubview:self.liveStatus]; [self.body addArrangedSubview:preview];
    }
    if (self.page == 0) {
        [self group:@"App" fields:subset(doc[@"bar"],@[@"show_settings_button"]) path:@[@"bar"]];
        [self group:@"Configuration" fields:subset(doc,@[@"auto_reload"]) path:@[]];
        NSButton *folder=[self button:@"Show Configuration Folder" action:@selector(revealConfig:) data:nil]; folder.bordered=NO; folder.contentTintColor=NSColor.controlAccentColor; [self.body addArrangedSubview:folder];
        NSStackView *advanced=[self disclosure:@"Advanced" key:@"general-advanced" to:self.body];
        NSStackView *events=[self card:@"Additional system events" to:advanced];
        NSArray *enabled=doc[@"detectors"] ?: @[];
        for (NSString *detector in self.snapshot[@"detectors"]) {
            NSButton *toggle=[NSButton checkboxWithTitle:title(detector) target:self action:@selector(detectorChanged:)]; toggle.state=[enabled containsObject:detector];
            objc_setAssociatedObject(toggle,&bindingKey,detector,OBJC_ASSOCIATION_RETAIN_NONATOMIC); [events addArrangedSubview:toggle];
        }
        [self form:@{@"notifications":doc[@"notifications"] ?: @[]} path:@[] to:advanced];
    } else if (self.page == 1) [self renderBar];
    else if (self.page == 2 && self.widgetPage == 0) {
        NSStackView *toolbar=stack(YES);
        NSPopUpButton *add=[NSPopUpButton new]; [add addItemWithTitle:@"Add Widget…"]; add.autoenablesItems=NO; add.accessibilityLabel=@"Add widget";
        for (NSString *kind in [pluginNames().allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a,NSString *b) { return [pluginNames()[a] localizedStandardCompare:pluginNames()[b]]; }]) {
            [add addItemWithTitle:pluginNames()[kind]]; add.lastItem.representedObject=kind;
            for (NSDictionary *plugin in doc[@"plugins"]) if ([plugin[@"source"] isEqual:[@"builtin:" stringByAppendingString:kind]]) add.lastItem.enabled=NO;
        }
        add.target=self; add.action=@selector(addOfficial:); [toolbar addArrangedSubview:add];
        [toolbar addArrangedSubview:[self button:@"Custom Widget…" action:@selector(addItem:) data:nil]]; [self add:toolbar to:self.body];
        __weak BBSettings *weak=self;
        NSView *layout=bb_layout_settings_view(self.snapshot[@"widget_catalog"] ?: @[],self.draft[@"widgets"] ?: @{},self.draft[@"layout"] ?: @[],self.widgetName,^(NSDictionary *change) {
            if (change[@"selected"]) { weak.widgetName=change[@"selected"]; weak.inspectorPlugin=nil; }
            if (change[@"edit"]) { weak.widgetPage=1; [weak render]; return; }
            if (change[@"layout"]) [weak setValue:change[@"layout"] path:@[@"layout"]];
            for (NSString *key in @[@"position",@"drawing",@"collapsed"]) if (change[key]) [weak setValue:change[key]==NSNull.null ? nil : change[key] path:@[@"widgets",change[@"name"],key]];
        });
        [self add:layout to:self.body];
        [self note:@"Drag to arrange. Double-click to configure."];
    } else if (self.page == 2) [self renderWidgetAppearance];
    else if (self.page == 4) [self renderPlugins];
    else if (self.page == 5) [self renderWM];
    else [self renderThemes];
    [self refreshButtons];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![self.renderedContext isEqual:scrollContext]) return;
        [self.body layoutSubtreeIfNeeded];
        [self.scroll.contentView scrollToPoint:[self.scrollPositions[scrollContext] pointValue]];
        [self.scroll reflectScrolledClipView:self.scroll.contentView];
    });
    [self scheduleLivePreview];
}
- (void)widgetModeChanged:(NSSegmentedControl *)control {
    [self.window makeFirstResponder:nil];
    if (self.invalidFields.count) { control.selectedSegment = self.widgetPage; return; }
    self.widgetPage = control.selectedSegment;
    [NSUserDefaults.standardUserDefaults setInteger:self.widgetPage forKey:@"SettingsWidgetPane"];
    [self render];
}
- (void)chooseIcon:(NSButton *)button {
    NSArray *path = objc_getAssociatedObject(button, &bindingKey);
    NSArray *base = [path subarrayWithRange:NSMakeRange(0,path.count-1)];
    NSDictionary *item = [path.firstObject isEqual:@"widgets"] ? [self currentWidget] : at([self displayDocument],base);
    __weak BBSettings *weak = self;
    bb_icon_picker(self.window, item[@"icon_style"][@"font"], ^(NSString *icon, NSString *font) {
        [weak setValue:icon path:path];
        [weak setValue:@YES path:[base arrayByAddingObject:@"show_icon"]];
        [weak setValue:@"" path:[base arrayByAddingObject:@"image"]];
        if (font) [weak setValue:font path:[base arrayByAddingObjectsFromArray:@[@"icon_style",@"font"]]];
        [weak render];
    });
}
- (NSDictionary *)currentWidget {
    NSArray *widgets = self.snapshot[@"widget_catalog"];
    if (!widgets.count || (self.inspectorPlugin && !self.widgetName)) return nil;
    NSDictionary *selected;
    for (NSDictionary *entry in widgets) if ([entry[@"item"][@"name"] isEqual:self.widgetName]) { selected = entry; break; }
    if (!selected && self.widgetName) return nil;
    if (!selected) selected = widgets.firstObject;
    self.widgetName = selected[@"item"][@"name"];
    NSMutableDictionary *item = copyJSON(selected[@"item"]);
    merge(item, self.draft[@"widgets"][item[@"name"]] ?: @{});
    return item;
}
- (void)renderWidgetAppearance {
    NSStackView *navigation=stack(YES);
    NSButton *back=[self button:@"‹ All Widgets" action:@selector(backToWidgets:) data:nil]; back.bordered=NO; back.contentTintColor=NSColor.controlAccentColor; [navigation addArrangedSubview:back]; [self add:navigation to:self.body];
    NSDictionary *item=[self currentWidget]; NSInteger pluginIndex=[self selectedPluginIndex];
    NSString *heading=item ? bb_widget_display_title(item) : bb_widget_title(self.inspectorPlugin ?: @"Widget");
    self.heading.stringValue=heading;
    if (pluginIndex!=NSNotFound) [self renderPluginOptions:pluginIndex];
    if (!item) { if (pluginIndex!=NSNotFound) [self renderPluginAdvanced:pluginIndex]; return; }
    NSArray *path=@[@"widgets",item[@"name"]];
    NSArray *items=[self displayDocument][@"items"]; NSInteger customIndex=NSNotFound;
    for (NSUInteger i=0;i<items.count;i++) if ([items[i][@"name"] isEqual:item[@"name"]]) {
        customIndex=i;
        [self group:@"Content" fields:subset(items[i],@[@"label",@"icon"]) path:@[@"items",@(i)]];
        [self.body addArrangedSubview:[self button:@"Remove Custom Widget…" action:@selector(removeRecord:) data:@[@"items",@(i)]]]; break;
    }
    [self group:@"Placement" fields:subset(item,@[@"position",@"drawing",@"collapsed"]) path:path];
    NSStackView *appearance=[self disclosure:@"Appearance" key:@"widget-appearance" to:self.body];
    NSStackView *colors=[self card:@"Colors" to:appearance];
    [self field:@"widget_text_color" value:item[@"label_style"][@"color"] path:[path arrayByAddingObjectsFromArray:@[@"label_style",@"color"]] to:colors];
    [self field:@"widget_icon_color" value:item[@"icon_style"][@"color"] path:[path arrayByAddingObjectsFromArray:@[@"icon_style",@"color"]] to:colors];
    [self field:@"widget_background" value:item[@"background"] path:[path arrayByAddingObject:@"background"] to:colors];
    NSStackView *icons=[self card:@"Icon" to:appearance];
    [self field:@"show_icon" value:item[@"show_icon"] path:[path arrayByAddingObject:@"show_icon"] to:icons];
    [self field:@"icon" value:item[@"icon"] path:[path arrayByAddingObject:@"icon"] to:icons];
    [self form:subset(item,@[@"padding_left",@"padding_right"]) path:path to:[self card:@"Padding" to:appearance]];
    NSStackView *fontHeading=stack(YES); [fontHeading addArrangedSubview:label(@"Typography",13,NSFontWeightSemibold)];
    NSButton *info=[NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"info.circle" accessibilityDescription:nil] target:self action:@selector(showFontHelp:)]; info.bordered=NO; info.toolTip=@"Using Nerd Fonts"; info.accessibilityLabel=@"Using Nerd Fonts"; [fontHeading addArrangedSubview:info]; [appearance addArrangedSubview:fontHeading];
    NSStackView *fonts=[self card:@"" to:appearance];
    [self field:@"widget_text_font" value:item[@"label_style"][@"font"] path:[path arrayByAddingObjectsFromArray:@[@"label_style",@"font"]] to:fonts];
    [self field:@"Text size" value:item[@"label_style"][@"size"] path:[path arrayByAddingObjectsFromArray:@[@"label_style",@"size"]] to:fonts];
    [self field:@"widget_icon_font" value:item[@"icon_style"][@"font"] path:[path arrayByAddingObjectsFromArray:@[@"icon_style",@"font"]] to:fonts];
    [self field:@"Icon size" value:item[@"icon_style"][@"size"] path:[path arrayByAddingObjectsFromArray:@[@"icon_style",@"size"]] to:fonts];
    [appearance addArrangedSubview:[self button:@"Reset Appearance…" action:@selector(resetWidgetStyle:) data:nil]];
    if (pluginIndex!=NSNotFound) [self renderPluginAdvanced:pluginIndex];
    else if (customIndex!=NSNotFound) {
        NSMutableDictionary *fields=copyJSON(self.snapshot[@"item_defaults"]); merge(fields,items[customIndex]);
        [fields removeObjectsForKeys:@[@"label",@"icon",@"position",@"drawing",@"collapsed"]];
        NSStackView *more=[self disclosure:@"Advanced" key:@"custom-widget-advanced" to:self.body];
        [self form:fields path:@[@"items",@(customIndex)] to:more];
    }
}
- (void)showFontHelp:(NSButton *)sender { self.fontHelpPopover = bb_font_help(sender); }
- (void)addWidgetStyle:(id)sender {
    NSAlert *alert = [NSAlert new]; alert.messageText = @"Style a widget by name";
    alert.informativeText = @"Use the widget’s exact name, such as time or aerospace.1. The style applies whenever that widget appears.";
    NSTextField *name = [NSTextField textFieldWithString:@""]; name.frame = NSMakeRect(0,0,320,24); alert.accessoryView = name;
    [alert addButtonWithTitle:@"Add"]; [alert addButtonWithTitle:@"Cancel"];
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response != NSAlertFirstButtonReturn || !name.stringValue.length) return;
        NSMutableArray *widgets = copyJSON(self.snapshot[@"widget_catalog"] ?: @[]);
        for (NSUInteger index=0; index<widgets.count; index++) if ([widgets[index][@"item"][@"name"] isEqual:name.stringValue]) { self.widgetName=name.stringValue; [self render]; return; }
        NSMutableDictionary *item = copyJSON(self.snapshot[@"item_defaults"]); item[@"name"] = name.stringValue;
        [widgets addObject:@{@"item":item,@"live":@NO}];
        NSMutableDictionary *snapshot = [self.snapshot mutableCopy]; snapshot[@"widget_catalog"] = widgets; self.snapshot = snapshot;
        self.widgetName = name.stringValue;
        [self setValue:[NSMutableDictionary new] path:@[@"widgets",name.stringValue]]; [self render];
    }];
}
- (void)resetWidgetStyle:(id)sender {
    NSString *name = [self currentWidget][@"name"];
    NSAlert *alert = [NSAlert new]; alert.messageText = @"Reset this widget’s appearance?";
    alert.informativeText = @"Its plugin and theme defaults will apply automatically.";
    [alert addButtonWithTitle:@"Reset"]; [alert addButtonWithTitle:@"Cancel"];
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response != NSAlertFirstButtonReturn) return;
        [self resetWidgetAppearance:name];
    }];
}
- (void)resetWidgetAppearance:(NSString *)name {
    NSMutableDictionary *layout = [NSMutableDictionary new];
    for (NSString *key in @[@"position",@"drawing",@"collapsed"]) if (self.draft[@"widgets"][name][key]) layout[key] = self.draft[@"widgets"][name][key];
    [self setValue:layout.count ? layout : nil path:@[@"widgets",name]]; [self render];
}
- (void)revealConfig:(id)sender {
    [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:self.snapshot[@"path"]]]];
}
- (void)detectorChanged:(NSButton *)button {
    NSString *name = objc_getAssociatedObject(button, &bindingKey);
    NSMutableArray *detectors = copyJSON([self displayDocument][@"detectors"] ?: @[]);
    [detectors removeObject:name]; if (button.state == NSControlStateValueOn) [detectors addObject:name];
    [self setValue:detectors path:@[@"detectors"]];
}
- (void)entrySelected:(NSPopUpButton *)picker {
    [self.window makeFirstResponder:nil];
    if (self.invalidFields.count) return;
    if (self.page == 2 && self.widgetPage == 1) self.widgetName = picker.selectedItem.representedObject;
    else if (self.page == 2) self.itemIndex = picker.indexOfSelectedItem; else self.pluginIndex = picker.indexOfSelectedItem;
    [self render];
}
- (void)addOfficial:(NSPopUpButton *)picker {
    NSString *source=picker.selectedItem.representedObject; if (!source) return;
    NSMutableArray *entries=copyJSON([self displayDocument][@"plugins"] ?: @[]);
    NSString *name=source; NSUInteger suffix=2;
    while ([[entries valueForKey:@"name"] containsObject:name]) name=[NSString stringWithFormat:@"%@-%lu",source,suffix++];
    NSDictionary *settings=[source isEqual:@"temperature"] ? @{@"fahrenheit":@NO} : [source isEqual:@"weather"] ? @{@"city":@"",@"fahrenheit":@NO} : [source isEqual:@"world_clocks"] ? @{@"zones":@"",@"show_time":@NO} : @{};
    [entries addObject:@{@"name":name,@"source":[@"builtin:" stringByAppendingString:source],@"settings":settings}];
    self.pluginIndex=entries.count-1; self.catalogStale=YES; [self setValue:entries path:@[@"plugins"]]; [self render];
}
- (void)addClock:(NSButton *)button {
    NSArray *path=[objc_getAssociatedObject(button,&bindingKey) arrayByAddingObjectsFromArray:@[@"settings",@"zones"]];
    NSAlert *alert=[NSAlert new]; alert.messageText=@"Add a world clock"; alert.informativeText=@"Choose a time zone and an optional name.";
    [alert addButtonWithTitle:@"Add"]; [alert addButtonWithTitle:@"Cancel"];
    NSStackView *fields=stack(NO); fields.frame=NSMakeRect(0,0,330,80);
    NSTextField *name=[NSTextField new]; name.placeholderString=@"Name (for example, Design team)"; name.accessibilityLabel=@"Clock name"; [name.widthAnchor constraintEqualToConstant:330].active=YES;
    NSComboBox *zone=[NSComboBox new]; [zone addItemsWithObjectValues:[NSTimeZone.knownTimeZoneNames sortedArrayUsingSelector:@selector(compare:)]]; zone.completes=YES; zone.stringValue=NSTimeZone.localTimeZone.name; zone.accessibilityLabel=@"Time zone"; [zone.widthAnchor constraintEqualToConstant:330].active=YES;
    [fields addArrangedSubview:name]; [fields addArrangedSubview:zone]; alert.accessoryView=fields;
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        if (result!=NSAlertFirstButtonReturn) return;
        NSString *identifier=[zone.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (![NSTimeZone timeZoneWithName:identifier] || [name.stringValue rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@",="]].location!=NSNotFound) { self.status.stringValue=@"Choose a valid time zone. Clock names cannot contain commas or equals signs."; return; }
        NSString *title=name.stringValue.length ? name.stringValue : [identifier.lastPathComponent stringByReplacingOccurrencesOfString:@"_" withString:@" "];
        id stored=at([self displayDocument],path); NSString *current=[stored isKindOfClass:NSString.class] ? stored : @"";
        [self setValue:[NSString stringWithFormat:@"%@%@%@=%@",current,current.length ? @"," : @"",title,identifier] path:path]; [self render];
    }];
}
- (void)removeClock:(NSButton *)button {
    NSDictionary *data=objc_getAssociatedObject(button,&bindingKey); NSArray *path=[data[@"path"] arrayByAddingObjectsFromArray:@[@"settings",@"zones"]];
    id stored=at([self displayDocument],path);
    NSMutableArray *zones=[[[stored isKindOfClass:NSString.class] ? stored : @"" componentsSeparatedByString:@","] mutableCopy];
    if ([data[@"index"] unsignedIntegerValue]<zones.count) [zones removeObjectAtIndex:[data[@"index"] unsignedIntegerValue]];
    [self setValue:[zones componentsJoinedByString:@","] path:path]; [self render];
}
- (void)addItem:(id)sender {
    NSMutableArray *items = copyJSON([self displayDocument][@"items"] ?: @[]);
    NSUInteger suffix = items.count+1; NSString *name;
    do { name = [NSString stringWithFormat:@"item-%lu", suffix++]; } while ([[items valueForKey:@"name"] containsObject:name]);
    [items addObject:[@{@"name":name,@"label":@"New Item"} mutableCopy]];
    self.itemIndex = items.count-1; self.widgetPage=1; self.widgetName=name; self.inspectorPlugin=nil; self.catalogStale=YES;
    NSMutableArray *catalog=copyJSON(self.snapshot[@"widget_catalog"] ?: @[]);
    NSMutableDictionary *item=copyJSON(self.snapshot[@"item_defaults"]); merge(item,items.lastObject); [catalog addObject:@{@"item":item,@"live":@NO}];
    NSMutableDictionary *snapshot=[self.snapshot mutableCopy]; snapshot[@"widget_catalog"]=catalog; self.snapshot=snapshot;
    [self setValue:items path:@[@"items"]]; [self render];
}
- (void)removeRecord:(NSButton *)button {
    NSAlert *alert = [NSAlert new]; alert.messageText = @"Remove this entry?"; alert.informativeText = @"This change saves automatically.";
    [alert addButtonWithTitle:@"Remove"]; [alert addButtonWithTitle:@"Cancel"];
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) { if (response == NSAlertFirstButtonReturn) { self.catalogStale=YES; self.widgetPage=0; [self removeEntry:button]; } }];
}
- (BOOL)hasBarAppearanceOverrides {
    for (NSString *key in barAppearanceKeys()) {
        if (self.draft[@"bar"][key]) return YES;
        for (NSDictionary *patch in [self.draft[@"bar"][@"display_overrides"] allValues]) if (patch[key]) return YES;
    }
    return NO;
}
- (void)selectThemeNamed:(NSString *)name {
    self.previewGeneration++;
    self.themeName = name; self.selectedTheme = nil; self.themeDraft = nil; self.draftPreview = nil;
    for (NSDictionary *theme in self.snapshot[@"themes"]) if ([theme[@"name"] isEqual:name]) {
        self.selectedTheme = theme; self.themeDraft = copyJSON(theme[@"document"] ?: @{}); break;
    }
    if (!self.selectedTheme && [self.snapshot[@"themes"] count]) [self selectThemeNamed:self.snapshot[@"themes"][0][@"name"]];
}
- (void)updateThemePreview {
    NSUInteger generation = ++self.previewGeneration;
    if (!self.themeDraft) return;
    NSDictionary *request = @{@"action":@"preview_theme",@"name":self.themeName,@"document":copyJSON(self.themeDraft)};
    // Coalesce typing and discard stale replies without delaying the editor.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 180 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (generation != self.previewGeneration) return;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
            char *response = barbar_settings_request([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
            NSDictionary *result = [NSJSONSerialization JSONObjectWithData:[[NSString stringWithUTF8String:response] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            barbar_settings_free(response);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (generation != self.previewGeneration) return;
                if ([result[@"ok"] boolValue]) {
                    self.draftPreview = result[@"data"]; self.themePreview.theme = self.draftPreview;
                    self.themePreview.needsDisplay = YES;
                    [self refreshThemeSwatches:self.body];
                    self.previewStatus.stringValue = @"Theme edits save automatically";
                    self.previewStatus.textColor = NSColor.secondaryLabelColor;
                } else {
                    self.previewStatus.stringValue = result[@"error"] ?: @"Finish editing to update the preview.";
                    self.previewStatus.textColor = NSColor.systemOrangeColor;
                }
            });
        });
    });
}
- (void)refreshThemeSwatches:(NSView *)view {
    if ([view isKindOfClass:NSColorWell.class]) {
        NSDictionary *binding = objc_getAssociatedObject(view,&bindingKey);
        NSString *value = [binding[@"field"] stringValue];
        if ([value hasPrefix:@"@"]) {
            NSArray *parts = [[value substringFromIndex:1] componentsSeparatedByString:@"/"];
            NSString *resolved = self.draftPreview[@"palette"][parts.firstObject];
            if (resolved) [(NSColorWell *)view setColor:parts.count == 2 ? [hexColor(resolved) colorWithAlphaComponent:[parts[1] doubleValue]/100.] : hexColor(resolved)];
        }
    }
    for (NSView *child in view.subviews) [self refreshThemeSwatches:child];
}
- (void)renderThemes {

    NSScrollView *gallery = [NSScrollView new]; gallery.drawsBackground = NO; gallery.hasHorizontalScroller = YES;
    [gallery.heightAnchor constraintEqualToConstant:120].active = YES;
    NSStackView *cards = stack(YES); cards.spacing = 10;
    cards.frame = NSMakeRect(0,0,[self.snapshot[@"themes"] count]*180,104);
    for (NSDictionary *theme in self.snapshot[@"themes"]) {
        BBThemeCard *card = [BBThemeCard new]; card.bordered = NO; card.title = theme[@"name"]; card.theme = theme;
        card.selected = [theme[@"name"] isEqual:self.themeName]; card.active = [theme[@"name"] isEqual:self.draft[@"theme"] ?: @"default"];
        card.target = self; card.action = @selector(themeSelected:); card.focusRingType = NSFocusRingTypeExterior;
        [card setAccessibilityLabel:[NSString stringWithFormat:@"%@%@",card.title,card.active ? @", current theme" : @""]];
        [card setAccessibilityValue:card.selected ? @"Selected" : @"Not selected"];
        [card.widthAnchor constraintEqualToConstant:170].active = YES; [card.heightAnchor constraintEqualToConstant:104].active = YES;
        [cards addArrangedSubview:card];
    }
    gallery.documentView = cards; [self add:gallery to:self.body];
    dispatch_async(dispatch_get_main_queue(), ^{
        for (BBThemeCard *card in cards.arrangedSubviews) if (card.selected) [card scrollRectToVisible:card.bounds];
    });
    if (self.selectedTheme[@"error"]) { [self note:self.selectedTheme[@"error"]]; return; }
    NSStackView *toolbar = stack(YES);
    [toolbar addArrangedSubview:label(self.themeName,16,NSFontWeightSemibold)];
    NSView *space = [NSView new]; [toolbar addArrangedSubview:space];
    [space.widthAnchor constraintGreaterThanOrEqualToConstant:0].active = YES;
    [toolbar addArrangedSubview:[self button:@"New…" action:@selector(newTheme:) data:nil]];
    [toolbar addArrangedSubview:[self button:@"Duplicate…" action:@selector(duplicateTheme:) data:nil]];
    self.applyButton = [self button:@"Use Theme" action:@selector(applyTheme:) data:nil];
    [toolbar addArrangedSubview:self.applyButton]; [self add:toolbar to:self.body];
    self.themePreview = [BBThemePreview new]; self.themePreview.theme = self.draftPreview ?: self.selectedTheme[@"preview"];
    self.themePreview.accessibilityElement = YES; self.themePreview.accessibilityRole = NSAccessibilityImageRole; self.themePreview.accessibilityLabel = @"Preview of the selected theme’s bar colors and typography";
    [self.themePreview.heightAnchor constraintEqualToConstant:100].active = YES; [self add:self.themePreview to:self.body];
    self.previewStatus = label(@"Theme edits save automatically",11,NSFontWeightRegular); self.previewStatus.textColor = NSColor.secondaryLabelColor;

    NSArray *mainColors = @[@"background",@"foreground",@"accent",@"muted",@"border"];
    [self group:@"Palette" fields:subset(self.themeDraft[@"palette"],mainColors) path:@[@"palette"]];
    NSMutableDictionary *other = copyJSON(self.themeDraft[@"palette"]); [other removeObjectsForKeys:mainColors];
    NSStackView *tokens = [self disclosure:@"More colors & references" key:@"theme-tokens" to:self.body];
    NSTextField *help = label(@"Use a hex color or reference another color, such as @accent/20 for 20% opacity.",11,NSFontWeightRegular); help.textColor = NSColor.secondaryLabelColor; [self add:help to:tokens];
    [self form:other path:@[@"palette"] to:[self card:@"" to:tokens]];
    [tokens addArrangedSubview:[self button:@"Add Color…" action:@selector(addProperty:) data:@[@"palette"]]];
    NSMutableDictionary *bar = copyJSON(self.snapshot[@"bar_defaults"]);
    bar=copyJSON(subset(bar,barAppearanceKeys()));
    merge(bar, self.themeDraft[@"bar"] ?: @{});
    NSMutableDictionary *item = [NSMutableDictionary new];
    for (NSString *key in @[@"show_icon",@"icon_style",@"label_style",@"graph",@"image_size",@"corner_radius",@"border_color",@"border_width",@"padding_left",@"padding_right",@"y_offset",@"opacity",@"color",@"background",@"hover_color",@"highlight_color",@"highlight_background",@"width",@"popup_width"]) item[key] = copyJSON(self.snapshot[@"item_defaults"][key]);
    merge(item, self.themeDraft[@"item"] ?: @{});
    NSStackView *barStyle = [self disclosure:@"Bar style" key:@"theme-bar" to:self.body];
    [self form:subset(bar,barAppearanceKeys()) path:@[@"bar"] to:[self card:@"" to:barStyle]];
    NSStackView *itemStyle = [self disclosure:@"Widget defaults" key:@"theme-item" to:self.body];
    [self form:item path:@[@"item"] to:[self card:@"" to:itemStyle]];
    if ([self hasBarAppearanceOverrides]) [self note:@"Use Theme replaces appearance settings from your older configuration. Layout stays unchanged."];
    [self.body addArrangedSubview:[self button:@"Show Themes Folder" action:@selector(revealThemes:) data:nil]];
    if (self.themeDirty) [self updateThemePreview];
}
- (void)revealThemes:(id)sender {
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:self.snapshot[@"themes_path"]]];
}
- (void)themeSelected:(NSButton *)sender {
    [self.window makeFirstResponder:nil];
    NSString *name = sender.title;
    if ([name isEqual:self.themeName] || self.invalidFields.count) return;
    if (self.themeDirty || self.busy) { self.pendingTheme = name; [self savePending]; }
    else { [self selectThemeNamed:name]; [self render]; }
}
- (void)applyTheme:(id)sender {
    [self.window makeFirstResponder:nil];
    if (self.busy || self.invalidFields.count) return;
    if (self.themeDirty) {
        self.applyAfterSave = YES;
        [self request:@{@"action":@"save_theme",@"name":self.themeName,@"document":self.themeDraft,@"revision":self.selectedTheme[@"revision"] ?: @""} themeSave:YES];
        return;
    }
    self.draft[@"theme"] = self.themeName;
    [self.draft[@"bar"] removeObjectsForKeys:barAppearanceKeys()];
    for (NSMutableDictionary *patch in [self.draft[@"bar"][@"display_overrides"] allValues]) [patch removeObjectsForKeys:barAppearanceKeys()];
    self.dirty = YES; self.editGeneration++;
    [self request:@{@"action":@"save",@"document":self.draft,@"revision":self.configRevision} themeSave:NO];
}
- (void)newTheme:(id)sender { [self createTheme:NO]; }
- (void)duplicateTheme:(id)sender { [self createTheme:YES]; }
- (void)createTheme:(BOOL)duplicate {
    NSAlert *alert = [NSAlert new]; alert.messageText = duplicate ? @"Duplicate theme" : @"New theme";
    alert.informativeText = @"Choose a name.";
    NSTextField *name = [NSTextField textFieldWithString:duplicate ? [self.themeName stringByAppendingString:@" copy"] : @"Untitled"]; name.frame = NSMakeRect(0,0,320,24); alert.accessoryView = name;
    [alert addButtonWithTitle:@"Create"]; [alert addButtonWithTitle:@"Cancel"];
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response != NSAlertFirstButtonReturn) return;
        for (NSDictionary *theme in self.snapshot[@"themes"]) if ([theme[@"name"] isEqual:name.stringValue]) { self.status.stringValue = @"A theme with that name already exists."; return; }
        NSDictionary *document=self.themeDraft;
        if (!duplicate) for (NSDictionary *theme in self.snapshot[@"themes"]) if ([theme[@"name"] isEqual:@"default"]) { document=theme[@"document"]; break; }
        [self request:@{@"action":@"save_theme",@"name":name.stringValue,@"document":document,@"revision":@""} themeSave:YES];
    }];
}
- (void)save:(id)sender {
    [self.window makeFirstResponder:nil]; self.saveFailed = NO; [self savePending];
}
- (BOOL)windowShouldClose:(NSWindow *)window {
    [self.window makeFirstResponder:nil];
    if (!self.invalidFields.count && !self.saveFailed && (self.busy || self.dirty || self.themeDirty)) {
        self.closeAfterSave = YES; [self savePending]; return NO;
    }
    if (self.busy) return NO;
    if (!self.dirty && !self.themeDirty && !self.invalidFields.count) return YES;
    NSAlert *alert = [NSAlert new]; alert.messageText = @"Discard unsaved changes?";
    [alert addButtonWithTitle:@"Keep Editing"]; [alert addButtonWithTitle:@"Discard"];
    [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
        if (response == NSAlertSecondButtonReturn) { self.dirty = NO; self.themeDirty = NO; [window close]; }
    }];
    return NO;
}
- (void)windowWillClose:(NSNotification *)note {
    [self.autosaveTimer invalidate]; self.autosaveTimer = nil;
    [self stopLivePreview]; self.themeName = nil;
    if (self.standalone) { dispatch_sync(self.backendQueue, ^{}); [NSApp stop:nil]; }
    else [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
}
@end

@interface BBSettingsActions : NSObject <NSApplicationDelegate>
@end
@implementation BBSettingsActions
- (void)showSettings:(id)sender { bb_settings_show(); }
- (void)quit:(id)sender {
    [settings.window makeFirstResponder:nil];
    if (!settings.invalidFields.count && !settings.saveFailed && (settings.busy || settings.dirty || settings.themeDirty)) {
        settings.quitAfterSave = YES; [settings savePending]; return;
    }
    if (settings.busy) return;
    if (!settings.dirty && !settings.themeDirty && !settings.invalidFields.count) { [NSApp terminate:nil]; return; }
    [settings.window makeKeyAndOrderFront:nil];
    NSAlert *alert = [NSAlert new]; alert.messageText = @"Quit without saving your changes?";
    [alert addButtonWithTitle:@"Keep Editing"]; [alert addButtonWithTitle:@"Quit Without Saving"];
    [alert beginSheetModalForWindow:settings.window completionHandler:^(NSModalResponse response) {
        if (response == NSAlertSecondButtonReturn) { settings.dirty = NO; settings.themeDirty = NO; [settings.invalidFields removeAllObjects]; [NSApp terminate:nil]; }
    }];
}
- (void)applicationDidFinishLaunching:(NSNotification *)note { bb_settings_show(); settings.standalone = YES; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    if (settings.busy || settings.dirty || settings.themeDirty || settings.invalidFields.count) { [self quit:nil]; return NSTerminateCancel; }
    [settings stopLivePreview];
    if (settings.backendQueue) dispatch_sync(settings.backendQueue, ^{});
    return NSTerminateNow;
}
@end
static BBSettingsActions *actions;
NSApplicationTerminateReply bb_settings_should_terminate(void) {
    return [actions applicationShouldTerminate:NSApp];
}
void bb_settings_show(void) {
    if (!settings) settings = [BBSettings new];
    else if (!settings.window.visible && !settings.dirty && !settings.themeDirty) [settings request:@{@"action":@"load"} themeSave:NO];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    [settings showWindow:nil]; [settings.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}
void bb_settings_show_widget(NSString *name) {
    bb_settings_show(); [settings.window makeFirstResponder:nil]; if (settings.invalidFields.count) return; settings.widgetName=name; settings.inspectorPlugin=nil; settings.widgetPage=1;
    if (settings.page==2) [settings render]; else [settings.sidebar selectRowIndexes:[NSIndexSet indexSetWithIndex:2] byExtendingSelection:NO];
}
void bb_settings_show_plugins(void) {
    bb_settings_show();
    [settings.sidebar selectRowIndexes:[NSIndexSet indexSetWithIndex:4] byExtendingSelection:NO];
}
void bb_settings_install_menu(void) {
    if (!actions) actions = [BBSettingsActions new];
    NSMenu *main = [NSMenu new];
    NSMenuItem *app = [NSMenuItem new]; app.submenu = [[NSMenu alloc] initWithTitle:@"Barbar"];
    NSMenuItem *open = [[NSMenuItem alloc] initWithTitle:@"Settings…" action:@selector(showSettings:) keyEquivalent:@","]; open.target = actions;
    [app.submenu addItem:open]; [app.submenu addItem:NSMenuItem.separatorItem];
    NSMenuItem *quit = [app.submenu addItemWithTitle:@"Quit Barbar" action:@selector(quit:) keyEquivalent:@"q"]; quit.target = actions;
    [main addItem:app];
    NSMenuItem *edit = [NSMenuItem new]; edit.submenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    for (NSArray *entry in @[@[@"Undo",@"undo:",@"z"],@[@"Cut",@"cut:",@"x"],@[@"Copy",@"copy:",@"c"],@[@"Paste",@"paste:",@"v"],@[@"Select All",@"selectAll:",@"a"]]) [edit.submenu addItemWithTitle:entry[0] action:NSSelectorFromString(entry[1]) keyEquivalent:entry[2]];
    [main addItem:edit]; NSApp.mainMenu = main;
}
void barbar_settings_run(void) {
    @autoreleasepool {
        [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        bb_settings_install_menu(); NSApp.delegate = actions; [NSApp run];
    }
}
