import SwiftUI
import CoreImage.CIFilterBuiltins
import PDFKit
import UIKit

struct CaptroPDFOriginal: UIViewRepresentable {
  let data: Data

  func makeUIView(context: Context) -> PDFView {
    let view = PDFView()
    view.autoScales = true
    view.displayMode = .singlePageContinuous
    view.displayDirection = .vertical
    view.backgroundColor = .white
    view.document = PDFDocument(data: data)
    return view
  }

  func updateUIView(_ view: PDFView, context: Context) {}
}

struct CaptroEventTicketSection: View {
  let post: MIRAPost
  let ticket: CaptroOwnedTicket?
  let api: MIRAAPIClient

  private var event: CaptroEventDetails? { post.detail?.event }
  private var ticketLabel: String {
    [ticket?.tier, ticket?.section.map { "Section \($0)" }, ticket?.seat.map { "Seat \($0)" }]
      .compactMap { $0 }.joined(separator: " · ")
  }

  var body: some View {
    VStack(spacing: 18) {
      if let ticket { CaptroTicketCode(ticket: ticket) }
      if !ticketLabel.isEmpty {
        Label(ticketLabel, systemImage: "ticket.fill")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(MIRATheme.Color.surface)
          .padding(.horizontal, 12).padding(.vertical, 7)
          .background(CaptroDetailStyle.ink)
          .clipShape(Capsule())
          .privacySensitive()
      }
      Text(post.captroCleanTitle ?? "Meetup")
        .font(.system(size: 24, weight: .bold))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityAddTraits(.isHeader)
      VStack(spacing: 11) {
        ticketFact(event?.timeRange, icon: "clock")
        ticketFact(event?.calendarDate, icon: "calendar")
        let venue = [event?.venueName ?? post.placeDisplayName, event?.address, event?.city]
          .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        if !venue.isEmpty { ticketFact(venue, icon: "mappin.and.ellipse") }
        if let price = event?.priceLabel {
          Text(price).font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(CaptroDetailStyle.accent.opacity(0.12))
        }
        if let address = event?.address, let url = CaptroListingTime.directions(address: address, city: event?.city) {
          Link("Get directions", destination: url).frame(minHeight: 44)
        } else if let map = post.detailMapURL {
          Link(destination: map) {
            Label("View on map", systemImage: "arrow.up.right")
              .font(.subheadline.weight(.medium)).frame(minHeight: 44)
          }.foregroundStyle(CaptroDetailStyle.accent)
        }
      }
      if ticket?.downloadable == true { CaptroTicketDownload(postID: post.id, title: "View Ticket", api: api) }
      CaptroTicketPerforation().padding(.top, 8)
    }
    .frame(maxWidth: .infinity)
    .padding(.top, 24)
    .background(MIRATheme.Color.surface)
  }

  @ViewBuilder private func ticketFact(_ value: String?, icon: String) -> some View {
    if let value, !value.isEmpty {
      Label(value, systemImage: icon)
        .font(.system(size: 14))
        .foregroundStyle(CaptroDetailStyle.secondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

struct CaptroTravelDetailSection: View {
  let post: MIRAPost
  let ticket: CaptroOwnedTicket?
  let api: MIRAAPIClient
  @State private var headerHeight: CGFloat = 76

  private var travel: CaptroTravelDetails? { post.detail?.travel }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      boardingPass
      if !post.detailCaption.isEmpty {
        Text(post.detailCaption).font(.system(size: 15)).lineSpacing(4)
      }
      CaptroDetailCreatorRow(post: post, api: api)
    }
    .padding(16)
    .foregroundStyle(CaptroDetailStyle.ink)
  }

  private var boardingPass: some View {
    VStack(spacing: 0) {
      HStack(alignment: .top, spacing: 12) {
        Image(systemName: "ticket")
          .font(.system(size: 18))
          .frame(width: 36, height: 36)
          .background(CaptroDetailStyle.accent.opacity(0.14))
          .clipShape(Circle())
        Text(travel?.operator ?? post.titleText)
          .font(.system(size: 20, weight: .bold))
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
        if let price = travel?.price {
          Text([travel?.currency, price].compactMap { $0 }.joined(separator: " "))
            .font(.system(size: 16, weight: .semibold))
        }
      }.padding(20)
        .background(GeometryReader { geometry in
          Color.clear.preference(key: CaptroTicketHeaderHeight.self, value: geometry.size.height)
        })
      CaptroTicketPerforation().padding(.horizontal, 12)
      VStack(alignment: .leading, spacing: 24) {
        if travel?.originCode != nil || travel?.originCity != nil || travel?.destinationCode != nil || travel?.destinationCity != nil {
          HStack(alignment: .top, spacing: 8) {
            routeStop(code: travel?.originCode, city: travel?.originCity)
            VStack(spacing: 6) {
              Image(systemName: "arrow.right").font(.system(size: 17))
              if let duration = travel?.duration {
                Text(duration).font(.system(size: 11, weight: .semibold)).multilineTextAlignment(.center)
              }
            }.frame(maxWidth: .infinity).padding(.top, 6)
            routeStop(code: travel?.destinationCode, city: travel?.destinationCity, alignment: .trailing)
          }
        }
        if let ticket {
          HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
              CaptroObjectField(title: "Passenger", value: ticket.passengerName)
              if let email = ticket.passengerEmail {
                Text(email).font(.system(size: 12)).foregroundStyle(CaptroDetailStyle.secondary)
                  .fixedSize(horizontal: false, vertical: true)
              }
            }.frame(maxWidth: .infinity, alignment: .leading)
            CaptroObjectField(title: "Seat", value: ticket.seat)
          }.privacySensitive()
        }
        pairedFields("Service", ticket?.serviceNumber ?? travel?.serviceNumber, "Class", ticket?.travelClass ?? travel?.travelClass)
        pairedFields("Departure", ticket?.departure ?? travel?.departure, "Arrival", ticket?.arrival ?? travel?.arrival)
        pairedFields("Terminal", ticket?.terminal, "Gate", ticket?.gate)
      }
      .padding(20)
      if let ticket {
        CaptroTicketCode(ticket: ticket)
          .frame(maxWidth: .infinity).padding(.vertical, 12)
          .background(CaptroDetailStyle.accent.opacity(0.06))
        if ticket.downloadable {
          CaptroTicketDownload(postID: post.id, title: "Download Ticket", api: api).padding(16)
        }
      }
    }
    .background(MIRATheme.Color.surface)
    .clipShape(CaptroBoardingPassShape(notchY: headerHeight))
    .overlay(CaptroBoardingPassShape(notchY: headerHeight).stroke(CaptroDetailStyle.divider, lineWidth: 1))
    .onPreferenceChange(CaptroTicketHeaderHeight.self) { headerHeight = $0 }
  }

  @ViewBuilder private func pairedFields(_ left: String, _ leftValue: String?, _ right: String, _ rightValue: String?) -> some View {
    if leftValue != nil || rightValue != nil {
      HStack(alignment: .top, spacing: 20) {
        CaptroObjectField(title: left, value: leftValue).frame(maxWidth: .infinity, alignment: .leading)
        CaptroObjectField(title: right, value: rightValue).frame(maxWidth: .infinity, alignment: .trailing)
      }
    }
  }

  private func routeStop(code: String?, city: String?, alignment: HorizontalAlignment = .leading) -> some View {
    VStack(alignment: alignment, spacing: 5) {
      if let code { Text(code).font(.system(size: 28, weight: .bold)).lineLimit(1).minimumScaleFactor(0.65) }
      if let city { Text(city).font(.system(size: 13)).foregroundStyle(CaptroDetailStyle.secondary).fixedSize(horizontal: false, vertical: true) }
    }.frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .trailing)
  }
}

private struct CaptroTicketHeaderHeight: PreferenceKey {
  static var defaultValue: CGFloat = 76
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct CaptroBoardingPassShape: Shape {
  var notchY: CGFloat
  func path(in rect: CGRect) -> Path {
    let w = rect.width, h = rect.height
    let y = min(max(16, notchY), max(16, h - 16))
    var path = Path()
    path.move(to: CGPoint(x: 8, y: 0))
    path.addLine(to: CGPoint(x: w - 8, y: 0))
    path.addQuadCurve(to: CGPoint(x: w, y: 8), control: CGPoint(x: w, y: 0))
    path.addLine(to: CGPoint(x: w, y: y - 8))
    path.addCurve(to: CGPoint(x: w, y: y + 8), control1: CGPoint(x: w - 12, y: y - 8), control2: CGPoint(x: w - 12, y: y + 8))
    path.addLine(to: CGPoint(x: w, y: h - 8))
    path.addQuadCurve(to: CGPoint(x: w - 8, y: h), control: CGPoint(x: w, y: h))
    path.addLine(to: CGPoint(x: 8, y: h))
    path.addQuadCurve(to: CGPoint(x: 0, y: h - 8), control: CGPoint(x: 0, y: h))
    path.addLine(to: CGPoint(x: 0, y: y + 8))
    path.addCurve(to: CGPoint(x: 0, y: y - 8), control1: CGPoint(x: 12, y: y + 8), control2: CGPoint(x: 12, y: y - 8))
    path.addLine(to: CGPoint(x: 0, y: 8))
    path.addQuadCurve(to: CGPoint(x: 8, y: 0), control: .zero)
    path.closeSubpath()
    return path
  }
}

private struct CaptroObjectField: View {
  let title: String
  let value: String?
  var body: some View {
    if let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      VStack(alignment: .leading, spacing: 5) {
        Text(title).font(.system(size: 12)).foregroundStyle(CaptroDetailStyle.secondary)
        Text(value).font(.system(size: 15, weight: .medium)).textSelection(.enabled)
      }.fixedSize(horizontal: false, vertical: true)
    }
  }
}

private struct CaptroTicketPerforation: View {
  var body: some View {
    GeometryReader { geometry in
      Path { path in
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: geometry.size.width, y: 0))
      }.stroke(CaptroDetailStyle.divider, style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
    }.frame(height: 1)
  }
}

private struct CaptroTicketCode: View {
  let ticket: CaptroOwnedTicket
  private var codeImage: UIImage? {
    guard let code = ticket.code, let format = ticket.codeFormat else { return nil }
    let filter: CIFilter
    if format == "qr" {
      let qr = CIFilter.qrCodeGenerator()
      qr.message = Data(code.utf8)
      qr.correctionLevel = "M"
      filter = qr
    } else if format == "code128", let data = code.data(using: .ascii) {
      let barcode = CIFilter.code128BarcodeGenerator()
      barcode.message = data
      filter = barcode
    } else { return nil }
    guard let output = filter.outputImage,
          let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
    return UIImage(cgImage: image)
  }
  var body: some View {
    if let image = codeImage {
      Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
        .frame(maxWidth: ticket.codeFormat == "qr" ? 148 : 320)
        .frame(height: ticket.codeFormat == "qr" ? 148 : 76)
        .padding(12).background(Color.white)
        .accessibilityLabel("Your ticket code")
        .privacySensitive()
    }
  }
}

private struct CaptroTicketDownload: View {
  let postID: String
  let title: String
  let api: MIRAAPIClient
  @Environment(\.openURL) private var openURL
  @State private var loading = false
  @State private var error: String?
  var body: some View {
    VStack(spacing: 8) {
      Button {
        Task {
          loading = true
          defer { loading = false }
          do {
            let link: CaptroPrivateDocumentLink = try await api.get("/posts/\(postID)/ticket")
            openURL(link.signedUrl)
          } catch { self.error = "Couldn't open your ticket. Try again." }
        }
      } label: {
        Label(title, systemImage: loading ? "hourglass" : "arrow.down.to.line")
          .font(.system(size: 14, weight: .semibold))
          .frame(maxWidth: .infinity, minHeight: 44)
          .overlay(Rectangle().stroke(CaptroDetailStyle.divider, lineWidth: 1))
      }.buttonStyle(.plain).disabled(loading)
      if let error { Text(error).font(.system(size: 12)) }
    }
  }
}
