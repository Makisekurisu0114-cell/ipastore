import UIKit

/// 系统分享面板辅助: 详情页与已下载页共用的非 iDroid 环境回退安装路径。
extension UIViewController {

    /// 调起系统分享面板, 把 IPA 交给用户选择的接收方 (iDroid / iDroid 助手)。
    /// 用户完成分享后把登记记录标记为 shared, 界面通过 InstallCenter 回调自动刷新。
    func presentShareSheet(forIPAAt url: URL, record: IPARecord) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            showError(DownloadError.invalidIPA("归档中找不到 IPA 文件, 可能已被删除, 请重新下载"))
            return
        }
        let activityViewController = UIActivityViewController(activityItems: [url],
                                                              applicationActivities: nil)
        activityViewController.popoverPresentationController?.sourceView = view
        activityViewController.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX,
                                                                                  y: view.bounds.midY,
                                                                                  width: 1,
                                                                                  height: 1)
        activityViewController.completionWithItemsHandler = { _, completed, _, _ in
            if completed {
                InstallCenter.shared.markShared(record)
            }
        }
        present(activityViewController, animated: true)
    }
}
