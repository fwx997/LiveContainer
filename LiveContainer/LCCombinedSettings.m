#import "LCSharedUtils.h"

@implementation LCCombinedSettings

+ (NSURL *)settingsURL {
    return [[LCSharedUtils.appGroupPath URLByAppendingPathComponent:@"LiveContainer" isDirectory:YES]
            URLByAppendingPathComponent:@"combined-maintenance.plist"];
}

+ (NSDictionary<NSString *, id> *)configuration {
    NSString *source = [LCSharedUtils.hostAppBundle objectForInfoDictionaryKey:@"LCCombinedSourceURL"] ?: @"";
    NSMutableDictionary *values = [@{@"autoOpen": @YES, @"destination": @"localDevVPN",
        @"shortcutName": @"打开 VPN", @"customURL": @"", @"updateSource": source,
        @"networkAssistantEnabled": @YES} mutableCopy];
    NSURL *url = self.settingsURL;
    NSDictionary *saved = url ? [NSDictionary dictionaryWithContentsOfURL:url] : nil;
    for (NSString *key in values.allKeys) {
        id value = saved[key];
        BOOL boolean = [@[@"autoOpen", @"networkAssistantEnabled"] containsObject:key];
        BOOL valid = boolean ? [value isKindOfClass:NSNumber.class] : [value isKindOfClass:NSString.class];
        if (valid) values[key] = value;
    }
    return values;
}

+ (NSURL *)normalizedUpdateURL:(NSString *)address {
    NSString *value = [address stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSURLComponents *parts = [NSURLComponents componentsWithString:value];
    if (![parts.scheme.lowercaseString isEqualToString:@"https"] || !parts.host.length ||
        parts.user || parts.password || parts.fragment) return nil;
    if (![parts.path.pathExtension.lowercaseString isEqualToString:@"json"]) {
        parts.path = [(parts.path.length ? parts.path : @"/") stringByAppendingPathComponent:@"source.json"];
    }
    return parts.URL;
}

+ (NSURL *)customVPNURL:(NSString *)address {
    if ([address rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound ||
        [address rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound ||
        ![address containsString:@"://"]) return nil;
    NSURL *url = [NSURL URLWithString:address];
    NSArray *blocked = @[@"http", @"https", @"file", @"data", @"javascript", @"tel", @"sms", @"mailto"];
    return url.scheme.length && ![blocked containsObject:url.scheme.lowercaseString] ? url : nil;
}

+ (BOOL)updateConfiguration:(NSDictionary<NSString *, id> *)changes error:(NSError **)error {
    @synchronized (self) {
        return [self writeConfiguration:changes error:error];
    }
}

+ (BOOL)writeConfiguration:(NSDictionary<NSString *, id> *)changes error:(NSError **)error {
    NSMutableDictionary *values = [self.configuration mutableCopy];
    for (NSString *key in changes) {
        id value = changes[key];
        BOOL boolean = [@[@"autoOpen", @"networkAssistantEnabled"] containsObject:key];
        BOOL valid = boolean ? [value isKindOfClass:NSNumber.class] : [value isKindOfClass:NSString.class];
        if (!values[key] || !valid) return [self fail:@"设置内容无效。" error:error];
        values[key] = value;
    }
    if (![@[@"localDevVPN", @"shortcut", @"customURL"] containsObject:values[@"destination"]]) {
        return [self fail:@"请选择有效的 VPN 打开方式。" error:error];
    }
    NSURL *source = [self normalizedUpdateURL:values[@"updateSource"]];
    if (!source) return [self fail:@"请输入有效的 HTTPS 更新地址。" error:error];
    values[@"updateSource"] = source.absoluteString;
    NSURL *url = self.settingsURL;
    if (!url) return [self fail:@"无法访问三合一的共享设置。请重新打开 Live 后重试。" error:error];
    NSFileManager *manager = NSFileManager.defaultManager;
    if (![manager createDirectoryAtURL:url.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:values format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    return data && [data writeToURL:url options:NSDataWritingAtomic error:error];
}

+ (BOOL)fail:(NSString *)message error:(NSError **)error {
    if (error) *error = [NSError errorWithDomain:@"LCCombinedSettings" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
    return NO;
}

+ (NSURL *)vpnLaunchURLWithCallbackScheme:(NSString *)scheme {
    NSDictionary *values = self.configuration;
    NSString *destination = values[@"destination"];
    if ([destination isEqualToString:@"customURL"]) return [self customVPNURL:values[@"customURL"]];
    NSURLComponents *parts = [NSURLComponents new];
    if ([destination isEqualToString:@"shortcut"]) {
        NSString *name = [values[@"shortcutName"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!name.length || [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return nil;
        parts.scheme = @"shortcuts";
        parts.host = @"run-shortcut";
        parts.queryItems = @[[NSURLQueryItem queryItemWithName:@"name" value:name]];
        return parts.URL;
    }
    if (![destination isEqualToString:@"localDevVPN"] || !scheme.length) return nil;
    parts.scheme = @"localdevvpn";
    parts.host = @"enable";
    parts.queryItems = @[[NSURLQueryItem queryItemWithName:@"scheme" value:scheme]];
    return parts.URL;
}

@end
