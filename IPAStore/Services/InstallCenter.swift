import Foundation

/// 一份已下载 IPA 的登记记录。
/// 安装链路有两套, 运行环境自动选择:
/// - iDroid 环境: 下载完成后直接调用 IDroidInstaller 通过收件箱协议后台安装;
/// - 普通 iOS 环境: 通过系统分享面板把 IPA 交给 iDroid (iDroid 助手) 安装。
struct IPARecord: Codable {
    enum Status: String, Codable {
        /// 已归档, 等待用户通过分享面板交给 iDroid (仅非 iDroid 环境)。
        case ready
        /// 已经通过分享面板交给系统处理。
        case shared
        /// 正在通过 iDroid 收件箱协议后台安装。
        case installing
        /// iDroid 安装器回执: 已安装成功。
        case installed
        /// 安装失败, detail 中记录原因。
        case failed
    }

    let id: UUID
    let bundleIdentifier: String
    let appName: String
    let version: String
    let sourceName: String
    /// IPA 归档文件名 (不存绝对路径, 避免应用容器路径变化导致失效)。
    let fileName: String
    /// IPA 内应用包目录, 形如 "Payload/Example.app" (旧版记录无此字段)。
    let appDirectory: String?
    let preparedAt: Date
    var status: Status
    /// iDroid 收件箱协议的任务 ID (安装中/已完成时记录, 便于对账)。
    var installTaskID: String?
    /// 安装阶段说明或失败原因。
    var installDetail: String?

    var ipaURL: URL {
        AppPaths.installInbox.appendingPathComponent(fileName, isDirectory: false)
    }
}

/// 下载中枢与安装管理之间的登记服务: IPA 归档、状态流转、删除清理。
final class InstallCenter {

    static let shared = InstallCenter()

    /// 登记状态变化通知 (主线程发出)。界面页通过 NotificationCenter 订阅,
    /// 页面生命周期内始终接收, 不再使用单槽回调 (避免多页面互相抢占)。
    static let didChangeNotification = Notification.Name("IPAStore.InstallCenterDidChange")

    private(set) var records: [IPARecord] = []

    /// iDroid 安装收件箱路径 (与 IDroidInstaller 保持一致; 独立声明以免引入依赖)。
    private static let iDroidInboxPath = "/private/var/mobile/Media/iDroidInbox"

    init() {
        loadFromDisk()
        // 应用曾被杀掉导致 "安装中" 状态残留: 回执若已写入则以回执为准,
        // 否则标记失败, 让用户可以重试。
        reconcileStaleInstallingRecords()
    }

    // MARK: - 归档

    /// 把一份 IPA 移入下载归档目录并登记。文件来源通常是下载完成的临时产物。
    @discardableResult
    func prepareInstall(ipaAt url: URL,
                        appName: String,
                        bundleIdentifier: String,
                        version: String,
                        sourceName: String,
                        appDirectory: String) throws -> IPARecord {
        try AppPaths.ensureDirectories()

        let baseName = Formatters.sanitizeFilename("\(appName)-\(version)")
        let fileName = baseName + ".ipa"
        let destination = AppPaths.installInbox.appendingPathComponent(fileName, isDirectory: false)

        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: url, to: destination)

        let record = IPARecord(id: UUID(),
                               bundleIdentifier: bundleIdentifier,
                               appName: appName,
                               version: version,
                               sourceName: sourceName,
                               fileName: fileName,
                               appDirectory: appDirectory,
                               preparedAt: Date(),
                               status: .ready,
                               installTaskID: nil,
                               installDetail: nil)

        // 同一应用已有登记记录时直接替换 (旧 IPA 一并清理),
        // 保证已下载页同一应用永远只有一条记录
        if let index = records.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) {
            let old = records[index]
            if old.fileName != fileName {
                try? fileManager.removeItem(at: old.ipaURL)
            }
            records[index] = record
            saveToDisk()
            notifyChanged()
            return record
        }

        records.insert(record, at: 0)
        saveToDisk()
        notifyChanged()
        return record
    }

    // MARK: - 状态流转

    func updateStatus(_ record: IPARecord,
                      status: IPARecord.Status,
                      taskID: String? = nil,
                      detail: String? = nil) {
        guard let index = records.firstIndex(where: { $0.id == record.id }) else { return }
        records[index].status = status
        records[index].installTaskID = taskID ?? records[index].installTaskID
        records[index].installDetail = detail
        saveToDisk()
        notifyChanged()
    }

    func markInstalling(_ record: IPARecord, taskID: String, detail: String) {
        updateStatus(record, status: .installing, taskID: taskID, detail: detail)
    }

    func markInstalled(_ record: IPARecord, detail: String) {
        updateStatus(record, status: .installed, detail: detail.isEmpty ? nil : detail)
    }

    func markFailed(_ record: IPARecord, detail: String) {
        updateStatus(record, status: .failed, detail: detail)
    }

    /// 用户已在分享面板中把 IPA 交给 iDroid 处理。
    func markShared(_ record: IPARecord) {
        updateStatus(record, status: .shared)
    }

    /// 删除一条登记记录, 同时清理归档的 IPA 文件。
    func removeRecord(_ record: IPARecord) {
        try? FileManager.default.removeItem(at: record.ipaURL)
        records.removeAll { $0.id == record.id }
        saveToDisk()
        notifyChanged()
    }

    func record(with id: UUID) -> IPARecord? {
        records.first { $0.id == id }
    }

    // MARK: - 持久化

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: AppPaths.recordsFile) else { return }
        let decoder = PropertyListDecoder()
        if let loaded = try? decoder.decode([IPARecord].self, from: data) {
            records = loaded
        }
    }

    private func saveToDisk() {
        let encoder = PropertyListEncoder()
        if let data = try? encoder.encode(records) {
            try? data.write(to: AppPaths.recordsFile, options: .atomic)
        }
    }

    private func notifyChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }

    /// 启动时清理: 上次会话遗留的 "安装中" 记录按回执修正, 无回执则标记失败。
    private func reconcileStaleInstallingRecords() {
        var changed = false
        for index in records.indices where records[index].status == .installing {
            changed = true
            var detail = "上次安装未完成, 请重试"
            var status: IPARecord.Status = .failed
            if let taskID = records[index].installTaskID {
                let receiptPath = Self.iDroidInboxPath + "/.results/" + taskID
                if let data = FileManager.default.contents(atPath: receiptPath),
                   let text = String(data: data, encoding: .utf8) {
                    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
                    let phase = lines.first.map(String.init) ?? ""
                    let reason = lines.count > 1 ? String(lines[1]) : ""
                    switch phase {
                    case "installed", "restored":
                        status = .installed
                        detail = reason.isEmpty ? "已安装" : reason
                    case "failed", "invalid":
                        status = .failed
                        detail = reason.isEmpty ? "iDroid 安装器拒绝了这份 IPA" : reason
                    default:
                        break
                    }
                }
            }
            records[index].status = status
            records[index].installDetail = detail
        }
        if changed { saveToDisk() }
    }
}
