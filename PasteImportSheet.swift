import SwiftUI

// MARK: - 粘贴导入凭据

struct PasteImportSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var parsed: CredentialParser.Result?
    @State private var errorText: String?

    let onApply: (LoginCapture) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 130)
                        .font(.system(size: 12, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: text) { _ in parse() }
                } header: {
                    Text("粘贴 cookie")
                } footer: {
                    Text("支持整段 cookie（uin=...; skey=...; openid=...; access_token=...），也支持一行一个。粘贴后自动识别。")
                }

                if let p = parsed, !p.recognizedKeys.isEmpty {
                    Section {
                        row("uin", p.capture.uin)
                        row("skey", p.capture.skey)
                        row("openid", p.capture.openid)
                        row("access_token", p.capture.accessToken)
                    } header: {
                        Text("识别结果（\(p.recognizedKeys.count) 项）")
                    } footer: {
                        if p.capture.isComplete {
                            Text("四项齐全，可以直接导入。")
                        } else {
                            Text("还缺：\(missingText(p.capture))。缺 openid / access_token 时道聚城功能会被跳过。")
                        }
                    }
                }

                if let e = errorText {
                    Section {
                        Text(e).font(.caption).foregroundColor(.orange)
                    }
                }

                Section {
                    Button {
                        if let p = parsed {
                            onApply(p.capture)
                            dismiss()
                        }
                    } label: {
                        Text("导入").fontWeight(.semibold)
                    }
                    .disabled(parsed == nil || parsed?.recognizedKeys.isEmpty == true)

                    Button {
                        if let s = UIPasteboard.general.string {
                            text = s
                            parse()
                        }
                    } label: {
                        Label("从剪贴板读取", systemImage: "doc.on.clipboard")
                    }
                }
            }
            .navigationTitle("粘贴导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(name)
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(width: 88, alignment: .leading)
            Text(value.isEmpty ? "—" : value)
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(value.isEmpty ? .secondary : .primary)
                .lineLimit(3)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
    }

    private func missingText(_ c: LoginCapture) -> String {
        var miss: [String] = []
        if c.uin.isEmpty { miss.append("uin") }
        if c.skey.isEmpty { miss.append("skey") }
        if c.openid.isEmpty { miss.append("openid") }
        if c.accessToken.isEmpty { miss.append("access_token") }
        return miss.joined(separator: "、")
    }

    private func parse() {
        let r = CredentialParser.parse(text)
        parsed = r
        if r.recognizedKeys.isEmpty && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errorText = "没识别出任何已知字段。确认粘贴的内容里有 uin / skey / openid / access_token。"
        } else {
            errorText = nil
        }
    }
}
