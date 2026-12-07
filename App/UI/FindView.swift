import SwiftUI

struct FindView: View {
    @Environment(AppModel.self) private var app
    @Environment(RemoteStore.self) private var store
    @State private var path = NavigationPath()
    @State private var query = ""
    @State private var scanning = false
    @State private var scope = FinderScope()
    @State private var brand: Brand?
    @State private var brandsInCategory: [Brand] = []
    @State private var codeCount = 0
    @State private var bruteSeconds = 0.0
    @State private var results: [ModelSearch.Result] = []
    @FocusState private var searchFocused: Bool

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    searchBar
                    if trimmed.isEmpty {
                        home
                    } else {
                        liveResults
                    }
                }
                .padding(16)
                .animation(.snappy, value: trimmed.isEmpty)
            }
            .scrollDismissesKeyboard(.immediately)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Find")
            .toolbar { ToolbarItem(placement: .topBarLeading) { DongleStatusPill() } }
            .navigationDestination(for: FindRoute.self) { FindDestination(route: $0) }
            .navigationDestination(for: DBRemote.self) { RemotePreview(remote: app.draft(from: $0)) }
            .sheet(isPresented: $scanning) { ScannerSheet { query = $0 } }
            .task(id: query) {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                results = app.search?.search(query, limit: 40) ?? []
            }
            .task(id: scope) { await refreshScope() }
            .onChange(of: scope.category) { brand = nil }
        }
    }

    // MARK: Search

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Brand or model, e.g. Samsung UN55TU7000", text: $query)
                .focused($searchFocused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain)
            }
            if TextScannerView.isAvailable {
                Button { scanning = true } label: {
                    Image(systemName: "text.viewfinder")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Theme.accentGradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Scan model number")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(minHeight: 50)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder private var liveResults: some View {
        let parsed = app.search?.parse(query)
        if let hint = interpretation(parsed) {
            Label(hint, systemImage: "wand.and.stars")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
        }
        if results.isEmpty {
            ContentUnavailableView.search(text: trimmed)
                .padding(.top, 30)
        } else {
            NavigationLink(value: FindRoute.halvingWithin(remoteIDs: results.map(\.remote.id),
                                                          category: parsed?.category ?? results[0].remote.category,
                                                          button: .volUp)) {
                HStack(spacing: 12) {
                    IconBadge(symbol: "square.split.2x1.fill", size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Not sure which one?").font(.subheadline.weight(.semibold))
                        Text("Test all \(results.count) with Quick Find").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
                }
                .card(padding: 12)
            }
            .buttonStyle(.plain)

            ForEach(groups) { group in
                Text(group.match.title.uppercased())
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                VStack(spacing: 0) {
                    ForEach(group.items) { r in
                        NavigationLink(value: r.remote) { ResultRow(remote: r.remote) }
                            .buttonStyle(.plain)
                        if r.id != group.items.last?.id { Divider().padding(.leading, 62) }
                    }
                }
                .card(padding: 0)
            }
        }
    }

    private func interpretation(_ p: ModelSearch.Parsed?) -> String? {
        guard let p, let db = app.database else { return nil }
        var parts: [String] = []
        if !p.brandIDs.isEmpty {
            let names = Set(db.brands.filter { p.brandIDs.contains($0.id) }.map(\.name)).sorted()
            parts.append((p.brandGuessed ? "Did you mean " : "Brand: ") + names.prefix(2).joined(separator: ", ")
                         + (p.brandGuessed ? "?" : ""))
        }
        if let c = p.category { parts.append("Device: \(c.title)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private struct Group: Identifiable {
        let match: ModelSearch.Result.Match
        let items: [ModelSearch.Result]
        var id: Int { match.rawValue }
    }

    private var groups: [Group] {
        let byMatch = Dictionary(grouping: results, by: \.match)
        return byMatch.keys.sorted(by: >).map { Group(match: $0, items: byMatch[$0] ?? []) }
    }

    // MARK: Home

    private var currentScope: FinderScope {
        var s = scope
        s.brandID = brand?.id
        s.brandName = brand?.name
        return s
    }

    private var questionEstimate: Int {
        codeCount <= 1 ? 1 : Int(ceil(log2(Double(codeCount))))
    }

    @ViewBuilder private var home: some View {
        Text("What are you controlling?").font(.title3.bold()).padding(.top, 4)
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(DeviceCategory.allCases.filter { $0 != .other }) { c in
                    CategoryChip(category: c, selected: scope.category == c) {
                        withAnimation(.snappy) { scope.category = c }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .padding(.horizontal, -16)

        HStack(spacing: 10) {
            NavigationLink {
                BrandPicker(brands: brandsInCategory, selection: $brand)
            } label: {
                OptionTile(title: "Brand", value: brand?.name ?? "Any", symbol: "tag.fill")
            }
            .buttonStyle(.plain)
            Menu {
                Picker("Test with", selection: $scope.button) {
                    ForEach(TestButton.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
            } label: {
                OptionTile(title: "Test with", value: scope.button.title, symbol: scope.button.symbol)
            }
            .buttonStyle(.plain)
        }

        NavigationLink(value: FindRoute.halving(currentScope)) {
            FeatureCard(title: "Quick Find", symbol: "square.split.2x1.fill",
                        subtitle: "Sends half the codes, you say if it reacted. About \(questionEstimate) questions.",
                        badge: "Recommended", colors: [Theme.accent, Theme.violet])
        }
        .buttonStyle(.plain)

        NavigationLink(value: FindRoute.bruteForce(currentScope)) {
            FeatureCard(title: "Brute Force", symbol: "bolt.fill",
                        subtitle: "Fires all \(codeCount) codes in about \(Durations.format(seconds: bruteSeconds)). Tap the moment it reacts.",
                        badge: nil, colors: [Color(red: 1, green: 0.6, blue: 0.2), Color(red: 0.95, green: 0.3, blue: 0.3)])
        }
        .buttonStyle(.plain)

        Text("Tools").font(.title3.bold()).padding(.top, 6)
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            NavigationLink(value: FindRoute.universal(currentScope)) {
                ToolTile(title: "Universal remote", subtitle: brand.map { "\($0.name) \(scope.category.title)" } ?? "Pick a brand to start",
                         symbol: "av.remote.fill", colors: Theme.colors(for: scope.category))
            }
            NavigationLink(value: FindRoute.macro(nil)) {
                ToolTile(title: "New macro", subtitle: "Chain buttons with delays", symbol: "sparkles",
                         colors: [Color(red: 0.2, green: 0.75, blue: 0.55), Color(red: 0.1, green: 0.5, blue: 0.75)])
            }
            NavigationLink(value: FindRoute.calibrate) {
                ToolTile(title: "Calibrate", subtitle: "Match the signal to your dongle", symbol: "waveform",
                         colors: [Color(red: 1, green: 0.55, blue: 0.2), Color(red: 0.93, green: 0.25, blue: 0.36)])
            }
            NavigationLink(value: FindRoute.hits) {
                ToolTile(title: "Recent finds", subtitle: store.hits.isEmpty ? "Nothing yet" : "\(store.hits.count) saved codes",
                         symbol: "clock.arrow.circlepath", colors: [Color(red: 0.45, green: 0.5, blue: 0.6), Color(red: 0.25, green: 0.3, blue: 0.42)])
            }
        }
        .buttonStyle(.plain)

        Text("Tip: the remote's own model number (on its back or under the batteries) often matches best. Tap the scan button to read it off a label.")
            .font(.footnote).foregroundStyle(.secondary)
            .padding(.top, 4)
    }

    private func refreshScope() async {
        guard let db = app.database else { return }
        let candidates = db.candidates(buttons: scope.button.dbButtons, categories: [scope.category])
        codeCount = candidates.count
        let gapUs = app.transmitter.settings.interCodeGapMs * 1000
        bruteSeconds = Double(candidates.reduce(0) { $0 + (db.signal($1.id)?.duration ?? 110_000) + gapUs }) / 1_000_000
        let ids = Set(db.remotes.filter { $0.category == scope.category }.map(\.brandID))
        brandsInCategory = db.brands.filter { ids.contains($0.id) }
    }
}

// MARK: - Pieces

struct OptionTile: View {
    let title: String
    let value: String
    let symbol: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Theme.accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.subheadline.weight(.semibold)).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.tertiary)
        }
        .card(padding: 12, radius: 16)
    }
}

struct FeatureCard: View {
    let title: String
    let symbol: String
    let subtitle: String
    let badge: String?
    let colors: [Color]

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title2.weight(.bold))
                .frame(width: 48, height: 48)
                .background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title).font(.title3.bold())
                    if let badge {
                        Text(badge.uppercased())
                            .font(.caption2.weight(.heavy))
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(.white.opacity(0.25), in: Capsule())
                    }
                }
                Text(subtitle).font(.subheadline).opacity(0.9).multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.right").font(.headline).opacity(0.8)
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: colors[0].opacity(0.3), radius: 12, y: 6)
    }
}

struct ToolTile: View {
    let title: String
    let subtitle: String
    let symbol: String
    let colors: [Color]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            IconBadge(symbol: symbol, gradient: LinearGradient(colors: colors, startPoint: .topLeading,
                                                               endPoint: .bottomTrailing), size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
        .card(padding: 14, radius: 18)
    }
}

struct ResultRow: View {
    let remote: DBRemote

    var body: some View {
        HStack(spacing: 12) {
            IconBadge(symbol: remote.category.symbol, gradient: Theme.gradient(for: remote.category), size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(remote.brand) ").font(.subheadline.weight(.semibold))
                    + Text(remote.displayModel).font(.subheadline)
                Text([remote.category.title, "\(remote.buttonCount) buttons"].joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

// MARK: - Model lookup (full list)

struct ModelLookupView: View {
    @Environment(AppModel.self) private var app
    @State private var query: String
    @State private var results: [ModelSearch.Result] = []

    init(query: String) {
        _query = State(initialValue: query)
    }

    var body: some View {
        List(results) { r in
            NavigationLink(value: r.remote) { ResultRow(remote: r.remote) }
                .listRowInsets(EdgeInsets())
        }
        .overlay {
            if results.isEmpty { ContentUnavailableView.search(text: query) }
        }
        .navigationTitle("Results")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
        .task(id: query) { results = app.search?.search(query, limit: 120) ?? [] }
    }
}

// MARK: - Preview of a remote before saving

struct RemotePreview: View {
    @State var remote: SavedRemote
    @Environment(RemoteStore.self) private var store
    @Environment(AppModel.self) private var app
    @State private var naming = false
    @State private var saved = false
    @State private var editing = false

    var body: some View {
        RemoteView(remote: remote, editing: editing) { remote = $0 }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Text(saved ? "Saved to your remotes." : "Try a few buttons. Tap Edit to remove wrong ones.")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                    if saved {
                        Button("Open my remotes") { app.selectedTab = .remotes }
                            .buttonStyle(SoftButtonStyle(tint: .white))
                    } else {
                        Button { naming = true } label: { Label("Save remote", systemImage: "square.and.arrow.down.fill") }
                            .buttonStyle(PrimaryButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 6)
                .background(.ultraThinMaterial.opacity(0.9))
                .environment(\.colorScheme, .dark)
            }
            .navigationTitle(remote.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                Button(editing ? "Done" : "Edit") { withAnimation { editing.toggle() } }
            }
            .alert("Save remote", isPresented: $naming) {
                TextField("Name", text: $remote.name)
                Button("Save") {
                    store.add(remote)
                    saved = true
                }
                Button("Cancel", role: .cancel) {}
            }
    }
}
