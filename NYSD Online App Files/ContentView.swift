import Foundation
import MapKit
import SwiftUI
import WebKit

// Main application view: owns the tab navigation and the tab-specific data states.
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var quickActionSceneDelegate: QuickActionSceneDelegate
    @State private var selectedTab: AppTab = .home
    @AppStorage("noticeDisplayFontScale") private var displayFontScale = 1.0
    @State private var isPreloadingListings = false
    @State private var preloadFailureCount = 0
    @State private var notices: [CourtPost] = []
    @State private var lastUpdated: Date?
    @State private var loadError: LocalizedStringResource?
    @State private var isLoading = false

    private let minimumFontScale = 0.8
    private let maximumFontScale = 1.6

    var body: some View {
        TabView(selection: $selectedTab) {
            // The Home tab presents the court seal and background cache status.
            WelcomeScreen(
                isPreloadingListings: isPreloadingListings,
                preloadFailureCount: preloadFailureCount
            )
                .tabItem {
                    Label("Home", systemImage: "building.columns")
                }
                .tag(AppTab.home)

            RulesView()
                .tabItem {
                    Label("Rules", systemImage: "book.closed")
                }
                .tag(AppTab.localRules)

            RulingsView()
                .tabItem {
                    Label("Rulings", systemImage: "doc.text.magnifyingglass")
                }
                .tag(AppTab.rulingsOfInterest)

            JudgesView()
                .tabItem {
                    Label("Judges", systemImage: "person.3")
                }
                .tag(AppTab.judges)

            NavigationStack {
                Group {
                    if notices.isEmpty {
                        ContentUnavailableView {
                            Label("Notice to the Bar", systemImage: "doc.text")
                        } description: {
                            if let loadError {
                                Text(loadError)
                            } else {
                                Text("Loading the latest notices…")
                            }
                        } actions: {
                            if loadError != nil {
                                Button("Try Again") {
                                    Task { await refresh() }
                                }
                            }
                        }
                    } else {
                        List {
                            if let loadError {
                                Section {
                                    Label {
                                        Text(loadError)
                                    } icon: {
                                        Image(systemName: "exclamationmark.triangle")
                                    }
                                        .foregroundStyle(.orange)
                                }
                            }

                            ForEach(notices) { post in
                                CourtPostRow(post: post, fontScale: displayFontScale)
                            }
                        }
                        .listStyle(.insetGrouped)
                        .refreshable {
                            await refresh()
                        }
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            if let lastUpdated {
                                LastUpdatedFooter(date: lastUpdated)
                            }
                        }
                    }
                }
                .navigationTitle("Notice to the Bar")
                .toolbar {
                    ReaderToolbar(
                        displayFontScale: $displayFontScale,
                                                isLoading: isLoading,
                        refreshLabel: "Refresh notices"
                    ) {
                        Task { await refresh() }
                    }
                }
                .task {
                    await refresh()
                    while !Task.isCancelled {
                        do {
                            try await Task.sleep(for: .seconds(900))
                        } catch {
                            break
                        }
                        await refresh()
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active, !isLoading {
                        Task { await refresh() }
                    }
                }
            }
            .tabItem {
                Label("Notice to the Bar", systemImage: "doc.text")
            }
            .tag(AppTab.notices)

            NewsEventsView()
                .tabItem {
                    Label("News & Events", systemImage: "newspaper")
                }
                .tag(AppTab.news)

            SearchView(isPreloadingListings: isPreloadingListings)
                .tabItem {
                    Label("Search", systemImage: "magnifyingglass")
                }
                .tag(AppTab.search)

        }
        .onChange(of: quickActionSceneDelegate.pendingQuickAction) { _, action in
            handleQuickAction(action)
        }
        .onAppear {
            handleQuickAction(quickActionSceneDelegate.pendingQuickAction)
        }
        .task {
            // Warm the disk-backed HTML cache so later tab loads can start quickly.
            isPreloadingListings = true
            preloadFailureCount = await CourtPostService.preloadListings()
            isPreloadingListings = false
        }
    }

    private func refresh() async {
        // Ignore overlapping refresh requests while one is already in progress.
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            notices = try await CourtPostService.fetchNotices()
            lastUpdated = .now
            loadError = nil
        } catch {
            loadError = "Couldn’t load the latest notices. Check your connection and try again."
        }
    }

    private func handleQuickAction(_ action: QuickAction?) {
        guard let action else { return }
        selectedTab = action.destination
        quickActionSceneDelegate.pendingQuickAction = nil
    }
}

// Displays a rule result in app-wide Search and opens the document in the web view.
private struct SearchCourtRuleRow: View {
    let rule: CourtRule
    let fontScale: Double

    @ScaledMetric(relativeTo: .body) private var bodySize = 17

    var body: some View {
        NavigationLink {
            InAppWebView(
                url: rule.url,
                title: rule.title,
                shareAccessibilityLabel: "Share document"
            )
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                if let effectiveDate = rule.effectiveDate {
                    Text(effectiveDate)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Text(rule.title)
                    .font(.system(size: bodySize * fontScale))
                    .foregroundStyle(.primary)
            }
        }
    }
}

// Searches cached court listings without requiring a network request.
private struct SearchView: View {
    let isPreloadingListings: Bool

    @AppStorage("noticeDisplayFontScale") private var displayFontScale = 1.0
    @State private var notices: [CourtPost] = []
    @State private var events: [CourtPost] = []
    @State private var districtJudges: [Judge] = []
    @State private var magistrateJudges: [Judge] = []
    @State private var localRules: [CourtRule] = []
    @State private var ecfRules: [CourtRule] = []
    @State private var rulings: [CourtRuling] = []
    @State private var searchText = ""
    @State private var loadError: LocalizedStringResource?
    @State private var isLoading = false

    var body: some View {
        NavigationStack {
            Group {
                if isLoading && isEmpty {
                    ProgressView("Loading cached information…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let loadError {
                    ContentUnavailableView {
                        Label("Search Unavailable", systemImage: "magnifyingglass")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("Try Again") {
                            Task { await loadCachedListings() }
                        }
                    }
                } else if isEmpty {
                    ContentUnavailableView {
                        Label("No Cached Information", systemImage: "externaldrive")
                    } description: {
                        Text("Open the other tabs while online to cache court information for search.")
                    }
                } else if normalizedSearchText.isEmpty {
                    ContentUnavailableView {
                        Label("Search Court Information", systemImage: "magnifyingglass")
                    } description: {
                        Text("Search cached notices, news, events, judges, rules, and rulings.")
                    }
                } else if matchingNotices.isEmpty
                            && matchingEvents.isEmpty
                            && matchingDistrictJudges.isEmpty
                            && matchingMagistrateJudges.isEmpty
                            && matchingLocalRules.isEmpty
                            && matchingECFRules.isEmpty
                            && matchingRulings.isEmpty {
                    ContentUnavailableView.search(text: normalizedSearchText)
                } else {
                    List {
                        if !matchingNotices.isEmpty {
                            Section("Notice to the Bar") {
                                ForEach(matchingNotices) { post in
                                    CourtPostRow(post: post, fontScale: displayFontScale)
                                }
                            }
                        }

                        if !matchingEvents.isEmpty {
                            Section("News & Events") {
                                ForEach(matchingEvents) { post in
                                    CourtPostRow(post: post, fontScale: displayFontScale)
                                }
                            }
                        }

                        if !matchingDistrictJudges.isEmpty {
                            Section("District Judges") {
                                ForEach(matchingDistrictJudges) { judge in
                                    JudgeNameRow(judge: judge, fontScale: displayFontScale)
                                }
                            }
                        }

                        if !matchingMagistrateJudges.isEmpty {
                            Section("Magistrate Judges") {
                                ForEach(matchingMagistrateJudges) { judge in
                                    JudgeNameRow(judge: judge, fontScale: displayFontScale)
                                }
                            }
                        }

                        if !matchingLocalRules.isEmpty {
                            Section("Local Rules") {
                                ForEach(matchingLocalRules) { rule in
                                    SearchCourtRuleRow(rule: rule, fontScale: displayFontScale)
                                }
                            }
                        }

                        if !matchingECFRules.isEmpty {
                            Section("ECF Rules") {
                                ForEach(matchingECFRules) { rule in
                                    SearchCourtRuleRow(rule: rule, fontScale: displayFontScale)
                                }
                            }
                        }

                        if !matchingRulings.isEmpty {
                            Section("Rulings of Interest") {
                                ForEach(matchingRulings) { ruling in
                                    SearchCourtRulingRow(ruling: ruling, fontScale: displayFontScale)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .refreshable {
                        await loadCachedListings()
                    }
                }
            }
            .navigationTitle("Search")
            .searchable(text: $searchText, prompt: "Search court information")
            .task {
                await loadCachedListings()
            }
            .onChange(of: isPreloadingListings) { _, isPreloading in
                if !isPreloading {
                    Task { await loadCachedListings() }
                }
            }
        }
    }

    private var normalizedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isEmpty: Bool {
        notices.isEmpty
            && events.isEmpty
            && districtJudges.isEmpty
            && magistrateJudges.isEmpty
            && localRules.isEmpty
            && ecfRules.isEmpty
            && rulings.isEmpty
    }

    // Filter each category by the title and available metadata, using the same search text.
    private var matchingNotices: [CourtPost] {
        notices.filter { matches($0.title, $0.content, $0.date) }
    }

    private var matchingEvents: [CourtPost] {
        events.filter { matches($0.title, $0.content, $0.date) }
    }

    private var matchingDistrictJudges: [Judge] {
        districtJudges.filter { matches($0.name) }
    }

    private var matchingMagistrateJudges: [Judge] {
        magistrateJudges.filter { matches($0.name) }
    }

    private var matchingLocalRules: [CourtRule] {
        localRules.filter { matches($0.title, $0.effectiveDate) }
    }

    private var matchingECFRules: [CourtRule] {
        ecfRules.filter { matches($0.title, $0.effectiveDate) }
    }

    private var matchingRulings: [CourtRuling] {
        rulings.filter { matches($0.title, $0.postingDate, $0.caseNumber) }
    }

    private func matches(_ values: String?...) -> Bool {
        !normalizedSearchText.isEmpty
            && values.compactMap { $0 }.contains {
                $0.localizedStandardContains(normalizedSearchText)
            }
    }

    // Load cached HTML snapshots and parse them back into searchable SwiftUI models.
    private func loadCachedListings() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let listings = try await CourtPostService.fetchCachedSearchListings()
            notices = listings.notices
            events = listings.events
            districtJudges = listings.districtJudges
            magistrateJudges = listings.magistrateJudges
            localRules = listings.localRules
            ecfRules = listings.ecfRules
            rulings = listings.rulings
            loadError = nil
        } catch {
            loadError = "Couldn’t search cached court information. Try again."
        }
    }
}

private struct SearchCourtRulingRow: View {
    let ruling: CourtRuling
    let fontScale: Double

    @ScaledMetric(relativeTo: .body) private var bodySize = 17

    var body: some View {
        NavigationLink {
            InAppWebView(
                url: ruling.pdfURL,
                title: ruling.title,
                shareAccessibilityLabel: "Share ruling PDF"
            )
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(ruling.postingDate)
                    .font(.system(size: bodySize * CGFloat(fontScale) * 0.85))
                    .foregroundStyle(.red)

                Text(ruling.title)
                    .font(.system(size: bodySize * CGFloat(fontScale), weight: .semibold))
                    .foregroundStyle(.primary)

                if let caseNumber = ruling.caseNumber {
                    Text(caseNumber)
                        .font(.system(size: bodySize * CGFloat(fontScale) * 0.85))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
    }
}

private struct WelcomeScreen: View {
    let isPreloadingListings: Bool
    let preloadFailureCount: Int

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 24) {
                    Spacer(minLength: 24)

                    Text("US District Court")
                        .font(.largeTitle.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.blue)

                    Image("seal-2")
                        .resizable()
                        .scaledToFit()
                        .frame(
                            maxWidth: min(geometry.size.width * 0.68, 260),
                            maxHeight: min(geometry.size.height * 0.42, 260)
                        )
                        .accessibilityLabel("United States District Court seal")

                    Text("Southern District of New York")
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.blue)

                    if isPreloadingListings {
                        ProgressView("Loading court pages…")
                            .font(.footnote)
                    } else if preloadFailureCount > 0 {
                        Text("Some pages couldn’t refresh. Cached data will be used when available.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    Spacer(minLength: 24)
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: geometry.size.height)
                .padding(.horizontal, 24)
            }
        }
    }
}

// A reusable row for notices and news items, with font scaling applied consistently.
private struct CourtPostRow: View {
    let post: CourtPost
    let fontScale: Double

    @ScaledMetric(relativeTo: .subheadline) private var subheadlineSize = 15
    @ScaledMetric(relativeTo: .headline) private var headlineSize = 17
    @ScaledMetric(relativeTo: .body) private var bodySize = 17

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let date = post.date {
                Text(date)
                    .font(.system(size: subheadlineSize * CGFloat(fontScale)))
                    .foregroundStyle(.red)
            }

            Text(post.title)
                .font(.system(size: headlineSize * CGFloat(fontScale), weight: .semibold))

            if let content = post.content {
                Text(content)
                    .font(.system(size: bodySize * CGFloat(fontScale)))
            }

            if let link = post.link {
                let isPDF = link.pathExtension.lowercased() == "pdf"
                NavigationLink {
                    InAppWebView(
                        url: link,
                        title: post.title,
                        shareAccessibilityLabel: "Share notice link"
                    )
                } label: {
                    Label {
                        Text(
                            isPDF
                                ? LocalizedStringResource("View PDF")
                                : LocalizedStringResource("Open Related Page")
                        )
                    } icon: {
                        Image(systemName: isPDF ? "doc.richtext" : "arrow.up.right.square")
                    }
                }
                .font(.system(size: subheadlineSize * CGFloat(fontScale), weight: .semibold))
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 6)
    }
}

// Lists the News & Events page, with periodic, pull-to-refresh, and foreground refresh behavior.
private struct NewsEventsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("noticeDisplayFontScale") private var displayFontScale = 1.0
    @State private var events: [CourtPost] = []
    @State private var lastUpdated: Date?
    @State private var loadError: LocalizedStringResource?
    @State private var isLoading = false

    private let minimumFontScale = 0.8
    private let maximumFontScale = 1.6

    var body: some View {
        NavigationStack {
            Group {
                if events.isEmpty {
                    ContentUnavailableView {
                        Label("News & Events", systemImage: "newspaper")
                    } description: {
                        if let loadError {
                            Text(loadError)
                        } else {
                            Text("Loading the latest news and events…")
                        }
                    } actions: {
                        if loadError != nil {
                            Button("Try Again") {
                                Task { await refresh() }
                            }
                        }
                    }
                } else {
                    List {
                        if let loadError {
                            Section {
                                Label {
                                    Text(loadError)
                                } icon: {
                                    Image(systemName: "exclamationmark.triangle")
                                }
                                .foregroundStyle(.orange)
                            }
                        }

                        ForEach(events) { post in
                            CourtPostRow(post: post, fontScale: displayFontScale)
                        }
                    }
                    .listStyle(.insetGrouped)
                    .refreshable {
                        await refresh()
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if let lastUpdated {
                            LastUpdatedFooter(date: lastUpdated)
                        }
                    }
                }
            }
            .navigationTitle("News & Events")
            .toolbar {
                ReaderToolbar(
                    displayFontScale: $displayFontScale,
                                        isLoading: isLoading,
                    refreshLabel: "Refresh news and events"
                ) {
                    Task { await refresh() }
                }
            }
            .task {
                await refresh()
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: .seconds(900))
                    } catch {
                        break
                    }
                    await refresh()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, !isLoading {
                    Task { await refresh() }
                }
            }
        }
    }

    private func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            events = try await CourtPostService.fetchNewsEvents()
            lastUpdated = .now
            loadError = nil
        } catch {
            loadError = "Couldn’t load the latest news and events. Check your connection and try again."
        }
    }
}

// Separates district and magistrate judges, and filters both lists with one search field.
private struct JudgesView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("noticeDisplayFontScale") private var displayFontScale = 1.0
    @State private var districtJudges: [Judge] = []
    @State private var magistrateJudges: [Judge] = []
    @State private var searchText = ""
    @State private var lastUpdated: Date?
    @State private var loadError: LocalizedStringResource?
    @State private var isLoading = false

    var body: some View {
        NavigationStack {
            Group {
                if districtJudges.isEmpty && magistrateJudges.isEmpty {
                    ContentUnavailableView {
                        Label("Judges", systemImage: "person.3")
                    } description: {
                        if let loadError {
                            Text(loadError)
                        } else {
                            Text("Loading the judge listings…")
                        }
                    } actions: {
                        if loadError != nil {
                            Button("Try Again") {
                                Task { await refresh() }
                            }
                        }
                    }
                } else if !normalizedSearchText.isEmpty
                    && filteredDistrictJudges.isEmpty
                    && filteredMagistrateJudges.isEmpty {
                    ContentUnavailableView.search(text: normalizedSearchText)
                } else {
                    List {
                        if let loadError {
                            Section {
                                Label {
                                    Text(loadError)
                                } icon: {
                                    Image(systemName: "exclamationmark.triangle")
                                }
                                .foregroundStyle(.orange)
                            }
                        }

                        if !filteredDistrictJudges.isEmpty {
                            Section("District Judges") {
                                ForEach(filteredDistrictJudges) { judge in
                                    JudgeNameRow(judge: judge, fontScale: displayFontScale)
                                }
                            }
                        }

                        if !filteredMagistrateJudges.isEmpty {
                            Section("Magistrate Judges") {
                                ForEach(filteredMagistrateJudges) { judge in
                                    JudgeNameRow(judge: judge, fontScale: displayFontScale)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .refreshable {
                        await refresh()
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if let lastUpdated {
                            LastUpdatedFooter(date: lastUpdated)
                        }
                    }
                }
            }
            .navigationTitle("Judges")
            .searchable(text: $searchText, prompt: "Search Judges")
            .toolbar {
                ReaderToolbar(
                    displayFontScale: $displayFontScale,
                                        isLoading: isLoading,
                    refreshLabel: "Refresh judges"
                ) {
                    Task { await refresh() }
                }
            }
            .task {
                await refresh()
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: .seconds(900))
                    } catch {
                        break
                    }
                    await refresh()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, !isLoading {
                    Task { await refresh() }
                }
            }
        }
    }

    private var normalizedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredDistrictJudges: [Judge] {
        filterJudges(districtJudges)
    }

    private var filteredMagistrateJudges: [Judge] {
        filterJudges(magistrateJudges)
    }

    private func filterJudges(_ judges: [Judge]) -> [Judge] {
        guard !normalizedSearchText.isEmpty else { return judges }
        return judges.filter { $0.name.localizedStandardContains(normalizedSearchText) }
    }

    private func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let judges = try await CourtPostService.fetchJudges()
            districtJudges = judges.district
            magistrateJudges = judges.magistrate
            lastUpdated = .now
            loadError = nil
        } catch {
            loadError = "Couldn’t load the judge listings. Check your connection and try again."
        }
    }
}

private struct JudgeNameRow: View {
    let judge: Judge
    let fontScale: Double

    @ScaledMetric(relativeTo: .body) private var bodySize = 17

    var body: some View {
        NavigationLink {
            JudgeDetailView(judge: judge)
        } label: {
            Text(judge.name)
                .font(.system(size: bodySize * CGFloat(fontScale)))
        }
    }
}

private struct CourthouseMapPresentation: Identifiable {
    let id = UUID()
    let address: String
}

// Loads a selected judge's profile and presents position, address, facts, and documents.
private struct JudgeDetailView: View {
    let judge: Judge

    @Environment(\.dismiss) private var dismiss
    @AppStorage("noticeDisplayFontScale") private var displayFontScale = 1.0
    @State private var profile: JudgeProfile?
    @State private var loadError: LocalizedStringResource?
    @State private var isLoading = false
    @State private var mapPresentation: CourthouseMapPresentation?
    @State private var isMapPresentationActive = false

    var body: some View {
        Group {
            if let profile {
                List {
                    JudgeProfileHeaderSection(
                        name: judge.name,
                        position: profile.position,
                        fontScale: displayFontScale
                    )

                    if let loadError {
                        Section {
                            Label {
                                Text(loadError)
                            } icon: {
                                Image(systemName: "exclamationmark.triangle")
                            }
                            .foregroundStyle(.orange)

                            Button("Try Again") {
                                Task { await refresh() }
                            }
                        }
                    }

                    JudgeProfileSummarySection(
                        courthouseAddress: profile.courthouseAddress,
                        fontScale: displayFontScale,
                        onShowMap: { presentMap(for: profile.courthouseAddress) }
                    )

                    if !profile.facts.isEmpty {
                        JudgeProfileFactsSection(
                            facts: profile.facts,
                            fontScale: displayFontScale
                        )
                    }

                    if !profile.documents.isEmpty {
                        JudgeDocumentsSection(
                            documents: profile.documents,
                            fontScale: displayFontScale
                        )
                    }
                }
                .listStyle(.insetGrouped)
                .refreshable {
                    await refresh()
                }
            } else if let loadError {
                ContentUnavailableView {
                    Label("Judge Information Unavailable", systemImage: "person.crop.circle.badge.exclamationmark")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Try Again") {
                        Task { await refresh() }
                    }
                }
            } else {
                ProgressView("Loading judge information…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("< Back to Listing") {
                    dismiss()
                }
            }

            ReaderToolbar(
                displayFontScale: $displayFontScale,
                                isLoading: isLoading,
                refreshLabel: "Refresh judge information"
            ) {
                Task { await refresh() }
            }
        }
        .task {
            await refresh()
        }
        .sheet(item: $mapPresentation, onDismiss: {
            isMapPresentationActive = false
        }) { presentation in
            CourthouseMapSheet(address: presentation.address)
        }
    }

    private func presentMap(for address: String?) {
        guard let address, !isMapPresentationActive else { return }
        isMapPresentationActive = true
        mapPresentation = CourthouseMapPresentation(address: address)
    }

    private func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            profile = try await CourtPostService.fetchJudgeProfile(for: judge)
            loadError = nil
        } catch {
            loadError = "Couldn’t load this judge’s information. Check your connection and try again."
        }
    }
}

private struct JudgeProfileHeaderSection: View {
    let name: String
    let position: String?
    let fontScale: Double

    @ScaledMetric(relativeTo: .title) private var titleSize = 28
    @ScaledMetric(relativeTo: .headline) private var positionSize = 17

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                if let position {
                    Text(position)
                        .font(.system(size: positionSize * CGFloat(fontScale), weight: .semibold))
                        .foregroundStyle(.secondary)
                }

                Text(name)
                    .font(.system(size: titleSize * CGFloat(fontScale), weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 8)
        }
    }
}

private struct JudgeProfileSummarySection: View {
    let courthouseAddress: String?
    let fontScale: Double
    let onShowMap: () -> Void

    @ScaledMetric(relativeTo: .body) private var bodySize = 17

    var body: some View {
        if let courthouseAddress {
            Section("Courthouse") {
                HStack(alignment: .top) {
                    Text(courthouseAddress)
                        .font(.system(size: bodySize * CGFloat(fontScale)))
                        .textSelection(.enabled)

                    Spacer(minLength: 12)

                    Button(action: onShowMap) {
                        Image(systemName: "map")
                            .font(.system(size: bodySize * CGFloat(fontScale)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show courthouse on map")
                }
            }
        }
    }
}

// Converts the courthouse address into a map coordinate and handles loading/not-found failures.
private struct CourthouseMapSheet: View {
    let address: String

    @Environment(\.dismiss) private var dismiss
    @State private var mapState: MapState = .loading
    @State private var searchAttempt = 0
    @State private var isShowingMapsError = false
    @State private var selectedDetent: PresentationDetent = .large

    private enum MapState {
        case loading
        case loaded(CLLocationCoordinate2D)
        case notFound
        case failed
    }

    var body: some View {
        NavigationStack {
            Group {
                switch mapState {
                case .loading:
                    ProgressView("Finding courthouse...")
                case .loaded(let coordinate):
                    Map(initialPosition: .region(region(centeredAt: coordinate))) {
                        Marker("Courthouse", coordinate: coordinate)
                    }
                    .mapControls {
                        MapCompass()
                        MapScaleView()
                    }
                    .overlay(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Courthouse")
                                .font(.headline)
                            Text(address)
                                .font(.subheadline)
                                .textSelection(.enabled)

                            Button {
                                let destination = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
                                destination.name = "Courthouse"
                                let opened = MKMapItem.openMaps(
                                    with: [destination],
                                    launchOptions: [
                                        MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault
                                    ]
                                )
                                isShowingMapsError = !opened
                            } label: {
                                Label("Get Directions", systemImage: "arrow.triangle.turn.up.right.diamond")
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                        .padding()
                    }
                case .notFound:
                    ContentUnavailableView(
                        "Courthouse Not Found",
                        systemImage: "map",
                        description: Text("The address couldn't be matched to a map location.")
                    )
                case .failed:
                    ContentUnavailableView(
                        "Map Unavailable",
                        systemImage: "map",
                        description: Text("Check your connection and try again.")
                    )
                    .overlay(alignment: .bottom) {
                        Button("Try Again") {
                            retrySearch()
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("Courthouse")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
        .alert("Unable to Open Maps", isPresented: $isShowingMapsError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Maps couldn’t be opened. Please try again.")
        }
        .task(id: searchAttempt) {
            await searchCourthouse()
        }
    }

    private func searchCourthouse() async {
        let query = address.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let request = MKLocalSearch.Request(naturalLanguageQuery: query)

        do {
            let response = try await MKLocalSearch(request: request).start()
            guard !Task.isCancelled else { return }
            guard let coordinate = response.mapItems.first?.placemark.coordinate else {
                mapState = .notFound
                return
            }
            mapState = .loaded(coordinate)
        } catch {
            guard !Task.isCancelled else { return }
            mapState = .failed
        }
    }

    private func retrySearch() {
        mapState = .loading
        searchAttempt += 1
    }

    private func region(centeredAt coordinate: CLLocationCoordinate2D) -> MKCoordinateRegion {
        MKCoordinateRegion(
            center: coordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
        )
    }
}

private struct JudgeProfileFactsSection: View {
    let facts: [JudgeProfileFact]
    let fontScale: Double

    @ScaledMetric(relativeTo: .body) private var bodySize = 17

    var body: some View {
        Section("Chambers Information") {
            ForEach(facts) { fact in
                VStack(alignment: .leading, spacing: 4) {
                    Text(fact.label)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(fact.value)
                        .font(.system(size: bodySize * CGFloat(fontScale)))
                        .textSelection(.enabled)
                }
                .padding(.vertical, 4)
            }
        }
    }
}

private struct JudgeDocumentsSection: View {
    let documents: [JudgeDocument]
    let fontScale: Double

    @ScaledMetric(relativeTo: .body) private var bodySize = 17

    var body: some View {
        Section("Judge's Rules & Practices") {
            ForEach(documents) { document in
                NavigationLink {
                    InAppWebView(
                        url: document.url,
                        title: document.title,
                        shareAccessibilityLabel: "Share document"
                    )
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        if let date = document.date {
                            Text(date)
                                .font(.system(size: bodySize * CGFloat(fontScale) * 0.85))
                                .foregroundStyle(.red)
                        }

                        Text(document.title)
                            .font(.system(size: bodySize * CGFloat(fontScale), weight: .semibold))
                    }
                }
            }
        }
    }
}

// Wraps WKWebView in SwiftUI navigation with close and sharing controls.
struct InAppWebView: View {
    let url: URL
    let title: String
    let shareAccessibilityLabel: LocalizedStringResource

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        CourtDocumentWebView(url: url)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: url) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel(Text(shareAccessibilityLabel))
                }
            }
    }
}

private struct CourtDocumentWebView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView()
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct LastUpdatedFooter: View {
    let date: Date

    var body: some View {
        Text("Last updated \(date, format: .dateTime.month().day().hour().minute())")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(.bar)
    }
}

// Shared reader controls for font scale and refresh.
struct ReaderToolbar: ToolbarContent {
    @Binding var displayFontScale: Double
    let isLoading: Bool
    let refreshLabel: LocalizedStringResource
    let onRefresh: () -> Void

    private let minimumFontScale = 0.8
    private let maximumFontScale = 1.6

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                displayFontScale = max(minimumFontScale, displayFontScale - 0.1)
            } label: {
                Image(systemName: "textformat.size.smaller")
            }
            .disabled(displayFontScale <= minimumFontScale)
            .accessibilityLabel("Decrease text size")

            Button {
                displayFontScale = min(maximumFontScale, displayFontScale + 0.1)
            } label: {
                Image(systemName: "textformat.size.larger")
            }
            .disabled(displayFontScale >= maximumFontScale)
            .accessibilityLabel("Increase text size")

        }
    }
}

// Groups every parsed listing loaded from cache for the app-wide Search view.
private struct CachedSearchListings {
    let notices: [CourtPost]
    let events: [CourtPost]
    let districtJudges: [Judge]
    let magistrateJudges: [Judge]
    let localRules: [CourtRule]
    let ecfRules: [CourtRule]
    let rulings: [CourtRuling]
}

// Represents a parsed notice or news item; the generated id supports SwiftUI row identity.
private struct CourtPost: Identifiable, Sendable {
    let date: String?
    let title: String
    let content: String?
    let link: URL?

    var id: String {
        "\(date ?? "")|\(title)|\(link?.absoluteString ?? "")"
    }
}

private struct Judge: Identifiable, Sendable {
    let name: String
    let profileURL: URL

    var id: String { name }

    var lastName: String {
        let nameParts = name.split(separator: " ")
        let suffixes: Set<String> = ["jr.", "sr.", "ii", "iii", "iv"]
        let lastPart = nameParts.last?.lowercased() ?? ""
        let surnameIndex = suffixes.contains(lastPart) ? nameParts.count - 2 : nameParts.count - 1
        return nameParts.indices.contains(surnameIndex) ? String(nameParts[surnameIndex]) : name
    }
}

private struct JudgeProfile: Sendable {
    let position: String?
    let courthouseAddress: String?
    let facts: [JudgeProfileFact]
    let documents: [JudgeDocument]
}

private struct JudgeProfileFact: Identifiable, Sendable {
    let label: String
    let value: String

    var id: String { "\(label)|\(value)" }
}

private struct JudgeDocument: Identifiable, Sendable {
    let date: String?
    let title: String
    let url: URL

    var id: URL { url }
}

struct CourtRule: Identifiable, Sendable {
    let title: String
    let effectiveDate: String?
    let url: URL

    var id: URL { url }
}

enum CourtRulesService {
    static func fetchRules(forceRefresh: Bool = false) async throws -> (local: [CourtRule], ecf: [CourtRule]) {
        try await CourtPostService.fetchRules(forceRefresh: forceRefresh)
    }
}

// # HTMLPageCache
// Stores downloaded court HTML in memory and in the app cache directory.
// Fresh entries last five minutes; stale entries are used as a fallback if a refresh fails.
private actor HTMLPageCache {
    private struct Entry: Codable {
        let html: String
        let fetchedAt: Date
    }

    private let validityDuration: TimeInterval = 5 * 60
    private var entries: [URL: Entry] = [:]

    func html(for url: URL, allowingStale: Bool = false) throws -> String? {
        let entry: Entry
        if let memoryEntry = entries[url] {
            entry = memoryEntry
        } else {
            let fileURL = try cacheFileURL(for: url)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
            let data = try Data(contentsOf: fileURL)
            entry = try JSONDecoder().decode(Entry.self, from: data)
            entries[url] = entry
        }

        let isFresh = Date().timeIntervalSince(entry.fetchedAt) < validityDuration
        return isFresh || allowingStale ? entry.html : nil
    }

    func store(_ html: String, for url: URL) throws {
        let entry = Entry(html: html, fetchedAt: .now)
        let fileURL = try cacheFileURL(for: url)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(entry)
        try data.write(to: fileURL, options: .atomic)
        entries[url] = entry
    }

    private func cacheFileURL(for url: URL) throws -> URL {
        guard let cacheDirectory = FileManager.default.urls(
            for: .cachesDirectory,
            in: .userDomainMask
        ).first else {
            throw CocoaError(.fileNoSuchFile)
        }
        let filename = Data(url.absoluteString.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
        return cacheDirectory
            .appendingPathComponent("CourtPageCache", isDirectory: true)
            .appendingPathComponent(filename)
    }
}

// Downloads court pages and converts their HTML into models used by the SwiftUI screens.
private enum CourtPostService {
    private static let pageCache = HTMLPageCache()
    private static let noticePageAddress = "https://nysd.uscourts.gov/notice-to-the-bar"
    private static let newsPageAddress = "https://nysd.uscourts.gov/about/news-and-events"
    private static let districtJudgesPageAddress = "https://nysd.uscourts.gov/judges/district-judges"
    private static let magistrateJudgesPageAddress = "https://nysd.uscourts.gov/judges/magistrate-judges"
    private static let localRulesPageAddress = "https://nysd.uscourts.gov/rules"
    private static let ecfRulesPageAddress = "https://nysd.uscourts.gov/rules/ecf-related-instructions"
    private static let rulesBodyPattern =
        #"<div\b(?=[^>]*\bclass\s*=\s*["'][^"']*\bfield--name-body\b[^"']*["'])[^>]*>(.*?)</div\s*>"#
    private static let rulesListItemPattern = #"<li\b[^>]*>(.*?)</li\s*>"#
    private static let rulesAnchorPattern =
        #"<a\b[^>]*href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a\s*>"#
    private static let judgeLinkPattern =
        #"<a\b[^>]*href\s*=\s*["']((?:https?://[^"']*)?/hon-[^"']*)["'][^>]*>(.*?)</a\s*>"#
    private static let documentLinkPattern =
        #"<a\b(?=[^>]*\brel\s*=\s*["'][^"']*\bnofollow\b[^"']*["'])[^>]*href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a\s*>((?:\s*[-–—]\s*[^<\r\n]+)?)"#
    private static let rowPattern =
        #"<div\b[^>]*class\s*=\s*["'][^"']*\bfaq-row\b[^"']*["'][^>]*>(.*?)</div\s*>"#
    private static let headingPattern = #"<h3\b[^>]*>(.*?)</h3\s*>"#
    private static let actionLinkPattern =
        #"<a\b(?=[^>]*\brel\s*=\s*["'][^"']*\bnofollow\b[^"']*["'])[^>]*>.*?</a\s*>"#
    private static let actionHrefPattern =
        #"<a\b(?=[^>]*\brel\s*=\s*["'][^"']*\bnofollow\b[^"']*["'])[^>]*href\s*=\s*["']([^"']+)["'][^>]*>.*?</a\s*>"#

    static func fetchNotices(forceRefresh: Bool = false) async throws -> [CourtPost] {
        let pageURL = try makeURL(noticePageAddress)
        let html = try await fetchHTML(from: pageURL, forceRefresh: forceRefresh)
        return try parseNotices(from: html, baseURL: pageURL)
    }

    static func fetchNewsEvents(forceRefresh: Bool = false) async throws -> [CourtPost] {
        let pageURL = try makeURL(newsPageAddress)
        let html = try await fetchHTML(from: pageURL, forceRefresh: forceRefresh)
        return try parseNewsEvents(from: html, baseURL: pageURL)
    }

    static func fetchJudges(forceRefresh: Bool = false) async throws -> (district: [Judge], magistrate: [Judge]) {
        let districtURL = try makeURL(districtJudgesPageAddress)
        let magistrateURL = try makeURL(magistrateJudgesPageAddress)
        async let districtPage = fetchHTML(from: districtURL, forceRefresh: forceRefresh)
        async let magistratePage = fetchHTML(from: magistrateURL, forceRefresh: forceRefresh)

        let district = try parseJudges(from: await districtPage, baseURL: districtURL)
        let magistrate = try parseJudges(from: await magistratePage, baseURL: magistrateURL)
        return (sortJudges(district), sortJudges(magistrate))
    }

    static func fetchRules(forceRefresh: Bool = false) async throws -> (local: [CourtRule], ecf: [CourtRule]) {
        let localURL = try makeURL(localRulesPageAddress)
        let ecfURL = try makeURL(ecfRulesPageAddress)
        async let localPage = fetchHTML(from: localURL, forceRefresh: forceRefresh)
        async let ecfPage = fetchHTML(from: ecfURL, forceRefresh: forceRefresh)

        let local = try parseRules(from: await localPage, baseURL: localURL)
        let ecf = try parseRules(from: await ecfPage, baseURL: ecfURL)
        return (local, ecf)
    }

    // Reads all available cached listings together for app-wide search.
    static func fetchCachedSearchListings() async throws -> CachedSearchListings {
        let noticeURL = try makeURL(noticePageAddress)
        let newsURL = try makeURL(newsPageAddress)
        let districtJudgesURL = try makeURL(districtJudgesPageAddress)
        let magistrateJudgesURL = try makeURL(magistrateJudgesPageAddress)
        let localRulesURL = try makeURL(localRulesPageAddress)
        let ecfRulesURL = try makeURL(ecfRulesPageAddress)
        let rulings = try await fetchCachedRulings()

        async let noticeHTML = pageCache.html(for: noticeURL, allowingStale: true)
        async let newsHTML = pageCache.html(for: newsURL, allowingStale: true)
        async let districtJudgesHTML = pageCache.html(for: districtJudgesURL, allowingStale: true)
        async let magistrateJudgesHTML = pageCache.html(for: magistrateJudgesURL, allowingStale: true)
        async let localRulesHTML = pageCache.html(for: localRulesURL, allowingStale: true)
        async let ecfRulesHTML = pageCache.html(for: ecfRulesURL, allowingStale: true)

        let cachedHTML = try await (
            noticeHTML,
            newsHTML,
            districtJudgesHTML,
            magistrateJudgesHTML,
            localRulesHTML,
            ecfRulesHTML
        )

        return CachedSearchListings(
            notices: try cachedHTML.0.map { try parseNotices(from: $0, baseURL: noticeURL) } ?? [],
            events: try cachedHTML.1.map { try parseNewsEvents(from: $0, baseURL: newsURL) } ?? [],
            districtJudges: try cachedHTML.2.map {
                sortJudges(try parseJudges(from: $0, baseURL: districtJudgesURL))
            } ?? [],
            magistrateJudges: try cachedHTML.3.map {
                sortJudges(try parseJudges(from: $0, baseURL: magistrateJudgesURL))
            } ?? [],
            localRules: try cachedHTML.4.map { try parseRules(from: $0, baseURL: localRulesURL) } ?? [],
            ecfRules: try cachedHTML.5.map { try parseRules(from: $0, baseURL: ecfRulesURL) } ?? [],
            rulings: rulings
        )
    }

    static func preloadListings() async -> Int {
        async let noticeSucceeded = preload { try await fetchNotices(forceRefresh: true) }
        async let newsSucceeded = preload { try await fetchNewsEvents(forceRefresh: true) }
        async let judgesSucceeded = preload { try await fetchJudges(forceRefresh: true) }
        async let rulesSucceeded = preload { try await fetchRules(forceRefresh: true) }
        async let rulingsSucceeded = preload { try await fetchRulings(forceRefresh: true) }

        let results = await [
            noticeSucceeded,
            newsSucceeded,
            judgesSucceeded,
            rulesSucceeded,
            rulingsSucceeded
        ]
        return results.filter { !$0 }.count
    }

    private static func preload<T: Sendable>(_ operation: () async throws -> T) async -> Bool {
        do {
            _ = try await operation()
            return true
        } catch {
            return false
        }
    }

    static func fetchJudgeProfile(for judge: Judge) async throws -> JudgeProfile {
        let html = try await fetchHTML(from: judge.profileURL)
        return try parseJudgeProfile(from: html, baseURL: judge.profileURL)
    }

    private static func parseJudges(from html: String, baseURL: URL) throws -> [Judge] {
        let hrefs = try captures(of: judgeLinkPattern, in: html, group: 1)
        let rawNames = try captures(of: judgeLinkPattern, in: html, group: 2)
        guard !rawNames.isEmpty, rawNames.count == hrefs.count else {
            throw JudgeParsingError.noJudgesFound
        }

        return try zip(hrefs, rawNames).map { href, rawName in
            var name = try plainText(from: rawName)
            if name.hasPrefix("Hon. ") {
                name.removeFirst("Hon. ".count)
            }
            let designation = " Circuit Judge Sitting by Designation"
            if name.hasSuffix(designation) {
                name.removeLast(designation.count)
            }
            let decodedHref = try decodeEntities(in: href)
            guard !name.isEmpty,
                  let profileURL = URL(string: decodedHref, relativeTo: baseURL)?.absoluteURL else {
                throw JudgeParsingError.malformedJudge
            }
            return Judge(name: name, profileURL: profileURL)
        }
    }

    private static func parseJudgeProfile(from html: String, baseURL: URL) throws -> JudgeProfile {
        let positionHTML = try firstCapture(
            of: #"<span\b[^>]*class\s*=\s*["'][^"']*\bintro\b[^"']*["'][^>]*>(.*?)</span\s*>"#,
            in: html
        )
        let addressHTML = try firstCapture(
            of: #"<div\b(?=[^>]*\bclass\s*=\s*["'][^"']*\bjudge-detail-left\b[^"']*["'])[^>]*>\s*<p\b[^>]*>(.*?)</p\s*>"#,
            in: html
        )
        let informationHTML = try firstCapture(
            of: #"<div\b(?=[^>]*\bclass\s*=\s*["'][^"']*\bcourthouse-info\b[^"']*["'])[^>]*>(.*?)</div\s*>"#,
            in: html
        ) ?? ""

        let rawLabels = try captures(
            of: #"<strong\b[^>]*>(.*?)</strong\s*>(.*?)(?:<br\b[^>]*>|</div\s*>)"#,
            in: informationHTML,
            group: 1
        )
        let rawValues = try captures(
            of: #"<strong\b[^>]*>(.*?)</strong\s*>(.*?)(?:<br\b[^>]*>|</div\s*>)"#,
            in: informationHTML,
            group: 2
        )
        var facts: [JudgeProfileFact] = []
        for (rawLabel, rawValue) in zip(rawLabels, rawValues) {
            let label = try plainText(from: rawLabel).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            let value = try plainText(from: rawValue)
            if !label.isEmpty, !value.isEmpty {
                facts.append(JudgeProfileFact(label: label, value: value))
            }
        }

        let linkHrefs = try captures(of: documentLinkPattern, in: html, group: 1)
        let linkTitles = try captures(of: documentLinkPattern, in: html, group: 2)
        let linkDates = try captures(of: documentLinkPattern, in: html, group: 3)
        var documents: [JudgeDocument] = []
        for ((href, rawTitle), rawDate) in zip(zip(linkHrefs, linkTitles), linkDates) {
            let decodedHref = try decodeEntities(in: href)
            guard let url = URL(string: decodedHref, relativeTo: baseURL)?.absoluteURL else {
                throw JudgeParsingError.invalidProfileLink
            }
            guard !url.pathExtension.isEmpty || url.path.lowercased().contains("/sites/default/files/") else {
                continue
            }
            let title = try plainText(from: rawTitle)
            let cleanedDate = try plainText(from: rawDate)
                .trimmingCharacters(in: CharacterSet(charactersIn: " -–—"))
            if !title.isEmpty {
                documents.append(JudgeDocument(
                    date: cleanedDate.isEmpty ? nil : cleanedDate,
                    title: title,
                    url: url
                ))
            }
        }

        let profile = JudgeProfile(
            position: try positionHTML.map { try plainText(from: $0) },
            courthouseAddress: try addressHTML.map { try plainTextPreservingLineBreaks(from: $0) },
            facts: facts,
            documents: documents
        )
        guard profile.position != nil || profile.courthouseAddress != nil || !facts.isEmpty || !documents.isEmpty else {
            throw JudgeParsingError.noProfileInformation
        }
        return profile
    }

    private static func sortJudges(_ judges: [Judge]) -> [Judge] {
        judges.sorted {
            let lastNameComparison = $0.lastName.localizedStandardCompare($1.lastName)
            if lastNameComparison == .orderedSame {
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            return lastNameComparison == .orderedAscending
        }
    }

    private static func makeURL(_ address: String) throws -> URL {
        guard let url = URL(string: address) else {
            throw URLError(.badURL)
        }
        return url
    }

    // Uses a fresh cache entry when possible, then falls back to stale data if the network fails.
    // Reuses fresh cache data, downloads with a 30-second timeout, then falls back to stale cache.
    private static func fetchHTML(from url: URL, forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh {
            do {
                if let cachedHTML = try await pageCache.html(for: url) {
                    return cachedHTML
                }
            } catch {
                NSLog("Unable to read cached court page %@: %@", url.absoluteString, error.localizedDescription)
            }
        }

        let html: String
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("text/html", forHTTPHeaderField: "Accept")

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse,
                  (200...299).contains(response.statusCode),
                  let responseHTML = String(data: data, encoding: .utf8) else {
                throw URLError(.badServerResponse)
            }
            html = responseHTML
        } catch {
            let fetchError = error
            do {
                if let cachedHTML = try await pageCache.html(for: url, allowingStale: true) {
                    return cachedHTML
                }
            } catch {
                NSLog("Unable to read stale court page cache %@: %@", url.absoluteString, error.localizedDescription)
            }
            throw fetchError
        }

        do {
            try await pageCache.store(html, for: url)
        } catch {
            NSLog("Unable to store cached court page %@: %@", url.absoluteString, error.localizedDescription)
        }
        return html
    }

    // The remaining parsing helpers target the current court-site HTML structure and normalize it.
    private static func parseRules(from html: String, baseURL: URL) throws -> [CourtRule] {
        guard let body = try firstCapture(of: rulesBodyPattern, in: html) else {
            throw RuleParsingError.noRuleListFound
        }
        let items = try captures(of: rulesListItemPattern, in: body)
        guard !items.isEmpty else {
            throw RuleParsingError.noRulesFound
        }

        return try items.map { item in
            guard let href = try firstCapture(of: rulesAnchorPattern, in: item),
                  let rawTitle = try firstCapture(of: rulesAnchorPattern, in: item, group: 2) else {
                throw RuleParsingError.malformedRule
            }
            let decodedHref = try decodeEntities(in: href)
            guard let url = URL(string: decodedHref, relativeTo: baseURL)?.absoluteURL else {
                throw RuleParsingError.invalidLink
            }
            let title = try plainText(from: rawTitle)
            guard !title.isEmpty else {
                throw RuleParsingError.malformedRule
            }

            let dateHTML = try replacingMatches(of: rulesAnchorPattern, in: item, with: "")
            let dateText = try plainText(from: dateHTML)
            return CourtRule(
                title: title,
                effectiveDate: dateText.isEmpty ? nil : dateText,
                url: url
            )
        }
    }

    private static func parseNotices(from html: String, baseURL: URL) throws -> [CourtPost] {
        let rows = try captures(of: rowPattern, in: html)
        guard !rows.isEmpty else {
            throw CourtPostParsingError.noPostsFound
        }

        return try rows.map { row in
            guard let date = try firstCapture(of: #"<strong\b[^>]*>(.*?)</strong\s*>"#, in: row),
                  let title = try firstCapture(of: headingPattern, in: row) else {
                throw CourtPostParsingError.malformedPost
            }

            return try makePost(
                dateHTML: date,
                titleHTML: title,
                row: row,
                baseURL: baseURL,
                titleHeadingIndex: 0
            )
        }
    }

    private static func parseNewsEvents(from html: String, baseURL: URL) throws -> [CourtPost] {
        let rows = try captures(of: rowPattern, in: html)
        guard !rows.isEmpty else {
            throw CourtPostParsingError.noPostsFound
        }

        return try rows.map { row in
            let headings = try captures(of: headingPattern, in: row)
            guard !headings.isEmpty else {
                throw CourtPostParsingError.malformedPost
            }

            let dateHTML = headings.count >= 2 ? headings[0] : nil
            let titleHTML = headings.count >= 2 ? headings[1] : headings[0]
            let titleHeadingIndex = headings.count >= 2 ? 1 : 0

            return try makePost(
                dateHTML: dateHTML,
                titleHTML: titleHTML,
                row: row,
                baseURL: baseURL,
                titleHeadingIndex: titleHeadingIndex
            )
        }
    }

    private static func makePost(
        dateHTML: String?,
        titleHTML: String,
        row: String,
        baseURL: URL,
        titleHeadingIndex: Int
    ) throws -> CourtPost {
        let date = try dateHTML
            .map { try plainText(from: $0) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let title = try plainText(from: titleHTML)
        guard !title.isEmpty else {
            throw CourtPostParsingError.malformedPost
        }

        let descriptionHTML = try content(afterHeadingAt: titleHeadingIndex, in: row)
        let contentWithoutActionLink = try replacingMatches(
            of: actionLinkPattern,
            in: descriptionHTML,
            with: ""
        )
        let description = try plainText(from: contentWithoutActionLink)
        let content = description.isEmpty || description == title ? nil : description

        let actionHref = try firstCapture(of: actionHrefPattern, in: row)
        let linkHTML: String?
        if let actionHref {
            linkHTML = actionHref
        } else {
            linkHTML = try firstCapture(
                of: #"<a\b[^>]*href\s*=\s*["']([^"']+)["'][^>]*>.*?</a\s*>"#,
                in: row
            )
        }

        let link: URL?
        if let linkHTML {
            let href = try decodeEntities(in: linkHTML)
            guard let resolvedURL = URL(string: href, relativeTo: baseURL)?.absoluteURL else {
                throw CourtPostParsingError.invalidLink
            }
            link = resolvedURL
        } else {
            link = nil
        }

        return CourtPost(date: date, title: title, content: content, link: link)
    }

    private static func content(afterHeadingAt index: Int, in row: String) throws -> String {
        let expression = try NSRegularExpression(
            pattern: #"<h3\b[^>]*>.*?</h3\s*>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        )
        let range = NSRange(row.startIndex..., in: row)
        let matches = expression.matches(in: row, range: range)
        guard matches.indices.contains(index),
              let headingRange = Range(matches[index].range, in: row) else {
            throw CourtPostParsingError.malformedPost
        }
        return String(row[headingRange.upperBound...])
    }

    private static func plainText(from html: String) throws -> String {
        let withoutTags = try replacingMatches(of: #"<[^>]+>"#, in: html, with: " ")
        return try decodeEntities(in: withoutTags)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func plainTextPreservingLineBreaks(from html: String) throws -> String {
        let withLineBreaks = try replacingMatches(of: #"<br\b[^>]*>"#, in: html, with: "\n")
        let withoutTags = try replacingMatches(of: #"<[^>]+>"#, in: withLineBreaks, with: "")
        return try decodeEntities(in: withoutTags)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private static func captures(
        of pattern: String,
        in string: String,
        group: Int = 1
    ) throws -> [String] {
        let expression = try NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        )
        let range = NSRange(string.startIndex..., in: string)
        return expression.matches(in: string, range: range).compactMap { match in
            guard match.numberOfRanges > group,
                  let captureRange = Range(match.range(at: group), in: string) else {
                return nil
            }
            return String(string[captureRange])
        }
    }

    private static func firstCapture(
        of pattern: String,
        in string: String,
        group: Int = 1
    ) throws -> String? {
        let expression = try NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        )
        let range = NSRange(string.startIndex..., in: string)
        guard let match = expression.firstMatch(in: string, range: range),
              let captureRange = Range(match.range(at: group), in: string) else {
            return nil
        }
        return String(string[captureRange])
    }

    private static func replacingMatches(
        of pattern: String,
        in string: String,
        with replacement: String
    ) throws -> String {
        let expression = try NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        )
        let range = NSRange(string.startIndex..., in: string)
        return expression.stringByReplacingMatches(
            in: string,
            range: range,
            withTemplate: replacement
        )
    }

    private static func decodeEntities(in string: String) throws -> String {
        let expression = try NSRegularExpression(
            pattern: #"&(#x[0-9a-f]+|#\d+|[a-z][a-z0-9]+);"#,
            options: .caseInsensitive
        )
        let range = NSRange(string.startIndex..., in: string)
        let matches = expression.matches(in: string, range: range)
        let namedEntities: [String: String] = [
            "amp": "&", "apos": "'", "bull": "•", "copy": "©",
            "gt": ">", "hellip": "…", "ldquo": "“", "lsquo": "‘",
            "lt": "<", "mdash": "—", "nbsp": " ", "ndash": "–",
            "quot": "\"", "rdquo": "”", "reg": "®", "rsquo": "’",
            "sect": "§", "trade": "™"
        ]

        var result = ""
        var lastIndex = string.startIndex
        for match in matches {
            guard let matchRange = Range(match.range, in: string),
                  let entityRange = Range(match.range(at: 1), in: string) else {
                continue
            }
            result += string[lastIndex..<matchRange.lowerBound]
            let entity = String(string[entityRange])
            if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                let digits = entity.dropFirst(2)
                if let value = UInt32(digits, radix: 16), let scalar = UnicodeScalar(value) {
                    result.unicodeScalars.append(scalar)
                } else {
                    result += String(string[matchRange])
                }
            } else if entity.hasPrefix("#") {
                let digits = entity.dropFirst()
                if let value = UInt32(digits), let scalar = UnicodeScalar(value) {
                    result.unicodeScalars.append(scalar)
                } else {
                    result += String(string[matchRange])
                }
            } else if let decoded = namedEntities[entity.lowercased()] {
                result += decoded
            } else {
                result += String(string[matchRange])
            }
            lastIndex = matchRange.upperBound
        }
        result += string[lastIndex...]
        return result
    }
}

private enum CourtPostParsingError: Error {
    case noPostsFound
    case malformedPost
    case invalidLink
}

private enum JudgeParsingError: Error {
    case noJudgesFound
    case malformedJudge
    case invalidProfileLink
    case noProfileInformation
}

private enum RuleParsingError: Error {
    case noRuleListFound
    case noRulesFound
    case malformedRule
    case invalidLink
}

struct CourtRuling: Identifiable, Sendable {
    let title: String
    let postingDate: String
    let caseNumber: String?
    let pdfURL: URL

    var id: URL { pdfURL }
}

enum CourtRulingsService {
    static func fetchRulings(forceRefresh: Bool = false) async throws -> [CourtRuling] {
        try await CourtPostService.fetchRulings(forceRefresh: forceRefresh)
    }
}

private enum CourtRulingParsingError: Error {
    case noRulingsFound
    case malformedRuling
    case invalidPDFLink
}

private extension CourtPostService {
    static let rulingsPageAddress = "https://nysd.uscourts.gov/cases/rulings-of-special-interest"
    static let rulingRowPattern =
        #"<div\b(?=[^>]*\bclass\s*=\s*["'][^"']*\brow\s+ruling\b[^"']*["'])[^>]*>(.*?)</div\s*>\s*</span\s*>\s*</div\s*>\s*</div\s*>"#

    static func fetchCachedRulings() async throws -> [CourtRuling] {
        var rulings: [CourtRuling] = []
        var seenPDFURLs = Set<URL>()

        for pageNumber in 0...2 {
            let address = "\(rulingsPageAddress)?page=\(pageNumber)"
            let pageURL = try makeURL(address)

            do {
                guard let html = try await pageCache.html(for: pageURL, allowingStale: true) else {
                    continue
                }
                let pageRulings = try parseRulings(from: html, baseURL: pageURL)
                for ruling in pageRulings where seenPDFURLs.insert(ruling.pdfURL).inserted {
                    rulings.append(ruling)
                }
            } catch {
                continue
            }
        }

        return rulings
    }

    static func fetchRulings(forceRefresh: Bool = false) async throws -> [CourtRuling] {
        var rulings: [CourtRuling] = []
        var seenPDFURLs = Set<URL>()

        for pageNumber in 0...2 {
            let address = "\(rulingsPageAddress)?page=\(pageNumber)"
            let pageURL = try makeURL(address)

            do {
                let html = try await fetchHTML(from: pageURL, forceRefresh: forceRefresh)
                let pageRulings = try parseRulings(from: html, baseURL: pageURL)

                for ruling in pageRulings where seenPDFURLs.insert(ruling.pdfURL).inserted {
                    rulings.append(ruling)
                }
            } catch CourtRulingParsingError.noRulingsFound {
                continue
            } catch {
                continue
            }
        }

        guard !rulings.isEmpty else {
            throw CourtRulingParsingError.noRulingsFound
        }

        return rulings
    }

    static func parseRulings(from html: String, baseURL: URL) throws -> [CourtRuling] {
        let rows = try captures(of: rulingRowPattern, in: html)
        guard !rows.isEmpty else {
            throw CourtRulingParsingError.noRulingsFound
        }

        return try rows.map { row in
            guard let rawTitle = try firstCapture(
                    of: #"<div\b(?=[^>]*\bclass\s*=\s*["'][^"']*\bview-ruling-title\b[^"']*["'])[^>]*>(.*?)</div\s*>"#,
                    in: row
                  ),
                  let rawDate = try firstCapture(
                    of: #"<div\b(?=[^>]*\bclass\s*=\s*["'][^"']*\bview-ruling-date\b[^"']*["'])[^>]*>(.*?)</div\s*>"#,
                    in: row
                  ),
                  let rawPDFPath = try firstCapture(
                    of: #"<a\b[^>]*href\s*=\s*["']([^"']+)["'][^>]*>"#,
                    in: row
                  ) else {
                throw CourtRulingParsingError.malformedRuling
            }

            let title = try plainText(from: rawTitle)
            let dateWithoutCaseNumber = try replacingMatches(
                of: #"<p\b(?=[^>]*\bclass\s*=\s*["'][^"']*\bruling-code\b[^"']*["'])[^>]*>.*?</p\s*>"#,
                in: rawDate,
                with: ""
            )
            let postingDate = try plainText(from: dateWithoutCaseNumber)
            let rawCaseNumber = try firstCapture(
                of: #"<p\b(?=[^>]*\bclass\s*=\s*["'][^"']*\bruling-code\b[^"']*["'])[^>]*>(.*?)</p\s*>"#,
                in: rawDate
            )
            let caseNumber = try rawCaseNumber.map { try plainText(from: $0) }
                .flatMap { $0.isEmpty ? nil : $0 }
            let decodedPDFPath = try decodeEntities(in: rawPDFPath)
            guard !title.isEmpty,
                  !postingDate.isEmpty,
                  let pdfURL = URL(string: decodedPDFPath, relativeTo: baseURL)?.absoluteURL,
                  pdfURL.pathExtension.lowercased() == "pdf" else {
                throw CourtRulingParsingError.invalidPDFLink
            }

            return CourtRuling(
                title: title,
                postingDate: postingDate,
                caseNumber: caseNumber,
                pdfURL: pdfURL
            )
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(QuickActionSceneDelegate())
}
