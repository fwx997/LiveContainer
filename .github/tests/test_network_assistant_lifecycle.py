"""Execute the host's real asynchronous assistant request on the macOS runtime."""
from pathlib import Path
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from test_background_refresh import production_method

ROOT = Path(__file__).resolve().parents[2]
PROGRAM = r'''
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import <objc/runtime.h>

typedef NSInteger UIApplicationState;
enum { UIApplicationStateActive = 0, UIApplicationStateBackground = 2 };
static NSURL *folder;
static NSString *mode = @"verified";
static NSUInteger opens = 0;
static NSUInteger completions = 0;
static NSString *const helperName = @"三合一网络助手";
static NSString *const helperProtocol = @"lc-network-v1";

@interface UIApplication : NSObject
@property(nonatomic) UIApplicationState applicationState;
+ (instancetype)sharedApplication;
- (void)openURL:(NSURL *)url options:(NSDictionary *)options completionHandler:(void (^)(BOOL))completion;
@end

@interface LCNetworkAssistant : NSObject
+ (NSURL *)receiptDirectory;
+ (NSString *)callbackScheme;
+ (BOOL)foreground;
+ (void)run:(NSString *)operation completion:(void (^)(NSString *, NSString *))completion;
+ (void)begin:(NSString *)operation completion:(void (^)(NSString *, NSString *))completion;
+ (void)poll:(id)request;
+ (void)finish:(id)request status:(NSString *)status message:(NSString *)message;
+ (NSURL *)launchURL:(NSString *)operation scheme:(NSString *)scheme token:(NSString *)token;
+ (BOOL)handleCallback:(NSURL *)url;
+ (void)recordCallback:(NSURL *)url;
+ (BOOL)isMissingMessage:(NSString *)message;
@end

// REQUEST
static LCNetworkAssistantRequest *currentRequest;
@implementation LCNetworkAssistant
+ (NSURL *)receiptDirectory { return folder; }
+ (NSString *)callbackScheme { return @"livecontainer2"; }
// METHODS
@end

@implementation UIApplication
+ (instancetype)sharedApplication {
    static UIApplication *app;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ app = [UIApplication new]; });
    return app;
}
- (void)openURL:(NSURL *)url options:(NSDictionary *)options completionHandler:(void (^)(BOOL))completion {
    opens++;
    puts("NATIVE_OPEN_REACHED"); fflush(stdout);
    if ([mode isEqual:@"rejected"]) { completion(NO); return; }
    if ([mode isEqual:@"timeout"]) {
        currentRequest.deadline = [NSDate dateWithTimeIntervalSinceNow:-1];
        completion(YES);
        return;
    }
    NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    NSMutableDictionary *query = [NSMutableDictionary dictionary];
    for (NSURLQueryItem *item in parts.queryItems) query[item.name] = item.value;
    NSCAssert([query[@"name"] isEqual:helperName], @"Wrong helper");
    NSDictionary *input = [NSJSONSerialization JSONObjectWithData:[query[@"text"] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    NSString *receipt = [query[@"x-success"] stringByAppendingString:@"&result=lc-network-v1%3Acheck"];
    NSCAssert([input[@"operation"] isEqual:@"check"], @"Unexpected radio operation");
    NSCAssert(currentRequest.file && currentRequest.deadline && currentRequest.timer, @"Request lost owned state");
    completion(YES);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [LCNetworkAssistant handleCallback:[NSURL URLWithString:receipt]];
    });
}
@end

static void verifyFinished(NSString *expected, NSString *actual) {
    NSCAssert([actual isEqual:expected], @"Unexpected result %@ instead of %@", actual, expected);
    completions++;
    NSCAssert(currentRequest == nil, @"Request is still retained");
    NSCAssert([NSFileManager.defaultManager contentsOfDirectoryAtURL:folder includingPropertiesForKeys:nil options:0 error:nil].count == 0,
              @"Completed request file remains");
}

static void runCase(NSUInteger index) {
    NSArray *cases = @[@"verified", @"rejected", @"timeout", @"verified"];
    if (index == cases.count) {
        NSCAssert(opens == cases.count && completions == cases.count, @"Request was lost or duplicated");
        puts("NATIVE_LIFECYCLE_PASSED"); fflush(stdout); exit(0);
    }
    mode = cases[index];
    NSString *expected = [mode isEqual:@"rejected"] ? @"unavailable" : mode;
    // Start from a background task as SideStore does near the end of refresh.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            [LCNetworkAssistant run:@"check" completion:^(NSString *status, NSString *message) {
                verifyFinished(expected, status);
                dispatch_async(dispatch_get_main_queue(), ^{ runCase(index + 1); });
            }];
        }
    });
}

int main(int argc, char **argv) { @autoreleasepool {
    folder = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]];
    for (NSString *name in @[@"file", @"deadline", @"timer"]) {
        objc_property_t property = class_getProperty(LCNetworkAssistantRequest.class, name.UTF8String);
        printf("PROPERTY %s %s\n", name.UTF8String, property_getAttributes(property));
    }
    fflush(stdout);
    runCase(0);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ exit(93); });
    dispatch_main();
} }
'''


def execute(source):
    start = source.index('@interface LCNetworkAssistantRequest')
    end = source.index('@end', source.index('@implementation LCNetworkAssistantRequest', start)) + len('@end')
    request = source[start:end]
    signatures = ['+ (BOOL)foreground', '+ (void)run:', '+ (void)begin:', '+ (NSURL *)launchURL:',
                  '+ (BOOL)handleCallback:', '+ (void)recordCallback:', '+ (BOOL)isMissingMessage:',
                  '+ (void)poll:', '+ (void)finish:']
    methods = '\n'.join(production_method(source, key) for key in signatures)
    with tempfile.TemporaryDirectory(prefix='network-helper-lifecycle-') as name:
        root = Path(name)
        program = root / 'main.m'
        program.write_text(PROGRAM.replace('// REQUEST', request).replace('// METHODS', methods), encoding='utf-8')
        binary = root / 'verify'
        subprocess.run(['clang', '-fobjc-arc', '-fblocks', '-framework', 'Foundation', '-O1',
                        str(program), '-o', str(binary)], check=True, timeout=60)
        receipts = root / 'receipts'
        receipts.mkdir()
        return subprocess.run([str(binary), str(receipts)], capture_output=True, text=True, timeout=15)


class NetworkAssistantLifecycleTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == 'darwin' and shutil.which('clang'), 'Native Apple runtime required')
    def test_start_callback_reject_timeout_and_repeated_request(self):
        result = execute((ROOT / 'LiveContainer/LCNetworkAssistant.m').read_text(encoding='utf-8'))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('NATIVE_LIFECYCLE_PASSED', result.stdout)


if __name__ == '__main__':
    if '--inspect-baseline' in sys.argv:
        result = execute(Path(sys.argv[-1]).read_text(encoding='utf-8'))
        output = ROOT / 'build/network-assistant-baseline.json'
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps({'returncode': result.returncode, 'stdout': result.stdout, 'stderr': result.stderr}, indent=2))
        print(result.stdout, result.stderr, 'BASELINE_EXIT', result.returncode)
    else:
        unittest.main()
