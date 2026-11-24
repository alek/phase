import Combine
import Foundation
import SwiftUI

/// Projects opened or saved most recently, newest first, kept across launches for File ▸ Open Recent.
@MainActor
final class RecentProjects: ObservableObject {
    static let limit = 10
    private static let key = "recentProjects"
    @Published private(set) var urls: [URL]
    private var watch: AnyCancellable?

    init(defaults: UserDefaults = .standard) {
        urls = (defaults.stringArray(forKey: Self.key) ?? []).map { URL(fileURLWithPath: $0) }
    }

    /// Notes every file the project is opened from or saved to, however it got there (menu or Claude).
    func follow(_ fileURL: Published<URL?>.Publisher) {
        watch = fileURL.compactMap { $0 }.sink { [weak self] url in self?.note(url) }
    }

    func note(_ url: URL) {
        let url = url.standardizedFileURL
        urls = [url] + urls.filter { $0.standardizedFileURL != url }.prefix(Self.limit - 1)
        save()
    }

    func remove(_ url: URL) {
        urls.removeAll { $0 == url }
        save()
    }

    func clear() {
        urls = []
        save()
    }

    private func save() {
        UserDefaults.standard.set(urls.map(\.path), forKey: Self.key)
    }
}

/// The File ▸ Open Recent submenu.
struct OpenRecentMenu: View {
    @ObservedObject var recents: RecentProjects
    let open: (URL) -> Void

    var body: some View {
        Menu("Open Recent") {
            ForEach(recents.urls, id: \.self) { url in
                Button(title(url)) { open(url) }
            }
            if !recents.urls.isEmpty { Divider() }
            Button("Clear Menu") { recents.clear() }.disabled(recents.urls.isEmpty)
        }
    }

    /// The file's name, with its folder added when two recent projects share a name.
    private func title(_ url: URL) -> String {
        let name = url.lastPathComponent
        let shared = recents.urls.filter { $0.lastPathComponent == name }.count > 1
        return shared ? "\(name) — \(url.deletingLastPathComponent().lastPathComponent)" : name
    }
}
