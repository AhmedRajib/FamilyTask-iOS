import Combine
import Foundation
import StoreKit

/// The three "buy the developer a coffee" tips. One-off (consumable) purchases: they unlock
/// nothing, so the server never sees them and they can be bought again any time.
enum Tip: String, CaseIterable, Identifiable {
    case coffee, cake, gift

    var id: Self { self }

    /// Must match the consumables in App Store Connect (and FamilyTasks.storekit for testing).
    var productID: String { "com.ahmed.rajib.familytasks.tip.\(rawValue)" }

    var emoji: String {
        switch self {
        case .coffee: "☕"
        case .cake: "🍰"
        case .gift: "🎁"
        }
    }

    var title: String {
        switch self {
        case .coffee: "A coffee"
        case .cake: "Coffee and cake"
        case .gift: "A big thank-you"
        }
    }

    /// Shown only when the App Store can't be reached. Real prices always come from Apple.
    var fallbackPrice: Decimal {
        switch self {
        case .coffee: Decimal(string: "1.99")!
        case .cake: Decimal(string: "4.99")!
        case .gift: Decimal(string: "9.99")!
        }
    }
}

/// StoreKit 2 for the tip jar. Separate from PremiumStore so tips never touch Premium.
@MainActor
final class TipJar: ObservableObject {
    static let shared = TipJar()

    @Published private(set) var products: [String: Product] = [:]
    @Published private(set) var buying: Tip?
    @Published var errorMessage: String?

    private var didLoad = false

    func load() async {
        guard !didLoad else { return }
        do {
            let loaded = try await Product.products(for: Tip.allCases.map(\.productID))
            products = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
            didLoad = !loaded.isEmpty
        } catch {
            print("Famtas: couldn't load tips – \(error)")
        }
    }

    func price(_ tip: Tip) -> String {
        products[tip.productID]?.displayPrice ?? tip.fallbackPrice.formatted(.currency(code: "USD"))
    }

    /// True when the tip went through.
    func buy(_ tip: Tip) async -> Bool {
        guard let product = products[tip.productID] else {
            errorMessage = PremiumStore.shared.storeUnavailableMessage
            return false
        }
        buying = tip
        errorMessage = nil
        defer { buying = nil }
        do {
            switch try await product.purchase() {
            case .success(let result):
                guard case .verified(let transaction) = result else {
                    errorMessage = "The App Store couldn't confirm this tip."
                    return false
                }
                // Consumable: finish it so it can be bought again.
                await transaction.finish()
                return true
            case .pending:
                errorMessage = "Waiting for approval. Thank you!"
                return false
            case .userCancelled:
                return false
            @unknown default:
                return false
            }
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}
