#import "sensors.h"
#import "desktop.h"
#import <AppKit/AppKit.h>
#import <dlfcn.h>

static void *mediaRemote;
static void (*getInfo)(dispatch_queue_t, void (^)(NSDictionary *));
static void (*getPlaying)(dispatch_queue_t, void (^)(BOOL));
static void (*getApp)(int, dispatch_queue_t, void (^)(CFStringRef));
static NSArray *mediaObservers;
static BOOL mediaActive;
static NSImage *artwork;
static NSUInteger mediaGeneration;

static NSString *key(const char *symbol) {
    CFStringRef const *value = mediaRemote ? dlsym(mediaRemote, symbol) : NULL;
    return value && *value ? (__bridge NSString *)*value : @"";
}

static void refreshMedia(void) {
    if (!mediaActive || !getInfo) return;
    NSUInteger generation = ++mediaGeneration;
    getInfo(dispatch_get_main_queue(), ^(NSDictionary *info) {
        if (!mediaActive || generation != mediaGeneration) return;
        NSString *title = info[key("kMRMediaRemoteNowPlayingInfoTitle")];
        NSString *artist = info[key("kMRMediaRemoteNowPlayingInfoArtist")];
        NSString *album = info[key("kMRMediaRemoteNowPlayingInfoAlbum")];
        NSData *data = info[key("kMRMediaRemoteNowPlayingInfoArtworkData")];
        artwork = [data isKindOfClass:NSData.class] && data.length <= 8 * 1024 * 1024 ? [[NSImage alloc] initWithData:data] : nil;
        bb_alias_redraw(@"media.artwork");
        NSMutableDictionary *payload = [@{@"available":bb_bool(info != nil && title.length > 0), @"source":@"native", @"title":title ?: @"", @"artist":artist ?: @"", @"album":album ?: @"", @"artwork":bb_bool(artwork != nil)} mutableCopy];
        void (^publish)(void) = ^{ if (mediaActive && generation == mediaGeneration) bb_emit(@"media.changed", payload); };
        void (^playing)(void) = ^{
            if (getPlaying) getPlaying(dispatch_get_main_queue(), ^(BOOL active) { payload[@"playing"] = bb_bool(active); publish(); });
            else publish();
        };
        if (getApp) getApp(0, dispatch_get_main_queue(), ^(CFStringRef name) { payload[@"app"] = (__bridge NSString *)name ?: @""; playing(); });
        else playing();
    });
}

NSImage *bb_media_artwork(void) { return artwork; }

void bb_media_start(void) {
    // shortcut: system-wide media metadata needs optional MediaRemote APIs; player notifications remain a fallback.
    if (!mediaRemote) mediaRemote = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY | RTLD_LOCAL);
    if (mediaRemote) {
        getInfo = dlsym(mediaRemote, "MRMediaRemoteGetNowPlayingInfo");
        getPlaying = dlsym(mediaRemote, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
        getApp = dlsym(mediaRemote, "MRMediaRemoteGetNowPlayingApplicationDisplayName");
    }
    mediaActive = YES;
    if (!getInfo) { bb_emit(@"media.changed", @{@"available":@NO, @"source":@"native"}); return; }
    NSMutableArray *observers = [NSMutableArray new];
    for (NSString *name in @[key("kMRMediaRemoteNowPlayingInfoDidChangeNotification"), key("kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification"), key("kMRMediaRemoteNowPlayingApplicationDidChangeNotification")]) {
        if (!name.length) continue;
        id observer = [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { refreshMedia(); }];
        [observers addObject:observer];
    }
    mediaObservers = observers;
    void (*registerEvents)(dispatch_queue_t) = dlsym(mediaRemote, "MRMediaRemoteRegisterForNowPlayingNotifications");
    if (registerEvents) registerEvents(dispatch_get_main_queue());
    refreshMedia();
}

void bb_media_stop(void) {
    mediaActive = NO; mediaGeneration++;
    for (id observer in mediaObservers) [NSNotificationCenter.defaultCenter removeObserver:observer];
    mediaObservers = nil; artwork = nil;
}
