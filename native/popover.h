#import <AppKit/AppKit.h>

@interface BBPopover : NSObject
@property NSViewController *contentViewController;
@property (nonatomic) NSSize contentSize;
@property NSDictionary *bar;
@property NSString *owner;
@property BOOL dismissOnMouseExit;
@property (copy) void (^didClose)(void);
@property (readonly) BOOL shown;
@property (readonly) NSPanel *panel;
- (void)showRelativeToRect:(NSRect)rect ofView:(NSView *)view;
- (void)close;
+ (void)hoverWidget:(NSString *)name;
@end
