import SwiftUI

struct SettingsAndSecurityView: View {
    @EnvironmentObject var store: PocketIDEStore
    @AppStorage("pocketide.appearance") private var appearanceRaw: String = AppAppearanceMode.light.rawValue
    @State private var showKillSwitchConfirm = false

    private var appearanceBinding: Binding<AppAppearanceMode> {
        Binding(
            get: { AppAppearanceMode(rawValue: appearanceRaw) ?? .light },
            set: { appearanceRaw = $0.rawValue }
        )
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                appearanceSection
                pairedComputersSection
                transportSection
                securitySection
                diagnosticsSection
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 108)
        }
        .background(PocketTheme.canvas)
        .confirmationDialog(
            "Revoke all paired devices on this computer?",
            isPresented: $showKillSwitchConfirm,
            titleVisibility: .visible
        ) {
            Button("Activate Kill Switch", role: .destructive) {
                Task { await store.triggerEmergencyKillSwitch() }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: - Appearance

    private var appearanceSection: some View {
        settingsCard(title: "Appearance") {
            HStack(spacing: 8) {
                ForEach(AppAppearanceMode.allCases) { mode in
                    let active = appearanceBinding.wrappedValue == mode
                    Button {
                        PocketHaptics.light()
                        withAnimation(.easeInOut(duration: 0.2)) {
                            appearanceBinding.wrappedValue = mode
                        }
                    } label: {
                        Text(mode.label)
                            .font(PocketTheme.sans(13.5, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? PocketTheme.inkButtonFg : PocketTheme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(active ? PocketTheme.inkButtonBg : PocketTheme.surfaceElevated)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Paired Computers

    private var pairedComputersSection: some View {
        settingsCard(title: "Paired computers") {
            VStack(alignment: .leading, spacing: 12) {
                if store.machines.isEmpty {
                    Text("No desktop bridges paired yet (currently in Interactive Demo Mode).")
                        .font(PocketTheme.sans(13.5))
                        .foregroundStyle(PocketTheme.textSecondary)
                        .lineSpacing(3)
                } else {
                    ForEach(store.machines) { machine in
                        HStack(spacing: 12) {
                            Button {
                                PocketHaptics.light()
                                store.connect(to: machine)
                            } label: {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(store.activeMachineId == machine.machineId ? PocketTheme.emerald : PocketTheme.borderStrong)
                                        .frame(width: 8, height: 8)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(machine.machineName)
                                            .font(PocketTheme.sans(14.5, weight: .medium))
                                            .foregroundStyle(PocketTheme.textPrimary)
                                        Text("\(machine.lanHost):\(machine.httpPort) · SAS \(machine.sasCode)")
                                            .font(PocketTheme.mono(11))
                                            .foregroundStyle(PocketTheme.textTertiary)
                                    }
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)

                            Button {
                                store.removeMachine(machine)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 13))
                                    .foregroundStyle(PocketTheme.textTertiary)
                                    .padding(6)
                            }
                            .buttonStyle(.plain)
                        }
                        Divider().overlay(PocketTheme.border)
                    }
                }

                Button {
                    PocketHaptics.light()
                    store.showPairingSheet = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 14, weight: .medium))
                        Text("Pair new computer")
                            .font(PocketTheme.sans(14, weight: .semibold))
                    }
                    .foregroundStyle(PocketTheme.inkButtonFg)
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(PocketTheme.inkButtonBg)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Transport & Latency

    private var transportSection: some View {
        settingsCard(title: "Transport & latency") {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Connection path")
                        .font(PocketTheme.sans(14.5))
                        .foregroundStyle(PocketTheme.textPrimary)
                    Spacer()
                    Picker("Connection path", selection: $store.transportPreference) {
                        ForEach(TransportPreference.allCases) { pref in
                            Text(pref.label).tag(pref)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(PocketTheme.accent)
                }

                Divider().overlay(PocketTheme.border)

                Toggle("Real-time latency HUD", isOn: $store.showDebugHUD)
                    .font(PocketTheme.sans(14.5))
                    .foregroundStyle(PocketTheme.textPrimary)
                    .tint(PocketTheme.accent)

                Divider().overlay(PocketTheme.border)

                Button {
                    PocketHaptics.light()
                    store.reconnectActive()
                } label: {
                    HStack {
                        Text("Reconnect now")
                            .font(PocketTheme.sans(14.5, weight: .medium))
                            .foregroundStyle(PocketTheme.accent)
                        Spacer()
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13))
                            .foregroundStyle(PocketTheme.accent)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Zero-Knowledge E2EE & Security

    private var securitySection: some View {
        settingsCard(title: "Zero-knowledge E2EE & security") {
            VStack(alignment: .leading, spacing: 14) {
                Toggle("Face ID for destructive commands", isOn: $store.requireFaceIDForDestructive)
                    .font(PocketTheme.sans(14.5))
                    .foregroundStyle(PocketTheme.textPrimary)
                    .tint(PocketTheme.accent)

                Divider().overlay(PocketTheme.border)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Device ID")
                        .font(PocketTheme.sans(12))
                        .foregroundStyle(PocketTheme.textTertiary)
                    Text(store.deviceId)
                        .font(PocketTheme.mono(12.5))
                        .foregroundStyle(PocketTheme.textPrimary)
                        .textSelection(.enabled)
                }

                Divider().overlay(PocketTheme.border)

                VStack(alignment: .leading, spacing: 4) {
                    Text("X25519 identity key (Keychain)")
                        .font(PocketTheme.sans(12))
                        .foregroundStyle(PocketTheme.textTertiary)
                    Text(store.publicKeyBase64)
                        .font(PocketTheme.mono(11))
                        .foregroundStyle(PocketTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }

                Divider().overlay(PocketTheme.border)

                Button {
                    PocketHaptics.warning()
                    showKillSwitchConfirm = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.octagon")
                            .font(.system(size: 14, weight: .medium))
                        Text("Emergency kill switch")
                            .font(PocketTheme.sans(14, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(PocketTheme.crimson)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Diagnostics

    private var diagnosticsSection: some View {
        settingsCard(title: "Bridge diagnostics") {
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    PocketHaptics.light()
                    Task { await store.runBridgeDoctor() }
                } label: {
                    HStack {
                        Text("Run pocketide-bridge doctor")
                            .font(PocketTheme.sans(14, weight: .medium))
                            .foregroundStyle(PocketTheme.textPrimary)
                        Spacer()
                        Image(systemName: "stethoscope")
                            .font(.system(size: 14))
                            .foregroundStyle(PocketTheme.textSecondary)
                    }
                }
                .buttonStyle(.plain)

                if !store.doctorReportJSON.isEmpty {
                    Text(store.doctorReportJSON)
                        .font(PocketTheme.mono(11.5))
                        .foregroundStyle(PocketTheme.textSecondary)
                        .lineSpacing(3)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PocketTheme.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(PocketTheme.sans(12.5, weight: .medium))
                .foregroundStyle(PocketTheme.textTertiary)
                .padding(.leading, 4)
            content()
                .padding(16)
                .paperCard(cornerRadius: 20)
        }
    }
}
