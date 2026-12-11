#import "utilities.h"
#import "sensors.h"
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <CoreWLAN/CoreWLAN.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <CoreLocation/CoreLocation.h>
#import <IOBluetooth/IOBluetooth.h>
#import <mach/mach.h>
#import <sys/mount.h>
#import <dlfcn.h>

static dispatch_queue_t metricsQueue;
static NSMutableArray<dispatch_source_t> *metricTimers;
static id inputObserver;
static mach_port_t host;
static NSArray<NSArray<NSNumber *> *> *previousCPU;

static NSDictionary *cpu(void) {
    natural_t cores = 0;
    processor_info_array_t info = NULL;
    mach_msg_type_number_t count = 0;
    if (host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &info, &count) != KERN_SUCCESS) return @{@"available":@NO};
    NSMutableArray *ticks = [NSMutableArray new], *usage = [NSMutableArray new];
    uint64_t busyTotal = 0, allTotal = 0;
    BOOL ready = previousCPU.count == cores && cores > 0 && count >= cores * CPU_STATE_MAX;
    if (count >= cores * CPU_STATE_MAX) for (natural_t core = 0; core < cores; core++) {
        NSMutableArray *current = [NSMutableArray new];
        uint64_t busy = 0, all = 0;
        for (int state = 0; state < CPU_STATE_MAX; state++) {
            uint32_t tick = (uint32_t)info[core * CPU_STATE_MAX + state];
            [current addObject:@(tick)];
            uint32_t delta = ready ? tick - previousCPU[core][state].unsignedIntValue : 0;
            all += delta;
            if (state != CPU_STATE_IDLE) busy += delta;
        }
        [ticks addObject:current];
        [usage addObject:@(all ? 100.0 * busy / all : 0)];
        busyTotal += busy; allTotal += all;
    }
    vm_deallocate(mach_task_self(), (vm_address_t)info, count * sizeof(integer_t));
    previousCPU = ticks;
    return @{@"available":bb_bool(ready), @"percent":@(allTotal ? 100.0 * busyTotal / allTotal : 0), @"cores":@(cores), @"per_core":usage};
}

static NSDictionary *memory(void) {
    vm_statistics64_data_t vm = {0};
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    vm_size_t page = 0;
    if (host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &count) != KERN_SUCCESS || host_page_size(host, &page) != KERN_SUCCESS) return @{@"available":@NO};
    uint64_t total = NSProcessInfo.processInfo.physicalMemory;
    // Inactive and speculative pages are reclaimable; include compressed pages in used memory.
    uint64_t reclaimable = ((uint64_t)vm.free_count + vm.inactive_count + vm.speculative_count) * page;
    uint64_t used = total - MIN(total, reclaimable);
    return @{@"available":@YES, @"total":@(total), @"used":@(used), @"available_bytes":@(total - used), @"percent":@(total ? 100.0 * used / total : 0), @"wired":@((uint64_t)vm.wire_count * page), @"compressed":@((uint64_t)vm.compressor_page_count * page)};
}

static void inputSource(void) {
    TISInputSourceRef source = TISCopyCurrentKeyboardInputSource();
    if (!source) return;
    NSString *identifier = (__bridge NSString *)TISGetInputSourceProperty(source, kTISPropertyInputSourceID);
    NSString *name = (__bridge NSString *)TISGetInputSourceProperty(source, kTISPropertyLocalizedName);
    NSArray *languages = (__bridge NSArray *)TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages);
    bb_emit(@"input_source.changed", @{@"id":identifier ?: @"", @"name":name ?: @"", @"language":languages.firstObject ?: @""});
    CFRelease(source);
}

void bb_system_start(NSArray *detectors) {
    metricsQueue = dispatch_queue_create("io.barbar.metrics", DISPATCH_QUEUE_SERIAL);
    metricTimers = [NSMutableArray new];
    host = mach_host_self();
    for (NSString *kind in @[@"cpu", @"memory"]) if ([detectors containsObject:kind]) {
        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, metricsQueue);
        dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, NSEC_PER_SEC, NSEC_PER_SEC / 10);
        dispatch_source_set_event_handler(timer, ^{
            @autoreleasepool { bb_emit([kind stringByAppendingString:@".changed"], [kind isEqual:@"cpu"] ? cpu() : memory()); }
        });
        dispatch_resume(timer); [metricTimers addObject:timer];
    }
    if ([detectors containsObject:@"input_source"]) {
        inputObserver = [NSDistributedNotificationCenter.defaultCenter addObserverForName:(__bridge NSString *)kTISNotifySelectedKeyboardInputSourceChanged object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { inputSource(); }];
        inputSource();
    }
}

void bb_system_stop(void) {
    for (dispatch_source_t timer in metricTimers) dispatch_source_cancel(timer);
    [metricTimers removeAllObjects];
    if (metricsQueue) dispatch_sync(metricsQueue, ^{ previousCPU = nil; if (host) mach_port_deallocate(mach_task_self(), host); host = MACH_PORT_NULL; });
    if (inputObserver) [NSDistributedNotificationCenter.defaultCenter removeObserver:inputObserver];
    inputObserver = nil;
}

@interface BBBluetoothScan : NSObject <CBCentralManagerDelegate>
@property CBCentralManager *manager;
@property NSMutableDictionary *devices;
@end
@implementation BBBluetoothScan
- (void)centralManagerDidUpdateState:(CBCentralManager *)manager {
    if (manager.state == CBManagerStatePoweredOn) [manager scanForPeripheralsWithServices:nil options:@{CBCentralManagerScanOptionAllowDuplicatesKey:@NO}];
}
- (void)centralManager:(CBCentralManager *)central didDiscoverPeripheral:(CBPeripheral *)device advertisementData:(NSDictionary *)data RSSI:(NSNumber *)rssi {
    NSString *name = data[CBAdvertisementDataLocalNameKey] ?: device.name;
    if (name.length) @synchronized(self.devices) {
        if (self.devices.count < 128) self.devices[device.identifier.UUIDString] = @{@"name":name, @"id":device.identifier.UUIDString, @"connected":bb_bool(device.state == CBPeripheralStateConnected), @"paired":@NO, @"rssi":rssi};
    }
}
@end

static int (*bluetoothAvailable)(void);
static int (*bluetoothPower)(void);
static void (*setBluetoothPower)(int);

static NSMutableDictionary *radioState(NSString *kind) {
    if ([kind isEqual:@"wifi"]) {
        return [bb_wifi_state() mutableCopy];
    }
    if (CBManager.authorization != CBManagerAuthorizationAllowedAlways) {
        return [@{@"available":@NO, @"can_toggle":@NO, @"permission":@"bluetooth", @"error":@"Allow Bluetooth access to show devices and control power"} mutableCopy];
    }
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Optional private API; Bluetooth exposes no public power setter on macOS.
        bluetoothAvailable = dlsym(RTLD_DEFAULT, "IOBluetoothPreferencesAvailable");
        bluetoothPower = dlsym(RTLD_DEFAULT, "IOBluetoothPreferenceGetControllerPowerState");
        setBluetoothPower = dlsym(RTLD_DEFAULT, "IOBluetoothPreferenceSetControllerPowerState");
    });
    BOOL available = bluetoothAvailable ? bluetoothAvailable() != 0 : IOBluetoothHostController.defaultController != nil;
    BOOL powered = available && (bluetoothPower ? bluetoothPower() == 1 : IOBluetoothHostController.defaultController.powerState == kBluetoothHCIPowerStateON);
    return [@{@"available":bb_bool(available), @"powered":bb_bool(powered), @"can_toggle":bb_bool(available && bluetoothPower && setBluetoothPower)} mutableCopy];
}

static NSDictionary *setRadioPower(NSString *kind, BOOL enabled) {
    static dispatch_queue_t wifiControl;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        wifiControl = dispatch_queue_create("io.barbar.wifi.power", DISPATCH_QUEUE_SERIAL);
    });
    __block NSMutableDictionary *state;
    void (^change)(void) = ^{
        state = radioState(kind);
        if (![state[@"available"] boolValue]) { if (!state[@"error"]) state[@"error"] = @"Radio is unavailable"; return; }
        if ([state[@"powered"] boolValue] == enabled) return;
        if (![state[@"can_toggle"] boolValue]) { state[@"error"] = @"Power control is unavailable on this macOS version"; return; }
        if ([kind isEqual:@"wifi"]) {
            NSError *error = nil;
            if (![CWWiFiClient.sharedWiFiClient.interface setPower:enabled error:&error]) {
                state[@"error"] = error.localizedDescription ?: @"macOS refused to change Wi-Fi power";
                return;
            }
        } else setBluetoothPower(enabled ? 1 : 0);
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
        do {
            state = radioState(kind);
            if ([state[@"powered"] boolValue] == enabled) break;
            [NSThread sleepForTimeInterval:0.05];
        } while (deadline.timeIntervalSinceNow > 0);
        if ([state[@"powered"] boolValue] != enabled) state[@"error"] = @"macOS did not apply the power change; check permissions in System Settings";
    };
    // Bluetooth helpers have one operation and initialize legacy APIs on their main thread.
    if ([kind isEqual:@"wifi"]) dispatch_sync(wifiControl, change); else change();
    bb_emit([kind stringByAppendingString:@".changed"], state);
    return state;
}

static NSDictionary *bluetooth(BOOL scan) {
    NSMutableDictionary *state = radioState(@"bluetooth");
    state[@"devices"] = @[];
    if (![state[@"available"] boolValue] || ![state[@"powered"] boolValue]) return state;
    if (CBManager.authorization != CBManagerAuthorizationAllowedAlways) {
        state[@"permission"] = @"bluetooth"; state[@"error"] = @"Allow Bluetooth access to show devices";
        return state;
    }
    NSMutableDictionary *devices = [NSMutableDictionary new];
    for (IOBluetoothDevice *device in IOBluetoothDevice.pairedDevices) {
        if (devices.count >= 128) break;
        devices[device.addressString ?: device.name] = @{@"name":device.name ?: @"Bluetooth device", @"id":device.addressString ?: @"", @"paired":@YES, @"connected":bb_bool(device.isConnected)};
    }
    BBBluetoothScan *scanner;
    dispatch_queue_t queue;
    if (scan) {
        scanner = [BBBluetoothScan new]; scanner.devices = devices;
        queue = dispatch_queue_create("io.barbar.bluetooth.scan", DISPATCH_QUEUE_SERIAL);
        scanner.manager = [[CBCentralManager alloc] initWithDelegate:scanner queue:queue options:@{CBCentralManagerOptionShowPowerAlertKey:@NO}];
        // Discovery is bounded and never connects or pairs with devices.
        dispatch_semaphore_wait(dispatch_semaphore_create(0), dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
        dispatch_sync(queue, ^{ [scanner.manager stopScan]; scanner.manager.delegate = nil; });
    }
    NSMutableArray *result = [NSMutableArray new];
    NSMutableSet *names = [NSMutableSet new];
    for (NSDictionary *device in [devices.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        if ([a[@"paired"] boolValue] != [b[@"paired"] boolValue]) return [a[@"paired"] boolValue] ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
    }]) {
        if (![names containsObject:device[@"name"]]) { [result addObject:device]; [names addObject:device[@"name"]]; }
    }
    [state addEntriesFromDictionary:radioState(@"bluetooth")];
    state[@"devices"] = result;
    return state;
}

static NSDictionary *wifiNetworks(void) {
    CWInterface *interface = CWWiFiClient.sharedWiFiClient.interface;
    NSMutableDictionary *state = radioState(@"wifi");
    state[@"networks"] = @[];
    if (!interface || !interface.powerOn) return state;
    NSError *error;
    NSSet<CWNetwork *> *networks = [interface scanForNetworksWithName:nil error:&error];
    [state addEntriesFromDictionary:radioState(@"wifi")];
    if (error) { state[@"error"] = error.localizedDescription; return state; }
    NSMutableDictionary *byName = [NSMutableDictionary new];
    for (CWNetwork *network in networks) if (network.ssid.length) {
        NSDictionary *previous = byName[network.ssid];
        if (!previous || [previous[@"rssi"] integerValue] < network.rssiValue) byName[network.ssid] = @{@"ssid":network.ssid, @"rssi":@(network.rssiValue), @"connected":bb_bool([network.ssid isEqual:interface.ssid]), @"secure":bb_bool(![network supportsSecurity:kCWSecurityNone])};
    }
    NSArray *result = [byName.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [b[@"rssi"] compare:a[@"rssi"]]; }];
    if (result.count > 64) result = [result subarrayWithRange:NSMakeRange(0, 64)];
    if (networks.count && !result.count) { state[@"permission"] = @"location"; state[@"error"] = @"Allow Location access to show network names"; }
    state[@"networks"] = result;
    return state;
}

char *barbar_sample(const char *kind, const char *argument) {
    @autoreleasepool {
        NSString *name = [NSString stringWithUTF8String:kind];
        NSDictionary *result;
        BOOL radio = [name isEqual:@"wifi"] || [name isEqual:@"bluetooth"];
        if (radio && (!strcmp(argument, "power:on") || !strcmp(argument, "power:off"))) result = setRadioPower(name, !strcmp(argument, "power:on"));
        else if ([name isEqual:@"wifi"]) result = !strcmp(argument, "status") ? radioState(name) : wifiNetworks();
        else if ([name isEqual:@"bluetooth"]) result = bluetooth(strcmp(argument, "scan") == 0);
        else if ([name isEqual:@"utility"]) {
            NSData *data=[[NSString stringWithUTF8String:argument] dataUsingEncoding:NSUTF8StringEncoding];
            NSDictionary *options=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            result=bb_utility_status(options[@"kind"],options[@"options"]);
        }
        else if ([name isEqual:@"disc"]) {
            struct statfs stats;
            if (statfs(argument, &stats) == 0) {
                uint64_t total = stats.f_blocks * stats.f_bsize, free = stats.f_bfree * stats.f_bsize, available = stats.f_bavail * stats.f_bsize;
                result = @{@"available":@YES, @"total":@(total), @"used":@(total - MIN(total, free)), @"available_bytes":@(available), @"percent":@(total ? 100.0 * (total - MIN(total, free)) / total : 0)};
            } else result = @{@"available":@NO, @"error":[NSString stringWithUTF8String:strerror(errno)]};
        } else result = @{@"available":@NO, @"error":@"Unknown sample"};
        NSData *data = [NSJSONSerialization dataWithJSONObject:result options:0 error:nil];
        return strdup([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
    }
}

static CBCentralManager *permissionBluetooth;
static CLLocationManager *permissionLocation;
NSDictionary *bb_system_permissions(NSString *request) {
    if ([request isEqual:@"bluetooth"]) permissionBluetooth = [[CBCentralManager alloc] initWithDelegate:nil queue:nil options:@{CBCentralManagerOptionShowPowerAlertKey:@NO}];
    if ([request isEqual:@"location"]) { permissionLocation = [CLLocationManager new]; [permissionLocation requestWhenInUseAuthorization]; }
    // The class query can run on workers without creating a run-loop-bound manager.
    #pragma clang diagnostic push
    #pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CLAuthorizationStatus location = [CLLocationManager authorizationStatus];
    #pragma clang diagnostic pop
    return @{@"bluetooth":bb_bool(CBManager.authorization == CBManagerAuthorizationAllowedAlways), @"bluetooth_status":@(CBManager.authorization),
        @"location":bb_bool(location == kCLAuthorizationStatusAuthorizedAlways), @"location_status":@(location)};
}
