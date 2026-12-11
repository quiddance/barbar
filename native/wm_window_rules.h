#import <AppKit/AppKit.h>

// Adapted from AeroSpace's window classification (MIT; see licenses/AeroSpace.txt).
typedef NS_ENUM(NSInteger, BBWMWindowKind) { BBWMIgnoreWindow, BBWMTileWindow, BBWMFloatWindow };
static BBWMWindowKind classifyWindow(NSString *app,NSDictionary *info){
    NSString *role=info[@"subrole"],*identifier=info[@"identifier"];
    NSDictionary *buttons=info[@"buttons"];
    BOOL standard=[role isEqual:@"AXStandardWindow"],normal=[info[@"level"] isEqual:@0];
    BOOL firefox=[@[@"org.mozilla.firefox",@"org.mozilla.firefoxdeveloperedition",@"org.mozilla.nightly",@"app.zen-browser.zen"] containsObject:app];
    BOOL hasClose=buttons[@"close"]!=nil,hasFullscreen=buttons[@"fullscreen"]!=nil;
    BOOL hasButtons=hasClose||hasFullscreen||buttons[@"minimize"]||buttons[@"zoom"];
    BOOL fullscreen=[buttons[@"fullscreen"] boolValue],minimize=[buttons[@"minimize"] boolValue];
    BOOL focused=[info[@"focused"] boolValue]||[info[@"main"] boolValue]||[info[@"app_focused"] boolValue];
    if(!normal&&(firefox||[@[@"com.tinyspeck.slackmacgap",@"com.google.Chrome",@"com.brave.Browser",@"com.timpler.screenstudio",@"pl.maketheweb.cleanshotx",@"com.googlecode.iterm2",@"com.microsoft.Outlook",@"com.openai.codex",@"com.electron.wispr-flow"] containsObject:app]))return BBWMIgnoreWindow;
    if(([app isEqual:@"com.mitchellh.ghostty"]&&[identifier isEqual:@"com.mitchellh.ghostty.quickTerminal"])||
       ([app isEqual:@"com.apple.dt.Xcode"]&&[identifier isEqual:@"open_quickly"])||
       ([app isEqual:@"com.googlecode.iterm2"]&&!hasFullscreen)||
       ([app isEqual:@"org.gnu.Emacs"]&&[role isEqual:@"AXFloatingWindow"]))return BBWMIgnoreWindow;
    if([info[@"accessory"] boolValue]&&!hasClose&&![app isEqual:@"com.valvesoftware.steam.helper"])return BBWMIgnoreWindow;
    if(firefox){
        if(!standard&&!hasButtons&&!focused)return BBWMIgnoreWindow;
    }else{
        NSString *title=info[@"title"]?:@"";
        if(!standard&&!hasButtons&&[info[@"focused"] isEqual:@NO]&&[info[@"main"] isEqual:@NO]&&![info[@"app_focused"] boolValue]&&(!title.length||[title isEqual:@"Window"]))return BBWMIgnoreWindow;
        if(!standard&&![@[@"AXDialog",@"AXFloatingWindow"] containsObject:role?:@""]&&!([app isEqual:@"com.apple.finder"]&&[role isEqual:@"Quick Look"]))return BBWMIgnoreWindow;
    }
    if([@[@"com.apple.iphonesimulator",@"com.apple.PhotoBooth"] containsObject:app]||([app isEqual:@"com.1password.1password"]&&!normal))return BBWMFloatWindow;
    if(!standard&&![app isEqual:@"org.qutebrowser.qutebrowser"])return BBWMFloatWindow;
    if(firefox&&!minimize)return BBWMFloatWindow;
    if([app isEqual:@"com.mitchellh.ghostty"])return !fullscreen&&[buttons[@"close"] boolValue]?BBWMFloatWindow:BBWMTileWindow;
    NSArray *buttonlessTilingApps=@[@"org.gimp.gimp-2.10",@"com.google.Chrome",@"com.apple.ActivityMonitor",@"org.alacritty",@"net.kovidgoyal.kitty",@"com.github.wez.wezterm",@"org.qutebrowser.qutebrowser",@"com.googlecode.iterm2",@"org.gnu.Emacs",@"com.microsoft.VSCode",@"com.vscodium",@"com.valvesoftware.steam.helper"];
    return fullscreen||[buttonlessTilingApps containsObject:app]?BBWMTileWindow:BBWMFloatWindow;
}
