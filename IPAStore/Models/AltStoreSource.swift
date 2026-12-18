import Foundation

// MARK: - 解码辅助类型

/// 本地化字段辅助解码: 值可能是纯字符串, 也可能是 {"en": "...", "zh-Hans": "..."} 形式的字典。
/// AltStore 官方源与多数社区源两种写法都存在, 这里做统一兼容。
struct LocalizedValue: Decodable {
    let string: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let plain = try? container.decode(String.self) {
            string = plain
            return
        }
        if let dict = try? container.decode([String: String].self) {
            // 优先简体中文, 其次繁体中文与英文, 最后取字典中任意一项。
            string = dict["zh-Hans"] ?? dict["zh-Hant"] ?? dict["zh"] ?? dict["en"] ?? dict.values.first
            return
        }
        string = nil
    }
}

/// 数值容错解码: 源中的 size 等字段可能是数字, 也可能是字符串形式。
struct FlexibleInt: Decodable {
    let value: Int64?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Int64.self) {
            value = number
        } else if let number = try? container.decode(Double.self) {
            value = Int64(number)
        } else if let text = try? container.decode(String.self) {
            value = Int64(text)
        } else {
            value = nil
        }
    }
}

extension KeyedDecodingContainer {
    /// 容错解码: 字段缺失、类型不符或为 null 时返回 nil, 而不是让整个订阅源解码失败。
    func decodeFlexible<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)).flatMap { $0 }
    }
}

// MARK: - 订阅源

/// AltStore 格式订阅源 (Source JSON) 的顶层模型。
/// 兼容 AltStore 官方源 (https://apps.altstore.io/) 与 SideStore 等社区源的实际字段写法。
struct AltStoreSource: Decodable {
    /// 从网络取回订阅源时, 通过此 userInfo 键把来源地址传进解码器。
    static let sourceURLKey = CodingUserInfoKey(rawValue: "IPAStoreSourceURL")!

    var name: String
    var identifier: String
    var subtitle: String?
    var localizedDescription: String?
    var websiteURL: URL?
    var iconURL: URL?
    var tintColorHex: String?
    var sourceURL: URL
    var apps: [StoreApp]

    private enum CodingKeys: String, CodingKey {
        case name
        case identifier
        case subtitle
        case localizedDescription
        case localizedDescriptions
        case legacyLocalizedDescriptions = "_localizedDescriptions"
        case description
        case website
        case websiteURL
        case iconURL
        case tintColor
        case sourceURL
        case apps
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        name = container.decodeFlexible(LocalizedValue.self, forKey: .name)?.string ?? "未命名订阅源"
        subtitle = container.decodeFlexible(LocalizedValue.self, forKey: .subtitle)?.string

        localizedDescription =
            container.decodeFlexible(LocalizedValue.self, forKey: .localizedDescriptions)?.string
            ?? container.decodeFlexible(LocalizedValue.self, forKey: .legacyLocalizedDescriptions)?.string
            ?? container.decodeFlexible(LocalizedValue.self, forKey: .localizedDescription)?.string
            ?? container.decodeFlexible(LocalizedValue.self, forKey: .description)?.string

        // 官方源用 "website", 部分源用 "websiteURL", 统一按字符串解码后再构造 URL。
        let websiteString = container.decodeFlexible(String.self, forKey: .websiteURL)
            ?? container.decodeFlexible(String.self, forKey: .website)
        websiteURL = websiteString.flatMap { URL(string: $0) }

        let iconString = container.decodeFlexible(String.self, forKey: .iconURL)
        iconURL = iconString.flatMap { URL(string: $0) }

        tintColorHex = container.decodeFlexible(String.self, forKey: .tintColor)

        apps = container.decodeFlexible([StoreApp].self, forKey: .apps) ?? []

        // 来源地址优先取解码上下文 (抓取时使用的真实地址), 兼容源内自带的 sourceURL 字段。
        let contextURL = decoder.userInfo[AltStoreSource.sourceURLKey] as? URL
        let inlineURL = container.decodeFlexible(String.self, forKey: .sourceURL).flatMap { URL(string: $0) }
        sourceURL = contextURL ?? inlineURL ?? URL(string: "about:blank")!

        // 官方 marketplace 源不携带 identifier 字段, 与 AltStore 一致地用来源地址派生。
        identifier = container.decodeFlexible(String.self, forKey: .identifier)
            ?? sourceURL.absoluteString.lowercased()
    }
}

// MARK: - 应用

/// 订阅源中的应用条目。
struct StoreApp: Decodable {
    var name: String
    var bundleIdentifier: String
    var subtitle: String?
    var localizedDescription: String?
    var developerName: String?
    var iconURL: URL?
    var tintColorHex: String?
    var category: String?
    var screenshots: [Screenshot]
    var versions: [AppVersion]

    /// 旧版源不提供 versions 数组, 而是把版本信息平铺在应用字段上。
    /// 这里保留平铺字段用于合成兜底版本, 逻辑与 AltStore 保持一致。
    var latestVersion: AppVersion? {
        versions.first
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case bundleIdentifier
        case subtitle
        case localizedSubtitles
        case localizedDescription
        case localizedDescriptions
        case legacyLocalizedDescriptions = "_localizedDescriptions"
        case developerName
        case iconURL
        case tintColor
        case category
        case screenshots
        case versions
        case version
        case versionDate
        case versionDescription
        case downloadURL
        case size
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        name = container.decodeFlexible(String.self, forKey: .name) ?? "未命名应用"
        bundleIdentifier = container.decodeFlexible(String.self, forKey: .bundleIdentifier) ?? ""

        subtitle = nil
        // 新版源使用 localizedSubtitles 字典, 旧版源直接给 subtitle 字符串。
        if let localizedDict = container.decodeFlexible([String: String].self, forKey: .localizedSubtitles) {
            subtitle = localizedDict["zh-Hans"] ?? localizedDict["zh-Hant"] ?? localizedDict["zh"] ?? localizedDict["en"] ?? localizedDict.values.first
        }
        if subtitle == nil {
            subtitle = container.decodeFlexible(String.self, forKey: .subtitle)
        }

        localizedDescription =
            container.decodeFlexible(LocalizedValue.self, forKey: .localizedDescriptions)?.string
            ?? container.decodeFlexible(LocalizedValue.self, forKey: .legacyLocalizedDescriptions)?.string
            ?? container.decodeFlexible(String.self, forKey: .localizedDescription)

        developerName = container.decodeFlexible(String.self, forKey: .developerName)

        let iconString = container.decodeFlexible(String.self, forKey: .iconURL)
        iconURL = iconString.flatMap { URL(string: $0) }

        tintColorHex = container.decodeFlexible(String.self, forKey: .tintColor)
        category = container.decodeFlexible(String.self, forKey: .category)
        screenshots = container.decodeFlexible([Screenshot].self, forKey: .screenshots) ?? []
        versions = container.decodeFlexible([AppVersion].self, forKey: .versions) ?? []

        // 旧版平铺字段兜底: 没有 versions 数组时, 用平铺字段合成一个版本。
        if versions.isEmpty {
            let legacyDownloadURL = container.decodeFlexible(String.self, forKey: .downloadURL).flatMap { URL(string: $0) }
            if let legacyDownloadURL {
                let legacy = AppVersion(
                    version: container.decodeFlexible(String.self, forKey: .version) ?? "1.0",
                    buildVersion: nil,
                    date: container.decodeFlexible(String.self, forKey: .versionDate),
                    localizedDescription: container.decodeFlexible(String.self, forKey: .versionDescription),
                    downloadURL: legacyDownloadURL,
                    size: container.decodeFlexible(FlexibleInt.self, forKey: .size)?.value,
                    minOSVersion: nil,
                    maxOSVersion: nil,
                    sha256: nil
                )
                versions = [legacy]
            }
        }
    }
}

// MARK: - 版本

/// 应用版本条目, 对应源 JSON 中 versions 数组的元素。
struct AppVersion: Decodable {
    var version: String
    var buildVersion: String?
    var date: String?
    var localizedDescription: String?
    var downloadURL: URL?
    var size: Int64?
    var minOSVersion: String?
    var maxOSVersion: String?
    var sha256: String?

    private enum CodingKeys: String, CodingKey {
        case version
        case buildVersion
        case date
        case localizedDescription
        case localizedDescriptions
        case legacyLocalizedDescriptions = "_localizedDescriptions"
        case downloadURL
        case size
        case minOSVersion
        case maxOSVersion
        case sha256
    }

    init(version: String,
         buildVersion: String?,
         date: String?,
         localizedDescription: String?,
         downloadURL: URL?,
         size: Int64?,
         minOSVersion: String?,
         maxOSVersion: String?,
         sha256: String?) {
        self.version = version
        self.buildVersion = buildVersion
        self.date = date
        self.localizedDescription = localizedDescription
        self.downloadURL = downloadURL
        self.size = size
        self.minOSVersion = minOSVersion
        self.maxOSVersion = maxOSVersion
        self.sha256 = sha256
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        version = container.decodeFlexible(String.self, forKey: .version) ?? "1.0"
        buildVersion = container.decodeFlexible(String.self, forKey: .buildVersion)
        date = container.decodeFlexible(String.self, forKey: .date)

        localizedDescription =
            container.decodeFlexible(LocalizedValue.self, forKey: .localizedDescriptions)?.string
            ?? container.decodeFlexible(LocalizedValue.self, forKey: .legacyLocalizedDescriptions)?.string
            ?? container.decodeFlexible(String.self, forKey: .localizedDescription)

        downloadURL = container.decodeFlexible(String.self, forKey: .downloadURL).flatMap { URL(string: $0) }
        size = container.decodeFlexible(FlexibleInt.self, forKey: .size)?.value
        minOSVersion = container.decodeFlexible(String.self, forKey: .minOSVersion)
        maxOSVersion = container.decodeFlexible(String.self, forKey: .maxOSVersion)
        sha256 = container.decodeFlexible(String.self, forKey: .sha256)
    }
}

// MARK: - 截图

/// 应用截图。源中截图既可能是纯 URL 字符串数组, 也可能是对象数组, 两种都兼容。
struct Screenshot: Decodable {
    var imageURL: URL?
    var caption: String?
    var width: Int?
    var height: Int?

    private enum CodingKeys: String, CodingKey {
        case imageURL
        case caption
        case width
        case height
    }

    init(from decoder: Decoder) throws {
        // 形式一: 元素本身就是一个 URL 字符串。
        if let urlString = try? decoder.singleValueContainer().decode(String.self) {
            imageURL = URL(string: urlString)
            return
        }
        // 形式二: 元素是对象。
        let container = try decoder.container(keyedBy: CodingKeys.self)
        imageURL = container.decodeFlexible(String.self, forKey: .imageURL).flatMap { URL(string: $0) }
        caption = container.decodeFlexible(String.self, forKey: .caption)
        width = container.decodeFlexible(Int.self, forKey: .width)
        height = container.decodeFlexible(Int.self, forKey: .height)
    }
}
