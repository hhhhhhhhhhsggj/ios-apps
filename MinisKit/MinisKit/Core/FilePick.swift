import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 用 UIKit 直接拉起文档选择器。
/// 避免 SwiftUI 的 .fileImporter 与 .sheet 同时存在时互相抢占、或类型不匹配导致没有「打开」按钮。
/// asCopy = true：系统把文件复制到 App 临时目录，返回的 URL 可直接读，无需安全作用域。
@MainActor
enum FilePick {

    /// 持有 delegate，防止被提前释放
    private static var retained: [PickerDelegate] = []

    static func pick(_ types: [UTType] = [.item],
                     onPick: @escaping (URL?) -> Void) {
        present(types: types, asCopy: true, onPick: onPick)
    }

    /// 选择文件夹必须保留安全作用域，不能使用 SwiftUI .fileImporter 嵌在 sheet 中。
    static func pickFolder(onPick: @escaping (URL?) -> Void) {
        present(types: [.folder], asCopy: false, onPick: onPick)
    }

    private static func present(types: [UTType], asCopy: Bool,
                                onPick: @escaping (URL?) -> Void) {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        guard let win = scenes.flatMap({ $0.windows })
                .first(where: { $0.isKeyWindow }) ?? scenes.first?.windows.first,
              var top = win.rootViewController else {
            onPick(nil)
            return
        }
        while let p = top.presentedViewController { top = p }

        let vc = UIDocumentPickerViewController(
            forOpeningContentTypes: types, asCopy: asCopy)
        vc.allowsMultipleSelection = false
        vc.shouldShowFileExtensions = true

        let delegate = PickerDelegate { url in
            onPick(url)
        }
        vc.delegate = delegate
        retained.append(delegate)

        // 防止长期累积
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
            retained.removeAll { $0 === delegate }
        }

        top.present(vc, animated: true)
    }
}

private final class PickerDelegate: NSObject, UIDocumentPickerDelegate {
    private let cb: (URL?) -> Void
    private var fired = false

    init(_ cb: @escaping (URL?) -> Void) { self.cb = cb }

    func documentPicker(_ controller: UIDocumentPickerViewController,
                        didPickDocumentsAt urls: [URL]) {
        guard !fired else { return }
        fired = true
        cb(urls.first)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard !fired else { return }
        fired = true
        cb(nil)
    }
}
