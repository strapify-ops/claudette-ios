// swift-tools-version:5.9
// Checks that the app's encryption (App/E2E.swift) and the PC's (e2e.js) understand each other.
// Run by .github/workflows/interop.yml on Linux, where CryptoKit's twin swift-crypto stands in.
import PackageDescription

let package = Package(
    name: "Interop",
    dependencies: [.package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0")],
    targets: [.executableTarget(name: "Interop", dependencies: [.product(name: "Crypto", package: "swift-crypto")])]
)
