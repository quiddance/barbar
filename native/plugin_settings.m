#import "settings.h"

extern char *barbar_settings_request(const char *request);
extern void barbar_settings_free(char *value);

static NSTextField *pluginLabel(NSString *text) {
    NSTextField *label = [NSTextField wrappingLabelWithString:text ?: @""];
    label.font = [NSFont systemFontOfSize:12];
    return label;
}

@interface BBPluginSettings : NSStackView
@property NSTextField *repository;
@property NSTextField *status;
@property NSButton *automatic;
@property NSButton *install;
@property NSButton *check;
@property NSStackView *rows;
@property NSTimer *timer;
@property BOOL busy;
@property BOOL automaticEnabled;
@property NSDictionary *lastPlugins;
@end

@implementation BBPluginSettings
- (instancetype)init {
    if (!(self = [super init])) return nil;
    self.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.alignment = NSLayoutAttributeLeading; self.spacing = 10;
    [self addArrangedSubview:pluginLabel(@"Install from GitHub")];
    NSStackView *input = [NSStackView new]; input.spacing = 8;
    self.repository = [NSTextField new]; self.repository.placeholderString = @"owner/repository or GitHub URL";
    self.repository.accessibilityLabel = @"GitHub plugin repository";
    [self.repository.widthAnchor constraintGreaterThanOrEqualToConstant:260].active = YES;
    self.install = [NSButton buttonWithTitle:@"Install" target:self action:@selector(installPlugin:)];
    [input addArrangedSubview:self.repository]; [input addArrangedSubview:self.install];
    [self addArrangedSubview:input];
    self.automatic = [NSButton checkboxWithTitle:@"Check for updates automatically" target:self action:@selector(toggleAutomatic:)];
    [self addArrangedSubview:self.automatic];
    NSTextField *note = pluginLabel(@"Only install plugins you trust. Plugins can run commands.");
    note.textColor = NSColor.secondaryLabelColor; [self addArrangedSubview:note];
    self.check = [NSButton buttonWithTitle:@"Check for Updates" target:self action:@selector(checkUpdates:)];
    [self addArrangedSubview:self.check];
    self.status = pluginLabel(@"Loading installed plugins…"); self.status.textColor = NSColor.secondaryLabelColor;
    [self addArrangedSubview:self.status];
    self.rows = [NSStackView new]; self.rows.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.rows.alignment = NSLayoutAttributeLeading; self.rows.spacing = 12;
    [self addArrangedSubview:self.rows];
    [self.rows.widthAnchor constraintEqualToAnchor:self.widthAnchor].active = YES;
    __weak BBPluginSettings *weakSelf = self;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:15 repeats:YES block:^(NSTimer *timer) {
        BBPluginSettings *view = weakSelf;
        if (!view) { [timer invalidate]; return; }
        if (view.window.visible && !view.busy) [view request:@{@"action":@"plugin_status"}];
    }];
    [self request:@{@"action":@"plugin_status"}];
    return self;
}
- (void)dealloc { [self.timer invalidate]; }
- (void)setControlsEnabled:(BOOL)enabled {
    self.install.enabled = enabled; self.check.enabled = enabled; self.automatic.enabled = enabled;
    self.repository.enabled = enabled;
    for (NSView *row in self.rows.arrangedSubviews) {
        if ([row isKindOfClass:NSStackView.class]) for (NSView *view in ((NSStackView *)row).arrangedSubviews) {
            if ([view isKindOfClass:NSButton.class]) ((NSButton *)view).enabled = enabled;
        }
    }
}
- (void)request:(NSDictionary *)request {
    if (self.busy) return;
    self.busy = YES;
    BOOL statusOnly = [request[@"action"] isEqual:@"plugin_status"];
    if (!statusOnly) [self setControlsEnabled:NO];
    if (!statusOnly) self.status.stringValue = @"Working…";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
        char *response = barbar_settings_request([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
        NSDictionary *result = [NSJSONSerialization JSONObjectWithData:[[NSString stringWithUTF8String:response] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        barbar_settings_free(response);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.busy = NO; [self setControlsEnabled:YES];
            if (![result[@"ok"] boolValue]) {
                self.status.stringValue = result[@"error"] ?: @"Could not load plugins.";
                self.automatic.state = self.automaticEnabled ? NSControlStateValueOn : NSControlStateValueOff;
                return;
            }
            NSDictionary *data = result[@"data"];
            self.automaticEnabled = [data[@"automatic_checks"] boolValue];
            self.automatic.state = self.automaticEnabled ? NSControlStateValueOn : NSControlStateValueOff;
            if (!statusOnly || [self.status.stringValue isEqual:@"Loading installed plugins…"]) {
                if ([data[@"message"] isKindOfClass:NSString.class]) self.status.stringValue = data[@"message"];
                else if ([request[@"action"] isEqual:@"plugin_install"]) self.status.stringValue = @"Installed";
                else if ([request[@"action"] isEqual:@"plugin_update"]) self.status.stringValue = @"Plugin updated.";
                else self.status.stringValue = @"Up to date";
            }
            if (![self.lastPlugins isEqual:data[@"plugins"]]) { self.lastPlugins=data[@"plugins"]; [self renderPlugins:self.lastPlugins]; }
            if ([request[@"action"] isEqual:@"plugin_install"]) [NSNotificationCenter.defaultCenter postNotificationName:@"BBPluginsChanged" object:nil];
        });
    });
}
- (void)renderPlugins:(NSDictionary *)plugins {
    for (NSView *view in self.rows.arrangedSubviews.copy) { [self.rows removeArrangedSubview:view]; [view removeFromSuperview]; }
    if (!plugins.count) [self.rows addArrangedSubview:pluginLabel(@"No community plugins installed")];
    for (NSString *repository in [plugins.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSDictionary *plugin = plugins[repository];
        NSDictionary *available = [plugin[@"available"] isKindOfClass:NSDictionary.class] ? plugin[@"available"] : nil;
        NSStackView *row = [NSStackView new]; row.spacing = 12;
        NSString *text = [NSString stringWithFormat:@"%@  %@%@", plugin[@"name"], plugin[@"version"], available ? [@" → " stringByAppendingString:available[@"version"]] : @""];
        NSTextField *name = pluginLabel(text); name.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        [row addArrangedSubview:name];
        if (available) {
            NSButton *update = [NSButton buttonWithTitle:@"Update" target:self action:@selector(updatePlugin:)];
            update.identifier = repository;
            update.accessibilityLabel = [@"Update " stringByAppendingString:plugin[@"name"]];
            [row addArrangedSubview:update];
        }
        [self.rows addArrangedSubview:row];
        NSTextField *description = pluginLabel([NSString stringWithFormat:@"%@\n%@", repository, plugin[@"description"]]);
        description.textColor = NSColor.secondaryLabelColor; [self.rows addArrangedSubview:description];
        if ([plugin[@"error"] isKindOfClass:NSString.class]) {
            NSTextField *error = pluginLabel([@"Could not check for updates: " stringByAppendingString:plugin[@"error"]]);
            error.textColor = NSColor.systemOrangeColor; [self.rows addArrangedSubview:error];
        }
    }
}
- (void)installPlugin:(id)sender { [self request:@{@"action":@"plugin_install", @"repository":self.repository.stringValue}]; }
- (void)updatePlugin:(NSButton *)sender { [self request:@{@"action":@"plugin_update", @"repository":sender.identifier}]; }
- (void)checkUpdates:(id)sender { [self request:@{@"action":@"plugin_check"}]; }
- (void)toggleAutomatic:(id)sender { [self request:@{@"action":@"plugin_auto_check", @"enabled":@(self.automatic.state == NSControlStateValueOn)}]; }
@end

NSView *bb_plugin_settings_view(void) { return [BBPluginSettings new]; }
