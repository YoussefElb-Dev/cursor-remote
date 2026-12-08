import Foundation
import StoreKit

@MainActor
final class StoreManager: ObservableObject {
    static let monthlyId = "com.cursorremote.pro.monthly"
    static let annualId = "com.cursorremote.pro.annual"

    @Published var products: [Product] = []
    @Published var isProUnlocked: Bool = false
    @Published var isPurchasing: Bool = false
    @Published var statusMessage: String?

    private var updatesTask: Task<Void, Never>?

    init() {
        updatesTask = listenForTransactions()
        Task {
            await loadProducts()
            await refreshEntitlements()
        }
    }

    deinit {
        updatesTask?.cancel()
    }

    func loadProducts() async {
        do {
            let fetched = try await Product.products(for: [Self.monthlyId, Self.annualId])
            products = fetched.sorted { $0.price < $1.price }
        } catch {
            // App Store Connect products are unavailable in unsigned sideload builds; UI shows fallback tiers.
        }
    }

    func purchase(_ product: Product) async {
        isPurchasing = true
        statusMessage = nil
        defer { isPurchasing = false }
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                let transaction = try checkVerified(verification)
                await transaction.finish()
                await refreshEntitlements()
                statusMessage = "Cursor Remote Pro unlocked."
            case .userCancelled:
                statusMessage = "Purchase cancelled."
            case .pending:
                statusMessage = "Purchase pending approval."
            @unknown default:
                break
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func unlockPreviewPro() {
        isProUnlocked = true
        statusMessage = "Pro features enabled for local evaluation."
    }

    func restorePurchases() async {
        do {
            try await AppStore.sync()
            await refreshEntitlements()
            statusMessage = isProUnlocked ? "Purchases restored." : "No active Pro subscription found."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func refreshEntitlements() async {
        var unlocked = false
        for await result in Transaction.currentEntitlements {
            if let tx = try? checkVerified(result),
               (tx.productID == Self.monthlyId || tx.productID == Self.annualId) {
                unlocked = true
            }
        }
        isProUnlocked = unlocked
    }

    private func listenForTransactions() -> Task<Void, Never> {
        Task.detached { [weak self] in
            for await result in Transaction.updates {
                guard let self else { continue }
                if case .verified(let tx) = result {
                    await tx.finish()
                    await self.refreshEntitlements()
                }
            }
        }
    }

    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified:
            throw NSError(domain: "StoreManager", code: 1, userInfo: [NSLocalizedDescriptionKey: "Transaction verification failed"])
        case .verified(let safe):
            return safe
        }
    }
}
