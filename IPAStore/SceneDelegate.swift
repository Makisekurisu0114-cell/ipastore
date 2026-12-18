import UIKit

/// UIScene 生命周期委托: 创建窗口并挂载根视图控制器。
/// 界面构建逻辑从 AppDelegate 迁移至此, 仍是纯代码布局, 无 Storyboard。
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {

    var window: UIWindow?

    func scene(_ scene: UIScene,
               willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = makeRootViewController()
        window.makeKeyAndVisible()
        self.window = window
    }

    /// 双 Tab 根界面: 订阅源 + 安装。
    private func makeRootViewController() -> UITabBarController {
        let tabBarController = UITabBarController()

        let sourcesNavigation = UINavigationController(rootViewController: SourcesViewController())
        sourcesNavigation.tabBarItem = UITabBarItem(
            title: "订阅源",
            image: UIImage(systemName: "square.stack.3d.up"),
            tag: 0
        )
        sourcesNavigation.navigationBar.prefersLargeTitles = true

        let installsNavigation = UINavigationController(rootViewController: DownloadsViewController())
        installsNavigation.tabBarItem = UITabBarItem(
            title: "已下载",
            image: UIImage(systemName: "arrow.down.circle"),
            tag: 1
        )
        installsNavigation.navigationBar.prefersLargeTitles = true

        tabBarController.viewControllers = [sourcesNavigation, installsNavigation]
        return tabBarController
    }
}
