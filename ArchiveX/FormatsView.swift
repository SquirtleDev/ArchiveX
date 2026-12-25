import SwiftUI

struct FormatsView: View {
    @State private var searchText = ""
    @State private var filter: String = "All"

    private var filtered: [FormatCapability] {
        FormatCatalog.all.filter {
            (searchText.isEmpty || $0.ext.localizedCaseInsensitiveContains(searchText)) &&
            (filter == "All" || (filter == "Extract available" && $0.extraction == .available) ||
             (filter == "Compression available" && $0.compression == .available) ||
             (filter == "Conditional" && ($0.extraction == .conditional || $0.compression == .conditional)) ||
             (filter == "Inspect only" && ($0.extraction == .inspectOnly || $0.compression == .inspectOnly)) ||
             (filter == "Planned" && ($0.extraction == .planned || $0.compression == .planned)) ||
             (filter == "Unavailable" && ($0.extraction == .unavailable || $0.compression == .unavailable)))
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Filter", selection: $filter) {
                        ForEach(["All", "Extract available", "Compression available", "Conditional", "Inspect only", "Planned", "Unavailable"], id: \.self) { Text($0) }
                    }
                    .pickerStyle(.menu)
                }
                Section {
                    Text("\(filtered.count) of \(FormatCatalog.all.count) formats shown")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(filtered) { item in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(item.ext).font(.headline.monospaced())
                            Spacer()
                            Text(item.extraction.rawValue).font(.caption).foregroundStyle(item.extraction.color)
                        }
                        HStack {
                            Text("Extract: \(item.extraction.rawValue)")
                            Spacer()
                            Text("Create: \(item.compression.rawValue)")
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        Text(item.notes).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 5)
                }
            }
            .searchable(text: $searchText, prompt: "Search formats")
            .navigationTitle("Format library")
        }
    }
}
