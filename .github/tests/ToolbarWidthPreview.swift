import SwiftUI
import UIKit

// INSERT_CONTROLS

private struct PreviewModel { var multiLCStatus = 0 }

private struct ToolbarWidthPreview: View {
    let mode = ProcessInfo.processInfo.arguments.contains("before") ? "before" : "after"
    let sharedModel = PreviewModel()
    @State private var helpPresent = false
    @State private var choosingIPA = false
    private var installprogressVisible: Bool { ProcessInfo.processInfo.arguments.contains("busy") }
    private func startInstallFromUrl() async {}

    // INSERT_INSTALL_MENU
    // INSERT_LEADING_CONTROLS

    var body: some View {
        NavigationView {
            ScrollView {
                Text("尚未安装应用").foregroundStyle(.secondary).padding(.top, 36)
            }
            .navigationTitle("我的应用")
            .toolbar {
                if mode == "before" {
                    // INSERT_ORIGINAL_TOOLBAR
                } else {
                    ToolbarItem(placement: .topBarLeading) {
                        appListLeadingControls
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("打开链接", systemImage: "link") {}
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu { Button("排序") {} } label: {
                        Label("排序", systemImage: "line.3.horizontal.decrease.circle")
                    }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }
}

@objc(PreviewDelegate)
class PreviewDelegate: UIResponder, UIApplicationDelegate, UIWindowSceneDelegate {
    var window: UIWindow?

    func application(_ app: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool { true }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = ProcessInfo.processInfo.arguments.contains("dark") ? .dark : .light
        window.rootViewController = UIHostingController(rootView: ToolbarWidthPreview())
        window.makeKeyAndVisible()
        self.window = window
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.captureReady() }
    }

    private func views() -> [UIView] {
        var pending = window?.windowScene?.windows.map { $0 as UIView } ?? []
        var found: [UIView] = []
        while let view = pending.popLast() {
            found.append(view)
            pending.append(contentsOf: view.subviews)
        }
        return found
    }

    private func captureReady() {
        let all = views()
        guard let button = all.first(where: { $0 is UIButton && $0.accessibilityIdentifier == "lc.companion.switch" }) as? UIButton else {
            write(["error": "Switcher missing", "classes": all.map { String(describing: type(of: $0)) }])
            return
        }
        if ProcessInfo.processInfo.arguments.contains("install") {
            let install = all.first { $0.accessibilityIdentifier == "lc.appList.install" } as? UIButton
            install?.performPrimaryAction()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.record(button) }
            return
        }
        if ProcessInfo.processInfo.arguments.contains("opened") {
            button.performPrimaryAction()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.record(button) }
        } else {
            record(button)
        }
    }

    private func record(_ button: UIButton) {
        let all = views()
        let visible = all.filter { !$0.isHidden && $0.alpha > 0 }
        let frames = visible.map { view -> [String: Any] in
            ["class": String(describing: type(of: view)), "id": view.accessibilityIdentifier ?? "",
             "frame": NSCoder.string(for: view.convert(view.bounds, to: window))]
        }
        write(["systemMenu": button.showsMenuAsPrimaryAction && button.contextMenuInteraction != nil,
               "buttonFrame": NSCoder.string(for: button.convert(button.bounds, to: window)),
               "menuTitle": button.menu?.title ?? "", "frames": frames,
               "labels": visible.compactMap { ($0 as? UILabel)?.text },
               "installButtonFrame": all.first { $0.accessibilityIdentifier == "lc.appList.install" }.map { NSCoder.string(for: $0.convert($0.bounds, to: window)) } ?? "",
               "images": visible.filter { ($0 as? UIImageView)?.image != nil }.count])
    }

    private func write(_ record: [String: Any]) {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let data = try! JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
        try! data.write(to: directory.appendingPathComponent("layout.json"), options: .atomic)
    }
}

UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(PreviewDelegate.self))
