# MailZ - Project Context & Architecture Guide

## Overview
- **Product**: Native macOS email client and integrated helpdesk/RMA workspace.
- **Bundle ID**: `pl.unoverse.MailZ` (macOS deployment target `27.2`, team `P4A87M3Q76`).
- **Tech Stack**: Swift 5 / Swift 6 strict concurrency (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`), SwiftUI, AppKit, `WKWebView`, GRDB.swift (`7.x`, SQLite with WAL + FTS5).
- **Xcode Project Format**: Uses modern `MailZ.xcodeproj/project.xcproj` (not legacy `project.pbxproj`) with filesystem-synchronized root groups (`MailZ/`). New `.swift` files created inside `MailZ/` compile automatically without manually editing the project file.
- **Sandbox & Networking**: App Sandbox enabled (`ENABLE_APP_SANDBOX = YES`, outgoing connections, readwrite user-selected files). `MailZ/Info.plist` sets `NSAllowsLocalNetworking = YES` for LAN communication with `MailZ-RMA-Bridge`.

## Directory Structure
```text
MailZ/
├── App/            # MailZApp, AppEnvironment (@Observable @MainActor), AppCommands
├── Core/
│   ├── Formatting/ # AttachmentTextExtractor, AttributionBuilder, MissingAttachmentDetector,
│   │               # QuoteCollapseEngine, TemplateRenderer, ThreadExportService,
│   │               # ThreadPreparationService, VCardSerializer
│   ├── Models/     # Account, AppSettings, Attachment, AutomationRule, CannedResponse,
│   │               # Contact, EmailDraft, EmailMessage, EmailThread, Folder, MailLabel,
│   │               # SavedFilter, Signature, Ticket, TicketNote
│   ├── Notifications/
│   └── Security/   # KeychainService (access group $(AppIdentifierPrefix)pl.unoverse.MailZ)
├── Demo/           # DemoDataSeeder, DemoTransportSimulator
├── Helpdesk/       # RuleEngine, SubjectNormalizer, ThreadMatchingEngine,
│                   # ThreadMergeSplitService, TicketCustomFieldsExtractor,
│                   # TicketNumberFormatter, TicketSLAEvaluator, TicketWorkflowService
├── Networking/
│   ├── MIME/       # MIMEBuilder, MIMEParser, RFC2047Decoder
│   ├── Protocols/  # IMAPClient, POP3Client, SMTPClient
│   ├── RMABridge/  # RMABridgeClient, RMABridgeModels (Windows Excel COM bridge API)
│   ├── Sync/       # MessageIngestionService, OutgoingMailService, SyncCoordinator
│   └── Transport/  # MailCredentials, MailTransport
├── Persistence/    # DatabaseManager (production + demo profiles), DatabaseMaintenanceService,
│   │               # AttachmentStorage, Migrations (V1-V7), Repositories/
├── Resources/      # Localizable.xcstrings (en, pl)
├── Info.plist      # ATS config (NSAllowsLocalNetworking)
└── UI/
    ├── Composer/   # ComposerWindowView, QuickReplyBarView, TemplatePickerPopover, TemplateVariablesSheet
    ├── Contacts/   # ContactsListView, ContactDetailView
    ├── HTML/       # HTMLPreviewWebView, MessageWebView, RichHTMLTextEditor
    ├── Main/       # MainSplitView, SidebarView, ConversationListView, ThreadDetailView,
    │               # CommandPaletteView, FilterBuilderSheet, ExportThreadSheet,
    │               # SingleMessageWindowView, ThreadWindowView
    ├── RMABridge/  # ExcelRMAModuleView (full-screen editable SERWISOWY2026 grid)
    ├── Settings/   # SettingsView + Accounts, Sync, Editor, Signatures, Templates, Attribution,
    │               # TicketRules, LabelsAndRules, StorageAndBackup, RMABridge tabs
    └── Ticket/     # TicketInspectorView, RMABridgeInspectorSection, RMABridgeSheets,
                    # MergeThreadSheet, LinkThreadToTicketSheet
```

## Key Architectural Invariants & Subsystems

### Concurrency & Persistence
- `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`: mark all non-UI models, GRDB records, persistence migrations/repositories, network clients, and formatters `nonisolated`.
- **Migrations**: `V1InitialSchema` through `V7TicketRMANumber`. Never modify already-shipped migrations (`V1`–`V7`); add a new `V8...` migration for schema changes.
- **FTS5 Indexes**: `messages_fts`, `tickets_fts` (`displayCode`, `subject`, `requesterName`, `requesterEmail`, `serialNumber`, `partNumber`, `customerName`, `rmaNumber`), and `attachments_fts` (`filename`, `extractedText` for `PDF`, `TXT`, `LOG`, `CSV`).
- **Database Profiles**: Production (`mailz.sqlite` + `Attachments/`) and isolated Demo (`mailz-demo.sqlite` + `Attachments-Demo/`), switchable at runtime via `AppEnvironment`.

### HTML Rendering & Rich Composer
- **`MessageWebView`**: Uses pooled `WKWebView` instances, cached content-blocking rules, `cid:` inline image data-URI resolution, background `O(N)` `ThreadPreparationService` with LRU snapshot caching, isolated per-card height caching, and native SwiftUI rendering for pure plain-text messages.
- **Base Font & Dark Mode**: `html, body` base `font-size` is `12pt` (`16px`) so HTML fragments without explicit inline `font-size` match standard clients (Outlook). Dark mode adaptation uses read-then-write computed styles and can be bypassed with **Original Colors**.
- **Outgoing Composition**: `RichHTMLTextEditor` defaults to `Aptos 12 pt` (`lineHeight 1.5`), normalizes WebKit-split `mailz-body` divs in `mailzGetCleanHTML`, and `ComposerWindowView` wraps outgoing HTML in `<div style="editorBodyInlineStyle">...</div>`.
- **History**: Separates quoted reply chains, detects quote history tampering, and supports `Full Thread History` and `Rebuild History` toggles.

### Helpdesk, Automation & Templates
- **Custom Fields**: `serialNumber`, `partNumber`, `rmaNumber`, `customerName` extracted automatically via `TicketCustomFieldsExtractor`, editable in `TicketInspectorView`, searchable via FTS5 and `SavedFilter`, and synced with template variables (`{{serial_number}}`, `{{part_number}}`, `{{rma_number}}`, `{{customer}}`, `{{tracking_number}}`). Unfilled template variables in `TemplateVariablesSheet` insert `XXX` without saving `XXX` back to the ticket.
- **SLA**: Supports configured workdays, 15-minute `Start`/`End` business-hour slots (`00:00`-`24:00`), and holiday exclusions (including Polish public holiday presets).
- **Suggested & Linked Threads**: `TicketRepository.fetchSerialNumberLinkSuggestions` proposes threads matching a ticket's `Serial Number`, with inline preview (`SuggestedLinkPreviewSheet`) and dismiss tracking.
- **Automation Rules**: Compound `AND`/`OR` rules evaluated on sync, outgoing/Sent mail, and manual **Run Rules Now** (`Cmd+Opt+L`).

### Companion Project: `MailZ-RMA-Bridge` (Windows Excel COM)
- Located at `/Users/unomartino/Developer/MailZ-RMA-Bridge` (separate Git repo, deployed on `10.211.55.4:8765`).
- Runs FastAPI + `pywin32` inside Windows interactive **Session 1** (Logon Scheduled Task) to interact via single-threaded COM STA with live open OneDrive Excel workbooks (`SERWISOWY2026.xlsm` sheet `Serwisy` table `Table1`, `Numery_seryjne.xlsm`) and `Z:\SERWISOWE\` CRS `.docx` templates without modifying `.xlsm` files.
- Exposed inside MailZ via `RMABridgeClient`, `RMABridgeSettingsTab` (token stored in Keychain), `RMABridgeInspectorSection` (base RMA + expandable `-01..-NN` items), and the top-bar `Excel RMA` module (`ExcelRMAModuleView`).

## Strict Guidelines & Build Commands
1. **Zero Emojis**: Never place emojis anywhere in UI strings, SF Symbols, comments, code, `README.md`, or documentation.
2. **Uniform macOS Controls**: Keep dialog footer buttons uniform `.regular` size and framed `+`/`-` icons where used.
3. **Production Safety**: Never send mutating (`POST`/`PATCH`/`DELETE`) test requests to live production Excel workbooks on `10.211.55.4`.
4. **Build Command**:
   ```bash
   xcodebuild -project MailZ.xcodeproj -scheme MailZ -configuration Debug build
   ```
5. **Release Workflow**: Push git tags matching `v*` to `origin` to trigger `.github/workflows/release.yml` (ad-hoc signed `Release` ZIP + `.sha256` GitHub Release).
