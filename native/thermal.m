#import "thermal.h"
#import <IOKit/IOKitLib.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <sys/stat.h>
#import <poll.h>
#import <signal.h>
#import <unistd.h>
#import <fcntl.h>
#import <mach-o/dyld.h>

// AppleSMC user-client wire layout; protocol references are in docs/plugins.md.
typedef struct {
    uint32_t key;
    uint8_t version[6];
    uint16_t powerVersion, powerLength;
    uint32_t cpuLimit, gpuLimit, memoryLimit;
    struct { uint32_t size, type; uint8_t attributes; } info;
    uint8_t result, status, command;
    uint32_t index;
    uint8_t bytes[32];
} BBKey;
_Static_assert(sizeof(BBKey)==80, "SMC wire layout");
static uint32_t fourCC(NSString *s) {
    const unsigned char *p=(const unsigned char *)s.UTF8String;
    return strlen((const char *)p)==4 ? ((uint32_t)p[0]<<24)|((uint32_t)p[1]<<16)|((uint32_t)p[2]<<8)|p[3] : 0;
}
static io_connect_t smcOpen(void) {
    io_service_t service=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("AppleSMC"));
    io_connect_t connection=0;
    if (service) { if (IOServiceOpen(service,mach_task_self(),0,&connection)!=KERN_SUCCESS) connection=0; IOObjectRelease(service); }
    return connection;
}
#ifdef BARBAR_THERMAL_TEST
static BOOL fakeSMC(BBKey *input, BBKey *output);
#endif
static BOOL smcCall(io_connect_t connection, BBKey *input, BBKey *output) {
#ifdef BARBAR_THERMAL_TEST
    return fakeSMC(input,output);
#endif
    size_t size=sizeof(*output); memset(output,0,size);
    return connection && IOConnectCallStructMethod(connection,2,input,sizeof(*input),output,&size)==KERN_SUCCESS && size==sizeof(*output) && !output->result;
}
static BOOL smcRead(io_connect_t connection, NSString *name, BBKey *value) {
    BBKey input={.key=fourCC(name),.command=9}, info;
    if (!input.key || !smcCall(connection,&input,&info) || !info.info.size || info.info.size>32) return NO;
    input.info=info.info; input.command=5;
    if (!smcCall(connection,&input,value)) return NO;
    value->info=info.info; return YES;
}
static double decode(BBKey value) {
    uint32_t type=value.info.type;
    if (type==fourCC(@"flt ") && value.info.size==4) { float f; memcpy(&f,value.bytes,4); return f; }
    if (type==fourCC(@"sp78") && value.info.size==2) return (int16_t)((value.bytes[0]<<8)|value.bytes[1])/256.;
    if (type==fourCC(@"fpe2") && value.info.size==2) return ((value.bytes[0]<<8)|value.bytes[1])/4.;
    if (type==fourCC(@"ui8 ") && value.info.size==1) return value.bytes[0];
    if (type==fourCC(@"ui16") && value.info.size==2) return (value.bytes[0]<<8)|value.bytes[1];
    return NAN;
}
static double number(io_connect_t connection, NSString *name) { BBKey value; return smcRead(connection,name,&value) ? decode(value) : NAN; }
static BOOL encode(BBKey *value, double number) {
    if (!isfinite(number) || number<0) return NO;
    if (value->info.type==fourCC(@"flt ") && value->info.size==4 && number<=20000) { float f=number; memcpy(value->bytes,&f,4); return YES; }
    if (value->info.type==fourCC(@"fpe2") && value->info.size==2 && number<=16383) { unsigned n=lround(number*4); value->bytes[0]=n>>8; value->bytes[1]=n&255; return YES; }
    if (value->info.type==fourCC(@"ui8 ") && value->info.size==1 && number<=255 && floor(number)==number) { value->bytes[0]=number; return YES; }
    return NO;
}
static BOOL smcWrite(io_connect_t connection, NSString *name, double value) {
    BBKey input, output;
    if (!smcRead(connection,name,&input) || !encode(&input,value)) return NO;
    input.key=fourCC(name); input.command=6;
    return smcCall(connection,&input,&output);
}
static NSArray *cpuKeys(void) {
    // Known CPU die/core keys only; don't average GPU or proximity sensors into CPU temperature.
    return @[@"TC0D",@"TCAD",@"TC0E",@"Tp00",@"Tp04",@"Tp08",@"Tp0C",@"Tp0G",@"Tp0K",
        @"Tp0O",@"Tp0R",@"Tp0U",@"Tp0X",@"Tp0a",@"Tp0d",@"Tp0g",@"Tp0j",@"Tp0m",@"Tp0p",@"Tp0u",@"Tp0y",
        @"Tp01",@"Tp05",@"Tp09",@"Tp0D",@"Tp0V",@"Tp0Y",@"Tp0b",@"Tp0e",@"Tp0f",@"Tp0h",@"Tp0t",@"Tp0z",
        @"Tp1h",@"Tp1t",@"Tp1p",@"Tp1l",@"Te05",@"Te09",@"Te0H",@"Te0L",@"Te0P",@"Te0S",
        @"Tf04",@"Tf09",@"Tf0A",@"Tf0B",@"Tf0D",@"Tf0E",@"Tf44",@"Tf49",@"Tf4A",@"Tf4B",@"Tf4D",@"Tf4E"];
}
static BOOL validTemperature(double n) { return isfinite(n) && n>0 && n<130; }
static BOOL validRange(double minimum,double maximum) { return isfinite(minimum) && isfinite(maximum) && minimum>=500 && maximum>minimum && maximum<=20000; }
static NSDictionary *thermalRead(io_connect_t connection) {
    NSMutableDictionary *result=[@{@"available":@(connection!=0)} mutableCopy];
    double total=0, hottest=0; NSUInteger count=0;
    for (NSString *key in cpuKeys()) {
        double n=number(connection,key);
        if (validTemperature(n)) { total+=n; hottest=MAX(hottest,n); count++; }
    }
    if (count) { result[@"temperature"]=@(total/count); result[@"hottest"]=@(hottest); }
    NSMutableArray *fans=[NSMutableArray new];
    double fanCount=number(connection,@"FNum");
    if (isfinite(fanCount) && fanCount>=0 && fanCount<=8 && floor(fanCount)==fanCount) {
        for (NSUInteger i=0;i<(NSUInteger)fanCount;i++) {
            NSString *modeKey=[NSString stringWithFormat:@"F%luMd",(unsigned long)i];
            double mode=number(connection,modeKey);
            if (!isfinite(mode)) { modeKey=[NSString stringWithFormat:@"F%lumd",(unsigned long)i]; mode=number(connection,modeKey); }
            double actual=number(connection,[NSString stringWithFormat:@"F%luAc",(unsigned long)i]);
            double minimum=number(connection,[NSString stringWithFormat:@"F%luMn",(unsigned long)i]);
            double maximum=number(connection,[NSString stringWithFormat:@"F%luMx",(unsigned long)i]);
            double target=number(connection,[NSString stringWithFormat:@"F%luTg",(unsigned long)i]);
            NSMutableDictionary *fan=[@{@"id":@(i),@"name":[NSString stringWithFormat:@"Fan %lu",(unsigned long)i+1],@"mode_key":modeKey,
                @"controllable":@(validRange(minimum,maximum) && isfinite(mode) && (mode==0 || mode==1) && isfinite(target))} mutableCopy];
            if (isfinite(actual) && actual>=0 && actual<=25000) fan[@"rpm"]=@(actual);
            if (isfinite(minimum)) fan[@"minimum"]=@(minimum);
            if (isfinite(maximum)) fan[@"maximum"]=@(maximum);
            if (isfinite(target)) fan[@"target"]=@(target);
            if (isfinite(mode)) fan[@"mode"]=@(mode);
            [fans addObject:fan];
        }
    }
    result[@"fans"]=fans;
    if (!connection) result[@"error"]=@"Temperature sensors are unavailable on this Mac.";
    return result;
}
NSDictionary *bb_thermal_read(void) {
    static NSDictionary *cached; static NSTimeInterval sampled; static BOOL busy;
    @synchronized(NSProcessInfo.processInfo) {
        NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
        if (!busy && (!cached || now-sampled>=2)) {
            busy=YES;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
                io_connect_t connection=smcOpen(); NSDictionary *value=thermalRead(connection); if (connection) IOServiceClose(connection);
                @synchronized(NSProcessInfo.processInfo) { cached=value; sampled=NSProcessInfo.processInfo.systemUptime; busy=NO; }
            });
        }
        return cached ?: @{@"available":@NO,@"fans":@[],@"loading":@YES};
    }
}

// The helper accepts only bounded fan targets and restores only fans it took over.
static BOOL restore(io_connect_t connection, NSMutableDictionary *owned) {
    BOOL ok=YES;
    for (NSNumber *fan in owned.allKeys.copy) {
        NSString *key=owned[fan];
        BOOL wrote=smcWrite(connection,key,0);
        double mode=number(connection,key);
        if (wrote && (mode==0 || mode==3)) [owned removeObjectForKey:fan]; else ok=NO;
    }
    return ok;
}
static NSString *setFan(io_connect_t connection, NSDictionary *request, NSMutableDictionary *owned) {
    id fanID=request[@"fan"], rpm=request[@"rpm"];
    if (![fanID isKindOfClass:NSNumber.class] || ![rpm isKindOfClass:NSNumber.class] || !isfinite([fanID doubleValue]) || [fanID doubleValue]!=[fanID integerValue]) return @"Invalid fan target.";
    NSDictionary *state=thermalRead(connection); NSArray *fans=state[@"fans"];
    NSInteger index=[fanID integerValue]; double target=[rpm doubleValue];
    if (index<0 || index>=(NSInteger)fans.count || !isfinite(target)) return @"Invalid fan target.";
    NSDictionary *fan=fans[index];
    if (![fan[@"controllable"] boolValue]) return @"This Mac does not support direct manual fan control.";
    if (![state[@"hottest"] isKindOfClass:NSNumber.class] || [state[@"hottest"] doubleValue]>=90 || NSProcessInfo.processInfo.thermalState>=NSProcessInfoThermalStateSerious) return @"Automatic cooling is required at the current temperature.";
    if (target<[fan[@"minimum"] doubleValue] || target>[fan[@"maximum"] doubleValue]) return @"Choose a speed within this fan's supported range.";
    if ([fan[@"mode"] intValue]==1 && !owned[@(index)]) return @"Another app is controlling this fan. Return it to automatic first.";
    NSString *key=fan[@"mode_key"]; owned[@(index)]=key;
    BOOL wrote=smcWrite(connection,key,1) && smcWrite(connection,[NSString stringWithFormat:@"F%ldTg",(long)index],target);
    double actualTarget=number(connection,[NSString stringWithFormat:@"F%ldTg",(long)index]);
    if (!wrote || number(connection,key)!=1 || !isfinite(actualTarget) || fabs(actualTarget-target)>2) {
        restore(connection,owned); return @"The Mac rejected the fan target. Automatic control was requested.";
    }
    return nil;
}
static BOOL sendJSON(int fd,NSDictionary *value) {
    NSMutableData *data=[[NSJSONSerialization dataWithJSONObject:value options:0 error:nil] mutableCopy];
    [data appendBytes:"\n" length:1];
    const char *p=data.bytes; size_t left=data.length;
    while (left) { ssize_t n=send(fd,p,left,0); if (n<0 && errno==EINTR) continue; if (n<=0) return NO; p+=n; left-=n; }
    return YES;
}
static NSDictionary *receiveJSON(int fd,int milliseconds) {
    NSMutableData *data=[NSMutableData new];
    NSTimeInterval deadline=NSProcessInfo.processInfo.systemUptime+milliseconds/1000.;
    while (data.length<1024) {
        int remaining=MAX(0,(deadline-NSProcessInfo.processInfo.systemUptime)*1000);
        struct pollfd p={.fd=fd,.events=POLLIN}; if (poll(&p,1,remaining)<=0) return nil;
        char c; if (recv(fd,&c,1,0)!=1) return nil;
        if (c=='\n') { id value=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]; return [value isKindOfClass:NSDictionary.class] ? value : nil; }
        [data appendBytes:&c length:1];
    }
    return nil;
}
static volatile sig_atomic_t stopping;
static void stopHelper(int signalNumber) { stopping=1; }
#ifndef BB_FAN_TIMEOUT
#define BB_FAN_TIMEOUT 6000
#endif
static int fanLoop(int fd,io_connect_t connection) {
    NSMutableDictionary *owned=[NSMutableDictionary new];
    BOOL restoring=NO;
    sendJSON(fd,@{@"ready":@YES});
    while (!stopping) { @autoreleasepool {
        NSDictionary *request=receiveJSON(fd,BB_FAN_TIMEOUT); if (!request) break;
        NSString *command=request[@"command"], *error=nil;
        if ([command isEqual:@"set"]) { error=restoring ? @"Restoring automatic cooling; retry once complete." : setFan(connection,request,owned); if (error && owned.count) restoring=YES; }
        else if ([command isEqual:@"auto"]) restoring=YES;
        else if (![command isEqual:@"ping"]) break;
        if (owned.count) {
            NSDictionary *state=thermalRead(connection);
            if (![state[@"hottest"] isKindOfClass:NSNumber.class] || [state[@"hottest"] doubleValue]>=90 || NSProcessInfo.processInfo.thermalState>=NSProcessInfoThermalStateSerious) {
                restoring=YES; error=@"Automatic cooling requested because of temperature or sensor availability.";
            }
        }
        if (restoring) { if (restore(connection,owned)) restoring=NO; else error=@"Automatic control could not be confirmed; the helper is retrying."; }
        if (!sendJSON(fd,error ? @{@"error":error,@"manual":@(owned.count>0)} : @{@"ok":@YES,@"manual":@(owned.count>0)})) break;
    } }
    BOOL restored=NO;
    for (int attempt=0;attempt<3 && !(restored=restore(connection,owned));attempt++) usleep(100000);
    return restored ? 0 : 1;
}
int barbar_fan_session(const char *path) {
    if (geteuid()!=0 || !path || strlen(path)>=sizeof(((struct sockaddr_un *)0)->sun_path)) return 1;
    struct stat info;
    if (lstat(path,&info) || !S_ISSOCK(info.st_mode) || info.st_uid==0 || (info.st_mode&0777)!=0600) return 1;
    int fd=socket(AF_UNIX,SOCK_STREAM,0); if (fd<0) return 1;
    fcntl(fd,F_SETFD,FD_CLOEXEC);
    int yes=1; setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof(yes));
    struct timeval timeout={.tv_sec=2}; setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&timeout,sizeof(timeout));
    struct sockaddr_un address={.sun_family=AF_UNIX}; strlcpy(address.sun_path,path,sizeof(address.sun_path));
    uid_t uid; gid_t gid;
    if (connect(fd,(struct sockaddr *)&address,sizeof(address)) || getpeereid(fd,&uid,&gid) || uid!=info.st_uid) { close(fd); return 1; }
    io_connect_t connection=smcOpen();
    if (!connection) { sendJSON(fd,@{@"error":@"Could not open the fan controller."}); close(fd); return 1; }
    signal(SIGTERM,stopHelper); signal(SIGINT,stopHelper); signal(SIGHUP,stopHelper);
    int result=fanLoop(fd,connection);
    IOServiceClose(connection); close(fd); return result;
}

static dispatch_queue_t controlQueue(void) {
    static dispatch_queue_t queue; static dispatch_once_t once;
    dispatch_once(&once,^{ queue=dispatch_queue_create("io.barbar.fans",DISPATCH_QUEUE_SERIAL); }); return queue;
}
static int controlFD=-1;
static BOOL controlPending, controlConnected;
static NSUInteger controlGeneration;
static NSString *controlError;
static void controlState(BOOL connected,BOOL pending,NSString *error) {
    @synchronized(NSProcessInfo.processInfo) { controlConnected=connected; controlPending=pending; controlError=error; }
}
NSDictionary *bb_fan_control_state(void) {
    @synchronized(NSProcessInfo.processInfo) { return @{@"connected":@(controlConnected),@"pending":@(controlPending),@"error":controlError ?: @""}; }
}
static void disconnectControl(void) { if (controlFD>=0) { close(controlFD); controlFD=-1; } }
static NSString *exchange(NSDictionary *request) {
    if (controlFD<0 || !sendJSON(controlFD,request)) { disconnectControl(); return @"Fan control disconnected. The helper will restore automatic cooling."; }
    NSDictionary *reply=receiveJSON(controlFD,3000);
    if (!reply) { disconnectControl(); return @"Fan control stopped responding. The helper will restore automatic cooling."; }
    return [reply[@"error"] isKindOfClass:NSString.class] ? reply[@"error"] : [reply[@"ok"] boolValue] ? nil : @"Unexpected fan controller response.";
}
static NSString *shellQuote(NSString *s) { return [NSString stringWithFormat:@"'%@'",[s stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]]; }
static BOOL cancelled(NSUInteger generation) { @synchronized(NSProcessInfo.processInfo) { return generation!=controlGeneration; } }
static NSString *connectControl(NSUInteger generation) {
    if (controlFD>=0) return nil;
    char directory[]="/tmp/barbar-fans.XXXXXX";
    if (!mkdtemp(directory)) return @"Could not create the fan-control session.";
    NSString *folder=[NSString stringWithUTF8String:directory], *path=[folder stringByAppendingPathComponent:@"control.sock"];
    int server=socket(AF_UNIX,SOCK_STREAM,0); if (server>=0) fcntl(server,F_SETFD,FD_CLOEXEC); NSString *error=nil;
    struct sockaddr_un address={.sun_family=AF_UNIX}; strlcpy(address.sun_path,path.fileSystemRepresentation,sizeof(address.sun_path));
    if (server<0 || bind(server,(struct sockaddr *)&address,sizeof(address)) || chmod(path.fileSystemRepresentation,0600) || listen(server,1)) error=@"Could not open the fan-control session.";
    NSTask *task=nil;
    if (!error) {
        uint32_t size=0; _NSGetExecutablePath(NULL,&size); NSMutableData *buffer=[NSMutableData dataWithLength:size];
        _NSGetExecutablePath(buffer.mutableBytes,&size);
        NSString *executable=[[NSString stringWithUTF8String:buffer.bytes] stringByResolvingSymlinksInPath];
        NSString *command=[NSString stringWithFormat:@"%@ native-fan-session %@",shellQuote(executable),shellQuote(path)];
        NSString *literal=[[[[command stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"] stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""] stringByReplacingOccurrencesOfString:@"\n" withString:@"\\n"] stringByReplacingOccurrencesOfString:@"\r" withString:@"\\r"];
        task=[NSTask new]; task.executableURL=[NSURL fileURLWithPath:@"/usr/bin/osascript"];
        task.arguments=@[@"-e",[NSString stringWithFormat:@"do shell script \"%@\" with administrator privileges",literal]];
        task.standardOutput=NSFileHandle.fileHandleWithNullDevice; task.standardError=NSFileHandle.fileHandleWithNullDevice;
        NSError *launchError; if (![task launchAndReturnError:&launchError]) error=launchError.localizedDescription;
        NSTimeInterval deadline=NSProcessInfo.processInfo.systemUptime+120;
        while (!error && controlFD<0 && !cancelled(generation) && NSProcessInfo.processInfo.systemUptime<deadline) {
            struct pollfd p={.fd=server,.events=POLLIN};
            if (poll(&p,1,100)>0) {
                int client=accept(server,NULL,NULL); uid_t uid; gid_t gid;
                if (client>=0 && !getpeereid(client,&uid,&gid) && uid==0) {
                    fcntl(client,F_SETFD,FD_CLOEXEC);
                    int yes=1; setsockopt(client,SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof(yes));
                    struct timeval timeout={.tv_sec=2}; setsockopt(client,SOL_SOCKET,SO_SNDTIMEO,&timeout,sizeof(timeout));
                    NSDictionary *ready=receiveJSON(client,3000);
                    if ([ready[@"ready"] boolValue]) controlFD=client;
                    else { close(client); error=@"The fan controller could not start."; }
                } else if (client>=0) close(client);
            }
            if (!task.running && controlFD<0) error=@"Fan control was not authorized. Fans remain under their existing control.";
        }
        if (controlFD<0 && !error) error=@"Fan-control authorization was cancelled or timed out.";
    }
    if (server>=0) close(server); unlink(path.fileSystemRepresentation); rmdir(directory);
    if (error && task.running) [task terminate];
    return error;
}
static void watchControl(void) {
    static dispatch_once_t once;
    dispatch_once(&once,^{
        dispatch_async(dispatch_get_main_queue(),^{
            [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *timer) {
                dispatch_async(controlQueue(),^{
                    if (controlFD<0) return;
                    NSString *error=exchange(@{@"command":@"ping"});
                    if (error) controlState(controlFD>=0,NO,error);
                });
            }];
            [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceWillSleepNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { bb_fans_close(); }];
            [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillTerminateNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { bb_fans_close(); }];
        });
    });
}
void bb_fan_set(NSInteger fan,double rpm,void (^completion)(NSString *)) {
    NSUInteger generation;
    @synchronized(NSProcessInfo.processInfo) {
        if (controlPending) { completion(@"A fan-control request is already in progress."); return; }
        controlPending=YES; controlError=nil; generation=controlGeneration;
    }
    watchControl();
    dispatch_async(controlQueue(),^{
        NSString *error=connectControl(generation);
        if (!error && !cancelled(generation)) error=exchange(@{@"command":@"set",@"fan":@(fan),@"rpm":@(rpm)});
        if (cancelled(generation)) { disconnectControl(); error=@"Fan-control request cancelled."; }
        controlState(controlFD>=0,NO,error);
        dispatch_async(dispatch_get_main_queue(),^{ completion(error); });
    });
}
void bb_fans_automatic(void (^completion)(NSString *)) {
    @synchronized(NSProcessInfo.processInfo) { controlGeneration++; }
    dispatch_async(controlQueue(),^{
        NSString *error=controlFD>=0 ? exchange(@{@"command":@"auto"}) : nil;
        // Keep the helper alive to retry restoration if the hardware temporarily rejects it.
        if (!error) disconnectControl();
        controlState(controlFD>=0,NO,error);
        dispatch_async(dispatch_get_main_queue(),^{ completion(error); });
    });
}
void bb_fans_close(void) { bb_fans_automatic(^(NSString *error) {}); }
