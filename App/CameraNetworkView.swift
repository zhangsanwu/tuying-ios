import SwiftUI
import UIKit

struct CameraNetworkView: View {
    @ObservedObject var camera: CameraLink
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var name = ""
    @State private var password = ""
    @State private var oldIdleSetting: Bool?
    @FocusState private var focus: Field?
    private enum Field { case name, password }

    private var phase: CameraNetwork.Phase { camera.networkPhase }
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
                        Label(camera.ready ? "蓝牙已连接" : "蓝牙未连接",systemImage:"antenna.radiowaves.left.and.right")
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
                            Text(["确认机位","输入网络","相机回执"][i-1]).font(.caption.bold())
                                .foregroundStyle(i <= step ? Color.lime : Color.secondary)
                        }
                    }
                }
                stage
                if phase.active && phase != .leaving {
                    Button(phase == .accepted ? "断开家庭 Wi-Fi，恢复录像模式" : "取消配网") {
                        clearFields()
                        camera.endNetwork()
                    }.buttonStyle(ActionStyle(bright:false))
                }
                Text("实验功能 · 连接仅在此页面维持。请保持 App 在前台，手机靠近相机。退出或断开蓝牙后，相机可能离开家庭网络。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(22)
        }
        .background(Color.ink)
        .presentationDetents([.large])
        .interactiveDismissDisabled(phase.active)
        .onChange(of:phase) { _, next in
            if next == .credentials { focus = .name }
            if next != .credentials { clearFields() }
            if next.active && oldIdleSetting == nil {
                oldIdleSetting = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
            } else if !next.active { restoreIdleTimer() }
        }
        .onChange(of:scene) { _, next in
            if next == .background { cancelForExit() }
        }
        .onDisappear { cancelForExit() }
    }

    @ViewBuilder private var stage: some View {
        switch phase {
        case .idle, .finished:
            if case .finished(let note) = phase {
                Label(note,systemImage:"info.circle").foregroundStyle(.secondary)
            }
            Text("让相机加入家里的无线网络").font(.title3.bold())
            Text("请先关闭 DJI Mimo。相机会暂时进入「直播准备」，不会开始直播。配网期间此机位暂停遥控和 GPS 推送。")
            Text("仅在可信环境使用。相机联网后，局域网内其他设备可能访问相机素材。").font(.footnote).foregroundStyle(.orange)
            TimelineView(.periodic(from:.now,by:1)) { _ in
                let reason = camera.networkBlocker
                VStack(alignment:.leading,spacing:12) {
                    if let reason {
                        Label(reason,systemImage:"exclamationmark.circle").font(.footnote).foregroundStyle(.orange)
                    }
                    Button("准备连接") { camera.beginNetwork() }.buttonStyle(ActionStyle()).disabled(reason != nil).opacity(reason == nil ? 1 : 0.5)
                }
            }
        case .credentials:
            Text("输入家庭 Wi-Fi").font(.title3.bold())
            VStack(spacing:12) {
                TextField("网络名称（SSID）",text:$name)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focus,equals:.name).submitLabel(.next).onSubmit { focus = .password }
                Divider()
                SecureField("Wi-Fi 密码",text:$password)
                    .textContentType(.password).focused($focus,equals:.password).submitLabel(.done)
                    .onSubmit { focus = nil }
            }.padding().background(Color.tile,in:RoundedRectangle(cornerRadius:16))
            let issue = CameraNetwork.validation(name,password)
            if let issue, !name.isEmpty && !password.isEmpty {
                Text(issue).font(.footnote).foregroundStyle(.orange)
            }
            Text("网络名称和密码通过蓝牙发给这台相机。途影不保存或上传密码。无法保证蓝牙链路加密，请仅在可信环境使用。")
                .font(.footnote).foregroundStyle(.secondary)
            Button("发送给 \(camera.slot.rawValue) 机位并连接") {
                camera.joinNetwork(name:name,password:password)
                clearFields()
            }.buttonStyle(ActionStyle()).disabled(issue != nil).opacity(issue == nil ? 1 : 0.5)
        case .accepted:
            Label("相机已确认加入请求",systemImage:"checkmark.circle.fill")
                .font(.title3.bold()).foregroundStyle(Color.lime)
            Text("请在家庭路由器的在线设备中核对相机 IP。此处只显示相机回执，尚未验证局域网连通性。")
            Text("请保持本页打开。当前没有直播，也没有上传素材。").font(.footnote).foregroundStyle(.secondary)
        case .approval:
            Label("请在机身确认配对",systemImage:"camera").font(.headline)
            Text("请核对所选机位，确认机身上显示的 TYNG 配对请求。")
        case .opening, .pairing, .authorized: ProgressView("正在与相机建立配网连接…")
        case .preparing: ProgressView("正在等待相机确认直播准备模式…")
        case .joining: ProgressView("等待相机加入网络，最长约 40 秒…")
        case .leaving: ProgressView("正在恢复普通录像模式…")
        }
    }

    private func clearFields() {
        focus = nil
        name = ""
        password = ""
    }

    private func restoreIdleTimer() {
        if let oldIdleSetting { UIApplication.shared.isIdleTimerDisabled = oldIdleSetting }
        oldIdleSetting = nil
    }

    private func cancelForExit() {
        clearFields()
        restoreIdleTimer()
        if phase.active { camera.endNetwork("已退出配网页。") }
    }
}
