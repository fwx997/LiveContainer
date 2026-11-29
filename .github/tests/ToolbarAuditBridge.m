#import <UIKit/UIKit.h>

@interface NSUserDefaults (PreviewCompanion)
+ (NSString *)builtInAppIdentifier;
@end

@interface LCSharedUtils : NSObject
+ (NSBundle *)hostAppBundle;
+ (NSURL *)appGroupPath;
@end
@implementation LCSharedUtils
+ (NSBundle *)hostAppBundle { return NSBundle.mainBundle; }
+ (NSURL *)appGroupPath { return [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject; }
@end

@interface LCRecoveryBackup : NSObject
@end
@implementation LCRecoveryBackup
+ (NSDictionary *)status { return @{@"configured": @YES, @"automatic": @YES, @"directoryName": @"livecontainer", @"cacheBuild": @"20261129.97.1", @"exportBuild": @"20261129.97.1"}; }
+ (void)setAutomatic:(BOOL)enabled {}
+ (BOOL)configureDirectory:(NSURL *)directory error:(NSError **)error { return YES; }
+ (void)saveWithCompletion:(void (^)(NSError *))completion { completion(nil); }
@end
@implementation NSUserDefaults (PreviewCompanion)
+ (NSString *)builtInAppIdentifier {
    NSArray *arguments = NSProcessInfo.processInfo.arguments;
    if ([arguments containsObject:@"lc-apps"] || [arguments containsObject:@"lc-sources"] || [arguments containsObject:@"download"]) return nil;
    return [arguments containsObject:@"si"] ? @"builtinSideInstaller" : @"builtinSideStore";
}
@end

// INSERT_DECLARATION
static NSString *const LCCompanionMenuID = @"lc.companion.switch";

@implementation LCCompanionBridge
+ (NSArray *)availableApps {
    return @[@{@"identifier": @"ui", @"name": @"LiveContainer"},
             @{@"identifier": @"builtinSideStore", @"name": @"SideStore"},
             @{@"identifier": @"builtinSideInstaller", @"name": @"SideInstaller"}];
}
+ (NSString *)currentAppIdentifier { return NSUserDefaults.builtInAppIdentifier ?: @"ui"; }
+ (NSString *)switchBlockReason { return nil; }
+ (BOOL)openApp:(NSString *)identifier { return YES; }
+ (BOOL)openApp:(NSString *)identifier URL:(NSURL *)url { return YES; }
+ (UIImage *)navigationIconForApp:(NSString *)identifier {
    UIImage *source = [UIImage imageNamed:identifier];
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(26, 26)];
    return [[renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, 26, 26) cornerRadius:6] addClip];
        [source drawInRect:CGRectMake(0, 0, 26, 26)];
    }] imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}
// INSERT_METHODS
@end
