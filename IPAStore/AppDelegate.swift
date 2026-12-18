import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        try? AppPaths.ensureDirectories()
        return true
    }

    // MARK: - UISceneSession 生命周期

    /// 新 SDK 构建的应用必须走 scene 生命周期, 否则系统拒绝启动
    /// (崩溃日志为 "UIScene life cycle is required for apps built with this SDK")。
    /// 场景配置的名称与 Info.plist 中 UIApplicationSceneManifest 保持一致。
    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Default", sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    func application(_ application: UIApplication,
                     didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        // 本应用不使用多场景, 释放被丢弃的场景会话时无需处理资源。
    }
}
