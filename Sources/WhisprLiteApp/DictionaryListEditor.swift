import SwiftUI
import WhisprLiteCore

struct DictionaryListEditor: View {
    @Binding var dictionary: DictionaryEntries
    @State private var draft = ""
    @State private var editing: String?
    @State private var message = ""
    @State private var hovered: String?
    @FocusState private var entryFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Dictionary and phrases").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(dictionary.entries.count) \(dictionary.entries.count == 1 ? "entry" : "entries") · A–Z").settingsCaption()
            }.padding(.horizontal, 2)
            Text("Names and terms guide the local model. For an exact correction, add spoken phrase > Written phrase; case is ignored. You can paste comma-separated words to add several.")
                .settingsCaption().padding(.leading, 2)
            VStack(spacing: 0) {
                entryField.padding(10)
                Divider()
                entryList
            }.settingsCard()
        }
    }

    private var entryField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("Word, phrase, or spoken > Written", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(editing == nil ? "New dictionary entry" : "Edit dictionary entry")
                    .focused($entryFocused)
                    .onSubmit(apply)
                    .onChange(of: draft) { _, _ in message = "" }
                Button(editing == nil ? "Add" : "Update", action: apply)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if editing != nil {
                    Button("Cancel", action: cancel)
                }
            }
            if !message.isEmpty {
                Text(message).font(.subheadline).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var entryList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if dictionary.entries.isEmpty {
                        Text("No entries yet. Add a name or phrase above.")
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(24)
                    }
                    ForEach(dictionary.entries, id: \.self) { entry in
                        entryRow(entry).id(entry)
                        if entry != dictionary.entries.last { Divider().padding(.leading, 14) }
                    }
                }
            }
            .frame(height: 188)
            .onChange(of: dictionary) { old, new in
                if let added = new.entries.first(where: { !old.entries.contains($0) }) {
                    proxy.scrollTo(added, anchor: .center)
                }
            }
        }
    }

    private func entryRow(_ entry: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            entryText(entry).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                editing = entry; draft = entry; message = ""; entryFocused = true
            } label: { Image(systemName: "pencil") }
                .help("Edit entry").accessibilityLabel("Edit \(entry)")
            Button(role: .destructive) {
                dictionary.remove(entry)
                if editing == entry { cancel() }
            } label: { Image(systemName: "minus.circle") }
                .help("Remove entry").accessibilityLabel("Remove \(entry)")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(editing == entry ? Color.accentColor.opacity(0.14) : hovered == entry ? Color.primary.opacity(0.05) : .clear)
        .onHover { inside in
            if inside { hovered = entry } else if hovered == entry { hovered = nil }
        }
    }
    /// A correction reads as "spoken → Written"; anything else shows as typed.
    private func entryText(_ entry: String) -> Text {
        guard let correction = DictionaryEntries.correction(entry) else { return Text(entry) }
        return Text("\(Text(correction.spoken).foregroundStyle(.secondary))  \(Text("→").foregroundStyle(.tertiary))  \(Text(correction.written))")
    }

    private func apply() {
        if let error = DictionaryEntries.validationMessage(for: draft) {
            message = error
            return
        }
        let previous = dictionary
        if let editing { dictionary.replace(editing, with: draft) }
        else { dictionary.add(draft) }
        if editing == nil, dictionary == previous {
            message = "That entry is already in the dictionary."
            return
        }
        draft = ""; editing = nil; message = ""; entryFocused = true
    }

    private func cancel() {
        draft = ""; editing = nil; message = ""
    }
}
