import SwiftUI

struct HostsScreen: View {
    @Environment(HostDirectory.self) private var hosts
    @State private var hostToForget: HostClient?
    @State private var showingPairing = false

    var body: some View {
        List {
            Section("Paired Hosts") {
                ForEach(hosts.hosts) { host in
                    if host.isDemo {
                        LabeledContent {
                            Button("End Demo") { hosts.forget(host) }
                        } label: {
                            HostLabel(host: host)
                        }
                    } else {
                        HostLabel(host: host)
                            .swipeActions {
                                Button("Forget", systemImage: "trash") { hostToForget = host }
                                    .tint(.red)
                            }
                    }
                }
            }
            Section {
                Button("Pair New Host", systemImage: "plus") { showingPairing = true }
            }
        }
        .navigationTitle("Hosts")
        .navigationDestination(isPresented: $showingPairing) {
            PairingScreen()
                .navigationTitle("Pair a Host")
        }
        .onChange(of: hosts.pairingCount) { showingPairing = false }
        .alert("Forget This Host?", isPresented: $hostToForget.isPresent(), presenting: hostToForget) { host in
            Button("Forget", role: .destructive) { hosts.forget(host) }
            Button("Cancel", role: .cancel) {}
        } message: { host in
            Text("To use “\(host.name)” again, scan a new QR code from its Diffs Settings.")
        }
    }
}
