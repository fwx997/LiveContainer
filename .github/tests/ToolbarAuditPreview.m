#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString *const LCCompanionMenuID = @"lc.companion.switch";

@interface LCCompanionBridge : NSObject
+ (NSArray *)availableApps;
+ (NSString *)currentAppIdentifier;
+ (NSString *)switchBlockReason;
+ (UIImage *)navigationIconForApp:(NSString *)identifier;
+ (UIImage *)currentNavigationIcon;
+ (UIButton *)navigationButton;
+ (UIMenu *)navigationMenu;
+ (BOOL)openApp:(NSString *)identifier;
@end

@implementation LCCompanionBridge
+ (NSArray *)availableApps {
    return @[@{@"identifier": @"ui", @"name": @"LiveContainer"},
             @{@"identifier": @"builtinSideStore", @"name": @"SideStore"},
             @{@"identifier": @"builtinSideInstaller", @"name": @"SideInstaller"}];
}
+ (NSString *)currentAppIdentifier { return @"builtinSideStore"; }
+ (NSString *)switchBlockReason { return nil; }
+ (BOOL)openApp:(NSString *)identifier { return YES; }
+ (UIImage *)navigationIconForApp:(NSString *)identifier {
    UIImage *source = [UIImage imageNamed:identifier];
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(26, 26)];
    return [[renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, 26, 26) cornerRadius:6] addClip];
        [source drawInRect:CGRectMake(0, 0, 26, 26)];
    }] imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}
// INSERT_MENU
@end

@interface PreviewDelegate : UIResponder <UIApplicationDelegate, UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow *window;
@property(nonatomic, strong) UIViewController *root;
@property(nonatomic, strong) UIBarButtonItem *plus;
@property(nonatomic, strong) UIBarButtonItem *switcher;
@property(nonatomic) NSInteger actions;
@end

@implementation PreviewDelegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options { return YES; }

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    NSArray *args = NSProcessInfo.processInfo.arguments;
    self.root = [UIViewController new];
    self.root.title = @"我的应用";
    self.root.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.plus = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(add:)];
    self.plus.accessibilityIdentifier = @"ss.install";
    if ([args containsObject:@"native"] || [args containsObject:@"native-group"]) {
        self.switcher = [[UIBarButtonItem alloc] initWithTitle:nil image:[LCCompanionBridge currentNavigationIcon]
                                                      target:nil action:nil menu:[LCCompanionBridge navigationMenu]];
    } else {
        self.switcher = [[UIBarButtonItem alloc] initWithCustomView:[LCCompanionBridge navigationButton]];
    }
    self.switcher.accessibilityIdentifier = LCCompanionMenuID;
    self.switcher.accessibilityLabel = @"切换 LiveContainer、SideStore 或 SideInstaller";
    NSMutableArray *items = [NSMutableArray arrayWithObject:self.plus];
    if ([args containsObject:@"negative"]) {
        UIBarButtonItem *space = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFixedSpace target:nil action:nil];
        space.width = -16;
        [items addObject:space];
    }
    [items addObject:self.switcher];
    self.root.navigationItem.leftBarButtonItems = items;
    if ([args containsObject:@"native-group"]) {
        self.root.navigationItem.leadingItemGroups = @[[UIBarButtonItemGroup fixedGroupWithRepresentativeItem:nil items:items]];
    }
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:self.root];
    navigation.navigationBar.prefersLargeTitles = YES;
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.overrideUserInterfaceStyle = [args containsObject:@"dark"] ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
    self.window.rootViewController = navigation;
    [self.window makeKeyAndVisible];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self ready]; });
}

- (void)add:(UIBarButtonItem *)sender {
    NSAssert(sender == self.plus, @"Original bar item must receive the action");
    self.actions++;
}

- (NSArray<UIView *> *)views {
    NSMutableArray *pending = [self.window.windowScene.windows mutableCopy];
    NSMutableArray *result = [NSMutableArray array];
    while (pending.count) {
        UIView *view = pending.lastObject;
        [pending removeLastObject];
        [result addObject:view];
        [pending addObjectsFromArray:view.subviews];
    }
    return result;
}

- (void)ready {
    if ([NSProcessInfo.processInfo.arguments containsObject:@"opened"]) {
        for (UIView *view in [self views]) {
            if (![view isKindOfClass:UIButton.class]) continue;
            UIButton *button = (UIButton *)view;
            if (!button.menu) continue;
            [button performPrimaryAction];
            break;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self record]; });
        return;
    }
    [self record];
}

- (void)record {
    NSMutableArray *frames = [NSMutableArray array];
    NSMutableArray *labels = [NSMutableArray array];
    for (UIView *view in [self views]) {
        if (view.hidden || view.alpha == 0) continue;
        NSMutableDictionary *row = [@{@"class": NSStringFromClass(view.class), @"id": view.accessibilityIdentifier ?: @"",
                                     @"frame": NSStringFromCGRect([view convertRect:view.bounds toView:self.window])} mutableCopy];
        if ([view isKindOfClass:UIImageView.class] && ((UIImageView *)view).image) {
            row[@"imageSize"] = NSStringFromCGSize(((UIImageView *)view).image.size);
        }
        if ([view isKindOfClass:UIButton.class]) {
            UIButton *button = (UIButton *)view;
            row[@"menu"] = @(button.menu != nil);
            row[@"systemMenu"] = @(button.contextMenuInteraction != nil);
        }
        if ([view isKindOfClass:UILabel.class] && ((UILabel *)view).text) [labels addObject:((UILabel *)view).text];
        [frames addObject:row];
    }
    NSDictionary *result = @{@"frames": frames, @"labels": labels, @"actions": @(self.actions),
                             @"nativeMenu": @(self.switcher.menu != nil), @"expectedCurrent": @"builtinSideStore"};
    NSURL *documents = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    [[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingPrettyPrinted error:nil]
        writeToURL:[documents URLByAppendingPathComponent:@"layout.json"] atomically:YES];
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(PreviewDelegate.class)); }
}
