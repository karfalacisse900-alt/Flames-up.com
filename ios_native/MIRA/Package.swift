// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "MIRANative",
  platforms: [
    .iOS(.v17)
  ],
  products: [
    .library(name: "MIRANative", targets: ["MIRANative"]),
    .library(name: "MIRACoreCpp", targets: ["MIRACoreCpp"])
  ],
  dependencies: [
    .package(url: "https://github.com/tiktok/tiktok-opensdk-ios.git", exact: "2.5.0"),
    .package(url: "https://github.com/google/GoogleSignIn-iOS.git", exact: "9.1.0"),
    .package(url: "https://github.com/stripe/stripe-ios.git", exact: "26.9.0"),
    .package(url: "https://github.com/supabase/supabase-swift.git", exact: "2.49.0")
  ],
  targets: [
    .target(
      name: "MIRACoreCpp",
      publicHeadersPath: "include"
    ),
    .target(
      name: "MIRANative",
      dependencies: [
        "MIRACoreCpp",
        .product(name: "TikTokOpenAuthSDK", package: "tiktok-opensdk-ios"),
        .product(name: "TikTokOpenSDKCore", package: "tiktok-opensdk-ios"),
        .product(name: "GoogleSignIn", package: "GoogleSignIn-iOS"),
        .product(name: "StripeConnect", package: "stripe-ios"),
        .product(name: "StripeIdentity", package: "stripe-ios"),
        .product(name: "StripePayments", package: "stripe-ios"),
        .product(name: "Realtime", package: "supabase-swift")
      ],
      resources: [.process("Resources")]
    ),
    .testTarget(
      name: "MIRANativeTests",
      dependencies: ["MIRANative"]
    )
  ],
  cxxLanguageStandard: .cxx17
)
