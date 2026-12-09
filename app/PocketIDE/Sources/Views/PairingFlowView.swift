import AVFoundation
import SwiftUI

struct PairingFlowView: View {
    @EnvironmentObject var store: PocketIDEStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var bonjour = BonjourDiscovery()

    @State private var host: String = "192.168.1.10"
    @State private var httpPort: String = "8765"
    @State private var tcpPort: String = "8766"
    @State private var relayURL: String = ""
    @State private var shortCode: String = ""
    @State private var showQRScanner: Bool = false
    @State private var isPairing: Bool = false
    @State private var errorMessage: String?
    @State private var verifiedMachine: PairingMachine?

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 20) {
                    if let paired = verifiedMachine {
                        sasConfirmationCard(paired)
                    } else {
                        VStack(spacing: 10) {
                            EditorialStarburst(size: 30, color: PocketTheme.accent)
                            Text("Pair with your desktop")
                                .font(PocketTheme.serif(26, weight: .regular))
                                .foregroundStyle(PocketTheme.textPrimary)
                            Text("Run `pocketide-bridge pair` on your computer for end-to-end encrypted LAN or relay sync.")
                                .font(PocketTheme.sans(13.5))
                                .foregroundStyle(PocketTheme.textSecondary)
                                .multilineTextAlignment(.center)
                                .lineSpacing(3)
                        }
                        .padding(.top, 8)

                        qrScannerCard
                        discoveredLANCard
                        manualPairingCard

                        Button {
                            store.enableDemoMode()
                            dismiss()
                        } label: {
                            Text("Continue in Interactive Demo Mode")
                                .font(PocketTheme.sans(13.5, weight: .medium))
                                .foregroundStyle(PocketTheme.textSecondary)
                                .padding(.vertical, 8)
                        }
                    }
                }
                .padding(20)
            }
            .background(PocketTheme.canvas)
            .toolbarBackground(PocketTheme.canvas, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .foregroundStyle(PocketTheme.textSecondary)
                }
            }
            .onAppear { bonjour.start() }
            .onDisappear { bonjour.stop() }
            .sheet(isPresented: $showQRScanner) {
                QRScannerSheet { uri in
                    showQRScanner = false
                    applyQRURI(uri)
                }
            }
        }
    }

    private var qrScannerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "qrcode.viewfinder")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(PocketTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Scan bridge QR code")
                        .font(PocketTheme.sans(15, weight: .semibold))
                        .foregroundStyle(PocketTheme.textPrimary)
                    Text("Instant X25519 key exchange & LAN discovery.")
                        .font(PocketTheme.sans(12.5))
                        .foregroundStyle(PocketTheme.textSecondary)
                }
            }
            Button {
                showQRScanner = true
            } label: {
                Label("Open camera scanner", systemImage: "camera")
                    .font(PocketTheme.sans(14.5, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .foregroundStyle(PocketTheme.inkButtonFg)
                    .background(PocketTheme.inkButtonBg)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .paperCard(cornerRadius: 20)
    }

    private var discoveredLANCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Nearby computers")
                    .font(PocketTheme.sans(12.5, weight: .medium))
                    .foregroundStyle(PocketTheme.textTertiary)
                Spacer()
                ProgressView().scaleEffect(0.65)
            }

            if bonjour.bridges.isEmpty {
                Text("Listening on local Wi-Fi for `_pocketide._tcp` bridges…")
                    .font(PocketTheme.sans(13))
                    .foregroundStyle(PocketTheme.textSecondary)
            } else {
                ForEach(bonjour.bridges) { b in
                    Button {
                        host = b.host
                        httpPort = "\(b.port)"
                        PocketHaptics.light()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "desktopcomputer")
                                .foregroundStyle(PocketTheme.emerald)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(b.name)
                                    .font(PocketTheme.sans(14, weight: .medium))
                                    .foregroundStyle(PocketTheme.textPrimary)
                                Text("\(b.host):\(b.port)")
                                    .font(PocketTheme.mono(11))
                                    .foregroundStyle(PocketTheme.textTertiary)
                            }
                            Spacer()
                            Text("Select")
                                .font(PocketTheme.sans(13, weight: .medium))
                                .foregroundStyle(PocketTheme.accent)
                        }
                        .padding(12)
                        .background(PocketTheme.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .paperCard(cornerRadius: 20)
    }

    private var manualPairingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Manual connection")
                .font(PocketTheme.sans(12.5, weight: .medium))
                .foregroundStyle(PocketTheme.textTertiary)

            TextField("LAN IP or Hostname", text: $host)
                .font(PocketTheme.mono(13.5))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(12)
                .background(PocketTheme.surfaceElevated)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 8) {
                TextField("HTTP Port", text: $httpPort)
                    .font(PocketTheme.mono(13.5))
                    .keyboardType(.numberPad)
                    .padding(12)
                    .background(PocketTheme.surfaceElevated)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                TextField("6-Digit Code", text: $shortCode)
                    .keyboardType(.numberPad)
                    .font(PocketTheme.mono(15, weight: .semibold))
                    .padding(12)
                    .background(PocketTheme.surfaceElevated)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            TextField("Optional Relay WSS URL", text: $relayURL)
                .font(PocketTheme.mono(13))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(12)
                .background(PocketTheme.surfaceElevated)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            if let err = errorMessage {
                Text(err)
                    .font(PocketTheme.sans(12.5))
                    .foregroundStyle(PocketTheme.crimson)
            }

            let canPair = !isPairing && !host.isEmpty && shortCode.count >= 6
            Button {
                performPairing()
            } label: {
                if isPairing {
                    ProgressView().frame(maxWidth: .infinity).frame(height: 44)
                } else {
                    Label("Pair & derive E2EE keys", systemImage: "lock.shield")
                        .font(PocketTheme.sans(14.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .foregroundStyle(canPair ? PocketTheme.inkButtonFg : PocketTheme.textTertiary)
                        .background(canPair ? PocketTheme.inkButtonBg : PocketTheme.surfaceElevated)
                        .clipShape(Capsule())
                }
            }
            .disabled(!canPair)
            .buttonStyle(.plain)
        }
        .padding(16)
        .paperCard(cornerRadius: 20)
    }

    private func sasConfirmationCard(_ machine: PairingMachine) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.shield")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(PocketTheme.emerald)

            Text("Verify 6-digit security code")
                .font(PocketTheme.serif(24, weight: .regular))
                .foregroundStyle(PocketTheme.textPrimary)

            Text("Confirm this X25519 SAS code matches `pocketide-bridge` on \(machine.machineName).")
                .font(PocketTheme.sans(13.5))
                .foregroundStyle(PocketTheme.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)

            Text(machine.sasCode)
                .font(PocketTheme.mono(34, weight: .semibold))
                .tracking(6)
                .foregroundStyle(PocketTheme.emerald)
                .padding(.horizontal, 26)
                .padding(.vertical, 14)
                .background(PocketTheme.emerald.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            Button {
                dismiss()
            } label: {
                Text("Codes match — start coding")
                    .font(PocketTheme.sans(15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .foregroundStyle(PocketTheme.inkButtonFg)
                    .background(PocketTheme.inkButtonBg)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(24)
        .paperCard(cornerRadius: 24)
    }

    private func applyQRURI(_ uri: String) {
        guard let url = URL(string: uri),
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            errorMessage = "Unrecognized QR code format."
            return
        }
        let params = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).compactMap { q in q.value.map { (q.name, $0) } })
        if let lan = params["lan"] {
            let parts = lan.split(separator: ":")
            host = parts.first.map(String.init) ?? lan
            if parts.count > 1 { tcpPort = String(parts[1]) }
        }
        if let code = params["code"] { shortCode = code }
        if let relay = params["relay"] { relayURL = relay }
        if !host.isEmpty && shortCode.count >= 6 {
            performPairing()
        }
    }

    private func performPairing() {
        errorMessage = nil
        isPairing = true
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let hp = Int(httpPort) ?? 8765
        let tp = Int(tcpPort) ?? 8766
        let r = relayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = shortCode.trimmingCharacters(in: .whitespacesAndNewlines)

        Task {
            do {
                let machine = try await store.pairWithBridge(host: h, httpPort: hp, tcpPort: tp, relayURL: r, shortCode: c)
                verifiedMachine = machine
            } catch {
                errorMessage = error.localizedDescription
                PocketHaptics.error()
            }
            isPairing = false
        }
    }
}

// MARK: - Camera QR Scanner Sheet

private struct QRScannerSheet: View {
    let onScanned: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                QRCameraPreviewView(onCodeScanned: onScanned)
                    .ignoresSafeArea()
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(PocketTheme.accent, lineWidth: 2.5)
                    .frame(width: 240, height: 240)
            }
            .navigationTitle("Scan Bridge QR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

#if canImport(UIKit)
import UIKit

private struct QRCameraPreviewView: UIViewControllerRepresentable {
    let onCodeScanned: (String) -> Void

    func makeUIViewController(context: Context) -> QRCameraViewController {
        let vc = QRCameraViewController()
        vc.onCodeScanned = onCodeScanned
        return vc
    }

    func updateUIViewController(_ uiViewController: QRCameraViewController, context: Context) {}
}

private final class QRCameraViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCodeScanned: ((String) -> Void)?
    private let session = AVCaptureSession()
    private var didEmit = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
        }
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.frame = view.bounds
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.startRunning()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if session.isRunning {
            session.stopRunning()
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !didEmit,
              let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = obj.stringValue else {
            return
        }
        didEmit = true
        session.stopRunning()
        PocketHaptics.success()
        onCodeScanned?(value)
    }
}
#endif
