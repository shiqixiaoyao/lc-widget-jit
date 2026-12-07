import SwiftUI
import Combine
import UniformTypeIdentifiers

/// 内置 JIT（LocalDevVPN + JITHelper.appex）的启动与会话状态。
@MainActor
final class BuiltInJITSession: ObservableObject {
    static let shared = BuiltInJITSession()

    @Published var showing = false
    @Published var busy = false
    @Published var failed = false
    @Published var message = ""

    private var task: Task<Void, Never>?

    static var pairingURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StrataJIT/pairingFile.plist")
    }
    static var hasPairing: Bool { FileManager.default.fileExists(atPath: pairingURL.path) }

    func importPairing(_ url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        try StrataPairingRecord.validate(data)
        try FileManager.default.createDirectory(at: Self.pairingURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: Self.pairingURL, options: [.atomic, .completeFileProtection])
    }

    func removePairing() {
        try? FileManager.default.removeItem(at: Self.pairingURL)
        message = "已移除配对文件。"
    }

    func run(_ operation: String, pid: Int32 = 0, script: String? = nil) {
        guard !busy else { return }
        busy = true
        failed = false
        showing = true
        message = "准备中…"
        task = Task {
            let ok = await Self.enable(operation: operation, pid: pid, script: script) { [weak self] line in
                Task { @MainActor in self?.message = line }
            }
            await MainActor.run {
                self.busy = false
                self.failed = !ok
                if ok && operation == "enable" { self.showing = false }
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        busy = false
        failed = true
        message = "已取消。"
    }

    static func enable(operation: String, pid: Int32, script: String?,
                       progress: @escaping (String) -> Void) async -> Bool {
        guard #available(iOS 17.4, *) else {
            progress("内置 JIT 需要 iOS 17.4 或更高版本。")
            return false
        }
        guard LCUtils.strataCanDebug() else {
            progress("当前安装缺少调试权限（get-task-allow），请用带调试权限的方式重新签名。")
            return false
        }
        guard let data = try? Data(contentsOf: pairingURL) else {
            progress("请先在 JIT 设置中导入远程配对文件。")
            return false
        }
        do {
            try StrataPairingRecord.validate(data)
        } catch {
            progress(error.localizedDescription)
            return false
        }
        guard let group = LCSharedUtils.appGroupID(),
              let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            progress("共享 App 容器不可用，请确认已正确签名。")
            return false
        }
        let prefs = LCUtils.appGroupUserDefault
        let rawAddress = prefs.string(forKey: "StrataJITDeviceAddress") ?? "10.7.0.1"
        let address = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "/")[0]
        let octets = address.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4, octets.allSatisfy({ UInt8($0) != nil }) else {
            progress("请填写有效的设备 IP（如 10.7.0.1）。")
            return false
        }
        let portText = prefs.string(forKey: "StrataJITRemotePairPort") ?? "49152"
        guard let port = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)), port > 0, port < 65536 else {
            progress("请填写有效的远程配对端口（如 49152）。")
            return false
        }

        let token = UUID().uuidString
        let statusURL = root.appendingPathComponent("Library/StrataJIT/\(token).json")
        var helper: NSObject?
        defer {
            if let helper { LCUtils.strataStopJITHelper(helper) }
            try? FileManager.default.removeItem(at: statusURL)
        }

        let payload: [String: Any] = [
            "strataJIT": true,
            "group": group,
            "operation": operation,
            "token": token,
            "pid": pid,
            "pairing": data,
            "script": script ?? "",
            "deviceAddress": address,
            "remotePairPort": port
        ]
        guard let started = LCUtils.strataStartJITHelper(payload) else {
            progress("JIT 辅助组件不可用：请保留所有 App 扩展后重新安装。")
            return false
        }
        helper = started
        progress("正在连接设备…请保持 LocalDevVPN 已连接、开发者模式已开启。")

        let begin = Date()
        var lastMessage = ""
        while Date().timeIntervalSince(begin) < 300 {
            if Task.isCancelled {
                progress("已取消。")
                return false
            }
            if let bytes = try? Data(contentsOf: statusURL),
               let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] {
                if let line = object["message"] as? String, line != lastMessage {
                    lastMessage = line
                    progress(line)
                }
                if object["done"] as? Bool == true {
                    return object["success"] as? Bool == true
                }
            } else if Date().timeIntervalSince(begin) > 12 {
                progress("JIT 辅助组件没有启动：确认安装时保留了所有 App 扩展后重试。")
                return false
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        progress("JIT 超时：检查 LocalDevVPN、配对文件和 Wi-Fi 后重试。")
        return false
    }
}

struct BuiltInJITProgressView: View {
    @ObservedObject private var session = BuiltInJITSession.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    if session.busy {
                        ProgressView()
                    } else {
                        Image(systemName: session.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(session.failed ? .orange : .green)
                    }
                    Text(session.busy ? "正在准备 JIT…" : (session.failed ? "未完成" : "已完成"))
                        .font(.headline)
                }
                ScrollView {
                    Text(session.message.isEmpty ? "等待状态…" : session.message)
                        .font(.footnote)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if session.busy {
                    Button("取消", role: .destructive) { session.cancel() }
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .padding(20)
            .navigationTitle("内置 JIT")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

struct BuiltInJITSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var session = BuiltInJITSession.shared
    @AppStorage("LCJITEnablerType", store: LCUtils.appGroupUserDefault) private var provider = JITEnablerType.StikJIT.rawValue
    @AppStorage("StrataJITDeviceAddress", store: LCUtils.appGroupUserDefault) private var deviceAddress = "10.7.0.1"
    @AppStorage("StrataJITRemotePairPort", store: LCUtils.appGroupUserDefault) private var remotePairPort = "49152"

    @State private var importing = false
    @State private var hasPairing = BuiltInJITSession.hasPairing

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Picker("启用 JIT 的方式", selection: $provider) {
                        ForEach(JITEnablerType.allCases) { Text($0.displayName).tag($0.rawValue) }
                    }
                    Button("使用内置 JIT") { provider = JITEnablerType.BuiltIn.rawValue }
                } header: {
                    Text("JIT 方式")
                } footer: {
                    Text("内置 JIT 不需要另外安装 StikDebug，由本应用内的辅助组件直接连接本机隧道。")
                }

                Section {
                    Label(hasPairing ? "已导入配对文件" : "需要配对文件",
                          systemImage: hasPairing ? "checkmark.circle" : "doc.badge.plus")
                    Button(hasPairing ? "替换配对文件" : "导入远程配对文件") { importing = true }
                    if hasPairing {
                        Button("移除配对文件", role: .destructive) {
                            session.removePairing()
                            hasPairing = false
                        }
                    }
                    Text("必须是「远程配对文件」（含 public_key / private_key / identifier）。经典 USB 配对文件不可用。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("一次性设置")
                }

                Section {
                    TextField("设备 IP（不含 /32）", text: $deviceAddress)
                        .keyboardType(.decimalPad)
                        .autocorrectionDisabled()
                    TextField("远程配对端口", text: $remotePairPort)
                        .keyboardType(.numberPad)
                    Text("与 StosVPN / SideStore 连接里显示的 Endpoint 和 RemotePair 端口一致，默认 10.7.0.1:49152。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("设备连接")
                }
                .disabled(session.busy)

                Section {
                    Label(LCUtils.strataCanDebug() ? "调试权限可用" : "缺少调试权限，需要重新签名",
                          systemImage: LCUtils.strataCanDebug() ? "checkmark.shield" : "exclamationmark.shield")
                        .foregroundStyle(LCUtils.strataCanDebug() ? Color.primary : Color.orange)
                } header: {
                    Text("签名检查")
                }

                Section {
                    Button("准备设备") { session.run("prepare") }
                        .disabled(session.busy || !hasPairing)
                    Button("重置开发者磁盘映像缓存") { session.run("reset") }
                        .disabled(session.busy || !hasPairing)
                } header: {
                    Text("连接检查")
                } footer: {
                    Text("首次准备可能需要几十秒，用来创建并挂载开发者磁盘映像。长按应用选择「以 JIT 启动」时会自动再准备一次。")
                }
            }
            .navigationTitle("内置 JIT 设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                do {
                    let url = try result.get()
                    try session.importPairing(url)
                    hasPairing = true
                    session.message = "配对文件已导入。请连接 LocalDevVPN，然后用「以 JIT 启动」打开应用。"
                } catch {
                    session.message = error.localizedDescription
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
