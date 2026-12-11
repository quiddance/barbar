#import <AppKit/AppKit.h>
void bb_settings_show(void);
void bb_settings_show_plugins(void);
void bb_settings_show_widget(NSString *name);
NSView *bb_plugin_settings_view(void);
NSView *bb_layout_settings_view(NSArray *catalog, NSDictionary *overrides, NSArray *order, NSString *selected, void (^changed)(NSDictionary *));
NSPopover *bb_font_help(NSButton *sender);
void bb_icon_picker(NSWindow *parent, NSString *font, void (^selected)(NSString *icon, NSString *font));
void bb_settings_install_menu(void);
NSApplicationTerminateReply bb_settings_should_terminate(void);
void barbar_settings_run(void);

@protocol BBSettingsControlGroup
- (void)setSettingsEnabled:(BOOL)enabled;
@end
static inline NSString *bb_widget_title(NSString *name) {
    NSString *known = @{@"cpu":@"CPU",@"memory":@"Memory",@"disc":@"Disk",@"time":@"Clock",@"date":@"Date",@"wifi":@"Wi-Fi",@"bluetooth":@"Bluetooth",@"battery":@"Battery",@"input_source":@"Input Source",@"media":@"Now Playing",@"front_app":@"Active App",@"brand":@"Barbar"}[name];
    if (known) return known;
    NSArray *parts = [name componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"._-"]];
    return [[parts componentsJoinedByString:@" "] capitalizedString];
}

static inline NSString *bb_widget_display_title(NSDictionary *item) {
    return [item[@"display_name"] length] ? item[@"display_name"] : bb_widget_title(item[@"name"]);
}
