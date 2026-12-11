#import <Foundation/Foundation.h>
void bb_emit(NSString *name, NSDictionary *data);
NSNumber *bb_bool(BOOL value);
NSDictionary *bb_wifi_state(void);
void bb_sensors_start(NSArray *detectors);
void bb_sensors_stop(void);
void bb_notifications_apply(NSArray *subscriptions);
void barbar_watch_paths(const char *json);
int barbar_set_volume(double value);
void bb_media_start(void);
void bb_media_stop(void);
void bb_system_start(NSArray *detectors);
void bb_system_stop(void);
NSDictionary *bb_system_permissions(NSString *request);
