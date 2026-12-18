import Foundation

/// 应用运行期使用的固定路径, 统一集中管理。
/// overrideDocumentsDirectory 仅供单元测试重定向根目录使用, 运行期保持 nil。
enum AppPaths {
    static var overrideDocumentsDirectory: URL?

    static var documents: URL {
        overrideDocumentsDirectory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// IPA 下载暂存目录。
    static var ipaDownloads: URL {
        documents.appendingPathComponent("IPADownloads", isDirectory: true)
    }

    /// 安装收件箱: 已校验、等待交给 iDroid 安装的 IPA 存放于此。
    static var installInbox: URL {
        documents.appendingPathComponent("InstallInbox", isDirectory: true)
    }

    /// 订阅源列表持久化文件。
    static var sourcesFile: URL {
        documents.appendingPathComponent("Sources.plist")
    }

    /// 已准备安装的 IPA 登记文件。
    static var recordsFile: URL {
        documents.appendingPathComponent("IPARecords.plist")
    }

    static func ensureDirectories() throws {
        let fileManager = FileManager.default
        for directory in [ipaDownloads, installInbox] {
            if !fileManager.fileExists(atPath: directory.path) {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            }
        }
    }
}
