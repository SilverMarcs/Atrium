import SwiftUI

/// Scan a T3 link inside Diffs or paste it here.
struct PairingScreen: View {
    @Environment(HostDirectory.self) private var hosts

    var repairingNotifications = false
    @State private var pairingLink = ""
    @State private var showsScanner = false

    var body: some View {
        Form {
            Section {
                Label {
                    Text("Open Settings → Remote in Diffs on your Mac. Turn on Allow remote access and choose Pair Device.")
                } icon: {
                    Image(systemName: "macbook")
                }
                Label {
                    Text("Scan its QR code using the button above, or paste its pairing link below.")
                } icon: {
                    Image(systemName: "qrcode.viewfinder")
                }
            } header: {
                Text("Pair with Your Host")
            } footer: {
                Text("Links expire after five minutes. Keep Diffs running on your Mac.")
            }

            Section {
                TextField("Paste the pairing link from your host", text: $pairingLink)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(hosts.isPairing)
                    .onChange(of: pairingLink) { pairWithEnteredLink() }
            }

            PairingStatusSection()
        }
        .navigationTitle("Diffs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Scan QR Code", systemImage: "qrcode.viewfinder") {
                    showsScanner = true
                }
                .disabled(hosts.isPairing)
            }
        }
        .sheet(isPresented: $showsScanner) {
            PairingScannerSheet { link in
                showsScanner = false
                pair(link)
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private func pair(_ link: PairingLink) {
        if repairingNotifications, let problem = PushSubscriptions.shared.repairProblem(for: link) {
            hosts.pairingFailed(message: problem)
            return
        }
        hosts.pair(with: link)
    }

    private func pairWithEnteredLink() {
        guard !hosts.isPairing,
              let url = URL(string: pairingLink.trimmingCharacters(in: .whitespacesAndNewlines)),
              let link = PairingLink(url: url) else { return }
        pair(link)
    }
}
