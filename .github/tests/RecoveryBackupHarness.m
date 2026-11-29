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
    for (NSString *name in @[@"bad-core.zip", @"bad-script.zip", @"bad-sums.zip", @"duplicate.zip", @"bare.ipa", @"20261129.102.zip"]) {
        error = nil;
        expect(!LCRecoveryCachePackage(fixture(name), TestBundle.bundleURL, root, &error), @"reject corrupt or mismatched update");
        expect([LCRecoveryHash(cached, nil) isEqual:original], @"failed capture preserves complete ZIP");
    }
    NSURL *prepared = fixture(@"prepared");
    NSURL *ipa = [LCRecoveryBackup preparePackage:zip destination:prepared error:&error];
    expect(ipa != nil && [NSFileManager.defaultManager fileExistsAtPath:ipa.path], @"prepare inner IPA for installation");
    expect([NSFileManager.defaultManager fileExistsAtPath:[prepared URLByAppendingPathComponent:@"siboot-aarch64"].path], @"prepare external siboot");
    expect([[LCRecoveryBackup status][@"cacheBuild"] isEqual:@"20261129.101"], @"report cached ZIP build");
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
    expect(LCRecoverySave(root, @"20261129.101", &error), @"save downloaded update before replacement");
    NSURL *exported = [directory URLByAppendingPathComponent:LCRecoveryZIP];
    NSString *original = LCRecoveryHash(exported, nil);
    expect([original isEqual:LCRecoveryHash(fixture(@"20261129.101.zip"), nil)], @"export exact ZIP without repacking");
    expect([NSFileManager.defaultManager contentsOfDirectoryAtPath:directory.path error:nil].count == 2, @"only entry and ZIP exported");
    expect([[NSString stringWithContentsOfURL:entry encoding:NSUTF8StringEncoding error:nil] isEqual:@"keep reusable entry exactly"], @"existing entry unchanged");
    expect(!LCRecoverySave(root, @"20261129.102", &error), @"wrong update build rejected");
    expect([original isEqual:LCRecoveryHash(exported, nil)], @"wrong build leaves previous ZIP");
    fixtureWrite(@"damaged", [root URLByAppendingPathComponent:[@"cache/" stringByAppendingString:LCRecoveryZIP]]);
    expect(!LCRecoverySave(root, @"20261129.101", &error), @"damaged automatic cache rejected");
    expect([original isEqual:LCRecoveryHash(exported, nil)], @"failed auto-save leaves previous ZIP");
    expect(LCRecoverySave(root, nil, &error), @"manual save reuses ZIP already in selected folder");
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
        publicationScenarios();
        [[NSUserDefaults standardUserDefaults] removePersistentDomainForName:TestDefaults];
        printf("Recovery complete-ZIP cache, unchanged reusable entry and atomic export checks passed.\n");
    }
    return 0;
}
