#if os(iOS)
import SwiftUI
import MPDomain

struct LoginEditView: View {
    @State var model: LoginEditModel
    var onCreated: ((ItemID) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDiscard = false
    @State private var showRules = false
    @State private var showTwoFactor = false
    @State private var revealedFieldIDs: Set<String> = []

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("标题", text: $model.title)
                    TextField("用户名", text: $model.username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username)
                    passwordRow
                    Toggle("收藏", isOn: $model.favorite)
                }
                urlSection
                fieldSection
                twoFactorSection
                Section("备注") { TextEditor(text: $model.notes).frame(minHeight: 80) }
                if let message = model.errorMessage { Section { Text(message).foregroundStyle(.red) } }
            }
            .mpForm()
            .navigationTitle(model.isNew ? "新建密码" : "编辑密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { if model.hasChanges { confirmDiscard = true } else { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("存储") {
                        Task {
                            if await model.save() {
                                if model.isNew, let createdID = model.savedID { onCreated?(createdID) }
                                dismiss()
                            }
                        }
                    }
                    .disabled(!model.canSave)
                }
            }
            .interactiveDismissDisabled(model.hasChanges)
            .confirmationDialog("放弃更改？", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("放弃更改", role: .destructive) { dismiss() }
            }
            .sheet(isPresented: $showRules) { GeneratorRulesSheet(rules: $model.rules, onApply: model.generate) }
            .task { await model.load() }
        }
    }

    private var passwordRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("密码", text: $model.password)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Image(systemName: "dice")
                    .foregroundStyle(.tint)
                    .preserveKeyboardOnTap()
                    .onTapGesture { model.generate() }
                    .onLongPressGesture { showRules = true }
                    .sensoryFeedback(.impact, trigger: model.password)
                    .accessibilityLabel("生成密码，长按调整规则")
            }
            StrengthBar(score: model.strength)
        }
    }

    private var urlSection: some View {
        Section("网站") {
            ForEach($model.urls.indices, id: \.self) { i in
                TextField("example.com", text: $model.urls[i])
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            .onDelete { model.urls.remove(atOffsets: $0) }
            Button { model.urls.append("") } label: { Label("添加网址", systemImage: "plus.circle.fill") }
        }
    }

    private var fieldSection: some View {
        Section("自定义字段") {
            ForEach($model.fields) { $field in
                VStack(alignment: .leading) {
                    TextField("字段名", text: $field.key).font(.footnote)
                    if field.isSecret {
                        let isRevealed = revealedFieldIDs.contains(field.id)
                        HStack {
                            if isRevealed {
                                TextField("值", text: $field.value)
                                    .font(.system(.body, design: .monospaced))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            } else {
                                SecureField("值", text: $field.value)
                                    .font(.system(.body, design: .monospaced))
                            }
                            Button {
                                if isRevealed { revealedFieldIDs.remove(field.id) }
                                else { revealedFieldIDs.insert(field.id) }
                            } label: {
                                Image(systemName: isRevealed ? "eye.slash" : "eye")
                            }
                            .buttonStyle(.borderless)
                            .preserveKeyboardOnTap()
                        }
                    } else {
                        TextField("值", text: $field.value)
                    }
                    Toggle("机密", isOn: $field.isSecret)
                        .font(.footnote)
                        .onChange(of: field.isSecret) { _, secret in
                            if !secret { revealedFieldIDs.remove(field.id) }
                        }
                }
            }
            .onDelete { offsets in
                for index in offsets where model.fields.indices.contains(index) {
                    revealedFieldIDs.remove(model.fields[index].id)
                }
                model.fields.remove(atOffsets: offsets)
            }
            Button { model.addField() } label: { Label("添加字段", systemImage: "plus.circle.fill") }
        }
    }

    /// 2FA belongs to this login: entered here, saved as a TOTP shown on the 验证码 tab too.
    @ViewBuilder private var twoFactorSection: some View {
        if model.hasTwoFactor || showTwoFactor {
            Section {
                Label("两步验证", systemImage: "lock.rotation").font(.headline)
            } footer: { Text("服务名称和账户默认使用此密码的标题和用户名。") }
            OTPEntryForm(model: model.twoFactor)
            Section {
                Button("移除两步验证", role: .destructive) { model.removeTwoFactor(); showTwoFactor = false }
            }
        } else {
            Section {
                Button { showTwoFactor = true } label: { Label("添加两步验证码", systemImage: "plus.circle.fill") }
            } footer: { Text("扫描网站提供的二维码，或输入密钥。") }
        }
    }
}

struct StrengthBar: View {
    let score: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<4) { i in
                Capsule().fill(i < score ? color : Color.secondary.opacity(0.2)).frame(height: 4)
            }
            Text(label).font(.caption2).foregroundStyle(color)
        }
    }

    private var color: Color { [Color.red, .red, .orange, .yellow, .green][min(max(score, 0), 4)] }
    private var label: String { [L("很弱"), L("弱"), L("一般"), L("强"), L("很强")][min(max(score, 0), 4)] }
}

/// Generator rules editor, used from the dice long-press and settings.
struct GeneratorRulesSheet: View {
    @Binding var rules: GeneratorRules
    var onApply: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GeneratorRulesForm(rules: $rules)
                .navigationTitle("密码生成器").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { onApply?(); dismiss() }
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Each mode edits its own fields (`length`, `pinLength`, word options), so switching modes never
/// changes another mode's values (bug: random length showed 6 after the PIN length leaked in).
struct GeneratorRulesForm: View {
    @Binding var rules: GeneratorRules

    var body: some View {
        Form {
            Picker("类型", selection: $rules.mode) {
                Text("随机").tag(GeneratorRules.Mode.random)
                Text("易记").tag(GeneratorRules.Mode.memorable)
                Text("PIN").tag(GeneratorRules.Mode.pin)
            }
            .pickerStyle(.segmented)
            switch rules.mode {
            case .random:
                randomOptions
            case .memorable:
                memorableOptions
            case .pin:
                Stepper("长度 \(rules.pinLength)", value: $rules.pinLength, in: GeneratorRules.pinLengths)
            }
        }
        .mpForm()
    }

    @ViewBuilder private var randomOptions: some View {
        Stepper("长度 \(rules.length)", value: $rules.length, in: GeneratorRules.randomLengths)
        Toggle("大写字母", isOn: $rules.uppercase)
        Toggle("小写字母", isOn: $rules.lowercase)
        Toggle("数字", isOn: $rules.digits)
        Toggle("符号", isOn: $rules.symbols)
            .onChange(of: rules.symbols) { _, on in
                if on, rules.symbolSet.isEmpty { rules.symbolSet = GeneratorRules.allSymbols }
            }
        if rules.symbols { symbolPicker }
    }

    private var symbolPicker: some View {
        let all = Array(GeneratorRules.allSymbols)
        let allSelected = rules.symbolSet.count == all.count
        return VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
            HStack {
                Text("已选 \(rules.symbolSet.count) 个符号").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button(allSelected ? L("清空") : L("全选")) {
                    rules.symbolSet = allSelected ? "" : GeneratorRules.allSymbols
                }
                .font(.footnote)
                .buttonStyle(.borderless)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 38), spacing: 8)], spacing: 8) {
                ForEach(all, id: \.self) { ch in
                    let selected = rules.isSymbolSelected(ch)
                    Button { rules.toggleSymbol(ch) } label: {
                        Text(String(ch))
                            .font(.system(.body, design: .monospaced).weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .foregroundStyle(selected ? .white : .primary)
                            .background(selected ? Color.accentColor : Color(.secondarySystemFill),
                                        in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var memorableOptions: some View {
        Stepper("单词数 \(rules.wordCount)", value: $rules.wordCount, in: GeneratorRules.wordCounts)
            .onChange(of: rules.wordCount) { _, _ in rules = rules.normalized }
        Picker("分隔符", selection: $rules.separator) {
            ForEach(GeneratorRules.separators, id: \.self) { Text($0).tag($0) }
        }
        Picker("大写", selection: $rules.wordCase) {
            Text("不大写").tag(GeneratorRules.WordCase.none)
            Text("首字母").tag(GeneratorRules.WordCase.first)
            Text("尾字母").tag(GeneratorRules.WordCase.last)
        }
        Picker("数字", selection: $rules.wordNumber) {
            Text("不加").tag(GeneratorRules.WordNumber.none)
            Text("单词前").tag(GeneratorRules.WordNumber.before)
            Text("单词后").tag(GeneratorRules.WordNumber.after)
        }
        if rules.wordNumber != .none {
            Picker("数字范围", selection: $rules.wordNumberScope) {
                Text("每个单词").tag(GeneratorRules.WordNumberScope.all)
                ForEach(1..<rules.wordCount, id: \.self) { n in
                    Text("\(n) 个单词").tag(GeneratorRules.WordNumberScope.count(n))
                }
            }
        }
    }
}
#endif
