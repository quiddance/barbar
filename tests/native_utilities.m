#import "../native/utilities.m"
#include <assert.h>
static int volumeResult;
static double lastVolume;
int barbar_set_volume(double value) { lastVolume=value; return volumeResult; }
void bb_settings_show_plugins(void) {}
void bb_settings_show_widget(NSString *name) {}
NSView *bb_utility_anchor(NSString *item, NSUInteger display, NSRect *rect) { return nil; }
NSDictionary *bb_utility_bar(NSView *anchor) { return @{}; }
static int fanRequests;
static double lastTarget;
NSDictionary *bb_thermal_read(void) { return @{@"available":@YES,@"temperature":@50,@"hottest":@55,@"fans":@[@{@"id":@0,@"name":@"Fan 1",@"rpm":@2000,@"minimum":@1350,@"maximum":@5349,@"mode":@0,@"controllable":@YES}]}; }
NSDictionary *bb_fan_control_state(void) { return @{@"connected":@NO,@"pending":@NO,@"error":@""}; }
void bb_fan_set(NSInteger fan,double rpm,void (^completion)(NSString *)) { fanRequests++; lastTarget=rpm; completion(nil); }
void bb_fans_automatic(void (^completion)(NSString *)) { completion(nil); }
void bb_fans_close(void) {}
@interface AudioCheck : BBUtility
@property NSDictionary *fixture;
@end
@implementation AudioCheck
- (NSDictionary *)readAudio { return self.fixture; }
@end
@interface CalendarCheck : BBUtility
@property NSCalendar *fixtureCalendar;
@end
@implementation CalendarCheck
- (NSCalendar *)dateCalendar { return self.fixtureCalendar; }
@end
static NSDate *calendarDate(NSCalendar *calendar, NSInteger year, NSInteger month, NSInteger day) {
    NSDateComponents *parts=[NSDateComponents new]; parts.year=year; parts.month=month; parts.day=day;
    return [calendar dateFromComponents:parts];
}
static NSColor *buttonBackground(BBPanelButton *button) {
    button.frame=NSMakeRect(0,0,318,40);
    NSImage *canvas=[[NSImage alloc] initWithSize:button.frame.size];
    [canvas lockFocusFlipped:YES]; [NSColor.blackColor setFill]; NSRectFill(button.bounds); [button drawRect:button.bounds]; [canvas unlockFocus];
    NSBitmapImageRep *pixels=[[NSBitmapImageRep alloc] initWithData:canvas.TIFFRepresentation];
    return [[pixels colorAtX:300*pixels.pixelsWide/318 y:20*pixels.pixelsHigh/40] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
}
static NSArray *deviceButtons(NSView *view) {
    NSMutableArray *buttons=[NSMutableArray new];
    if ([view isKindOfClass:BBAudioDeviceButton.class]) [buttons addObject:view];
    for (NSView *child in view.subviews) [buttons addObjectsFromArray:deviceButtons(child)];
    return buttons;
}
int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        AudioCheck *audio=[AudioCheck new]; audio.kind=@"volume";
        NSMutableDictionary *sound=[@{@"outputs":@[@{@"id":@1,@"name":@"Speakers"},@{@"id":@2,@"name":@"Headphones"}],@"inputs":@[@{@"id":@3,@"name":@"Microphone"}],@"output":@1,@"input":@3,@"volume":@0.25,@"readable":@YES,@"writable":@YES,@"muted":@NO,@"input_muted":@NO,@"mute_writable":@YES} mutableCopy];
        audio.fixture=sound.copy; [audio render];
        NSArray *devices=deviceButtons(audio.view); assert(devices.count==3);
        assert([(BBAudioDeviceButton *)devices[0] state]==NSControlStateValueOn && [(BBAudioDeviceButton *)devices[1] state]==NSControlStateValueOff);
        assert([(BBAudioDeviceButton *)devices[2] tag]==1 && [(BBAudioDeviceButton *)devices[2] deviceID]==3);
        BBAudioDeviceButton *quiet=devices[0]; quiet.contentTintColor=NSColor.whiteColor;
        NSColor *selected=buttonBackground(quiet); quiet.state=NSControlStateValueOff;
        NSColor *plain=buttonBackground(quiet); quiet.hovered=YES; NSColor *hover=buttonBackground(quiet);
        assert(fabs(selected.redComponent-plain.redComponent)<0.001 && hover.redComponent>plain.redComponent+0.03);
        assert([audio.volumePercent.stringValue isEqual:@"25%"] && audio.volumeSlider.enabled && audio.volumeHint.hidden);
        CGFloat compactHeight=audio.view.frame.size.height; assert(audio.status.hidden);
        audio.volumeSlider.doubleValue=0.42; [audio volumeChanged:audio.volumeSlider]; assert(lastVolume==0.42 && [audio.volumePercent.stringValue isEqual:@"42%"]);
        volumeResult=-1; audio.volumeSlider.doubleValue=0.8; [audio volumeChanged:audio.volumeSlider];
        assert([audio.volumePercent.stringValue isEqual:@"25%"] && audio.status.stringValue.length);
        assert(!audio.status.hidden && audio.view.frame.size.height>compactHeight);
        volumeResult=0; [audio volumeChanged:audio.volumeSlider];
        assert(audio.status.hidden && fabs(audio.view.frame.size.height-compactHeight)<0.1);
        sound[@"muted"]=@YES; sound[@"input_muted"]=@YES; audio.fixture=sound.copy; [audio refreshAudio];
        assert([audio.volumePercent.stringValue isEqual:@"Muted"] && audio.microphoneMute.state==NSControlStateValueOn);
        sound[@"output"]=@2; sound[@"writable"]=@NO; sound[@"mute_writable"]=@NO; audio.fixture=sound.copy; [audio refreshAudio];
        devices=deviceButtons(audio.view); assert([(BBAudioDeviceButton *)devices[1] state]==NSControlStateValueOn);
        assert(!audio.volumeSlider.enabled && !audio.volumeHint.hidden && !audio.microphoneMute.enabled);
        sound[@"outputs"]=@[]; sound[@"inputs"]=@[]; sound[@"readable"]=@NO; audio.fixture=sound.copy; [audio refreshAudio];
        assert(deviceButtons(audio.view).count==0 && [audio.volumePercent.stringValue isEqual:@"—"]);
        [audio.refresh invalidate];
        puts("Sound UI checks passed: selected device rows, live level/mute, failed changes, external device changes, unsupported controls, disconnected devices");
        CalendarCheck *calendar=[CalendarCheck new]; calendar.kind=@"calendar";
        calendar.fixtureCalendar=[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
        calendar.fixtureCalendar.timeZone=[NSTimeZone timeZoneWithName:@"America/New_York"]; calendar.fixtureCalendar.firstWeekday=2;
        calendar.selectedDate=calendarDate(calendar.fixtureCalendar,2024,2,29); [calendar render];
        assert(calendar.status.hidden);
        [calendar.body layoutSubtreeIfNeeded];
        NSView *calendarFooter=calendar.body.arrangedSubviews[calendar.body.arrangedSubviews.count-2];
        assert(fabs(NSMinY(calendarFooter.frame)-calendar.body.edgeInsets.bottom)<0.1);
        assert(calendar.dayButtons.count==42 && [NSSet setWithArray:[calendar.dayButtons valueForKey:@"date"]].count==42);
        assert([calendar.fixtureCalendar component:NSCalendarUnitWeekday fromDate:calendar.dayButtons.firstObject.date]==2);
        NSUInteger monthDays=0, selectedDays=0;
        for (BBCalendarDayButton *day in calendar.dayButtons) { if (!day.outsideMonth) monthDays++; if (day.state) selectedDays++; }
        assert(monthDays==29 && selectedDays==1);
        NSButton *next=[NSButton new]; next.tag=1; [calendar calendarMonth:next];
        assert([calendar.fixtureCalendar component:NSCalendarUnitMonth fromDate:calendar.visibleMonth]==3);
        next.tag=-1; [calendar calendarMonth:next]; assert([calendar.fixtureCalendar component:NSCalendarUnitMonth fromDate:calendar.visibleMonth]==2);
        BBCalendarDayButton *date=[BBCalendarDayButton new]; date.date=calendarDate(calendar.fixtureCalendar,2024,3,10); date.navigationOffset=1;
        [calendar calendarArrow:date];
        assert([calendar.fixtureCalendar component:NSCalendarUnitDay fromDate:calendar.selectedDate]==11 && [calendar.fixtureCalendar component:NSCalendarUnitHour fromDate:calendar.selectedDate]==0);
        assert([calendar.selectedDate timeIntervalSinceDate:date.date]==23*3600);
        date.date=calendarDate(calendar.fixtureCalendar,2024,12,31); [calendar selectCalendarDate:date]; next.tag=1; [calendar calendarMonth:next];
        assert([calendar.fixtureCalendar component:NSCalendarUnitYear fromDate:calendar.visibleMonth]==2025);
        [calendar calendarToday:nil]; assert([calendar.fixtureCalendar isDateInToday:calendar.selectedDate]);
        EKEventStore *store=[EKEventStore new]; NSMutableArray *agenda=[NSMutableArray new];
        for (NSNumber *hour in @[@0,@23,@24]) {
            EKEvent *event=[EKEvent eventWithEventStore:store]; event.title=@"Fixture event"; event.timeZone=calendar.fixtureCalendar.timeZone;
            event.startDate=[calendarDate(calendar.fixtureCalendar,2024,2,29) dateByAddingTimeInterval:hour.integerValue*3600];
            event.endDate=[event.startDate dateByAddingTimeInterval:3600]; event.allDay=hour.integerValue==0; [agenda addObject:event];
        }
        calendar.body=[NSStackView new]; [calendar renderCalendarEvents:agenda];
        NSArray *rows=calendar.body.arrangedSubviews; assert(rows.count==5);
        NSDateFormatter *heading=[NSDateFormatter new]; heading.calendar=calendar.fixtureCalendar; heading.timeZone=calendar.fixtureCalendar.timeZone; [heading setLocalizedDateFormatFromTemplate:@"EEEE MMM d"];
        assert([[(NSTextField *)rows[0] stringValue] isEqual:[heading stringFromDate:calendarDate(calendar.fixtureCalendar,2024,2,29)]]);
        assert([[(NSTextField *)rows[3] stringValue] isEqual:[heading stringFromDate:calendarDate(calendar.fixtureCalendar,2024,3,1)]]);
        assert([[(NSTextField *)[(NSStackView *)rows[1] arrangedSubviews][0] stringValue] isEqual:@"All day"]);
        assert([(NSStackView *)rows[2] arrangedSubviews].count==2 && [(NSStackView *)rows[4] arrangedSubviews].count==2);
        calendar.body=[NSStackView new]; [calendar renderCalendarEvents:@[]];
        assert(calendar.body.arrangedSubviews.count==1 && [[(NSTextField *)calendar.body.arrangedSubviews[0] stringValue] isEqual:@"No events in the next 7 days."]);
        puts("Calendar agenda checks passed: one heading per local date, midnight/month boundary, all-day label, empty state");
        [calendar.refresh invalidate];
        puts("Quiet panel/calendar checks passed: checkmark-only selection, neutral hover, locale week start, leap day, month/year navigation, DST, keyboard day movement, Today");
        BBUtility *world=utility(@"world_clocks",@{@"item":@"test-clocks",@"zones":@"London=Europe/London,Tokyo=Asia/Tokyo",@"show_time":@YES});
        assert(world.clocks.count==2 && [[world statusValue][@"label"] hasPrefix:@"London"]);
        [world render]; assert([world.view isKindOfClass:NSScrollView.class] && world.clockLabels.count==2);
        BBUtility *invalid=utility(@"weather",@{@"item":@"test-weather",@"city":@7,@"fahrenheit":@[],@"show_time":NSNull.null});
        assert(!invalid.options[@"city"] && ![invalid.options[@"fahrenheit"] boolValue]);
        invalid.weather=@{@"current":@{@"temperature_2m":@18,@"weather_code":NSNull.null,@"time":NSNull.null},@"hourly":@{@"time":NSNull.null,@"temperature_2m":NSNull.null}};
        invalid.weatherCity=@""; invalid.weatherFetched=NSDate.date.timeIntervalSince1970;
        assert([[invalid statusValue][@"label"] isEqual:@"18°C"]); [invalid render];
        BBUtility *other=utility(@"weather",@{@"item":@"test-weather-2",@"city":@"Paris"});
        assert(other!=invalid && [other.options[@"city"] isEqual:@"Paris"]);
        BBUtility *timer=utility(@"timer",@{@"item":@"test-timer"});
        NSButton *start=[NSButton new]; start.tag=5; [timer timerAction:start];
        assert(timer.timerEnd>NSDate.date.timeIntervalSince1970);
        NSButton *pause=[NSButton new]; pause.tag=-1; [timer timerAction:pause];
        assert(timer.timerRemaining>295 && !timer.timerEnd);
        NSTimeInterval remaining=timer.timerRemaining; NSString *key=timer.key;
        [timer.refresh invalidate]; [utilities removeObjectForKey:key];
        BBUtility *restored=utility(@"timer",@{@"item":@"test-timer"});
        assert(fabs(restored.timerRemaining-remaining)<0.01);
        [restored timerAction:pause]; assert(restored.timerEnd>NSDate.date.timeIntervalSince1970);
        NSButton *cancel=[NSButton new]; cancel.tag=0; [restored timerAction:cancel];
        assert(!restored.timerEnd && !restored.timerRemaining);
        BBUtility *thermal=utility(@"temperature",@{@"item":@"test-temperature",@"fahrenheit":@NO});
        [thermal render]; assert([[thermal statusValue][@"label"] isEqual:@"50°C"]);
        assert(thermal.fanMode.selectedSegment==0 && !thermal.fanSliders[@0].enabled && fanRequests==0);
        thermal.fanMode.selectedSegment=1; [thermal fanModeChanged:thermal.fanMode];
        assert(thermal.fanSliders[@0].enabled && fanRequests==0);
        thermal.fanSliders[@0].doubleValue=5349; [thermal applyFan:thermal.fanApplyButtons[@0]];
        assert(fanRequests==1 && lastTarget==5349);
        thermal.options=@{@"fahrenheit":@YES}; assert([[thermal statusValue][@"label"] isEqual:@"122°F"]);
        bb_utilities_apply(@[]); assert(utilities.count==0);
        assert([duration(125) isEqual:@"2:05"]);
        puts("Utility checks passed: named clocks, malformed options/forecast, independent instances, paused timer restoration, cleanup");
    }
    return 0;
}
