#define BARBAR_THERMAL_TEST 1
#define BB_FAN_TIMEOUT 100
#import "../native/thermal.m"
#include <assert.h>
static NSMutableDictionary<NSNumber *,NSValue *> *registers;
static NSUInteger writes;
static BOOL rejectTarget;
static BOOL fakeSMC(BBKey *input,BBKey *output) {
    memset(output,0,sizeof(*output));
    NSValue *stored=registers[@(input->key)]; if (!stored) return NO;
    [stored getValue:output size:sizeof(*output)];
    if (input->command==6) {
        writes++;
        if (rejectTarget && input->key==fourCC(@"F0Tg")) return NO;
        registers[@(input->key)]=[NSValue valueWithBytes:input objCType:@encode(BBKey)];
    }
    return YES;
}
static void reg(NSString *key,NSString *type,double n) {
    BBKey value={.key=fourCC(key)}; value.info.type=fourCC(type); value.info.size=[type isEqual:@"ui8 "] ? 1 : [type isEqual:@"fpe2"] ? 2 : 4;
    assert(encode(&value,n)); registers[@(value.key)]=[NSValue valueWithBytes:&value objCType:@encode(BBKey)];
}
static void reset(void) {
    registers=[NSMutableDictionary new]; writes=0; rejectTarget=NO;
    reg(@"FNum",@"ui8 ",1); reg(@"F0md",@"ui8 ",0); reg(@"F0Mn",@"flt ",1350); reg(@"F0Mx",@"flt ",5349);
    reg(@"F0Ac",@"flt ",2000); reg(@"F0Tg",@"flt ",2000); reg(@"Tp00",@"flt ",45);
}
static void session(BOOL timeout) {
    reset(); stopping=0;
    int sockets[2]; assert(!socketpair(AF_UNIX,SOCK_STREAM,0,sockets));
    int peer=sockets[1];
    dispatch_semaphore_t done=dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^{ @autoreleasepool { assert(fanLoop(peer,1)==0); close(peer); dispatch_semaphore_signal(done); } });
    assert([receiveJSON(sockets[0],1000)[@"ready"] boolValue]);
    assert(sendJSON(sockets[0],@{@"command":@"set",@"fan":@0,@"rpm":@3000}));
    assert([receiveJSON(sockets[0],1000)[@"ok"] boolValue]);
    if (!timeout) close(sockets[0]);
    assert(dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC))==0);
    if (timeout) close(sockets[0]);
    assert(number(1,@"F0md")==0);
}
int main(void) { @autoreleasepool {
    reset(); NSDictionary *state=thermalRead(1); assert([state[@"temperature"] doubleValue]==45 && [state[@"fans"] count]==1 && writes==0);
    NSMutableDictionary *owned=[NSMutableDictionary new];
    for (NSDictionary *bad in @[@{@"fan":@0,@"rpm":@1349},@{@"fan":@0,@"rpm":@5350},@{@"fan":@8,@"rpm":@3000},@{@"fan":@0.5,@"rpm":@3000},@{@"fan":@0,@"rpm":@(NAN)},@{@"fan":@0,@"rpm":@"3000"}]) assert(setFan(1,bad,owned)!=nil);
    assert(writes==0 && !owned.count);
    assert(setFan(1,@{@"fan":@0,@"rpm":@3000},owned)==nil && owned.count==1);
    assert(number(1,@"F0md")==1 && number(1,@"F0Tg")==3000);
    assert(restore(1,owned) && !owned.count && number(1,@"F0md")==0);
    rejectTarget=YES; assert(setFan(1,@{@"fan":@0,@"rpm":@3000},owned)!=nil); assert(number(1,@"F0md")==0);
    reset(); reg(@"Tp00",@"flt ",95); assert(setFan(1,@{@"fan":@0,@"rpm":@3000},owned)!=nil && writes==0);
    reset(); [registers removeObjectForKey:@(fourCC(@"Tp00"))]; assert(setFan(1,@{@"fan":@0,@"rpm":@3000},owned)!=nil && writes==0);
    reset(); reg(@"F0md",@"ui8 ",1); assert(setFan(1,@{@"fan":@0,@"rpm":@3000},owned)!=nil && writes==0);
    reset(); reg(@"F0md",@"ui8 ",3); assert(setFan(1,@{@"fan":@0,@"rpm":@3000},owned)!=nil && writes==0);
    reset(); reg(@"F0Tg",@"fpe2",1400); assert(number(1,@"F0Tg")==1400); assert(setFan(1,@{@"fan":@0,@"rpm":@2000},owned)==nil); assert(restore(1,owned));
    BBKey signedTemp={.info={.size=2,.type=fourCC(@"sp78")},.bytes={0xff,0x80}}; assert(decode(signedTemp)==-0.5);
    session(NO); session(YES);
    puts("Thermal checks passed: decoding, automatic default, bounds, failures, heat/sensor guards, other-app ownership, disconnect and heartbeat timeout restoration.");
} }
