import SwiftUI
import UIKit

// Service boundaries only; the two visible control trees are extracted unchanged.
@MainActor enum LCCombinedSettings {
    static var values: [String: Any] = ["networkAssistantEnabled": true]
    static func configuration() -> [String: Any] { values }
    static func update(_ changes: [String: Any]) throws { values.merge(changes) { _, new in new } }
}
@MainActor enum LCNetworkAssistant {
    static func run(_ operation: String, completion: @escaping (String, String?) -> Void) { completion("verified", nil) }
    static func offerInstallation() {}
}
@MainActor final class CellularRefreshManager {
    static let shared = CellularRefreshManager()
    var isEnabled = true
    func setEnabled(_ value: Bool) { isEnabled = value }
}
@MainActor enum CombinedMaintenanceSettings {
    static func checkNetworkAssistant() async throws {}
}
extension Color {
    static let settingsRowBackground = Color.white.opacity(0.15)
    static let settingsDivider = Color.white.opacity(0.15)
}
@MainActor final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()
    let primaryColor = UIColor(red: 164 / 255, green: 5 / 255, blue: 250 / 255, alpha: 1)
}
extension UIColor {
    static var settingsBackground: UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 99 / 255, green: 3 / 255, blue: 150 / 255, alpha: 1)
                : UIColor(red: 115 / 255, green: 4 / 255, blue: 175 / 255, alpha: 1)
        }
    }
}
extension UINavigationBarAppearance {
    func configureWithTintColor(_ color: UIColor) {}
}

// LIVE_PRODUCTION

struct StorePreview: View {
    @State private var isCellularRefreshEnabled = true
    @State private var checkingNetworkAssistant = false
    @State private var networkAssistantMessage: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) { sharedNetworkAssistantSection }
                .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 32)
        }
        .background(Color(uiColor: .settingsBackground).ignoresSafeArea())
        .navigationTitle("个性化设置")
        .settingsAppearance(.branded)
        .navigationBarTitleDisplayMode(.large)
    }
    // STORE_PRODUCTION
}

struct MountedPreview: View {
    @State private var opened = false
    private let args = ProcessInfo.processInfo.arguments
    private var store: Bool { args.contains("store") }
    var body: some View {
        TabView {
            NavigationView {
                Form {
                    NavigationLink(isActive: $opened) {
                        if store { StorePreview() } else { LCNetworkAssistantView() }
                    } label: { Text(store ? "个性化设置" : "蜂窝网络助手") }
                }
                .navigationTitle(store ? "设置" : "三合一维护")
            }
            .navigationViewStyle(StackNavigationViewStyle())
            .tabItem { Label("设置", systemImage: "gearshape.fill") }
        }
        .preferredColorScheme(args.contains("dark") ? .dark : .light)
        .task {
            opened = true
            try? await Task.sleep(for: .seconds(3))
            let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let data: [String: Any] = ["mode": store ? "store" : "live", "style": args.contains("dark") ? "dark" : "light",
                "productionControls": true, "servicesStubbed": true, "navigation": "TabView / NavigationView stack / pushed detail"]
            try? JSONSerialization.data(withJSONObject: data, options: .prettyPrinted).write(to: directory.appendingPathComponent("ready.json"))
        }
    }
}

@main struct NetworkAssistantPreview: App {
    var body: some Scene { WindowGroup { MountedPreview() } }
}
