import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 订阅源的抓取、解码与本地持久化。
/// 浏览数据 (应用列表) 直接来自源 JSON 的磁盘缓存, 刷新时重新抓取。
final class SourceStore {

    static let shared = SourceStore()

    /// AltStore 官方默认订阅源。
    static let defaultSourceURLString = "https://apps.altstore.io/"

    enum SourceError: LocalizedError {
        case invalidURL
        case duplicate
        case decodingFailed(String)
        case httpStatus(Int)

        var errorDescription: String? {
            switch self {
            case .invalidURL:
                return "订阅源地址无效, 请输入 http/https 开头的完整 URL"
            case .duplicate:
                return "该订阅源已经存在, 无需重复添加"
            case .decodingFailed(let detail):
                return "订阅源格式无法解析, 不是有效的 AltStore 格式源。(\(detail))"
            case .httpStatus(let code):
                return "订阅源服务器返回错误状态码 \(code)"
            }
        }
    }

    /// 持久化的订阅源条目: 地址 + 名称 + 源 JSON 的原始字节缓存。
    struct StoredSource: Codable {
        var url: URL
        var name: String
        var addedAt: Date
        var cachedData: Data?
    }

    private(set) var sources: [StoredSource] = []

    private init() {
        loadFromDisk()
    }

    // MARK: - 查询

    func source(with url: URL) -> StoredSource? {
        sources.first { $0.url == url }
    }

    func appCount(for stored: StoredSource) -> Int {
        decodedSource(for: stored)?.apps.count ?? 0
    }

    func apps(for stored: StoredSource) -> [StoreApp] {
        decodedSource(for: stored)?.apps ?? []
    }

    func decodedSource(for stored: StoredSource) -> AltStoreSource? {
        guard let data = stored.cachedData else { return nil }
        let decoder = JSONDecoder()
        decoder.userInfo[AltStoreSource.sourceURLKey] = stored.url
        do {
            return try decoder.decode(AltStoreSource.self, from: data)
        } catch {
            return nil
        }
    }

    // MARK: - 增删与刷新 (对外异步接口, 结果统一回主线程)

    /// 添加并抓取一个订阅源。
    @discardableResult
    func addSource(urlString: String) async throws -> StoredSource {
        let fetched = try await fetchSourceData(from: urlString)
        return try await MainActor.run {
            try storeNewSource(url: fetched.url, data: fetched.data)
        }
    }

    /// 刷新一个已有订阅源。
    @discardableResult
    func refreshSource(url: URL) async throws -> StoredSource {
        let fetched = try await fetchSourceData(from: url.absoluteString)
        return try await MainActor.run {
            try replaceSourceData(url: fetched.url, data: fetched.data)
        }
    }

    /// 刷新全部订阅源, 忽略个别失败。
    func refreshAll() async {
        let urls = await MainActor.run { sources.map { $0.url } }
        for url in urls {
            _ = try? await refreshSource(url: url)
        }
    }

    func removeSource(url: URL) {
        sources.removeAll { $0.url == url }
        saveToDisk()
    }

    // MARK: - 内部实现

    private struct FetchedSource {
        let url: URL
        let data: Data
    }

    private func fetchSourceData(from urlString: String) async throws -> FetchedSource {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw SourceError.invalidURL
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("IPAStore/1.0", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw SourceError.httpStatus(http.statusCode)
            }
            return FetchedSource(url: url, data: data)
        } catch let error as SourceError {
            throw error
        } catch {
            throw SourceError.decodingFailed("网络请求失败: \(error.localizedDescription)")
        }
    }

    /// 解码校验后写入新订阅源 (必须在主线程调用)。
    private func storeNewSource(url: URL, data: Data) throws -> StoredSource {
        if sources.contains(where: { $0.url == url }) {
            throw SourceError.duplicate
        }
        let name = try validateAndExtractName(url: url, data: data)
        let stored = StoredSource(url: url, name: name, addedAt: Date(), cachedData: data)
        sources.append(stored)
        saveToDisk()
        return stored
    }

    /// 用新数据替换已有订阅源的缓存 (必须在主线程调用)。
    private func replaceSourceData(url: URL, data: Data) throws -> StoredSource {
        guard let index = sources.firstIndex(where: { $0.url == url }) else {
            return try storeNewSource(url: url, data: data)
        }
        let name = try validateAndExtractName(url: url, data: data)
        var stored = sources[index]
        stored.name = name
        stored.cachedData = data
        sources[index] = stored
        saveToDisk()
        return stored
    }

    /// 解码一次以确保数据确实是 AltStore 格式, 同时取回展示名。
    private func validateAndExtractName(url: URL, data: Data) throws -> String {
        let decoder = JSONDecoder()
        decoder.userInfo[AltStoreSource.sourceURLKey] = url
        do {
            let source = try decoder.decode(AltStoreSource.self, from: data)
            return source.name
        } catch {
            throw SourceError.decodingFailed(error.localizedDescription)
        }
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: AppPaths.sourcesFile) else { return }
        let decoder = PropertyListDecoder()
        if let stored = try? decoder.decode([StoredSource].self, from: data) {
            sources = stored
        }
    }

    private func saveToDisk() {
        let encoder = PropertyListEncoder()
        if let data = try? encoder.encode(sources) {
            try? data.write(to: AppPaths.sourcesFile, options: .atomic)
        }
    }
}
