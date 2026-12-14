import SwiftUI

/// Det assistenten husker om Oliver (lagres bare på telefonen).
struct MemoryItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var added = Date.now
}

enum AssistantMemory {
    static let key = "assistant-memory-v1"

    static var items: [MemoryItem] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([MemoryItem].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    static func add(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "Ingenting å huske." }
        var all = items
        if all.contains(where: { $0.text.caseInsensitiveCompare(t) == .orderedSame }) { return "Husker det allerede." }
        all.append(MemoryItem(text: t))
        items = Array(all.suffix(80))
        return "Lagret: \(t)"
    }

    static func forget(_ query: String) -> String {
        let q = query.lowercased()
        let before = items
        items = before.filter { !$0.text.lowercased().contains(q) }
        let n = before.count - items.count
        return n == 0 ? "Fant ingenting som matchet «\(query)»." : "Glemte \(n) ting."
    }

    /// Til systemprompten.
    static var promptBlock: String {
        let list = items
        guard !list.isEmpty else { return "" }
        return "\nDette vet du om Oliver (lagret med husk):\n" + list.map { "- \($0.text)" }.joined(separator: "\n") + "\n"
    }
}

/// Listen i Innstillinger: se, legge til og slette.
struct MemorySection: View {
    @State private var list = AssistantMemory.items
    @State private var newText = ""
    var body: some View {
        Section {
            ForEach(list) { m in Text(m.text).font(.subheadline) }
                .onDelete { idx in
                    list.remove(atOffsets: idx)
                    AssistantMemory.items = list
                }
            HStack {
                TextField("Legg til, f.eks. «Mamma heter Anne»", text: $newText)
                Button("Legg til") {
                    _ = AssistantMemory.add(newText); newText = ""; list = AssistantMemory.items
                }
                .disabled(newText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: { Text("Assistentens hukommelse") } footer: {
            Text("Assistenten lagrer ting du forteller den, og bruker dem i svar og utkast. Sveip for å slette. Lagres bare på telefonen.")
        }
        .onAppear { list = AssistantMemory.items }
    }
}
