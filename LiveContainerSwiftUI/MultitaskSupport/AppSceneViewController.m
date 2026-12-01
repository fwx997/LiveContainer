//
//  AppSceneView.m
//  LiveContainer
//
//  Created by s s on 2025/5/17.
//
#import "AppSceneViewController.h"
#import "DecoratedAppSceneViewController.h"
#import "LiveContainerSwiftUI-Swift.h"
#import "../../LiveContainerSwiftUI/Utilities/LCUtils.h"
#import "PiPManager.h"
#import "LCMediaPiPController.h"
#import "Localization.h"
#import "LCSharedUtils.h"
#import "utils.h"
#import "UIKitPrivate+MultitaskSupport.h"
#import "../../LiveContainer/LCOrientationBridge.h"

API_AVAILABLE(ios(16.0))
@interface LCOrientationRequestReceiver : NSObject <NSXPCListenerDelegate, LCOrientationHost>
@property(nonatomic, weak) AppSceneViewController *sceneViewController;
@property(nonatomic, strong) NSXPCListener *listener;
@property(nonatomic, strong) NSXPCConnection *connection;
@property(nonatomic) BOOL invalidated;
@property(nonatomic) BOOL usesExplicitOrientation;
@property(nonatomic) BOOL observingPlayback, pictureInPictureActive, hostActive;
@property(nonatomic, copy) NSDictionary *mediaDescriptor, *mediaState;
- (void)publishPlaybackState;
- (void)invalidate;
@end

@implementation LCOrientationRequestReceiver
- (instancetype)init {
    self = [super init];
    if (self) {
        _listener = [NSXPCListener anonymousListener];
        _listener.delegate = self;
        [_listener resume];
        _hostActive = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserver:self selector:@selector(hostActivityChanged:) name:UIApplicationDidBecomeActiveNotification object:nil];
        [center addObserver:self selector:@selector(hostActivityChanged:) name:UIApplicationWillResignActiveNotification object:nil];
        [center addObserver:self selector:@selector(hostActivityChanged:) name:UIApplicationDidEnterBackgroundNotification object:nil];
    }
    return self;
}

- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection {
    @synchronized (self) {
        if (self.invalidated || self.connection) return NO;
        self.connection = connection;
    }
    connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(LCOrientationHost)];
    connection.exportedObject = self;
    connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(LCContainerPlaybackGuest)];
    __weak typeof(self) weakSelf = self;
    __weak NSXPCConnection *weakConnection = connection;
    connection.interruptionHandler = ^{ [weakConnection invalidate]; };
    connection.invalidationHandler = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            LCOrientationRequestReceiver *receiver = weakSelf;
            if (!receiver) return;
            @synchronized (receiver) {
                if (receiver.connection != weakConnection) return;
                receiver.connection = nil;
                receiver.observingPlayback = NO;
                receiver.usesExplicitOrientation = NO;
            }
            AppSceneViewController *vc = receiver.sceneViewController;
            receiver.mediaDescriptor = nil;
            [PiPManager.shared containerMediaPlaybackDidChangeForVC:vc];
            receiver.mediaState = nil;
            if ([vc.delegate respondsToSelector:@selector(appSceneVCOrientationConnectionDidInvalidate:)]) {
                [vc.delegate appSceneVCOrientationConnectionDidInvalidate:vc];
            }
        });
    };
    [connection resume];
    return YES;
}

- (void)requestInterfaceOrientations:(NSUInteger)orientations {
    NSXPCConnection *originConnection = NSXPCConnection.currentConnection;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        LCOrientationRequestReceiver *receiver = weakSelf;
        if (!receiver) return;
        @synchronized (receiver) {
            if (receiver.invalidated || receiver.connection != originConnection) return;
        }
        if (receiver.usesExplicitOrientation) return;
        AppSceneViewController *vc = receiver.sceneViewController;
        if ([vc.delegate respondsToSelector:@selector(appSceneVC:didRequestInterfaceOrientations:)]) {
            [vc.delegate appSceneVC:vc didRequestInterfaceOrientations:orientations];
        }
    });
}

- (void)requestInterfaceOrientations:(NSUInteger)orientations fullscreen:(BOOL)fullscreen reply:(LCOrientationReply)reply {
    NSXPCConnection *origin = NSXPCConnection.currentConnection;
    dispatch_async(dispatch_get_main_queue(), ^{
        LCOrientationReply finish = LCOrientationReplyOnce(reply);
        if (self.invalidated || !origin || self.connection != origin) {
            finish(LCOrientationFailure(@"connection_lost", YES));
            return;
        }
        self.usesExplicitOrientation = fullscreen;
        AppSceneViewController *vc = self.sceneViewController;
        SEL selector = @selector(appSceneVC:didRequestInterfaceOrientations:fullscreen:reply:);
        if (!vc.isAppRunning || ![vc.delegate respondsToSelector:selector]) {
            finish(LCOrientationFailure(@"guest_unavailable", YES));
            return;
        }
        [vc.delegate appSceneVC:vc didRequestInterfaceOrientations:orientations fullscreen:fullscreen reply:finish];
    });
}

- (void)invalidate {
    self.mediaDescriptor = nil;
    [PiPManager.shared containerMediaPlaybackDidChangeForVC:self.sceneViewController];
    @synchronized (self) {
        self.invalidated = YES;
        self.observingPlayback = NO;
        [NSNotificationCenter.defaultCenter removeObserver:self];
        [self.connection invalidate];
        self.connection = nil;
        [self.listener invalidate];
        self.listener = nil;
    }
}

- (void)requestDisplayBrightness:(NSDictionary *)request reply:(LCOrientationReply)reply {
    NSXPCConnection *origin = NSXPCConnection.currentConnection;
    dispatch_async(dispatch_get_main_queue(), ^{
        LCOrientationReply finish = LCOrientationReplyOnce(reply);
        AppSceneViewController *vc = self.sceneViewController;
        SEL selector = @selector(appSceneVC:didRequestDisplayBrightness:reply:);
        if (self.invalidated || !origin || self.connection != origin ||
            !vc.isAppRunning || ![vc.delegate respondsToSelector:selector]) {
            finish(@{@"version": @1, @"supported": @YES, @"applied": @NO});
            return;
        }
        [vc.delegate appSceneVC:vc didRequestDisplayBrightness:request reply:finish];
    });
}

- (void)observeContainerPlaybackState {
    NSXPCConnection *origin = NSXPCConnection.currentConnection;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.invalidated || !origin || self.connection != origin) return;
        self.observingPlayback = YES;
        [self publishPlaybackState];
    });
}

- (void)hostActivityChanged:(NSNotification *)notification {
    self.hostActive = [notification.name isEqualToString:UIApplicationDidBecomeActiveNotification];
    [self publishPlaybackState];
}

- (void)updateContainerMediaPlayback:(NSDictionary *)descriptor {
    NSXPCConnection *origin = NSXPCConnection.currentConnection;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.invalidated || !origin || self.connection != origin || !self.sceneViewController.isAppRunning) return;
        NSDictionary *value = [LCMediaPiPController validatedDescriptor:descriptor];
        if (!value) return;
        BOOL sameSession = [value[@"session"] isEqual:self.mediaDescriptor[@"session"]];
        if (sameSession && [value[@"revision"] longLongValue] <= [self.mediaDescriptor[@"revision"] longLongValue]) return;
        if (![value[@"available"] boolValue] && !sameSession) return;
        // Keep the cleared session's revision so a delayed earlier snapshot
        // cannot resurrect a player that its page already disposed.
        self.mediaDescriptor = value;
        [PiPManager.shared containerMediaPlaybackDidChangeForVC:self.sceneViewController];
    });
}

- (void)publishPlaybackState {
    if (self.invalidated || !self.observingPlayback || !self.connection) return;
    NSMutableDictionary *state = [@{
        @"version": @1, @"supported": @YES, @"connected": @YES,
        @"active": @(self.pictureInPictureActive && self.sceneViewController.isAppRunning),
        @"hostActive": @(self.hostActive),
        @"mediaSupported": @YES,
    } mutableCopy];
    if (self.mediaState) [state addEntriesFromDictionary:self.mediaState];
    NSDictionary *descriptor = self.sceneViewController.containerMediaPlayback;
    BOOL ownsMedia = [self.mediaState[@"mediaSession"] isEqual:descriptor[@"session"]];
    state[@"mediaActive"] = @([self.mediaState[@"mediaActive"] boolValue] && ownsMedia && self.sceneViewController.isAppRunning);
    id<LCContainerPlaybackGuest> guest = [self.connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        NSLog(@"[LCPlayback] State delivery failed: %@", error.localizedDescription);
    }];
    [guest containerPlaybackStateDidChange:state];
}
@end

@interface AppSceneViewController()
@property int resizeDebounceToken;
@property CFTimeInterval lastResizeRequestTime;
@property CGPoint normalizedOrigin;
@property bool isNativeWindow;
@property NSUUID* identifier;
@property(nonatomic, strong) LCOrientationRequestReceiver *orientationReceiver;
@end

@interface AppSceneViewController()
@property(nonatomic) UIWindowScene *hostScene;
@property(nonatomic) NSString *sceneID;
@property(nonatomic) NSExtension* extension;
@property(nonatomic) bool isAppTerminationCleanUpCalled;
@end

@implementation AppSceneViewController

static __weak AppSceneViewController *cellularSideStoreScene;

+ (BOOL)deliverSideStoreCellularCallback:(NSURL*)url {
    AppSceneViewController *scene = cellularSideStoreScene;
    if (!scene.isAppRunning || !scene.presenter) {
        return NO;
    }
    // Reuse the live guest scene; callbacks must not create a new refresh or app.
    [scene openURLScheme:url.absoluteString];
    return YES;
}


- (instancetype)initWithBundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID delegate:(id<AppSceneViewControllerDelegate>)delegate {
    self = [super initWithNibName:nil bundle:nil];
    self.delegate = delegate;
    self.dataUUID = dataUUID;
    self.bundleId = bundleId;
    self.scaleRatio = 1.0;
    self.isAppTerminationCleanUpCalled = false;
    self.isNativeWindow = [NSUserDefaults.lcSharedDefaults integerForKey:@"LCMultitaskMode" ] == 1;
    
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        UIKitFixesInit();
    });
    
    // init extension
    NSError* error = nil;
    _extension = [NSExtension extensionWithIdentifier:LCUtils.liveProcessBundleIdentifier error:&error];
    if(error) {
        [delegate appSceneVC:self didInitializeWithError:error];
        return nil;
    }
    _extension.preferredLanguages = @[];
    
    NSExtensionItem *item = [NSExtensionItem new];
    NSMutableArray* bookmarks = [NSMutableArray array];
    NSMutableDictionary *userInfo = @{
        @"hostUrlScheme": NSUserDefaults.lcAppUrlScheme,
        @"selected": _bundleId,
        @"selectedContainer": _dataUUID,
        @"bookmarks": bookmarks,
        @"lcHomePath": NSHomeDirectory(),
    }.mutableCopy;

    // Each virtual guest gets its own endpoint; native windows keep UIKit's path.
    if (!self.isNativeWindow) {
        self.orientationReceiver = [LCOrientationRequestReceiver new];
        self.orientationReceiver.sceneViewController = self;
        userInfo[LCOrientationEndpointKey] = self.orientationReceiver.listener.endpoint;
        userInfo[LCOrientationBridgeVersionKey] = @(LCOrientationBridgeVersion);
        userInfo[LCContainerPlaybackVersionKey] = @1;
        userInfo[LCContainerMediaVersionKey] = @1;
        userInfo[LCDisplayBrightnessVersionKey] = @1;
    }
    
    NSString* launchAppUrlScheme = [NSUserDefaults.standardUserDefaults stringForKey:@"launchAppUrlScheme"];
    [NSUserDefaults.lcUserDefaults removeObjectForKey:@"launchAppUrlScheme"];
    if(launchAppUrlScheme) {
        [userInfo setValue:launchAppUrlScheme forKey:@"launchAppUrlScheme"];
    }
    
    NSURL *docURL = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].lastObject;
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"LCSharePrivateDataWithLiveProcess"]) {
        NSData* bookmarkData = [docURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0];
        [bookmarks addObject:bookmarkData];
    } else {
        bool isSharedApp = false;
        NSBundle* bundle = [LCSharedUtils findBundleWithBundleId:bundleId isSharedAppOut:&isSharedApp];
        // when mutlitask with private app, we can restrict its sandbox to only its own container
        if (!isSharedApp) {
            NSURL *dataURL = [docURL URLByAppendingPathComponent:[NSString stringWithFormat:@"Data/Application/%@", dataUUID]];
            NSURL *tweaksURL = [docURL URLByAppendingPathComponent:@"Tweaks"];
            [bookmarks addObject:[bundle.bundleURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0]];
            NSData* containerBookmark = [dataURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0];
            if(containerBookmark) {
                [bookmarks addObject:containerBookmark];
            }
            [bookmarks addObject:[tweaksURL bookmarkDataWithOptions:(1<<11) includingResourceValuesForKeys:0 relativeToURL:0 error:0]];
        }
    }
    item.userInfo = userInfo;
    
    __weak typeof(self) weakSelf = self;
    [_extension setRequestCancellationBlock:^(NSUUID *uuid, NSError *error) {
        [weakSelf appTerminationCleanUp];
        [weakSelf.delegate appSceneVC:weakSelf didInitializeWithError:error];
    }];
    [_extension setRequestInterruptionBlock:^(NSUUID *uuid) {
        [weakSelf appTerminationCleanUp];
    }];
    [_extension beginExtensionRequestWithInputItems:@[item] completion:^(NSUUID *identifier) {
        if(identifier) {
            [MultitaskManager registerMultitaskContainerWithContainer:self.dataUUID];
            self.identifier = identifier;
            self.pid = [self.extension pidForRequestIdentifier:self.identifier];
            [delegate appSceneVC:self didInitializeWithError:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self setUpAppPresenter];
            });
        } else {
            NSError* error = [NSError errorWithDomain:@"LiveProcess" code:2 userInfo:@{NSLocalizedDescriptionKey: @"Failed to start app. Child process has unexpectedly crashed".localized}];
            [delegate appSceneVC:self didInitializeWithError:error];
        }
    }];
    
    return self;
}

- (void)setUpAppPresenter {
    RBSProcessPredicate* predicate = [PrivClass(RBSProcessPredicate) predicateMatchingIdentifier:@(self.pid)];
    FBProcessManager *manager = [PrivClass(FBProcessManager) sharedInstance];
    // At this point, the process is spawned and we're ready to create a scene to render in our app
    RBSProcessHandle* processHandle = [PrivClass(RBSProcessHandle) handleForPredicate:predicate error:nil];
    [manager registerProcessForAuditToken:processHandle.auditToken];
    UIApplicationSceneSpecification *specification = [UIApplicationSceneSpecification specification];
    
    void (^updateSceneSettings)(id) = ^void(UIMutableApplicationSceneSettings *settings) {
        settings.canShowAlerts = YES;
        settings.cornerRadiusConfiguration = [[PrivClass(BSCornerRadiusConfiguration) alloc] initWithTopLeft:self.view.layer.cornerRadius bottomLeft:self.view.layer.cornerRadius bottomRight:self.view.layer.cornerRadius topRight:self.view.layer.cornerRadius];
        settings.displayConfiguration = UIScreen.mainScreen.displayConfiguration;
        settings.foreground = YES;
        //settings.interruptionPolicy = 2; // reconnect
        settings.level = 1;
        settings.persistenceIdentifier = self.dataUUID;
        settings.statusBarDisabled = !self.isNativeWindow;
        //settings.previewMaximumSize =
        //settings.deviceOrientationEventsEnabled = YES;
        if(!self.usesHostingControllerAPI) {
            settings.safeAreaInsetsPortrait = self.view.safeAreaInsets;
        }
    };
    void (^updateSceneClientSettings)(id) = ^void(UIMutableApplicationSceneClientSettings *clientSettings) {
        clientSettings.interfaceOrientation = UIInterfaceOrientationPortrait;
        clientSettings.statusBarStyle = 0;
    };

    if (@available(iOS 18.0, *)) {
        // Use new API for iOS 18+. While some of these APIs are available since 17.0, we're only interested in fixing event deferring issue
        _UISceneHostingControllerAdvancedConfiguration *config = [[_UISceneHostingControllerAdvancedConfiguration alloc] initWithProcessIdentity:processHandle.identity];
        config.sceneSpecification = specification;
        if (@available(iOS 27.0, *)) {} else {
            // on 27 manually adding this is not need, also setAdditionalExtensions: doesn't exist for some reason
            config.additionalExtensions = [NSOrderedSet orderedSetWithArray:@[
                PrivClass(_UISceneHostingEventDeferringExtension),
            ]];
        }
        self.hostingController = [[_UISceneHostingController alloc] initWithAdvancedConfiguration:config];
        /// !! do NOT use self.hostingController.sceneView here as it breaks keyboard focus on iOS 26 below. I have no idea why this happens even though both return the same object. Maybe sceneView didn't initialize its ViewController properly?
        self.contentView = self.hostingController.sceneViewController.view;
        self.contentView.clipsToBounds = NO;
        // _scenePresenter was a property in 26, but made only ivar in 27
        self.presenter = [self.contentView valueForKey:@"_scenePresenter"];
        self.sceneID = self.presenter.identifier;
        FBScene *scene = self.presenter.scene;
        [scene configureParameters:^(FBSMutableSceneParameters *parameters) {
            [parameters updateSettingsWithBlock:updateSceneSettings];
            [parameters updateClientSettingsWithBlock:updateSceneClientSettings];
        }];
        
        /// Fix keyboard focus by setting up event deferring extension. Previously we worked around it by changing identifier, but that broke other things
        _UISceneEventDeferringHostComponent *deferringComponent = self.hostingController._eventDeferringComponent;
        NSAssert(deferringComponent, @"Unexpectedly nil _UISceneEventDeferringHostComponent");
        if (@available(iOS 27.0, *)) { // _UIKeyboardArbiterUsesDeferringGraph()
            /// UIKitCore`__85-[_UIRemoteViewControllerSceneHostingImpl _viewServiceHostSessionDidConnectToClient:]_block_invoke
            /// iOS 27 requires setting up _UISceneEventDeferringHostComponent for keyboard focus to work
            
            /// Replicate these methods since they are made private
            /// -[_UISceneEventDeferringHostComponent setFirstResponderTrackingSelectionPath:]:
            [deferringComponent setValue:self forKey:@"_firstResponderTrackingSelectionPath"];
            // if (!deferringComponent->_flags.clientIsInChain) return;
            /// -[_UISceneEventDeferringHostComponent becomeFirstResponderIfNecessary]:
            // if (deferringComponent->_flags.maintainHostFirstResponderWhenClientWantsKeyboard)
            
            deferringComponent.grantBehavior = 2;
            deferringComponent.selectionRequestBehavior = 2;
        }
        /// UIKitCore`-[_UISceneHostingController createSceneWithConfiguration:]
        /// Lower iOS uses _UISceneHostingEventDeferringExtension, no further setup needed
        
        // Now it's time to get the initial settings from decorated VC
        [self.delegate appSceneVCWillActivateScene:self];
        [self addChildViewController:self.hostingController.sceneViewController];
        
        // For new API, let FBSSceneObserver send host scene events instead of NSExtensionContext
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center removeObserver:self.extension name:UIApplicationDidBecomeActiveNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationWillResignActiveNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationDidEnterBackgroundNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationWillEnterForegroundNotification object:UIApp];
    } else {
        self.sceneID = [NSString stringWithFormat:@"sceneID:%@-%@", @"LiveProcess", self.dataUUID];
        FBSMutableSceneDefinition *definition = [PrivClass(FBSMutableSceneDefinition) definition];
        definition.identity = [PrivClass(FBSSceneIdentity) identityForIdentifier:self.sceneID];
        definition.clientIdentity = [PrivClass(FBSSceneClientIdentity) identityForProcessIdentity:processHandle.identity];
        definition.specification = specification;
        
        FBSMutableSceneParameters *parameters = [PrivClass(FBSMutableSceneParameters) parametersForSpecification:specification];
        [parameters updateSettingsWithBlock:updateSceneSettings];
        [parameters updateClientSettingsWithBlock:updateSceneClientSettings];
        FBScene *scene = [[PrivClass(FBSceneManager) sharedInstance] createSceneWithDefinition:definition initialParameters:parameters];
        self.presenter = [scene.uiPresentationManager createPresenterWithIdentifier:self.sceneID];
        [self.presenter modifyPresentationContext:^(UIMutableScenePresentationContext *context) {
            context.appearanceStyle = 2;
        }];
        [self.presenter activate];
        
        self.contentView = [[UIView alloc] init];
        [self.contentView addSubview:self.presenter.presentationView];
    }
    [self.view addSubview:_contentView];
    if ([self.bundleId isEqualToString:@"builtinSideStore"]) {
        cellularSideStoreScene = self;
    }
    
    // If we have a staging URL scheme, pass it now
    NSString *launchUrl = [NSUserDefaults.standardUserDefaults stringForKey:@"launchAppUrlScheme"];
    if(launchUrl) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"launchAppUrlScheme"];
        [self openURLScheme:launchUrl];
    }
    
    __weak typeof(self) weakSelf = self;
    [self.extension setRequestInterruptionBlock:^(NSUUID *uuid) {
        [weakSelf appTerminationCleanUp];
    }];
    self.contentView.layer.anchorPoint = CGPointMake(0, 0);
    self.contentView.layer.position = CGPointMake(0, 0);
    
    [self.view.window.windowScene _registerSettingsDiffActionArray:@[self] forKey:self.sceneID];
}

- (void)terminate {
    self.orientationReceiver.mediaDescriptor = nil;
    [PiPManager.shared containerMediaPlaybackDidChangeForVC:self];
    [self setContainerPictureInPictureActive:NO];
    if(self.isAppRunning) {
        [self.extension _kill:SIGTERM];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self.extension _kill:SIGKILL];
        });
    }
}

- (void)_performActionsForUIScene:(UIScene *)scene withUpdatedFBSScene:(id)fbsScene settingsDiff:(FBSSceneSettingsDiff *)diff fromSettings:(UIApplicationSceneSettings *)settings transitionContext:(id)context lifecycleActionType:(uint32_t)actionType {
    if(!self.isAppRunning) {
        [self appTerminationCleanUp];
    }
    if(!diff) return;
    
    UIMutableApplicationSceneSettings *baseSettings = [diff settingsByApplyingToMutableCopyOfSettings:settings];
    UIApplicationSceneTransitionContext *newContext = [context copy];
    newContext.actions = nil;
    [self.delegate appSceneVC:self didUpdateFromSettings:baseSettings transitionContext:newContext lifecycleActionType:actionType];
}

- (void)viewWillLayoutSubviews {
    /// For native window we let iPadOS handle it however it wants, which is usually live resize (autoresizingMask set in appSceneVCWillActivateScene)
    if(_contentView.autoresizingMask != (UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight)) {
        [self updateFrameWithSettingsBlock:nil];
    }
}
- (void)updateFrameWithSettingsBlock:(void (^)(UIMutableApplicationSceneSettings *settings))block {
    __block int currentDebounceToken = ++_resizeDebounceToken;
    dispatch_block_t queueBlock = ^{
        if(currentDebounceToken != self.resizeDebounceToken) {
            return;
        }
        [self updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
            settings.deviceOrientation = UIDevice.currentDevice.orientation;
            settings.interfaceOrientation = self.view.window.windowScene.interfaceOrientation;
            CGRect frame = self.view.frame;
            if(!self.usesHostingControllerAPI) {
                frame.size.width /= self.scaleRatio;
                frame.size.height /= self.scaleRatio;
            }
            if(UIInterfaceOrientationIsLandscape(settings.interfaceOrientation)) {
                CGSize size = frame.size;
                frame.size.width = size.height;
                frame.size.height = size.width;
            }
            settings.frame = frame;
            if(block) {
                block(settings);
            }
        }];
    };
    if(_shouldSkipDebounceOnce) {
        _shouldSkipDebounceOnce = NO;
        queueBlock();
    } else {
        dispatch_time_t delay = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC));
        dispatch_after(delay, dispatch_get_main_queue(), queueBlock);
    }
}
- (void)updateSettingsWithBlock:(void(^)(UIMutableApplicationSceneSettings *settings))updateSettingsBlock {
    if(_shouldIgnoreSceneUpdates) {
        // Ignore all updates when in PiP mode
        return;
    }
    
    if(!_hostingController && self.contentView) {
        // Legacy path
        [self.presenter.scene updateSettingsWithBlock:updateSettingsBlock];
        return;
    }
    
    /// iOS 18.0 path, most are automatically handled by setting values to _UISceneHostingViewController
    /// This is also reachable on legacy path when contentView is nil during early setup
    UIMutableApplicationSceneSettings *tempSettings = [self.presenter.scene.settings mutableCopy];
    if(!tempSettings) {
        tempSettings = [UIMutableApplicationSceneSettings new];
    }
    updateSettingsBlock(tempSettings);
    CGRect frame = tempSettings.frame;
    if(UIInterfaceOrientationIsLandscape(tempSettings.interfaceOrientation)) {
        frame = CGRectMake(frame.origin.x, frame.origin.y, frame.size.height, frame.size.width);
    }
    
    if (self.contentView) {
        BOOL isiOS26 = NO;
        if(@available(iOS 19.0, *)) { if(@available(iOS 27.0, *)) {} else isiOS26 = YES; }
        // Discard position
        frame.origin = CGPointZero;
        self.contentView.frame = frame;
    } else {
        // This method can be called while contentView is nil to set up initial frame
        self.view.frame = frame;
    }
}

- (BOOL)isAppRunning {
    return _pid > 0 && getpgid(_pid) > 0;
}

- (void)appTerminationCleanUp {
    if(_isAppTerminationCleanUpCalled) {
        return;
    }
    _isAppTerminationCleanUpCalled = true;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.orientationReceiver invalidate];
        self.orientationReceiver = nil;
        if(self.sceneID) {
            [[PrivClass(FBSceneManager) sharedInstance] destroyScene:self.sceneID withTransitionContext:nil];
        }
        if(self.usesHostingControllerAPI) {
            if(@available(iOS 17.0, *)) {
                [self.hostingController invalidate];
                [self.hostingController.sceneViewController removeFromParentViewController];
                self.hostingController = nil;
            }
        } else if(self.presenter){
            [self.presenter deactivate];
            [self.presenter invalidate];
        }
        self.presenter = nil;
        
        [self.delegate appSceneVCAppDidExit:self];
        [MultitaskManager unregisterMultitaskContainerWithContainer:self.dataUUID];
    });
}

- (void)setBackgroundNotificationEnabled:(bool)enabled {
    if(self.usesHostingControllerAPI) {
        /// Issue with new API: FBSSceneObserver takes priority over to send UIApplicationWillResignActiveNotification regressed #942,
        /// so here we make it foreground (UIApplicationDidBecomeActiveNotification) again.
        [self.presenter.scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
            settings.foreground = YES;
            settings.deactivationReasons = 0;
        }];
        return;
    }
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if(enabled) {
        // Re-add UIApplicationDidEnterBackgroundNotification
        [center addObserver:self.extension selector:@selector(_hostDidEnterBackgroundNote:) name:UIApplicationDidEnterBackgroundNotification object:UIApp];
        [center addObserver:self.extension selector:@selector(_hostWillResignActiveNote:) name:UIApplicationWillResignActiveNotification object:UIApp];
    } else {
        // Remove UIApplicationDidEnterBackgroundNotification so apps like YouTube can continue playing video
        [center removeObserver:self.extension name:UIApplicationDidEnterBackgroundNotification object:UIApp];
        [center removeObserver:self.extension name:UIApplicationWillResignActiveNotification object:UIApp];
    }
}

- (void)setContainerPictureInPictureActive:(BOOL)active {
    self.orientationReceiver.pictureInPictureActive = active;
    [self.orientationReceiver publishPlaybackState];
}

- (NSDictionary *)containerMediaPlayback {
    NSDictionary *descriptor = self.orientationReceiver.mediaDescriptor;
    return [descriptor[@"available"] boolValue] ? descriptor : nil;
}

- (void)setContainerMediaPlaybackState:(NSDictionary *)state pictureInPictureActive:(BOOL)active {
    self.orientationReceiver.mediaState = state;
    self.orientationReceiver.pictureInPictureActive = active;
    [self.orientationReceiver publishPlaybackState];
}

- (void)viewDidMoveToWindow:(UIWindow *)newWindow shouldAppearOrDisappear:(BOOL)appear {
    [super viewDidMoveToWindow:newWindow shouldAppearOrDisappear:appear];
    if(!newWindow) {
        if(self.sceneID) {
            [self.view.window.windowScene _unregisterSettingsDiffActionArrayForKey:self.sceneID];
        }
        self.delegate = nil;
    }
}

- (void)openURLScheme:(NSString *)urlString {
    [self.presenter.scene updateSettingsWithTransitionBlock:^(id settings) {
        // pull from UserDefaults.standard.setValue(launchURLStr, forKey: "launchAppUrlScheme")
        UIApplicationSceneTransitionContext *context = [UIApplicationSceneTransitionContext new];
        NSURL *url = [NSURL URLWithString:urlString];
        context.payload = @{UIApplicationLaunchOptionsURLKey: urlString};
        context.actions = [NSSet setWithObject:[[UIOpenURLAction alloc] initWithURL:url]];
        return context;
    }];
}

- (void)handleStatusBarTapAction:(UIAction *)action {
    [self.presenter.scene updateSettingsWithTransitionBlock:^(id settings) {
        UIApplicationSceneTransitionContext *context = [UIApplicationSceneTransitionContext new];
        context.actions = [NSSet setWithObject:action];
        return context;
    }];
}

- (BOOL)usesHostingControllerAPI {
    return _hostingController != nil;
}

- (void)dealloc {
    [_orientationReceiver invalidate];
}

@end
 
