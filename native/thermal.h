#import <AppKit/AppKit.h>
NSDictionary *bb_thermal_read(void);
NSDictionary *bb_fan_control_state(void);
void bb_fan_set(NSInteger fan, double rpm, void (^completion)(NSString *error));
void bb_fans_automatic(void (^completion)(NSString *error));
void bb_fans_close(void);
int barbar_fan_session(const char *path);
