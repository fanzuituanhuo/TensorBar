import SwiftUI
import TensorBarCore

enum SSHHostFormValidation {
    static func validate(host: String, portText: String) -> (destination: SSHDestination?, errorMessage: String?) {
        switch SSHDestination.parsePortText(portText) {
        case .failure:
            return (nil, "Port must be an integer from 1 to 65535.")
        case .success(let port):
            switch SSHDestination.parse(host: host, port: port) {
            case .success(let destination):
                return (destination, nil)
            case .failure(.emptyHost):
                return (nil, nil)
            case .failure(.invalidHost):
                return (nil, "Enter a hostname, IPv4 address, user@host, or [IPv6].")
            case .failure(.invalidPort):
                return (nil, "Port must be an integer from 1 to 65535.")
            }
        }
    }
}

struct AddHostSheet: View {
    let store: GPUStore
    let onAdded: (ServerConfig) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isHostFieldFocused: Bool

    @State private var sshHostInput = ""
    @State private var nameInput = ""
    @State private var portInput = ""

    var body: some View {
        VStack(alignment: .leading, spacing: TBSpacing.lg) {
            // Header
            VStack(alignment: .leading, spacing: 2) {
                Text("Add SSH Host")
                    .font(TBTypography.sectionTitle)
                    .foregroundStyle(TBColors.textPrimary)
                Text("Connect to a remote Linux GPU server over SSH (nvidia-smi).")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textSecondary)
            }

            // Quick import from ~/.ssh/config
            if !unconfiguredSSHHosts.isEmpty {
                VStack(alignment: .leading, spacing: TBSpacing.sm) {
                    Text("QUICK IMPORT FROM ~/.ssh/config")
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.textTertiary)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(unconfiguredSSHHosts, id: \.self) { host in
                                Button {
                                    quickAdd(host: host)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "plus")
                                            .font(.system(size: 10, weight: .semibold))
                                        Text(host)
                                            .font(TBTypography.caption)
                                    }
                                    .foregroundStyle(TBColors.accent)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(TBColors.accent.opacity(0.12), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            // Manual form
            VStack(alignment: .leading, spacing: TBSpacing.md) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("SSH Host")
                        .font(TBTypography.label)
                        .foregroundStyle(TBColors.textSecondary)
                    TextField("e.g. gpu-box or user@10.0.0.12", text: $sshHostInput)
                        .textFieldStyle(.roundedBorder)
                        .font(TBTypography.body)
                        .focused($isHostFieldFocused)
                        .onSubmit { submitManualHost() }
                }

                HStack(spacing: TBSpacing.md) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Display Name (optional)")
                            .font(TBTypography.label)
                            .foregroundStyle(TBColors.textSecondary)
                        TextField("Defaults to host", text: $nameInput)
                            .textFieldStyle(.roundedBorder)
                            .font(TBTypography.body)
                            .onSubmit { submitManualHost() }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Port (optional)")
                            .font(TBTypography.label)
                            .foregroundStyle(TBColors.textSecondary)
                        TextField("22", text: $portInput)
                            .textFieldStyle(.roundedBorder)
                            .font(TBTypography.body)
                            .frame(width: 88)
                            .onSubmit { submitManualHost() }
                    }
                }

                if let errorMessage = validation.errorMessage {
                    Text(errorMessage)
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.critical)
                }
            }

            Divider().overlay(TBColors.subtleBorder)

            // Footer buttons
            HStack {
                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Add Host") {
                    submitManualHost()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(validation.destination == nil)
            }
        }
        .padding(TBSpacing.xl)
        .frame(width: 440)
        .background(TBColors.surface)
        .onAppear {
            store.reloadSSHHosts()
            isHostFieldFocused = true
        }
        .preferredColorScheme(store.theme.preferredColorScheme)
    }

    private var unconfiguredSSHHosts: [String] {
        let configured = Set(store.servers.map(\.sshHost))
        return store.availableSSHHosts.filter { !configured.contains($0) }
    }

    private var validation: (destination: SSHDestination?, errorMessage: String?) {
        SSHHostFormValidation.validate(host: sshHostInput, portText: portInput)
    }

    private func quickAdd(host: String) {
        guard store.addServer(name: host, sshHost: host),
              let added = store.servers.last
        else { return }
        dismiss()
        onAdded(added)
    }

    private func submitManualHost() {
        guard let destination = validation.destination else { return }
        guard store.addServer(name: nameInput, sshHost: destination.host, port: destination.port),
              let added = store.servers.last
        else { return }
        dismiss()
        onAdded(added)
    }
}
