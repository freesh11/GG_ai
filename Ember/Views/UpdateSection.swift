import SwiftUI
import UniformTypeIdentifiers

/// Settings section: add your certificate once, then update the app from GitHub or from an IPA file.
struct UpdateSection: View {
    @State private var updater = AppUpdater.shared
    @State private var confirmRemove = false
    @State private var picking: PickTarget? = nil

    private enum PickTarget: String, Identifiable {
        case p12, profile, ipa
        var id: String { rawValue }
        var types: [UTType] {
            let ext: String
            switch self { case .p12: ext = "p12"; case .profile: ext = "mobileprovision"; case .ipa: ext = "ipa" }
            return [UTType(filenameExtension: ext) ?? .data, .data]
        }
    }

    var body: some View {
        CardGroup(title: "App updates", footer: "Uses the same certificate you sign with. The new version is signed on your phone and installed over this one, so your chats and models stay.") {
            ValueRow(title: "Installed", value: updater.currentBuild)
            if let latest = updater.latestBuild {
                CardDivider()
                ValueRow(title: "Latest on GitHub", value: updater.updateAvailable ? "build \(latest), new" : "build \(latest), up to date")
            }
            CardDivider()
            Button { picking = .p12 } label: { checkRow("Certificate (.p12)", done: updater.hasP12) }.buttonStyle(CardRowButton())
            CardDivider()
            Button { picking = .profile } label: { checkRow("Provisioning profile", done: updater.hasProfile) }.buttonStyle(CardRowButton())
            CardDivider()
            FieldRow(title: "Certificate password") {
                SecureField("Needed for updates", text: $updater.password).textContentType(.password)
            }
            Button { updater.updateFromGitHub() } label: {
                Label("Update to the latest build", systemImage: "arrow.down.to.line")
            }
            .disabled(!updater.ready || updater.busy)
            .buttonStyle(PillButton(wide: true))
            .padding(.vertical, 6)
            Button { picking = .ipa } label: {
                Label("Update from IPA file…", systemImage: "doc.badge.arrow.up")
            }
            .disabled(!updater.ready || updater.busy)
            .buttonStyle(CardRowButton())

            if updater.busy || updater.status != nil {
                CardDivider()
                HStack(spacing: 10) {
                    if updater.busy { ProgressView() }
                    Text(updater.status ?? "").font(.footnote)
                }
                .cardRowPadding()
            }
            if let err = updater.error {
                CardDivider()
                Text(err).font(.footnote).foregroundStyle(Theme.scarlet).cardRowPadding()
            }
            if updater.hasP12 || updater.hasProfile {
                CardDivider()
                Button("Remove certificate", role: .destructive) { confirmRemove = true }.buttonStyle(CardRowButton())
                    .confirmationDialog("Remove your certificate?", isPresented: $confirmRemove, titleVisibility: .visible) {
                        Button("Remove", role: .destructive) { updater.removeCertificate() }
                    } message: { Text("To update again you'll need to add the .p12, the profile and the password.") }
            }
        }
        .sheet(item: $picking) { target in
            DocumentPicker(types: target.types, asCopy: true) { urls in
                picking = nil
                guard let url = urls.first else { return }
                switch target {
                case .p12: updater.importP12(url)
                case .profile: updater.importProfile(url)
                case .ipa: updater.updateFromIPA(url)
                }
            }
            .ignoresSafeArea()
        }
    }

    private func checkRow(_ title: String, done: Bool) -> some View {
        HStack {
            Text(title).fontWeight(.regular).foregroundStyle(Color.primary)
            Spacer()
            Image(systemName: done ? "checkmark" : "plus").foregroundStyle(done ? Theme.good : Theme.scarlet)
                .accessibilityLabel(done ? "Added" : "Add")
        }
    }
}
