import Foundation

extension URL {
    /// A web page, which the Mac chat's browser opens rather than the system's.
    var isWebPage: Bool { ["http", "https"].contains(scheme?.lowercased() ?? "") }

    var isHTMLFile: Bool { ["html", "htm", "xhtml"].contains(pathExtension.lowercased()) }
}
