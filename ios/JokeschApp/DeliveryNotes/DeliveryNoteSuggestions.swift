import SwiftUI

/// Vorschläge zum Antippen: das Häufigste als Leiste, alles in einer Liste mit Suche
struct SuggestionBar: View {
    /// „Produkte“ oder „Arbeiten“
    let title: String
    let matching: [String]
    let all: [String]
    /// Was schon auf dem Lieferschein steht, z. B. „2 m“
    let taken: (String) -> String?
    let add: (String) -> Void
    @State private var showAll = false

    var body: some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    // Lange Texte passen nicht auf einen Knopf, sie stehen in der Liste
                    ForEach(matching.filter { $0.count <= 60 }.prefix(12), id: \.self) { s in
                        Button(s) { add(s) }.buttonStyle(.noteSecondary)
                    }
                }
            }
            Button("Alle") {
                UIApplication.shared.hideKeyboard()
                showAll = true
            }
            .buttonStyle(.noteSecondary).fixedSize()
            .accessibilityLabel("Alle Vorschläge")
        }
        .sheet(isPresented: $showAll) { SuggestionSheet(title: title, all: all, taken: taken, add: add) }
    }
}

private struct SuggestionSheet: View {
    let title: String
    let all: [String]
    let taken: (String) -> String?
    let add: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var found: [String] {
        let words = query.split(separator: " ").map(String.init)
        return all.filter { s in words.allSatisfy { s.localizedCaseInsensitiveContains($0) } }
    }

    var body: some View {
        NavigationStack {
            List {
                if found.isEmpty { Text("Nichts gefunden").font(JKFont.regular(15)).foregroundStyle(Color.jkMuted).listRowBackground(Color.clear) }
                ForEach(found, id: \.self) { s in
                    Button { add(s) } label: {
                        HStack(spacing: 14) {
                            Text(s).font(JKFont.regular(16)).foregroundStyle(Color.jkText).multilineTextAlignment(.leading)
                            Spacer()
                            if let taken = taken(s) { Text(taken).font(JKFont.medium(15)).foregroundStyle(Color.jkBlue) }
                            Image(systemName: "plus.circle.fill").font(.system(size: 24)).foregroundStyle(Color.jkBlue)
                        }
                        .frame(minHeight: 44)
                    }
                    .accessibilityLabel([s, taken(s)].compactMap { $0 }.joined(separator: ", "))
                    .listRowBackground(Color.jkSurface)
                }
            }
            .jkScreen()
            .navigationTitle("Häufige \(title)")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Suchen")
            .autocorrectionDisabled()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
        }
    }
}
