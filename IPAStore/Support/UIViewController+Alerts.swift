import UIKit

extension UIViewController {

    /// 展示错误弹窗。
    func showError(_ error: Error) {
        showAlert(title: "出错了", message: error.localizedDescription)
    }

    /// 展示提示弹窗。
    func showInfo(_ message: String) {
        showAlert(title: "提示", message: message)
    }

    private func showAlert(title: String, message: String) {
        // 已有弹窗在展示时直接跳过, 避免连续弹窗冲突。
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default))
        present(alert, animated: true)
    }
}
