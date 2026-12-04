"""Run the production receipt parser across real shared files on macOS."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from test_background_refresh import production_method

ROOT = Path(__file__).resolve().parents[2]

PROGRAM = r'''
#import <Foundation/Foundation.h>
static NSURL *folder;
static NSString *const helperName = @"三合一网络助手";
static NSString *const helperProtocol = @"lc-network-v1";
@interface LCNetworkAssistant : NSObject
+ (NSURL *)receiptDirectory;
+ (void)recordCallback:(NSURL *)url;
+ (BOOL)isMissingMessage:(NSString *)message;
+ (NSURL *)launchURL:(NSString *)operation scheme:(NSString *)scheme token:(NSString *)token;
@end
@implementation LCNetworkAssistant
+ (NSURL *)receiptDirectory { return folder; }
// METHODS
@end

static NSURL *pending(NSString *token) {
    NSURL *file = [folder URLByAppendingPathComponent:[token stringByAppendingPathExtension:@"plist"]];
    [@{@"scheme": @"livecontainer2", @"operation": @"check", @"created": NSDate.date} writeToURL:file atomically:YES];
    return file;
}
static NSURL *callback(NSString *scheme, NSString *token, NSString *outcome, NSString *key, NSString *value) {
    NSURLComponents *url = [NSURLComponents new];
    url.scheme = scheme; url.host = @"network-assistant"; url.path = [@"/" stringByAppendingString:outcome];
    url.queryItems = @[[NSURLQueryItem queryItemWithName:@"token" value:token], [NSURLQueryItem queryItemWithName:key value:value]];
    return url.URL;
}
int main(int argc, char **argv) { @autoreleasepool {
    folder = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]];
    NSString *token = NSUUID.UUID.UUIDString;
    NSURL *file = pending(token);
    [LCNetworkAssistant recordCallback:callback(@"wrong", token, @"success", @"result", @"lc-network-v1:check")];
    NSCAssert(![NSDictionary dictionaryWithContentsOfURL:file][@"status"], @"Wrong host accepted");
    [LCNetworkAssistant recordCallback:callback(@"livecontainer2", NSUUID.UUID.UUIDString, @"success", @"result", @"lc-network-v1:check")];
    NSCAssert(![NSDictionary dictionaryWithContentsOfURL:file][@"status"], @"Wrong token accepted");
    [LCNetworkAssistant recordCallback:callback(@"livecontainer2", token, @"success", @"result", @"lc-network-v1:check")];
    NSCAssert([[NSDictionary dictionaryWithContentsOfURL:file][@"status"] isEqual:@"verified"], @"Helper was not detected");
    [LCNetworkAssistant recordCallback:callback(@"livecontainer2", token, @"cancel", @"result", @"")];
    NSCAssert([[NSDictionary dictionaryWithContentsOfURL:file][@"status"] isEqual:@"verified"], @"Replay changed receipt");
    pending(token);
    [LCNetworkAssistant recordCallback:callback(@"livecontainer2", token, @"success", @"result", @"lc-network-v0:check")];
    NSCAssert([[NSDictionary dictionaryWithContentsOfURL:file][@"status"] isEqual:@"incompatible"], @"Wrong helper version accepted");
    pending(token);
    [LCNetworkAssistant recordCallback:callback(@"livecontainer2", token, @"error", @"errorMessage", @"找不到快捷指令“三合一网络助手”。")];
    NSCAssert([[NSDictionary dictionaryWithContentsOfURL:file][@"status"] isEqual:@"missing"], @"Missing helper not identified");
    pending(token);
    [LCNetworkAssistant recordCallback:callback(@"livecontainer2", token, @"error", @"errorMessage", @"网络助手无法连接网络")];
    NSCAssert([[NSDictionary dictionaryWithContentsOfURL:file][@"status"] isEqual:@"error"], @"Execution error treated as absent");
    NSCAssert(![LCNetworkAssistant isMissingMessage:@"another file not found"], @"Unrelated error accepted");
    NSURL *launch = [LCNetworkAssistant launchURL:@"check" scheme:@"livecontainer2" token:token];
    NSURLComponents *parts = [NSURLComponents componentsWithURL:launch resolvingAgainstBaseURL:NO];
    NSMutableDictionary *query = [NSMutableDictionary dictionary];
    for (NSURLQueryItem *item in parts.queryItems) query[item.name] = item.value;
    NSCAssert([query[@"name"] isEqual:helperName], @"Wrong helper name");
    NSDictionary *input = [NSJSONSerialization JSONObjectWithData:[query[@"text"] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    NSCAssert([input[@"operation"] isEqual:@"check"] && [input[@"callback"] isEqual:@""], @"Detection changes radios");
    for (NSString *kind in @[@"success", @"cancel", @"error"]) {
        NSURLComponents *cb = [NSURLComponents componentsWithString:query[[@"x-" stringByAppendingString:kind]]];
        NSCAssert([cb.scheme isEqual:@"livecontainer2"] && [cb.host isEqual:@"network-assistant"], @"Wrong process route");
    }
    puts("Network assistant receipt, version, missing/cancel/error and host checks passed");
} return 0; }
'''


class NetworkAssistantTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin" and shutil.which("clang"), "macOS Foundation is required")
    def test_shared_receipt_and_detection(self):
        source = (ROOT / "LiveContainer/LCNetworkAssistant.m").read_text(encoding="utf8")
        methods = "\n".join(production_method(source, signature) for signature in [
            "+ (NSURL *)launchURL:", "+ (void)recordCallback:", "+ (BOOL)isMissingMessage:"])
        with tempfile.TemporaryDirectory(prefix="network-helper-test-") as name:
            root = Path(name)
            program = root / "main.m"
            program.write_text(PROGRAM.replace("// METHODS", methods), encoding="utf8")
            binary = root / "check"
            subprocess.run(["clang", "-fobjc-arc", "-fblocks", "-framework", "Foundation", str(program), "-o", str(binary)], check=True, timeout=60)
            subprocess.run([str(binary), str(root)], check=True, timeout=20)


if __name__ == "__main__":
    unittest.main()
