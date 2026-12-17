import SwiftUI
import WebKit

/// T3 measures and publishes each diagram as a sandboxed HTML attachment.
struct HTMLRenderView: View {
    let render: T3HTMLRender
    @State private var expanded = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        VStack(spacing: 0) {
            Button {
                expanded = true
            } label: {
                HStack {
                    Text(render.title.isEmpty ? "Preview" : render.title)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(10)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Divider()
            DiagramPage(render: render)
                .frame(height: CGFloat(sizeClass == .compact ? render.compactHeight : render.height))
        }
        .clipShape(.rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary) }
        .sheet(isPresented: $expanded) {
            NavigationStack {
                DiagramPage(render: render)
                    .navigationTitle(render.title)
                    .toolbarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .close) {
                            Button(role: .close) { expanded = false }
                        }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 520, idealWidth: 900, minHeight: 360, idealHeight: 640)
            #endif
        }
    }
}

private struct DiagramPage: View {
    let render: T3HTMLRender
    @Environment(\.chatMedia) private var chat
    @State private var page: WebPage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        ZStack {
            if let page {
                WebView(page)
            } else if failed {
                Button("Retry Preview", systemImage: "arrow.clockwise") { attempt += 1 }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: attempt) {
            failed = false
            do {
                guard let chat else { throw HostClientError.notConnected }
                let reply = try await chat.host.request(.htmlRender(attachmentID: render.attachmentId, title: render.title))
                guard case .asset(let url) = reply else { throw HostClientError.unexpectedReply }
                try Task.checkCancellation()
                var configuration = WebPage.Configuration()
                configuration.websiteDataStore = .nonPersistent()
                let preview = WebPage(configuration: configuration, navigationDecider: DiagramNavigation(url: url))
                page = preview
                for try await _ in preview.load(url) { try Task.checkCancellation() }
            } catch {
                guard !Task.isCancelled else { return }
                page = nil
                failed = true
            }
        }
        .onDisappear { page = nil }
    }
}

/// A diagram never shares the client runtime's cookies or native message handlers.
private struct DiagramNavigation: WebPage.NavigationDeciding {
    let url: URL

    func decidePolicy(for action: WebPage.NavigationAction,
                      preferences: inout WebPage.NavigationPreferences) async -> WKNavigationActionPolicy {
        action.request.url == url ? .allow : .cancel
    }

    func decidePolicy(for response: WebPage.NavigationResponse) async -> WKNavigationResponsePolicy {
        guard let http = response.response as? HTTPURLResponse, http.statusCode == 200,
              http.mimeType == "text/html", http.value(forHTTPHeaderField: "Content-Security-Policy")?.hasPrefix("sandbox") == true
        else { return .cancel }
        return .allow
    }
}
