import SwiftUI
import UniformTypeIdentifiers
import VectaCore

struct ColorProfilePicker: View {
    let model: ProfileColorModel
    @Binding var profile: ColorProfile
    var labeled = true
    var width: CGFloat? = nil
    @State private var installed: [InstalledProfile]?
    @State private var importing = false
    @State private var pendingURL: URL?
    @State private var error: String?

    private static let inventory = Task.detached(priority: .utility) { InstalledProfile.all() }
    private static let fileTypes = ["icc", "icm"].compactMap { UTType(filenameExtension: $0) }

    private var builtIn: [ColorProfile] {
        if model == .cmyk { return [.genericCMYK] }
        return [.sRGB, ColorProfile(.displayP3), ColorProfile(.adobeRGB)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.space1) {
            if labeled {
                LabeledContent(model == .rgb ? "RGB Profile" : "CMYK Profile") { menu }
            } else {
                menu
            }
            if let error {
                Text(error).font(Theme.textCaption).foregroundStyle(Theme.danger)
            }
        }
        .task { installed = await Self.inventory.value.filter { $0.colorModel == model } }
        .task(id: pendingURL) {
            guard let pendingURL else { return }
            await load(pendingURL)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.fileTypes) { result in
            switch result {
            case .success(let url): pendingURL = url
            case .failure(let failure): error = failure.localizedDescription
            }
        }
    }

    private var menu: some View {
        Menu {
            ForEach(builtIn, id: \.self) { option in
                Button(option.name) { profile = option; error = nil }
            }
            if let installed, !installed.isEmpty {
                Menu("Installed Profiles") {
                    ForEach(installed) { option in
                        Button(option.name) { pendingURL = option.url }
                    }
                }
            } else if installed == nil {
                Text("Searching Installed Profiles…")
            }
            Divider()
            Button("Load Profile…") { importing = true }
        } label: {
            Text(pendingURL != nil ? "Loading Profile…" : profile.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: width == nil ? nil : .infinity, alignment: .leading)
        }
        .buttonSizing(.flexible)
        .frame(width: width)
        .disabled(pendingURL != nil)
        .help(profile.name)
        .accessibilityLabel(model == .rgb ? "RGB profile" : "CMYK profile")
        .accessibilityValue(profile.name)
    }

    private func load(_ url: URL) async {
        error = nil
        let model = model
        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                return try ColorProfile.load(contentsOf: url, as: model)
            }.value
            guard !Task.isCancelled else { return }
            profile = loaded
        } catch let failure {
            guard !Task.isCancelled else { return }
            error = failure.localizedDescription
        }
        pendingURL = nil
    }
}
