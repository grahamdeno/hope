import SwiftUI
import SwiftData
import HopeCore

/// The app's tabs.
enum AppTab: Hashable {
    case chat, library, studio
}

/// Which tab is showing, and a chat message to scroll to after "Show in chat" in the Library.
@MainActor
@Observable
final class AppNavigation {
    var tab: AppTab = .chat
    /// The chat scrolls to this message once, then clears it.
    var jumpTo: UUID?

    func showInChat(_ id: UUID?) {
        jumpTo = id
        tab = .chat
    }
}

/// Everything already made, in one place: her photos, captioned photos, Found, comics and
/// stories. Browsing here never loads a model; Studio is where new things start.
struct LibraryView: View {
    enum Part: String, CaseIterable, Identifiable {
        case photos = "Photos", found = "Found", comics = "Comics", stories = "Stories"
        var id: String { rawValue }
    }

    enum PhotoKind: String, CaseIterable, Identifiable {
        case hers = "Hers", captioned = "Captioned"
        var id: String { rawValue }
    }

    @Environment(AppNavigation.self) private var navigation
    @Query private var relationships: [Relationship]
    @AppStorage(FeatureFlags.eroticLiterature) private var eroticLiterature = true
    @State private var section: Part = .photos
    @State private var photoKind: PhotoKind = .hers
    @State private var showJobs = false

    private var herName: String {
        let name = relationships.first?.profile.herName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "Hope" : name
    }

    private var sections: [Part] {
        Part.allCases.filter { $0 != .stories || eroticLiterature }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                jobsRow
                Picker("Section", selection: $section) {
                    ForEach(sections) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)
                if section == .photos {
                    Picker("Photos", selection: $photoKind) {
                        ForEach(PhotoKind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                }
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: eroticLiterature) { _, on in
                if !on, section == .stories { section = .photos }
            }
            .sheet(isPresented: $showJobs) {
                NavigationStack {
                    JobsView()
                        .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Done") { showJobs = false } } }
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch section {
        case .photos:
            switch photoKind {
            case .hers:
                ChatGalleryView(showsDone: false) { id in navigation.showInChat(id) }
            case .captioned:
                CaptionedPhotosView()
            }
        case .found:
            FoundGalleryView(herName: herName, onShared: { navigation.showInChat(nil) }, showsDone: false)
        case .comics:
            ComicsListView()
        case .stories:
            LiteratureLibraryView()
        }
    }

    /// Shown only while a job runs or waits, with the same line as the chat's capsule. Opens Jobs.
    @ViewBuilder
    private var jobsRow: some View {
        if !JobCenter.shared.board.queue.isEmpty {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                if let line = JobCenter.shared.board.capsuleLine {
                    Button { showJobs = true } label: {
                        HStack {
                            Image(systemName: "paintbrush.pointed")
                            Text(line)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.bold())
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                        .background(Color(white: 0.12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(line + ". Opens Jobs.")
                }
            }
        }
    }
}
