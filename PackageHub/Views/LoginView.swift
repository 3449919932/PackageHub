import SwiftUI

struct LoginView: View {
    @EnvironmentObject var auth: AuthManager
    @State private var clientID: String = UserDefaults.standard.string(forKey: "oauth_client_id") ?? ""
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Spacer(minLength: 50)

                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 64))
                    .foregroundColor(.accentColor)

                Text("PackageHub")
                    .font(.largeTitle.bold())

                Text("个人 GitHub 包管理工具\nRelease 资产 · 越狱源索引 · 下载校验")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)

                if auth.isLoggingIn, let info = auth.deviceInfo {
                    deviceFlowCard(info)
                } else {
                    Button {
                        Task { await auth.startDeviceFlow() }
                    } label: {
                        Label("通过 GitHub 登录", systemImage: "person.crop.circle.badge.checkmark")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!AppConfig.isClientIDConfigured || auth.isLoggingIn)
                    .padding(.horizontal, 32)

                    if !AppConfig.isClientIDConfigured {
                        clientIDConfigCard
                    }
                }

                if let err = auth.loginError {
                    Text(err)
                        .font(.footnote)
                        .foregroundColor(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }

                Spacer(minLength: 40)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func deviceFlowCard(_ info: DeviceCodeInfo) -> some View {
        VStack(spacing: 12) {
            Text("在浏览器中打开验证页，并输入下面的验证码：")
                .font(.subheadline)

            Text(info.userCode)
                .font(.system(size: 34, weight: .bold, design: .monospaced))
                .textSelection(.enabled)
                .padding(.vertical, 6)
                .padding(.horizontal, 16)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(10)

            Button {
                UIPasteboard.general.string = info.userCode
                copied = true
                if let url = URL(string: info.verificationUri) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Label(copied ? "已复制，去浏览器输入" : "复制验证码并打开 GitHub", systemImage: "safari")
            }
            .buttonStyle(.borderedProminent)

            HStack(spacing: 6) {
                ProgressView()
                Text("等待授权…").font(.footnote).foregroundColor(.secondary)
            }

            Button("取消登录") { auth.cancelLogin() }
                .font(.footnote)
        }
        .padding(16)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(14)
        .padding(.horizontal, 20)
    }

    private var clientIDConfigCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("首次使用需填写 OAuth App Client ID")
                .font(.footnote.bold())

            TextField("GitHub OAuth Client ID", text: $clientID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .textFieldStyle(.roundedBorder)

            Text("在 github.com/settings/developers 新建 OAuth App，勾选 Enable Device Flow，把 Client ID 填到这里（只保存在本机）。")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
        .padding(.horizontal, 20)
        .onChange(of: clientID) { newValue in
            UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "oauth_client_id")
        }
    }
}
