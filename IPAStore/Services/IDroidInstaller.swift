import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// iDroid 安装直连器。
///
/// iDroid 的 iOS 侧安装守护进程 (idroid-installd) 对所有应用开放同一套收件箱协议,
/// 不需要经过 iDroid 助手分享即可直接安装:
///
/// 1. 在 /private/var/mobile/Media/iDroidInbox/ 下创建 <任务ID>.part/Payload/
///    目录, 解包 IPA 中的应用 (Payload/<App>.app), 写完把 <任务ID>.part
///    原子改名为 <任务ID> 发布; 守护进程认领时会把整个目录搬进事务目录
///    作为 input, 即 <事务>/input/Payload/<App>.app, 与 Android 侧发布结构一致;
/// 2. (可选) 在 /private/var/idroid/install-jobs/<任务ID> 写任务标记
///    (4 行: 名称\n字节数\n阶段\n详情), 带标记的任务由守护进程写入回执,
///    并出现在 iDroid 的安装记录里;
/// 3. 向收件箱的 .wake FIFO 写一个字节唤醒守护进程 (不能写 'U'/'C', 那是
///    卸载助手/打开剪贴板的控制命令);
/// 4. 轮询 /private/var/mobile/Media/iDroidInbox/.results/<任务ID>, 内容为两行:
///    阶段\n详情。终态为 installed/<bundleID>、restored/<bundleID> (成功),
///    failed/<原因>、invalid/<原因> (失败); 中途状态有
///    checking/moving/unpacking/restoring/waiting 等。
///
/// 沙盒说明: iDroid 的内核沙盒只保护应用数据容器与 Keychain 等路径,
/// 收件箱与任务标记目录均不在保护范围, 普通应用可直接读写。
/// 在非 iDroid 环境 (普通 iOS 设备) 上这些路径不存在, isAvailable 返回 false,
/// 调用方应回退到系统分享面板 (iDroid 助手) 流程。
final class IDroidInstaller {

    static let shared = IDroidInstaller()

    static let inboxPath = "/private/var/mobile/Media/iDroidInbox"
    static let jobsPath = "/private/var/idroid/install-jobs"

    /// 回执轮询超时 (秒)。iDroid 官方助手同样以 15 分钟为上限。
    private static let timeout: TimeInterval = 15 * 60
    /// 回执轮询间隔 (秒)。
    private static let pollInterval: TimeInterval = 1
    /// 周期性重写唤醒信号, 覆盖 deferred 任务重试。
    private static let wakeInterval: TimeInterval = 5

    private let installQueue = DispatchQueue(label: "IPAStore.IDroidInstaller", qos: .userInitiated)

    private init() {}

    // MARK: - 可用性

    /// 当前环境是否为 iDroid (收件箱存在且可写)。
    static var isAvailable: Bool {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: inboxPath, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return false
        }
        guard fileManager.fileExists(atPath: inboxPath + "/.wake") else {
            return false
        }
        let probe = inboxPath + "/.ipa-store-probe"
        if !fileManager.createFile(atPath: probe, contents: Data(), attributes: nil) {
            return false
        }
        try? fileManager.removeItem(atPath: probe)
        return true
    }

    // MARK: - 对外接口

    /// 安装一个已归档的 IPA 记录。
    /// progress 与 completion 均在主线程回调。成功返回安装的应用 bundle ID。
    /// 同时把安装状态同步到 InstallCenter 的登记记录上。
    @discardableResult
    func install(record: IPARecord,
                 progress: ((String) -> Void)? = nil,
                 completion: ((Result<String, Error>) -> Void)? = nil) -> Bool {
        guard Self.isAvailable, FileManager.default.fileExists(atPath: record.ipaURL.path) else {
            return false
        }
        let taskID = makeTaskID()
        InstallCenter.shared.markInstalling(record, taskID: taskID, detail: "排队等待 iDroid 安装器")
        // 安装阶段进度同步写回登记记录 (主线程), 已下载页/详情页无需切换即可实时刷新
        let progressHandler: (String) -> Void = { detail in
            InstallCenter.shared.updateStatus(record, status: .installing,
                                              taskID: taskID, detail: detail)
            progress?(detail)
        }
        installQueue.async { [weak self] in
            guard let self else { return }
            let result = self.performInstall(record: record, taskID: taskID, progress: progressHandler)
            DispatchQueue.main.async {
                self.apply(result: result, to: record)
                completion?(result)
            }
        }
        return true
    }

    // MARK: - 协议实现

    private struct InstallError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func performInstall(record: IPARecord,
                                taskID: String,
                                progress: ((String) -> Void)?) -> Result<String, Error> {
        let fileManager = FileManager.default
        let inbox = URL(fileURLWithPath: Self.inboxPath, isDirectory: true)
        let staged = inbox.appendingPathComponent(taskID + ".part", isDirectory: true)
        let published = inbox.appendingPathComponent(taskID, isDirectory: true)
        let attributes = (try? fileManager.attributesOfItem(atPath: record.ipaURL.path)) ?? [:]
        let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0

        do {
            // 1. 任务标记: 让守护进程写回执, 并出现在 iDroid 的安装记录里
            try writeJobMarker(taskID: taskID, appName: record.appName,
                               version: record.version, bytes: fileSize, stage: "queued")

            // 2. 解包 IPA 到暂存目录 <任务ID>.part/Payload/
            //    注意: 发布目录顶层直接是 Payload/, 不能再包一层 input ——
            //    守护进程认领收件箱条目时会把整个目录搬进事务目录当 input
            //    (claimInstall: moveAside(drop, <事务>/input)), 多包一层会变成
            //    input/input/Payload, 守护进程在 input/Payload 下找不到 .app,
            //    报 "The IPA file does not have one app in it"。
            report(progress, "解包 IPA 中")
            try writeJobMarker(taskID: taskID, appName: record.appName,
                               version: record.version, bytes: fileSize, stage: "unpacking")
            try fileManager.createDirectory(at: staged.appendingPathComponent("Payload"),
                                            withIntermediateDirectories: true)
            // 旧版登记记录没有 appDirectory 字段, 现场重新校验补齐
            let appDirectory: String
            if let known = record.appDirectory, !known.isEmpty {
                appDirectory = known
            } else {
                appDirectory = try ZipInspector.validateIPA(at: record.ipaURL)
            }
            try ZipExtractor.extractApp(from: record.ipaURL,
                                        appDirectory: appDirectory,
                                        into: staged)

            // 3. 原子发布: <任务ID>.part 改名为 <任务ID>
            report(progress, "提交给 iDroid 安装器")
            try writeJobMarker(taskID: taskID, appName: record.appName,
                               version: record.version, bytes: fileSize, stage: "publishing")
            // 发布目录按任务 ID 命名, 每次安装都是新 ID, 通常不存在同名残留;
            // 仅防御极异常情况 (同 ID 重装), 不存在时忽略错误, 不能让它中断安装
            try? fileManager.removeItem(at: published)
            try fileManager.moveItem(at: staged, to: published)

            // 4. 唤醒守护进程并轮询回执
            report(progress, "等待 iDroid 安装")
            try writeJobMarker(taskID: taskID, appName: record.appName,
                               version: record.version, bytes: fileSize, stage: "waiting")
            return pollReceipt(taskID: taskID, progress: progress)
        } catch {
            // 清理暂存目录; 任务标记改写为失败, 同步出现在 iDroid 安装记录中
            try? fileManager.removeItem(at: staged)
            try? writeJobMarker(taskID: taskID, appName: record.appName,
                                version: record.version, bytes: fileSize, stage: "failed",
                                detail: error.localizedDescription)
            return .failure(error)
        }
    }

    private func pollReceipt(taskID: String,
                             progress: ((String) -> Void)?) -> Result<String, Error> {
        let receiptURL = URL(fileURLWithPath: Self.inboxPath + "/.results/" + taskID)
        let started = Date()
        var lastWake = Date.distantPast
        var lastStage = ""

        while Date().timeIntervalSince(started) < Self.timeout {
            if let stage = readReceipt(at: receiptURL) {
                if stage.phase != lastStage {
                    lastStage = stage.phase
                    report(progress, receiptDescription(for: stage.phase))
                }
                switch stage.phase {
                case "installed", "restored":
                    let bundleID = stage.detail.isEmpty ? "" : stage.detail
                    return .success(bundleID)
                case "failed", "invalid":
                    return .failure(InstallError(
                        message: stage.detail.isEmpty ? "iDroid 安装器拒绝了这份 IPA" : stage.detail))
                default:
                    break
                }
            }
            // 周期性唤醒, 覆盖守护进程 deferred 重试的场景
            if Date().timeIntervalSince(lastWake) >= Self.wakeInterval {
                wakeInstaller()
                lastWake = Date()
            }
            Thread.sleep(forTimeInterval: Self.pollInterval)
        }
        return .failure(InstallError(message: "等待 iDroid 安装器回执超时 (15 分钟)"))
    }

    private struct Receipt {
        let phase: String
        let detail: String
    }

    private func readReceipt(at url: URL) -> Receipt? {
        guard let data = FileManager.default.contents(atPath: url.path),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard let phase = lines.first.map(String.init), !phase.isEmpty else { return nil }
        let detail = lines.count > 1 ? String(lines[1]) : ""
        return Receipt(phase: phase, detail: detail)
    }

    private func receiptDescription(for phase: String) -> String {
        switch phase {
        case "checking": return "iDroid 正在校验应用"
        case "moving": return "iDroid 正在创建容器"
        case "unpacking": return "iDroid 正在解包"
        case "restoring": return "iDroid 正在恢复旧版本"
        case "waiting": return "排队等待 iDroid 安装器"
        default: return "iDroid 安装中"
        }
    }

    // MARK: - 协议原语

    /// 任务 ID: 时间戳 + UUID, 与 iDroid Android 侧的格式一致, 不含特殊字符。
    private func makeTaskID() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        return formatter.string(from: Date()) + "-" + UUID().uuidString
    }

    /// 写任务标记文件 (4 行: 名称\n字节数\n阶段\n详情)。
    /// 使用 FileManager 的原子写入 (内部自带临时文件 + 改名), 目标存在时直接覆盖,
    /// 不会因残留的旧文件或首次写入时目标不存在而失败。
    private func writeJobMarker(taskID: String, appName: String, version: String,
                                bytes: Int64, stage: String, detail: String = "") throws {
        let jobsDirectory = URL(fileURLWithPath: Self.jobsPath, isDirectory: true)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: jobsDirectory, withIntermediateDirectories: true)

        let name = Self.clean("\(appName) \(version)")
        let content = "\(name)\n\(bytes)\n\(stage)\n\(Self.clean(detail))"
        let final = jobsDirectory.appendingPathComponent(taskID)
        try content.data(using: .utf8)?.write(to: final, options: .atomic)
    }

    /// 清理标记内容中的控制字符与换行, 与 iDroid Android 侧的 clean() 一致。
    private static func clean(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars.prefix(1200) {
            scalars.append(CharacterSet.controlCharacters.contains(scalar) ? " " : scalar)
        }
        return String(scalars)
    }

    /// 向 .wake FIFO 写一个字节。使用非阻塞打开, 守护进程未运行时立即失败不卡住。
    private func wakeInstaller() {
        let wakePath = Self.inboxPath + "/.wake"
        let fd = open(wakePath, O_WRONLY | O_NONBLOCK)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var byte: UInt8 = 0x31  // '1', 普通唤醒字节
        _ = withUnsafeBytes(of: &byte) { pointer -> Int in
            write(fd, pointer.baseAddress, 1)
        }
    }

    private func report(_ progress: ((String) -> Void)?, _ message: String) {
        DispatchQueue.main.async { progress?(message) }
    }

    // MARK: - 状态同步

    private func apply(result: Result<String, Error>, to record: IPARecord) {
        let center = InstallCenter.shared
        switch result {
        case .success(let bundleID):
            center.markInstalled(record, detail: bundleID)
        case .failure(let error):
            center.markFailed(record, detail: error.localizedDescription)
        }
    }
}
