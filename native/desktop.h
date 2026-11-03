#import <AppKit/AppKit.h>
void bb_desktop_start(NSArray *detectors);
void bb_desktop_refresh(void);
void bb_desktop_stop(void);
void bb_aliases_apply(NSArray *items);
NSImage *bb_alias_image(NSString *name);
NSImage *bb_media_artwork(void);
void bb_alias_redraw(NSString *name);
void bb_alias_click(NSString *name);
char *barbar_permissions(const char *request);
