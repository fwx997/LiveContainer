import SwiftUI
import UIKit

// INSERT_LIVE_CONTROLS

private struct SourceModel {
    var isRefreshingAll: Bool { ProcessInfo.processInfo.arguments.contains("busy") }
    func refreshAllSources() async {}
}

private struct LiveSourcesPreview: View {
    let viewModel = SourceModel()
    @State private var isManagingSources = false
    // INSERT_SOURCES_HELPERS
    var body: some View {
        NavigationView {
            ScrollView { Text("来源预览").foregroundStyle(.secondary).padding(.top, 36) }
                .navigationTitle("来源")
                // INSERT_SOURCES_TOOLBAR
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .sheet(isPresented: $isManagingSources) { Text("添加来源已触发").padding() }
    }
}

private struct LiveAppsPreview: View {
    @State private var opened = false
    var body: some View {
        NavigationView {
            ScrollView { Text("尚未安装应用").foregroundStyle(.secondary).padding(.top, 36) }
                .navigationTitle("我的应用")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        LCInstallAndCompanionControl(isInstalling: ProcessInfo.processInfo.arguments.contains("busy"),
                            installFromIPA: { opened = true }, installFromURL: { opened = true })
                        .frame(width: 88, height: 44)
                    }
                }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .sheet(isPresented: $opened) { Text("安装动作已触发") }
    }
}

private struct LiveDownloadPreview: View {
    @StateObject private var helper = DownloadHelper.preview()
    var body: some View {
        LiveAppsPreview().downloadAlert(helper: helper)
    }
}

private struct MaintenancePreview: View {
    let mode: String
    var body: some View {
        NavigationStack {
            destination
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {} label: { Label("设置", systemImage: "chevron.left") }
                    }
                }
        }
    }
    @ViewBuilder private var destination: some View {
        switch mode {
        case "maintenance-update": LCCombinedUpdateView()
        case "maintenance-vpn": LCCombinedVPNView()
        case "maintenance-backup": LCRecoveryBackupView()
        default: LCCombinedMaintenanceView()
        }
    }
}

private final class BarActions: NSObject {
    let item = UIBarButtonItem(systemItem: .add)
    var count = 0
    override init() {
        super.init()
        item.target = self
        item.action = #selector(add(_:))
    }
    @objc func add(_ sender: UIBarButtonItem) {
        precondition(sender === item, "The original item must remain the sender and popover anchor")
        count += 1
    }
}

@objc(PreviewDelegate)
final class PreviewDelegate: UIResponder, UIApplicationDelegate, UIWindowSceneDelegate {
    var window: UIWindow?
    private let actions = BarActions()
    private var controller: UIViewController?
    private var markerBefore: ObjectIdentifier?

    func application(_ app: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool { true }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let args = ProcessInfo.processInfo.arguments
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = args.contains("dark") ? .dark : .light
        if args.contains("lc-sources") {
            window.rootViewController = UIHostingController(rootView: LiveSourcesPreview())
        } else if args.contains("lc-apps") {
            window.rootViewController = UIHostingController(rootView: LiveAppsPreview())
        } else if args.contains("download") {
            window.rootViewController = UIHostingController(rootView: LiveDownloadPreview())
        } else if let mode = args.first(where: { $0.hasPrefix("maintenance") }) {
            window.rootViewController = UIHostingController(rootView: MaintenancePreview(mode: mode))
        } else {
            window.rootViewController = storeNavigation(args)
        }
        self.window = window
        window.makeKeyAndVisible()
        if let controller { LCCompanionBridge.updateNavigation(for: controller) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.ready() }
    }

    private func storeNavigation(_ args: [String]) -> UINavigationController {
        let root = UIViewController()
        root.title = args.contains("ss-sources") ? "来源" : "我的应用"
        root.view.backgroundColor = .systemGroupedBackground
        if !args.contains("single") && !args.contains("details") {
            root.navigationItem.leftBarButtonItem = actions.item
            actions.item.accessibilityLabel = args.contains("ss-sources") ? "添加来源" : "安装应用"
            SSCompanionToolbar.configure(actions.item)
            precondition(root.navigationItem.leftBarButtonItem === actions.item)
        }
        let navigation = UINavigationController(rootViewController: root)
        navigation.navigationBar.prefersLargeTitles = true
        if args.contains("details") {
            let detail = UIViewController()
            detail.title = "详情"
            detail.view.backgroundColor = .systemGroupedBackground
            detail.navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "gearshape"), style: .plain, target: nil, action: nil)
            navigation.pushViewController(detail, animated: false)
            controller = detail
        } else {
            controller = root
        }
        return navigation
    }

    private func views() -> [UIView] {
        var pending = window?.windowScene?.windows.map { $0 as UIView } ?? []
        var result: [UIView] = []
        while let view = pending.popLast() {
            result.append(view)
            pending.append(contentsOf: view.subviews)
        }
        return result
    }

    private func ready() {
        let args = ProcessInfo.processInfo.arguments
        if let controller {
            LCCompanionBridge.updateNavigation(for: controller)
            LCCompanionBridge.updateNavigation(for: controller)
        }
        if args.contains("busy") && args.contains(where: { $0.hasPrefix("ss-") }) {
            markerBefore = actions.item.customView.map(ObjectIdentifier.init)
            actions.item.isIndicatingActivity = true
            if args.contains("cycle") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.actions.item.isIndicatingActivity = false }
            }
        }
        if args.contains("action"), let button = views().first(where: { $0.accessibilityIdentifier == "ss.companion.add" }) as? UIButton {
            button.sendActions(for: .primaryActionTriggered)
            precondition(actions.count == 1)
        }
        if args.contains("opened"), let button = views().first(where: { $0.accessibilityIdentifier == "lc.companion.switch" }) as? UIButton {
            button.performPrimaryAction()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.record() }
    }

    private func record() {
        let all = views()
        let visible = all.filter { !$0.isHidden && $0.alpha > 0 && !$0.bounds.isEmpty }
        let frames = visible.map { view -> [String: Any] in
            var row: [String: Any] = ["class": String(describing: type(of: view)), "id": view.accessibilityIdentifier ?? "",
                "frame": NSCoder.string(for: view.convert(view.bounds, to: window))]
            if let image = view as? UIImageView, let value = image.image { row["imageSize"] = NSCoder.string(for: value.size) }
            if let button = view as? UIButton { row["systemMenu"] = button.showsMenuAsPrimaryAction && button.contextMenuInteraction != nil }
            return row
        }
        let switchers = all.filter { $0.accessibilityIdentifier == "lc.companion.switch" }
        let stable = markerBefore == nil || actions.item.customView.map(ObjectIdentifier.init) == markerBefore
        precondition(stable, "Starting an activity must preserve the combined control")
        let isMaintenance = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("maintenance") }
        precondition(switchers.count == (isMaintenance ? 0 : 1), "Expected one switcher on the underlying app page")
        let data: [String: Any] = ["frames": frames, "labels": visible.compactMap { ($0 as? UILabel)?.text },
            "switcherCount": switchers.count, "currentApp": LCCompanionBridge.currentAppIdentifier(),
            "originalActionCount": actions.count, "busyGroupPreserved": stable,
            "leftItems": controller?.navigationItem.leftBarButtonItems?.count ?? 0,
            "rightItems": controller?.navigationItem.rightBarButtonItems?.count ?? 0]
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try! JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("layout.json"))
    }
}

UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(PreviewDelegate.self))
