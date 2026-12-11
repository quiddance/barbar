#import "utilities.h"
#import "popover.h"
#import "thermal.h"
#import "sensors.h"
#import "settings.h"
#import <EventKit/EventKit.h>
#import <CoreLocation/CoreLocation.h>
#import <CoreAudio/CoreAudio.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <net/if_dl.h>

static NSString *duration(NSTimeInterval seconds) {
    NSInteger value = MAX(0, ceil(seconds));
    return [NSString stringWithFormat:@"%ld:%02ld", (long)(value/60), (long)(value%60)];
}
static NSTextField *text(NSString *value) {
    NSTextField *field = [NSTextField wrappingLabelWithString:value ?: @""];
    field.font = [NSFont systemFontOfSize:13]; [field.widthAnchor constraintEqualToConstant:318].active=YES; return field;
}
static AudioDeviceID defaultAudio(BOOL input) {
    AudioDeviceID device = 0; UInt32 size = sizeof(device);
    AudioObjectPropertyAddress address = {input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
    AudioObjectGetPropertyData(kAudioObjectSystemObject,&address,0,NULL,&size,&device); return device;
}
static NSArray *audioDevices(BOOL input) {
    AudioObjectPropertyAddress address = {kAudioHardwarePropertyDevices,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject,&address,0,NULL,&size) != noErr || size > 65536) return @[];
    NSMutableData *data = [NSMutableData dataWithLength:size];
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject,&address,0,NULL,&size,data.mutableBytes) != noErr) return @[];
    NSMutableArray *devices = [NSMutableArray new];
    AudioDeviceID *ids = data.mutableBytes;
    for (NSUInteger i=0;i<size/sizeof(AudioDeviceID);i++) {
        AudioObjectPropertyAddress streams = {kAudioDevicePropertyStreams,input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput,kAudioObjectPropertyElementMain};
        UInt32 count = 0;
        if (AudioObjectGetPropertyDataSize(ids[i],&streams,0,NULL,&count) != noErr || !count) continue;
        CFStringRef name = NULL; UInt32 bytes = sizeof(name);
        AudioObjectPropertyAddress title = {kAudioObjectPropertyName,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
        if (AudioObjectGetPropertyData(ids[i],&title,0,NULL,&bytes,&name) == noErr && name)
            [devices addObject:@{@"id":@(ids[i]),@"name":CFBridgingRelease(name)}];
    }
    return devices;
}
static NSStackView *panelRow(void) {
    NSStackView *row=[NSStackView new]; row.orientation=NSUserInterfaceLayoutOrientationHorizontal; row.alignment=NSLayoutAttributeCenterY; row.spacing=10;
    [row.widthAnchor constraintEqualToConstant:318].active=YES; return row;
}
@interface BBPanelButton : NSButton
@property BOOL hovered;
@end
@implementation BBPanelButton
- (BOOL)isFlipped { return YES; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *area in self.trackingAreas) [self removeTrackingArea:area];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds options:NSTrackingMouseEnteredAndExited|NSTrackingActiveAlways|NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)event { self.hovered=YES; self.needsDisplay=YES; }
- (void)mouseExited:(NSEvent *)event { self.hovered=NO; self.needsDisplay=YES; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.pointingHandCursor]; }
- (void)drawFocusRingMask { [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:8 yRadius:8] fill]; }
- (NSRect)focusRingMaskBounds { return self.bounds; }
- (void)drawRect:(NSRect)dirty {
    if (self.hovered || self.cell.highlighted) {
        NSColor *fill=self.contentTintColor ?: NSColor.labelColor;
        [[fill colorWithAlphaComponent:self.cell.highlighted ? 0.12 : 0.06] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:8 yRadius:8] fill];
    }
}
@end
@interface BBAudioDeviceButton : BBPanelButton
@property AudioDeviceID deviceID;
@end
@implementation BBAudioDeviceButton
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    NSColor *color=self.contentTintColor ?: NSColor.labelColor;
    NSMutableParagraphStyle *paragraph=[NSMutableParagraphStyle new]; paragraph.lineBreakMode=NSLineBreakByTruncatingTail;
    [self.title drawInRect:NSMakeRect(36,12,self.bounds.size.width-48,20) withAttributes:@{NSFontAttributeName:[NSFont systemFontOfSize:13],NSForegroundColorAttributeName:color,NSParagraphStyleAttributeName:paragraph}];
    if (self.state==NSControlStateValueOn) {
        NSImage *check=[[NSImage imageWithSystemSymbolName:@"checkmark" accessibilityDescription:nil] imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[color]]];
        [check drawInRect:NSMakeRect(12,14,12,12) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    }
}
@end
@interface BBCalendarDayButton : BBPanelButton
@property NSDate *date;
@property BOOL today;
@property BOOL outsideMonth;
@property NSInteger navigationOffset;
@end
@implementation BBCalendarDayButton
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    NSColor *color=self.contentTintColor ?: NSColor.labelColor;
    if (self.state==NSControlStateValueOn && !self.hovered && !self.cell.highlighted) {
        [[color colorWithAlphaComponent:0.1] setFill]; [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:8 yRadius:8] fill];
    }
    NSMutableParagraphStyle *paragraph=[NSMutableParagraphStyle new]; paragraph.alignment=NSTextAlignmentCenter;
    [self.title drawInRect:NSMakeRect(0,7,self.bounds.size.width,20) withAttributes:@{NSFontAttributeName:[NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular],NSForegroundColorAttributeName:[color colorWithAlphaComponent:self.outsideMonth ? 0.45 : 1],NSParagraphStyleAttributeName:paragraph}];
    if (self.today) { [color setFill]; [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMidX(self.bounds)-1.5,27,3,3)] fill]; }
}
- (void)keyDown:(NSEvent *)event {
    NSInteger offset=event.keyCode==123 ? -1 : event.keyCode==124 ? 1 : event.keyCode==125 ? 7 : event.keyCode==126 ? -7 : 0;
    if (!offset) { [super keyDown:event]; return; }
    self.navigationOffset=offset; [NSApp sendAction:@selector(calendarArrow:) to:self.target from:self];
}
@end
static NSString *rate(double value) {
    if (value >= 1024*1024) return [NSString stringWithFormat:@"%.1f MB/s",value/(1024*1024)];
    return [NSString stringWithFormat:@"%.0f KB/s",value/1024];
}
@interface BBTrafficGraph : NSView
@property NSArray *values;
@end
@implementation BBTrafficGraph
- (void)drawRect:(NSRect)dirty {
    [NSColor.separatorColor set]; NSFrameRect(self.bounds);
    double maximum = 1; for (NSNumber *value in self.values) maximum = MAX(maximum,value.doubleValue);
    NSBezierPath *line = [NSBezierPath new]; line.lineWidth = 1.5;
    for (NSUInteger i=0;i<self.values.count;i++) {
        NSPoint point = NSMakePoint(i*self.bounds.size.width/MAX(1,self.values.count-1),2+[self.values[i] doubleValue]/maximum*(self.bounds.size.height-4));
        if (i) [line lineToPoint:point]; else [line moveToPoint:point];
    }
    [NSColor.controlAccentColor set]; [line stroke];
}
@end

@interface BBUtility : NSViewController <CLLocationManagerDelegate>
@property NSString *kind;
@property NSScreen *anchorScreen;
@property NSString *widget;
@property NSString *key;
@property NSDictionary *options;
@property NSStackView *body;
@property BBPopover *popover;
@property NSTextField *status;
@property NSTextField *liveLabel;
@property NSProgressIndicator *progress;
@property BBTrafficGraph *graph;
@property NSMutableArray<NSTextField *> *clockLabels;
@property NSButton *pauseButton;
@property NSTimer *refresh;
@property EKEventStore *calendar;
@property NSDate *selectedDate;
@property NSDate *visibleMonth;
@property NSMutableArray<BBCalendarDayButton *> *dayButtons;
@property NSTimeInterval timerEnd;
@property NSTimeInterval timerRemaining;
@property NSTimeInterval timerTotal;
@property BOOL timerDone;
@property IOPMAssertionID assertion;
@property NSTimeInterval awakeEnd;
@property CLLocationManager *locationManager;
@property CLLocation *location;
@property NSString *locationError;
@property NSDictionary *weather;
@property NSString *weatherCity;
@property NSString *weatherError;
@property NSTimeInterval weatherFetched;
@property BOOL fetchingWeather;
@property NSString *networkInterface;
@property uint64_t received;
@property uint64_t sent;
@property NSTimeInterval networkTime;
@property double download;
@property double upload;
@property NSMutableArray *history;
@property NSMutableDictionary<NSNumber *,NSTextField *> *fanLabels;
@property NSMutableDictionary<NSNumber *,NSSlider *> *fanSliders;
@property NSMutableDictionary<NSNumber *,NSButton *> *fanApplyButtons;
@property NSSegmentedControl *fanMode;
@property BOOL editingFans;
@property NSTextField *fanMessage;
@property NSDictionary *audioState;
@property NSSlider *volumeSlider;
@property NSTextField *volumePercent;
@property NSImageView *volumeIcon;
@property NSButton *microphoneMute;
@property NSTextField *volumeHint;
- (NSDictionary *)statusValue;
- (void)render;
@end

@implementation BBUtility
- (instancetype)init {
    if (!(self=[super init])) return nil;
    self.options=@{}; self.history=[NSMutableArray new];
    __weak BBUtility *weak=self;
    self.refresh=[NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
        BBUtility *view=weak; if (!view) { [timer invalidate]; return; }
        if (view.timerEnd && NSDate.date.timeIntervalSince1970 >= view.timerEnd) {
            view.timerEnd=0; view.timerDone=YES; if (view.popover.shown) [view render]; [NSUserDefaults.standardUserDefaults removeObjectForKey:[view timerKey:@"TimerDeadline"]]; NSBeep();
        }
        if (view.assertion && view.awakeEnd && NSDate.date.timeIntervalSince1970 >= view.awakeEnd) {
            IOPMAssertionRelease(view.assertion); view.assertion=0; view.awakeEnd=0;
        }
        if (view.popover.shown) {
            NSDictionary *state=[view statusValue];
            if (view.liveLabel) view.liveLabel.stringValue=[view.kind isEqual:@"network"] ? [NSString stringWithFormat:@"Download %@\nUpload %@",rate(view.download),rate(view.upload)] : [view.kind isEqual:@"awake"] ? (view.assertion ? [@"Keeping awake: " stringByAppendingString:state[@"label"]] : @"Allowing normal sleep") : state[@"label"] ?: @"";
            view.progress.doubleValue=[state[@"value"] doubleValue];
            view.graph.values=view.history.copy; [view.graph setNeedsDisplay:YES];
            if ([view.kind isEqual:@"temperature"]) [view refreshFans];
            if ([view.kind isEqual:@"volume"] && !NSEvent.pressedMouseButtons) [view refreshAudio];
            if ([view.kind isEqual:@"world_clocks"]) {
                NSArray *clocks=[view clocks];
                for (NSUInteger i=0;i<MIN(clocks.count,view.clockLabels.count);i++) view.clockLabels[i].stringValue=[NSString stringWithFormat:@"%@   %@",clocks[i][@"name"],clocks[i][@"time"]];
            }
        }
    }];
    return self;
}
- (NSString *)timerKey:(NSString *)key { return [key stringByAppendingFormat:@".%@",self.key]; }
- (void)dealloc { [self.refresh invalidate]; if (self.assertion) IOPMAssertionRelease(self.assertion); }
- (void)loadView { self.view=[[NSView alloc] initWithFrame:NSMakeRect(0,0,350,100)]; }
- (void)add:(NSView *)view { [self.body addArrangedSubview:view]; }
- (NSButton *)button:(NSString *)title action:(SEL)action tag:(NSInteger)tag {
    NSButton *button=[NSButton buttonWithTitle:title target:self action:action]; button.tag=tag; return button;
}
- (void)message:(NSString *)message { [self add:text(message)]; }
- (NSArray<EKEvent *> *)events {
    EKAuthorizationStatus access=[EKEventStore authorizationStatusForEntityType:EKEntityTypeEvent];
    if (access != EKAuthorizationStatusAuthorized) return @[];
    if (!self.calendar) self.calendar=[EKEventStore new];
    NSDate *start=[[self dateCalendar] startOfDayForDate:self.selectedDate ?: NSDate.date];
    NSDate *end=[[self dateCalendar] dateByAddingUnit:NSCalendarUnitDay value:7 toDate:start options:0];
    NSArray *events=[self.calendar eventsMatchingPredicate:[self.calendar predicateForEventsWithStartDate:start endDate:end calendars:nil]];
    return [events sortedArrayUsingSelector:@selector(compareStartDateWithEvent:)];
}
- (void)requestCalendar:(id)sender {
    if (!self.calendar) self.calendar=[EKEventStore new];
    void (^complete)(BOOL,NSError *)=^(BOOL granted,NSError *error) { dispatch_async(dispatch_get_main_queue(),^{ [self render]; }); };
    if (@available(macOS 14.0,*)) [self.calendar requestFullAccessToEventsWithCompletion:complete];
    else [self.calendar requestAccessToEntityType:EKEntityTypeEvent completion:complete];
}
- (NSCalendar *)dateCalendar { return NSCalendar.autoupdatingCurrentCalendar; }
- (void)selectCalendarDate:(BBCalendarDayButton *)sender {
    self.selectedDate=sender.date; self.visibleMonth=sender.date; [self render];
    for (BBCalendarDayButton *button in self.dayButtons) if (button.state==NSControlStateValueOn) { [self.popover.panel makeFirstResponder:button]; break; }
}
- (void)calendarArrow:(BBCalendarDayButton *)sender {
    self.selectedDate=[[self dateCalendar] dateByAddingUnit:NSCalendarUnitDay value:sender.navigationOffset toDate:sender.date options:0];
    self.visibleMonth=self.selectedDate; [self render];
    for (BBCalendarDayButton *button in self.dayButtons) if (button.state==NSControlStateValueOn) { [self.popover.panel makeFirstResponder:button]; break; }
}
- (void)calendarMonth:(NSButton *)sender {
    NSDate *start=nil;
    [[self dateCalendar] rangeOfUnit:NSCalendarUnitMonth startDate:&start interval:NULL forDate:self.visibleMonth ?: NSDate.date];
    self.visibleMonth=[[self dateCalendar] dateByAddingUnit:NSCalendarUnitMonth value:sender.tag toDate:start options:0]; [self render];
}
- (void)calendarToday:(id)sender { self.selectedDate=NSDate.date; self.visibleMonth=self.selectedDate; [self render]; }
- (void)configure:(id)sender { [self.popover close]; bb_settings_show_widget(self.options[@"item"] ?: self.kind); }
- (void)openCalendar:(id)sender {
    NSString *app=self.options[@"calendar_app"];
    NSURL *url=app.length ? [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:app] : nil;
    if (!url && app.length) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        NSString *path=[app hasPrefix:@"/"] ? app : [NSWorkspace.sharedWorkspace fullPathForApplication:app];
#pragma clang diagnostic pop
        if (path) url=[NSURL fileURLWithPath:path];
    }
    if (url) [NSWorkspace.sharedWorkspace openApplicationAtURL:url configuration:NSWorkspaceOpenConfiguration.configuration completionHandler:nil];
    else [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"calshow:"]];
}
- (void)openURL:(NSButton *)sender {
    NSURL *url=[NSURL URLWithString:sender.identifier];
    if ([@[@"https",@"http",@"calshow"] containsObject:url.scheme.lowercaseString]) [NSWorkspace.sharedWorkspace openURL:url];
}
- (void)audioDeviceChanged:(BBAudioDeviceButton *)sender {
    AudioDeviceID device=sender.deviceID;
    if (device==defaultAudio(sender.tag!=0)) { [self render]; return; }
    AudioObjectPropertyAddress address={sender.tag ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
    OSStatus status=AudioObjectSetPropertyData(kAudioObjectSystemObject,&address,0,NULL,sizeof(device),&device);
    [self render]; if (status != noErr) [self showStatus:@"Could not switch the audio device."];
}
- (void)volumeChanged:(NSSlider *)sender {
    if (barbar_set_volume(sender.doubleValue) != noErr) { [self refreshAudio]; [self showStatus:@"This output does not support volume control."]; }
    else { [self showStatus:@""]; self.volumePercent.stringValue=[NSString stringWithFormat:@"%.0f%%",sender.doubleValue*100]; }
}
- (void)muteInput:(NSButton *)sender {
    AudioDeviceID device=defaultAudio(YES); UInt32 mute=sender.state == NSControlStateValueOn;
    AudioObjectPropertyAddress address={kAudioDevicePropertyMute,kAudioDevicePropertyScopeInput,kAudioObjectPropertyElementMain};
    if (AudioObjectSetPropertyData(device,&address,0,NULL,sizeof(mute),&mute) != noErr) { sender.state=!sender.state; [self showStatus:@"This input does not support hardware mute."]; }
}
- (NSDictionary *)readAudio {
    AudioDeviceID output=defaultAudio(NO), input=defaultAudio(YES);
    Float32 value=0; UInt32 size=sizeof(value);
    AudioObjectPropertyAddress volume={kAudioDevicePropertyVolumeScalar,kAudioDevicePropertyScopeOutput,kAudioObjectPropertyElementMain};
    if (!AudioObjectHasProperty(output,&volume)) volume.mElement=1;
    Boolean writable=NO; BOOL readable=AudioObjectGetPropertyData(output,&volume,0,NULL,&size,&value)==noErr;
    AudioObjectIsPropertySettable(output,&volume,&writable);
    UInt32 muted=0; size=sizeof(muted);
    AudioObjectPropertyAddress mute={kAudioDevicePropertyMute,kAudioDevicePropertyScopeInput,kAudioObjectPropertyElementMain};
    Boolean muteWritable=NO; AudioObjectIsPropertySettable(input,&mute,&muteWritable);
    BOOL muteReadable=AudioObjectGetPropertyData(input,&mute,0,NULL,&size,&muted)==noErr;
    UInt32 outputMuted=0; size=sizeof(outputMuted); mute.mScope=kAudioDevicePropertyScopeOutput;
    AudioObjectGetPropertyData(output,&mute,0,NULL,&size,&outputMuted);
    return @{@"outputs":audioDevices(NO),@"inputs":audioDevices(YES),@"output":@(output),@"input":@(input),@"volume":@(MAX(0,MIN(1,value))),@"readable":@(readable),@"writable":@(readable && writable),@"input_muted":@(muted!=0),@"mute_writable":@(muteReadable && muteWritable),@"muted":@(outputMuted!=0)};
}
- (void)updateAudioControls:(NSDictionary *)state {
    self.volumeSlider.doubleValue=[state[@"volume"] doubleValue]; self.volumeSlider.enabled=[state[@"writable"] boolValue];
    self.volumePercent.stringValue=![state[@"readable"] boolValue] ? @"—" : [state[@"muted"] boolValue] ? @"Muted" : [NSString stringWithFormat:@"%.0f%%",[state[@"volume"] doubleValue]*100];
    double value=[state[@"volume"] doubleValue];
    NSString *icon=[state[@"muted"] boolValue] || value==0 ? @"speaker.slash.fill" : value<0.34 ? @"speaker.wave.1.fill" : value<0.67 ? @"speaker.wave.2.fill" : @"speaker.wave.3.fill";
    self.volumeIcon.image=[NSImage imageWithSystemSymbolName:icon accessibilityDescription:nil];
    self.microphoneMute.state=[state[@"input_muted"] boolValue]; self.microphoneMute.enabled=[state[@"mute_writable"] boolValue];
    self.volumeHint.hidden=self.volumeSlider.enabled;
}
- (void)refreshAudio {
    NSDictionary *state=[self readAudio];
    for (NSString *key in @[@"outputs",@"inputs",@"output",@"input",@"writable"]) if (![state[key] isEqual:self.audioState[key]]) { [self render]; return; }
    self.audioState=state; [self updateAudioControls:state];
}
- (void)renderAudio {
    self.audioState=[self readAudio];
    NSStackView *header=panelRow(); NSTextField *title=[NSTextField labelWithString:@"Sound"]; title.font=[NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
    [header addArrangedSubview:title]; [header addArrangedSubview:[NSView new]];
    self.volumePercent=[NSTextField labelWithString:@"100%"]; self.volumePercent.font=[NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular]; self.volumePercent.textColor=NSColor.secondaryLabelColor; self.volumePercent.alignment=NSTextAlignmentRight; self.volumePercent.accessibilityLabel=@"Output volume level";
    [header addArrangedSubview:self.volumePercent]; [self add:header];
    NSStackView *volume=panelRow(); self.volumeIcon=[NSImageView new]; [self.volumeIcon.widthAnchor constraintEqualToConstant:20].active=YES; [self.volumeIcon.heightAnchor constraintEqualToConstant:20].active=YES;
    [volume addArrangedSubview:self.volumeIcon];
    self.volumeSlider=[NSSlider sliderWithValue:0 minValue:0 maxValue:1 target:self action:@selector(volumeChanged:)]; self.volumeSlider.continuous=YES; self.volumeSlider.accessibilityLabel=@"Output volume";
    [self.volumeSlider.widthAnchor constraintEqualToConstant:288].active=YES; [volume addArrangedSubview:self.volumeSlider]; [self add:volume];
    self.volumeHint=text(@"Use this device’s volume controls."); self.volumeHint.font=[NSFont systemFontOfSize:11]; self.volumeHint.textColor=NSColor.secondaryLabelColor; [self add:self.volumeHint];
    for (NSUInteger input=0;input<2;input++) {
        NSBox *divider=[NSBox new]; divider.boxType=NSBoxSeparator; [divider.widthAnchor constraintEqualToConstant:318].active=YES; [self add:divider];
        NSStackView *heading=panelRow(); NSTextField *caption=[NSTextField labelWithString:input ? @"Input" : @"Output"]; caption.font=[NSFont systemFontOfSize:12 weight:NSFontWeightSemibold]; caption.textColor=NSColor.secondaryLabelColor; [heading addArrangedSubview:caption];
        if (input) {
            [heading addArrangedSubview:[NSView new]];
            self.microphoneMute=[NSButton checkboxWithTitle:@"Mute" target:self action:@selector(muteInput:)]; self.microphoneMute.controlSize=NSControlSizeSmall; self.microphoneMute.accessibilityLabel=@"Mute microphone"; self.microphoneMute.toolTip=@"Mute this microphone when hardware mute is supported."; [heading addArrangedSubview:self.microphoneMute];
        }
        [self add:heading];
        NSArray *devices=self.audioState[input ? @"inputs" : @"outputs"];
        NSStackView *list=[NSStackView new]; list.orientation=NSUserInterfaceLayoutOrientationVertical; list.spacing=4; [list.widthAnchor constraintEqualToConstant:318].active=YES;
        for (NSDictionary *device in devices) {
            BBAudioDeviceButton *button=[BBAudioDeviceButton buttonWithTitle:device[@"name"] target:self action:@selector(audioDeviceChanged:)]; button.deviceID=[device[@"id"] unsignedIntValue]; button.tag=input; button.bordered=NO; button.focusRingType=NSFocusRingTypeExterior;
            button.state=[device[@"id"] isEqual:self.audioState[input ? @"input" : @"output"]] ? NSControlStateValueOn : NSControlStateValueOff;
            button.accessibilityLabel=[NSString stringWithFormat:@"%@ device: %@",input ? @"Input" : @"Output",button.title]; button.accessibilityValue=button.state ? @"Selected" : @"Not selected"; button.toolTip=button.title;
            [button.widthAnchor constraintEqualToConstant:318].active=YES; [button.heightAnchor constraintEqualToConstant:40].active=YES; [list addArrangedSubview:button];
        }
        if (devices.count) [self add:list]; else [self message:input ? @"No input devices" : @"No output devices"];
    }
    [self updateAudioControls:self.audioState];
}
- (void)awake:(NSButton *)sender {
    if (self.assertion) { IOPMAssertionRelease(self.assertion); self.assertion=0; }
    self.awakeEnd=0;
    if (sender.tag) {
        IOReturn status=IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep,kIOPMAssertionLevelOn,CFSTR("Barbar Keep Awake"),&_assertion);
        if (status != kIOReturnSuccess) self.assertion=0;
        if (self.assertion && sender.tag>0) self.awakeEnd=NSDate.date.timeIntervalSince1970+sender.tag*60;
    }
    [self render];
}
- (void)timerAction:(NSButton *)sender {
    if (sender.tag>0) { self.timerTotal=sender.tag*60; self.timerEnd=NSDate.date.timeIntervalSince1970+self.timerTotal; self.timerRemaining=0; self.timerDone=NO; }
    else if (sender.tag==-1) {
        if (self.timerEnd) { self.timerRemaining=MAX(0,self.timerEnd-NSDate.date.timeIntervalSince1970); self.timerEnd=0; }
        else if (self.timerRemaining) { self.timerEnd=NSDate.date.timeIntervalSince1970+self.timerRemaining; self.timerRemaining=0; }
    } else { self.timerEnd=0; self.timerRemaining=0; self.timerDone=NO; }
    [NSUserDefaults.standardUserDefaults setDouble:self.timerEnd forKey:[self timerKey:@"TimerDeadline"]];
    [NSUserDefaults.standardUserDefaults setDouble:self.timerTotal forKey:[self timerKey:@"TimerDuration"]];
    [NSUserDefaults.standardUserDefaults setDouble:self.timerRemaining forKey:[self timerKey:@"TimerPausedRemaining"]];
    [self render];
}
- (void)sampleNetwork {
    NSTimeInterval now=NSProcessInfo.processInfo.systemUptime; if (now-self.networkTime<0.8) return;
    SCDynamicStoreRef store=SCDynamicStoreCreate(NULL,CFSTR("Barbar traffic"),NULL,NULL);
    NSDictionary *route=store ? CFBridgingRelease(SCDynamicStoreCopyValue(store,CFSTR("State:/Network/Global/IPv4"))) : nil;
    if (!route && store) route=CFBridgingRelease(SCDynamicStoreCopyValue(store,CFSTR("State:/Network/Global/IPv6")));
    if (store) CFRelease(store);
    NSString *interface=route[@"PrimaryInterface"] ?: @"";
    uint64_t received=0,sent=0; struct ifaddrs *list=NULL;
    if (getifaddrs(&list)==0) {
        for (struct ifaddrs *it=list;it;it=it->ifa_next) if (it->ifa_addr && it->ifa_addr->sa_family==AF_LINK && it->ifa_data && [interface isEqualToString:[NSString stringWithUTF8String:it->ifa_name]]) {
            struct if_data *data=it->ifa_data; received+=data->ifi_ibytes; sent+=data->ifi_obytes;
        }
        freeifaddrs(list);
    }
    BOOL continuous=[interface isEqual:self.networkInterface] && self.networkTime>0 && now>self.networkTime && received>=self.received && sent>=self.sent;
    self.download=continuous ? (received-self.received)/(now-self.networkTime) : 0;
    self.upload=continuous ? (sent-self.sent)/(now-self.networkTime) : 0;
    self.networkInterface=interface; self.received=received; self.sent=sent; self.networkTime=now;
    [self.history addObject:@(self.download+self.upload)]; if (self.history.count>60) [self.history removeObjectAtIndex:0];
}
- (void)fetch:(NSString *)url completion:(void (^)(NSDictionary *,NSString *))completion {
    NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]]; request.timeoutInterval=10;
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data,NSURLResponse *response,NSError *error) {
        NSDictionary *json=nil;
        if (!error && [(NSHTTPURLResponse *)response statusCode]==200 && data.length<=1024*1024) {
            id value=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]; if ([value isKindOfClass:NSDictionary.class]) json=value;
        }
        dispatch_async(dispatch_get_main_queue(),^{ completion(json,json ? nil : @"Weather unavailable. Check your connection and city."); });
    }] resume];
}
- (void)useLocation:(id)sender {
    if (!self.locationManager) { self.locationManager=[CLLocationManager new]; self.locationManager.delegate=self; self.locationManager.desiredAccuracy=kCLLocationAccuracyKilometer; }
    if (self.locationManager.authorizationStatus==kCLAuthorizationStatusNotDetermined) [self.locationManager requestWhenInUseAuthorization];
    else if (self.locationManager.authorizationStatus==kCLAuthorizationStatusAuthorized || self.locationManager.authorizationStatus==kCLAuthorizationStatusAuthorizedAlways) [self.locationManager startUpdatingLocation];
    else { self.locationError=@"Location access is off. Enter a city in Settings → Widgets → Weather, or allow Location in System Settings."; if (self.popover.shown) [self render]; }
}
- (void)locationManagerDidChangeAuthorization:(CLLocationManager *)manager {
    if (manager.authorizationStatus==kCLAuthorizationStatusAuthorized || manager.authorizationStatus==kCLAuthorizationStatusAuthorizedAlways) [manager startUpdatingLocation];
}
- (void)locationManager:(CLLocationManager *)manager didUpdateLocations:(NSArray<CLLocation *> *)locations {
    CLLocation *location=locations.lastObject; if (!location || location.horizontalAccuracy<0) return;
    self.location=location; self.locationError=nil; [manager stopUpdatingLocation]; self.weatherFetched=0; [self weatherRefresh];
}
- (void)locationManager:(CLLocationManager *)manager didFailWithError:(NSError *)error {
    [manager stopUpdatingLocation]; self.locationError=@"Location could not be detected. Enter a city in Settings → Widgets → Weather.";
    if (self.popover.shown) [self render];
}
- (void)forecastForLatitude:(NSNumber *)latitude longitude:(NSNumber *)longitude place:(NSString *)place city:(NSString *)city {
    NSString *url=[NSString stringWithFormat:@"https://api.open-meteo.com/v1/forecast?latitude=%.2f&longitude=%.2f&current=temperature_2m,weather_code&hourly=temperature_2m,weather_code&forecast_days=2&timezone=auto",latitude.doubleValue,longitude.doubleValue];
    [self fetch:url completion:^(NSDictionary *forecast,NSString *failure) {
        self.fetchingWeather=NO;
        if ([city isEqual:self.weatherCity]) {
            if ([forecast[@"current"] isKindOfClass:NSDictionary.class] && [forecast[@"current"][@"temperature_2m"] isKindOfClass:NSNumber.class] && [forecast[@"hourly"] isKindOfClass:NSDictionary.class]) {
                NSMutableDictionary *result=[forecast mutableCopy]; result[@"place"]=place; self.weather=result;
            } else failure=failure ?: @"Weather data is unavailable.";
            self.weatherError=failure; self.weatherFetched=NSDate.date.timeIntervalSince1970-(failure ? 840 : 0);
        }
        if (self.popover.shown) [self render];
    }];
}
- (void)weatherRefresh {
    NSString *city=[self.options[@"city"] isKindOfClass:NSString.class] ? self.options[@"city"] : @"";
    if (![city isEqual:self.weatherCity]) { self.weather=nil; self.weatherFetched=0; self.weatherCity=city; }
    if (self.fetchingWeather || NSDate.date.timeIntervalSince1970-self.weatherFetched<900) return;
    if (!city.length && !self.location) {
        if (!self.locationManager) { self.locationManager=[CLLocationManager new]; self.locationManager.delegate=self; self.locationManager.desiredAccuracy=kCLLocationAccuracyKilometer;
            if (self.locationManager.authorizationStatus==kCLAuthorizationStatusAuthorized || self.locationManager.authorizationStatus==kCLAuthorizationStatusAuthorizedAlways) [self.locationManager startUpdatingLocation];
        }
        return;
    }
    self.fetchingWeather=YES; self.weatherError=nil;
    if (!city.length) { [self forecastForLatitude:@(self.location.coordinate.latitude) longitude:@(self.location.coordinate.longitude) place:@"Current location" city:city]; return; }
    NSURLComponents *url=[NSURLComponents componentsWithString:@"https://geocoding-api.open-meteo.com/v1/search"];
    url.queryItems=@[[NSURLQueryItem queryItemWithName:@"name" value:city],[NSURLQueryItem queryItemWithName:@"count" value:@"1"],[NSURLQueryItem queryItemWithName:@"language" value:@"en"],[NSURLQueryItem queryItemWithName:@"format" value:@"json"]];
    [self fetch:url.URL.absoluteString completion:^(NSDictionary *geo,NSString *error) {
        NSDictionary *place=[geo[@"results"] isKindOfClass:NSArray.class] ? [geo[@"results"] firstObject] : nil;
        if (![place isKindOfClass:NSDictionary.class] || ![place[@"latitude"] isKindOfClass:NSNumber.class] || ![place[@"longitude"] isKindOfClass:NSNumber.class]) {
            self.fetchingWeather=NO; self.weatherError=error ?: @"City not found. Edit Location in Settings → Widgets → Weather."; self.weatherFetched=NSDate.date.timeIntervalSince1970-840;
            if (self.popover.shown) [self render]; return;
        }
        [self forecastForLatitude:place[@"latitude"] longitude:place[@"longitude"] place:[NSString stringWithFormat:@"%@, %@",place[@"name"] ?: city,place[@"country"] ?: @""] city:city];
    }];
}
- (NSArray *)clocks {
    NSString *zones=[self.options[@"zones"] isKindOfClass:NSString.class] ? self.options[@"zones"] : @"";
    if (!zones.length) return @[];
    NSMutableArray *rows=[NSMutableArray new];
    for (NSString *part in [zones componentsSeparatedByString:@","]) {
        NSArray *pair=[part componentsSeparatedByString:@"="];
        NSString *identifier=[pair.lastObject stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSTimeZone *zone=[NSTimeZone timeZoneWithName:identifier];
        NSString *name=pair.count>1 ? pair.firstObject : [identifier.lastPathComponent stringByReplacingOccurrencesOfString:@"_" withString:@" "];
        if (!zone) { [rows addObject:@{@"name":name,@"time":@"Unknown time zone"}]; continue; }
        NSDateFormatter *format=[NSDateFormatter new]; format.timeZone=zone; format.dateFormat=@"EEE HH:mm";
        [rows addObject:@{@"name":name,@"time":[format stringFromDate:NSDate.date]}];
    }
    return rows;
}
- (NSString *)degrees:(NSNumber *)value {
    if (!value) return @"Unavailable";
    BOOL fahrenheit=[self.options[@"fahrenheit"] boolValue];
    return [NSString stringWithFormat:@"%.0f°%@",fahrenheit ? value.doubleValue*9/5+32 : value.doubleValue,fahrenheit ? @"F" : @"C"];
}
- (void)refreshFans {
    NSDictionary *state=bb_thermal_read(), *control=bb_fan_control_state();
    NSArray *fans=state[@"fans"];
    if (fans.count!=self.fanLabels.count) { [self render]; return; }
    BOOL pending=[control[@"pending"] boolValue];
    self.fanMode.enabled=!pending;
    for (NSDictionary *fan in fans) {
        NSNumber *key=fan[@"id"];
        NSString *mode=[fan[@"mode"] intValue]==1 ? @"Manual" : fan[@"mode"] ? @"Automatic" : @"Unknown mode";
        self.fanLabels[key].stringValue=[NSString stringWithFormat:@"%@ · %@ · %@",fan[@"name"],fan[@"rpm"] ? [NSString stringWithFormat:@"%.0f RPM",[fan[@"rpm"] doubleValue]] : @"Unavailable",mode];
        BOOL enabled=self.editingFans && [fan[@"controllable"] boolValue] && state[@"temperature"] && !pending;
        self.fanSliders[key].enabled=enabled; self.fanApplyButtons[key].enabled=enabled;
    }
    self.fanMessage.stringValue=pending ? @"Approve the macOS administrator prompt to apply this speed…" : [control[@"error"] length] ? control[@"error"] : @"Manual speeds last until you choose Automatic, remove this widget, sleep, or quit Barbar. Cooling returns to automatic if CPU sensors become unavailable or a core reaches 90°C.";
}
- (void)fanModeChanged:(NSSegmentedControl *)sender {
    self.editingFans=sender.selectedSegment==1;
    if (!self.editingFans) bb_fans_automatic(^(NSString *error) { [self refreshFans]; });
    [self refreshFans];
}
- (void)fanSliderChanged:(NSSlider *)sender {
    self.fanApplyButtons[@(sender.tag)].title=[NSString stringWithFormat:@"Set %.0f RPM",round(sender.doubleValue/50)*50];
}
- (void)applyFan:(NSButton *)sender {
    NSSlider *slider=self.fanSliders[@(sender.tag)];
    double target=MAX(slider.minValue,MIN(slider.maxValue,round(slider.doubleValue/50)*50));
    bb_fan_set(sender.tag,target,^(NSString *error) { [self refreshFans]; });
    [self refreshFans];
}
- (NSDictionary *)statusValue {
    if ([self.kind isEqual:@"temperature"]) {
        NSDictionary *state=bb_thermal_read();
        return @{@"label":state[@"temperature"] ? [self degrees:state[@"temperature"]] : [state[@"loading"] boolValue] ? @"…" : @"Unavailable"};
    }
    if ([self.kind isEqual:@"network"]) { [self sampleNetwork]; return @{@"label":[NSString stringWithFormat:@"↓ %@  ↑ %@",rate(self.download),rate(self.upload)]}; }
    if ([self.kind isEqual:@"awake"]) return @{@"label":self.assertion ? (self.awakeEnd ? duration(self.awakeEnd-NSDate.date.timeIntervalSince1970) : @"Awake") : @"",@"icon":self.assertion ? @"symbol:cup.and.saucer.fill" : @"symbol:cup.and.saucer"};
    if ([self.kind isEqual:@"timer"]) return @{@"label":self.timerEnd ? duration(self.timerEnd-NSDate.date.timeIntervalSince1970) : self.timerRemaining ? [duration(self.timerRemaining) stringByAppendingString:@" Paused"] : self.timerDone ? @"Done" : @"",@"value":@(self.timerTotal>0 ? MAX(0,MIN(1,1-(self.timerEnd ? self.timerEnd-NSDate.date.timeIntervalSince1970 : self.timerRemaining)/self.timerTotal)) : 0)};
    if ([self.kind isEqual:@"weather"]) {
        [self weatherRefresh]; NSNumber *temperature=self.weather[@"current"][@"temperature_2m"];
        id rawCode=self.weather[@"current"][@"weather_code"]; NSInteger code=[rawCode isKindOfClass:NSNumber.class] ? [rawCode integerValue] : 3;
        NSString *icon=code==0 ? @"sun.max" : code<=3 ? @"cloud.sun" : code<=48 ? @"cloud.fog" : code>=95 ? @"cloud.bolt.rain" : code>=71 && code<=77 ? @"cloud.snow" : @"cloud.rain";
        double degrees=temperature.doubleValue; BOOL fahrenheit=[self.options[@"fahrenheit"] boolValue]; if (fahrenheit) degrees=degrees*9/5+32;
        return @{@"label":temperature ? [NSString stringWithFormat:@"%.0f°%@%@",degrees,fahrenheit ? @"F" : @"C",self.weatherError ? @" !" : @""] : self.weatherError ? @"Unavailable" : (self.weatherCity.length || self.location) ? @"Loading…" : @"Set location",@"icon":[@"symbol:" stringByAppendingString:icon]};
    }
    if ([self.kind isEqual:@"world_clocks"]) {
        NSArray *clocks=[self clocks]; NSDictionary *first=clocks.firstObject;
        return @{@"label":[self.options[@"show_time"] boolValue] && first ? [NSString stringWithFormat:@"%@ %@",first[@"name"],first[@"time"]] : @""};
    }
    return @{};
}
- (void)renderCalendarEvents:(NSArray<EKEvent *> *)events {
    NSCalendar *calendar=[self dateCalendar]; NSDate *previousDay=nil; NSUInteger count=0;
    NSDateFormatter *format=[NSDateFormatter new]; format.calendar=calendar; format.timeZone=calendar.timeZone; [format setLocalizedDateFormatFromTemplate:@"jm"];
    NSDateFormatter *dayFormat=[NSDateFormatter new]; dayFormat.calendar=calendar; dayFormat.timeZone=calendar.timeZone; [dayFormat setLocalizedDateFormatFromTemplate:@"EEEE MMM d"];
    for (EKEvent *event in events) {
        NSDate *day=[calendar startOfDayForDate:event.startDate];
        if (![day isEqualToDate:previousDay]) {
            if (previousDay) [self.body setCustomSpacing:18 afterView:self.body.arrangedSubviews.lastObject];
            NSTextField *heading=text([dayFormat stringFromDate:day]); heading.font=[NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
            [self add:heading]; [self.body setCustomSpacing:6 afterView:heading]; previousDay=day;
        }
        NSStackView *row=panelRow(); row.alignment=NSLayoutAttributeFirstBaseline;
        NSTextField *time=[NSTextField wrappingLabelWithString:event.allDay ? @"All day" : [format stringFromDate:event.startDate]]; time.font=[NSFont systemFontOfSize:11]; time.textColor=NSColor.secondaryLabelColor; [time.widthAnchor constraintEqualToConstant:76].active=YES;
        NSTextField *title=[NSTextField wrappingLabelWithString:event.title ?: @"Untitled"]; title.font=[NSFont systemFontOfSize:13]; [title.widthAnchor constraintEqualToConstant:232].active=YES;
        [row addArrangedSubview:time]; [row addArrangedSubview:title]; [self add:row];
        NSURL *url=event.URL;
        if (!url) {
            NSDataDetector *detector=[NSDataDetector dataDetectorWithTypes:NSTextCheckingTypeLink error:nil]; NSString *notes=[NSString stringWithFormat:@"%@ %@",event.location ?: @"",event.notes ?: @""];
            url=[detector firstMatchInString:notes options:0 range:NSMakeRange(0,notes.length)].URL;
        }
        if ([@[@"http",@"https"] containsObject:url.scheme.lowercaseString]) { NSButton *join=[self button:@"Open meeting link" action:@selector(openURL:) tag:0]; join.identifier=url.absoluteString; [self add:join]; }
        if (++count==5) break;
    }
    if (!count) [self message:@"No events in the next 7 days."];
}
- (void)renderCalendarGrid {
    NSCalendar *calendar=[self dateCalendar];
    if (!self.selectedDate) self.selectedDate=NSDate.date;
    if (!self.visibleMonth) self.visibleMonth=self.selectedDate;
    NSDate *month=nil;
    [calendar rangeOfUnit:NSCalendarUnitMonth startDate:&month interval:NULL forDate:self.visibleMonth];
    NSDateFormatter *formatter=[NSDateFormatter new]; formatter.calendar=calendar; formatter.timeZone=calendar.timeZone;
    [formatter setLocalizedDateFormatFromTemplate:@"MMMM y"];
    NSStackView *header=panelRow(); header.spacing=6;
    NSTextField *title=[NSTextField labelWithString:[formatter stringFromDate:month]]; title.font=[NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
    [header addArrangedSubview:title]; [header addArrangedSubview:[NSView new]];
    NSButton *today=[self button:@"Today" action:@selector(calendarToday:) tag:0]; today.bordered=NO; today.font=[NSFont systemFontOfSize:12]; [header addArrangedSubview:today];
    for (NSNumber *step in @[@-1,@1]) {
        NSButton *button=[NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:step.integerValue<0 ? @"chevron.left" : @"chevron.right" accessibilityDescription:nil] target:self action:@selector(calendarMonth:)];
        button.tag=step.integerValue; button.bordered=NO; button.accessibilityLabel=step.integerValue<0 ? @"Previous month" : @"Next month";
        [button.widthAnchor constraintEqualToConstant:24].active=YES; [button.heightAnchor constraintEqualToConstant:26].active=YES; [header addArrangedSubview:button];
    }
    [self add:header];
    NSStackView *grid=[NSStackView new]; grid.orientation=NSUserInterfaceLayoutOrientationVertical; grid.spacing=4;
    NSArray *symbols=formatter.shortStandaloneWeekdaySymbols;
    NSStackView *weekdays=panelRow(); weekdays.spacing=4;
    for (NSUInteger column=0;column<7;column++) {
        NSTextField *label=[NSTextField labelWithString:symbols[(calendar.firstWeekday-1+column)%7]]; label.font=[NSFont systemFontOfSize:10 weight:NSFontWeightMedium]; label.textColor=NSColor.secondaryLabelColor; label.alignment=NSTextAlignmentCenter;
        [label.widthAnchor constraintEqualToConstant:42].active=YES; [label.heightAnchor constraintEqualToConstant:18].active=YES; [weekdays addArrangedSubview:label];
    }
    [grid addArrangedSubview:weekdays]; self.dayButtons=[NSMutableArray new];
    NSInteger offset=([calendar component:NSCalendarUnitWeekday fromDate:month]-(NSInteger)calendar.firstWeekday+7)%7;
    NSDate *start=[calendar dateByAddingUnit:NSCalendarUnitDay value:-offset toDate:month options:0];
    NSDateFormatter *accessible=[NSDateFormatter new]; accessible.calendar=calendar; accessible.timeZone=calendar.timeZone; accessible.dateStyle=NSDateFormatterFullStyle;
    for (NSUInteger week=0;week<6;week++) {
        NSStackView *row=panelRow(); row.spacing=4;
        for (NSUInteger column=0;column<7;column++) {
            NSDate *date=[calendar dateByAddingUnit:NSCalendarUnitDay value:week*7+column toDate:start options:0];
            BBCalendarDayButton *button=[BBCalendarDayButton buttonWithTitle:[NSString stringWithFormat:@"%ld",[calendar component:NSCalendarUnitDay fromDate:date]] target:self action:@selector(selectCalendarDate:)];
            button.date=date; button.bordered=NO; button.focusRingType=NSFocusRingTypeExterior;
            button.today=[calendar isDateInToday:date]; button.outsideMonth=![calendar isDate:date equalToDate:month toUnitGranularity:NSCalendarUnitMonth];
            button.state=[calendar isDate:date inSameDayAsDate:self.selectedDate] ? NSControlStateValueOn : NSControlStateValueOff;
            button.accessibilityLabel=[NSString stringWithFormat:@"%@%@",[accessible stringFromDate:date],button.today ? @", today" : @""]; button.accessibilityValue=button.state ? @"Selected" : @"Not selected";
            [button.widthAnchor constraintEqualToConstant:42].active=YES; [button.heightAnchor constraintEqualToConstant:32].active=YES; [row addArrangedSubview:button]; [self.dayButtons addObject:button];
        }
        [grid addArrangedSubview:row];
    }
    [self add:grid];
    NSBox *divider=[NSBox new]; divider.boxType=NSBoxSeparator; [divider.widthAnchor constraintEqualToConstant:318].active=YES; [self add:divider];
    [formatter setLocalizedDateFormatFromTemplate:@"EEE MMM d"];
    NSTextField *agenda=text([calendar isDateInToday:self.selectedDate] ? @"Upcoming" : [@"From " stringByAppendingString:[formatter stringFromDate:self.selectedDate]]);
    agenda.font=[NSFont systemFontOfSize:12 weight:NSFontWeightSemibold]; agenda.textColor=NSColor.secondaryLabelColor; [self add:agenda];
}
- (void)render {
    self.liveLabel=nil; self.graph=nil; self.progress=nil; self.clockLabels=[NSMutableArray new];
    self.body=[NSStackView new]; self.body.orientation=NSUserInterfaceLayoutOrientationVertical; self.body.alignment=NSLayoutAttributeLeading; self.body.spacing=10;
    self.body.edgeInsets=NSEdgeInsetsMake(16,16,16,16);
    [self.body.widthAnchor constraintEqualToConstant:350].active=YES;
    NSDictionary *titles=@{@"calendar":@"Calendar",@"volume":@"Sound",@"network":@"Network Traffic",@"awake":@"Keep Awake",@"timer":@"Timer",@"weather":@"Weather",@"world_clocks":@"World Clocks",@"temperature":@"CPU Temperature & Fans"};
    if (![@[@"volume",@"calendar"] containsObject:self.kind]) { NSTextField *heading=text(titles[self.kind]); heading.font=[NSFont systemFontOfSize:17 weight:NSFontWeightSemibold]; [self add:heading]; }
    if ([self.kind isEqual:@"calendar"]) {
        [self renderCalendarGrid];
        EKAuthorizationStatus access=[EKEventStore authorizationStatusForEntityType:EKEntityTypeEvent];
        if (access==EKAuthorizationStatusNotDetermined) { [self message:@"See your upcoming events here."]; [self add:[self button:@"Connect Calendar…" action:@selector(requestCalendar:) tag:0]]; }
        else if (access!=EKAuthorizationStatusAuthorized) [self message:@"Calendar access is off in System Settings → Privacy & Security."];
        else {
            [self renderCalendarEvents:[self events]];
        }
        NSButton *open=[self button:@"Open Calendar" action:@selector(openCalendar:) tag:0]; open.bordered=NO; [self add:open];
    } else if ([self.kind isEqual:@"volume"]) {
        [self renderAudio];
    } else if ([self.kind isEqual:@"network"]) {
        [self sampleNetwork]; [self message:self.networkInterface.length ? self.networkInterface : @"No active connection"];
        self.liveLabel=text([NSString stringWithFormat:@"Download %@\nUpload %@",rate(self.download),rate(self.upload)]); [self add:self.liveLabel];
        BBTrafficGraph *graph=[[BBTrafficGraph alloc] initWithFrame:NSMakeRect(0,0,318,70)]; self.graph=graph; graph.values=self.history.copy; [graph.widthAnchor constraintEqualToConstant:318].active=YES; [graph.heightAnchor constraintEqualToConstant:70].active=YES; graph.accessibilityLabel=@"Recent network traffic"; [self add:graph];
    } else if ([self.kind isEqual:@"awake"]) {
        self.liveLabel=text(self.assertion ? [@"Keeping awake: " stringByAppendingString:[self statusValue][@"label"]] : @"Allowing normal sleep"); [self add:self.liveLabel];
        [self message:@"The display can still sleep. Closing the lid may put the Mac to sleep."];
        for (NSArray *choice in @[@[@"30 minutes",@30],@[@"1 hour",@60],@[@"Until turned off",@-1],@[@"Allow sleep",@0]]) [self add:[self button:choice[0] action:@selector(awake:) tag:[choice[1] integerValue]]];
    } else if ([self.kind isEqual:@"timer"]) {
        self.liveLabel=text([self statusValue][@"label"]); [self add:self.liveLabel];
        if (self.timerEnd || self.timerRemaining) {
            NSProgressIndicator *progress=[NSProgressIndicator new]; self.progress=progress; progress.indeterminate=NO; progress.minValue=0; progress.maxValue=1; progress.doubleValue=[[self statusValue][@"value"] doubleValue]; [progress.widthAnchor constraintEqualToConstant:318].active=YES; [self add:progress];
            [self add:[self button:self.timerEnd ? @"Pause" : @"Resume" action:@selector(timerAction:) tag:-1]];
            [self add:[self button:@"Cancel" action:@selector(timerAction:) tag:0]];
        } else {
            for (NSArray *choice in @[@[@"5 minutes",@5],@[@"10 minutes",@10],@[@"15 minutes",@15],@[@"Focus · 25 minutes",@25],@[@"Break · 5 minutes",@5]]) [self add:[self button:choice[0] action:@selector(timerAction:) tag:[choice[1] integerValue]]];
        }
    } else if ([self.kind isEqual:@"weather"]) {
        [self weatherRefresh]; [self message:self.weather[@"place"] ?: @"Use your current location or enter a city in Settings → Widgets → Weather."];
        if (![self.options[@"city"] length]) [self add:[self button:@"Use Current Location…" action:@selector(useLocation:) tag:0]];
        if (self.locationError) [self message:self.locationError];
        [self message:@"Forecasts use Open-Meteo. Only the city or approximate coordinates are sent."];
        [self message:[self statusValue][@"label"]]; if (self.weatherError) [self message:self.weatherError];
        NSArray *times=self.weather[@"hourly"][@"time"], *temperatures=self.weather[@"hourly"][@"temperature_2m"];
        if (![times isKindOfClass:NSArray.class]) times=@[]; if (![temperatures isKindOfClass:NSArray.class]) temperatures=@[];
        NSString *now=[self.weather[@"current"][@"time"] isKindOfClass:NSString.class] ? self.weather[@"current"][@"time"] : @""; NSUInteger shown=0;
        for (NSUInteger i=0;i<MIN(times.count,temperatures.count);i++) {
            if (![times[i] isKindOfClass:NSString.class] || ![temperatures[i] isKindOfClass:NSNumber.class] || [times[i] compare:now ?: @""]==NSOrderedAscending) continue;
            double degrees=[temperatures[i] doubleValue]; if ([self.options[@"fahrenheit"] boolValue]) degrees=degrees*9/5+32;
            [self message:[NSString stringWithFormat:@"%@   %.0f°",[times[i] componentsSeparatedByString:@"T"].lastObject,degrees]]; if (++shown==6) break;
        }
        [self add:[self button:@"Configure Weather…" action:@selector(configure:) tag:0]];
        NSButton *credit=[self button:@"Weather by Open-Meteo" action:@selector(openURL:) tag:0]; credit.identifier=@"https://open-meteo.com/"; [self add:credit];
    } else if ([self.kind isEqual:@"temperature"]) {
        NSDictionary *state=bb_thermal_read(), *control=bb_fan_control_state();
        self.liveLabel=text([self statusValue][@"label"]); self.liveLabel.font=[NSFont monospacedDigitSystemFontOfSize:28 weight:NSFontWeightMedium]; [self add:self.liveLabel];
        [self message:@"Average of available CPU core/die sensors."];
        self.fanLabels=[NSMutableDictionary new]; self.fanSliders=[NSMutableDictionary new]; self.fanApplyButtons=[NSMutableDictionary new];
        if (![state[@"fans"] count]) [self message:[state[@"loading"] boolValue] ? @"Reading fan sensors…" : [state[@"available"] boolValue] ? @"No supported fans were detected on this Mac." : state[@"error"] ?: @"Fan sensors are unavailable."];
        else {
            if ([control[@"connected"] boolValue]) self.editingFans=YES;
            self.fanMode=[NSSegmentedControl segmentedControlWithLabels:@[@"Automatic",@"Manual"] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(fanModeChanged:)];
            self.fanMode.selectedSegment=self.editingFans ? 1 : 0; [self add:self.fanMode];
            [self message:@"Automatic leaves cooling to macOS. Choose Manual and set a fan's target to request control."];
            for (NSDictionary *fan in state[@"fans"]) {
                NSNumber *key=fan[@"id"]; NSTextField *label=text(@""); self.fanLabels[key]=label; [self add:label];
                if ([fan[@"controllable"] boolValue]) {
                    double minimum=[fan[@"minimum"] doubleValue], maximum=[fan[@"maximum"] doubleValue];
                    NSSlider *slider=[NSSlider sliderWithValue:MAX(minimum,MIN(maximum,[fan[@"rpm"] doubleValue])) minValue:minimum maxValue:maximum target:self action:@selector(fanSliderChanged:)];
                    slider.tag=key.integerValue; slider.continuous=YES; [slider.widthAnchor constraintEqualToConstant:318].active=YES;
                    slider.accessibilityLabel=[fan[@"name"] stringByAppendingString:@" target RPM"];
                    self.fanSliders[key]=slider; [self add:slider];
                    [self message:[NSString stringWithFormat:@"%.0f–%.0f RPM",minimum,maximum]];
                    NSButton *apply=[self button:@"Set speed" action:@selector(applyFan:) tag:key.integerValue]; self.fanApplyButtons[key]=apply;
                    [self fanSliderChanged:slider]; [self add:apply];
                } else [self message:@"Manual control is unavailable for this fan. macOS remains in control."];
            }
        }
        self.fanMessage=text(@""); self.fanMessage.textColor=NSColor.secondaryLabelColor; [self add:self.fanMessage]; [self refreshFans];
    } else if ([self.kind isEqual:@"world_clocks"]) {
        for (NSDictionary *clock in [self clocks]) { NSTextField *label=text([NSString stringWithFormat:@"%@   %@",clock[@"name"],clock[@"time"]]); [self.clockLabels addObject:label]; [self add:label]; }
        [self message:@"Edit named time zones in Settings → Widgets → World Clocks."];
        [self add:[self button:@"Configure World Clocks…" action:@selector(configure:) tag:0]];
    }
    self.status=text(@""); self.status.textColor=NSColor.secondaryLabelColor; self.status.hidden=YES; [self add:self.status];
    [self fitContent];
}
- (void)showStatus:(NSString *)message {
    if ([self.status.stringValue isEqualToString:message]) return;
    self.status.stringValue=message; self.status.hidden=!message.length;
    [self fitContent];
}
- (void)fitContent {
    [self.body layoutSubtreeIfNeeded];
    CGFloat height=MAX(100,self.body.fittingSize.height);
    self.body.frame=NSMakeRect(0,0,350,height);
    CGFloat limit=MIN(600,(self.anchorScreen ?: NSScreen.mainScreen).visibleFrame.size.height-80);
    NSScrollView *scroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(0,0,350,MIN(limit,height))];
    scroll.hasVerticalScroller=YES; scroll.drawsBackground=NO; scroll.documentView=self.body;
    self.view=scroll; self.popover.contentSize=scroll.frame.size;
    [scroll.contentView scrollToPoint:NSMakePoint(0,MAX(0,height-scroll.contentView.bounds.size.height))];
}
@end
static NSMutableDictionary<NSString *,BBUtility *> *utilities;
static BBUtility *utility(NSString *kind,NSDictionary *options) {
    if (![@[@"calendar",@"volume",@"network",@"awake",@"timer",@"weather",@"world_clocks",@"temperature"] containsObject:kind]) return nil;
    if (!utilities) utilities=[NSMutableDictionary new];
    NSString *widget=[options[@"item"] isKindOfClass:NSString.class] ? options[@"item"] : nil;
    NSString *key=[NSString stringWithFormat:@"%@:%@",kind,widget ?: kind];
    BBUtility *view=utilities[key];
    if (!view) { view=[BBUtility new]; view.kind=kind; view.key=key; view.widget=widget; utilities[key]=view;
        if ([kind isEqual:@"timer"]) { view.timerEnd=[NSUserDefaults.standardUserDefaults doubleForKey:[view timerKey:@"TimerDeadline"]]; view.timerTotal=[NSUserDefaults.standardUserDefaults doubleForKey:[view timerKey:@"TimerDuration"]]; view.timerRemaining=[NSUserDefaults.standardUserDefaults doubleForKey:[view timerKey:@"TimerPausedRemaining"]]; } }
    NSMutableDictionary *safe=[NSMutableDictionary new];
    for (NSString *key in @[@"city",@"zones",@"calendar_app",@"item"]) if ([options[key] isKindOfClass:NSString.class]) safe[key]=options[key];
    for (NSString *key in @[@"fahrenheit",@"show_time"]) safe[key]=@([options[key] isKindOfClass:NSNumber.class] && [options[key] boolValue]);
    if ([options[@"display"] isKindOfClass:NSNumber.class]) safe[@"display"]=options[@"display"];
    view.options=safe; return view;
}
NSDictionary *bb_utility_status(NSString *kind,NSDictionary *options) {
    __block NSDictionary *result;
    void (^read)(void)=^{ result=[utility(kind,options) statusValue] ?: @{}; };
    if (NSThread.isMainThread) read(); else dispatch_sync(dispatch_get_main_queue(),read);
    return result;
}
void bb_weather_use_location(NSDictionary *options) {
    [utility(@"weather",options) useLocation:nil];
}
void barbar_show_utility(const char *kind,const char *json) {
    NSString *name=[NSString stringWithUTF8String:kind]; NSData *data=[[NSString stringWithUTF8String:json] dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *options=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    dispatch_async(dispatch_get_main_queue(),^{
        BBUtility *controller=utility(name,options); if (!controller) return;
        if (controller.popover.shown) { [controller.popover close]; return; }
        NSRect rect=NSZeroRect; NSView *anchor=bb_utility_anchor(controller.widget,[controller.options[@"display"] unsignedIntegerValue],&rect);
        if (!anchor) return;
        controller.anchorScreen=anchor.window.screen;
        controller.popover=[BBPopover new]; controller.popover.bar=bb_utility_bar(anchor); controller.popover.owner=controller.widget;
        controller.popover.contentViewController=controller;
        __weak BBUtility *weak=controller; controller.popover.didClose=^{ weak.popover=nil; };
        [controller render];
        [controller.popover showRelativeToRect:rect ofView:anchor];
    });
}

void bb_utilities_apply(NSArray *items) {
    NSSet *names=[NSSet setWithArray:[items valueForKey:@"name"] ?: @[]];
    for (NSString *key in utilities.allKeys.copy) {
        BBUtility *view=utilities[key];
        if (view.widget && ![names containsObject:view.widget]) {
            [view.popover close]; [view.locationManager stopUpdatingLocation];
            if ([view.kind isEqual:@"temperature"]) bb_fans_close();
            if (view.assertion) { IOPMAssertionRelease(view.assertion); view.assertion=0; }
            [view.refresh invalidate]; [utilities removeObjectForKey:key];
        }
    }
}
