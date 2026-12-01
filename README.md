<div align="center">
  <img src="MailZ/Assets.xcassets/AppIconLogo.imageset/icon_256x256.png" alt="MailZ Logo" width="128" height="128" />
  <h1>MailZ</h1>
  <p><strong>Native macOS Email Client &amp; Integrated Helpdesk Workspace</strong></p>
  <p>Built with Swift, SwiftUI, AppKit, WKWebView, and GRDB (SQLite).</p>
</div>

---

## Overview

**MailZ** is a native macOS desktop email client designed for speed, structured conversations, and customer support workflows. It combines full multi-account mail handling (IMAP, POP3, SMTP) with an integrated ticketing and helpdesk inspector, compound automation rules, a rich HTML composer backed by `WKWebView`, and an isolated SQLite local store.

## Download & Installation

1. Download the latest `MailZ-vX.Y.Z-macOS.zip` archive from the [GitHub Releases](https://github.com/UnoMartino/MailZ/releases) page.
2. Unzip the archive and drag `MailZ.app` into `/Applications`.
3. **First Launch (Ad-Hoc Signed Build & Gatekeeper)**:
   Prebuilt GitHub Releases are ad-hoc signed without a paid Apple Developer ID certificate or Apple notarization, so macOS Gatekeeper will block the first launch when downloaded from the internet. Clear the quarantine attribute before opening:
   ```bash
   xattr -cr /Applications/MailZ.app
   ```
   Alternatively, try opening `MailZ.app` once, then approve it in **System Settings -> Privacy & Security -> Open Anyway**.
4. **Keychain Note**: Ad-hoc builds automatically fall back to the standard macOS Login Keychain for storing account passwords. macOS may prompt to re-authorize Keychain access after replacing the app binary during updates unless you build locally using your own Apple signing certificate.

## Key Features

### Multi-Account Mail & Protocols
- **IMAP, POP3 & SMTP**: Direct protocol clients supporting Implicit TLS (`993`/`995`/`465`), STARTTLS, custom POP3 polling intervals, and configurable server deletion policies (`Never`, `Immediately`, `After X days`).
- **MIME & RFC 2047 Support**: Native MIME parsing and construction, UTF-8 / RFC 2047 header encoding/decoding, inline `cid:` image extraction and rendering, and multi-attachment handling.
- **Unified Inbox, Drafts & Undo Send**: Unified and per-account folder trees, automatic draft persistence, configurable Undo Send countdown, and a toggleable isolated Demo Mode backed by `mailz-demo.sqlite`.

### Smart Threading & History Integrity
- **Automatic & Manual Threading**: Subject and header-based thread matching alongside manual **Merge with Thread** and **Split Thread** operations.
- **Quoted History Extraction**: Automatically separates quoted reply chains (including Outlook divider lines and localized header blocks) into clean, chronological message cards inside the thread timeline.
- **History Tampering Detection**: Compares quoted reply history against previous messages in the thread, flags modifications in the UI, and automatically expands `Show quoted history` when discrepancies are detected.
- **Full Thread History & Rebuild History**: Optional composer and Quick Reply toggles to either rebuild the complete chronological conversation history (`Full Thread History`) or cleanly reconstruct the replied message's attached quote chain (`Rebuild History`) using the configured attribution style.
- **Pop-Out Windows & Export**: Open full threads or individual messages in dedicated windows and export threads for archival or sharing.

### Rich HTML Composer & Editor Preferences
- **Full macOS Typography**: Access every installed system font family (`NSFontManager`), pinned quick-access fonts (`Aptos`, `Helvetica Neue`, `Arial`, `Georgia`, `Times New Roman`, `Verdana`, `Courier New`, `Menlo`), exact `pt` sizing with `-`/`+` steppers and `8–72 pt` presets, and live toolbar state synchronized with the cursor position.
- **Formatting & Paste Controls**: Paragraph styles (`Normal`, `H1`–`H3`, `Quote`, `Code Block`), inline formatting (`Bold`, `Italic`, `Underline`, `Strikethrough`), text/highlight colors, alignment, bulleted/numbered lists, link insertion, and paste options (**Paste with Formatting**, **Paste without Formatting** via `Cmd+Shift+V`, and **Paste as Quotation**).
- **Rich Quick Reply, Templates & Scoped Signatures**: Both Quick Reply and the full composer use the rich HTML editor with `/shortcut` template insertion and full HTML formatting preserved across **Open in Window**, alongside visual/raw HTML signature editing scoped globally, per account, or separately for standard mail vs. helpdesk tickets.
- **Dedicated Editor Settings Tab**: Configure default font family, font size in `pt`, line spacing, and spell checking (defaulting to **Aptos 12 pt**).

### Adaptive Dark Mode & Attachments
- **Smart Dark Mode**: Adapts dark foreground text, washed-out backgrounds, and harsh inline highlights in both the message reader and composer while preserving original colors upon send or via the one-click **Original Colors** toggle.
- **Batch Attachment Actions**: Message attachments are displayed directly below the message header (above the body) as well as in the right-hand inspector, with **Preview All** (Quick Look) and **Download All** actions.

### Integrated Helpdesk & Ticketing
- **Ticket Workflow**: Convert any email thread into a tracked ticket with customizable subject tag formatting (prefix/suffix, digits, separator), statuses (`New`, `Open`, `Pending`, `Closed`), priorities (`Low`, `Normal`, `High`, `Urgent`), SLA evaluation badges, inline editable internal notes (positioned between Labels and Attachments in the ticket inspector), and configurable auto-CC.

### Labels & Compound Automation Rules
- **Color Labels**: Create custom color labels, assign them via toolbar or list right-click menu with instant UI refresh, and filter conversations by label.
- **Compound Rule Builder**: Multi-condition `AND` / `OR` filter editor inspired by Apple Music Smart Playlists that evaluates normalized plain and HTML message content across both incoming and outgoing/Sent mail (on sync, send, and retroactive scans via **Run Rules Now** / `Cmd+Opt+L`).

### Contacts, Notifications & Localization
- **Contacts Directory**: Manage contacts with search and vCard export/serialization.
- **Notifications & Dock Badge**: System notifications via `UNUserNotificationCenter` that automatically clear once a message is read, plus optional unread count badge on the Dock icon.
- **Command Palette & Multi-Language UI**: Quick navigation and actions via `Cmd+K`, plus an in-app language switcher (`System Default`, `Polski`, `English`) in Settings.

---

## Architecture & Project Structure

```text
MailZ/
├── App/            # AppEnvironment, AppCommands (menu bar & shortcuts)
├── Core/
│   ├── Formatting/ # AttributionBuilder, QuoteCollapseEngine, TemplateRenderer, ThreadExportService, VCardSerializer
│   ├── Models/     # Account, AppSettings, AutomationRule, EmailMessage, EmailThread, Ticket, MailLabel, Draft
│   ├── Notifications/
│   └── Security/   # KeychainService (stable keychain access group)
├── Demo/           # DemoDataSeeder & DemoTransportSimulator
├── Helpdesk/       # RuleEngine, SubjectNormalizer, ThreadMatchingEngine, ThreadMergeSplitService, TicketWorkflowService
├── Networking/
│   ├── MIME/       # MIMEBuilder, MIMEParser, RFC2047Decoder
│   ├── Protocols/  # IMAPClient, POP3Client, SMTPClient
│   ├── Sync/       # MessageIngestionService, OutgoingMailService, SyncCoordinator
│   └── Transport/  # MailCredentials, MailTransport
├── Persistence/    # DatabaseManager, Migrations (V1–V4), AttachmentStorage, Repositories
├── Resources/      # Localizable.xcstrings (en, pl)
└── UI/             # Composer, Contacts, HTML (WKWebView), Main views, Settings tabs, Ticket inspector
```

## Security & Privacy

- **App Sandbox**: Runs inside the macOS App Sandbox (`ENABLE_APP_SANDBOX = YES`) with outgoing network access and user-selected file permissions.
- **Stable Keychain Access**: Credentials are stored in the macOS Keychain using a stable access group (`$(AppIdentifierPrefix)pl.unoverse.MailZ`) so account passwords survive app rebuilds and updates.
- **Remote Image Blocking**: Remote images in incoming emails are blocked by default unless explicitly loaded by the user.
- **Local-First Storage**: All emails, threads, tickets, attachments, and rules are stored locally in an isolated SQLite database managed via GRDB.

## Building from Source

### Requirements
- macOS with Xcode installed (project uses Swift Package Manager for [GRDB.swift](https://github.com/groue/GRDB.swift)).

### Steps
1. Clone the repository:
   ```bash
   git clone https://github.com/UnoMartino/MailZ.git
   cd MailZ
   ```
2. Open `MailZ.xcodeproj` in Xcode (or build directly from the terminal):
   ```bash
   xcodebuild -project MailZ.xcodeproj -scheme MailZ -configuration Debug build
   ```
3. To archive or sign locally with your own Apple Developer account, update `DEVELOPMENT_TEAM` and `PRODUCT_BUNDLE_IDENTIFIER` in Xcode Signing & Capabilities.

## Creating a Release

Releases are built and published automatically via [`.github/workflows/release.yml`](.github/workflows/release.yml) without requiring a paid Apple Developer account:

1. Commit and push your changes to `main`.
2. Create and push a version tag starting with `v`:
   ```bash
   git tag -a v1.0.0 -m "MailZ v1.0.0"
   git push origin v1.0.0
   ```
   You can also trigger the **Release macOS App** workflow manually from the GitHub **Actions** tab and specify the target tag.
3. The workflow compiles `MailZ.app` in `Release` mode (ad-hoc signed), packages it into `MailZ-v1.0.0-macOS.zip` alongside a `.sha256` checksum, and publishes the GitHub Release.

To package a local ad-hoc Release `.zip` manually without CI:

```bash
xcodebuild -project MailZ.xcodeproj \
  -scheme MailZ \
  -configuration Release \
  -destination "generic/platform=macOS" \
  -derivedDataPath build \
  CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM="" \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGN_ENTITLEMENTS="" \
  build

ditto -c -k --sequesterRsrc --keepParent "build/Build/Products/Release/MailZ.app" "MailZ-macOS.zip"
```
