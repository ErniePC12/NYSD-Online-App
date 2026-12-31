import SwiftUI

// Lists the court's rulings of special interest and opens each linked PDF.
struct RulingsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("noticeDisplayFontScale") private var displayFontScale = 1.0
    @State private var rulings: [CourtRuling] = []
    @State private var lastUpdated: Date?
    @State private var loadError: LocalizedStringResource?
    @State private var isLoading = false

    var body: some View {
        NavigationStack {
            Group {
                if rulings.isEmpty {
                    ContentUnavailableView {
                        Label("Rulings of Interest", systemImage: "doc.text.magnifyingglass")
                    } description: {
                        if let loadError {
                            Text(loadError)
                        } else {
                            Text("Loading rulings of interest…")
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

                        ForEach(rulings) { ruling in
                            RulingRow(ruling: ruling, fontScale: displayFontScale)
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
            .navigationTitle("Rulings of Interest")
            .toolbar {
                ReaderToolbar(
                    displayFontScale: $displayFontScale,
                    isLoading: isLoading,
                    refreshLabel: "Refresh rulings"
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
            rulings = try await CourtRulingsService.fetchRulings()
            lastUpdated = .now
            loadError = nil
        } catch {
            loadError = "Couldn’t load the rulings of interest. Check your connection and try again."
        }
    }
}

private struct RulingRow: View {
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
                    Text("\(caseNumber)")
                        .font(.system(size: bodySize * CGFloat(fontScale) * 0.85))
                        .foregroundStyle(.secondary)
                } else {
                    Text("Case number not listed")
                        .font(.system(size: bodySize * CGFloat(fontScale) * 0.85))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
    }
}

#Preview {
    ContentView()
}
