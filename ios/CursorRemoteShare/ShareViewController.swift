import UIKit
import Social
import UniformTypeIdentifiers

final class ShareViewController: SLComposeServiceViewController {
    override func isContentValid() -> Bool {
        true
    }

    override func didSelectPost() {
        let defaults = UserDefaults(suiteName: "group.com.cursorremote.shared") ?? .standard
        var parts: [String] = []
        if let typed = contentText, !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(typed)
        }

        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            defaults.set(parts.joined(separator: "\n\n"), forKey: "cursor_remote_share_inbox_v1")
            extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
            return
        }

        let group = DispatchGroup()
        for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    group.enter()
                    provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { value, _ in
                        if let url = value as? URL { parts.append(url.absoluteString) }
                        group.leave()
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    group.enter()
                    provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { value, _ in
                        if let text = value as? String { parts.append(text) }
                        group.leave()
                    }
                }
            }
        }

        group.notify(queue: .main) {
            defaults.set(parts.joined(separator: "\n\n"), forKey: "cursor_remote_share_inbox_v1")
            self.extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
        }
    }

    override func configurationItems() -> [Any]! {
        []
    }
}
