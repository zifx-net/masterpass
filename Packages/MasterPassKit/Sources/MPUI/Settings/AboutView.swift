#if os(iOS)
import SwiftUI

/// Settings → About page showing build provenance, source links, and license notice directly.
struct AboutView: View {
    let ctx: VaultContext
    let provenance: BuildProvenance

    init(ctx: VaultContext, provenance: BuildProvenance = .current()) {
        self.ctx = ctx
        self.provenance = provenance
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: Metrics.rowSpacing) {
                    BrandMark()
                    Text("MasterPass").font(.title2.bold())
                    Text("完全离线的密码与数字资产保险库")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            Section("构建溯源") {
                LabeledContent("版本号") {
                    Text(provenance.version)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Build 号") {
                    Text(provenance.build)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Git Commit") {
                    Text(provenance.commitHash)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.primary)
                }
                .contentShape(Rectangle())
                .onTapGesture { ctx.copy(provenance.commitHash, label: "Commit") }
            }

            Section {
                if let tagURL = provenance.tagURL {
                    Link(destination: tagURL) {
                        HStack {
                            Text("对应 Git Tag")
                            Spacer()
                            Text(provenance.displayTag)
                                .font(.system(.subheadline, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Image(systemName: "arrow.up.right.square").foregroundStyle(.secondary)
                        }
                    }
                }
                if let repoURL = provenance.repositoryURL {
                    Link(destination: repoURL) {
                        HStack {
                            Text("项目源码仓库")
                            Spacer()
                            Image(systemName: "arrow.up.right.square").foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("源码与核验")
            } footer: {
                Text("可在对应 GitHub Release 查看公开 CI 构建记录与构建来源证明（Attestation），独立核验本安装包与公开源码一致。轻点 Commit 可拷贝。")
            }

            Section("许可说明") {
                if let privacyURL = BuildProvenance.privacyPolicyURL() {
                    Link(destination: privacyURL) {
                        HStack {
                            Text("隐私政策")
                            Spacer()
                            Image(systemName: "arrow.up.right.square").foregroundStyle(.secondary)
                        }
                    }
                }
                Text("本项目源码基于 GNU GPLv3 协议开源，支持自由审计与独立核验；MasterPass 品牌名称与图标权利归作者保留。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .mpForm()
        .subpage("关于")
    }
}
#endif
