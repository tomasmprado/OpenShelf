# OpenShelf

A free, native Mac app for your Goodreads library. (It used to be called
Goodreads / Native GoodReads.)

**Website:** [tomasmprado.github.io/OpenShelf](https://tomasmprado.github.io/OpenShelf/) ·
[Guide](https://tomasmprado.github.io/OpenShelf/docs.html) ·
[What's new](https://tomasmprado.github.io/OpenShelf/changelog.html)

**Latest:** 3.6 — a new, bookish look; quotes photographed from the page, with
page and theme; the paper books you have at home; words you meet; prices, lent
books and rereads. [Every version](https://tomasmprado.github.io/OpenShelf/changelog.html)

## Features

- **Home**: what you're reading, your goal, a race with your friends, your
  reading streak and what to read next
- **Your shelves** as a list, a wall of covers or a bookcase of spines; a
  work's volumes show as one book
- **Suggestions that know your taste**, each saying why, and **Discover**:
  swipe through them one card at a time, ranked like a feed that learns from
  every swipe
- **A Bingo for the year** from what you rarely read, and **letters to
  yourself** that come back in a year
- **Book details**: synopsis, rating, series, reviews and the friends who
  read it
- **Friends**: what they're reading, their shelves, and how your tastes compare
- **Stats**: yearly goal, reading time, streaks, where your authors come from,
  and Your Year in Books
- **Notes, quotes and highlights** from Apple Books, Kobo, Calibre or Kindle, or
  from a photo of the page; export them to Markdown (Obsidian)
- **Quotes with page and theme**, and as a small PDF book to print; **words**
  you meet, with their meaning from your Mac's dictionary
- **Prices** on Want to Read, the **books you have at home** and on which shelf,
  and **lent books** with a reminder
- **iCloud sync between your Macs**: notes, quotes, letters, progress,
  reading time, Discover and your bingo card
- **Works offline**: changes wait and go to Goodreads when you're back online
- **Widgets, Shortcuts and Siri**, Spotlight, Safari's Share menu and a
  barcode scanner
- **AI assistants (MCP)**: Claude, Cursor, Hermes and other MCP clients can
  read your shelves and, when you ask, shelve, rate and update your books

## AI assistants (MCP)

Turn it on in **Settings → Assistants**, then **Copy Configuration** into your
assistant's MCP settings. The server runs inside the app at
`http://127.0.0.1:48151/mcp` (Streamable HTTP), only accepts connections from
your own Mac and needs a bearer token, kept in
`~/Library/Application Support/GoodreadsGUI/mcp-token`.

| Tools | |
|---|---|
| `list_shelves`, `list_shelf`, `currently_reading`, `reading_goal`, `reading_stats`, `search_library`, `search_goodreads` | read |
| `search_notes` | read your notes, quotes and reviews; off until you allow it |
| `add_book`, `add_to_shelf`, `remove_from_shelf`, `update_progress`, `rate_book`, `mark_read` | change your Goodreads account |

More in the [guide](https://tomasmprado.github.io/OpenShelf/docs.html#assistants).

## Install

Requires macOS 13 or later.

1. Download **OpenShelf.dmg** and **install.sh** from the
   [latest release](../../releases/latest).
2. In Terminal, run:

   ```sh
   bash ~/Downloads/install.sh
   ```

3. Open the app and click **Log In**.

Or with [Homebrew](https://brew.sh):

```sh
b()(brew $1 tomasmprado/tap);b tap;b trust;brew instal openshelf;bash $(b --repo)/install.sh --resign
```

The last part signs the app on your Mac, so the Keychain stops asking for your
password after updates.

## Privacy

You sign in on Goodreads' own page; the app never sees your password. Your
notes stay on your Mac, unless you turn on iCloud sync or let an AI assistant
read them.

---

Not affiliated with Goodreads or Amazon. For developers: [DEVELOPMENT.md](DEVELOPMENT.md)
and the full [CHANGELOG.md](CHANGELOG.md).
