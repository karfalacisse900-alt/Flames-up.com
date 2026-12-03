import XCTest
import UIKit
@testable import MIRANative

final class CaptroProfilePrivacyTests: XCTestCase {
  func testExportRemovesPixelsOutsideVisibleCircle() throws {
    let source = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100)).image { c in
      UIColor.red.setFill(); c.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
    }
    let result = CaptroProfilePhotoExport.render(source, side: 100, rect: CGRect(x: 0, y: 0, width: 100, height: 100))
    let image = try XCTUnwrap(UIImage(data: XCTUnwrap(result.pngData()))?.cgImage)
    var bytes = [UInt8](repeating: 0, count: 200 * 200 * 4)
    let context = try XCTUnwrap(CGContext(data: &bytes, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 800,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: 200, height: 200))
    for (x, y) in [(0,0),(199,0),(0,199),(199,199)] { XCTAssertEqual(bytes[(y * 200 + x) * 4 + 3], 0) }
    XCTAssertEqual(bytes[(100 * 200 + 100) * 4 + 3], 255)
  }
}
