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

    /// 供搜索和列表展示使用的预索引应用条目。
    struct IndexedApp {
        let app: StoreApp
        let sourceName: String
        let sourceURL: URL
        let lowerName: String
        let lowerBundleID: String
        let searchHaystack: String
    }

    private(set) var sources: [StoredSource] = []

    /// 内存解码与检索索引缓存, 避免大源 (上万应用) 在滚动或搜索时反复 JSON 解码。
    private let cacheLock = NSLock()
    private var decodedCache: [URL: AltStoreSource] = [:]
    private var indexedCache: [URL: [IndexedApp]] = [:]
    private var allIndexedCache: [IndexedApp]?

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
        cacheLock.lock()
        if let cached = decodedCache[stored.url] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        guard let data = stored.cachedData else { return nil }
        let decoder = JSONDecoder()
        decoder.userInfo[AltStoreSource.sourceURLKey] = stored.url
        guard let decoded = try? decoder.decode(AltStoreSource.self, from: data) else {
            return nil
        }

        cacheLock.lock()
        decodedCache[stored.url] = decoded
        cacheLock.unlock()
        return decoded
    }

    func indexedApps(for stored: StoredSource) -> [IndexedApp] {
        cacheLock.lock()
        if let cached = indexedCache[stored.url] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let list = apps(for: stored).map { makeIndexedApp($0, sourceName: stored.name, sourceURL: stored.url) }
        cacheLock.lock()
        indexedCache[stored.url] = list
        cacheLock.unlock()
        return list
    }

    /// 获取全部已订阅源的聚合检索索引 (可在后台线程安全调用)。
    func allIndexedApps(snapshot: [StoredSource]? = nil) -> [IndexedApp] {
        if snapshot == nil {
            cacheLock.lock()
            if let cached = allIndexedCache {
                cacheLock.unlock()
                return cached
            }
            cacheLock.unlock()
        }

        let targetSources = snapshot ?? sources
        var combined: [IndexedApp] = []
        for stored in targetSources {
            combined.append(contentsOf: indexedApps(for: stored))
        }

        if snapshot == nil {
            cacheLock.lock()
            allIndexedCache = combined
            cacheLock.unlock()
        }
        return combined
    }

    /// 纯值类型搜索过滤 (支持空格多关键词与相关度排序, 可安全在后台线程运行)。
    static func filter(items: [IndexedApp], query: String, limit: Int? = 500) -> (matches: [IndexedApp], totalCount: Int) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else {
            if let limit, items.count > limit {
                return (Array(items.prefix(limit)), items.count)
            }
            return (items, items.count)
        }

        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else {
            return (items, items.count)
        }

        var scored: [(rank: Int, index: Int, item: IndexedApp)] = []
        scored.reserveCapacity(min(items.count, 256))

        let firstToken = tokens[0]
        for (idx, item) in items.enumerated() {
            var allMatched = true
            for token in tokens {
                if !item.searchHaystack.contains(token) {
                    allMatched = false
                    break
                }
            }
            guard allMatched else { continue }

            let rank: Int
            if item.lowerName == trimmed {
                rank = 0
            } else if item.lowerName.hasPrefix(firstToken) {
                rank = 1
            } else if item.lowerName.contains(firstToken) {
                rank = 2
            } else if item.lowerBundleID.contains(firstToken) {
                rank = 3
            } else {
                rank = 4
            }
            scored.append((rank, idx, item))
        }

        let totalCount = scored.count
        scored.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            return lhs.index < rhs.index
        }

        if let limit, scored.count > limit {
            return (scored.prefix(limit).map { $0.item }, totalCount)
        }
        return (scored.map { $0.item }, totalCount)
    }

    private func makeIndexedApp(_ app: StoreApp, sourceName: String, sourceURL: URL) -> IndexedApp {
        let lowerName = app.name.lowercased()
        let lowerBundle = app.bundleIdentifier.lowercased()
        let lowerDev = (app.developerName ?? "").lowercased()
        let lowerSub = (app.subtitle ?? "").lowercased()
        let haystack = "\(lowerName)\n\(lowerBundle)\n\(lowerDev)\n\(lowerSub)"
        return IndexedApp(
            app: app,
            sourceName: sourceName,
            sourceURL: sourceURL,
            lowerName: lowerName,
            lowerBundleID: lowerBundle,
            searchHaystack: haystack
        )
    }

    private func invalidateCache(for url: URL) {
        cacheLock.lock()
        decodedCache.removeValue(forKey: url)
        indexedCache.removeValue(forKey: url)
        allIndexedCache = nil
        cacheLock.unlock()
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
        invalidateCache(for: url)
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
        invalidateCache(for: url)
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
        invalidateCache(for: url)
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
