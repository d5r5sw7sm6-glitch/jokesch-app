import SwiftUI

/// Farbpunkt einer HIW-Farbe (mit Rand, damit auch Weiß sichtbar ist)
struct HiwColorDot: View {
    let color: String?
    var size: CGFloat = 14

    var body: some View {
        Circle()
            .fill(Color(hexString: color) ?? Color.clear)
            .overlay(Circle().strokeBorder(Color.jkMuted.opacity(0.6), lineWidth: 1))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Liste der HIW-Farben zum Antippen; „Keine Farbe“ oben
struct HiwCategoryList: View {
    let categories: [HiwCategory]
    let selected: Int?
    var noneLabel = "Keine Farbe"
    let onPick: (HiwCategory?) -> Void
    @State private var filter = ""

    private var shown: [HiwCategory] {
        let f = filter.trimmingCharacters(in: .whitespaces)
        return f.isEmpty ? categories : categories.filter { $0.name.localizedCaseInsensitiveContains(f) }
    }

    var body: some View {
        List {
            Section {
                row(name: noneLabel, color: nil, isSelected: selected == nil) { onPick(nil) }
            }
            .listRowBackground(Color.jkSurface)
            Section {
                ForEach(shown) { c in
                    row(name: c.name, color: c.color, isSelected: c.nr == selected) { onPick(c) }
                }
            }
            .listRowBackground(Color.jkSurface)
        }
        .searchable(text: $filter, prompt: "Name suchen")
        .font(JKFont.regular(16))
        .jkScreen()
    }

    private func row(name: String, color: String?, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if color != nil { HiwColorDot(color: color, size: 18) } else {
                    Image(systemName: "circle.slash").foregroundStyle(Color.jkMuted).frame(width: 18)
                }
                Text(name).foregroundStyle(Color.jkText)
                Spacer()
                if isSelected { Image(systemName: "checkmark").foregroundStyle(Color.jkBlue) }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Admin: Farbe im HIW-Kalender für einen Benutzer festlegen
struct HiwColorSheet: View {
    let user: AppUser
    let onChanged: (AppUser) -> Void
    @Environment(APIClient.self) private var api
    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss
    @State private var categories: [HiwCategory] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if categories.isEmpty {
                    Text(error ?? "In HIW sind keine Farben hinterlegt.")
                        .foregroundStyle(error == nil ? Color.jkMuted : .red)
                        .padding()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 0) {
                        Text("Neue Termine von \(user.displayName) bekommen diese Farbe automatisch, in HIW und in der App. Beim Termin lässt sie sich ändern.")
                            .font(JKFont.light(14)).foregroundStyle(Color.jkMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20).padding(.vertical, 10)
                        if let error { Text(error).foregroundStyle(.red).padding(.horizontal, 20) }
                        HiwCategoryList(categories: categories, selected: user.hiwKategorie) { pick($0) }
                    }
                }
            }
            .jkScreen()
            .navigationTitle("Farbe im HIW-Kalender")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } } }
            .task { await load() }
        }
    }

    private func load() async {
        do { categories = try await api.hiwCategories() } catch { self.error = error.localizedDescription }
        loading = false
    }

    private func pick(_ c: HiwCategory?) {
        Task {
            do {
                let updated = try await api.setHiwColor(of: user.id, to: c?.nr)
                onChanged(updated)
                // eigene Farbe: gleich beim nächsten Termin vorgewählt
                if updated.id == auth.user?.id { await auth.reloadUser() }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
