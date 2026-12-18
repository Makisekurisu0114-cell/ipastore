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
        case completed     // 已校验并归档到安装收件箱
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
    var autoShareAttempted = false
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
        case .completed:
            return "已就绪, 等待安装"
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

    /// 界面刷新回调, 始终在主线程触发。
    var onUpdate: (() -> Void)?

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

    /// 取消下载 (保留断点数据以便续传)。
    func cancel(_ item: DownloadItem) {
        item.task?.cancel()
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

    /// 移除一条下载记录; 已完成条目会同时删除其本地 IPA 文件。
    func remove(_ item: DownloadItem) {
        if item.state == .downloading || item.state == .waiting {
            item.task?.cancel()
        }
        if let url = item.localURL {
            try? FileManager.default.removeItem(at: url)
        }
        resumeDataByID.removeValue(forKey: item.id)
        items.removeAll { $0 === item }
        notifyChanged()
    }

    // MARK: - 内部

    private func notifyChanged() {
        onUpdate?()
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

    /// 归档到安装收件箱 (主线程调用, 与界面共享 InstallCenter 状态)。
    private func prepareInstall(for item: DownloadItem, ipaURL: URL) {
        do {
            let record = try InstallCenter.shared.prepareInstall(ipaAt: ipaURL,
                                                                 appName: item.appName,
                                                                 bundleIdentifier: item.bundleIdentifier,
                                                                 version: item.version,
                                                                 sourceName: item.sourceName)
            item.recordID = record.id
            item.localURL = record.ipaURL
            item.state = .completed
        } catch {
            item.state = .failed
            item.errorMessage = "归档到安装收件箱失败: \(error.localizedDescription)"
        }
        notifyChanged()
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
