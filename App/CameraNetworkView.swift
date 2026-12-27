import SwiftUI
import UIKit
import CryptoKit
import Security

struct CameraNetworkView: View {
    @ObservedObject var camera: CameraLink
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var form = HomeNetworkForm()
    @State private var loadingNetwork = true
    @State private var savedName: String?
    @State private var confirmingForget = false
    @State private var storageNote: String?
    @State private var forgetting = false
    @AppStorage(SyncAddress.key) private var server = SyncAddress.defaultValue
    @State private var verify = true
    @State private var oldIdleSetting: Bool?
    @FocusState private var focus: Field?
    private enum Field { case name, password }

    private var phase: CameraNetwork.Phase { camera.networkPhase }
    private var bluetoothLabel: String {
        switch phase {
        case .releasing, .settlingRadio, .reconnecting: return "正在切换蓝牙连接"
        case .idle, .finished: return camera.ready ? "蓝牙已连接" : camera.connecting ? "正在恢复遥控" : "蓝牙已断开"
        default: return camera.setupBluetoothConnected ? "配网蓝牙已连接" : "配网蓝牙未连接"
        }
    }

    private var step: Int {
        switch phase {
        case .accepted: return 3
        case .credentials, .joining: return 2
        default: return 1
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                HStack {
                    Text("家庭 Wi-Fi").font(.title.bold())
                    Spacer()
                    if !phase.active { Button("完成") { dismiss() }.foregroundStyle(Color.lime) }
                }
                HStack(spacing:12) {
                    CameraBadge().frame(width:56,height:36)
                    VStack(alignment:.leading,spacing:4) {
                        Text(camera.title).font(.headline)
                        Label(bluetoothLabel,systemImage:"antenna.radiowaves.left.and.right")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let power = camera.reading?.battery {
                        Text("\(power)%").monospacedDigit()
                    }
                }.padding().background(Color.tile,in:RoundedRectangle(cornerRadius:18))
                HStack(spacing:8) {
                    ForEach(1...3,id:\.self) { i in
                        VStack(alignment:.leading,spacing:8) {
                            Capsule().fill(i <= step ? Color.lime : Color.white.opacity(0.12)).frame(height:3)
                            Text(["确认机位","输入网络","连接检测"][i-1]).font(.caption.bold())
                                .foregroundStyle(i <= step ? Color.lime : Color.secondary)
                        }
                    }
                }
                stage
                if let storageNote {
                    Text(storageNote).font(.footnote).foregroundStyle(.secondary)
                }
                if phase.active && phase != .leaving {
                    Button(phase == .accepted ? "断开家庭 Wi-Fi，恢复录像模式" : "取消配网") {
                        clearFields()
                        camera.endNetwork()
                    }.buttonStyle(ActionStyle(bright:false))
                }
                Text("实验功能 · 收到相机回执前请保持前台。连接后请让手机靠近相机，不要强制退出 App。长时间锁屏或蓝牙中断可能导致相机离线。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(22)
        }
        .background(Color.ink)
        .presentationDetents([.large])
        .interactiveDismissDisabled(phase.active)
        .task(id:phase) {
            let step = phase
            guard step == .credentials || !step.active else { return }
            do {
                let login = try await HomeNetworkKeychain.shared.load()
                guard !Task.isCancelled, phase == step, scene != .background else { return }
                savedName = login?.name
                if step == .credentials { form.open(login) }
            } catch {
                guard !Task.isCancelled, phase == step else { return }
                storageNote = "暂时无法读取钥匙串，可手动输入网络。"
            }
            if step == .credentials {
                loadingNetwork = false
                if form.saved == nil { focus = .name }
            }
        }
        .confirmationDialog("忘记本机保存的家庭 Wi-Fi？",isPresented:$confirmingForget,titleVisibility:.visible) {
            Button("忘记网络",role:.destructive) { forgetNetwork() }
            Button("取消",role:.cancel) {}
        } message: {
            Text("所有机位将不再复用这组名称和密码。")
        }
        .onChange(of:phase) { _, next in
            focus = nil
            loadingNetwork = true
            confirmingForget = false
            if let login = form.transition(to:next) {
                Task {
                    let saved = await HomeNetworkKeychain.shared.store(login)
                    if saved { savedName = login.name }
                    storageNote = saved ? "已在本机记住此网络，下次配网可直接使用。" : "相机已回执，但未能保存网络。下次请重新输入。"
                }
            }
            if next.active { keepScreenAwake() }
            else { restoreIdleTimer() }
        }
        .onChange(of:scene) { _, next in
            if next == .background {
                clearFields()
                restoreIdleTimer()
                camera.networkSceneChanged(background:true)
            } else if next == .active {
                camera.networkSceneChanged(background:false)
                if phase.active { keepScreenAwake() }
            }
        }
        .onDisappear {
            clearFields()
            restoreIdleTimer()
        }
    }

    @ViewBuilder private var stage: some View {
        switch phase {
        case .idle, .finished:
            if case .finished(let note) = phase {
                Label(note,systemImage:"info.circle").foregroundStyle(.secondary)
                if !camera.networkDiagnostics.isEmpty {
                    Text(camera.networkDiagnostics).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("让相机加入家里的无线网络").font(.title3.bold())
            Text("准备连接时会暂时断开此机位的遥控，再自动重连进行配网。配网结束后尝试恢复遥控。请保持相机空闲。")
            Text("仅在可信环境使用。相机联网后，局域网内其他设备可能访问相机素材。").font(.footnote).foregroundStyle(.orange)
            if let savedName {
                HStack {
                    Label(savedName,systemImage:"lock.fill").lineLimit(1)
                    Spacer()
                    forgetButton
                }.font(.subheadline)
            }
            TimelineView(.periodic(from:.now,by:1)) { _ in
                let reason = camera.networkBlocker
                VStack(alignment:.leading,spacing:12) {
                    if let reason {
                        Label(reason,systemImage:"exclamationmark.circle").font(.footnote).foregroundStyle(.orange)
                    }
                    Button("准备连接") {
                        storageNote = nil
                        camera.beginNetwork()
                    }.buttonStyle(ActionStyle()).disabled(reason != nil || forgetting).opacity(reason == nil ? 1 : 0.5)
                }
            }
        case .credentials:
            if loadingNetwork {
                ProgressView("正在读取本机网络…")
            } else {
                networkFields
            }
        case .accepted:
            if verify {
                CameraCheckPanel(camera:camera,server:server)
                    .id(server)
            } else {
                Label("相机已确认加入请求",systemImage:"checkmark.circle.fill")
                Text("尚未核对相机 IP。检测时将临时设备校验值发往 \(server)。").font(.footnote).foregroundStyle(.secondary)
                Button("检测家庭网络") { verify = true }.buttonStyle(ActionStyle())
            }
            Text("锁屏或切换应用时会尝试保持连接。当前没有直播或传输素材。").font(.footnote).foregroundStyle(.secondary)
        case .approval:
            Label("请在机身确认配对",systemImage:"camera").font(.headline)
            Text("请核对所选机位，只确认这次操作在机身上显示的 OSMO 配对请求。")
        case .releasing, .settlingRadio: ProgressView("正在释放遥控连接，保留机位绑定…")
        case .reconnecting, .discovering: ProgressView("正在重连此机位进行配网…")
        case .confirmIdle:
            Text("配网握手成功").font(.title3.bold())
            Text("请看相机屏幕，确认普通录像模式下已停录、未预录。继续后将进入直播准备模式，不会开始直播。")
            Button("确认已停录，继续配网") { camera.confirmCameraIdle() }.buttonStyle(ActionStyle())
        case .subscribing: ProgressView("正在订阅蓝牙配网通知…")
        case .arming, .settling: ProgressView("正在初始化配网通道…")
        case .opening, .pairing, .authorized: ProgressView("正在与相机建立配网连接…")
        case .preparing: ProgressView("正在等待相机确认直播准备模式…")
        case .joining: ProgressView("等待相机加入网络，最长约 40 秒…")
        case .leaving: ProgressView("正在恢复普通录像模式…")
        }
    }

    @ViewBuilder private var networkFields: some View {
        let issue = form.saved == nil ? CameraNetwork.validation(form.name,form.password) : nil
        if let login = form.saved {
            Text("使用已记住的网络").font(.title3.bold())
            VStack(alignment:.leading,spacing:14) {
                Label(login.name,systemImage:"wifi").font(.headline)
                Label("密码已保存在本机钥匙串",systemImage:"lock.fill")
                    .font(.footnote).foregroundStyle(.secondary)
                Divider()
                HStack {
                    Button("更换网络或密码") {
                        form.edit()
                        focus = .password
                    }.foregroundStyle(Color.lime).disabled(forgetting)
                    Spacer()
                    forgetButton
                }.font(.subheadline)
            }.padding().background(Color.tile,in:RoundedRectangle(cornerRadius:16))
        } else {
            Text("输入家庭 Wi-Fi").font(.title3.bold())
            VStack(spacing:12) {
                TextField("网络名称（SSID）",text:$form.name)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focus,equals:.name).submitLabel(.next).onSubmit { focus = .password }
                Divider()
                SecureField("Wi-Fi 密码",text:$form.password)
                    .textContentType(.password).focused($focus,equals:.password).submitLabel(.done)
                    .onSubmit { focus = nil }
            }.padding().background(Color.tile,in:RoundedRectangle(cornerRadius:16))
            if let issue, !form.name.isEmpty && !form.password.isEmpty {
                Text(issue).font(.footnote).foregroundStyle(.orange)
            }
            Toggle("记住此网络",isOn:$form.remember).tint(Color.lime)
            Text(savedName == nil ? "开启后，收到相机回执才保存到本机钥匙串，所有机位可复用。" :
                 "开启后，收到相机回执才替换已记住的网络。关闭则仅本次使用。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        Text("名称和密码仅通过蓝牙发给所选相机，不上传服务器。蓝牙链路不保证加密，请仅在可信环境使用。")
            .font(.footnote).foregroundStyle(.secondary)
        Toggle("连接后检测相机 IP",isOn:$verify).tint(Color.lime)
        if verify {
            Text("将临时设备校验值发给 \(server)，核对相机与途影的连接。不会提交网络名称、密码或原始硬件地址。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        Button("发送给 \(camera.slot.rawValue) 机位并连接") {
            guard phase == .credentials, !forgetting, let login = form.submit() else { return }
            focus = nil
            camera.joinNetwork(name:login.name,password:login.password)
        }.buttonStyle(ActionStyle()).disabled(issue != nil || forgetting).opacity(issue == nil ? 1 : 0.5)
    }

    private var forgetButton: some View {
        Button("忘记网络",role:.destructive) { confirmingForget = true }.disabled(forgetting)
    }

    private func forgetNetwork() {
        forgetting = true
        Task {
            let removed = await HomeNetworkKeychain.shared.forget()
            forgetting = false
            if removed {
                savedName = nil
                clearFields()
                if phase == .credentials { focus = .name }
                storageNote = "已忘记本机保存的网络。"
            } else {
                storageNote = "未能删除已保存的网络，请重试。"
            }
        }
    }

    private func clearFields() {
        focus = nil
        form = HomeNetworkForm()
    }

    private func keepScreenAwake() {
        guard scene != .background, oldIdleSetting == nil else { return }
        oldIdleSetting = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
    }

    private func restoreIdleTimer() {
        if let oldIdleSetting { UIApplication.shared.isIdleTimerDisabled = oldIdleSetting }
        oldIdleSetting = nil
    }
}

private struct CameraCheckPanel: View {
    @Environment(\.scenePhase) private var scene
    @State private var paused = false
    @ObservedObject var camera: CameraLink
    let server: String
    @State private var status: CameraReachability = .checking
    @State private var refresh = UUID()
    @State private var input = ""
    @State private var hint = ""
    @State private var checked: Date?
    @State private var attempt = 0
    @State private var temporary: String?
    @State private var addressInput = ""
    @State private var editingAddress = false
    @FocusState private var editingHost: Bool
    private var target: String { temporary ?? server }

    private var endpoint: String {
        switch status {
        case .checking: return camera.stationMAC == nil ? "等待相机标识" : "检测中"
        case .offline: return "无法访问"
        case .unsupported: return "需要更新"
        case .unavailable: return "检测服务不可用"
        case .invalidAddress: return "请检查地址"
        default: return "已响应"
        }
    }
    private var result: String {
        if camera.stationReadFailed { return "相机未返回有效的 Wi-Fi 标识，无法核对 IP。可以重新读取，无需重输密码。" }
        switch status {
        case .checking: return camera.stationMAC == nil ? "正在通过蓝牙读取 Wi-Fi 标识…" : "正在核对机位和局域网地址…"
        case .waiting: return "尚未找到这台相机。请确认服务器和相机在同一局域网，且没有开启访客隔离。"
        case .unconfirmed: return "找到了对应的网络记录，但相机尚未响应。旧记录不能证明相机在线。"
        case .reachable: return "机位标识匹配，途影服务器已连通相机。"
        case .offline: return status.networkAdvice ?? "手机未能访问途影。"
        case .unsupported: return "服务器尚未提供检测接口，请更新途影服务。"
        case .unavailable: return "服务器未能完成检测，请核对检测服务和家庭网卡配置。"
        case .invalidAddress: return "请核对同步地址和家庭网络内的相机 IPv4 地址。"
        }
    }
    private var online: Bool {
        if case .reachable = status { return true }
        return false
    }

    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            row("antenna.radiowaves.left.and.right","配网蓝牙",camera.setupBluetoothConnected ? "已连接" : "已断开",camera.setupBluetoothConnected)
            row("wifi","家庭 Wi-Fi","相机已回执",true)
            row("server.rack","途影服务器",endpoint,online || status == .waiting || status == .unconfirmed)
            if case let .reachable(ip) = status {
                row("network","相机 IP",ip,true).textSelection(.enabled)
            } else {
                row("network","相机 IP","待核实",false)
            }
            row("externaldrive","素材同步","未启动",false)
            Divider()
            Text(result).font(.subheadline).foregroundStyle(online ? Color.lime : Color.secondary)
            if camera.stationMAC != nil {
                addressControls
            }
            if let checked {
                Text("上次检测 \(checked.formatted(date:.omitted,time:.standard))").font(.caption).foregroundStyle(.secondary)
            }
            if attempt > 0 {
                ProgressView("第 \(attempt) / 5 次检测")
            } else if camera.stationReadFailed {
                Button("重读机位标识") { camera.retryStationRead() }.buttonStyle(ActionStyle(bright:false))
            } else if camera.stationMAC != nil {
                if !editingAddress && (status == .waiting || status == .unconfirmed || status == .invalidAddress) {
                    TextField("可选，填写路由器中的相机 IP",text:$input)
                        .keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
                    Text("仅核对此机位。即使填入 IP，也必须匹配设备标识。").font(.caption).foregroundStyle(.secondary)
                }
                if !editingAddress {
                    Button("重新检测") { restart() }.buttonStyle(ActionStyle(bright:false))
                }
            }
        }.padding().background(Color.tile,in:RoundedRectangle(cornerRadius:18))
        .onChange(of:scene) { _, next in
            if next == .background {
                paused = true
                refresh = UUID()
                attempt = 0
                checked = nil
                status = .checking
            } else if next == .active && paused {
                paused = false
            }
        }
        .task(id:CheckID(refresh:refresh,mac:camera.stationMAC,paused:paused)) {
            guard !paused else { return }
            await inspect()
        }
    }

    private func restart() {
        editingAddress = false
        editingHost = false
        hint = input.trimmingCharacters(in:.whitespacesAndNewlines)
        checked = nil
        status = .checking
        refresh = UUID()
    }

    @ViewBuilder private var addressControls: some View {
        HStack {
            Text(temporary == nil ? "同步地址" : "本次检测").foregroundStyle(.secondary)
            Text(target).textSelection(.enabled).lineLimit(2)
            Spacer(minLength:0)
            if !editingAddress && attempt == 0 {
                Button("切换") { addressInput = ""; editingAddress = true; editingHost = true }
                    .foregroundStyle(Color.lime)
            }
        }.font(.caption)
        if editingAddress {
            let address = CameraReachability.temporaryServer(addressInput)
            TextField("途影服务器内网 IP，默认端口 8787",text:$addressInput)
                .textFieldStyle(.roundedBorder).keyboardType(.URL)
                .autocorrectionDisabled().textInputAutocapitalization(.never).focused($editingHost)
            Text("只填可信的途影服务器地址。此次检测会向该地址发送临时机位校验值，不改变行程同步设置。")
                .font(.caption).foregroundStyle(.secondary)
            if let address { Text(address).font(.caption.monospaced()) }
            Button("用此地址检测") {
                guard let address else { return }
                temporary = address
                input = ""
                restart()
            }.buttonStyle(ActionStyle(bright:false)).disabled(address == nil)
            HStack {
                Button("取消") { editingAddress = false }
                Spacer()
                if temporary != nil {
                    Button("用同步地址检测") { temporary = nil; input = ""; restart() }
                }
            }
        }
    }

    private struct CheckID: Equatable {
        let refresh: UUID
        let mac: [UInt8]?
        let paused: Bool
    }

    private func row(_ icon:String,_ label:String,_ value:String,_ success:Bool) -> some View {
        HStack {
            Image(systemName:icon).frame(width:22).foregroundStyle(.secondary)
            Text(label)
            Spacer()
            Text(value).foregroundStyle(success ? Color.lime : Color.secondary).monospacedDigit()
        }.font(.subheadline)
    }

    @MainActor private func inspect() async {
        guard !paused, !Task.isCancelled, let mac = camera.stationMAC, camera.networkPhase == .accepted else { return }
        let run = refresh
        for number in 1...5 {
            guard !paused, !Task.isCancelled, run == refresh, camera.networkPhase == .accepted else { return }
            attempt = number
            let value = await CameraNetworkClient.check(server:target,mac:mac,hint:hint)
            guard !paused, !Task.isCancelled, run == refresh, camera.networkPhase == .accepted, camera.stationMAC == mac else { return }
            status = value
            checked = Date()
            if number == 5 || (value != .waiting && value != .unconfirmed) { break }
            do { try await Task.sleep(for:.seconds(3)) } catch { return }
        }
        attempt = 0
    }
}

private enum CameraNetworkClient {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }

    static func check(server: String, mac: [UInt8], hint: String) async -> CameraReachability {
        guard let address = SyncAddress.normalized(server), let base = URL(string:address),
              hint.isEmpty || CameraReachability.localIP(hint) else { return .invalidAddress }
        let nonce = UUID().uuidString.lowercased()
        let tag = SHA256.hash(data:Data(nonce.utf8) + Data(mac)).map { String(format:"%02x",$0) }.joined()
        var request = URLRequest(url:base.appendingPathComponent("api/camera/network"),timeoutInterval:6)
        request.httpMethod = "POST"
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        let session = URLSession(configuration:.ephemeral,delegate:NoRedirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        do {
            request.httpBody = try JSONEncoder().encode(["nonce":nonce,"tag":tag,"hint":hint])
            let (data,response) = try await session.data(for:request)
            guard let http = response as? HTTPURLResponse else { return .unavailable }
            return CameraReachability.decode(data,status:http.statusCode,nonce:nonce)
        } catch let error as URLError { return .offline(error.errorCode) }
        catch { return .unavailable }
    }
}

private actor HomeNetworkKeychain {
    static let shared = HomeNetworkKeychain()

    private var query: [String:Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Tuying") + ".camera-wifi",
         kSecAttrAccount as String: "home",
         kSecAttrSynchronizable as String: false]
    }

    func load() throws -> HomeNetworkLogin? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let login = try? JSONDecoder().decode(HomeNetworkLogin.self,from:data),
              login.valid else { throw Failure.unavailable }
        return login
    }

    func store(_ login: HomeNetworkLogin) -> Bool {
        guard login.valid, let data = try? JSONEncoder().encode(login) else { return false }
        let fields: [String:Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data
        ]
        let status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        return SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil) == errSecSuccess
    }

    func forget() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private enum Failure: Error { case unavailable }
}
