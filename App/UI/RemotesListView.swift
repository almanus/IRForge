import SwiftUI
import UniformTypeIdentifiers

struct RemotesListView: View {
    @Environment(AppModel.self) private var app
    @Environment(RemoteStore.self) private var store
    @Environment(MacroRunner.self) private var runner
    @State private var importing = false
    @State private var importError: String?
    @State private var path = NavigationPath()

    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if store.remotes.isEmpty {
                        EmptyRemotesCard()
                    } else {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(store.remotes) { r in
                                NavigationLink(value: r.id) { RemoteCard(remote: r) }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        if let url = RemoteStore.exportFile(r) {
                                            ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                                        }
                                        Button("Delete", systemImage: "trash", role: .destructive) { store.delete(r) }
                                    }
                            }
                        }
                    }

                    SectionHeader(title: "Macros", trailing: "New") { path.append(FindRoute.macro(nil)) }
                    if store.macros.isEmpty {
                        Text("Chain buttons with delays: “Movie night”, a sleep timer, or a camera intervalometer.")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .card()
                    } else {
                        ScrollView(.horizontal) {
                            HStack(spacing: 12) {
                                ForEach(store.macros) { m in MacroCard(macro: m) { path.append(FindRoute.macro(m.id)) } }
                            }
                            .padding(.vertical, 2)
                        }
                        .scrollIndicators(.hidden)
                    }

                    if !store.hits.isEmpty {
                        SectionHeader(title: "Recent finds", trailing: "All") { path.append(FindRoute.hits) }
                        VStack(spacing: 0) {
                            ForEach(store.hits.prefix(3)) { hit in
                                HitRow(hit: hit)
                                if hit.id != store.hits.prefix(3).last?.id { Divider().padding(.leading, 56) }
                            }
                        }
                        .card(padding: 12)
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Remotes")
            .navigationDestination(for: UUID.self) { SavedRemoteScreen(remoteID: $0) }
            .navigationDestination(for: FindRoute.self) { FindDestination(route: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { DongleStatusPill() }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Find a remote", systemImage: "sparkle.magnifyingglass") { app.selectedTab = .find }
                        Button("New macro", systemImage: "sparkles") { path.append(FindRoute.macro(nil)) }
                        Button("Import Flipper .ir file", systemImage: "square.and.arrow.down") { importing = true }
                    } label: {
                        Image(systemName: "plus.circle.fill").font(.title3)
                    }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .plainText, .text]) { result in
                importFile(result)
            }
            .alert("Import failed", isPresented: Binding(get: { importError != nil },
                                                         set: { if !$0 { importError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(importError ?? "")
            }
        }
    }

    private func importFile(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let text = try String(contentsOf: url, encoding: .utf8)
            let name = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
            if let remote = store.importFlipper(text, name: name) {
                path.append(remote.id)
            } else {
                importError = "No signals found. Only Flipper Zero .ir files are supported."
            }
        } catch {
            importError = error.localizedDescription
        }
    }
}

struct RemoteCard: View {
    let remote: SavedRemote

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: remote.category.symbol)
                    .font(.title2.weight(.semibold))
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).opacity(0.6)
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 2) {
                Text(remote.name)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text("\(remote.buttons.count) buttons")
                    .font(.caption.weight(.medium))
                    .opacity(0.8)
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .leading)
        .background(Theme.gradient(for: remote.category), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: Theme.colors(for: remote.category)[0].opacity(0.3), radius: 10, y: 5)
    }
}

struct EmptyRemotesCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 16) {
            IconBadge(symbol: "av.remote.fill", size: 68)
            Text("No remotes yet").font(.title2.bold())
            Text("Look up your device's model, or let IRForge find the right code. It only takes a few taps.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button { app.selectedTab = .find } label: {
                Label("Find my remote", systemImage: "sparkle.magnifyingglass")
            }
            .buttonStyle(PrimaryButtonStyle())
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

struct MacroCard: View {
    let macro: Macro
    let onEdit: () -> Void
    @Environment(MacroRunner.self) private var runner

    var body: some View {
        let running = runner.running == macro.id
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                IconBadge(symbol: macro.symbol, size: 34)
                Spacer()
                Button(action: onEdit) { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            Text(macro.name).font(.headline).lineLimit(1)
            Text("\(macro.steps.count) steps" + (macro.repeatCount > 1 ? " · ×\(macro.repeatCount)" : ""))
                .font(.caption).foregroundStyle(.secondary)
            Button {
                running ? runner.stop() : runner.run(macro)
            } label: {
                Label(running ? "Stop" : "Run", systemImage: running ? "stop.fill" : "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .tint(running ? .orange : Theme.accent)
            .disabled(macro.steps.isEmpty)
        }
        .padding(14)
        .frame(width: 170)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
