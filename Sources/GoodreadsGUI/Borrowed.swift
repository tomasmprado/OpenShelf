import SwiftUI
import UserNotifications

/// Books other people, or a library, lent you. The same record as a book you
/// lent, kept apart: `person` is whose it is, `remind` the day it's due.
enum Borrowed {
    static let store = KeptStore<Loan>(namespace: "borrowed")

    /// The first to give back first; those without a day last.
    static func sorted(_ books: [String: Loan]) -> [Loan] {
        books.values.sorted { ($0.remind ?? .distantFuture, $0.since) < ($1.remind ?? .distantFuture, $1.since) }
    }

    /// 10:00 the day before and on the day itself, those still to come.
    static func reminders(for due: Date, now: Date = Date(), calendar: Calendar = .current) -> [Date] {
        [-1, 0].compactMap { calendar.date(byAdding: .day, value: $0, to: due) }
            .compactMap { calendar.date(bySettingHour: 10, minute: 0, second: 0, of: $0) }
            .filter { $0 > now }
    }

    /// Done over from scratch, so books from another Mac count too.
    @MainActor
    static func reschedule(_ books: [String: Loan]) async {
        let center = UNUserNotificationCenter.current()
        let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("borrowed-") }
        center.removePendingNotificationRequests(withIdentifiers: old)
        for book in books.values {
            guard let due = book.remind else { continue }
            for when in reminders(for: due) {
                let content = UNMutableNotificationContent()
                content.title = Calendar.current.isDate(when, inSameDayAs: due) ? String(localized: "“\(book.title)” is due back today")
                                                                               : String(localized: "“\(book.title)” is due back tomorrow")
                content.body = String(localized: "It’s from \(book.person).")
                content.sound = .default
                content.categoryIdentifier = Loans.category
                content.userInfo = ["bookID": book.bookID]
                let day = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: when)
                try? await center.add(UNNotificationRequest(
                    identifier: "borrowed-\(book.bookID)-\(day.day ?? 0)", content: content,
                    trigger: UNCalendarNotificationTrigger(dateMatching: day, repeats: false)))
            }
        }
    }
}

extension Loan {
    /// For a borrowed one: today is the last day, or it's past.
    var isLate: Bool { remind.map { Calendar.current.startOfDay(for: $0) <= Date() } ?? false }

    /// "borrowed from Rui, due Jan 3"
    var borrowedText: String {
        guard let remind else { return String(localized: "borrowed from \(person)") }
        return String(localized: "borrowed from \(person), due \(LibraryModel.shortDate(remind))")
    }
}

extension LibraryModel {
    func setBorrowed(_ book: Loan?, for bookID: String) async {
        await Borrowed.store.set(book, for: bookID)
        await reloadBorrowed()
    }

    func reloadBorrowed() async {
        borrowed = await Borrowed.store.all()
        await Borrowed.reschedule(borrowed)
    }
}

/// Whose the book is, and when it goes back.
struct BorrowSheet: View {
    let book: Book
    let bookID: String
    @ObservedObject private var model = LibraryModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var person = ""
    @State private var since = Date()
    @State private var hasDay = true
    @State private var due = Calendar.current.date(byAdding: .day, value: 15, to: Date()) ?? Date()

    private var name: String { person.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Borrowed Book").heading(17)
                Text(verbatim: "\(book.title) — \(book.author)").appFont(size: 12).foregroundStyle(.secondary).lineLimit(2)
            }
            TextField("Whose is it? A friend, or a library", text: $person).textFieldStyle(.roundedBorder)
            DatePicker("Borrowed on", selection: $since, in: ...Date(), displayedComponents: .date)
            HStack {
                Toggle("Give back by", isOn: $hasDay).toggleStyle(.checkbox)
                DatePicker("Give back by", selection: $due, displayedComponents: .date).labelsHidden().disabled(!hasDay)
            }
            if hasDay { Text("You’re reminded the day before and on the day.").appFont(size: 11).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    let loan = Loan(bookID: bookID, title: book.title, author: book.author, coverURLString: book.coverURL?.absoluteString,
                                    person: name, since: since, remind: hasDay ? due : nil)
                    Task {
                        if hasDay { _ = await FriendNotifier.requestPermission() }
                        await model.setBorrowed(loan, for: bookID)
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear {
            // One that's there already: the library gave you more time, say.
            guard let saved = model.borrowed[bookID] else { return }
            person = saved.person
            since = saved.since
            hasDay = saved.remind != nil
            due = saved.remind ?? due
        }
    }
}

/// "Borrowed…", or "Given Back" and "Change", in a book's menu.
struct BorrowedMenu: View {
    @ObservedObject var model: LibraryModel
    let book: Book
    let bookID: String

    var body: some View {
        if let loan = model.borrowed[bookID] {
            Button("Given Back to \(loan.person)") { Task { await model.setBorrowed(nil, for: bookID) } }
            Button("Change When It’s Due…") { model.activeSheet = .borrow(book) }
        } else {
            Button("Borrowed…") { model.activeSheet = .borrow(book) }
        }
    }
}

/// The borrowed books at the top of At Home, the first to give back first.
struct BorrowedPart: View {
    @ObservedObject var model: LibraryModel
    let books: [Loan]

    var body: some View {
        Section {
            ForEach(books) { loan in
                HStack(spacing: 14) {
                    BookCover(url: loan.asBook.coverURL, title: loan.title, author: loan.author, width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(loan.title).appFont(size: 14, weight: .medium, design: .serif).lineLimit(1)
                        Text(loan.author).appFont(size: 12).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text(loan.borrowedText).appFont(size: 11).foregroundStyle(loan.isLate ? Color.rubric : Color.secondary).lineLimit(1)
                    Button("Given Back") { Task { await model.setBorrowed(nil, for: loan.bookID) } }.controlSize(.small)
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
                .onTapGesture { model.showBookDetail(loan.asBook) }
                .contextMenu {
                    BorrowedMenu(model: model, book: loan.asBook, bookID: loan.bookID)
                    Button("View Details…") { model.showBookDetail(loan.asBook) }
                }
            }
        } header: {
            HStack(alignment: .firstTextBaseline) {
                Text("To Give Back").heading(14).foregroundStyle(.primary)
                Text(verbatim: "\(books.count)").appFont(size: 12, design: .serif).foregroundStyle(.secondary)
            }
        }
    }
}
