# Mail Client for macOS

A fast, native macOS 26 email client for Gmail, Microsoft 365 and IMAP accounts.

The interface only reads from a local SQLite database. A background sync engine talks to the servers and writes to the database, so a slow network never freezes the window.

## Layout

| Path | What |
| --- | --- |
| `App/` | SwiftUI app (three-pane window) |
| `Packages/MailCore/` | Models, database (GRDB + FTS5), sync engine, OAuth; unit tests |
| `project.yml` | XcodeGen project definition |
| `docs/SETUP.md` | Build, run, and OAuth client setup |

## Status

Phase 0 (foundation): local store, sync engine skeleton, Google and Microsoft sign-in, interface shell. Mail sync starts in Phase 1.
