import SwiftUI
import Security

private enum MapCredential {
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Tuying") + ".amap",
         kSecAttrAccount as String: "map.ios"]
    }

    static func load() -> String? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(attributes as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func store(_ text: String) -> Bool {
        let fields: [String: Any] = [
            kSecValueData as String: Data(text.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let result = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        guard result == errSecItemNotFound else { return result == errSecSuccess }
        return SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil) == errSecSuccess
    }

    static func clear() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

@MainActor
final class MapSettings: ObservableObject {
    private let consent = "map.amap.consent.v1"
    @Published private(set) var usingAMap = false
    @Published private(set) var hasKey = false
    @Published private(set) var generation = 0
    @Published var showSetup = false

    init() {
        let key = MapCredential.load()
        hasKey = key != nil
        if UserDefaults.standard.bool(forKey: consent), let key { activate(key) }
    }

    private func activate(_ key: String) {
        #if !targetEnvironment(simulator)
        TYStartMap(key)
        generation += 1
        usingAMap = true
        #endif
    }

    func enable(_ input: String) -> String? {
        #if targetEnvironment(simulator)
        return "高德地图请在 iPhone 真机上启用。"
        #else
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = text.isEmpty ? (MapCredential.load() ?? "") : text
        guard key.range(of: "^[A-Za-z0-9]{32}$", options: .regularExpression) != nil else {
            return "请填写 32 位高德 iOS 平台 Key。"
        }
        guard text.isEmpty || MapCredential.store(key) else { return "无法写入本机钥匙串，请检查签名后重试。" }
        hasKey = true
        UserDefaults.standard.set(true, forKey: consent)
        activate(key)
        return nil
        #endif
    }

    func disable() {
        UserDefaults.standard.removeObject(forKey: consent)
        #if !targetEnvironment(simulator)
        if usingAMap { TYStopMap() }
        #endif
        usingAMap = false
    }

    func clear() -> Bool {
        disable()
        guard MapCredential.clear() else { return false }
        hasKey = false
        return true
    }
}

struct MapSetup: View {
    @EnvironmentObject private var maps: MapSettings
    @State private var key = ""
    @State private var agreed = false
    @State private var copied = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss
    private let bundleID = Bundle.main.bundleIdentifier ?? ""

    var body: some View {
        NavigationStack {
            Form {
                Section("本机应用标识") {
                    Text(bundleID).font(.callout.monospaced()).textSelection(.enabled)
                    Button {
                        UIPasteboard.general.string = bundleID
                        copied = true
                    } label: { Label(copied ? "已复制" : "复制 Bundle ID", systemImage: "doc.on.doc") }
                    Link("前往高德开放平台", destination: URL(string: "https://console.amap.com/dev/key/app")!)
                }
                Section {
                    SecureField(maps.hasKey ? "已保存，留空沿用" : "粘贴 iOS 平台 Key", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("高德 iOS Key") } footer: {
                    Text("在高德控制台添加「iOS 平台 SDK」Key，绑定上方标识。Web 服务 Key 无法用于地图。密钥仅存本机钥匙串。")
                }
                Section("地图与隐私") {
                    Text("为绘制地图和路线，将启用北京高德图强科技有限公司的高德开放平台地图 SDK（无 IDFA 版）。SDK 可能处理经纬度、网络、传感器、设备及应用信息。轨迹仍由系统定位记录。可随时切回系统地图并撤回同意。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Link("高德开放平台隐私政策", destination: URL(string: "https://lbs.amap.com/pages/privacy/")!)
                    Toggle("已阅读并同意使用高德地图", isOn: $agreed)
                    if let failure { Text(failure).foregroundStyle(.orange).font(.footnote) }
                    Button("保存并启用高德地图") {
                        failure = maps.enable(key)
                        if failure == nil { dismiss() }
                    }.disabled(!agreed || (!maps.hasKey && key.isEmpty))
                }
                if maps.usingAMap || maps.hasKey {
                    Section {
                        if maps.usingAMap {
                            Button("切回系统地图并撤回同意") { maps.disable(); dismiss() }
                        }
                        Button("删除 Key 并使用系统地图", role: .destructive) {
                            if maps.clear() { dismiss() } else { failure = "无法删除钥匙串中的 Key。" }
                        }
                    }
                }
            }
            .onAppear { agreed = maps.usingAMap }
            .navigationTitle("高德地图").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }.tint(Color.lime).preferredColorScheme(.dark)
    }
}
