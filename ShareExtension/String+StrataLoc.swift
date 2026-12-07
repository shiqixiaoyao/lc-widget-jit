import Foundation

/// Minimal localization helper for the JIT helper extension.
///
/// The ShareExtension is a separate target and does not compile
/// `LiveContainerSwiftUI/Utilities/Shared.swift`, where the main app's `String.loc`
/// is defined. The helper reports status through a shared JSON file, so its
/// messages are localized here before the main app displays them.
extension String {
    private static let strataLocTable: [String: String] = [
        "Invalid JIT request.": "无效的 JIT 请求。",
        "JIT helper connected.": "JIT 辅助组件已连接。",
        "Developer disk image cache reset.": "开发者磁盘映像缓存已重置。",
        "Invalid device endpoint.": "无效的设备端点。",
        "lc.strata.jit.connecting %@ %d": "正在连接设备 %@:%d…",
        "present": "存在",
        "not present": "不存在",
        "unknown": "未知",
        "Device ready. TXM/SPTM: ": "设备就绪。TXM/SPTM：",
        "Cannot determine device JIT requirements.": "无法确定设备的 JIT 要求。",
        "This guest needs a compatible iOS JIT script. Configure its JIT script in app settings before launching.": "此客进程需要兼容的 iOS JIT 脚本。请在启动前于应用设置中配置其 JIT 脚本。",
        "Connecting debugger…": "正在连接调试器…",
        "JIT request completed.": "JIT 请求已完成。",
    ]

    var loc: String {
        let localized = NSLocalizedString(self, comment: "")
        if localized != self {
            return localized
        }
        return Self.strataLocTable[self] ?? self
    }

    func localizeWithFormat(_ arguments: CVarArg...) -> String {
        let template = Self.strataLocTable[self] ?? self
        return String.localizedStringWithFormat(template, arguments)
    }
}
