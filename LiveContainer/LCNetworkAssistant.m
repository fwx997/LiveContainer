#import "LCSharedUtils.h"
#import <UIKit/UIKit.h>

// A receipt in the app group reaches the original process even when a companion
// is running in LiveProcess. No callback starts another app or operation.
@interface LCNetworkAssistantRequest : NSObject
@property(nonatomic, strong) NSURL *file;
@property(nonatomic, strong) NSDate *deadline;
@property(nonatomic, copy) void (^completion)(NSString *, NSString *);
@property(nonatomic, strong) dispatch_source_t timer;
@end
@implementation LCNetworkAssistantRequest
@end

@implementation LCNetworkAssistant
static LCNetworkAssistantRequest *currentRequest;
static NSString *const helperName = @"三合一网络助手";
static NSString *const helperProtocol = @"lc-network-v1";

+ (BOOL)enabled {
    return [LCCombinedSettings.configuration[@"networkAssistantEnabled"] boolValue];
}

+ (NSURL *)receiptDirectory {
    return [[LCSharedUtils.appGroupPath URLByAppendingPathComponent:@"LiveContainer" isDirectory:YES]
            URLByAppendingPathComponent:@"NetworkAssistant" isDirectory:YES];
}

+ (NSString *)callbackScheme {
    NSArray *types = [LCSharedUtils.hostAppBundle objectForInfoDictionaryKey:@"CFBundleURLTypes"];
    return [types.firstObject[@"CFBundleURLSchemes"] firstObject];
}

+ (NSURL *)shortcutFileURL {
    NSURL *file = [LCSharedUtils.hostAppBundle.bundleURL URLByAppendingPathComponent:@"Recovery/三合一网络助手.shortcut"];
    return [NSFileManager.defaultManager fileExistsAtPath:file.path] ? file : nil;
}

+ (BOOL)foreground {
    return UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
}

+ (void)run:(NSString *)operation completion:(void (^)(NSString *, NSString *))completion {
    dispatch_async(dispatch_get_main_queue(), ^{ [self begin:operation completion:completion]; });
}

+ (void)begin:(NSString *)operation completion:(void (^)(NSString *, NSString *))completion {
    if (currentRequest) { completion(@"busy", @"网络助手正在处理另一个请求，请稍后重试。"); return; }
    if (![self foreground]) { completion(@"background", @"请回到应用前台再使用网络助手。"); return; }
    NSArray *allowed = @[@"check", @"tunnel-prepare", @"tunnel-restore", @"cellular-pause", @"cellular-restore"];
    if (![allowed containsObject:operation]) { completion(@"error", @"网络助手操作无效。"); return; }
    NSString *scheme = self.callbackScheme;
    NSURL *directory = self.receiptDirectory;
    if (!scheme.length || !directory) { completion(@"error", @"无法建立网络助手的返回通道。"); return; }
    NSError *error;
    if (![NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:&error]) {
        completion(@"error", error.localizedDescription); return;
    }
    NSString *token = NSUUID.UUID.UUIDString;
    NSURL *file = [directory URLByAppendingPathComponent:[token stringByAppendingPathExtension:@"plist"]];
    NSDictionary *record = @{@"scheme": scheme, @"operation": operation, @"created": NSDate.date};
    if (![record writeToURL:file atomically:YES]) { completion(@"error", @"无法保存本次网络助手请求。"); return; }
    LCNetworkAssistantRequest *request = [LCNetworkAssistantRequest new];
    request.file = file;
    request.deadline = [NSDate dateWithTimeIntervalSinceNow:60];
    request.completion = completion;
    currentRequest = request;
    request.timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(request.timer, DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC, 50 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(request.timer, ^{ [self poll:request]; });
    dispatch_resume(request.timer);
    NSURL *url = [self launchURL:operation scheme:scheme token:token];
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL opened) {
        if (!opened && currentRequest == request) {
            [self finish:request status:@"unavailable" message:@"无法打开系统快捷指令，请确认已安装“快捷指令”应用。"]; 
        }
    }];
}

+ (NSURL *)launchURL:(NSString *)operation scheme:(NSString *)scheme token:(NSString *)token {
    NSURLComponents *url = [NSURLComponents new];
    url.scheme = @"shortcuts"; url.host = @"x-callback-url"; url.path = @"/run-shortcut";
    NSData *input = [NSJSONSerialization dataWithJSONObject:@{@"operation": operation, @"callback": @""} options:0 error:nil];
    NSMutableArray *query = [@[[NSURLQueryItem queryItemWithName:@"name" value:helperName],
        [NSURLQueryItem queryItemWithName:@"input" value:@"text"],
        [NSURLQueryItem queryItemWithName:@"text" value:[[NSString alloc] initWithData:input encoding:NSUTF8StringEncoding]]] mutableCopy];
    for (NSString *status in @[@"success", @"cancel", @"error"]) {
        NSURLComponents *callback = [NSURLComponents new];
        callback.scheme = scheme; callback.host = @"network-assistant";
        callback.path = [@"/" stringByAppendingString:status];
        callback.queryItems = @[[NSURLQueryItem queryItemWithName:@"token" value:token]];
        [query addObject:[NSURLQueryItem queryItemWithName:[@"x-" stringByAppendingString:status] value:callback.URL.absoluteString]];
    }
    url.queryItems = query;
    return url.URL;
}

+ (BOOL)handleCallback:(NSURL *)url {
    if (![url.host.lowercaseString isEqualToString:@"network-assistant"]) return NO;
    @synchronized (self) { [self recordCallback:url]; }
    return YES;
}

+ (void)recordCallback:(NSURL *)url {
    NSURLComponents *parts = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    NSMutableDictionary *query = [NSMutableDictionary dictionary];
    for (NSURLQueryItem *item in parts.queryItems) {
        if (query[item.name]) return;
        if (item.value) query[item.name] = item.value;
    }
    NSUUID *token = [[NSUUID alloc] initWithUUIDString:query[@"token"]];
    if (!token || ![@[@"/success", @"/error", @"/cancel"] containsObject:parts.path]) return;
    NSURL *file = [self.receiptDirectory URLByAppendingPathComponent:[token.UUIDString stringByAppendingPathExtension:@"plist"]];
    NSMutableDictionary *record = [[NSDictionary dictionaryWithContentsOfURL:file] mutableCopy];
    NSDate *created = record[@"created"];
    if (!record || record[@"status"] || ![created isKindOfClass:NSDate.class] || -created.timeIntervalSinceNow > 120) return;
    if ([record[@"scheme"] caseInsensitiveCompare:parts.scheme ?: @""] != NSOrderedSame) return;
    NSString *status = [parts.path substringFromIndex:1];
    NSString *message = query[@"errorMessage"];
    if ([status isEqualToString:@"success"]) {
        NSString *expected = [NSString stringWithFormat:@"%@:%@", helperProtocol, record[@"operation"]];
        status = [query[@"result"] isEqualToString:expected] ? @"verified" : @"incompatible";
    }
    if ([status isEqualToString:@"error"] && [self isMissingMessage:message]) status = @"missing";
    record[@"status"] = status;
    if (message.length) record[@"message"] = [message substringToIndex:MIN(message.length, 500)];
    [record writeToURL:file atomically:YES];
}

+ (BOOL)isMissingMessage:(NSString *)message {
    NSString *lower = message.lowercaseString;
    BOOL namesShortcut = [message containsString:helperName] || [lower isEqualToString:@"shortcut not found"] ||
        [lower hasPrefix:@"the shortcut could not be found"] || [message hasPrefix:@"找不到快捷指令"] ||
        [message hasPrefix:@"未找到快捷指令"];
    if (!namesShortcut) return NO;
    for (NSString *part in @[@"could not be found", @"not found", @"doesn't exist", @"找不到", @"未找到", @"不存在"]) {
        if ([lower containsString:part]) return YES;
    }
    return NO;
}

+ (void)poll:(LCNetworkAssistantRequest *)request {
    if (currentRequest != request) return;
    NSDictionary *record = [NSDictionary dictionaryWithContentsOfURL:request.file];
    NSString *status = record[@"status"];
    if (status && [self foreground]) {
        [self finish:request status:status message:record[@"message"]]; return;
    }
    if (request.deadline.timeIntervalSinceNow <= 0) {
        [self finish:request status:@"timeout" message:@"未收到网络助手的完成结果。请返回应用后重试；这不表示助手未添加。"]; 
    }
}

+ (void)finish:(LCNetworkAssistantRequest *)request status:(NSString *)status message:(NSString *)message {
    if (currentRequest != request) return;
    currentRequest = nil;
    dispatch_source_cancel(request.timer);
    request.timer = nil;
    [NSFileManager.defaultManager removeItemAtURL:request.file error:nil];
    void (^completion)(NSString *, NSString *) = request.completion;
    request.completion = nil;
    completion(status, message);
}

+ (UIViewController *)presenter {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState != UISceneActivationStateForegroundActive || ![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (!window.isKeyWindow) continue;
            UIViewController *controller = window.rootViewController;
            while (controller.presentedViewController) controller = controller.presentedViewController;
            return controller;
        }
    }
    return nil;
}

+ (void)offerInstallation {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *presenter = self.presenter;
        if (!presenter) return;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"添加三合一网络助手"
            message:@"未找到对应快捷指令。安装包已附带助手，添加一次后可由三个应用和 Open Minis 共用。" preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"暂不添加" style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:@"添加快捷指令" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self presentShortcut];
        }]];
        [presenter presentViewController:alert animated:YES completion:nil];
    });
}

+ (void)presentShortcut {
    NSURL *file = self.shortcutFileURL;
    UIViewController *presenter = self.presenter;
    if (!file || !presenter) return;
    UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
    sheet.popoverPresentationController.sourceView = presenter.view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(presenter.view.bounds), CGRectGetMidY(presenter.view.bounds), 1, 1);
    [presenter presentViewController:sheet animated:YES completion:nil];
}
@end
