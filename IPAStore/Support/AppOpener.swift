import UIKit

/// 按 bundle ID 打开已安装的应用。
/// 使用 CoreServices 的私有类 LSApplicationWorkspace (iOS 系统内部用的应用启动接口),
/// iDroid 的 guest 环境与越狱环境可正常调用; 普通 iOS 沙盒环境下调用会失败,
/// 返回 false, 调用方应提示用户改从主屏幕点击图标启动。
enum AppOpener {

    /// LSApplicationWorkspace 的 Objective-C 接口声明, 仅声明实际用到的两个方法。
    @objc private protocol LSApplicationWorkspaceInterface {
        @objc(openApplicationWithBundleID:)
        func openApplication(withBundleID bundleID: String) -> Bool
    }

    /// 打开应用。返回是否成功发起打开动作。
    @discardableResult
    static func open(bundleIdentifier: String) -> Bool {
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type else {
            return false
        }
        let defaultSelector = NSSelectorFromString("defaultWorkspace")
        guard workspaceClass.responds(to: defaultSelector),
              let workspace = workspaceClass.perform(defaultSelector)?.takeUnretainedValue(),
              let opener = workspace as? LSApplicationWorkspaceInterface else {
            return false
        }
        return opener.openApplication(withBundleID: bundleIdentifier)
    }
}
