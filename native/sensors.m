#import "sensors.h"
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <CoreAudio/CoreAudio.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <CoreWLAN/CoreWLAN.h>
#import <fcntl.h>
#import <unistd.h>

static CFRunLoopSourceRef powerSource;
static SCDynamicStoreRef networkStore;
static AudioDeviceID audioDevice;
static AudioObjectPropertyListenerBlock audioListener;
static AudioObjectPropertyAddress defaultDevice = {kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
static NSMutableDictionary *lastValues;
static NSMutableArray *notificationObservers;
static dispatch_queue_t sensorQueue;
static NSMutableArray<dispatch_source_t> *fileSources;
static dispatch_queue_t fileQueue;

NSDictionary *bb_wifi_state(void) {
    CWInterface *interface = CWWiFiClient.sharedWiFiClient.interface;
    BOOL powered = interface.powerOn;
    NSInteger rssi = powered ? interface.rssiValue : 0;
    return @{@"available":bb_bool(interface != nil), @"powered":bb_bool(powered), @"can_toggle":bb_bool(interface != nil),
        @"ssid":interface.ssid ?: NSNull.null, @"interface":interface.interfaceName ?: @"", @"rssi":rssi < 0 ? @(rssi) : NSNull.null};
}

@interface BBWifi : NSObject <CWEventDelegate>
- (void)refresh;
@end
@implementation BBWifi
- (void)refresh {
    dispatch_async(sensorQueue, ^{ @autoreleasepool {
    bb_emit(@"wifi.changed", bb_wifi_state());
    }});
}
- (void)powerStateDidChangeForWiFiInterfaceWithName:(NSString *)name { [self refresh]; }
- (void)ssidDidChangeForWiFiInterfaceWithName:(NSString *)name { [self refresh]; }
- (void)linkDidChangeForWiFiInterfaceWithName:(NSString *)name { [self refresh]; }
- (void)linkQualityDidChangeForWiFiInterfaceWithName:(NSString *)name rssi:(NSInteger)rssi transmitRate:(double)transmitRate { [self refresh]; }
@end
static BBWifi *wifi;

static void changed(NSString *name, NSDictionary *value) {
    BOOL different;
    @synchronized(lastValues) {
        different = ![lastValues[name] isEqual:value];
        if (different) lastValues[name] = value;
    }
    if (different) bb_emit(name, value);
}

static void powerChanged(void *context) {
    @autoreleasepool {
        CFTypeRef info = IOPSCopyPowerSourcesInfo();
        if (!info) return;
        NSArray *list = CFBridgingRelease(IOPSCopyPowerSourcesList(info));
        NSInteger current = 0, maximum = 0;
        BOOL charging = NO;
        for (id entry in list) {
            NSDictionary *source = (__bridge NSDictionary *)IOPSGetPowerSourceDescription(info, (__bridge CFTypeRef)entry);
            if (![source[@kIOPSTypeKey] isEqual:@kIOPSInternalBatteryType]) continue;
            current += [source[@kIOPSCurrentCapacityKey] integerValue];
            maximum += [source[@kIOPSMaxCapacityKey] integerValue];
            charging |= [source[@kIOPSIsChargingKey] boolValue];
        }
        NSString *source = (__bridge NSString *)IOPSGetProvidingPowerSourceType(info);
        changed(@"power.changed", @{@"present":bb_bool(maximum > 0), @"percent":maximum > 0 ? @(100.0 * current / maximum) : NSNull.null,
            @"charging":bb_bool(charging), @"source":[source isEqual:@kIOPSBatteryPowerValue] ? @"battery" : @"ac"});
        CFRelease(info);
    }
}

static AudioObjectPropertyAddress volumeAddress(AudioDeviceID device) {
    AudioObjectPropertyAddress address = {kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeOutput, kAudioObjectPropertyElementMain};
    if (!AudioObjectHasProperty(device, &address)) address.mElement = 1;
    return address;
}

static void audioChanged(void) {
    @autoreleasepool {
        AudioDeviceID device = kAudioObjectUnknown;
        UInt32 size = sizeof(device);
        OSStatus status = AudioObjectGetPropertyData(kAudioObjectSystemObject, &defaultDevice, 0, NULL, &size, &device);
        if (status != noErr) device = kAudioObjectUnknown;
        if (device != audioDevice) {
            if (audioDevice != kAudioObjectUnknown) {
                AudioObjectPropertyAddress all = {kAudioObjectPropertySelectorWildcard, kAudioObjectPropertyScopeWildcard, kAudioObjectPropertyElementWildcard};
                AudioObjectRemovePropertyListenerBlock(audioDevice, &all, sensorQueue, audioListener);
            }
            audioDevice = device;
            if (device != kAudioObjectUnknown) {
                AudioObjectPropertyAddress all = {kAudioObjectPropertySelectorWildcard, kAudioObjectPropertyScopeWildcard, kAudioObjectPropertyElementWildcard};
                AudioObjectAddPropertyListenerBlock(device, &all, sensorQueue, audioListener);
            }
        }
        Float32 volume = 0;
        AudioObjectPropertyAddress address = volumeAddress(device);
        size = sizeof(volume);
        BOOL available = device != kAudioObjectUnknown && AudioObjectGetPropertyData(device, &address, 0, NULL, &size, &volume) == noErr;
        UInt32 muted = 0;
        address.mSelector = kAudioDevicePropertyMute;
        address.mElement = kAudioObjectPropertyElementMain;
        size = sizeof(muted);
        AudioObjectGetPropertyData(device, &address, 0, NULL, &size, &muted);
        changed(@"audio.changed", @{@"available":bb_bool(available), @"volume":available ? @(volume) : NSNull.null, @"muted":bb_bool(muted != 0), @"device":@(device)});
    }
}

int barbar_set_volume(double value) {
    if (!isfinite(value) || value < 0 || value > 1) return -1;
    AudioDeviceID device = kAudioObjectUnknown;
    UInt32 size = sizeof(device);
    OSStatus status = AudioObjectGetPropertyData(kAudioObjectSystemObject, &defaultDevice, 0, NULL, &size, &device);
    if (status != noErr || device == kAudioObjectUnknown) return -1;
    Float32 volume = value;
    AudioObjectPropertyAddress address = volumeAddress(device);
    if (address.mElement == 1) {
        // Devices without a master volume expose independent output channels.
        OSStatus right = AudioObjectSetPropertyData(device, &(AudioObjectPropertyAddress){kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeOutput, 2}, 0, NULL, sizeof(volume), &volume);
        (void)right;
    }
    return AudioObjectSetPropertyData(device, &address, 0, NULL, sizeof(volume), &volume);
}

static void networkChanged(SCDynamicStoreRef store, CFArrayRef keys, void *context) {
    @autoreleasepool {
        NSDictionary *ipv4 = CFBridgingRelease(SCDynamicStoreCopyValue(store, CFSTR("State:/Network/Global/IPv4")));
        NSDictionary *ipv6 = CFBridgingRelease(SCDynamicStoreCopyValue(store, CFSTR("State:/Network/Global/IPv6")));
        NSString *interface = ipv4[@"PrimaryInterface"] ?: ipv6[@"PrimaryInterface"] ?: @"";
        changed(@"network.changed", @{@"online":bb_bool(interface.length > 0), @"interface":interface});
    }
}

static id jsonSafe(id value) {
    if ([value isKindOfClass:NSString.class] || [value isKindOfClass:NSNumber.class] || value == NSNull.null) return value;
    if ([value isKindOfClass:NSArray.class]) {
        NSMutableArray *result = [NSMutableArray new];
        for (id child in value) [result addObject:jsonSafe(child)];
        return result;
    }
    if ([value isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *result = [NSMutableDictionary new];
        for (id key in value) result[[key description]] = jsonSafe(value[key]);
        return result;
    }
    return [value description] ?: @"";
}

void bb_notifications_apply(NSArray *subscriptions) {
    for (id observer in notificationObservers) [NSDistributedNotificationCenter.defaultCenter removeObserver:observer];
    notificationObservers = [NSMutableArray new];
    for (NSDictionary *subscription in subscriptions) {
        NSString *event = subscription[@"event"];
        id observer = [NSDistributedNotificationCenter.defaultCenter addObserverForName:subscription[@"name"] object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            bb_emit(event, @{@"notification":note.name, @"info":jsonSafe(note.userInfo ?: @{})});
        }];
        [notificationObservers addObject:observer];
    }
}

void bb_sensors_start(NSArray *detectors) {
    bb_system_start(detectors);
    lastValues = [NSMutableDictionary new];
    sensorQueue = dispatch_queue_create("io.barbar.sensors", DISPATCH_QUEUE_SERIAL);
    if ([detectors containsObject:@"power"]) {
        powerSource = IOPSNotificationCreateRunLoopSource(powerChanged, NULL);
        if (powerSource) CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, kCFRunLoopCommonModes);
        powerChanged(NULL);
    }
    if ([detectors containsObject:@"wifi"]) {
    wifi = [BBWifi new];
    CWWiFiClient.sharedWiFiClient.delegate = wifi;
    for (NSNumber *event in @[@(CWEventTypePowerDidChange), @(CWEventTypeSSIDDidChange), @(CWEventTypeLinkDidChange), @(CWEventTypeLinkQualityDidChange)]) [CWWiFiClient.sharedWiFiClient startMonitoringEventWithType:event.unsignedIntegerValue error:nil];
    [wifi refresh];
    }
    if ([detectors containsObject:@"audio"]) {
    audioListener = ^(UInt32 count, const AudioObjectPropertyAddress *addresses) { audioChanged(); };
    AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &defaultDevice, sensorQueue, audioListener);
    dispatch_async(sensorQueue, ^{ audioChanged(); });
    }
    networkStore = [detectors containsObject:@"network"] ? SCDynamicStoreCreate(NULL, CFSTR("Barbar"), networkChanged, NULL) : NULL;
    if (networkStore) {
        SCDynamicStoreSetNotificationKeys(networkStore, (__bridge CFArrayRef)@[@"State:/Network/Global/IPv4", @"State:/Network/Global/IPv6"], NULL);
        SCDynamicStoreSetDispatchQueue(networkStore, sensorQueue);
        dispatch_async(sensorQueue, ^{ networkChanged(networkStore, NULL, NULL); });
    }
}

void bb_sensors_stop(void) {
    bb_system_stop();
    if (wifi) { [CWWiFiClient.sharedWiFiClient stopMonitoringAllEventsAndReturnError:nil]; CWWiFiClient.sharedWiFiClient.delegate = nil; wifi = nil; }
    if (powerSource) { CFRunLoopSourceInvalidate(powerSource); CFRelease(powerSource); powerSource = NULL; }
    if (networkStore) { SCDynamicStoreSetDispatchQueue(networkStore, NULL); }
    if (audioListener) AudioObjectRemovePropertyListenerBlock(kAudioObjectSystemObject, &defaultDevice, sensorQueue, audioListener);
    dispatch_sync(sensorQueue, ^{
        if (audioDevice != kAudioObjectUnknown) {
            AudioObjectPropertyAddress all = {kAudioObjectPropertySelectorWildcard, kAudioObjectPropertyScopeWildcard, kAudioObjectPropertyElementWildcard};
            AudioObjectRemovePropertyListenerBlock(audioDevice, &all, sensorQueue, audioListener);
            audioDevice = kAudioObjectUnknown;
        }
        if (networkStore) { CFRelease(networkStore); networkStore = NULL; }
    });
    bb_notifications_apply(@[]);
    audioListener = nil;
}

void barbar_watch_paths(const char *json) {
    @autoreleasepool {
        static dispatch_once_t once;
        dispatch_once(&once, ^{ fileQueue = dispatch_queue_create("io.barbar.files", DISPATCH_QUEUE_SERIAL); });
        NSArray *paths = [NSJSONSerialization JSONObjectWithData:[[NSString stringWithUTF8String:json] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        dispatch_sync(fileQueue, ^{
            for (dispatch_source_t source in fileSources) dispatch_source_cancel(source);
            fileSources = [NSMutableArray new];
            NSMutableSet *directories = [NSMutableSet new];
            for (NSString *path in paths) {
                NSString *directory = [path stringByDeletingLastPathComponent];
                while (directory.length > 1 && ![NSFileManager.defaultManager fileExistsAtPath:directory]) directory = [directory stringByDeletingLastPathComponent];
                [directories addObject:directory];
            }
            // Watch file writes as well as parent directories (atomic editor saves).
            [directories addObjectsFromArray:paths];
            for (NSString *directory in directories) {
                int fd = open(directory.fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
                if (fd < 0) continue;
                dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd, DISPATCH_VNODE_WRITE | DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME, fileQueue);
                dispatch_source_set_event_handler(source, ^{ bb_emit(@"config.changed", @{@"directory":directory}); });
                dispatch_source_set_cancel_handler(source, ^{ close(fd); });
                dispatch_resume(source);
                [fileSources addObject:source];
            }
        });
    }
}
