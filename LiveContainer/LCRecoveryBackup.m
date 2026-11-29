#import "LCSharedUtils.h"
#import <CommonCrypto/CommonDigest.h>
#import <fcntl.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <unistd.h>

static NSString *const LCRecoveryIPA = @"LiveContainer+SideStore+SideInstaller.ipa";
static NSString *const LCRecoveryZIP = @"LiveContainer-triple-local.zip";
static NSString *const LCRecoveryErrorDomain = @"LCRecoveryBackup";
static NSString *const LCRecoveryBookmarkKey = @"LCRecoveryDirectoryBookmark";
static NSString *const LCRecoveryAutomaticKey = @"LCRecoveryAutomatic";
static NSString *const LCRecoveryStatusKey = @"LCRecoveryStatus";
static NSString *const LCRecoveryDownloadedZIP = @"download-current.zip";
static NSInteger const LCRecoveryCloudPending = 2;
static NSUInteger LCRecoveryActivities;

static void LCRecoveryBeginActivity(void) {
    @synchronized (LCRecoveryBackup.class) { LCRecoveryActivities++; }
}

static void LCRecoveryEndActivity(void) {
    @synchronized (LCRecoveryBackup.class) {
        NSCAssert(LCRecoveryActivities > 0, @"Unbalanced recovery activity");
        if (LCRecoveryActivities > 0) LCRecoveryActivities--;
    }
}

static NSError *LCRecoveryError(NSString *message) {
    return [NSError errorWithDomain:LCRecoveryErrorDomain code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}

static NSError *LCRecoveryPendingError(void) {
    return [NSError errorWithDomain:LCRecoveryErrorDomain code:LCRecoveryCloudPending
        userInfo:@{NSLocalizedDescriptionKey: @"共享文件夹中的更新包正在同步，请等待 iCloud 完成后重试。"}];
}

static BOOL LCRecoveryValidHash(id value) {
    return [value isKindOfClass:NSString.class]
        && [value rangeOfString:@"^[A-Fa-f0-9]{64}$" options:NSRegularExpressionSearch].location != NSNotFound;
}

static NSUserDefaults *LCRecoveryDefaults(void) {
    return [[NSUserDefaults alloc] initWithSuiteName:LCSharedUtils.appGroupID];
}

static dispatch_queue_t LCRecoveryQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.livecontainer.recovery", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

static NSURL *LCRecoveryRoot(NSError **error) {
    NSURL *group = LCSharedUtils.appGroupPath;
    if (!group) { if (error) *error = LCRecoveryError(@"无法访问本地备份缓存。"); return nil; }
    NSURL *root = [group URLByAppendingPathComponent:@"LiveContainer/RecoveryBackup" isDirectory:YES];
    if (![NSFileManager.defaultManager createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:error]) return nil;
    [root setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    return root;
}

static NSString *LCRecoveryHash(NSURL *url, NSError **error) {
    NSInputStream *stream = [NSInputStream inputStreamWithURL:url];
    [stream open];
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    uint8_t bytes[65536];
    NSInteger count;
    while ((count = [stream read:bytes maxLength:sizeof(bytes)]) > 0) CC_SHA256_Update(&context, bytes, (CC_LONG)count);
    NSError *readError = stream.streamError;
    [stream close];
    if (count < 0 || readError) { if (error) *error = readError ?: LCRecoveryError(@"无法读取备份文件。"); return nil; }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &context);
    NSMutableString *result = [NSMutableString stringWithCapacity:64];
    for (NSUInteger index = 0; index < sizeof(digest); index++) [result appendFormat:@"%02x", digest[index]];
    return result;
}

static BOOL LCRecoveryWriteJSON(NSDictionary *value, NSURL *url, NSError **error) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingPrettyPrinted error:error];
    return data && [data writeToURL:url options:NSDataWritingAtomic error:error];
}

static NSDictionary *LCRecoveryReadJSON(NSURL *url) {
    NSData *data = [NSData dataWithContentsOfURL:url];
    id result = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [result isKindOfClass:NSDictionary.class] ? result : @{};
}

static void LCRecoveryRecord(NSDictionary *changes) {
    NSUserDefaults *defaults = LCRecoveryDefaults();
    NSMutableDictionary *status = [[defaults dictionaryForKey:LCRecoveryStatusKey] mutableCopy] ?: [NSMutableDictionary new];
    [status addEntriesFromDictionary:changes];
    [defaults setObject:status forKey:LCRecoveryStatusKey];
}

static BOOL LCRecoveryValidBuild(NSString *build) {
    if (![build isKindOfClass:NSString.class] || !build.length) return NO;
    return [build rangeOfString:@"^[0-9]+(\\.[0-9]+){0,2}$" options:NSRegularExpressionSearch].location != NSNotFound;
}

static BOOL LCRecoveryValidRevision(id revision) {
    if (![revision isKindOfClass:NSString.class] || ![revision length] || [revision length] > 160) return NO;
    return [revision rangeOfString:@"^[A-Za-z0-9][A-Za-z0-9._-]{0,159}$" options:NSRegularExpressionSearch].location != NSNotFound;
}

#import "LCRecoveryPackage.h"

static NSURL *LCRecoveryResolveDirectory(NSError **error);

static BOOL LCRecoveryHasExecutable(NSURL *bundle) {
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:[bundle URLByAppendingPathComponent:@"Info.plist"]];
    NSString *name = info[@"CFBundleExecutable"];
    if (![name isKindOfClass:NSString.class] || !name.length || ![name isEqualToString:name.lastPathComponent]) return NO;
    NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:[bundle URLByAppendingPathComponent:name].path error:nil];
    return [attributes[NSFileType] isEqualToString:NSFileTypeRegular] && [attributes[NSFileSize] unsignedLongLongValue] > 0;
}

static NSDictionary *LCRecoveryBundleInfo(NSURL *bundle, NSError **error) {
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:[bundle URLByAppendingPathComponent:@"Info.plist"]];
    NSArray *apps = info[@"LCEmbeddedApps"];
    if (![apps isKindOfClass:NSArray.class] || ![apps containsObject:@"SideStore"] || ![apps containsObject:@"SideInstaller"]
        || !LCRecoveryValidBuild(info[@"CFBundleVersion"]) || !LCRecoveryHasExecutable(bundle)) {
        if (error) *error = LCRecoveryError(@"只能备份完整的三合一安装包。");
        return nil;
    }
    for (NSString *path in @[@"Frameworks/SideStoreApp.framework", @"Frameworks/SideInstallerApp.framework", @"PlugIns/LiveProcess.appex", @"PlugIns/SideInstallerLiveActivity.appex"]) {
        if (!LCRecoveryHasExecutable([bundle URLByAppendingPathComponent:path])) {
            if (error) *error = LCRecoveryError(@"安装包的内置应用或扩展不完整，原备份未被替换。");
            return nil;
        }
    }
    for (NSString *path in @[@"Recovery/install.sh", @"Recovery/install-local.sh"]) {
        if (![NSFileManager.defaultManager fileExistsAtPath:[bundle URLByAppendingPathComponent:path].path]) {
            if (error) *error = LCRecoveryError(@"当前安装包缺少离线恢复文件，请先安装完整新版。");
            return nil;
        }
    }
    NSString *expected = info[@"LCRecoveryBootstrapSHA256"];
    if (![expected isKindOfClass:NSString.class] || expected.length != 64 || [info[@"LCRecoveryFormatVersion"] intValue] != 2
        || !LCRecoveryValidRevision(info[@"LCRecoveryPackageRevision"])) {
        if (error && !*error) *error = LCRecoveryError(@"本地安装器校验失败。");
        return nil;
    }
    return info;
}

static BOOL LCRecoveryCopyVerified(NSURL *source, NSURL *destination, NSString *expected, NSError **error) {
    NSFileManager *manager = NSFileManager.defaultManager;
    if (![manager copyItemAtURL:source toURL:destination error:error]) return NO;
    NSString *actual = LCRecoveryHash(destination, error);
    if (actual && [actual isEqualToString:expected]) return YES;
    if (error && !*error) *error = LCRecoveryError(@"复制后的文件校验失败，原备份未被替换。");
    return NO;
}

static NSURL *LCRecoveryCopyMatchingPackage(NSURL *source, NSURL *destination, NSString *expected, NSError **error) {
    NSFileManager *manager = NSFileManager.defaultManager;
    if (![manager fileExistsAtPath:source.path]) return nil;
    NSString *actual = LCRecoveryHash(source, error);
    if (![actual isEqualToString:expected]) return nil;
    if ([source.URLByStandardizingPath isEqual:destination.URLByStandardizingPath]) return destination;
    if (![manager createDirectoryAtURL:destination.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:error]) return nil;
    if ([manager fileExistsAtPath:destination.path]) {
        if ([LCRecoveryHash(destination, error) isEqualToString:expected]) return destination;
        if (error && !*error) *error = LCRecoveryError(@"安装临时文件已变化，请重新开始本次安装。");
        return nil;
    }
    if (LCRecoveryCopyVerified(source, destination, expected, error)) return destination;
    [manager removeItemAtURL:destination error:nil];
    return nil;
}

static BOOL LCRecoveryReplace(NSURL *source, NSURL *destination, NSError **error) {
    NSFileManager *manager = NSFileManager.defaultManager;
    if (![manager fileExistsAtPath:destination.path]) return [manager moveItemAtURL:source toURL:destination error:error];
    return [manager replaceItemAtURL:destination withItemAtURL:source backupItemName:nil options:0 resultingItemURL:nil error:error];
}

static BOOL LCRecoveryCachePackage(NSURL *zip, NSURL *bundle, NSURL *root, NSError **error) {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSURL *stage = [root URLByAppendingPathComponent:@"cache-pending" isDirectory:YES];
    [manager removeItemAtURL:stage error:nil];
    if (![manager createDirectoryAtURL:stage withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    NSURL *snapshot = [stage URLByAppendingPathComponent:LCRecoveryZIP];
    NSURL *unpacked = [stage URLByAppendingPathComponent:@"unpacked"];
    BOOL copied = [manager copyItemAtURL:zip toURL:snapshot error:error];
    NSDictionary *receipt = copied ? LCRecoveryUnpackPackage(snapshot, unpacked, error) : nil;
    NSDictionary *info = bundle ? LCRecoveryBundleInfo(bundle, error) : nil;
    BOOL matches = receipt && (!bundle || (info
        && [receipt[@"build"] isEqual:info[@"CFBundleVersion"]]
        && [receipt[@"packageRevision"] isEqual:info[@"LCRecoveryPackageRevision"]]
        && [receipt[@"bootstrapSHA256"] isEqual:info[@"LCRecoveryBootstrapSHA256"]]));
    NSMutableDictionary *record = matches ? [receipt mutableCopy] : nil;
    NSString *hash = matches ? LCRecoveryHash(snapshot, error) : nil;
    if (hash) record[@"zipSHA256"] = hash;
    [manager removeItemAtURL:unpacked error:nil];
    BOOL saved = hash && LCRecoveryWriteJSON(record, [stage URLByAppendingPathComponent:@"receipt.json"], error)
        && LCRecoveryReplace(stage, [root URLByAppendingPathComponent:@"cache" isDirectory:YES], error);
    if (!saved) [manager removeItemAtURL:stage error:nil];
    if (!saved && error && !*error) *error = LCRecoveryError(@"完整 ZIP 与本次更新不匹配，原备份未被替换。");
    if (saved) LCRecoveryRecord(@{@"cacheBuild": receipt[@"build"], @"error": @""});
    NSURL *downloaded = [root URLByAppendingPathComponent:LCRecoveryDownloadedZIP];
    if (saved && [hash isEqualToString:LCRecoveryHash(downloaded, nil)]) [manager removeItemAtURL:downloaded error:nil];
    return saved;
}

static BOOL LCRecoveryEnsureCache(NSURL *root, NSError **error) {
    NSURL *cache = [root URLByAppendingPathComponent:@"cache" isDirectory:YES];
    NSDictionary *receipt = LCRecoveryReadJSON([cache URLByAppendingPathComponent:@"receipt.json"]);
    NSString *hash = receipt[@"zipSHA256"];
    NSString *build = receipt[@"build"];
    NSString *installed = [LCSharedUtils.hostAppBundle objectForInfoDictionaryKey:@"CFBundleVersion"];
    NSString *revision = receipt[@"packageRevision"];
    NSString *installedRevision = [LCSharedUtils.hostAppBundle objectForInfoDictionaryKey:@"LCRecoveryPackageRevision"];
    BOOL identified = LCRecoveryValidRevision(revision) && LCRecoveryValidRevision(installedRevision);
    NSComparisonResult order = LCRecoveryValidBuild(build) && LCRecoveryValidBuild(installed)
        ? [build compare:installed options:NSNumericSearch] : NSOrderedAscending;
    BOOL current = identified && (order == NSOrderedDescending || (order == NSOrderedSame && [revision isEqualToString:installedRevision]));
    if (current && [receipt[@"format"] intValue] == 2 && [hash isKindOfClass:NSString.class] && hash.length == 64
        && [hash isEqualToString:LCRecoveryHash([cache URLByAppendingPathComponent:LCRecoveryZIP], nil)]) return YES;
    NSURL *directory = LCRecoveryResolveDirectory(nil);
    BOOL scoped = [directory startAccessingSecurityScopedResource];
    __block BOOL imported = NO;
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    if (directory) [coordinator coordinateReadingItemAtURL:[directory URLByAppendingPathComponent:LCRecoveryZIP]
        options:0 error:nil byAccessor:^(NSURL *url) { imported = LCRecoveryCachePackage(url, LCSharedUtils.hostAppBundle.bundleURL, root, nil); }];
    if (scoped) [directory stopAccessingSecurityScopedResource];
    if (imported) return YES;
    if (error) *error = LCRecoveryError(@"尚无本版完整 ZIP。请先完成一次三合一更新，或将本版 ZIP 放到保存位置；之后可直接保存，无需重复下载。");
    return NO;
}

static NSURL *LCRecoveryResolveDirectory(NSError **error) {
    NSUserDefaults *defaults = LCRecoveryDefaults();
    NSData *bookmark = [defaults dataForKey:LCRecoveryBookmarkKey];
    if (!bookmark) { if (error) *error = LCRecoveryError(@"请先选择保存文件夹。"); return nil; }
    BOOL stale = NO;
    NSURL *url = [NSURL URLByResolvingBookmarkData:bookmark options:NSURLBookmarkResolutionWithoutUI relativeToURL:nil bookmarkDataIsStale:&stale error:error];
    if (!url) { if (error) *error = LCRecoveryError(@"保存位置不可用，请重新选择文件夹。"); return nil; }
    if (stale) {
        BOOL scoped = [url startAccessingSecurityScopedResource];
        NSData *renewed = [url bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil relativeToURL:nil error:error];
        if (scoped) [url stopAccessingSecurityScopedResource];
        if (!renewed) return nil;
        [defaults setObject:renewed forKey:LCRecoveryBookmarkKey];
    }
    return url;
}

static BOOL LCRecoveryCloudNeedsDownload(NSDictionary *values) {
    if (![values[NSURLIsUbiquitousItemKey] isEqual:@YES]) return NO;
    return [values[NSURLUbiquitousItemIsDownloadingKey] isEqual:@YES]
        || ![values[NSURLUbiquitousItemDownloadingStatusKey] isEqual:NSURLUbiquitousItemDownloadingStatusCurrent];
}

static BOOL LCRecoverySharedPackageReady(NSURL *zip, NSError **error) {
    NSDictionary *kind = [zip resourceValuesForKeys:@[NSURLIsUbiquitousItemKey] error:error];
    if (!kind) return NO;
    if (![kind[NSURLIsUbiquitousItemKey] isEqual:@YES]) return YES;
    NSArray *keys = @[NSURLIsUbiquitousItemKey, NSURLUbiquitousItemDownloadingStatusKey,
                      NSURLUbiquitousItemIsDownloadingKey, NSURLUbiquitousItemDownloadingErrorKey];
    NSDictionary *values = [zip resourceValuesForKeys:keys error:error];
    if (!values) return NO;
    NSError *cloudError = values[NSURLUbiquitousItemDownloadingErrorKey];
    if ([cloudError isKindOfClass:NSError.class]) {
        if (error) *error = LCRecoveryError([@"无法读取 iCloud 更新包，请检查同步状态后重试。" stringByAppendingString:cloudError.localizedDescription]);
        return NO;
    }
    if (!LCRecoveryCloudNeedsDownload(values)) return YES;
    if (![NSFileManager.defaultManager startDownloadingUbiquitousItemAtURL:zip error:error]) return NO;
    if (error) *error = LCRecoveryPendingError();
    return NO;
}

static NSURL *LCRecoveryReadSharedPackage(NSURL *directory, NSString *expected, NSURL *destination, NSError **error) {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSArray<NSURL *> *contents = [manager contentsOfDirectoryAtURL:directory includingPropertiesForKeys:nil options:0 error:error];
    if (!contents) return nil;
    NSArray *names = [contents valueForKey:@"lastPathComponent"];
    NSString *placeholder = [NSString stringWithFormat:@".%@.icloud", LCRecoveryZIP];
    BOOL present = [names containsObject:LCRecoveryZIP] || [names containsObject:placeholder];
    BOOL saving = [names containsObject:@".livecontainer-write-lock"] || [names containsObject:@".livecontainer-pending-app"];
    if (!present) { if (saving && error) *error = LCRecoveryPendingError(); return nil; }
    NSURL *zip = [directory URLByAppendingPathComponent:LCRecoveryZIP];
    if ([names containsObject:placeholder] && ![manager fileExistsAtPath:zip.path]) {
        if ([manager startDownloadingUbiquitousItemAtURL:zip error:error] && error) *error = LCRecoveryPendingError();
        return nil;
    }
    if (!LCRecoverySharedPackageReady(zip, error)) return nil;
    __block NSURL *result = nil;
    __block NSError *readError = nil;
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    [coordinator coordinateReadingItemAtURL:zip options:NSFileCoordinatorReadingWithoutChanges error:error byAccessor:^(NSURL *url) {
        if (![manager fileExistsAtPath:url.path]) readError = LCRecoveryPendingError();
        else result = LCRecoveryCopyMatchingPackage(url, destination, expected, &readError);
    }];
    if (!result && error && !*error) *error = readError ?: (saving ? LCRecoveryPendingError() : nil);
    return result;
}

static NSURL *LCRecoveryFindPackage(NSURL *root, NSString *expected, NSURL *destination, NSError **error) {
    NSArray *candidates = @[destination, [root URLByAppendingPathComponent:LCRecoveryDownloadedZIP],
        [root URLByAppendingPathComponent:@"download-pending.zip"],
        [root URLByAppendingPathComponent:[@"cache/" stringByAppendingString:LCRecoveryZIP]]];
    for (NSURL *candidate in candidates) {
        NSURL *result = LCRecoveryCopyMatchingPackage(candidate, destination, expected, error);
        if (result || (error && *error)) return result;
    }
    if (![LCRecoveryDefaults() dataForKey:LCRecoveryBookmarkKey]) return nil;
    NSURL *directory = LCRecoveryResolveDirectory(error);
    if (!directory) return nil;
    BOOL scoped = [directory startAccessingSecurityScopedResource];
    NSURL *result = LCRecoveryReadSharedPackage(directory, expected, destination, error);
    if (scoped) [directory stopAccessingSecurityScopedResource];
    return result;
}

static BOOL LCRecoveryRetainDownload(NSURL *zip, NSString *expected, NSURL *root, NSError **error) {
    NSURL *cached = [root URLByAppendingPathComponent:[@"cache/" stringByAppendingString:LCRecoveryZIP]];
    NSURL *current = [root URLByAppendingPathComponent:LCRecoveryDownloadedZIP];
    if ([expected isEqualToString:LCRecoveryHash(cached, nil)] || [expected isEqualToString:LCRecoveryHash(current, nil)]) return YES;
    NSFileManager *manager = NSFileManager.defaultManager;
    NSURL *pending = [root URLByAppendingPathComponent:@"download-pending.zip"];
    [manager removeItemAtURL:pending error:nil];
    BOOL saved = LCRecoveryCopyVerified(zip, pending, expected, error) && LCRecoveryReplace(pending, current, error);
    if (!saved) [manager removeItemAtURL:pending error:nil];
    return saved;
}

static BOOL LCRecoveryPrepareExport(NSURL *root, NSURL *stage, NSError **error) {
    NSURL *cache = [root URLByAppendingPathComponent:@"cache"];
    NSDictionary *receipt = LCRecoveryReadJSON([cache URLByAppendingPathComponent:@"receipt.json"]);
    NSURL *zip = [cache URLByAppendingPathComponent:LCRecoveryZIP];
    if (!LCRecoveryCopyVerified(zip, [stage URLByAppendingPathComponent:LCRecoveryZIP], receipt[@"zipSHA256"], error)) return NO;
    NSURL *entry = [stage URLByAppendingPathComponent:@"install-local.sh"];
    return LCRecoveryExtract(zip, @{@"siboot-local/install-local.sh": entry}, nil, error)
        && [receipt[@"entrySHA256"] isEqual:LCRecoveryHash(entry, error)];
}

static BOOL LCRecoveryPublish(NSURL *stage, NSURL *directory, NSError **error) {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSURL *existing = [directory URLByAppendingPathComponent:LCRecoveryZIP];
    NSString *expected = LCRecoveryHash([stage URLByAppendingPathComponent:LCRecoveryZIP], nil);
    BOOL sameZIP = expected && [expected isEqualToString:LCRecoveryHash(existing, nil)];
    BOOL needsEntry = ![manager fileExistsAtPath:[directory URLByAppendingPathComponent:@"install-local.sh"].path];
    if (sameZIP && !needsEntry) return YES;
    NSURL *lock = [directory URLByAppendingPathComponent:@".livecontainer-write-lock" isDirectory:YES];
    if (mkdir(lock.path.fileSystemRepresentation, 0700) != 0) {
        if (error) *error = LCRecoveryError(@"保存位置正在被使用。如上次保存已中断，请删除文件夹内的 .livecontainer-write-lock 后重试。");
        return NO;
    }
    LCRecoveryWriteJSON(@{@"kind": @"app", @"id": NSUUID.UUID.UUIDString,
        @"created": [NSISO8601DateFormatter.new stringFromDate:NSDate.date]}, [lock URLByAppendingPathComponent:@"owner.json"], nil);
    NSURL *pending = [directory URLByAppendingPathComponent:@".livecontainer-pending-app" isDirectory:YES];
    [manager removeItemAtURL:pending error:nil];
    BOOL success = [manager createDirectoryAtURL:pending withIntermediateDirectories:NO attributes:nil error:error];
    NSMutableArray *files = [NSMutableArray array];
    if (needsEntry) [files addObject:@"install-local.sh"];
    if (!sameZIP) [files addObject:LCRecoveryZIP];
    for (NSString *name in files) {
        if (!success) break;
        NSURL *source = [stage URLByAppendingPathComponent:name];
        NSString *hash = LCRecoveryHash(source, error);
        success = hash && LCRecoveryCopyVerified(source, [pending URLByAppendingPathComponent:name], hash, error);
    }
    // Publish the ZIP atomically; an existing reusable entry is never rewritten.
    for (NSString *name in files) {
        if (!success) break;
        success = LCRecoveryReplace([pending URLByAppendingPathComponent:name], [directory URLByAppendingPathComponent:name], error);
    }
    [manager removeItemAtURL:pending error:nil];
    [manager removeItemAtURL:lock error:nil];
    return success;
}

static BOOL LCRecoveryValidateAutomaticCache(NSURL *root, NSString *expectedBuild, NSString *expectedRevision, NSError **error) {
    NSURL *cache = [root URLByAppendingPathComponent:@"cache" isDirectory:YES];
    NSDictionary *receipt = LCRecoveryReadJSON([cache URLByAppendingPathComponent:@"receipt.json"]);
    id cachedBuild = receipt[@"build"];
    if (!LCRecoveryValidBuild(expectedBuild) || ![cachedBuild isKindOfClass:NSString.class] || ![cachedBuild isEqualToString:expectedBuild]
        || !LCRecoveryValidRevision(expectedRevision) || ![receipt[@"packageRevision"] isEqual:expectedRevision]) {
        if (error) *error = LCRecoveryError(@"本次更新的备份缓存已变化，自动保存未完成，原恢复包未被替换。");
        return NO;
    }
    NSString *expectedHash = receipt[@"zipSHA256"];
    NSString *actualHash = LCRecoveryHash([cache URLByAppendingPathComponent:LCRecoveryZIP], error);
    if (![expectedHash isKindOfClass:NSString.class] || expectedHash.length != 64 || ![expectedHash isEqualToString:actualHash]) {
        if (error && !*error) *error = LCRecoveryError(@"本次更新的备份缓存校验失败，原恢复包未被替换。");
        return NO;
    }
    return YES;
}

static BOOL LCRecoverySave(NSURL *root, NSString *expectedBuild, NSString *expectedRevision, NSError **error) {
    BOOL valid = expectedBuild ? LCRecoveryValidateAutomaticCache(root, expectedBuild, expectedRevision, error) : LCRecoveryEnsureCache(root, error);
    if (!valid) return NO;
    NSURL *directory = LCRecoveryResolveDirectory(error);
    if (!directory) return NO;
    NSFileManager *manager = NSFileManager.defaultManager;
    NSURL *stage = [root URLByAppendingPathComponent:@"export-pending" isDirectory:YES];
    [manager removeItemAtURL:stage error:nil];
    BOOL prepared = [manager createDirectoryAtURL:stage withIntermediateDirectories:YES attributes:nil error:error]
        && LCRecoveryPrepareExport(root, stage, error);
    if (!prepared) { [manager removeItemAtURL:stage error:nil]; return NO; }
    BOOL scoped = [directory startAccessingSecurityScopedResource];
    __block BOOL success = NO;
    __block NSError *writeError = nil;
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    [coordinator coordinateWritingItemAtURL:directory options:NSFileCoordinatorWritingForMerging error:error byAccessor:^(NSURL *target) {
        success = LCRecoveryPublish(stage, target, &writeError);
    }];
    if (scoped) [directory stopAccessingSecurityScopedResource];
    [manager removeItemAtURL:stage error:nil];
    if (!success) { if (error && !*error) *error = writeError ?: LCRecoveryError(@"无法保存到所选文件夹，原完整恢复包仍可使用。"); return NO; }
    NSDictionary *receipt = LCRecoveryReadJSON([[root URLByAppendingPathComponent:@"cache"] URLByAppendingPathComponent:@"receipt.json"]);
    LCRecoveryRecord(@{@"exportBuild": receipt[@"build"], @"lastSaved": [NSISO8601DateFormatter.new stringFromDate:NSDate.date], @"error": @""});
    return YES;
}

static BOOL LCRecoveryPerform(BOOL (^operation)(NSURL *, NSError **), NSError **error) {
    NSError *failure = nil;
    NSURL *root = LCRecoveryRoot(&failure);
    int descriptor = root ? open([[root URLByAppendingPathComponent:@"operation.lock"].path fileSystemRepresentation], O_CREAT | O_RDWR, 0600) : -1;
    if (descriptor < 0 || flock(descriptor, LOCK_EX | LOCK_NB) != 0) {
        if (!failure) failure = LCRecoveryError(@"另一个备份任务正在运行，请稍后重试。");
    }
    BOOL success = NO;
    if (!failure) success = operation(root, &failure);
    if (descriptor >= 0) { flock(descriptor, LOCK_UN); close(descriptor); }
    if (!success && !failure) failure = LCRecoveryError(@"保存失败，请重试。");
    if (failure) LCRecoveryRecord(@{@"error": failure.localizedDescription});
    if (error) *error = failure;
    return success;
}

@implementation LCRecoveryBackup

+ (void)reusePackageWithSHA256:(NSString *)sha256 destination:(NSURL *)destination completion:(void (^)(NSURL *, NSError *))completion {
    if (!LCRecoveryValidHash(sha256) || !destination.isFileURL) {
        completion(nil, LCRecoveryError(@"更新源缺少有效的安装包校验信息，请重新检查更新。"));
        return;
    }
    NSString *expected = sha256.lowercaseString;
    LCRecoveryBeginActivity();
    dispatch_async(LCRecoveryQueue(), ^{
        __block NSURL *result = nil;
        NSError *failure = nil;
        LCRecoveryPerform(^BOOL(NSURL *root, NSError **operationError) {
            result = LCRecoveryFindPackage(root, expected, destination, operationError);
            return !*operationError;
        }, &failure);
        LCRecoveryEndActivity();
        completion(result, failure);
    });
}

+ (BOOL)retainDownloadedPackage:(NSURL *)zip SHA256:(NSString *)sha256 error:(NSError **)error {
    if (!LCRecoveryValidHash(sha256)) {
        if (error) *error = LCRecoveryError(@"更新源缺少有效的安装包校验信息，请重新检查更新。");
        return NO;
    }
    LCRecoveryBeginActivity();
    __block BOOL saved = NO;
    __block NSError *failure = nil;
    dispatch_sync(LCRecoveryQueue(), ^{
        saved = LCRecoveryPerform(^BOOL(NSURL *root, NSError **operationError) {
            return LCRecoveryRetainDownload(zip, sha256.lowercaseString, root, operationError);
        }, &failure);
    });
    LCRecoveryEndActivity();
    if (error) *error = failure;
    return saved;
}

+ (NSURL *)preparePackage:(NSURL *)zip destination:(NSURL *)destination error:(NSError **)error {
    LCRecoveryBeginActivity();
    @try {
        if (!LCRecoveryUnpackPackage(zip, destination, error)) return nil;
        return [destination URLByAppendingPathComponent:LCRecoveryIPA];
    } @finally { LCRecoveryEndActivity(); }
}

+ (NSString *)switchBlockReason {
    @synchronized (self) {
        return LCRecoveryActivities > 0 ? @"正在保存或准备本地恢复备份，请完成后再切换应用。" : nil;
    }
}

+ (NSDictionary<NSString *, id> *)status {
    NSUserDefaults *defaults = LCRecoveryDefaults();
    NSMutableDictionary *status = [[defaults dictionaryForKey:LCRecoveryStatusKey] mutableCopy] ?: [NSMutableDictionary new];
    status[@"configured"] = @([defaults dataForKey:LCRecoveryBookmarkKey] != nil);
    status[@"automatic"] = @([defaults boolForKey:LCRecoveryAutomaticKey]);
    @synchronized (self) { status[@"busy"] = @(LCRecoveryActivities > 0); }
    for (NSString *key in @[@"directoryName", @"cacheBuild", @"exportBuild", @"lastSaved", @"error"]) if (!status[key]) status[key] = @"";
    return status;
}

+ (BOOL)configureDirectory:(NSURL *)directory error:(NSError **)error {
    __block NSError *failure = nil;
    __block BOOL success = NO;
    LCRecoveryBeginActivity();
    dispatch_sync(LCRecoveryQueue(), ^{
        BOOL scoped = [directory startAccessingSecurityScopedResource];
        NSURL *target = [directory.lastPathComponent isEqualToString:@"livecontainer"] ? directory
            : [directory URLByAppendingPathComponent:@"livecontainer" isDirectory:YES];
        NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
        [coordinator coordinateWritingItemAtURL:target options:NSFileCoordinatorWritingForMerging error:&failure byAccessor:^(NSURL *url) {
            NSFileManager *manager = NSFileManager.defaultManager;
            if (![manager createDirectoryAtURL:url withIntermediateDirectories:YES attributes:nil error:&failure]) return;
            NSURL *probe = [url URLByAppendingPathComponent:[@".lc-probe-" stringByAppendingString:NSUUID.UUID.UUIDString]];
            if (![[NSData data] writeToURL:probe options:NSDataWritingAtomic error:&failure]) return;
            [manager removeItemAtURL:probe error:nil];
            NSData *bookmark = [target bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil relativeToURL:nil error:&failure];
            if (!bookmark) return;
            NSUserDefaults *defaults = LCRecoveryDefaults();
            [defaults setObject:bookmark forKey:LCRecoveryBookmarkKey];
            if (![defaults objectForKey:LCRecoveryAutomaticKey]) [defaults setBool:YES forKey:LCRecoveryAutomaticKey];
            LCRecoveryRecord(@{@"directoryName": target.lastPathComponent, @"exportBuild": @"", @"lastSaved": @"", @"error": @""});
            success = YES;
        }];
        if (scoped) [directory stopAccessingSecurityScopedResource];
    });
    if (failure) LCRecoveryRecord(@{@"error": failure.localizedDescription});
    if (error) *error = failure;
    LCRecoveryEndActivity();
    return success;
}

+ (void)setAutomatic:(BOOL)enabled {
    [LCRecoveryDefaults() setBool:enabled forKey:LCRecoveryAutomaticKey];
}

+ (BOOL)capturePackage:(NSURL *)zip bundleURL:(NSURL *)bundleURL error:(NSError **)error {
    __block BOOL success = NO;
    __block NSError *failure = nil;
    LCRecoveryBeginActivity();
    dispatch_sync(LCRecoveryQueue(), ^{
        success = LCRecoveryPerform(^BOOL(NSURL *root, NSError **operationError) {
            return LCRecoveryCachePackage(zip, bundleURL, root, operationError);
        }, &failure);
    });
    if (error) *error = failure;
    LCRecoveryEndActivity();
    return success;
}

+ (void)saveWithCompletion:(void (^)(NSError *))completion {
    LCRecoveryBeginActivity();
    dispatch_async(LCRecoveryQueue(), ^{
        NSError *failure;
        LCRecoveryPerform(^BOOL(NSURL *root, NSError **error) { return LCRecoverySave(root, nil, nil, error); }, &failure);
        dispatch_async(dispatch_get_main_queue(), ^{ LCRecoveryEndActivity(); completion(failure); });
    });
}

+ (void)saveAutomaticallyForBuild:(NSString *)build packageRevision:(NSString *)packageRevision completion:(void (^)(NSError *))completion {
    NSUserDefaults *defaults = LCRecoveryDefaults();
    if (![defaults boolForKey:LCRecoveryAutomaticKey] || ![defaults dataForKey:LCRecoveryBookmarkKey]) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
        return;
    }
    NSString *expectedBuild = [build isKindOfClass:NSString.class] ? [build copy] : @"";
    NSString *expectedRevision = [packageRevision isKindOfClass:NSString.class] ? [packageRevision copy] : @"";
    LCRecoveryBeginActivity();
    dispatch_async(LCRecoveryQueue(), ^{
        NSError *failure;
        LCRecoveryPerform(^BOOL(NSURL *root, NSError **error) { return LCRecoverySave(root, expectedBuild, expectedRevision, error); }, &failure);
        dispatch_async(dispatch_get_main_queue(), ^{ LCRecoveryEndActivity(); completion(failure); });
    });
}
@end
