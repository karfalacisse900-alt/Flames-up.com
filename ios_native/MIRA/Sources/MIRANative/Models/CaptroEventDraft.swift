import Foundation

extension Notification.Name {
  static let captroPostDetailsUpdated = Notification.Name("captro.post.detailsUpdated")
  static let captroPostSubmissionCompleted = Notification.Name("captro.post.submissionCompleted")
  static let captroCurrentProfileUpdated = Notification.Name("captro.profile.currentUserUpdated")
}

// Creator-entered public event facts, never an issued ticket or an attendance count.
public struct CaptroEventInput: Codable, Hashable {
  public var startsAt: String?
  public var endsAt: String?
  public var timeZone: String
  public var venueName: String?
  public var address: String?
  public var city: String?
  public var price: String?
  public var currency: String?
  public var attendanceEnabled: Bool
}

struct CaptroEventDraft: Codable, Hashable {
  var hasSchedule = false
  var startsAt = Date()
  var endsAt = Date().addingTimeInterval(3600)
  var hasEndTime = false
  var timeZone = TimeZone.current.identifier
  var venueName = ""
  var address = ""
  var city = ""
  var hasPrice = false
  var price = ""
  var currency = CaptroMoney.defaultCurrency
  var attendanceEnabled = true

  init(event: CaptroEventDetails? = nil) {
    guard let event else { return }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    func parse(_ value: String?) -> Date? {
      guard let value else { return nil }
      return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
    if let start = parse(event.startsAt) { startsAt = start; hasSchedule = true }
    if let end = parse(event.endsAt) { endsAt = end; hasEndTime = true }
    else { endsAt = startsAt.addingTimeInterval(3600) }
    timeZone = event.timeZone ?? TimeZone.current.identifier
    venueName = event.venueName ?? ""
    address = event.address ?? ""
    city = event.city ?? ""
    hasPrice = event.price != nil
    price = event.price ?? ""
    currency = event.currency ?? currency
    attendanceEnabled = event.attendanceEnabled ?? true
  }

  // A place name or a locality alone is not a street address.
  static func hasStreet(_ address: String, city: String?) -> Bool {
    let parts = address.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    guard let street = parts.first,
          street.range(of: #"^\d+[a-zA-Z]?(?:[-/]\d+)?\s+.*\p{L}"#, options: .regularExpression) != nil
    else { return false }
    let locality = city?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return [locality, parts.dropFirst().first ?? ""].contains { value in
      value.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count >= 2
    }
  }

  var meetupValidationError: String? {
    guard hasSchedule && hasEndTime else { return "Choose a start and end time." }
    guard endsAt > Date() else { return "Choose a future end time." }
    if let validationError { return validationError }
    guard Self.hasStreet(address, city: city) else { return "Add a street number, street and city." }
    return nil
  }

  var validationError: String? {
    if hasSchedule && hasEndTime && endsAt <= startsAt { return "End time must be after the start time." }
    if hasPrice && !normalizedPrice.isEmpty {
      guard CaptroMoney.parse(normalizedPrice, currency: currency, locale: Locale(identifier: "en_US_POSIX"), paid: false) != nil else {
        return "Choose a supported currency and price without extra decimal places. Your saved price has not been changed."
      }
    } else if hasPrice { return "Enter a price, or 0 for free entry." }
    return nil
  }

  private var normalizedPrice: String {
    // Keep comma-decimal event drafts compatible without treating JPY grouping as a fraction.
    let value = price.trimmingCharacters(in: .whitespaces)
    if let units = CaptroMoney.parse(value, currency: currency, paid: false) {
      return CaptroMoney.decimalText(minorUnits: units, currency: currency) ?? value
    }
    let canonical = value.replacingOccurrences(of: ",", with: ".")
    if currency == "USD", let units = CaptroMoney.parse(canonical, currency: currency, locale: Locale(identifier: "en_US_POSIX"), paid: false) {
      return CaptroMoney.decimalText(minorUnits: units, currency: currency) ?? value
    }
    return value
  }

  var input: CaptroEventInput {
    let formatter = ISO8601DateFormatter()
    func clean(_ value: String) -> String? {
      let result = value.trimmingCharacters(in: .whitespacesAndNewlines)
      return result.isEmpty ? nil : result
    }
    return CaptroEventInput(
      startsAt: hasSchedule ? formatter.string(from: startsAt) : nil,
      endsAt: hasSchedule && hasEndTime ? formatter.string(from: endsAt) : nil,
      timeZone: timeZone, venueName: clean(venueName), address: clean(address), city: clean(city),
      price: hasPrice ? normalizedPrice : nil, currency: hasPrice ? currency : nil,
      attendanceEnabled: attendanceEnabled
    )
  }
}
