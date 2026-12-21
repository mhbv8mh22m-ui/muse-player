import SwiftUI

/// 边缘滑动返回：不用点返回键，从屏幕左边缘向右滑即可返回上一页。
///
/// SwiftUI 的 NavigationStack 底层是 UINavigationController，原生就带
/// interactivePopGestureRecognizer（左边缘滑动返回）。但只要导航栏被
/// 自定义/隐藏、或系统在某些状态下把手势关掉，这个手势就会失效。
/// 这里显式把每个导航栈的手势重新打开并接管 delegate：
/// 栈里有上一页（viewControllers > 1）时允许滑动返回，
/// 在根页面时不触发，避免和页面自身的横向滚动打架。
/// 自定义底栏只是 overlay，不影响左边缘手势。
#if os(iOS)
import UIKit

private final class SwipeBackDelegate: NSObject, UIGestureRecognizerDelegate {
    weak var navigationController: UINavigationController?

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        (navigationController?.viewControllers.count ?? 0) > 1
    }
}

private var swipeBackDelegateKey: UInt8 = 0

extension UINavigationController {
    fileprivate func enableEdgeSwipeBack() {
        guard let gesture = interactivePopGestureRecognizer else { return }
        gesture.isEnabled = true
        // delegate 是 weak 引用，用 associated object 把它留住。
        let delegate: SwipeBackDelegate
        if let existing = objc_getAssociatedObject(self, &swipeBackDelegateKey)
            as? SwipeBackDelegate {
            delegate = existing
        } else {
            delegate = SwipeBackDelegate()
            objc_setAssociatedObject(self, &swipeBackDelegateKey, delegate,
                                     .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        delegate.navigationController = self
        gesture.delegate = delegate
    }
}

/// 挂在根视图背景里：遍历窗口里所有 UINavigationController
/// （每个底栏标签一个栈、以及 sheet 里弹出的栈），逐个打开滑动返回。
/// 标签页是懒创建的、sheet 也是后来弹出的，所以出现后延迟重试几次，
/// 并每秒巡检一次，新出现的栈很快也会被启用。遍历很轻量。
private final class SwipeBackInstallerViewController: UIViewController {
    private var timer: Timer?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        enableAll()
        for delay in [0.1, 0.4, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.enableAll()
            }
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.enableAll()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        timer?.invalidate()
        timer = nil
    }

    func enableAll() {
        guard let root = view.window?.rootViewController else { return }
        Self.walk(root)
    }

    private static func walk(_ viewController: UIViewController) {
        if let navigation = viewController as? UINavigationController {
            navigation.enableEdgeSwipeBack()
        }
        for child in viewController.children {
            walk(child)
        }
        if let presented = viewController.presentedViewController {
            walk(presented)
        }
    }
}

struct SwipeBackEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        SwipeBackInstallerViewController()
    }

    func updateUIViewController(_ viewController: UIViewController, context: Context) {
        // 切标签等引起根视图刷新时，顺手再启用一次（新栈可能刚创建）。
        DispatchQueue.main.async {
            (viewController as? SwipeBackInstallerViewController)?.enableAll()
        }
    }
}
#else
/// macOS / tvOS 没有边缘滑动返回（tvOS 用遥控器 Menu 键），占位为空视图。
struct SwipeBackEnabler: View {
    var body: some View { EmptyView() }
}
#endif
