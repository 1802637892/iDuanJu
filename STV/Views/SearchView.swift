import SwiftUI

struct SearchView: View {
    var pushed = false
    var initialQuery: String? = nil
    var initialSource: DramaSource? = nil
    var startEditingHistory = false
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var submitted = ""
    @State private var source: DramaSource
    @StateObject private var pager = Pager()
    @State private var suggestions: [HGSeries] = []
    @State private var suggestionTask: Task<Void, Never>?
    @State private var hot: [HGSeries] = []
    @State private var hotError: Error?
    @State private var discoverSeed = 0
    /// 搜索发现 picks for the current seed (shuffled once, not per body).
    @State private var discover: [String] = []
    @State private var editingHistory = false
    @Environment(\.layoutMetrics) private var layout
    @ObservedObject private var gate = SourceGate.shared
    @ObservedObject private var pluginStore = PluginStore.shared

    @MainActor
    init(pushed: Bool = false, initialQuery: String? = nil, initialSource: DramaSource? = nil, startEditingHistory: Bool = false) {
        self.pushed = pushed
        let trimmedInitial = initialQuery?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.initialQuery = trimmedInitial?.isEmpty == false ? trimmedInitial : nil
        self.initialSource = initialSource
        self.startEditingHistory = startEditingHistory
        let resolved: DramaSource = {
            if let initialSource, SourceGate.shared.searchSources.contains(initialSource) { return initialSource }
            #if DEBUG
            if let s = DramaSource(rawValue: ProcessInfo.processInfo.environment["STV_SEARCH_SOURCE"] ?? "") { return s }
            #endif
            return SourceGate.shared.searchSources.first ?? .hongguo
        }()
        _source = State(initialValue: resolved)
        _query = State(initialValue: trimmedInitial ?? "")
    }

    private var searchPlaceholder: String {
        gate.searchSources.isEmpty ? "请先安装片源插件" : "搜索\(source.label)"
    }

    var body: some View {
        ScrollView {
            if gate.searchSources.isEmpty {
                VStack(spacing: 16) {
                    DSEmptyState("暂未安装片源插件", systemImage: "puzzlepiece.extension", message: "请前往「我的 → 插件」安装视频或短剧插件后再进行搜索。")
                    NavigationLink(value: Route.plugins) { PillButtonLabel(title: "前往插件管理") }.buttonStyle(PressScale())
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 72)
            } else if submitted.isEmpty {
                if !suggestions.isEmpty {
                    suggestionList
                } else {
                    landing
                }
            } else {
                results
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .liquidTopBar {
            let sources = gate.searchSources
            VStack(spacing: 6) {
                SearchField(text: $query, placeholder: searchPlaceholder, floating: true, onSubmit: submit, onCancel: pushed ? { dismiss() } : (submitted.isEmpty ? nil : { query = ""; submitted = "" }))
                    .padding(.horizontal, 16)
                if sources.count > 1 {
                    TextTabStrip(items: sources, selection: $source, label: { $0.label }, floating: true)
                }
            }
            .padding(.top, 4).padding(.bottom, 8)
        }
        .background(STVTheme.bg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task {
            if startEditingHistory { editingHistory = true }
            if let q = initialQuery, submitted.isEmpty, !q.isEmpty { query = q; submit() }
            if hot.isEmpty { await loadHot() }
        }
        .onDisappear {
            suggestionTask?.cancel()
        }
        .compatOnChange(of: query) { value in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !submitted.isEmpty && trimmed != submitted { submitted = "" }
            updateSuggestions(value)
        }
        .compatOnChange(of: source) {
            suggestionTask?.cancel()
            suggestions = []
            if !submitted.isEmpty { run() }
            else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { submit() }
        }
        .compatOnChange(of: gate.searchSources) {
            if let first = gate.searchSources.first, !gate.searchSources.contains(source) { source = first }
        }
        .compatOnChange(of: pluginStore.revision) {
            if let first = gate.searchSources.first, !gate.searchSources.contains(source) { source = first }
            Task { await loadHot() }
        }
        .compatOnChange(of: hot.count) { reshuffle() }
        .compatOnChange(of: discoverSeed) { reshuffle() }
    }

    // MARK: landing

    private func reshuffle() {
        guard hot.count > 3 else { discover = []; return }
        var rng = SeededRNG(seed: UInt64(discoverSeed + 1))
        withAnimation(DS.select) { discover = Array(hot.dropFirst(3).map(\.title).shuffled(using: &rng).prefix(8)) }
    }

    @ViewBuilder private var landing: some View {
        VStack(alignment: .leading, spacing: 20) {
            SearchHistorySection(editing: $editingHistory, pick: pick)
            if !discover.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "搜索发现") {
                        Button { discoverSeed += 1 } label: {
                            Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 15, weight: .medium)).foregroundStyle(STVTheme.secondary)
                                .contentShape(Rectangle().inset(by: -12))
                        }
                        .buttonStyle(PressScale()).accessibilityLabel("换一批")
                    }
                    ChipFlow(items: discover, accent: { t in t == discover.first ? "热" : (discover.count > 1 && t == discover[1] ? "荐" : nil) }) { pick($0) }
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "搜索实时排行")
                if let hotError, hot.isEmpty { ErrorStateView(error: hotError) { Task { await loadHot() } } }
                else if hot.isEmpty {
                    HStack(spacing: 8) { ForEach(0..<3, id: \.self) { _ in ShimmerBlock().aspectRatio(0.6, contentMode: .fit) } }.padding(.horizontal, 16)
                } else {
                    HStack(spacing: 8) {
                        ForEach(0..<min(3, hot.count), id: \.self) { i in TopRankCard(series: hot[i], rank: i + 1) }
                    }.padding(.horizontal, 16)
                    LazyVGrid(columns: layout.wideGridItems(spacing: 14), spacing: 14) {
                        ForEach(Array(hot.dropFirst(3).enumerated()), id: \.element.id) { i, s in CompactRankRow(series: s, rank: i + 4) }
                    }.padding(.horizontal, 16)
                }
            }
        }.padding(.vertical, 8)
    }

    // MARK: results

    @ViewBuilder private var results: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let e = pager.error, pager.items.isEmpty { ErrorStateView(error: e) { run() } }
            else if !pager.isLoading && pager.items.isEmpty {
                DSEmptyState("无搜索结果", systemImage: "magnifyingglass", message: "没有找到与“\(submitted)”相关的内容")
            } else {
                NumberedGrid(items: pager.items, numbered: false, hasMore: pager.hasMore, loading: pager.isLoading) { pager.loadMore() }
            }
        }.padding(.vertical, 8)
    }

    @ViewBuilder private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(suggestions, id: \.id) { item in
                NavigationLink(value: Route.series(item)) {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(STVTheme.tertiary)
                        Text(item.title).dsFont(15, relativeTo: .subheadline).foregroundStyle(STVTheme.text).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.left").font(.caption2).foregroundStyle(STVTheme.tertiary)
                    }
                    .padding(.horizontal, 16).frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(DSRowPress())
                if item.id != suggestions.last?.id { Hairline().padding(.leading, 42) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .dsCard(18)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func updateSuggestions(_ value: String) {
        suggestionTask?.cancel()
        suggestions = []
        let q = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard submitted.isEmpty, !q.isEmpty, let pid = source.pluginID, PluginRuntime.supportsCapability(pid, "suggestions") else { return }
        let currentSource = source
        suggestionTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            let result = try? await JSVideoProvider(source: currentSource).suggestions(q)
            guard !Task.isCancelled,
                  query.trimmingCharacters(in: .whitespacesAndNewlines) == q,
                  submitted.isEmpty, source == currentSource else { return }
            suggestions = result ?? []
        }
    }

    private func pick(_ t: String) { query = t; submit() }
    private func submit() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines); guard !q.isEmpty, !gate.searchSources.isEmpty else { return }
        if !gate.searchSources.contains(source), let first = gate.searchSources.first { source = first }
        suggestionTask?.cancel(); suggestions = []
        LibraryStore.shared.addSearch(q); submitted = q; run()
    }
    private func run() {
        let q = submitted; guard !q.isEmpty else { return }
        final class PageBox: @unchecked Sendable { var next = 1 }
        let pageBox = PageBox()
        let currentSource = source
        if currentSource.pluginID != nil {
            let prov = JSVideoProvider(source: currentSource)
            pager.reset { prev, seen in
                let p = seen.isEmpty ? 1 : pageBox.next
                let res = try await prov.search(q, page: p, cursor: seen.isEmpty ? nil : prev.nextCursor)
                pageBox.next = p + 1
                return res
            }
        } else if let p = Sites.provider(currentSource) {
            pager.reset { _, seen in
                let pageNo = seen.isEmpty ? 1 : pageBox.next
                let res = try await p.search(q, page: pageNo)
                pageBox.next = pageNo + 1
                return res
            }
        }
    }
    private func loadHot() async {
        let candidates = PluginStore.shared.visiblePlugins.filter { $0.enabled && [.video, .shortdrama].contains($0.manifest.type) }
        let chosen = candidates.first(where: { !$0.manifest.adult && ($0.cachedCategories.contains(where: { $0.id.contains("hot_search") || $0.isRank }) || PluginRuntime.supportsCapability($0.id, "peopleRank")) })
            ?? candidates.first(where: { !$0.manifest.adult })
            ?? candidates.first
        guard let firstPlugin = chosen else {
            hot = []; hotError = nil; return
        }
        let prov = JSVideoProvider(source: .plugin(firstPlugin.id))
        do {
            var cats = PluginStore.shared.plugin(firstPlugin.id)?.cachedCategories ?? []
            var homePage: HGPage?
            if cats.isEmpty {
                homePage = try? await prov.list(SiteCategory(id: JSVideoProvider.homeID, title: "推荐", path: JSVideoProvider.homeID), page: 1)
                cats = PluginStore.shared.plugin(firstPlugin.id)?.cachedCategories ?? []
            }
            let hotCat = cats.first(where: { $0.id.contains("hot_search") })
                ?? cats.first(where: \.isRank)
            if let hotCat {
                let sc = SiteCategory(id: hotCat.id, title: hotCat.name, path: hotCat.id, isRank: hotCat.isRank, group: hotCat.group)
                let p1 = try await prov.listBoard(sc, prev: HGPage(items: [], hasMore: true, nextOffset: 0), seenIds: [])
                var all = p1.items
                if all.count < 23 && p1.hasMore {
                    if let p2 = try? await prov.listBoard(sc, prev: p1, seenIds: all.map(\.seriesId)) {
                        var seen = Set(all.map(\.id))
                        all += p2.items.filter { seen.insert($0.id).inserted }
                    }
                }
                hot = Array(all.prefix(23)); hotError = nil
            } else {
                let p = if let homePage, !homePage.items.isEmpty { homePage }
                        else { try await prov.list(SiteCategory(id: JSVideoProvider.homeID, title: "推荐", path: JSVideoProvider.homeID), page: 1) }
                hot = Array(p.items.prefix(23)); hotError = nil
            }
        } catch { hotError = error }
    }
}

/// Own view: the library also publishes playback progress, which is no business of the search page.
private struct SearchHistorySection: View {
    @Binding var editing: Bool
    let pick: (String) -> Void
    @ObservedObject private var library = LibraryStore.shared
    var body: some View {
        if !library.searchHistory.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "历史搜索") {
                    HStack(spacing: 18) {
                        if editing {
                            Button("全部删除") { library.clearSearch(); editing = false }.foregroundStyle(DSTone.danger)
                            Button("完成") { withAnimation(DS.select) { editing = false } }.foregroundStyle(STVTheme.accent)
                        } else {
                            Button { withAnimation(DS.select) { editing = true } } label: {
                                Image(systemName: "trash").foregroundStyle(STVTheme.secondary).contentShape(Rectangle().inset(by: -12))
                            }
                            .accessibilityLabel("编辑历史搜索")
                        }
                    }
                    .font(.system(size: 14, weight: .medium))
                    .buttonStyle(PressScale())
                }
                ChipFlow(items: library.searchHistory, onRemove: editing ? { t in withAnimation(DS.select) { library.removeSearch(t) } } : nil) { t in
                    if editing { withAnimation(DS.select) { library.removeSearch(t) } } else { pick(t) }
                }
            }
        }
    }
}

struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
}
