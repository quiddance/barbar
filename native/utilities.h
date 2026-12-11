#import <AppKit/AppKit.h>
NSDictionary *bb_utility_status(NSString *kind, NSDictionary *options);
void bb_weather_use_location(NSDictionary *options);
void barbar_show_utility(const char *kind, const char *options);

void bb_utilities_apply(NSArray *items);
NSView *bb_utility_anchor(NSString *item, NSUInteger display, NSRect *rect);
NSDictionary *bb_utility_bar(NSView *anchor);
