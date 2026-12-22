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

/// "Rate Unrated" on Read: your unrated books one at a time — 1 to 5 to
/// rate, S to skip.
struct QuickRateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: LibraryModel
    @State private var queue: [ShelfEntry]
    @State private var rated = 0
    @State private var failure: String?

    init(model: LibraryModel, unrated: [ShelfEntry]) {
        self.model = model
        _queue = State(initialValue: unrated)
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Rate Unrated Books").heading()
                Spacer()
                Text("\(queue.count) left").appFont(size: 11).foregroundStyle(.secondary)
            }
            if let entry = queue.first {
                BookCover(url: entry.coverURL, title: entry.title, author: entry.author, width: 120)
                .id(entry.id)
                .transition(.push(from: .trailing))
                VStack(spacing: 2) {
                    Text(entry.title).heading(17).multilineTextAlignment(.center).lineLimit(2)
                    Text(entry.author).appFont(size: 12).foregroundStyle(.secondary)
                    if let date = entry.dateRead, !date.isEmpty {
                        Text(String(localized: "read \(ReadDates.shown(date))")).appFont(size: 11).foregroundStyle(.tertiary)
                    }
                }
                HStack(spacing: 8) {
                    ForEach(1...5, id: \.self) { stars in
                        Button {
                            // The book on screen now: a keyboard shortcut's action can
                            // outlive the view it was made with, so don't capture it.
                            rateCurrent(stars)
                        } label: {
                            Text(String(repeating: "★", count: stars)).appFont(size: 12)
                        }
                        .keyboardShortcut(KeyEquivalent(Character("\(stars)")), modifiers: [])
                        .help(StarPicker.phrase(stars))
                    }
                }
                if let failure {
                    Text(failure).appFont(size: 11).foregroundStyle(.orange)
                        .multilineTextAlignment(.center).lineLimit(3)
                }
                HStack {
                    Button("Skip") { skip() }.keyboardShortcut("s", modifiers: [])
                    Text("Press 1–5 to rate, S to skip.").appFont(size: 10).foregroundStyle(.tertiary)
                }
            } else {
                Text(rated > 0 ? String(localized: "Rated \(rated) books. All done!") : String(localized: "Every book on Read has a rating."))
                    .foregroundStyle(.secondary)
            }
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).textLink()
        }
        .padding(22)
        .frame(width: 400)
    }

    private func rateCurrent(_ stars: Int) {
        guard let entry = queue.first else { return }
        Task {
            // A book Goodreads wouldn't take goes back in the queue, with why.
            if let error = await model.rate(entry, stars: stars) {
                rated -= 1
                failure = String(localized: "Couldn’t rate “\(entry.title)”: \(error)")
                withAnimation(.easeInOut(duration: 0.25)) { queue.append(entry) }
            }
        }
        failure = nil
        rated += 1
        withAnimation(.easeInOut(duration: 0.25)) { _ = queue.removeFirst() }
    }

    private func skip() {
        guard !queue.isEmpty else { return }
        withAnimation(.easeInOut(duration: 0.25)) { queue.append(queue.removeFirst()) }
    }
}
