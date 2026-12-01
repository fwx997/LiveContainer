//
//  TabView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/8/21.
//

import Foundation
import SwiftUI

private struct LCCompanionMenuButton: UIViewRepresentable {
    func makeUIView(context: Context) -> UIButton {
        LCCompanionBridge.makeNavigationButton()
    }

    func updateUIView(_ button: UIButton, context: Context) {
        button.setImage(LCCompanionBridge.currentNavigationIcon(), for: .normal)
    }
}

struct LCCompanionToolbarControl: View {
    var showHelp: (() -> Void)? = nil

    var body: some View {
        if LCCompanionBridge.availableApps().count > 1 {
            LCCompanionMenuButton().frame(width: 44, height: 44)
        } else if let showHelp {
            Button("lc.common.help".loc, systemImage: "questionmark", action: showHelp)
        }
    }
}

final class LCInstallAndCompanionView: UIStackView {
    let installButton = UIButton(type: .system)
    let switchButton: UIButton = LCCompanionBridge.makeNavigationButton()
    let progress = UIActivityIndicatorView(style: .medium)

    init() {
        super.init(frame: .zero)
        axis = .horizontal
        spacing = 0
        let installSlot = UIView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        installButton.frame = installSlot.bounds
        installButton.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let symbol = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        installButton.setImage(UIImage(systemName: "plus", withConfiguration: symbol), for: .normal)
        installButton.tintColor = .label
        installButton.showsMenuAsPrimaryAction = true
        installButton.accessibilityIdentifier = "lc.appList.install"
        installButton.accessibilityLabel = "lc.appList.installation".loc
        progress.center = CGPoint(x: 22, y: 22)
        progress.hidesWhenStopped = true
        installSlot.addSubview(installButton)
        installSlot.addSubview(progress)
        addArrangedSubview(installSlot)
        addArrangedSubview(switchButton)
        NSLayoutConstraint.activate([
            installSlot.widthAnchor.constraint(equalToConstant: 44),
            installSlot.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

struct LCInstallAndCompanionControl: UIViewRepresentable {
    var isInstalling: Bool
    var installFromIPA: () -> Void
    var installFromURL: () -> Void

    func makeUIView(context: Context) -> LCInstallAndCompanionView {
        LCInstallAndCompanionView()
    }

    func updateUIView(_ view: LCInstallAndCompanionView, context: Context) {
        view.installButton.menu = UIMenu(children: [
            UIAction(title: "lc.appList.installFromIpa".loc, image: UIImage(systemName: "doc.badge.plus")) { _ in
                installFromIPA()
            },
            UIAction(title: "lc.appList.installFromUrl".loc, image: UIImage(systemName: "link.badge.plus")) { _ in
                installFromURL()
            }
        ])
        view.installButton.isHidden = isInstalling
        if isInstalling {
            view.progress.startAnimating()
        } else {
            view.progress.stopAnimating()
        }
        view.switchButton.setImage(LCCompanionBridge.currentNavigationIcon(), for: .normal)
    }
}

struct LCAddAndCompanionControl: UIViewRepresentable {
    var label: String
    var action: () -> Void

    func makeUIView(context: Context) -> LCInstallAndCompanionView {
        LCInstallAndCompanionView()
    }

    func updateUIView(_ view: LCInstallAndCompanionView, context: Context) {
        let identifier = UIAction.Identifier("lc.sources.add")
        view.installButton.menu = nil
        view.installButton.showsMenuAsPrimaryAction = false
        view.installButton.accessibilityIdentifier = identifier.rawValue
        view.installButton.accessibilityLabel = label
        view.installButton.removeAction(identifiedBy: identifier, for: .primaryActionTriggered)
        view.installButton.addAction(UIAction(identifier: identifier) { _ in action() }, for: .primaryActionTriggered)
        view.switchButton.setImage(LCCompanionBridge.currentNavigationIcon(), for: .normal)
    }
}

struct LCCompanionToolbarItem: ToolbarContent {
    var showHelp: (() -> Void)? = nil

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            LCCompanionToolbarControl(showHelp: showHelp)
        }
    }
}

struct LCTabView: View {
    @State var errorShow = false
    @State var crashReportShow = false
    @State var errorInfo = ""
    
    @EnvironmentObject var sharedModel : SharedModel
    @EnvironmentObject var sceneDelegate: SceneDelegate
    @State var shouldToggleMainWindowOpen = false
    @Environment(\.scenePhase) var scenePhase
    @StateObject var downloadHelper = DownloadHelper()

    let pub = NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)
    
    var body: some View {
        TabView(selection: $sharedModel.selectedTab) {
            if DataManager.shared.model.multiLCStatus != 2 {
                LCSourcesView()
                    .tabItem {
                        Label("lc.tabView.sources".loc, systemImage: "books.vertical")
                    }
                    .tag(LCTabIdentifier.sources)
            }
            LCAppListView()
                .tabItem {
                    Label("lc.tabView.apps".loc, systemImage: "square.stack.3d.up.fill")
                }
                .tag(LCTabIdentifier.apps)
            if DataManager.shared.model.multiLCStatus != 2 {
                LCTweaksView()
                    .tabItem{
                        Label("lc.tabView.tweaks".loc, systemImage: "wrench.and.screwdriver")
                    }
                    .tag(LCTabIdentifier.tweaks)
            }
            
            LCSettingsView()
                .tabItem {
                    Label("lc.tabView.settings".loc, systemImage: "gearshape.fill")
                }
                .tag(LCTabIdentifier.settings)
        }
        .downloadAlert(helper: downloadHelper)
        .environmentObject(downloadHelper)
        .alert("lc.common.error".loc, isPresented: $errorShow){
            Button("lc.common.ok".loc, action: {
            })
            Button("lc.common.copy".loc, action: {
                copyError()
            })
        } message: {
            Text(errorInfo)
        }
        .sheet(isPresented: $crashReportShow) {
            NavigationView {
                ScrollView {
                    Text(errorInfo)
                        .font(.system(size: 12).monospaced())
                        .fixedSize(horizontal: false, vertical: false)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if #available(iOS 16.0, *) {
                            if let log = UserDefaults.lcShared().url(forKey: "LC32BitTranslationLayerLogFile") {
                                ShareLink(item: log)
                            } else {
                                ShareLink(item: errorInfo)
                            }
                        } else {
                            Button("lc.common.copy".loc) {
                                copyError()
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("lc.common.ok".loc, action: {
                            crashReportShow = false
                        })
                    }
                }
                .navigationTitle("lc.common.error".loc)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task {
            closeDuplicatedWindow()
            checkLastLaunchError()
            checkTeamId()
            checkAndSaveBundleId()
            checkGetTaskAllow()
            checkPrivateContainerBookmark()
        }
        .onReceive(pub) { out in
            if let scene1 = sceneDelegate.window?.windowScene, let scene2 = out.object as? UIWindowScene, scene1 == scene2 {
                if shouldToggleMainWindowOpen {
                    DataManager.shared.model.mainWindowOpened = false
                }
            }
        }
        .onOpenURL { url in
            dispatchURL(url: url)
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                LCSharedUtils.recoverPendingSideStoreCellularData()
            }
        }
    }
    
    func dispatchURL(url: URL) {
        if LCSharedUtils.handleSideStoreCellularCallback(url) {
            return
        }
        if LCCompanionBridge.handleCompanionURL(url) { return }
        repeat {
            if url.isFileURL {
                sharedModel.selectedTab = .apps
                break
            }
            if url.scheme?.lowercased() == "sidestore" {
                sharedModel.selectedTab = .apps
                break
            }
            
            guard let host = url.host?.lowercased() else {
                return
            }
            
            switch host {
            case "livecontainer-launch", "install", "open-web-page", "open-url":
                sharedModel.selectedTab = .apps
            case "certificate":
                sharedModel.selectedTab = .settings
            case "source":
                sharedModel.selectedTab = .sources
            default:
                return
            }
            
        } while(false)

        sharedModel.deepLink = url
    }
    
    func closeDuplicatedWindow() {
        if let session = sceneDelegate.window?.windowScene?.session, DataManager.shared.model.mainWindowOpened {
            UIApplication.shared.requestSceneSessionDestruction(session, options: nil) { e in
                print(e)
            }
        } else {
            shouldToggleMainWindowOpen = true
        }
        DataManager.shared.model.mainWindowOpened = true
    }
    
    func checkLastLaunchError() {
        var errorStr = UserDefaults.standard.string(forKey: "error")
        
        if errorStr == nil && UserDefaults.standard.bool(forKey: "SigningInProgress") {
            errorStr = "lc.signer.crashDuringSignErr".loc
            UserDefaults.standard.removeObject(forKey: "SigningInProgress")
        }
        
        guard let errorStr else {
            return
        }
        UserDefaults.standard.removeObject(forKey: "error")
        errorInfo = errorStr
        crashReportShow = true
    }
    
    func copyError() {
        UIPasteboard.general.string = errorInfo
    }
    
    func checkTeamId() {
        if let certificateTeamId = UserDefaults.standard.string(forKey: "LCCertificateTeamId") {
            if DataManager.shared.model.multiLCStatus != 2 {
                return
            }
            
            guard let primaryLCTeamId = Bundle.main.infoDictionary?["PrimaryLiveContainerTeamId"] as? String else {
                print("Unable to find PrimaryLiveContainerTeamId")
                return
            }
            if certificateTeamId != primaryLCTeamId {
                errorInfo = "lc.settings.multiLC.teamIdMismatch".loc
                errorShow = true
                return
            }
            return
        }
        
        guard let currentTeamId = LCSharedUtils.teamIdentifier() else {
            print("Failed to determine team id.")
            return
        }
        
        if DataManager.shared.model.multiLCStatus == 2 {
            guard let primaryLCTeamId = Bundle.main.infoDictionary?["PrimaryLiveContainerTeamId"] as? String else {
                print("Unable to find PrimaryLiveContainerTeamId")
                return
            }
            if currentTeamId != primaryLCTeamId {
                errorInfo = "lc.settings.multiLC.teamIdMismatch".loc
                errorShow = true
                return
            }
        }
        UserDefaults.standard.set(currentTeamId, forKey: "LCCertificateTeamId")
    }
    
    func checkAndSaveBundleId() {
        if DataManager.shared.model.multiLCStatus == 2 {
            let scheme = UserDefaults.lcAppUrlScheme() ?? ""
            LCUtils.appGroupUserDefault.set(Bundle.main.bundleIdentifier, forKey: "LCBundleID.\(scheme)")
        }
        
        if UserDefaults.standard.bool(forKey: "LCBundleIdChecked") {
            return
        }
        
        let task = SecTaskCreateFromSelf(nil)
        guard let value = SecTaskCopyValueForEntitlement(task, "application-identifier" as CFString, nil), let appIdentifier = value.takeRetainedValue() as? String else {
            errorInfo = "Unable to determine application-identifier".loc
            errorShow = true
            return
        }
        
        guard let bundleId = Bundle.main.bundleIdentifier else {
            return
        }
        
        var correctBundleId = ""
        if appIdentifier.count > 11 {
            let startIndex = appIdentifier.index(appIdentifier.startIndex, offsetBy: 11)
            correctBundleId = String(appIdentifier[startIndex...])
        }
        
        if(bundleId != correctBundleId) {
            errorInfo = "lc.settings.bundleIdMismatch %@ %@".localizeWithFormat(bundleId, correctBundleId)
            errorShow = true
        }
        UserDefaults.standard.set(true, forKey: "LCBundleIdChecked")
    }
    
    func checkGetTaskAllow() {
        let task = SecTaskCreateFromSelf(nil)
        guard let value = SecTaskCopyValueForEntitlement(task, "get-task-allow" as CFString, nil), (value.takeRetainedValue() as? NSNumber)?.boolValue ?? false else {
            errorInfo = "lc.settings.notDevCert".loc
            errorShow = true
            return
        }
    }
    
    func checkPrivateContainerBookmark() {
        if sharedModel.multiLCStatus == 2 {
            return
        }
        if LCUtils.appGroupUserDefault.object(forKey: "LCLaunchExtensionPrivateDocBookmark") != nil {
            return
        }
        
        guard let bookmark = LCUtils.bookmark(for: LCPath.docPath) else {
            errorInfo = "Failed to create bookmark for Documents folder?".loc
            errorShow = true
            return
        }
        LCUtils.appGroupUserDefault.set(bookmark, forKey: "LCLaunchExtensionPrivateDocBookmark")
    }
}
