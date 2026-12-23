import UIKit
import UniformTypeIdentifiers

/// 统一从当前最上层视图控制器直接 present 系统文件选择器。
/// 不把 UIDocumentPicker 嵌进 SwiftUI sheet，也不依赖可能卡住的 isPresented 绑定；
/// 选择完成后先关闭选择器，再把结果异步回主线程给业务层处理。
enum DocumentPickerService {
    static func pickFiles(
        allowsMultipleSelection: Bool,
        allowedTypes: [UTType] = [.data],
        onPicked: @escaping ([URL]) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        let work = {
            present(
                allowsMultipleSelection: allowsMultipleSelection,
                allowedTypes: allowedTypes,
                onPicked: onPicked,
                onCancel: onCancel
            )
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    private static func present(
        allowsMultipleSelection: Bool,
        allowedTypes: [UTType],
        onPicked: @escaping ([URL]) -> Void,
        onCancel: (() -> Void)?
    ) {
        guard let host = topViewController() else {
            onCancel?()
            return
        }
        // 防止连续点击 Upload 时叠加多个选择器。
        if host.presentedViewController is UIDocumentPickerViewController {
            return
        }

        let picker = UIDocumentPickerViewController(forOpeningContentTypes: allowedTypes, asCopy: true)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.modalPresentationStyle = .overFullScreen

        let coordinator = Coordinator(onPicked: onPicked, onCancel: onCancel)
        picker.delegate = coordinator
        objc_setAssociatedObject(
            picker,
            Unmanaged.passUnretained(coordinator).toOpaque(),
            coordinator,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
        host.present(picker, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first(where: { $0.isKeyWindow })
        guard var top = window?.rootViewController else { return nil }
        while let next = topViewController(from: top), next !== top {
            top = next
        }
        return top
    }

    private static func topViewController(from base: UIViewController) -> UIViewController? {
        if let presented = base.presentedViewController, !presented.isBeingDismissed {
            return topViewController(from: presented)
        }
        if let nav = base as? UINavigationController, let visible = nav.visibleViewController {
            return topViewController(from: visible)
        }
        if let tab = base as? UITabBarController, let selected = tab.selectedViewController {
            return topViewController(from: selected)
        }
        return base
    }

    private final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onPicked: ([URL]) -> Void
        private let onCancel: (() -> Void)?
        private var hasFinished = false

        init(onPicked: @escaping ([URL]) -> Void, onCancel: (() -> Void)?) {
            self.onPicked = onPicked
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard !hasFinished else { return }
            hasFinished = true
            let callback = onPicked
            dismiss(controller) {
                DispatchQueue.main.async { callback(urls) }
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            guard !hasFinished else { return }
            hasFinished = true
            let callback = onCancel
            dismiss(controller) {
                guard let callback = callback else { return }
                DispatchQueue.main.async { callback() }
            }
        }

        private func dismiss(_ controller: UIDocumentPickerViewController, completion: @escaping () -> Void) {
            if let presenter = controller.presentingViewController, !controller.isBeingDismissed {
                presenter.dismiss(animated: true, completion: completion)
            } else {
                // 系统已经自行开始关闭选择器时，等转场结束再回调，避免马上弹确认框时撞上正在 dismiss 的控制器。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: completion)
            }
        }
    }
}