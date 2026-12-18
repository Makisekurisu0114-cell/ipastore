import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 一次 IPA 下载任务的描述。
/// 字段由 DownloadManager 统一更新, 界面只读取。
final class DownloadItem {

    enum State: Equatable {
        case waiting       // 已入队, 等待网络响应
        case downloading   // 传输中
        case validating    // 下载完成, 正在校验 IPA 结构
        case installing    // 已交给 iDroid 安装器, 后台安装中
        case completed     // 流程结束 (已安装 / 已归档待分享)
        case failed        // 失败
        case cancelled     // 已取消 (保留断点, 可续传)
    }

    let id = UUID()
    let appName: String
    let bundleIdentifier: String
    let version: String
    let sourceName: String
    let remoteURL: URL

    var state: State = .waiting
    var totalBytesWritten: Int64 = 0
    var totalBytesExpected: Int64 = 0
    var localURL: URL?
    var errorMessage: String?
    var recordID: UUID?
    /// 校验通过的 IPA 内应用包目录, 例如 "Payload/Example.app"。
    var appDirectory: String?
    /// 安装阶段的进度说明, 展示在 "安装中: ..." 状态里。
    var installDetail: String?
    var autoShareAttempted = false
    /// 失败发生在安装阶段 (而非下载阶段), 重试应重新安装而非重新下载。
    var installFailed = false
    var task: URLSessionDownloadTask?

    var progress: Double {
        guard totalBytesExpected > 0 else { return 0 }
        return min(1.0, Double(totalBytesWritten) / Double(totalBytesExpected))
    }

    var stateDescription: String {
        switch state {
        case .waiting:
            return "排队中"
        case .downloading:
            if totalBytesExpected > 0 {
                return "下载中 \(Formatters.fileSize(totalBytesWritten)) / \(Formatters.fileSize(totalBytesExpected))"
            }
            return "下载中 \(Formatters.fileSize(totalBytesWritten))"
        case .validating:
            return "校验 IPA 结构中"
        case .installing:
            return "安装中: \(installDetail ?? "排队等待 iDroid 安装器")"
        case .completed:
            return "已完成"
        case .failed:
            return "失败: \(errorMessage ?? "未知错误")"
        case .cancelled:
            return "已取消, 可续传"
        }
    }

    init(appName: String, bundleIdentifier: String, version: String, sourceName: String, remoteURL: URL) {
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.sourceName = sourceName
        self.remoteURL = remoteURL
    }
}

enum DownloadError: LocalizedError {
    case missingDownloadURL
    case invalidIPA(String)

    var errorDescription: String? {
        switch self {
        case .missingDownloadURL:
            return "该版本没有可用的下载地址"
        case .invalidIPA(let detail):
            return "IPA 校验失败: \(detail)"
        }
    }
}

/// 下载管理器: 负责从订阅源地址下载 IPA、展示进度、校验文件,
/// 并在完成后自动调用 InstallCenter 把 IPA 归档到安装收件箱。
final class DownloadManager: NSObject {

    static let shared = DownloadManager()

    /// 下载状态变化通知 (主线程发出)。
    /// 界面页通过 NotificationCenter 订阅, 生命周期与页面一致,
    /// 任意页面可见期间状态变化都会实时送达 (不再使用单槽回调,
    /// 避免多页面互相抢占导致 "切页回来才看到新状态")。
    static let didChangeNotification = Notification.Name("IPAStore.DownloadManagerDidChange")

    private(set) var items: [DownloadItem] = []

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 30
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    /// URLSessionDownloadTask.taskIdentifier -> 下载条目
    private var taskMap: [Int: DownloadItem] = [:]
    /// 断点续传数据, 按 DownloadItem.id 索引。
    private var resumeDataByID: [UUID: Data] = [:]

    // MARK: - 对外接口

    /// 发起下载。调用方必须在主线程。
    @discardableResult
    func startDownload(app: StoreApp, version: AppVersion, sourceName: String) throws -> DownloadItem {
        guard let remoteURL = version.downloadURL else {
            throw DownloadError.missingDownloadURL
        }
        let item = DownloadItem(appName: app.name,
                                bundleIdentifier: app.bundleIdentifier,
                                version: version.version,
                                sourceName: sourceName,
                                remoteURL: remoteURL)
        items.insert(item, at: 0)
        resumeDataByID.removeValue(forKey: item.id)

        let task = session.downloadTask(with: remoteURL)
        taskMap[task.taskIdentifier] = item
        item.task = task
        task.resume()
        notifyChanged()
        return item
    }

    /// 取消/暂停下载。保留断点数据, 可随时续传。
    func cancel(_ item: DownloadItem) {
        item.task?.cancel()
    }

    /// 停止下载并自动清理全部本地缓存: 断点数据、已下载的 IPA 文件、
    /// 关联的登记记录, 条目从列表移除 (详情页长按动作)。
    func stopAndClean(_ item: DownloadItem) {
        item.task?.cancel()
        resumeDataByID.removeValue(forKey: item.id)
        removeLinkedRecord(for: item)
        let fileManager = FileManager.default
        if let url = item.localURL {
            try? fileManager.removeItem(at: url)
        }
        // 下载暂存目录可能还有按命名规则存放的文件, 一并清理
        let fileName = Formatters.sanitizeFilename("\(item.appName)-\(item.version)") + ".ipa"
        try? fileManager.removeItem(at: AppPaths.ipaDownloads.appendingPathComponent(fileName))
        items.removeAll { $0 === item }
        notifyChanged()
    }

    /// 续传或重新开始一次下载。
    func retry(_ item: DownloadItem) {
        let task: URLSessionDownloadTask
        if let resumeData = resumeDataByID[item.id], item.state == .cancelled {
            resumeDataByID.removeValue(forKey: item.id)
            task = session.downloadTask(withResumeData: resumeData)
        } else {
            task = session.downloadTask(with: item.remoteURL)
        }
        item.state = .waiting
        item.errorMessage = nil
        taskMap[task.taskIdentifier] = item
        item.task = task
        task.resume()
        notifyChanged()
    }

    /// 按应用 bundle ID 与版本号查找下载条目 (详情页把按钮与任务绑定用)。
    func item(for bundleIdentifier: String, version: String) -> DownloadItem? {
        items.first { $0.bundleIdentifier == bundleIdentifier && $0.version == version }
    }

    /// 移除一条下载记录; 已完成条目会同时删除其本地 IPA 文件。
    /// 关联的登记记录 (含其归档 IPA) 一并删除, 保证已下载页同一应用只剩一条。
    func remove(_ item: DownloadItem) {
        if item.state == .downloading || item.state == .waiting {
            item.task?.cancel()
        }
        removeLinkedRecord(for: item)
        if let url = item.localURL {
            try? FileManager.default.removeItem(at: url)
        }
        resumeDataByID.removeValue(forKey: item.id)
        items.removeAll { $0 === item }
        notifyChanged()
    }

    /// 删除条目关联的登记记录 (归档 IPA 与安装状态一并清理)。
    /// 条目尚未归档时 (下载中/取消/下载失败) 没有关联记录, 直接跳过。
    private func removeLinkedRecord(for item: DownloadItem) {
        guard let recordID = item.recordID,
              let record = InstallCenter.shared.record(with: recordID) else { return }
        item.recordID = nil
        InstallCenter.shared.removeRecord(record)
    }

    // MARK: - 内部

    private func notifyChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }

    /// 下载完成: 移动文件、后台校验、自动归档到安装收件箱。
    private func handleDownloadFinished(task: URLSessionDownloadTask, location: URL) {
        guard let item = taskMap[task.taskIdentifier] else { return }

        do {
            try AppPaths.ensureDirectories()
            let fileName = Formatters.sanitizeFilename("\(item.appName)-\(item.version)") + ".ipa"
            let destination = AppPaths.ipaDownloads.appendingPathComponent(fileName, isDirectory: false)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            item.localURL = destination
            item.state = .validating
            DispatchQueue.main.async { self.notifyChanged() }

            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let appDirectory = try ZipInspector.validateIPA(at: destination)
                    DispatchQueue.main.async {
                        item.appDirectory = appDirectory
                        self.prepareInstall(for: item, ipaURL: destination)
                    }
                } catch {
                    try? FileManager.default.removeItem(at: destination)
                    DispatchQueue.main.async {
                        item.state = .failed
                        item.errorMessage = error.localizedDescription
                        self.notifyChanged()
                    }
                }
            }
        } catch {
            DispatchQueue.main.async {
                item.state = .failed
                item.errorMessage = "保存文件失败: \(error.localizedDescription)"
                self.notifyChanged()
            }
        }
    }

    /// 归档并决定安装路径 (主线程调用, 与界面共享 InstallCenter 状态)。
    private func prepareInstall(for item: DownloadItem, ipaURL: URL) {
        // 条目已被长按停止并清理: 不再归档, 只删除刚下好的文件
        guard items.contains(where: { $0 === item }) else {
            try? FileManager.default.removeItem(at: ipaURL)
            return
        }
        do {
            let record = try InstallCenter.shared.prepareInstall(ipaAt: ipaURL,
                                                                 appName: item.appName,
                                                                 bundleIdentifier: item.bundleIdentifier,
                                                                 version: item.version,
                                                                 sourceName: item.sourceName,
                                                                 appDirectory: item.appDirectory ?? "")
            item.recordID = record.id
            item.localURL = record.ipaURL
            if IDroidInstaller.isAvailable {
                // iDroid 环境: 直接后台安装, 全程无需用户介入
                item.state = .installing
                item.installDetail = "排队等待 iDroid 安装器"
                startIDroidInstall(for: item, record: record)
            } else {
                // 普通 iOS 环境: 归档后走分享面板流程
                item.state = .completed
            }
        } catch {
            item.state = .failed
            item.errorMessage = "归档失败: \(error.localizedDescription)"
        }
        notifyChanged()
    }

    /// 通过 iDroid 收件箱协议后台安装, 进度与结果同步到任务条目。
    private func startIDroidInstall(for item: DownloadItem, record: IPARecord) {
        let started = IDroidInstaller.shared.install(
            record: record,
            progress: { [weak item] detail in
                guard let item else { return }
                item.state = .installing
                item.installDetail = detail
                // 安装阶段每一步 (解包/提交/守护进程各阶段) 都通知界面实时刷新
                self.notifyChanged()
            },
            completion: { [weak item] result in
                guard let item else { return }
                switch result {
                case .success:
                    item.state = .completed
                case .failure(let error):
                    item.state = .failed
                    item.installFailed = true
                    item.errorMessage = "安装失败: \(error.localizedDescription)"
                }
                DownloadManager.shared.notifyChanged()
            })
        if !started {
            item.state = .failed
            item.installFailed = true
            item.errorMessage = "无法访问 iDroid 安装收件箱"
        }
    }

    /// 安装阶段的失败重试: 直接重新走 iDroid 安装流程, 不重新下载。
    func retryInstall(_ item: DownloadItem) {
        guard item.installFailed else { return }
        item.state = .installing
        item.installDetail = "排队等待 iDroid 安装器"
        notifyChanged()
        if let record = item.recordID.flatMap({ InstallCenter.shared.record(with: $0) }) {
            startIDroidInstall(for: item, record: record)
        } else {
            item.state = .failed
            item.errorMessage = "找不到下载记录, 请重新下载"
            notifyChanged()
        }
    }
}

// MARK: - URLSessionDownloadDelegate

extension DownloadManager: URLSessionDownloadDelegate {

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        handleDownloadFinished(task: downloadTask, location: location)
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let item = taskMap[downloadTask.taskIdentifier] else { return }
        DispatchQueue.main.async {
            item.totalBytesWritten = totalBytesWritten
            item.totalBytesExpected = max(totalBytesExpectedToWrite, 0)
            item.state = .downloading
            self.notifyChanged()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let downloadTask = task as? URLSessionDownloadTask,
              let item = taskMap[downloadTask.taskIdentifier] else { return }
        taskMap[downloadTask.taskIdentifier] = nil

        let nsError = error as NSError?
        if nsError?.domain == NSURLErrorDomain, nsError?.code == NSURLErrorCancelled {
            // 取消: 保存断点续传数据。
            if let resumeData = nsError?.userInfo["NSURLSessionDownloadTaskResumeData"] as? Data {
                resumeDataByID[item.id] = resumeData
            }
            DispatchQueue.main.async {
                if item.state == .downloading || item.state == .waiting {
                    item.state = .cancelled
                }
                self.notifyChanged()
            }
        } else if let error {
            DispatchQueue.main.async {
                item.state = .failed
                item.errorMessage = error.localizedDescription
                self.notifyChanged()
            }
        }
    }
}
