import SwiftUI

extension HostDirectory {
    var hasOlderSettled: Bool {
        visibleHosts.contains { $0.isConnected && $0.tasks?.olderSettled != nil }
    }
}

struct MoreSettledButton: View {
    let hosts: HostDirectory

    var body: some View {
        ForEach(hosts.visibleHosts.filter(\.isConnected), id: \.id) { host in
            if let status = host.tasks?.olderSettled {
                if status == .pending {
                    ProgressView().controlSize(.small)
                } else {
                    let title = status == .failed ? "Retry" : "Show More"
                    Button(hosts.showsHostNames ? "\(title) · \(host.name)" : title) {
                        host.send(.moreSettled)
                    }
                }
            }
        }
    }
}
