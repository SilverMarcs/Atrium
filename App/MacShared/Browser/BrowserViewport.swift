import Foundation

/// A size to lay pages out at, as a device would; without one, or for a
/// computer, the page fills its view.
nonisolated struct BrowserViewport: Codable, Sendable, Equatable {
    var width: Double
    var height: Double
    /// The device it was set as, if any, and which way up.
    var device: BrowserDevice? = nil
    var landscape = false

    var size: CGSize { CGSize(width: width, height: height) }

    /// Fills the view like no viewport, but at least `width` wide:
    /// zoomed out when the view is narrower, as tall as the view's shape makes it.
    var fills: Bool { device?.fills ?? false }
}

nonisolated enum BrowserDevice: String, Codable, Sendable, CaseIterable, Identifiable {
    case iPhoneSE, iPhone, iPhoneProMax, iPadMini, iPad, laptop, desktop

    var id: String { rawValue }

    var title: String {
        switch self {
        case .iPhoneSE: "iPhone SE"
        case .iPhone: "iPhone"
        case .iPhoneProMax: "iPhone Pro Max"
        case .iPadMini: "iPad mini"
        case .iPad: "iPad"
        case .laptop: "Laptop"
        case .desktop: "Desktop"
        }
    }

    var size: CGSize {
        switch self {
        case .iPhoneSE: CGSize(width: 375, height: 667)
        case .iPhone: CGSize(width: 393, height: 852)
        case .iPhoneProMax: CGSize(width: 440, height: 956)
        case .iPadMini: CGSize(width: 744, height: 1133)
        case .iPad: CGSize(width: 820, height: 1180)
        case .laptop: CGSize(width: 1280, height: 800)
        case .desktop: CGSize(width: 1920, height: 1080)
        }
    }

    var symbol: String {
        switch self {
        case .iPhoneSE, .iPhone, .iPhoneProMax: "iphone"
        case .iPadMini, .iPad: "ipad"
        case .laptop: "laptopcomputer"
        case .desktop: "desktopcomputer"
        }
    }

    var userAgent: String? {
        switch self {
        case .iPhoneSE, .iPhone, .iPhoneProMax:
            "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"
        case .iPadMini, .iPad:
            "Mozilla/5.0 (iPad; CPU OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"
        case .laptop, .desktop: nil
        }
    }

    /// A computer's size is only the least width pages lay out at; they fill the view.
    var fills: Bool {
        switch self {
        case .iPhoneSE, .iPhone, .iPhoneProMax, .iPadMini, .iPad: false
        case .laptop, .desktop: true
        }
    }

    func viewport(landscape: Bool = false) -> BrowserViewport {
        let landscape = landscape && !fills
        let size = landscape ? CGSize(width: size.height, height: size.width) : size
        return BrowserViewport(width: size.width, height: size.height, device: self, landscape: landscape)
    }
}
