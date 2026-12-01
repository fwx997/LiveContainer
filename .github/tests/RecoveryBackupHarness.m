#import <Foundation/Foundation.h>
#import "LCSharedUtils.h"

static NSURL *TestRoot;
static NSBundle *TestBundle;
static NSString *TestDefaults;

@implementation LCSharedUtils
+ (NSURL *)appGroupPath { return TestRoot; }
+ (NSString *)appGroupID { return TestDefaults; }
+ (NSBundle *)hostAppBundle { return TestBundle; }
@end

// INSERT_RECOVERY_SOURCE

static void expect(BOOL result, NSString *label) {
    if (!result) { NSLog(@"FAILED: %@", label); exit(1); }
}

static void fixtureWrite(NSString *text, NSURL *url) {
    [NSFileManager.defaultManager createDirectoryAtURL:url.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    expect([text writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:nil], @"write fixture");
}

static NSURL *fixture(NSString *name) {
    return [TestRoot URLByAppendingPathComponent:name];
}

static void makeBundle(void) {
    TestBundle = [NSBundle bundleWithURL:fixture(@"Fixture.app")];
    expect(TestBundle != nil, @"fixture host bundle");
}

static void cacheScenarios(void) {
    NSError *error = nil;
    NSURL *root = LCRecoveryRoot(&error);
    NSURL *zip = fixture(@"20261129.101.zip");
    expect(LCRecoveryCachePackage(zip, TestBundle.bundleURL, root, &error), @"capture verified complete ZIP");
    NSURL *cached = [root URLByAppendingPathComponent:[@"cache/" stringByAppendingString:LCRecoveryZIP]];
    NSString *original = LCRecoveryHash(zip, nil);
    expect([LCRecoveryHash(cached, nil) isEqual:original], @"cache reuses exact ZIP bytes");
    for (int index = 0; index < 3; index++) {
        expect(LCRecoveryCachePackage(zip, TestBundle.bundleURL, root, &error), @"repeat capture");
        NSArray *files = [NSFileManager.defaultManager contentsOfDirectoryAtPath:[cached URLByDeletingLastPathComponent].path error:nil];
        expect(files.count == 2, @"cache contains only ZIP and receipt");
    }
    for (NSString *name in @[@"bad-core.zip", @"bad-script.zip", @"bad-sums.zip", @"duplicate.zip", @"bare.ipa", @"20261129.102.zip",
                              @"same-build-old.zip", @"missing-revision.zip"]) {
        error = nil;
        expect(!LCRecoveryCachePackage(fixture(name), TestBundle.bundleURL, root, &error), @"reject corrupt or mismatched update");
        expect([LCRecoveryHash(cached, nil) isEqual:original], @"failed capture preserves complete ZIP");
    }
    NSURL *prepared = fixture(@"prepared");
    NSURL *ipa = [LCRecoveryBackup preparePackage:zip destination:prepared error:&error];
    expect(ipa != nil && [NSFileManager.defaultManager fileExistsAtPath:ipa.path], @"prepare inner IPA for installation");
    expect([NSFileManager.defaultManager fileExistsAtPath:[prepared URLByAppendingPathComponent:@"siboot-aarch64"].path], @"prepare external siboot");
    expect([[LCRecoveryBackup status][@"cacheBuild"] isEqual:@"20261129.101"], @"report cached ZIP build");
    expect(LCRecoveryCachePackage(zip, fixture(@"Resigned.app"), root, &error), @"personal re-signing does not change package identity");
    expect([LCRecoveryBackup switchBlockReason] == nil, @"synchronous package preparation releases its activity");
}

static void identityScenarios(void) {
    NSError *error = nil;
    NSURL *root = LCRecoveryRoot(&error);
    NSURL *directory = fixture(@"IdentityExport/livecontainer");
    NSURL *exported = [directory URLByAppendingPathComponent:LCRecoveryZIP];
    fixtureWrite(@"keep identity-test entry", [directory URLByAppendingPathComponent:@"install-local.sh"]);
    NSData *bookmark = [directory bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil relativeToURL:nil error:nil];
    expect(bookmark != nil, @"identity-test folder bookmark");
    [LCRecoveryDefaults() setObject:bookmark forKey:LCRecoveryBookmarkKey];
    expect([NSFileManager.defaultManager copyItemAtURL:fixture(@"same-build-old.zip") toURL:exported error:&error], @"stage prior same-build export");
    NSString *previous = LCRecoveryHash(exported, nil);
    expect(LCRecoveryCachePackage(fixture(@"same-build-old.zip"), fixture(@"Previous.app"), root, &error), @"model cache from prior same-build installation");
    error = nil;
    expect(!LCRecoverySave(root, nil, nil, &error), @"same build with an older package revision cannot masquerade as current");
    expect([error.localizedDescription containsString:@"尚无本版完整 ZIP"], @"same-build mismatch requests the current ZIP");
    expect([previous isEqual:LCRecoveryHash(exported, nil)], @"identity rejection preserves previous export");
    expect(LCRecoveryCachePackage(fixture(@"20261129.101.zip"), TestBundle.bundleURL, root, &error), @"restore valid current cache");
    NSURL *receiptURL = [root URLByAppendingPathComponent:@"cache/receipt.json"];
    NSMutableDictionary *receipt = [LCRecoveryReadJSON(receiptURL) mutableCopy];
    [receipt removeObjectForKey:@"packageRevision"];
    expect(LCRecoveryWriteJSON(receipt, receiptURL, &error), @"model an unbound old cache receipt");
    error = nil;
    expect(!LCRecoverySave(root, nil, nil, &error), @"a cache without package identity cannot be used as current");
    expect(!LCRecoveryValidateAutomaticCache(root, @"20261129.101", @"github-current-1", &error), @"automatic save also rejects unidentified cache");
    expect([previous isEqual:LCRecoveryHash(exported, nil)], @"missing identity leaves prior export alone");
    expect([NSFileManager.defaultManager removeItemAtURL:exported error:&error], @"replace fixture ZIP");
    expect([NSFileManager.defaultManager copyItemAtURL:fixture(@"20261129.101.zip") toURL:exported error:&error], @"provide the current package in selected folder");
    expect(LCRecoverySave(root, nil, nil, &error), @"manual save imports the matching current revision from the folder");
    expect([LCRecoveryHash(exported, nil) isEqual:LCRecoveryHash(fixture(@"20261129.101.zip"), nil)], @"current package is preserved byte for byte");
    expect(LCRecoveryCachePackage(fixture(@"20261129.102.zip"), fixture(@"Future.app"), root, &error), @"capture a verified newer update");
    expect(LCRecoverySave(root, nil, nil, &error), @"manual save can retain a newer verified cache");
    expect([LCRecoveryHash(exported, nil) isEqual:LCRecoveryHash(fixture(@"20261129.102.zip"), nil)], @"newer backup stays exact");
    expect(LCRecoveryCachePackage(fixture(@"20261129.101.zip"), TestBundle.bundleURL, root, &error), @"restore current cache for subsequent scenarios");
}

static NSURL *reusedPackage(NSString *hash, NSURL *destination, NSError **error) {
    dispatch_semaphore_t completed = dispatch_semaphore_create(0);
    __block NSURL *result = nil;
    __block NSError *failure = nil;
    [LCRecoveryBackup reusePackageWithSHA256:hash destination:destination completion:^(NSURL *url, NSError *problem) {
        result = url;
        failure = problem;
        dispatch_semaphore_signal(completed);
    }];
    expect(dispatch_semaphore_wait(completed, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) == 0, @"reuse completes without a main-thread wait");
    if (error) *error = failure;
    expect([LCRecoveryBackup switchBlockReason] == nil, @"reuse releases its activity before completion");
    return result;
}

static void downloadReuseScenarios(void) {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSURL *root = LCRecoveryRoot(nil);
    NSURL *future = fixture(@"20261129.102.zip");
    NSString *hash = LCRecoveryHash(future, nil);
    NSError *error = nil;
    NSData *originalBookmark = [LCRecoveryDefaults() dataForKey:LCRecoveryBookmarkKey];
    [LCRecoveryDefaults() removeObjectForKey:LCRecoveryBookmarkKey];
    expect([LCRecoveryBackup retainDownloadedPackage:future SHA256:hash error:&error], @"retain a completed download before extraction");
    NSURL *retained = [root URLByAppendingPathComponent:LCRecoveryDownloadedZIP];
    expect([hash isEqual:LCRecoveryHash(retained, nil)], @"a later extraction failure cannot lose the downloaded ZIP");
    NSURL *first = fixture(@"Retry/first.zip");
    expect([reusedPackage(hash, first, &error) isEqual:first] && !error, @"retry reuses completed download with no installed-version restriction");
    expect([reusedPackage(hash, first, &error) isEqual:first], @"same operation can reuse its existing verified temporary file");
    expect([LCRecoveryBackup capturePackage:first bundleURL:fixture(@"Future.app") error:&error], @"fully verified download becomes the one permanent cache");
    expect(![manager fileExistsAtPath:retained.path], @"promotion removes only the redundant private download");
    expect([reusedPackage(hash, fixture(@"Retry/cached.zip"), &error) isFileURL], @"next retry reuses permanent cache");
    NSString *wrong = [@"00" stringByAppendingString:[hash substringFromIndex:2]];
    if ([wrong isEqual:hash]) wrong = [@"ff" stringByAppendingString:[hash substringFromIndex:2]];
    expect(reusedPackage(wrong, fixture(@"Retry/missing.zip"), &error) == nil && !error, @"different content is a miss even with the same filename");
    expect(reusedPackage(@"invalid", fixture(@"Retry/invalid.zip"), &error) == nil && error != nil, @"invalid source hashes cannot bypass verification");
    error = nil;
    NSURL *pending = [root URLByAppendingPathComponent:@"download-pending.zip"];
    expect([manager copyItemAtURL:fixture(@"20261129.101.zip") toURL:pending error:&error], @"model a fully copied download before atomic promotion");
    NSString *currentHash = LCRecoveryHash(pending, nil);
    expect([reusedPackage(currentHash, fixture(@"Retry/pending.zip"), &error) isFileURL], @"complete interrupted temporary copy is reusable by hash");
    [manager removeItemAtURL:pending error:nil];
    expect([LCRecoveryBackup capturePackage:fixture(@"20261129.101.zip") bundleURL:TestBundle.bundleURL error:&error], @"restore current cache");
    if (originalBookmark) [LCRecoveryDefaults() setObject:originalBookmark forKey:LCRecoveryBookmarkKey];
}

static void sharedDeviceReuseScenarios(void) {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSURL *deviceOne = TestRoot;
    NSString *defaultsOne = TestDefaults;
    NSURL *shared = fixture(@"SharedDevices/livecontainer");
    NSURL *sharedZIP = [shared URLByAppendingPathComponent:LCRecoveryZIP];
    fixtureWrite(@"keep shared entry", [shared URLByAppendingPathComponent:@"install-local.sh"]);
    expect([manager copyItemAtURL:fixture(@"20261129.101.zip") toURL:sharedZIP error:nil], @"first device publishes to the shared folder");
    NSString *hash = LCRecoveryHash(sharedZIP, nil);
    NSDate *originalTime = [NSDate dateWithTimeIntervalSince1970:1000];
    expect([manager setAttributes:@{NSFileModificationDate: originalTime} ofItemAtPath:sharedZIP.path error:nil], @"mark shared file modification time");
    NSData *bookmark = [shared bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil relativeToURL:nil error:nil];
    TestRoot = fixture(@"SecondDevice");
    TestDefaults = [defaultsOne stringByAppendingString:@".second-device"];
    [LCRecoveryDefaults() setObject:bookmark forKey:LCRecoveryBookmarkKey];
    NSError *error = nil;
    NSURL *copy = fixture(@"Update/Complete.zip");
    expect([reusedPackage(hash, copy, &error) isEqual:copy] && !error, @"second device with no private cache reads the first device's shared ZIP");
    expect([LCRecoveryBackup retainDownloadedPackage:copy SHA256:hash error:&error], @"retain shared bytes for retries");
    expect([LCRecoveryBackup capturePackage:copy bundleURL:TestBundle.bundleURL error:&error], @"second device validates and caches the shared package");
    expect(LCRecoverySave(LCRecoveryRoot(nil), @"20261129.101", @"github-current-1", &error), @"second device can run automatic save");
    expect([hash isEqual:LCRecoveryHash(sharedZIP, nil)], @"shared ZIP remains byte-for-byte unchanged");
    expect([[manager attributesOfItemAtPath:sharedZIP.path error:nil][NSFileModificationDate] isEqual:originalTime], @"identical ZIP is not rewritten or queued for another cloud upload");
    expect([manager contentsOfDirectoryAtPath:shared.path error:nil].count == 2, @"shared folder still contains only its permanent entry and ZIP");
    [manager removeItemAtURL:[LCRecoveryRoot(nil) URLByAppendingPathComponent:@"cache"] error:nil];
    [manager removeItemAtURL:copy error:nil];
    expect([manager removeItemAtURL:sharedZIP error:&error], @"model a shared ZIP not published yet");
    NSURL *lock = [shared URLByAppendingPathComponent:@".livecontainer-write-lock"];
    expect([manager createDirectoryAtURL:lock withIntermediateDirectories:NO attributes:nil error:&error], @"model another device publishing");
    expect(reusedPackage(hash, copy, &error) == nil && error.code == LCRecoveryCloudPending, @"an in-progress shared publication is a wait, not a server-download miss");
    [manager removeItemAtURL:lock error:nil];
    error = nil;
    expect(reusedPackage(hash, copy, &error) == nil && !error, @"an accessible empty folder is a genuine miss");
    [manager removeItemAtURL:shared error:nil];
    expect(reusedPackage(hash, copy, &error) == nil && error != nil, @"an unavailable selected folder cannot silently trigger a server download");
    [[NSUserDefaults standardUserDefaults] removePersistentDomainForName:TestDefaults];
    TestRoot = deviceOne;
    TestDefaults = defaultsOne;
    expect(LCRecoveryCloudNeedsDownload(@{NSURLIsUbiquitousItemKey: @YES, NSURLUbiquitousItemDownloadingStatusKey: NSURLUbiquitousItemDownloadingStatusNotDownloaded}), @"iCloud placeholder needs cloud materialization");
    expect(LCRecoveryCloudNeedsDownload(@{NSURLIsUbiquitousItemKey: @YES, NSURLUbiquitousItemDownloadingStatusKey: NSURLUbiquitousItemDownloadingStatusDownloaded}), @"outdated local iCloud copy must finish syncing");
    expect(LCRecoveryCloudNeedsDownload(@{NSURLIsUbiquitousItemKey: @YES, NSURLUbiquitousItemDownloadingStatusKey: NSURLUbiquitousItemDownloadingStatusCurrent, NSURLUbiquitousItemIsDownloadingKey: @YES}), @"active iCloud download is not a cache miss");
    expect(!LCRecoveryCloudNeedsDownload(@{NSURLIsUbiquitousItemKey: @YES, NSURLUbiquitousItemDownloadingStatusKey: NSURLUbiquitousItemDownloadingStatusCurrent}), @"current iCloud contents can be verified");
}

static void activityScenarios(void) {
    dispatch_semaphore_t ready = dispatch_semaphore_create(0);
    dispatch_semaphore_t release = dispatch_semaphore_create(0);
    dispatch_async(LCRecoveryQueue(), ^{
        dispatch_semaphore_signal(ready);
        dispatch_semaphore_wait(release, DISPATCH_TIME_FOREVER);
    });
    expect(dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) == 0, @"hold recovery queue before starting saves");
    __block NSUInteger completed = 0;
    [LCRecoveryBackup saveWithCompletion:^(NSError *error) {
        expect(error == nil, @"first asynchronous manual save completes");
        completed++;
        expect([[LCRecoveryBackup status][@"busy"] boolValue] && [LCRecoveryBackup switchBlockReason].length > 0,
               @"one completion cannot release protection for another pending save");
    }];
    [LCRecoveryBackup saveWithCompletion:^(NSError *error) {
        expect(error == nil && completed == 1, @"second asynchronous manual save completes in order");
        expect(![[LCRecoveryBackup status][@"busy"] boolValue] && [LCRecoveryBackup switchBlockReason] == nil,
               @"successful completion releases switch protection");
        [LCRecoveryDefaults() setBool:YES forKey:LCRecoveryAutomaticKey];
        [LCRecoveryBackup publishAutomaticallyForBuild:@"20261129.101" packageRevision:@"github-previous-1" completion:^(BOOL saved, NSError *failure) {
            expect(!saved && failure != nil, @"automatic identity/build failure is reported");
            expect([LCRecoveryBackup switchBlockReason] == nil && ![[LCRecoveryBackup status][@"busy"] boolValue],
                   @"failed save also releases switch protection");
            [[NSUserDefaults standardUserDefaults] removePersistentDomainForName:TestDefaults];
            printf("Recovery ZIP identity, exact reuse, atomic export and pending-task switch protection checks passed.\n");
            exit(0);
        }];
        expect([LCRecoveryBackup switchBlockReason].length > 0, @"automatic save protects immediately before its queue executes");
    }];
    expect([[LCRecoveryBackup status][@"busy"] boolValue] && [LCRecoveryBackup switchBlockReason].length > 0,
           @"manual save protects synchronously while its work is still queued");
    dispatch_semaphore_signal(release);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        expect(NO, @"asynchronous recovery completions timed out");
    });
}

static void automaticCacheScenarios(void) {
    NSError *error = nil;
    NSURL *root = LCRecoveryRoot(&error);
    NSURL *directory = fixture(@"ExistingExport/livecontainer");
    NSURL *entry = [directory URLByAppendingPathComponent:@"install-local.sh"];
    fixtureWrite(@"keep reusable entry exactly", entry);
    NSData *bookmark = [directory bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil relativeToURL:nil error:&error];
    expect(bookmark != nil, @"configure recovery folder");
    [LCRecoveryDefaults() setObject:bookmark forKey:LCRecoveryBookmarkKey];
    expect(LCRecoverySave(root, @"20261129.101", @"github-current-1", &error), @"save downloaded update before replacement");
    NSURL *exported = [directory URLByAppendingPathComponent:LCRecoveryZIP];
    NSString *original = LCRecoveryHash(exported, nil);
    expect([original isEqual:LCRecoveryHash(fixture(@"20261129.101.zip"), nil)], @"export exact ZIP without repacking");
    expect([NSFileManager.defaultManager contentsOfDirectoryAtPath:directory.path error:nil].count == 2, @"only entry and ZIP exported");
    expect([[NSString stringWithContentsOfURL:entry encoding:NSUTF8StringEncoding error:nil] isEqual:@"keep reusable entry exactly"], @"existing entry unchanged");
    expect(!LCRecoverySave(root, @"20261129.102", @"github-current-1", &error), @"wrong update build rejected");
    expect([original isEqual:LCRecoveryHash(exported, nil)], @"wrong build leaves previous ZIP");
    expect(!LCRecoverySave(root, @"20261129.101", @"github-previous-1", &error), @"same build with another verified update revision rejected");
    expect([original isEqual:LCRecoveryHash(exported, nil)], @"wrong revision leaves previous ZIP");
    fixtureWrite(@"damaged", [root URLByAppendingPathComponent:[@"cache/" stringByAppendingString:LCRecoveryZIP]]);
    expect(!LCRecoverySave(root, @"20261129.101", @"github-current-1", &error), @"damaged automatic cache rejected");
    expect([original isEqual:LCRecoveryHash(exported, nil)], @"failed auto-save leaves previous ZIP");
    expect(LCRecoverySave(root, nil, nil, &error), @"manual save reuses ZIP already in selected folder");
}

static void publicationScenarios(void) {
    NSURL *stage = fixture(@"Export");
    NSURL *destination = fixture(@"External/livecontainer");
    NSFileManager *manager = NSFileManager.defaultManager;
    for (NSString *name in @[@"install-local.sh", LCRecoveryZIP]) fixtureWrite([@"new " stringByAppendingString:name], [stage URLByAppendingPathComponent:name]);
    fixtureWrite(@"old complete ZIP", [destination URLByAppendingPathComponent:LCRecoveryZIP]);
    NSURL *lock = [destination URLByAppendingPathComponent:@".livecontainer-write-lock"];
    [manager createDirectoryAtURL:lock withIntermediateDirectories:NO attributes:nil error:nil];
    NSError *error = nil;
    expect(!LCRecoveryPublish(stage, destination, &error), @"reject simultaneous folder writer");
    expect([manager fileExistsAtPath:lock.path], @"do not steal the other writer lock");
    expect([[NSString stringWithContentsOfURL:[destination URLByAppendingPathComponent:LCRecoveryZIP] encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"old complete ZIP"], @"old ZIP survived lock rejection");
    [manager removeItemAtURL:lock error:nil];
    NSURL *stale = [destination URLByAppendingPathComponent:@".livecontainer-pending-app/partial"];
    fixtureWrite(@"aborted export", stale);
    error = nil;
    expect(LCRecoveryPublish(stage, destination, &error), @"publish complete package");
    expect(![manager fileExistsAtPath:lock.path] && ![manager fileExistsAtPath:stale.path], @"current task leftovers reclaimed");
    NSString *latest = LCRecoveryHash([destination URLByAppendingPathComponent:LCRecoveryZIP], nil);
    [manager removeItemAtURL:[stage URLByAppendingPathComponent:LCRecoveryZIP] error:nil];
    error = nil;
    expect(!LCRecoveryPublish(stage, destination, &error), @"reject incomplete export");
    expect([latest isEqualToString:LCRecoveryHash([destination URLByAppendingPathComponent:LCRecoveryZIP], nil)], @"previous complete ZIP retained on copy failure");
}

int main(int argc, char **argv) {
    @autoreleasepool {
        TestRoot = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]] isDirectory:YES];
        TestDefaults = [@"com.livecontainer.recovery-tests." stringByAppendingString:NSUUID.UUID.UUIDString];
        makeBundle();
        cacheScenarios();
        automaticCacheScenarios();
        identityScenarios();
        downloadReuseScenarios();
        sharedDeviceReuseScenarios();
        publicationScenarios();
        activityScenarios();
    }
    dispatch_main();
    return 0;
}
