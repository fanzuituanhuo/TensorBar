import SwiftUI
import TensorBarCore

enum SSHHostFormValidation {
    static let duplicateDestinationMessage = "This SSH host and port is already configured."
    static let portResolutionMessage = "Couldn't resolve this host's SSH port. Check ~/.ssh/config and try again."
    private static let invalidHostMessage = "Enter a hostname, IPv4 address, user@host, or [IPv6]."

    /// Format-only validation. Nothing here runs `ssh -G`: the effective port is
    /// resolved after the user asks to add, on a background task with a deadline.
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
                return (nil, invalidHostMessage)
            case .failure(.invalidPort):
                return (nil, "Port must be an integer from 1 to 65535.")
            }
        }
    }

    static func message(for outcome: AddServerOutcome) -> String? {
        switch outcome {
        case .added:
            return nil
        case .duplicate:
            return duplicateDestinationMessage
        case .invalid:
            return invalidHostMessage
        case .unresolvedPort:
            return portResolutionMessage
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
    @State private var addTask: Task<Void, Never>?
    @State private var addErrorMessage: String?

    private var isChecking: Bool { addTask != nil }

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
                                .disabled(isChecking)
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

                if let errorMessage = addErrorMessage ?? validation.errorMessage {
                    Text(errorMessage)
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.critical)
                }

                if isChecking {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Resolving SSH port…")
                            .font(TBTypography.caption)
                            .foregroundStyle(TBColors.textSecondary)
                    }
                }
            }

            Divider().overlay(TBColors.subtleBorder)

            // Footer buttons
            HStack {
                Spacer()

                Button("Cancel") {
                    // While resolving, cancel the check but keep the form so the
                    // input survives; otherwise close the sheet.
                    if let addTask {
                        // The task clears `addTask` when it observes cancellation.
                        addTask.cancel()
                    } else {
                        dismiss()
                    }
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    submitManualHost()
                } label: {
                    Text(isChecking ? "Checking…" : "Add Host")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(validation.destination == nil || isChecking)
            }
        }
        .padding(TBSpacing.xl)
        .frame(width: 440)
        .background(TBColors.surface)
        .onAppear {
            store.reloadSSHHosts()
            isHostFieldFocused = true
        }
        .onDisappear {
            addTask?.cancel()
        }
        .onChange(of: sshHostInput) { _, _ in addErrorMessage = nil }
        .onChange(of: nameInput) { _, _ in addErrorMessage = nil }
        .onChange(of: portInput) { _, _ in addErrorMessage = nil }
        .preferredColorScheme(store.theme.preferredColorScheme)
    }

    private var unconfiguredSSHHosts: [String] {
        store.availableSSHHosts.filter { !store.containsServer(sshHost: $0) }
    }

    private var validation: (destination: SSHDestination?, errorMessage: String?) {
        SSHHostFormValidation.validate(host: sshHostInput, portText: portInput)
    }

    private func quickAdd(host: String) {
        add(name: host, sshHost: host, port: nil)
    }

    private func submitManualHost() {
        guard let destination = validation.destination else { return }
        add(name: nameInput, sshHost: destination.host, port: destination.port)
    }

    /// Resolves the effective port, dedupes, and saves on a background task so a
    /// slow `ssh -G` never blocks the sheet. The task is cancellable while it runs.
    private func add(name: String, sshHost: String, port: Int?) {
        guard !isChecking else { return }
        addErrorMessage = nil
        addTask = Task {
            defer { addTask = nil }
            do {
                let outcome = try await store.addServer(name: name, sshHost: sshHost, port: port)
                switch outcome {
                case .added(let added):
                    dismiss()
                    onAdded(added)
                default:
                    addErrorMessage = SSHHostFormValidation.message(for: outcome)
                }
            } catch is CancellationError {
                // Cancelled by the user: keep the form and its input as-is.
            } catch {
                addErrorMessage = SSHHostFormValidation.portResolutionMessage
            }
        }
    }
}
