import UIKit
import UniformTypeIdentifiers

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let appGroupID = "group.com.pocketide.shared"
    private let pendingShareKey = "pocketide.share.pendingPrompt.v1"

    private let titleLabel = UILabel()
    private let textView = UITextView()
    private let sendButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)

    private let canvasColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.106, green: 0.102, blue: 0.094, alpha: 1)
            : UIColor(red: 0.980, green: 0.976, blue: 0.961, alpha: 1)
    }
    private let cardColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.145, green: 0.141, blue: 0.129, alpha: 1)
            : UIColor.white
    }
    private let inkColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.957, green: 0.949, blue: 0.929, alpha: 1)
            : UIColor(red: 0.114, green: 0.110, blue: 0.102, alpha: 1)
    }
    private let terracottaColor = UIColor(red: 0.851, green: 0.467, blue: 0.341, alpha: 1)

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        extractSharedContent()
    }

    private func setupUI() {
        view.backgroundColor = canvasColor

        titleLabel.text = "Send to PocketIDE"
        if let descriptor = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .headline).withDesign(.serif) {
            titleLabel.font = UIFont(descriptor: descriptor, size: 17)
        } else {
            titleLabel.font = .systemFont(ofSize: 17, weight: .medium)
        }
        titleLabel.textColor = inkColor

        cancelButton.setTitle("Cancel", for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .regular)
        cancelButton.setTitleColor(.secondaryLabel, for: .normal)
        cancelButton.addTarget(self, action: #selector(handleCancel), for: .touchUpInside)

        sendButton.setTitle("Queue", for: .normal)
        sendButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        sendButton.setTitleColor(terracottaColor, for: .normal)
        sendButton.addTarget(self, action: #selector(handleSend), for: .touchUpInside)

        textView.backgroundColor = cardColor
        textView.textColor = inkColor
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.layer.cornerRadius = 16
        textView.layer.borderWidth = 0.75
        textView.layer.borderColor = UIColor.label.withAlphaComponent(0.1).cgColor
        textView.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 14, right: 12)

        let header = UIStackView(arrangedSubviews: [cancelButton, titleLabel, sendButton])
        header.axis = .horizontal
        header.distribution = .equalSpacing
        header.alignment = .center
        header.translatesAutoresizingMaskIntoConstraints = false

        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        view.addSubview(textView)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            textView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 16),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            textView.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
        ])
    }

    private func extractSharedContent() {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return }
        var collected: [String] = []
        let group = DispatchGroup()

        for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    group.enter()
                    provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { data, _ in
                        if let text = data as? String { collected.append(text) }
                        group.leave()
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    group.enter()
                    provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { data, _ in
                        if let url = data as? URL { collected.append(url.absoluteString) }
                        group.leave()
                    }
                }
            }
        }

        group.notify(queue: .main) {
            self.textView.text = collected.joined(separator: "\n\n")
        }
    }

    @objc private func handleCancel() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    @objc private func handleSend() {
        let trimmed = textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let defaults = UserDefaults(suiteName: appGroupID) ?? .standard
            defaults.set(trimmed, forKey: pendingShareKey)
        }
        extensionContext?.completeRequest(returningItems: nil)
    }
}
