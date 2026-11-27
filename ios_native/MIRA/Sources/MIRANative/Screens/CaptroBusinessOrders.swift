import SwiftUI

struct CaptroBusinessBagView: View {
  let api: MIRAAPIClient
  let business: CaptroBusiness
  @Binding var bag: CaptroBusinessBag
  let isGuest: Bool
  @State private var quote: CaptroBusinessQuote?
  @State private var quoteKey: String?
  @State private var error: String?
  @State private var loadingQuote = false
  @State private var editing: CaptroBusinessBag.Line?
  @State private var clearConfirmation = false
  @State private var retry = 0

  private struct QuoteInput: Encodable { let lines: [CaptroBusinessBag.Input] }

  var body: some View {
    ScrollView {
      VStack(spacing: 13) {
        if bag.lines.isEmpty { ContentUnavailableView("Your bag is empty", systemImage: "bag") }
        ForEach(bag.lines) { line in
          HStack(spacing: 10) {
            CaptroBusinessPhoto(url: line.product.imageUrl, fill: false).frame(width: 54, height: 61)
            VStack(alignment: .leading, spacing: 3) {
              Text(line.product.name).font(.subheadline.bold())
              let priced = quoteKey == bag.requestId ? quote?.lines : nil
              let index = bag.lines.firstIndex { $0.id == line.id }
              let amount = index.flatMap { index in priced.flatMap { $0.indices.contains(index) ? $0[index].unitAmount : nil } }
              Text(captroBusinessPrice(amount ?? line.product.price(line.selection))).font(.subheadline)
              let names = line.product.groups.flatMap(\.options).filter { line.selection.contains($0.id) }.map(\.name)
              if !names.isEmpty { Text(names.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
              if line.product.isCustom {
                Button("Edit options") { editing = line }.font(.caption).frame(minHeight: 44)
              }
            }
            Spacer(minLength: 0)
            CaptroBusinessStepper(quantity: line.quantity) {
              bag.set(product: line.product, selection: line.selection, quantity: $0, editing: line.id)
            }
          }
          Divider()
        }
        if !bag.lines.isEmpty {
          if quoteKey == bag.requestId, let quote {
            CaptroBusinessTotals(quote: quote)
            Text("Online payments aren’t available yet.").font(.footnote).foregroundStyle(.secondary)
          } else {
            HStack {
              Text("Estimated subtotal")
              Spacer()
              Text(captroBusinessPrice(bag.subtotal))
            }
            if loadingQuote { ProgressView("Checking prices") }
            if let error {
              Text(error).foregroundStyle(.secondary)
              Button("Refresh total") { retry += 1 }
            }
          }
        }
      }.padding(16)
    }
    .navigationTitle("Your Bag")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if !bag.lines.isEmpty {
        ToolbarItem(placement: .primaryAction) {
          Button { clearConfirmation = true } label: { Label("Clear bag", systemImage: "trash") }
        }
      }
    }
    .confirmationDialog("Clear your bag?", isPresented: $clearConfirmation, titleVisibility: .visible) {
      Button("Clear bag", role: .destructive) { bag = CaptroBusinessBag() }
    }
    .sheet(item: $editing) { line in
      NavigationStack {
        CaptroBusinessCustomize(product: line.product, initial: line.selection, quantity: line.quantity) { choices, count in
          bag.set(product: line.product, selection: choices, quantity: count, editing: line.id)
        }
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = nil } } }
      }
    }
    .task(id: "\(bag.requestId):\(retry)") { await refreshQuote() }
  }

  @MainActor private func refreshQuote() async {
    quote = nil
    quoteKey = nil
    error = nil
    loadingQuote = false
    guard !bag.lines.isEmpty && !isGuest else { return }
    let key = bag.requestId
    let inputs = bag.inputs
    loadingQuote = true
    defer { if bag.requestId == key && !Task.isCancelled { loadingQuote = false } }
    do {
      try await Task.sleep(for: .milliseconds(250))
      let result: CaptroBusinessQuote = try await api.post("/businesses/\(business.id)/quote", body: QuoteInput(lines: inputs))
      try Task.checkCancellation()
      guard bag.requestId == key else { return }
      quote = result
      quoteKey = key
    } catch is CancellationError {
    } catch { if bag.requestId == key { self.error = error.localizedDescription } }
  }
}

private struct CaptroBusinessTotals: View {
  let quote: CaptroBusinessQuote
  var body: some View {
    VStack(spacing: 9) {
      amount("Subtotal", quote.subtotal)
      amount("Tax", quote.tax)
      if quote.fee > 0 { amount("Fees", quote.fee) }
      Divider()
      amount("Total", quote.total).font(.headline)
    }.accessibilityElement(children: .contain)
  }
  private func amount(_ title: String, _ amount: Int) -> some View {
    HStack {
      Text(title)
      Spacer()
      Text(captroBusinessPrice(amount)).monospacedDigit()
    }
  }
}

struct CaptroPickupOrders: View {
  let api: MIRAAPIClient
  @State private var orders: [CaptroBusinessOrder] = []
  @State private var error: String?
  @State private var loading = true
  @State private var more = false

  private var pickups: [CaptroBusinessOrder] {
    orders.filter { ["received", "accepted", "preparing", "ready"].contains($0.status) }
  }

  var body: some View {
    List {
      if loading && orders.isEmpty { ProgressView() }
      if let error {
        Text(error)
        Button("Retry") { Task { await load() } }
      }
      if !loading && error == nil && !more && pickups.isEmpty { Text("No active pickups.").foregroundStyle(.secondary) }
      ForEach(pickups) { order in
        NavigationLink { CaptroBusinessOrderDetail(api: api, order: order, vendor: false) } label: {
          VStack(alignment: .leading) {
            Text(order.businessName).font(.headline)
            Text("#\(order.number) · \(order.statusLabel)").font(.subheadline).foregroundStyle(.secondary)
          }
        }
      }
      if more { Button("Load more") { Task { await load(next: true) } }.disabled(loading) }
    }
    .navigationTitle("Pickups")
    .task { await load() }
    .refreshable { await load() }
  }

  @MainActor private func load(next: Bool = false) async {
    loading = true
    defer { loading = false }
    error = nil
    do {
      let page: [CaptroBusinessOrder] = try await api.get("/business-orders?offset=\(next ? orders.count : 0)")
      orders = next ? orders + page.filter { row in !orders.contains { $0.id == row.id } } : page
      more = page.count == 50
    } catch { self.error = error.localizedDescription }
  }
}

struct CaptroBusinessOrderDetail: View {
  let api: MIRAAPIClient
  let vendor: Bool
  @Environment(\.scenePhase) private var phase
  @State private var order: CaptroBusinessOrder
  @State private var error: String?
  @State private var working = false
  @State private var refundAction: String?
  @State private var confirmsCancellation = false

  init(api: MIRAAPIClient, order: CaptroBusinessOrder, vendor: Bool) {
    self.api = api
    self.vendor = vendor
    _order = State(initialValue: order)
  }

  var body: some View {
    List {
      Section(order.businessName) {
        Text("Order #\(order.number)").font(.headline)
        Text(order.statusLabel).accessibilityIdentifier("business.order.status")
        if let error { Text(error).foregroundStyle(.secondary) }
      }
      Section("Pickup") {
        Button(order.pickupAddress) { captroBusinessDirections(order.businessName, order.latitude, order.longitude) }
        if let date = captroBusinessDate(order.locationUpdatedAt) {
          Text("Location updated \(date.formatted(date: .abbreviated, time: .shortened))").font(.footnote)
        }
        if let token = order.pickupToken,
           let qr = CaptroCommerceQRCode.image(for: "captro-pickup:\(order.id):\(token)") {
          Image(uiImage: qr).interpolation(.none).resizable().scaledToFit().frame(width: 172, height: 172)
            .padding(12).background(.white).accessibilityLabel("Pickup QR code")
          Text("Show this code to the business when you pick up your order.").font(.footnote)
        }
      }
      Section("Items") {
        ForEach(Array(order.lines.enumerated()), id: \.offset) { _, line in
          VStack(alignment: .leading) {
            Text("\(line.quantity) × \(line.name)")
            if !line.options.isEmpty { Text(line.options.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary) }
          }
        }
        if vendor {
          CaptroBusinessTotals(quote: .init(subtotal: order.subtotal, tax: order.tax, fee: order.fee, total: order.total))
          if let fee = order.processingFee { Text("Stripe processing: \(captroBusinessPrice(fee))").font(.footnote) }
          if order.refundedAmount > 0 { Text("Refunded: \(captroBusinessPrice(order.refundedAmount))") }
        }
      }
      Section {
        if vendor {
          if order.status == "received" {
            action("Accept order", "accept")
            refundButton("Reject and refund", "reject")
          }
          if order.status == "accepted" { action("Start preparing", "prepare") }
          if order.status == "preparing" { action("Mark ready", "ready") }
          if order.status == "ready" { Text("Scan the customer’s pickup QR from your order queue.").font(.footnote) }
          if order.status == "refund_pending" { refundButton("Retry refund", "reject") }
        } else {
          Button("Refresh order status") { Task { await refresh() } }.disabled(working)
          if order.status == "awaiting_payment" {
            Button("Cancel unpaid order", role: .destructive) { confirmsCancellation = true }.disabled(working)
          }
          if order.status == "received" { refundButton("Cancel and refund", "cancel") }
          if order.status == "refund_pending" { refundButton("Retry refund", "cancel") }
        }
      }
    }
    .navigationTitle("Order #\(order.number)")
    .navigationBarTitleDisplayMode(.inline)
    .refreshable { await refresh() }
    .task(id: phase) {
      guard phase == .active else { return }
      await refresh()
      while !Task.isCancelled && !vendor && !["completed", "cancelled", "refunded"].contains(order.status) {
        do { try await Task.sleep(for: .seconds(20)) } catch { return }
        await refresh()
      }
    }
    .confirmationDialog("Cancel this unpaid order?", isPresented: $confirmsCancellation, titleVisibility: .visible) {
      Button("Cancel order", role: .destructive) { Task { await change("cancel_payment") } }
    }
    .confirmationDialog("Refund this order?", isPresented: Binding(
      get: { refundAction != nil }, set: { if !$0 { refundAction = nil } }
    ), titleVisibility: .visible) {
      Button("Request refund", role: .destructive) {
        if let request = refundAction { Task { await change(request) } }
        refundAction = nil
      }
    }
  }

  private func refundButton(_ title: String, _ code: String) -> some View {
    Button(title, role: .destructive) { refundAction = code }.disabled(working)
  }

  private func action(_ title: String, _ code: String) -> some View {
    Button(title) { Task { await change(code) } }.disabled(working)
  }

  @MainActor private func change(_ action: String) async {
    guard !working else { return }
    working = true
    error = nil
    defer { working = false }
    do { order = try await api.post("/business-orders/\(order.id)/action", body: CaptroBusinessAction(action: action)) }
    catch { self.error = error.localizedDescription }
  }

  @MainActor private func refresh() async {
    guard !working else { return }
    working = true
    error = nil
    defer { working = false }
    do {
      if vendor {
        order = try await api.get("/business-owner/\(order.businessId)/orders/\(order.id)")
      } else if order.status == "awaiting_payment" || order.status == "refund_pending" {
        order = try await api.post("/business-orders/\(order.id)/verify", body: CaptroBusinessEmpty())
      } else { order = try await api.get("/business-orders/\(order.id)") }
    } catch { self.error = error.localizedDescription }
  }
}
