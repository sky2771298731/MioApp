import SwiftUI
import NetworkExtension

struct ContentView: View {
    @StateObject private var vpn = VPNManager()
    @FocusState private var isLinkFocused: Bool
    @State private var link: String =
        UserDefaults.standard.string(forKey: MioConfig.UserDefaultsKeys.mioLink)
        ?? ""

    var body: some View {
        VStack(spacing: 20) {
            Text("Mio")
                .font(.largeTitle.bold())
            Text("只支持 mio:// 链接")
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 12, height: 12)
                Text(vpn.statusText)
                    .font(.headline)
            }

            TextField("mio:// 链接", text: $link, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .font(.system(.footnote, design: .monospaced))
                .focused($isLinkFocused)
                .lineLimit(3...5)

            if vpn.isBusy || vpn.isConnectedOrConnecting {
                Button(role: .destructive) {
                    isLinkFocused = false
                    vpn.disconnect()
                } label: {
                    HStack(spacing: 8) {
                        if vpn.isBusy || vpn.status == .connecting || vpn.status == .reasserting {
                            ProgressView()
                                .tint(.white)
                        }
                        Text(vpn.status == .connected ? "断开" : "取消连接")
                            .frame(maxWidth: .infinity)
                    }
                    .frame(height: 36)
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    isLinkFocused = false
                    vpn.connect(link: link)
                } label: {
                    Text("连接")
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                }
                .buttonStyle(.borderedProminent)
            }

            if let error = vpn.lastError, !error.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(error)
                        .foregroundStyle(.red)
                        .font(.footnote)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .background(Color.red.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Spacer()
        }
        .padding()
        .contentShape(Rectangle())
        .onTapGesture {
            isLinkFocused = false
        }
        .onAppear { vpn.load() }
    }

    private var statusDotColor: Color {
        if vpn.isBusy {
            return .orange
        }
        switch vpn.status {
        case .connected:
            return .green
        case .connecting, .reasserting, .disconnecting:
            return .orange
        default:
            return .gray
        }
    }
}
