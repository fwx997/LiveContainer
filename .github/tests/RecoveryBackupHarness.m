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
        [LCRecoveryBackup saveAutomaticallyForBuild:@"20261129.101" packageRevision:@"github-previous-1" completion:^(NSError *failure) {
            expect(failure != nil, @"automatic identity/build failure is reported");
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
        publicationScenarios();
        activityScenarios();
    }
    dispatch_main();
    return 0;
}
