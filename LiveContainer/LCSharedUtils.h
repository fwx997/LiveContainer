@import Foundation;

@interface LCSharedUtils : NSObject
+ (NSString*) teamIdentifier;
+ (NSString *)appGroupID;
+ (NSURL*) appGroupPath;
+ (NSString *)certificatePassword;
+ (BOOL)launchToGuestAppWithClassicMode:(NSUInteger)classicMode;
+ (BOOL)launchToGuestAppWithURL:(NSURL *)url;
+ (void)setWebPageUrlForNextLaunch:(NSString*)urlString;
+ (BOOL)isLCSchemeInUse:(NSString*)lc;
+ (NSString*)getContainerUsingLCSchemeWithFolderName:(NSString*)folderName;
+ (void)setContainerUsingByLC:(NSString*)lc folderName:(NSString*)folderName auditToken:(uint64_t)val57;
+ (void)moveSharedAppFolderBack;
+ (NSBundle*)findBundleWithBundleId:(NSString*)bundleId isSharedAppOut:(bool*)isSharedAppOut;
+ (void)dumpPreferenceToPath:(NSString*)plistLocationTo dataUUID:(NSString*)dataUUID;
+ (NSString*)findDefaultContainerWithBundleId:(NSString*)bundleId;
+ (NSArray<NSString*>*)lcUnorderedUrlSchemes;
+ (NSArray<NSString*>*)lcUrlSchemes;
+ (BOOL)handleSideStoreCellularCallback:(NSURL*)url;
+ (void)recoverPendingSideStoreCellularData;
+ (NSDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *)builtInApps;
+ (NSBundle *)hostAppBundle;
+ (NSURL *)builtInAppURL:(NSString *)identifier;
+ (BOOL)builtInAppExists:(NSString *)identifier;
@end

// One configuration owned by Live, readable from each embedded application.
@interface LCCombinedSettings : NSObject
+ (NSDictionary<NSString *, id> * _Nonnull)configuration;
+ (BOOL)updateConfiguration:(NSDictionary<NSString *, id> * _Nonnull)changes error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(update(_:));
+ (NSURL * _Nullable)normalizedUpdateURL:(NSString * _Nonnull)address NS_SWIFT_NAME(normalizedUpdateURL(_:));
+ (NSURL * _Nullable)customVPNURL:(NSString * _Nonnull)address NS_SWIFT_NAME(customVPNURL(_:));
+ (NSURL * _Nullable)vpnLaunchURLWithCallbackScheme:(NSString * _Nonnull)scheme NS_SWIFT_NAME(vpnLaunchURL(callbackScheme:));
@end

@interface LCNetworkAssistant : NSObject
+ (BOOL)enabled;
+ (void)run:(NSString * _Nonnull)operation completion:(void (^ _Nonnull)(NSString * _Nonnull status, NSString * _Nullable message))completion;
+ (BOOL)handleCallback:(NSURL * _Nonnull)url;
+ (void)offerInstallation;
+ (NSURL * _Nullable)shortcutFileURL;
@end

// Recovery files live in the host's shared container, including during self update.
@interface LCRecoveryBackup : NSObject
+ (NSDictionary<NSString *, id> * _Nonnull)status NS_SWIFT_NAME(status());
+ (NSString * _Nullable)switchBlockReason;
+ (BOOL)configureDirectory:(NSURL * _Nonnull)directory error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(configureDirectory(_:));
+ (void)setAutomatic:(BOOL)enabled NS_SWIFT_NAME(setAutomatic(_:));
+ (NSURL * _Nullable)preparePackage:(NSURL * _Nonnull)zip destination:(NSURL * _Nonnull)destination error:(NSError * _Nullable * _Nullable)error;
+ (void)reusePackageWithSHA256:(NSString * _Nonnull)sha256 destination:(NSURL * _Nonnull)destination completion:(void (^ _Nonnull)(NSURL * _Nullable package, NSError * _Nullable error))completion;
+ (BOOL)retainDownloadedPackage:(NSURL * _Nonnull)zip SHA256:(NSString * _Nonnull)sha256 error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)capturePackage:(NSURL * _Nonnull)zip bundleURL:(NSURL * _Nonnull)bundleURL error:(NSError * _Nullable * _Nullable)error;
+ (void)saveWithCompletion:(void (^ _Nonnull)(NSError * _Nullable error))completion NS_SWIFT_NAME(saveWithCompletion(_:));
+ (void)publishAutomaticallyForBuild:(NSString * _Nonnull)build packageRevision:(NSString * _Nonnull)packageRevision completion:(void (^ _Nonnull)(BOOL saved, NSError * _Nullable error))completion;
@end

// Main-thread bridge shared by the three separately loaded applications.
@class UIMenu, UIImage, UIButton;
@interface LCCompanionBridge : NSObject
+ (NSString *)currentAppIdentifier;
+ (NSString *)switchBlockReason;
+ (NSArray<NSDictionary<NSString *, NSString *> *> *)availableApps;
+ (BOOL)openApp:(NSString *)identifier NS_SWIFT_NAME(openApp(_:));
+ (BOOL)openApp:(NSString *)identifier URL:(NSURL * _Nullable)url NS_SWIFT_NAME(openApp(_:url:));
+ (BOOL)handleCompanionURL:(NSURL *)url NS_SWIFT_NAME(handleCompanionURL(_:));
+ (UIImage *)currentNavigationIcon;
+ (UIImage *)navigationIconForApp:(NSString *)identifier NS_SWIFT_NAME(navigationIcon(forApp:));
+ (UIButton *)navigationButton NS_SWIFT_NAME(makeNavigationButton());
+ (UIMenu *)navigationMenu;
+ (void)installNavigationMenus;
+ (void)setActivity:(NSString *)identifier reason:(NSString * _Nullable)reason NS_SWIFT_NAME(setActivity(_:reason:));
@end
