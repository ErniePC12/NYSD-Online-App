import SwiftUI

// Displays the court's Local Rules and ECF-related instructions in grouped sections.
struct RulesView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("noticeDisplayFontScale") private var displayFontScale = 1.0
    @Binding var isDarkModeEnabled: Bool
    @State private var localRules: [CourtRule] = []
    @State private var ecfRules: [CourtRule] = []
    @State private var lastUpdated: Date?
    @State private var loadError: LocalizedStringResource?
    @State private var isLoading = false

    var body: some View {
        NavigationStack {
            Group {
                // Show a loading or retry state until at least one rule category has data.
                if localRules.isEmpty && ecfRules.isEmpty {
                    ContentUnavailableView {
                        Label("Rules", systemImage: "book.closed")
                    } description: {
                        if let loadError {
                            Text(loadError)
                        } else {
                            Text("Loading court rules…")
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

                        Section("Local Rules") {
                            ForEach(localRules) { rule in
                                CourtRuleRow(rule: rule, fontScale: displayFontScale)
                            }
                        }

                        Section("ECF Rules") {
                            ForEach(ecfRules) { rule in
                                CourtRuleRow(rule: rule, fontScale: displayFontScale)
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
            .navigationTitle("Rules")
            // The shared toolbar provides text sizing, appearance, and refresh actions.
            .toolbar {
                ReaderToolbar(
                    displayFontScale: $displayFontScale,
                    isDarkModeEnabled: $isDarkModeEnabled,
                    isLoading: isLoading,
                    refreshLabel: "Refresh rules"
                ) {
                    Task { await refresh() }
                }
            }
            // Refresh on first display, then periodically while the view remains active.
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
            // Fetch both rule groups through the shared court-page service.
            let rules = try await CourtRulesService.fetchRules()
            localRules = rules.local
            ecfRules = rules.ecf
            lastUpdated = .now
            loadError = nil
        } catch {
            loadError = "Couldn’t load the court rules. Check your connection and try again."
        }
    }
}

private struct CourtRuleRow: View {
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
            HStack(alignment: .top, spacing: 12) {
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

                Spacer(minLength: 0)

//                Image(systemName: "arrow.right")
//                    .font(.caption)
//                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
    }
}
#Preview {
    ContentView()
}
