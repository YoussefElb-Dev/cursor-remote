import SwiftUI
import AVFoundation
import Vision
import UIKit

struct PairingSheetView: View {
    @EnvironmentObject var store: CursorRemoteStore
    @Environment(\.dismiss) private var dismiss
    @State private var mode = 0
    @State private var lanHost = "192.168.1.42"
    @State private var pairingCode = ""
    @State private var hostPublicKey = ""
    @State private var scannedOnce = false

    var body: some View {
        NavigationStack {
            ZStack {
                OLEDTheme.pitchBlack.ignoresSafeArea()
                VStack(spacing: 16) {
                    Picker("Pairing Method", selection: $mode) {
                        Text("Scan QR").tag(0)
                        Text("Manual Code").tag(1)
                    }
                    .pickerStyle(.segmented)

                    if mode == 0 {
                        ZStack {
                            QRScannerPreview { code in
                                guard !scannedOnce else { return }
                                scannedOnce = true
                                store.pairFromQrString(code)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .stroke(store.accentColor, lineWidth: 2)
                            )
                            VStack {
                                Spacer()
                                Text("Point at Cursor Desktop Companion QR")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(OLEDTheme.textPrimary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(OLEDTheme.pitchBlack.opacity(0.8))
                                    .clipShape(Capsule())
                                    .padding(.bottom, 16)
                            }
                        }
                        .frame(height: 300)
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("HOST LAN IP OR WEBSOCKET URL")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(OLEDTheme.textSecondary)
                            TextField("192.168.1.42", text: $lanHost)
                                .textFieldStyle(.plain)
                                .padding(12)
                                .background(OLEDTheme.surface)
                                .clipShape(RoundedRectangle(cornerRadius: 12))

                            Text("6-DIGIT PAIRING CODE")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(OLEDTheme.textSecondary)
                            TextField("123456", text: $pairingCode)
                                .keyboardType(.numberPad)
                                .font(.system(size: 18, weight: .bold, design: .monospaced))
                                .textFieldStyle(.plain)
                                .padding(12)
                                .background(OLEDTheme.surface)
                                .clipShape(RoundedRectangle(cornerRadius: 12))

                            Text("HOST X25519 PUBLIC KEY (BASE64)")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(OLEDTheme.textSecondary)
                            TextField("Paste host public key", text: $hostPublicKey)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12, design: .monospaced))
                                .padding(12)
                                .background(OLEDTheme.surface)
                                .clipShape(RoundedRectangle(cornerRadius: 12))

                            Button {
                                store.pairManually(lanUrl: lanHost, pairingCode: pairingCode, hostPublicKey: hostPublicKey)
                            } label: {
                                Text("Connect & Verify E2EE")
                                    .font(.system(size: 15, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .foregroundStyle(OLEDTheme.pitchBlack)
                                    .background(store.accentColor)
                                    .clipShape(RoundedRectangle(cornerRadius: 14))
                            }
                            .padding(.top, 4)
                        }
                    }

                    if !store.connection.discoveredLanHosts.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("DISCOVERED ON LOCAL WI-FI")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(store.accentColor)
                            ForEach(store.connection.discoveredLanHosts) { host in
                                HStack {
                                    Image(systemName: "desktopcomputer")
                                        .foregroundStyle(store.accentColor)
                                    Text(host.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(OLEDTheme.textPrimary)
                                    Spacer()
                                    Text("mDNS")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(OLEDTheme.textMuted)
                                }
                                .padding(12)
                                .oledCard(cornerRadius: 12)
                            }
                        }
                    }

                    Spacer()
                }
                .padding(16)
            }
            .navigationTitle("Pair Workstation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { dismiss() }
                        .foregroundStyle(OLEDTheme.textPrimary)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct QRScannerPreview: UIViewControllerRepresentable {
    let onCodeScanned: (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerController {
        let controller = QRScannerController()
        controller.onCodeScanned = onCodeScanned
        return controller
    }

    func updateUIViewController(_ uiViewController: QRScannerController, context: Context) {}
}

final class QRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCodeScanned: ((String) -> Void)?
    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)

        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
            output.metadataObjectTypes = [.qr]
        }

        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.layer.bounds
        view.layer.addSublayer(preview)
        self.previewLayer = preview

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.startRunning()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if session.isRunning {
            session.stopRunning()
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = obj.stringValue else { return }
        onCodeScanned?(value)
    }
}

struct CameraOcrScannerView: UIViewControllerRepresentable {
    let onCaptured: (UIImage, String) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraOcrScannerView
        init(_ parent: CameraOcrScannerView) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            guard let image = info[.originalImage] as? UIImage else {
                parent.dismiss()
                return
            }
            recognizeText(in: image) { text in
                DispatchQueue.main.async {
                    self.parent.onCaptured(image, text)
                    self.parent.dismiss()
                }
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }

        private func recognizeText(in image: UIImage, completion: @escaping (String) -> Void) {
            guard let cgImage = image.cgImage else { completion(""); return }
            let request = VNRecognizeTextRequest { req, _ in
                let lines = (req.results as? [VNRecognizedTextObservation])?.compactMap { $0.topCandidates(1).first?.string } ?? []
                completion(lines.joined(separator: "\n"))
            }
            request.recognitionLevel = .accurate
            DispatchQueue.global(qos: .userInitiated).async {
                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                try? handler.perform([request])
            }
        }
    }
}

struct CommandPaletteSheet: View {
    @EnvironmentObject var store: CursorRemoteStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            ZStack {
                OLEDTheme.pitchBlack.ignoresSafeArea()
                VStack(spacing: 12) {
                    TextField("Jump to action, model, or workspace...", text: $query)
                        .textFieldStyle(.plain)
                        .padding(12)
                        .background(OLEDTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal, 16)

                    List {
                        Section("Quick Actions") {
                            paletteRow("Switch Custom Model", icon: "cpu") {
                                dismiss()
                                store.showModelPicker = true
                            }
                            paletteRow("Start Voice Dictation", icon: "waveform") {
                                dismiss()
                                store.selectedTab = .chat
                                store.showVoiceOverlay = true
                                Task { await store.voice.startRecording() }
                            }
                            paletteRow("Simulate Dynamic Island Approval", icon: "exclamationmark.shield") {
                                dismiss()
                                store.triggerDemoApproval()
                            }
                            paletteRow("Pair Desktop Computer", icon: "qrcode.viewfinder") {
                                dismiss()
                                store.showPairingSheet = true
                            }
                        }
                        .listRowBackground(OLEDTheme.surface)

                        Section("Workspaces") {
                            ForEach(store.workspaces) { ws in
                                paletteRow(ws.name, icon: "folder") {
                                    store.activeWorkspaceId = ws.id
                                    store.syncAllFromHost()
                                    dismiss()
                                }
                            }
                        }
                        .listRowBackground(OLEDTheme.surface)
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .navigationTitle("Command Palette")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }

    private func paletteRow(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .foregroundStyle(OLEDTheme.textPrimary)
        }
    }
}

struct McpAndRulesSheet: View {
    @EnvironmentObject var store: CursorRemoteStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                OLEDTheme.pitchBlack.ignoresSafeArea()
                List {
                    Section("Workspace & Global Rules") {
                        ForEach($store.cursorRules) { $rule in
                            Toggle(isOn: $rule.enabled) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rule.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(OLEDTheme.textPrimary)
                                    Text(rule.path)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(OLEDTheme.textMuted)
                                }
                            }
                            .tint(store.accentColor)
                        }
                    }
                    .listRowBackground(OLEDTheme.surface)

                    Section("Host MCP Servers") {
                        ForEach($store.mcpServers) { $server in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(server.name)
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundStyle(OLEDTheme.textPrimary)
                                    Spacer()
                                    Text(server.status.uppercased())
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundStyle(store.accentColor)
                                }
                                ForEach($server.tools) { $tool in
                                    Toggle(tool.name, isOn: $tool.enabled)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(OLEDTheme.textSecondary)
                                        .tint(store.accentColor)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .listRowBackground(OLEDTheme.surface)
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("MCP & Rules")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct PaywallSheetView: View {
    @EnvironmentObject var store: CursorRemoteStore
    @Environment(\.dismiss) private var dismiss

    private let perks = [
        "Zero-Knowledge 5G Encrypted Relay from anywhere",
        "Unlimited paired Windows, macOS & Linux workstations",
        "APNs Push-to-Update Dynamic Island & Lock Screen Live Activities",
        "Localhost Preview Proxy & High-Accuracy Voice Workflows"
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                OLEDTheme.pitchBlack.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 20) {
                        Image("BrandMark")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .padding(.top, 12)

                        VStack(spacing: 6) {
                            Text("Cursor Remote Pro")
                                .font(.system(size: 26, weight: .bold))
                                .foregroundStyle(OLEDTheme.textPrimary)
                            Text("Commercial-grade remote IDE control without limits.")
                                .font(.system(size: 14))
                                .foregroundStyle(OLEDTheme.textSecondary)
                                .multilineTextAlignment(.center)
                        }

                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(perks, id: \.self) { perk in
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(store.accentColor)
                                    Text(perk)
                                        .font(.system(size: 14))
                                        .foregroundStyle(OLEDTheme.textPrimary)
                                }
                            }
                        }
                        .padding(16)
                        .oledCard()

                        if !store.storeKit.products.isEmpty {
                            ForEach(store.storeKit.products, id: \.id) { product in
                                Button {
                                    Task { await store.storeKit.purchase(product) }
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading) {
                                            Text(product.displayName)
                                                .font(.system(size: 15, weight: .bold))
                                            Text(product.description)
                                                .font(.system(size: 12))
                                                .opacity(0.8)
                                        }
                                        Spacer()
                                        Text(product.displayPrice)
                                            .font(.system(size: 16, weight: .bold, design: .monospaced))
                                    }
                                    .padding(16)
                                    .foregroundStyle(OLEDTheme.pitchBlack)
                                    .background(store.accentColor)
                                    .clipShape(RoundedRectangle(cornerRadius: 14))
                                }
                            }
                        } else {
                            VStack(spacing: 10) {
                                Button {
                                    store.storeKit.unlockPreviewPro()
                                    dismiss()
                                } label: {
                                    Text("Start 7-Day Free Trial · $9.99/mo")
                                        .font(.system(size: 16, weight: .bold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 15)
                                        .foregroundStyle(OLEDTheme.pitchBlack)
                                        .background(store.accentColor)
                                        .clipShape(RoundedRectangle(cornerRadius: 14))
                                }
                                Text("Annual $79.99/yr (Save 33%) · Local LAN stays free forever")
                                    .font(.system(size: 12))
                                    .foregroundStyle(OLEDTheme.textMuted)
                            }
                        }

                        Button("Restore Purchases") {
                            Task { await store.storeKit.restorePurchases() }
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(OLEDTheme.textSecondary)
                    }
                    .padding(20)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { dismiss() }
                        .foregroundStyle(OLEDTheme.textPrimary)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
