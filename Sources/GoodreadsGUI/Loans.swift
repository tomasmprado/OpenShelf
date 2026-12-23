import SwiftUI
import UserNotifications

/// A paper book you lent to someone. Kept on this Mac (and in backups and
/// iCloud); Goodreads has nowhere to put it.
struct Loan: Codable, Sendable, Equatable, Identifiable {
    let bookID: String
    let title: String
    let author: String
    let coverURLString: String?
    var person: String
    var since: Date
    /// The day to be reminded to ask for it back.
    var remind: Date?

    var id: String { bookID }
    var isDue: Bool { remind.map { $0 <= Date() } ?? false }

    var asBook: Book {
        Book(id: bookID, title: title, author: author, coverURL: coverURLString.flatMap(URL.init(string:)),
             rating: nil, goodreadsID: bookID)
    }
}

enum Loans {
    static let category = "loan"
    private static let namespace = "loans"
    private static let key = "all"

    static func all() async -> [String: Loan] {
        await DataCache.shared.read([String: Loan].self, namespace, key, ttl: .infinity)?.value ?? [:]
    }

    static func set(_ loan: Loan?, for bookID: String) async {
        await DataCache.shared.modify([String: Loan].self, namespace, key, default: [:]) { $0[bookID] = loan }
    }

    /// Due ones first, then the longest gone.
    static func sorted(_ loans: [String: Loan]) -> [Loan] {
        loans.values.sorted { ($0.isDue ? 0 : 1, $0.since) < ($1.isDue ? 0 : 1, $1.since) }
    }

    /// One notification per loan with a reminder still to come, at 10:00 on
    /// its day. Done over from scratch, so loans from another Mac count too.
    @MainActor
    static func reschedule(_ loans: [String: Loan]) async {
        let center = UNUserNotificationCenter.current()
        let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("loan-") }
        center.removePendingNotificationRequests(withIdentifiers: old)
        for loan in loans.values {
            guard let remind = loan.remind,
                  let when = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: remind),
                  when > Date() else { continue }
            let content = UNMutableNotificationContent()
            content.title = String(localized: "\(loan.person) still has your book")
            content.body = String(localized: "“\(loan.title)”, lent on \(loan.since.formatted(date: .long, time: .omitted)).")
            content.sound = .default
            content.categoryIdentifier = category
            content.userInfo = ["bookID": loan.bookID]
            let day = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: when)
            try? await center.add(UNNotificationRequest(
                identifier: "loan-\(loan.bookID)", content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: day, repeats: false)))
        }
    }
}

extension LibraryModel {
    func setLoan(_ loan: Loan?, for bookID: String) async {
        await Loans.set(loan, for: bookID)
        await reloadLoans()
    }

    func reloadLoans() async {
        loans = await Loans.all()
        await Loans.reschedule(loans)
    }
}

/// Who has the book, since when, and whether to be reminded.
struct LendSheet: View {
    let book: Book
    let bookID: String
    @ObservedObject private var model = LibraryModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var person = ""
    @State private var since = Date()
    @State private var wantsReminder = true
    @State private var remind = Calendar.current.date(byAdding: .month, value: 1, to: Date()) ?? Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Lend a Book").appFont(size: 15, weight: .semibold)
                Text(verbatim: "\(book.title) — \(book.author)")
                    .appFont(size: 12).foregroundStyle(.secondary).lineLimit(2)
            }
            TextField("Who’s borrowing it?", text: $person).textFieldStyle(.roundedBorder)
            DatePicker("Lent on", selection: $since, in: ...Date(), displayedComponents: .date)
            HStack {
                Toggle("Remind me on", isOn: $wantsReminder).toggleStyle(.checkbox)
                DatePicker("Remind me on", selection: $remind, in: Date()..., displayedComponents: .date)
                    .labelsHidden()
                    .disabled(!wantsReminder)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Lend") {
                    let loan = Loan(bookID: bookID, title: book.title, author: book.author,
                                    coverURLString: book.coverURL?.absoluteString,
                                    person: person.trimmingCharacters(in: .whitespacesAndNewlines),
                                    since: since, remind: wantsReminder ? remind : nil)
                    Task {
                        if wantsReminder { _ = await FriendNotifier.requestPermission() }
                        await model.setLoan(loan, for: bookID)
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(person.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}

/// Book Details: who has your copy, or a button to lend it.
struct LoanSection: View {
    let book: Book
    let bookID: String
    @ObservedObject var model: LibraryModel
    @State private var lending = false
    @State private var borrowing = false

    var body: some View {
        HStack(spacing: 8) {
            if let loan = model.borrowed[bookID] {
                Label(loan.borrowedText.prefix(1).uppercased() + loan.borrowedText.dropFirst(), systemImage: "arrow.uturn.left")
                    .appFont(size: 12).foregroundStyle(loan.isLate ? Color.rubric : Color.primary)
                Button("Given Back") { Task { await model.setBorrowed(nil, for: bookID) } }.controlSize(.small).glassButton()
                Button("Change") { borrowing = true }.controlSize(.small).glassButton()
            } else if let loan = model.loans[bookID] {
                Label(String(localized: "Lent to \(loan.person) since \(loan.since.formatted(date: .abbreviated, time: .omitted))"),
                      systemImage: "person.crop.circle.badge.clock")
                    .appFont(size: 12)
                    .foregroundStyle(loan.isDue ? Color.orange : Color.primary)
                Button("It’s Back") { Task { await model.setLoan(nil, for: bookID) } }
                    .controlSize(.small).glassButton()
            } else {
                Button { lending = true } label: {
                    Label("Lend…", systemImage: "person.crop.circle.badge.plus").appFont(size: 11)
                }
                .controlSize(.small).glassButton()
                Button { borrowing = true } label: { Label("Borrowed…", systemImage: "arrow.uturn.left").appFont(size: 11) }
                    .controlSize(.small).glassButton()
            }
        }
        .sheet(isPresented: $lending) { LendSheet(book: book, bookID: bookID) }
        .sheet(isPresented: $borrowing) { BorrowSheet(book: book, bookID: bookID) }
    }
}

/// The Stats card listing the books other people have.
struct LoansCard: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        let loans = Loans.sorted(model.loans)
        if !loans.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Lent Books").heading()
                ForEach(loans) { loan in
                    HStack(spacing: 10) {
                        BookCover(url: loan.asBook.coverURL, title: loan.title, author: loan.author, width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(loan.title).appFont(size: 13, weight: .medium, design: .serif).lineLimit(1)
                            Text("Lent to \(loan.person) since \(loan.since.formatted(date: .abbreviated, time: .omitted))")
                                .appFont(size: 10)
                                .foregroundStyle(loan.isDue ? Color.rubric : Color.secondary)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { model.showBookDetail(loan.asBook) }
                        Spacer()
                        Button("It’s Back") { Task { await model.setLoan(nil, for: loan.bookID) } }
                            .controlSize(.small)
                    }
                }
            }
            .pagePart()
        }
    }
}
