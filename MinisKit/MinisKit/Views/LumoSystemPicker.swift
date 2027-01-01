import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 系统「文件」选择器（只在用户点按后呈现）

/// 托管 UIDocumentPickerViewController，避免在已呈现的 SwiftUI sheet 上手动二次 present。
/// · .files：打开文件（asCopy = true，系统先把选中文件复制到 App 临时目录）
/// · .folder：选择文件夹（asCopy = false，读写受 iOS security-scoped URL 约束）
/// · .export：把文件导出到用户选择的「文件」位置（asCopy = true，原文件不动）
@MainActor
struct LumoSystemPicker: UIViewControllerRepresentable {
    enum Kind {
        case files
        case folder
        case export([URL])
    }

    let kind: Kind
    /// 回调选中的 URL；取消时为 nil（导出成功时回传目标位置）
    let onFinish: ([URL]?) -> Void

    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(kind: kind, onFinish: onFinish, dismiss: { dismiss() })
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker: UIDocumentPickerViewController
        switch kind {
        case .files:
            picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
            picker.allowsMultipleSelection = true
            picker.shouldShowFileExtensions = true
        case .folder:
            picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
            picker.allowsMultipleSelection = false
            picker.shouldShowFileExtensions = true
        case .export(let urls):
            picker = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
            picker.shouldShowFileExtensions = true
        }
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let kind: Kind
        private let onFinish: ([URL]?) -> Void
        private let dismiss: () -> Void
        private var completed = false

        init(kind: Kind, onFinish: @escaping ([URL]?) -> Void, dismiss: @escaping () -> Void) {
            self.kind = kind
            self.onFinish = onFinish
            self.dismiss = dismiss
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard !completed else { return }
            completed = true
            onFinish(urls)
            dismiss()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            guard !completed else { return }
            completed = true
            onFinish(nil)
            dismiss()
        }
    }
}

// MARK: - 待呈现的选择器请求

/// 一次选择请求：决定用什么模式打开「文件」，也用来把结果派发回对应的流程
enum LumoPickerRequest: Identifiable {
    case importFiles
    case exportFiles([URL])
    case addMount
    case reselectMount(UUID)
    case chooseCloud

    var id: String {
        switch self {
        case .importFiles: return "import"
        case .exportFiles: return "export"
        case .addMount: return "add-mount"
        case .reselectMount(let id): return "reselect-" + id.uuidString
        case .chooseCloud: return "choose-cloud"
        }
    }

    var kind: LumoSystemPicker.Kind {
        switch self {
        case .importFiles: return .files
        case .exportFiles(let urls): return .export(urls)
        case .addMount, .reselectMount, .chooseCloud: return .folder
        }
    }
}
