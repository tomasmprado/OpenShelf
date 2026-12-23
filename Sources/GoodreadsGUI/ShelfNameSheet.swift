import SwiftUI

/// "New Shelf" and "Rename Shelf", without going to the site.
struct ShelfNameSheet: View {
    @ObservedObject var model: LibraryModel
    /// The shelf to rename; nil for a new one.
    let shelf: Shelf?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var isSaving = false
    @State private var error: String?

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(shelf == nil ? "New Shelf" : "Rename Shelf").heading(17)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).onSubmit(save)
            Text(error ?? String(localized: "Goodreads writes shelf names in lower case, with dashes for spaces."))
                .appFont(size: 11).foregroundStyle(error == nil ? Color.secondary : Color.red)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if isSaving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(shelf == nil ? "Create" : "Rename", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty || trimmed == shelf?.name || isSaving)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { name = shelf?.name ?? "" }
        .interactiveDismissDisabled(isSaving)
    }

    private func save() {
        guard !trimmed.isEmpty, trimmed != shelf?.name, !isSaving else { return }
        isSaving = true
        error = nil
        Task {
            do {
                try await model.saveShelf(named: trimmed, renaming: shelf)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            isSaving = false
        }
    }
}

extension LibraryModel {
    /// Unlike changes to books this waits for Goodreads, which has the last
    /// word on the name.
    func saveShelf(named name: String, renaming old: Shelf? = nil) async throws {
        if let old {
            // What's on its way still goes by the old name.
            await sendOutbox()
            guard !Outbox.shared.queue.contains(where: { $0.change.shelf == old.name }) else {
                throw AppError("Some changes to this shelf haven’t reached Goodreads yet. Try again once they have.")
            }
        }
        let saved = Shelf.fromSlug(try await ShelfService.saveShelf(named: name, renaming: old), count: old?.count ?? 0)
        if let old {
            ShelfCache.rename(old, to: saved)
            if let index = shelves.firstIndex(where: { $0.name == old.name }) { shelves[index] = saved }
            if selection == .shelf(old.name) { selection = .shelf(saved.name) }
            status = Status(text: "“\(old.title)” → “\(saved.title)”", isError: false)
        } else {
            if !shelves.contains(where: { $0.name == saved.name }) { shelves.append(saved) }
            status = Status(text: String(localized: "New shelf: “\(saved.title)”."), isError: false)
        }
    }
}
