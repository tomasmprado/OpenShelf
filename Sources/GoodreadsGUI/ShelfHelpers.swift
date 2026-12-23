import SwiftUI

/// "Pick for Me" on Want to Read: one book at a time from what's showing
/// (so filters and smart lists narrow it), to start or skip.
struct PickForMeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: LibraryModel
    let candidates: [ShelfEntry]
    @State private var pick: ShelfEntry?
    @State private var seen: Set<String> = []

    var body: some View {
        VStack(spacing: 16) {
            Text("Pick for Me").heading()
            if let pick {
                BookCover(url: pick.coverURL, title: pick.title, author: pick.author, width: 130)
                .id(pick.id)
                .transition(.opacity)
                VStack(spacing: 3) {
                    Text(pick.title).heading(17).multilineTextAlignment(.center)
                    Text(pick.author).appFont(size: 12).foregroundStyle(.secondary)
                    Text(detail(pick)).appFont(size: 11).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Another") { next() }
                        .keyboardShortcut(.space, modifiers: [])
                        .disabled(candidates.count < 2)
                    Button("Details") { if let current = self.pick { model.showBookDetail(current.asBook) } }
                    Button("Start Reading") {
                        // Read the pick at press time: Return's action can outlive this view.
                        guard let current = self.pick else { return }
                        Task { await model.move(current, to: .currentlyReading) }
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            } else {
                Text("Nothing on this shelf to pick from.").foregroundStyle(.secondary)
            }
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).textLink()
        }
        .padding(24)
        .frame(width: 380)
        .onAppear { next() }
    }

    private func detail(_ entry: ShelfEntry) -> String {
        var bits: [String] = []
        if let pages = model.bookExtras[entry.bookID]?.pages { bits.append(String(localized: "\(pages) pages")) }
        if let rating = model.bookExtras[entry.bookID]?.rating { bits.append("★ " + rating.formatted(.number.precision(.fractionLength(2)))) }
        if let added = entry.dateAdded, !added.isEmpty { bits.append(String(localized: "added \(ReadDates.shown(added))")) }
        return bits.joined(separator: " · ")
    }

    private func next() {
        var pool = candidates.filter { !seen.contains($0.id) }
        if pool.isEmpty { seen = []; pool = candidates }
        guard let choice = pool.randomElement() else { return }
        seen.insert(choice.id)
        withAnimation(.easeOut(duration: 0.25)) { pick = choice }
    }
}
