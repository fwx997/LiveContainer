import Foundation

enum LCCombinedUpdateCatalog {
    private struct Catalog: Decodable {
        let apps: [App]
        struct App: Decodable {
            let bundleIdentifier: String
            let versions: [Version]
        }
        struct Version: Decodable { let buildVersion: String }
    }

    static func latestBuild(data: Data, response: URLResponse) throws -> String {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw failure("更新服务器暂时无法访问，请稍后再试。")
        }
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        let versions = catalog.apps.first { $0.bundleIdentifier == "com.kdt.livecontainer" }?.versions ?? []
        let builds = versions.map(\.buildVersion).filter(validBuild)
        guard let newest = builds.max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) else {
            throw failure("此更新地址没有有效的三合一版本信息。")
        }
        return newest
    }

    private static func validBuild(_ value: String) -> Bool {
        value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) }
        } && !value.isEmpty
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "LCCombinedUpdate", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
