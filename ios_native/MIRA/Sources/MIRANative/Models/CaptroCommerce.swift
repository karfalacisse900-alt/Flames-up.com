import Foundation

public struct CaptroCommerceDetails: Codable, Hashable, Identifiable {
  public let id: String
  public let postId: String?
  public let contentType: String
  public let fulfillmentType: String
  public let paymentModel: String
  public let commerceClass: String
  public let title: String
  public let description: String
  public let locationName: String?
  public let address: String?
  public let city: String?
  public let startsAt: String?
  public let endsAt: String?
  public let timeZone: String?
  public let capacity: Int?
  public let joinedCount: Int
  public let remaining: Int?
  public let expiresAt: String?
  public let refundPolicy: String
  public let approvalRequired: Bool
  public let passRequired: Bool
  public let status: String
  public let audience: String
  public let publicData: CaptroCommercePublicData?
  public let prices: [CaptroCommercePrice]
  public let lowestPrice: CaptroCommercePrice?
  public let viewerStatus: String?
  public let viewerPurchaseId: String?
  public let viewerEntitlementId: String?
  public let viewerDestinationId: String?
  public let serviceFeeBasisPoints: Int?
  public let serviceFeeFixedAmount: Int?
  public let serviceFeeMinimumAmount: Int?
  public var serviceFeeBuyerPays: Bool? = nil

  public var resolvedLowestPrice: CaptroCommercePrice? {
    if let lowestPrice, lowestPrice.active { return lowestPrice }
    let activePrices = prices.filter(\.active)
    guard let first = activePrices.first,
      activePrices.allSatisfy({
        $0.currency.caseInsensitiveCompare(first.currency) == .orderedSame
          && $0.billingPeriod == first.billingPeriod
      }) else { return nil }
    return activePrices.min { $0.unitAmount < $1.unitAmount }
  }

  public var isPaid: Bool { paymentModel == "paid" || (resolvedLowestPrice?.unitAmount ?? 0) > 0 }
  public var collectionTime: String? {
    guard isPaid, commerceClass == "outside_app",
          let time = publicData?.organizerCollectionTime?.trimmingCharacters(in: .whitespacesAndNewlines),
          !time.isEmpty else { return nil }
    return time
  }
  public var listingPrice: String? {
    guard let price = resolvedLowestPrice, let terms = price.stampPrice else { return nil }
    guard collectionTime != nil, price.unitAmount > 0 else { return terms }
    let amount = ["once", "one_time", "one-time"].contains(price.billingPeriod) ? price.money : terms
    return (prices.filter(\.active).count > 1 ? "From " : "") + amount + " · Pay in person"
  }
  public func paymentNotice(organizer: String) -> String {
    if let time = collectionTime {
      return "\(organizer) collects payment in person: \(time). Online payments coming soon."
    }
    return "Online payments aren’t available yet."
  }
  public var isActiveForViewer: Bool { ["active", "confirmed", "used"].contains(viewerStatus ?? "") }
  public var requiresPaymentContinuation: Bool { viewerStatus == "payment_pending" }
  public var needsApproval: Bool { viewerStatus == "approval_pending" }

  public var displayLocation: String? {
    let value = [locationName, city]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
      .reduce(into: [String]()) { values, item in
        if !values.contains(where: { $0.caseInsensitiveCompare(item) == .orderedSame }) { values.append(item) }
      }
      .joined(separator: " · ")
    return value.isEmpty ? nil : value
  }

  public var scheduleLabel: String? {
    guard let start = Self.date(startsAt) else { return nil }
    let date = DateFormatter()
    date.locale = .autoupdatingCurrent
    date.timeZone = timeZone.flatMap(TimeZone.init(identifier:)) ?? .autoupdatingCurrent
    date.setLocalizedDateFormatFromTemplate("EEE MMM d")
    let time = DateFormatter()
    time.locale = .autoupdatingCurrent
    time.timeZone = date.timeZone
    time.setLocalizedDateFormatFromTemplate("jmm")
    if let end = Self.date(endsAt) {
      return "\(date.string(from: start)) · \(time.string(from: start))–\(time.string(from: end))"
    }
    return "\(date.string(from: start)) · \(time.string(from: start))"
  }

  public var compactAvailabilityLabel: String? {
    if let remaining { return remaining == 0 ? "SOLD OUT" : "\(remaining) LEFT" }
    if capacity != nil { return "\(joinedCount) JOINED" }
    return joinedCount > 0 ? "\(joinedCount) JOINED" : nil
  }

  // Cached data can outlive an event. Never infer an end from a start-only date.
  public var unavailablePurchaseTitle: String? {
    if ["cancelled", "canceled"].contains(status) { return "CANCELLED" }
    if status == "ended" || (["event", "meetup", "party"].contains(contentType)
        && Self.date(endsAt).map({ $0 <= Date() }) == true) { return "EVENT ENDED" }
    if status == "expired" || Self.date(expiresAt).map({ $0 <= Date() }) == true { return "EXPIRED" }
    if !["active", "sold_out"].contains(status) { return "UNAVAILABLE" }
    return nil
  }

  public var primaryActionTitle: String {
    if isActiveForViewer {
      switch fulfillmentType {
      case "ticket": return "VIEW TICKET"
      case "redemption": return "VIEW DEAL"
      case "membership", "group_access": return "MEMBERSHIP ACTIVE"
      case "attendance": return "GOING"
      case "reservation": return "BOOKING CONFIRMED"
      default: return "ORDER PLACED"
      }
    }
    if let unavailablePurchaseTitle { return unavailablePurchaseTitle }
    if needsApproval { return "REQUEST PENDING" }
    if isPaid || requiresPaymentContinuation { return "View details" }
    let verb: String
    switch contentType {
    case "offer": verb = "ORDER"
    case "deal": verb = "GET DEAL"
    case "club": verb = "JOIN CLUB"
    case "group": verb = "JOIN"
    case "meetup": verb = "JOIN"
    case "booking", "reservation": verb = "BOOK"
    default: verb = "GET TICKET"
    }
    guard let lowestPrice = resolvedLowestPrice, lowestPrice.unitAmount > 0 else { return verb }
    return "\(verb) — \(lowestPrice.money)"
  }

  private static func date(_ value: String?) -> Date? {
    guard let value else { return nil }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
  }
}

public struct CaptroCommercePrice: Codable, Hashable, Identifiable {
  public let id: String
  public let label: String
  public let unitAmount: Int
  public let currency: String
  public let billingPeriod: String
  public let capacity: Int?
  public let remaining: Int?
  public let active: Bool
  public let creatorAmount: Int?
  public let serviceFeeAmount: Int?
  public let taxAmount: Int?
  public let buyerTotal: Int?

  public var money: String { CaptroMoney.format(minorUnits: unitAmount, currency: currency) }
}

public struct CaptroCommercePublicData: Codable, Hashable {
  public let ageRequirement: String?
  public let originalPrice: String?
  public let redemptionRules: String?
  public let fulfillmentMethods: [String]?
  public let benefits: [String]?
  public let rules: [String]?
  public let availability: String?
  public var organizerCollectionTime: String? = nil
  public let durationMinutes: Int?
}

enum CaptroMoney {
  private struct Rule: Decodable { let exponent: Int; let minimum: Int; let maximum: Int }
  private struct Contract: Decodable { let version: Int; let currencies: [String: Rule] }
  private static let contract: Contract? = {
    guard let url = Bundle.module.url(forResource: "CaptroCurrencyContract", withExtension: "json"),
          let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(Contract.self, from: data)
  }()
  static var supportedCurrencies: [String] { (contract?.currencies.keys.map { $0 } ?? []).sorted() }
  // Formatting historical amounts is not permission to create new paid prices.
  static let creationCurrencies = ["USD"]
  static var defaultCurrency: String {
    "USD"
  }
  static func parse(_ value: String, currency: String, locale: Locale = .current, paid: Bool = true) -> Int? {
    guard let rule = contract?.currencies[currency.uppercased()] else { return nil }
    let parts = value.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: locale.decimalSeparator ?? ".")
    guard parts.count <= 2 else { return nil }
    let groups = parts[0].components(separatedBy: locale.groupingSeparator ?? ",")
    if groups.count > 1 {
      guard (1...3).contains(groups[0].count), groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
    }
    let whole = groups.joined()
    let fraction = parts.count == 2 ? parts[1] : ""
    let digits = CharacterSet(charactersIn: "0123456789")
    guard !whole.isEmpty, whole.unicodeScalars.allSatisfy(digits.contains),
          fraction.unicodeScalars.allSatisfy(digits.contains), fraction.count <= rule.exponent,
          parts.count == 1 || !fraction.isEmpty,
          let units = Int(whole + fraction + String(repeating: "0", count: rule.exponent - fraction.count)),
          units >= (paid ? rule.minimum : 0), units <= rule.maximum else { return nil }
    return units
  }
  static func decimalText(minorUnits: Int, currency: String) -> String? {
    guard let rule = contract?.currencies[currency.uppercased()], minorUnits >= 0 else { return nil }
    let scale = (0..<rule.exponent).reduce(1) { result, _ in result * 10 }
    guard rule.exponent > 0 else { return String(minorUnits) }
    let fraction = String(minorUnits % scale)
    return "\(minorUnits / scale)." + String(repeating: "0", count: rule.exponent - fraction.count) + fraction
  }
  static func format(minorUnits: Int, currency: String, fixedPrecision: Bool = false) -> String {
    let code = currency.uppercased()
    guard let rule = contract?.currencies[code] else { return "\(code) \(minorUnits) provider units" }
    let scale = (0..<rule.exponent).reduce(1) { result, _ in result * 10 }
    let formatter = NumberFormatter()
    formatter.numberStyle = .currency
    formatter.currencyCode = code
    formatter.minimumFractionDigits = fixedPrecision || minorUnits % scale != 0 ? rule.exponent : 0
    formatter.maximumFractionDigits = rule.exponent
    let value = NSDecimalNumber(decimal: Decimal(minorUnits) / Decimal(scale))
    return formatter.string(from: value) ?? "\(code) \(value.stringValue)"
  }
}

public struct CaptroCommerceInput: Encodable {
  public let moneyContractVersion = 1
  public let enabled: Bool
  public let contentType: String
  public let paymentModel: String
  public let commerceClass: String
  public let title: String
  public let description: String
  public let locationName: String?
  public let address: String?
  public let city: String?
  public let startsAt: String?
  public let endsAt: String?
  public let timezone: String?
  public let capacity: Int?
  public let expiresAt: String?
  public let refundPolicy: String
  public let audience: String
  public let approvalRequired: Bool
  public let passRequired: Bool
  public let currency: String
  public let prices: [CaptroCommercePriceInput]
  public let publicData: CaptroCommercePublicDataInput
}

public struct CaptroCommercePriceInput: Encodable {
  public let label: String
  public let unitAmount: Int
  public let capacity: Int?
}

public struct CaptroCommercePublicDataInput: Encodable {
  public let ageRequirement: String?
  public let originalPrice: String?
  public let redemptionRules: String?
  public let fulfillmentMethods: [String]
  public let benefits: [String]
  public let rules: [String]
  public let availability: String?
  public var organizerCollectionTime: String? = nil
  public let durationMinutes: Int?
}

struct CaptroCommercePriceDraft: Identifiable, Codable, Hashable {
  var id = UUID()
  var label = "General"
  var price = ""
  var capacity = ""
}

struct CaptroCommerceDraft: Codable, Hashable {
  var enabled = false
  var isPaid = false
  var isUsedOutsideApp = true
  var approvalRequired = false
  var passRequired = false
  var capacity = ""
  var hasExpiration = false
  var expiresAt = Date().addingTimeInterval(60 * 60 * 24 * 30)
  var refundPolicy = ""
  var audience = "anyone"
  var currency = CaptroMoney.defaultCurrency
  var prices = [CaptroCommercePriceDraft()]
  var ageRequirement = ""
  var originalPrice = ""
  var redemptionRules = ""
  var benefits = ""
  var rules = ""
  var availability = ""
  var organizerCollectionTime: String?
  var durationMinutes = ""
  var allowsPickup = false
  var allowsDelivery = false

  mutating func configureDefaults(for kind: CaptroStampKind) {
    guard enabled else { return }
    if [.event, .party, .ticket].contains(kind) { passRequired = true }
    if kind == .deal { passRequired = true }
  }

  var validationError: String? {
    guard CaptroMoney.supportedCurrencies.contains(currency) else { return "Choose a supported currency before publishing. Your saved price has not been changed." }
    if let capacityValue = positiveInt(capacity), capacityValue < 1 { return "Capacity must be at least 1." }
    if !capacity.trimmingCharacters(in: .whitespaces).isEmpty && positiveInt(capacity) == nil { return "Enter a valid capacity." }
    if isPaid {
      guard currency == "USD" else { return "Paid checkout currently supports USD only. Your saved price has not been changed." }
      for tier in prices {
        guard minorUnits(tier.price) != nil else { return "Enter a supported price and currency for every tier, without extra decimal places." }
        if !tier.capacity.trimmingCharacters(in: .whitespaces).isEmpty && positiveInt(tier.capacity) == nil {
          return "Enter a valid quantity for every tier."
        }
      }
    }
    return nil
  }

  func input(
    kind: CaptroStampKind,
    title: String,
    description: String,
    event: CaptroEventInput?,
    locationName: String?,
    address: String?,
    city fallbackCity: String?
  ) -> CaptroCommerceInput? {
    guard enabled, validationError == nil, CaptroMoney.supportedCurrencies.contains(currency),
          let contentType = kind.commerceContentType else { return nil }
    let formatter = ISO8601DateFormatter()
    let priceInputs = (isPaid ? prices : [CaptroCommercePriceDraft(label: "General", price: "0")]).map {
      CaptroCommercePriceInput(
        label: clean($0.label) ?? "General",
        unitAmount: isPaid ? (minorUnits($0.price) ?? 0) : 0,
        capacity: positiveInt($0.capacity)
      )
    }
    return CaptroCommerceInput(
      enabled: true,
      contentType: contentType,
      paymentModel: isPaid ? "paid" : "free",
      commerceClass: isUsedOutsideApp ? "outside_app" : "digital",
      title: clean(title) ?? kind.displayName,
      description: description.trimmingCharacters(in: .whitespacesAndNewlines),
      locationName: clean(event?.venueName ?? locationName),
      address: clean(event?.address ?? address),
      city: clean(event?.city ?? fallbackCity),
      startsAt: event?.startsAt,
      endsAt: event?.endsAt,
      timezone: event?.timeZone,
      capacity: positiveInt(capacity),
      expiresAt: hasExpiration ? formatter.string(from: expiresAt) : nil,
      refundPolicy: refundPolicy.trimmingCharacters(in: .whitespacesAndNewlines),
      audience: audience,
      approvalRequired: approvalRequired,
      passRequired: passRequired,
      currency: currency,
      prices: priceInputs,
      publicData: CaptroCommercePublicDataInput(
        ageRequirement: clean(ageRequirement),
        originalPrice: clean(originalPrice),
        redemptionRules: clean(redemptionRules),
        fulfillmentMethods: [allowsPickup ? "pickup" : nil, allowsDelivery ? "delivery" : nil].compactMap { $0 },
        benefits: lines(benefits),
        rules: lines(rules),
        availability: clean(availability),
        organizerCollectionTime: isPaid && isUsedOutsideApp ? clean(organizerCollectionTime) : nil,
        durationMinutes: positiveInt(durationMinutes)
      )
    )
  }

  private func clean(_ value: String?) -> String? {
    let result = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return result.isEmpty ? nil : result
  }

  private func lines(_ value: String) -> [String] {
    value.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }

  private func positiveInt(_ value: String) -> Int? {
    let clean = value.trimmingCharacters(in: .whitespaces)
    guard !clean.isEmpty, let result = Int(clean), result > 0 else { return nil }
    return result
  }

  private func minorUnits(_ value: String) -> Int? {
    CaptroMoney.parse(value, currency: currency)
  }
}

public struct CaptroCommercePurchase: Decodable, Hashable, Identifiable {
  public let id: String
  public let postId: String
  public let purchasableId: String
  public let contentType: String
  public let fulfillmentType: String
  public let itemTitle: String
  public let priceLabel: String
  public let quantity: Int
  public let unitAmount: Int
  public let itemAmount: Int?
  public let serviceFeeAmount: Int?
  public let creatorAmount: Int?
  public let platformFeeAmount: Int?
  public let processingAmount: Int?
  public let feeAmount: Int?
  public let taxAmount: Int?
  public let totalAmount: Int
  public let currency: String
  public let status: String
  public let purchasedAt: String?
  public var receiptPaymentMethod: CaptroReceiptPaymentMethod? = nil
  public let entitlement: CaptroEntitlementSummary?

  public var totalLabel: String { CaptroMoney.format(minorUnits: totalAmount, currency: currency) }
  public var recoveryMessage: String? {
    status == "payment_received_under_review"
      ? "Payment received. Access is under review. Do not pay again. Captro support will arrange fulfillment or a refund."
      : nil
  }
}

public struct CaptroReceiptPaymentMethod: Decodable, Hashable {
  public let brand: String
  public let last4: String
  public let wallet: String?
}

public struct CaptroEntitlementSummary: Decodable, Hashable, Identifiable {
  public let id: String
  public let kind: String
  public let status: String
  public let startsAt: String?
  public let endsAt: String?
  public let destinationId: String?
  public let hasPass: Bool?
}

public struct CaptroCommerceActionResponse: Decodable {
  public let purchase: CaptroCommercePurchase
  public let checkoutUrl: String?
  public let paymentSheet: CaptroPaymentConfiguration?
}

public struct CaptroPaymentConfiguration: Decodable, Identifiable {
  public var id: String { purchaseId }
  public let purchaseId: String
  public let publishableKey: String
  public let paymentIntentClientSecret: String
  public let customerId: String?
  public let customerSessionClientSecret: String?
  public let mode: String
  public let merchantDisplayName: String
  public let returnURL: String
  public let applePayMerchantId: String?
  public let merchantCountryCode: String
}

public struct CaptroSavedPaymentMethod: Decodable, Hashable, Identifiable {
  public let id: String
  public let brand: String
  public let last4: String
  public let expirationMonth: Int
  public let expirationYear: Int
  public let funding: String
  public let billingName: String?
}

public struct CaptroPaymentMethodsResponse: Decodable {
  public let configured: Bool
  public let mode: String
  public let methods: [CaptroSavedPaymentMethod]
}

public struct CaptroPaymentMethodSession: Decodable {
  public let publishableKey: String
  public let mode: String
  public let customerId: String
  public let customerSessionClientSecret: String
  public let merchantDisplayName: String
  public let returnURL: String
}

public struct CaptroPaymentMethodSetup: Decodable {
  public let setupIntentClientSecret: String
  public let mode: String
}

public struct CaptroCommercePostResponse: Decodable {
  public let commerce: CaptroCommerceDetails
}

public struct CaptroCommercePassResponse: Decodable {
  public let purchase: CaptroCommercePurchase
  public let pass: CaptroCommercePass?
}

public struct CaptroCommercePass: Decodable, Hashable, Identifiable {
  public let id: String
  public let kind: String
  public let code: String
  public let tier: String?
  public let status: String
  public let token: String
  public let usedAt: String?
}

public struct CaptroCommerceDashboard: Decodable {
  public let myStuff: [CaptroCommercePurchase]
  public let created: [CaptroCreatedCommerce]
  public let pendingRequests: [CaptroCommercePurchase]
}

public struct CaptroCreatedCommerce: Decodable, Identifiable {
  public var id: String { commerce.id }
  public let commerce: CaptroCommerceDetails
  public let sold: Int
  public let grossAmount: Int
  public let creatorEarningsAmount: Int?
  public let availableEarningsAmount: Int?
  public let currency: String
  public let pendingApprovals: Int
  public let checkedIn: Int?
  public let redeemed: Int?
  public let paidMembers: Int?
}

private struct CaptroCommercePurchaseRequest: Encodable {
  let postId: String
  let purchasableId: String
  let priceId: String
  let quantity: Int
  let idempotencyKey: String
  let selection: CaptroCommerceSelection
  let paymentInterface: String?
}

public struct CaptroCommerceSelection: Encodable, Hashable {
  public var fulfillmentMethod: String?
  public var startsAt: String?
  public var endsAt: String?
  public var option: String?

  public init(fulfillmentMethod: String? = nil, startsAt: String? = nil, endsAt: String? = nil, option: String? = nil) {
    self.fulfillmentMethod = fulfillmentMethod
    self.startsAt = startsAt
    self.endsAt = endsAt
    self.option = option
  }
}

public struct CaptroCommercePassValidation: Decodable {
  public let status: String
  public let kind: String
  public let title: String
  public let quantity: Int
}

public struct CaptroCommerceConsumeResponse: Decodable {
  public let status: String
}

public struct CaptroPayoutAccount: Decodable, Hashable {
  public let stripeConfigured: Bool
  public let status: String
  public let ready: Bool
  public let detailsSubmitted: Bool
  public let chargesEnabled: Bool
  public let payoutsEnabled: Bool
  public let payoutCard: CaptroPayoutCard?
  public let identityRequired: Bool?
  public let identityStatus: String?
  public let identityFailureCode: String?
  public let identityRequirementsComplete: Bool?
  public let payoutSchedule: String?
  public let requirementsCount: Int
}

public extension CaptroPayoutAccount {
  var needsIdentityVerification: Bool {
    payoutCard != nil && identityRequirementsComplete != true && requirementsCount > 0
  }

  var payoutCardActionTitle: String {
    if ready { return "Manage Payout Card" }
    if payoutCard == nil { return "Add Debit Card" }
    if needsIdentityVerification { return "Verify Identity" }
    return "Continue Payout Card Setup"
  }

  var sellerIdentityPending: Bool {
    identityRequired == true && identityStatus != "verified"
  }

  var payoutCardStatusTitle: String {
    if ready { return "Payout card ready" }
    if payoutCard == nil { return "No payout debit card" }
    if needsIdentityVerification { return "Identity verification required" }
    return "Payout card is being reviewed"
  }

  var payoutCardGuidance: String {
    if ready {
      return "Captro sends eligible earnings to this debit card."
    }
    if payoutCard == nil {
      return "Add an eligible debit card securely to receive payouts."
    }
    if needsIdentityVerification {
      return "Stripe requires a one-time identity check before Captro can send real-money payouts."
    }
    return "Your card was added. Captro is checking whether it can receive payouts."
  }
}

public struct CaptroPayoutCard: Decodable, Hashable {
  public let id: String
  public let brand: String
  public let last4: String
  public let expirationMonth: Int
  public let expirationYear: Int
  public let instantPayoutEligible: Bool
}

public struct CaptroPayoutAccountResponse: Decodable {
  public let account: CaptroPayoutAccount
}

public struct CaptroPayoutAccountSession: Decodable {
  public let account: CaptroPayoutAccount
  public let publishableKey: String
  public let mode: String
  public let accountSessionClientSecret: String
  public let expiresAt: String?
}

public struct CaptroSellerIdentityStatus: Decodable {
  public let required: Bool
  public let status: String
  public let failureCode: String?
}

public struct CaptroSellerIdentitySession: Decodable {
  public let status: String
  public let verificationSessionId: String?
  public let clientSecret: String?
  public let ephemeralKeySecret: String?
}

public struct CaptroEarningsBalance: Decodable, Hashable {
  public let status: String
  public let currency: String
  public let available: Int?
  public let pending: Int?
  public let instantAvailable: Int?
  public var clearing: Int? = nil
  public var paidOut: Int? = nil
  public var payoutBalanceStatus: String? = nil
}

public struct CaptroPayoutQuote: Decodable, Identifiable {
  public let id: String
  public let amount: Int
  public let fee: Int
  public let netAmount: Int
  public let currency: String
  public let card: CaptroPayoutCard
  public let expiresAt: String
}

public struct CaptroPayoutResult: Decodable { public let payout: CaptroPayout }

public struct CaptroCreatorEarning: Decodable, Hashable, Identifiable {
  public let id: String
  public let purchaseId: String
  public let postId: String
  public let contentType: String
  public let title: String
  public let priceLabel: String?
  public let buyerHandle: String?
  public let currency: String
  public let itemAmount: Int
  public let creatorAmount: Int
  public let platformFee: Int
  public let processingAmount: Int
  public let actualProcessingFees: Int?
  public let taxAmount: Int
  public let buyerTotal: Int
  public let refundedAmount: Int
  public let disputedAmount: Int?
  public let status: String
  public let createdAt: String?
  public let availableAt: String?
  public let purchasedAt: String?

  public let financeStatus: String?
  public var financeStatusLabel: String {
    if ["refunded", "reversed"].contains(status) { return "Refunded" }
    switch financeStatus ?? status {
    case "paid", "paid_out": return "Paid out"
    case "available", "transferred": return "Available"
    case "refunded", "reversed": return "Refunded" // Transaction exception, not a money pool.
    default: return "Pending"
    }
  }
  public var netCreatorAmount: Int { max(0, creatorAmount - refundedAmount - (status == "reversed" ? disputedAmount ?? 0 : 0)) }
}

public struct CaptroEarningsResponse: Decodable {
  public let account: CaptroPayoutAccount
  public let balance: CaptroEarningsBalance
  public let recent: [CaptroCreatorEarning]
}

public struct CaptroPayout: Decodable, Hashable, Identifiable {
  public let id: String
  public let amount: Int
  public let currency: String
  public let status: String
  public let arrivalAt: String?
  public let paidAt: String?
  public let failureMessage: String?
  public let createdAt: String?
  public let card: CaptroPayoutCard?
  public let fee: Int?
  public let netAmount: Int?
  public let failedAt: String?
}

public struct CaptroPayoutsResponse: Decodable {
  public let account: CaptroPayoutAccount
  public let payouts: [CaptroPayout]
}

public struct CaptroEarningRefund: Decodable, Hashable, Identifiable {
  public let id: String
  public let amount: Int
  public let creatorReversalAmount: Int
  public let status: String
  public let createdAt: String?
}

public struct CaptroEarningDetailResponse: Decodable {
  public let earning: CaptroCreatorEarning
  public let purchase: CaptroCommercePurchase
  public let purchaseReference: String
  public let refunds: [CaptroEarningRefund]
}

extension MIRAAPIClient {
  public func beginCommercePurchase(
    postId: String,
    commerce: CaptroCommerceDetails,
    priceId: String,
    quantity: Int = 1,
    selection: CaptroCommerceSelection = CaptroCommerceSelection(),
    idempotencyKey: String,
    useHostedCheckout: Bool = false
  ) async throws -> CaptroCommerceActionResponse {
    try await post(useHostedCheckout ? "/commerce/purchases" : "/payments/create", body: CaptroCommercePurchaseRequest(
      postId: postId,
      purchasableId: commerce.id,
      priceId: priceId,
      quantity: quantity,
      idempotencyKey: idempotencyKey,
      selection: selection,
      paymentInterface: useHostedCheckout ? "checkout" : "native"
    ))
  }

  public func continueCommerceCheckout(purchaseId: String) async throws -> CaptroCommerceActionResponse {
    try await post("/commerce/purchases/\(purchaseId)/checkout", body: EmptyBody())
  }

  public func loadCommerce(postId: String) async throws -> CaptroCommercePostResponse {
    try await get("/commerce/posts/\(postId)")
  }

  public func loadCommercePass(entitlementId: String) async throws -> CaptroCommercePassResponse {
    try await get("/commerce/entitlements/\(entitlementId)/pass")
  }

  public func loadCommerceDashboard() async throws -> CaptroCommerceDashboard {
    try await get("/commerce/me")
  }

  public func loadPayoutAccount() async throws -> CaptroPayoutAccountResponse {
    try await get("/commerce/payout-account")
  }

  public func loadPaymentMethods() async throws -> CaptroPaymentMethodsResponse {
    try await get("/commerce/payment-methods")
  }

  public func createPaymentMethodSession() async throws -> CaptroPaymentMethodSession {
    try await post("/commerce/payment-methods/session", body: EmptyBody())
  }

  public func createPaymentMethodSetup(requestId: String) async throws -> CaptroPaymentMethodSetup {
    struct Input: Encodable { let requestId: String }
    return try await post("/commerce/payment-methods/setup-intent", body: Input(requestId: requestId))
  }

  public func createPayoutAccountSession() async throws -> CaptroPayoutAccountSession {
    try await post("/commerce/payout-account/session", body: EmptyBody())
  }

  public func loadSellerIdentity() async throws -> CaptroSellerIdentityStatus {
    try await get("/commerce/seller-identity")
  }

  public func createSellerIdentitySession() async throws -> CaptroSellerIdentitySession {
    try await post("/commerce/seller-identity/session", body: EmptyBody())
  }

  public func loadCreatorEarnings() async throws -> CaptroEarningsResponse {
    try await get("/commerce/earnings")
  }

  public func loadCreatorEarning(id: String) async throws -> CaptroEarningDetailResponse {
    try await get("/commerce/earnings/\(id)")
  }

  public func loadCreatorPayouts() async throws -> CaptroPayoutsResponse {
    try await get("/commerce/payouts")
  }

  public func quotePayout(amount: Int, requestId: String) async throws -> CaptroPayoutQuote {
    struct Input: Encodable { let amount: Int; let requestId: String }
    return try await post("/creator/payouts/quote", body: Input(amount: amount, requestId: requestId))
  }

  public func withdraw(quoteId: String) async throws -> CaptroPayoutResult {
    struct Input: Encodable { let quoteId: String }
    return try await post("/creator/payouts", body: Input(quoteId: quoteId))
  }

  public func decideCommercePurchase(purchaseId: String, approved: Bool) async throws -> CaptroCommerceActionResponse {
    try await post("/commerce/purchases/\(purchaseId)/decision", body: CaptroCommerceDecisionRequest(approved: approved))
  }

  public func validateCommercePass(token: String) async throws -> CaptroCommercePassValidation {
    try await post("/commerce/passes/validate", body: CaptroCommerceConsumeRequest(token: token))
  }

  public func consumeCommercePass(token: String) async throws -> CaptroCommerceConsumeResponse {
    try await post("/commerce/passes/consume", body: CaptroCommerceConsumeRequest(token: token))
  }
}

private struct CaptroCommerceDecisionRequest: Encodable {
  let approved: Bool
}

private struct CaptroCommerceConsumeRequest: Encodable {
  let token: String
}
