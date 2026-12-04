import Foundation
import SwiftUI

struct LCCombinedMaintenanceView: View {
    var body: some View {
        Form {
            Section {
                NavigationLink("三合一更新") { LCCombinedUpdateView() }
                NavigationLink("本地恢复备份") { LCRecoveryBackupView() }
                NavigationLink("VPN 自动跳转") { LCCombinedVPNView() }
                NavigationLink("蜂窝网络助手") { LCNetworkAssistantView() }
            }
        }
        .navigationTitle("三合一维护")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct LCNetworkAssistantView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = LCCombinedSettingsModel()
    @State private var checking = false

    var body: some View {
        Form {
            Section {
                Toggle("需要时调用网络助手", isOn: Binding(
                    get: { model.values["networkAssistantEnabled"] as? Bool ?? true },
                    set: { model.set("networkAssistantEnabled", $0) }))
                Button(checking ? "正在检测…" : "检测已添加的助手") { check() }
                    .disabled(checking)
            } footer: {
                Text("Live、SideStore 和 SideInstaller 共用此设置。检测只检查助手版本，不改网络；已有助手直接使用，确实缺失时才提示添加。")
            }
            Section("使用方式") {
                Text("快捷指令名为“三合一网络助手”，添加一次即可共用，Open Minis 也能调用。连接前按需要暂时关闭蜂窝或开启飞行模式，连接建立后由调用方恢复联网。")
                Text("系统需要你确认添加快捷指令，首次执行可能需要授权。保持应用在前台；取消或检测超时可直接重试，不必重复添加。")
            }
            if let message = model.message {
                Section { Text(message).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("蜂窝网络助手")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: model.reload)
        .onChange(of: scenePhase) { phase in if phase == .active { model.reload() } }
    }

    private func check() {
        checking = true
        LCNetworkAssistant.run("check") { status, message in
            Task { @MainActor in
                checking = false
                if status == "verified" {
                    model.message = "已检测到三合一网络助手，可以直接使用。"
                } else if status == "missing" {
                    model.message = "未找到三合一网络助手，请添加内置快捷指令后再检测。"
                    LCNetworkAssistant.offerInstallation()
                } else {
                    model.message = message ?? "未确认助手的版本或完成结果，请重试检测。"
                }
            }
        }
    }
}

@MainActor
private final class LCCombinedSettingsModel: ObservableObject {
    @Published private(set) var values = LCCombinedSettings.configuration()
    @Published var message: String?

    func reload() { values = LCCombinedSettings.configuration() }
    func text(_ key: String) -> String { values[key] as? String ?? "" }

    @discardableResult
    func set(_ key: String, _ value: Any) -> Bool {
        do {
            try LCCombinedSettings.update([key: value])
            message = nil
            reload()
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func binding(_ key: String) -> Binding<String> {
        Binding(get: { self.text(key) }, set: { self.set(key, $0) })
    }
}

struct LCCombinedUpdateView: View {
    @StateObject private var model = LCCombinedSettingsModel()
    @State private var address = LCCombinedSettings.configuration()["updateSource"] as? String ?? ""
    @State private var checking = false
    @State private var latestBuild: String?
    @State private var checkTask: Task<Void, Never>?

    private var installedBuild: String {
        LCSharedUtils.hostAppBundle().object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知"
    }

    var body: some View {
        Form {
            Section("版本") {
                valueRow("当前版本", value: installedBuild)
                if let latestBuild { valueRow("最新版本", value: latestBuild) }
            }
            addressSection
            actionsSection
            if let message = model.message {
                Section { Text(message).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("三合一更新")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { checkTask?.cancel() }
    }

    private var addressSection: some View {
        Section {
            TextField("HTTPS 更新地址", text: $address, axis: .vertical)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .lineLimit(2...4)
                .disabled(checking)
        } header: { Text("更新地址") } footer: {
            Text("默认使用腾讯云。可填写 HTTPS source.json 地址或所在目录；检查和下载使用同一地址。")
        }
    }

    private var actionsSection: some View {
        Section {
            Button { checkTask = Task { await check() } } label: {
                HStack {
                    Text(checking ? "正在检查…" : "保存并检查更新")
                    if checking { Spacer(); ProgressView() }
                }
            }
            .disabled(checking || LCCombinedSettings.normalizedUpdateURL(address) == nil)
            Button("恢复默认地址") {
                address = LCSharedUtils.hostAppBundle().object(forInfoDictionaryKey: "LCCombinedSourceURL") as? String ?? ""
                latestBuild = nil
            }
            .disabled(checking)
            Button("前往 SideStore 下载或安装") { openUpdater() }
                .disabled(checking || LCCombinedSettings.normalizedUpdateURL(address) == nil)
        } footer: {
            Text("在 SideStore 可以直接下载完整更新包。开启自动替换后，校验通过的 ZIP 会存入所选的恢复文件夹。使用 SideStore 签名安装时需要登录。")
        }
    }

    private func valueRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
    }

    @MainActor
    private func check() async {
        guard model.set("updateSource", address),
              let url = LCCombinedSettings.normalizedUpdateURL(model.text("updateSource")) else { return }
        address = url.absoluteString
        checking = true
        latestBuild = nil
        defer { checking = false }
        do {
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            let (data, response) = try await URLSession.shared.data(for: request)
            try Task.checkCancellation()
            let result = try LCCombinedUpdateCatalog.latestBuild(data: data, response: response)
            latestBuild = result
            model.message = result.compare(installedBuild, options: .numeric) == .orderedDescending
                ? "发现新版本，可前往 SideStore 安装。" : "当前已是最新版本。"
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { model.message = error.localizedDescription }
        }
    }

    private func openUpdater() {
        guard model.set("updateSource", address) else { return }
        address = model.text("updateSource")
        LCCompanionBridge.openApp("builtinSideStore", url: URL(string: "sidestore://combined-update"))
    }
}

struct LCCombinedVPNView: View {
    @StateObject private var model = LCCombinedSettingsModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var installed = false
    @State private var opening = false

    var body: some View {
        Form {
            behaviorSection
            destinationSection
            configurationSection
            testSection
            if let message = model.message {
                Section { Text(message).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("VPN 自动跳转")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .onChange(of: scenePhase) { phase in if phase == .active { reload() } }
    }

    private var behaviorSection: some View {
        Section {
            Toggle("需要时自动打开 VPN", isOn: Binding(
                get: { model.values["autoOpen"] as? Bool ?? true },
                set: { model.set("autoOpen", $0) }))
        } footer: {
            Text("Live、SideStore 和 SideInstaller 共用此设置。需要本机连接的前台操作会在 VPN 未连接时打开所选应用；后台操作和快捷指令不会自动跳转。")
        }
    }

    private var destinationSection: some View {
        Section {
            destinationRow("localDevVPN", title: "LocalDevVPN", detail: installed ? "已安装" : "未安装")
            destinationRow("shortcut", title: "快捷指令")
            destinationRow("customURL", title: "自定义启动地址")
        } header: { Text("打开方式") } footer: {
            Text("LocalDevVPN 支持连接后自动返回。其他 VPN 可通过快捷指令选择已安装的应用，或填写它提供的启动地址。所选 VPN 需支持本机设备连接。")
        }
    }

    private func destinationRow(_ value: String, title: String, detail: String? = nil) -> some View {
        Button { model.set("destination", value) } label: {
            HStack {
                Text(title).foregroundStyle(Color.primary)
                Spacer()
                if let detail { Text(detail).foregroundStyle(Color.secondary) }
                if model.text("destination") == value { Image(systemName: "checkmark") }
            }
        }
        .accessibilityAddTraits(model.text("destination") == value ? .isSelected : [])
    }

    @ViewBuilder
    private var configurationSection: some View {
        if model.text("destination") == "shortcut" { shortcutSection }
        if model.text("destination") == "customURL" { customURLSection }
    }

    private var shortcutSection: some View {
        Section {
            launchField("快捷指令名称", text: model.binding("shortcutName"))
            Button("打开快捷指令") { UIApplication.shared.open(URL(string: "shortcuts://")!) }
        } header: { Text("快捷指令") } footer: {
            Text("创建一个打开或连接 VPN 的快捷指令，在这里填写它的完整名称。")
        }
    }

    private var customURLSection: some View {
        Section {
            launchField("例如 localdevvpn://", text: model.binding("customURL"))
        } header: { Text("启动地址") } footer: {
            Text("填写 VPN 应用提供的启动地址，不支持网页链接。")
        }
    }

    private func launchField(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text, axis: .vertical)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .lineLimit(1...3)
    }

    private var testSection: some View {
        Section {
            Button("打开所选 VPN") { Task { await test() } }
                .disabled(opening || launchURL == nil)
        } footer: {
            Text("此按钮仅测试能否打开。返回后仍需检查实际连接；快捷指令或自定义地址可能需要手动连接、返回并重试原操作。")
        }
    }

    private var launchURL: URL? {
        let types = LCSharedUtils.hostAppBundle().object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        let scheme = types.compactMap { ($0["CFBundleURLSchemes"] as? [String])?.first }.first ?? ""
        return LCCombinedSettings.vpnLaunchURL(callbackScheme: scheme)
    }

    private func reload() {
        model.reload()
        installed = UIApplication.shared.canOpenURL(URL(string: "localdevvpn://")!)
    }

    @MainActor
    private func test() async {
        guard let url = launchURL else { return }
        opening = true
        defer { opening = false }
        let opened = await UIApplication.shared.open(url)
        model.message = opened ? nil : "未能打开所选 VPN，请检查应用是否已安装、快捷指令名称或启动地址是否正确。"
    }
}
