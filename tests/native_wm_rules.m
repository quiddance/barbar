#import <AppKit/AppKit.h>
#import "../native/wm_window_rules.h"
#include <assert.h>
int main(void){@autoreleasepool{
    NSData *data=[NSData dataWithContentsOfFile:@"tests/fixtures/wm-window-rules.json"];
    NSDictionary *fixture=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];assert(fixture);
    NSUInteger failures=0;
    for(NSDictionary *test in fixture[@"cases"]){
        BBWMWindowKind kind=classifyWindow(test[@"app"],test[@"info"]);
        NSString *actual=@[@"popup",@"window",@"dialog"][kind];
        if(![actual isEqual:test[@"expected"]]){fprintf(stderr,"%s: expected %s, got %s\n",[test[@"case"] UTF8String],[test[@"expected"] UTF8String],actual.UTF8String);failures++;}
    }
    assert(failures==0);
    printf("Window classification checks passed: %lu upstream application/window cases\n",(unsigned long)[fixture[@"cases"] count]);
}return 0;}
