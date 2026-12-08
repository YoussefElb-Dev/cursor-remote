import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: CursorRemoteStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                OLEDTheme.pitchBlack.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        hostConnectionCard
                        appearanceCard
                        securityCard
                        autoApproveCard
                        subscriptionCard
                    }
                    .padding(16)
                }
            }
            .navigationTitle("System & Security")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(store.accentColor)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var hostConnectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image("BrandMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.activeHost.hostName)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(OLEDTheme.textPrimary)
                    Text(store.isDemoMode ? "Sandbox Demo Mode" : "\(store.connection.route.label) · \(store.activeHost.lanAddresses.first ?? "LAN")")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(store.accentColor)
                }
                Spacer()
            }

            HStack(spacing: 12) {
                telemetryPill("CPU", "\(store.activeHost.telemetry.cpuPercent)%")
                telemetryPill("RAM", String(format: "%.1f/%.0fG", store.activeHost.telemetry.memoryUsedGb, store.activeHost.telemetry.memoryTotalGb))
                telemetryPill("IDE", store.activeHost.telemetry.cursorIdeConnected ? "Linked" : "Idle")
            }

            Toggle("Keep Desktop Awake While Running", isOn: Binding(
                get: { store.activeHost.telemetry.keepAwakeEnabled },
                set: { enabled in
                    store.activeHost.telemetry.keepAwakeEnabled = enabled
                    if !store.isDemoMode && store.connection.isConnected {
                        store.connection.sendEncryptedRpc(["type": "host.keepAwake", "enabled": enabled])
                    }
                }
            ))
            .font(.system(size: 14))
            .foregroundStyle(OLEDTheme.textPrimary)
            .tint(store.accentColor)

            HStack(spacing: 10) {
                Button {
                    store.showPairingSheet = true
                } label: {
                    Label("Pair Computer (QR)", systemImage: "qrcode.viewfinder")
                        .font(.system(size: 13, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .foregroundStyle(OLEDTheme.pitchBlack)
                        .background(store.accentColor)
                        .clipShape(RoundedRectangle(cornerRadius: 11))
                }

                Button {
                    store.isDemoMode.toggle()
                    store.showToast(store.isDemoMode ? "Switched to Sandbox Demo Mode" : "Ready for live companion connection")
                } label: {
                    Text(store.isDemoMode ? "Exit Demo" : "Demo Mode")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .foregroundStyle(OLEDTheme.textPrimary)
                        .background(OLEDTheme.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 11))
                }
            }
        }
        .padding(16)
        .oledCard()
    }

    private func telemetryPill(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(OLEDTheme.textMuted)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(OLEDTheme.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(OLEDTheme.pitchBlack)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var appearanceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("OLED ACCENT COLORWAY")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(OLEDTheme.textSecondary)
            HStack(spacing: 10) {
                ForEach(AccentPreset.allCases) { preset in
                    Button {
                        store.accentPreset = preset
                        store.haptic(.light)
                    } label: {
                        VStack(spacing: 6) {
                            Circle()
                                .fill(preset.color)
                                .frame(width: 26, height: 26)
                                .overlay(
                                    Circle()
                                        .stroke(Color.white, lineWidth: store.accentPreset == preset ? 2 : 0)
                                        .padding(-3)
                                )
                            Text(preset.title)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(store.accentPreset == preset ? OLEDTheme.textPrimary : OLEDTheme.textMuted)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(OLEDTheme.pitchBlack)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
        }
        .padding(16)
        .oledCard()
    }

    private var securityCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("END-TO-END ENCRYPTION & LOCK")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(OLEDTheme.textSecondary)

            HStack {
                Text("Device X25519 Fingerprint")
                    .font(.system(size: 13))
                    .foregroundStyle(OLEDTheme.textSecondary)
                Spacer()
                Text(store.connection.crypto.fingerprint)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(store.accentColor)
            }

            Toggle("Require Face ID / Passcode to Open", isOn: $store.biometricLockEnabled)
                .font(.system(size: 14))
                .foregroundStyle(OLEDTheme.textPrimary)
                .tint(store.accentColor)

            Toggle("Speak Task Completion Summary (TTS)", isOn: Binding(
                get: { store.voice.ttsEnabled },
                set: { store.voice.ttsEnabled = $0 }
            ))
            .font(.system(size: 14))
            .foregroundStyle(OLEDTheme.textPrimary)
            .tint(store.accentColor)
        }
        .padding(16)
        .oledCard()
    }

    private var autoApproveCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("AUTO-APPROVE POLICIES")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(OLEDTheme.textSecondary)
            ForEach($store.autoApproveRules) { $rule in
                Toggle(isOn: $rule.enabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rule.name)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(OLEDTheme.textPrimary)
                        Text(rule.toolPattern)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(OLEDTheme.textMuted)
                    }
                }
                .tint(store.accentColor)
            }
        }
        .padding(16)
        .oledCard()
    }

    private var subscriptionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(store.storeKit.isProUnlocked ? "Cursor Remote Pro" : "Cursor Remote Free")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(OLEDTheme.textPrimary)
                    Text(store.storeKit.isProUnlocked ? "Encrypted Relay, Multi-Machine & APNs Live Activities active." : "Upgrade for 5G Encrypted Relay, Multi-Machine & Live Activities.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(OLEDTheme.textSecondary)
                }
                Spacer()
            }
            Button {
                store.showPaywall = true
            } label: {
                Text(store.storeKit.isProUnlocked ? "Manage Pro Subscription" : "Upgrade to Pro")
                    .font(.system(size: 14, weight: .bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .foregroundStyle(OLEDTheme.pitchBlack)
                    .background(store.accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(16)
        .oledCard(borderColor: store.accentColor.opacity(0.4))
    }
}
