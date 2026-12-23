#if os(iOS)
import SwiftUI
import CoreImage.CIFilterBuiltins
import MPDomain

struct WalletDetailView: View {
    @State var model: WalletDetailModel
    var onDeleted: (() -> Void)? = nil
    @State private var renaming: (account: String?, name: String)?
    @State private var showSecrets = false
    @State private var confirmMarkBackedUp = false
    @State private var confirmDelete = false
    @State private var typeName = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            header
            ForEach(model.groups, id: \.chain) { group in
                Section(group.chain.displayName) {
                    ForEach(group.accounts) { accountRow($0) }
                }
            }
            if model.canDerive { addSection }
            Section {
                Toggle("显示隐藏的账户", isOn: $model.showHidden)
                if model.wallet?.kind != .watch {
                    Button(model.wallet?.kind == .hd ? "查看助记词" : "导出私钥") { showSecrets = true }
                }
                Button("重命名钱包") { renaming = (nil, model.wallet?.name ?? "") }
            }
            Section {
                Button(model.isArchived ? "取消归档" : "归档") { Task { await model.setArchived(!model.isArchived) } }
                Button("删除钱包", role: .destructive) { confirmDelete = true }
            }
        }
        .mpList()
        .subpage(verbatim: model.wallet?.name ?? L("钱包"))
        .alert("重命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("名称", text: Binding(get: { renaming?.name ?? "" }, set: { renaming?.name = $0 }))
            Button("取消", role: .cancel) {}
            Button("存储") { if let r = renaming { Task { await model.rename(r.name, account: r.account) } } }
        }
        .sheet(isPresented: $showSecrets, onDismiss: model.clearSecrets) {
            WalletSecretsView(model: model, account: nil)
                .sheetHUD(model.ctx.hud)
        }
        .alert("标记为已备份？", isPresented: $confirmMarkBackedUp) {
            Button("取消", role: .cancel) {}
            Button("标记为已备份") { Task { await model.markBackedUp() } }
        } message: {
            Text("请确认已将助记词安全离线抄写保存。标记后将不再显示未备份警告，若丢失助记词将无法找回资产。")
        }
        .confirmationDialog(model.wallet?.backedUp == false ? "此钱包尚未备份！删除后将无法恢复资产。" : "删除后会移到“最近删除”，保留 30 天",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("继续删除", role: .destructive) { typeName = true }
        }
        .sheet(isPresented: $typeName) {
            TypeToConfirm(prompt: "请输入钱包名称以确认删除", expected: model.wallet?.name ?? "", actionTitle: "删除钱包") {
                Task {
                    if await model.delete() {
                        if let onDeleted { onDeleted() } else { dismiss() }
                    }
                }
            }
        }
        .task { await model.load() }
    }

    private func accountRow(_ a: WalletAccount) -> some View {
        NavigationLink(value: WalletRoute.account(model.id, a.id)) {
            VStack(alignment: .leading, spacing: Metrics.textSpacing) {
                HStack(spacing: Metrics.textSpacing * 2) {
                    Text(a.name).font(.body)
                    if a.hidden { Image(systemName: "eye.slash").font(.caption).foregroundStyle(.secondary) }
                }
                Text(a.address).font(.system(.subheadline, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.secondary)
                if !a.path.isEmpty { Text(a.path).font(.caption).foregroundStyle(.tertiary) }
            }
        }
        .swipeActions {
            Button { Task { await model.setHidden(a.id, !a.hidden) } } label: { Label(a.hidden ? "显示" : "隐藏", systemImage: "eye.slash") }
            Button { renaming = (a.id, a.name) } label: { Label("重命名", systemImage: "pencil") }.tint(.blue)
        }
        .contextMenu {
            Button { renaming = (a.id, a.name) } label: { Label("重命名", systemImage: "pencil") }
            Button { Task { await model.setHidden(a.id, !a.hidden) } } label: { Label(a.hidden ? "显示账户" : "隐藏账户", systemImage: "eye.slash") }
        }
    }

    @ViewBuilder private var header: some View {
        if let w = model.wallet {
            DetailHeader(title: w.name, subtitle: L("\(kindText(w.kind)) · \(w.accounts.count) 个账户")) {
                Avatar(text: w.name, size: Metrics.heroAvatar)
            } badge: {
                HStack(spacing: 6) {
                    if model.isArchived { StatusBadge(text: "已归档", systemImage: "archivebox.fill", color: .indigo) }
                    if !w.backedUp { StatusBadge(text: "未备份", systemImage: "exclamationmark.triangle.fill", color: .orange) }
                }
            }
            if !w.backedUp {
                Section {
                    Label("助记词尚未备份，请尽快抄写并离线保存。", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.subheadline)
                    if w.kind == .hd {
                        Button { showSecrets = true } label: {
                            Label("抄写并验证助记词", systemImage: "checkmark.shield")
                        }
                    }
                    Button { confirmMarkBackedUp = true } label: {
                        Label("标记为已备份", systemImage: "checkmark.circle")
                    }
                }
            }
        }
    }

    private func kindText(_ kind: WalletKind) -> String {
        switch kind { case .hd: return L("助记词"); case .privateKey: return L("私钥"); case .watch: return L("观察") }
    }

    private var addSection: some View {
        Section("添加账户") {
            ForEach(Chain.allCases, id: \.self) { chain in
                Button { Task { await model.addAccount(chain) } } label: {
                    HStack {
                        Text(chain.displayName)
                        Spacer()
                        Text(model.nextPath(for: chain)).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// Face ID-gated mnemonic or private key, blurred and capture-shielded (F-38).
struct WalletSecretsView: View {
    let model: WalletDetailModel
    let account: WalletAccount?
    @Environment(\.dismiss) private var dismiss
    @State private var confirmCopy = false
    @State private var confirmMarkBackedUp = false

    var body: some View {
        NavigationStack {
            Form {
                if !model.quizIndices.isEmpty {
                    quizSections
                } else {
                    Section {
                        Text("请确认周围无人，也没有在录屏。任何拿到这些信息的人都能转走资产。").font(.subheadline).foregroundStyle(.orange)
                    }
                    if let words = model.revealedWords {
                        Section("助记词") { MnemonicGrid(words: words) }
                        if account == nil, model.wallet?.backedUp == false {
                            Section {
                                Button("我已抄写，开始抽查") { model.startBackupQuiz() }
                                Button("直接标记为已备份") { confirmMarkBackedUp = true }
                            }
                        }
                    } else if let key = model.revealedKey {
                        Section("私钥") { BlurredSecret(text: key) }
                        Section { Button("拷贝私钥") { confirmCopy = true } }
                    } else {
                        Section {
                            Button("使用 Face ID 验证后显示") {
                                Task {
                                    if let account { await model.exportKey(account) }
                                    else if model.wallet?.kind == .hd { await model.revealMnemonic() }
                                    else if let first = model.wallet?.accounts.first { await model.exportKey(first) }
                                }
                            }
                        }
                    }
                }
            }
            .captureShield()
            .mpForm()
            .navigationTitle(account == nil && model.wallet?.kind == .hd ? "助记词" : "私钥").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .confirmationDialog("剪贴板中的私钥可能被其他 App 读取。确定拷贝？", isPresented: $confirmCopy, titleVisibility: .visible) {
                Button("拷贝") { model.copyKey() }
            }
            .alert("标记为已备份？", isPresented: $confirmMarkBackedUp) {
                Button("取消", role: .cancel) {}
                Button("标记为已备份") {
                    Task { if await model.markBackedUp() { dismiss() } }
                }
            } message: {
                Text("请确认已将助记词安全离线抄写保存。标记后将不再显示未备份警告，若丢失助记词将无法找回资产。")
            }
        }
    }

    @ViewBuilder private var quizSections: some View {
        Section { Text("请输入以下位置的单词").font(.subheadline) }
        ForEach(model.quizIndices, id: \.self) { i in
            Section("第 \(i + 1) 个单词") {
                TextField("单词", text: Binding(get: { model.answers[i] ?? "" }, set: { model.answers[i] = $0 }))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
        }
        Section {
            Button("验证并标记为已备份") {
                Task { if await model.verifyBackupQuiz() { dismiss() } }
            }
            Button("返回查看助记词") { model.cancelBackupQuiz() }
        }
    }
}

struct AccountDetailView: View {
    @State var model: WalletDetailModel
    let accountID: String
    @State private var exportKey = false

    var body: some View {
        Group {
            if let a = model.account(accountID) {
                HingeSplitContainer {
                    ScrollView {
                        qrCard(a)
                            .padding(.horizontal, Metrics.screenMargin)
                            .padding(.vertical, Metrics.sectionSpacing)
                            .frame(maxWidth: 420)
                            .frame(maxWidth: .infinity)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .background(Color(.systemGroupedBackground))
                } secondary: {
                    List {
                        actionSection(a)
                    }
                    .mpList()
                } flat: {
                    List {
                        Section { qrCard(a) }
                        actionSection(a)
                    }
                    .mpList()
                }
            } else {
                ProgressView()
            }
        }
        .subpage(verbatim: model.account(accountID)?.name ?? L("收款"))
        .sheet(isPresented: $exportKey, onDismiss: model.clearSecrets) {
            WalletSecretsView(model: model, account: model.account(accountID))
                .sheetHUD(model.ctx.hud)
        }
        .task { await model.load() }
    }

    private func qrCard(_ a: WalletAccount) -> some View {
        VStack(spacing: Metrics.rowSpacing) {
            QRCodeImage(text: a.address)
                .frame(maxWidth: 220, maxHeight: 220)
                .aspectRatio(1, contentMode: .fit)
            HighlightedAddress(address: a.address)
            Text(a.path.isEmpty ? a.chain.displayName : "\(a.chain.displayName) · \(a.path)")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Metrics.rowSpacing)
    }

    @ViewBuilder private func actionSection(_ a: WalletAccount) -> some View {
        Section {
            Button { model.ctx.copy(a.address, label: L("地址")) } label: { Label("拷贝地址", systemImage: "doc.on.doc") }
            ShareLink(item: a.address) { Label("分享", systemImage: "square.and.arrow.up") }
            if model.wallet?.kind != .watch {
                Button { exportKey = true } label: { Label("导出私钥", systemImage: "key") }
            }
        }
    }
}

/// First/last 6 characters bold and colored (anti-clipboard-hijack, F-37).
struct HighlightedAddress: View {
    let address: String

    var body: some View {
        let p = AddressFormatting.parts(address)
        (Text(p.head).bold().foregroundColor(.accentColor) + Text(p.middle).foregroundColor(.secondary)
            + Text(p.tail).bold().foregroundColor(.accentColor))
            .font(.system(.callout, design: .monospaced))
            .multilineTextAlignment(.center)
            .textSelection(.enabled)
    }
}

struct QRCodeImage: View {
    let text: String

    var body: some View {
        if let image = Self.make(text) {
            Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
        } else {
            Image(systemName: "qrcode").resizable().scaledToFit().foregroundStyle(.secondary)
        }
    }

    static func make(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
#endif
