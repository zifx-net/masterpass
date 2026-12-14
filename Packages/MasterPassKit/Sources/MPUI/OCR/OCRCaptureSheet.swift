#if os(iOS)
import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import VisionKit
import MPDomain

/// Non-observed draft box so keystrokes inside `UITextView` never trigger full-form SwiftUI re-renders.
@MainActor
private final class OCRDraftStorage {
    var text = ""
}

/// Full OCR capture + review sheet: camera document scanner, photo library picker,
/// monospaced review/correction editor, and export to in-memory buffer + safe clipboard or new note.
struct OCRCaptureSheet: View {
    let ctx: VaultContext
    @Environment(\.dismiss) private var dismiss

    @State private var draft = OCRDraftStorage()
    @State private var syncRevision = 0
    @State private var lineCount = 0
    @State private var isTextEmpty = true
    @State private var usesLanguageCorrection = false
    @State private var sourceImages: [OCRImageInput] = []
    @State private var isRecognizing = false
    @State private var errorMessage: String?
    @State private var showCamera = false
    @State private var cameraDenied = false
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var recognizeTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                captureSection
                if isRecognizing {
                    Section {
                        HStack(spacing: Metrics.rowSpacing) {
                            ProgressView()
                            Text("正在本机识别文字…").foregroundStyle(.secondary)
                        }
                    }
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage).font(.footnote).foregroundStyle(.red)
                    }
                }
                reviewSection
                if lineCount > 0 {
                    secondaryActionsSection
                }
            }
            .mpForm()
            .captureShield()
            .navigationTitle("OCR 识别")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("放入缓冲") { confirmReplace() }
                        .disabled(lineCount == 0 || isRecognizing)
                }
            }
            .fullScreenCover(isPresented: $showCamera) {
                DocumentCameraScannerView {
                    images in
                    showCamera = false
                    handleCapturedImages(images)
                } onCancel: {
                    showCamera = false
                } onError: {
                    error in
                    showCamera = false
                    errorMessage = error.localizedDescription
                }
                .ignoresSafeArea()
            }
            .alert("无法使用相机", isPresented: $cameraDenied) {
                Button("好") {}
            } message: {
                Text("请在“设置 › MasterPass”中允许访问相机，或改用从相册识别。")
            }
            .onChange(of: usesLanguageCorrection) { _, _ in
                guard !sourceImages.isEmpty else { return }
                runOCR(on: sourceImages)
            }
            .onChange(of: selectedPhotos) { _, items in
                guard !items.isEmpty else { return }
                Task { await loadPhotos(items) }
            }
            .onDisappear {
                guard !showCamera else { return }
                recognizeTask?.cancel()
                recognizeTask = nil
                sourceImages = []
                draft.text = ""
                lineCount = 0
                isTextEmpty = true
            }
        }
    }

    private var captureSection: some View {
        Section {
            if VNDocumentCameraViewController.isSupported {
                Button { Task { await requestCamera() } } label: {
                    Label("拍照扫描", systemImage: "camera.viewfinder")
                }
                .disabled(isRecognizing)
            }
            PhotosPicker(selection: $selectedPhotos, maxSelectionCount: 5, matching: .images) {
                Label("从相册识别", systemImage: "photo.on.rectangle")
            }
            .disabled(isRecognizing)
            Toggle("语言纠偏", isOn: $usesLanguageCorrection)
                .disabled(isRecognizing)
        } footer: {
            Text("默认关闭语言纠偏，避免将密码或恢复码中的 0/O、1/l/I 误纠为单词。图像仅在本机内存识别，不落盘。")
        }
    }

    private var reviewSection: some View {
        Section {
            ZStack(alignment: .topLeading) {
                OCRReviewTextView(draft: draft, syncRevision: syncRevision) { newText in
                    let empty = newText.isEmpty
                    if empty != isTextEmpty { isTextEmpty = empty }
                    let count = OCRBuffer.countNonEmptyLines(in: newText)
                    if count != lineCount { lineCount = count }
                }
                .frame(height: 220)
                if isTextEmpty {
                    Text("拍照或选图后将在此显示识别结果，可直接编辑纠错，每行将作为独立条目进入缓冲。")
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 8)
                        .padding(.leading, 4)
                        .allowsHitTesting(false)
                }
            }
        } header: {
            HStack {
                Text("识别结果（可纠错）")
                Spacer()
                if lineCount > 0 {
                    Text("\(lineCount) 行")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("确认后将存入应用内存缓冲，并自动拷贝到安全剪贴板，可在任意输入框原生粘贴。")
        }
    }

    private var secondaryActionsSection: some View {
        Section {
            if !ctx.ocrBuffer.isEmpty {
                Button {
                    confirmAppend()
                } label: {
                    Label("追加到当前缓冲（已有 \(ctx.ocrBuffer.count) 行）", systemImage: "text.badge.plus")
                }
                .disabled(isRecognizing)
            }
            Button {
                Task { await saveAsNewNote() }
            } label: {
                Label("直接存为新笔记", systemImage: "note.text.badge.plus")
            }
            .disabled(isRecognizing)
        }
    }

    private func requestCamera() async {
        ActiveTextInput.dismissKeyboard()
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            showCamera = true
        case .notDetermined:
            if await AVCaptureDevice.requestAccess(for: .video) {
                showCamera = true
            } else {
                cameraDenied = true
            }
        default:
            cameraDenied = true
        }
    }

    private func handleCapturedImages(_ images: [OCRImageInput]) {
        guard !images.isEmpty else { return }
        sourceImages = images
        runOCR(on: images)
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        ActiveTextInput.dismissKeyboard()
        selectedPhotos = []
        errorMessage = nil
        var decoded: [OCRImageInput] = []
        decoded.reserveCapacity(items.count)
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self),
               let uiImage = UIImage(data: data),
               let input = uiImage.ocrImageInput() {
                decoded.append(input)
            }
        }
        guard !decoded.isEmpty else {
            errorMessage = L("无法读取所选图片")
            return
        }
        handleCapturedImages(decoded)
    }

    private func applyProgrammaticText(_ newText: String) {
        draft.text = newText
        syncRevision &+= 1
        isTextEmpty = newText.isEmpty
        lineCount = OCRBuffer.countNonEmptyLines(in: newText)
    }

    private func runOCR(on images: [OCRImageInput]) {
        recognizeTask?.cancel()
        errorMessage = nil
        isRecognizing = true
        let correction = usesLanguageCorrection
        recognizeTask = Task {
            do {
                let recognized = try await OCREngine.recognize(images: images, usesLanguageCorrection: correction)
                guard !Task.isCancelled else { return }
                isRecognizing = false
                if recognized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    errorMessage = L("未识别到文字，请重新拍摄或选择清晰图片")
                    return
                }
                applyProgrammaticText(recognized)
            } catch is CancellationError {
                isRecognizing = false
            } catch {
                isRecognizing = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func confirmReplace() {
        ActiveTextInput.dismissKeyboard()
        ctx.ocrBuffer.replace(with: draft.text)
        if !ctx.ocrBuffer.joinedText.isEmpty {
            ctx.copyFromOCRBuffer(ctx.ocrBuffer.joinedText)
        }
        dismiss()
    }

    private func confirmAppend() {
        ActiveTextInput.dismissKeyboard()
        let added = OCRBuffer.parseLines(from: draft.text).joined(separator: "\n")
        ctx.ocrBuffer.append(draft.text)
        if !added.isEmpty {
            ctx.copyFromOCRBuffer(added)
        }
        dismiss()
    }

    private func saveAsNewNote() async {
        ActiveTextInput.dismissKeyboard()
        let trimmed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let title = trimmed.split(separator: "\n", maxSplits: 1).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        let item = Item(createdAt: ctx.env.clock.now, payload: .note(Note(title: title, pinned: false)))
        let ok = await ctx.perform {
            try await ctx.env.save(item, secret: .note(NoteSecret(body: trimmed)), in: ctx.session)
        }
        if ok {
            ctx.hud.show(L("已存为新笔记"))
            dismiss()
        }
    }
}

/// Fixed-height, zero-re-layout `UITextView` for lag-free OCR text editing.
/// Disables spellcheck and smart punctuation (which slow down typing on codes/passwords),
/// and supports interactive scroll-to-dismiss.
private struct OCRReviewTextView: UIViewRepresentable {
    let draft: OCRDraftStorage
    let syncRevision: Int
    let onTextChange: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(draft: draft, onTextChange: onTextChange)
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.delegate = context.coordinator
        textView.backgroundColor = .clear
        textView.font = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .monospacedSystemFont(ofSize: 17, weight: .regular)
        )
        textView.adjustsFontForContentSizeCategory = true
        textView.textColor = .label
        textView.autocapitalizationType = .none
        textView.autocorrectionType = .no
        textView.spellCheckingType = .no
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.inlinePredictionType = .no
        textView.isScrollEnabled = true
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        textView.textContainer.lineFragmentPadding = 4
        textView.text = draft.text
        context.coordinator.appliedRevision = syncRevision
        return textView
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.onTextChange = onTextChange
        if context.coordinator.appliedRevision != syncRevision {
            context.coordinator.appliedRevision = syncRevision
            if uiView.text != draft.text {
                uiView.text = draft.text
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        let draft: OCRDraftStorage
        var onTextChange: (String) -> Void
        var appliedRevision = -1

        init(draft: OCRDraftStorage, onTextChange: @escaping (String) -> Void) {
            self.draft = draft
            self.onTextChange = onTextChange
        }

        func textViewDidChange(_ textView: UITextView) {
            let current = textView.text ?? ""
            draft.text = current
            onTextChange(current)
        }
    }
}

/// Wraps `VNDocumentCameraViewController` for multi-page perspective-corrected capture.
struct DocumentCameraScannerView: UIViewControllerRepresentable {
    let onFinish: ([OCRImageInput]) -> Void
    let onCancel: () -> Void
    let onError: (any Error) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish, onCancel: onCancel, onError: onError)
    }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onFinish: ([OCRImageInput]) -> Void
        let onCancel: () -> Void
        let onError: (any Error) -> Void

        init(onFinish: @escaping ([OCRImageInput]) -> Void,
             onCancel: @escaping () -> Void,
             onError: @escaping (any Error) -> Void) {
            self.onFinish = onFinish
            self.onCancel = onCancel
            self.onError = onError
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            var images: [OCRImageInput] = []
            images.reserveCapacity(scan.pageCount)
            for index in 0..<scan.pageCount {
                if let input = scan.imageOfPage(at: index).ocrImageInput() {
                    images.append(input)
                }
            }
            onFinish(images)
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            onCancel()
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: any Error) {
            onError(error)
        }
    }
}
#endif
