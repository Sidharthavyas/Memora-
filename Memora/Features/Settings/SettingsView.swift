//
//  SettingsView.swift
//  Memora
//
//  Settings, matching the approved HTML structure while keeping every control
//  backed by real native behaviour.
//

import SwiftUI
import UIKit

struct SettingsView: View {

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance
    @Environment(\.appSettings) private var settings
    @Environment(\.navigator) private var navigator
    @Environment(\.toastCenter) private var toast

    var body: some View {
        MemoraPage {
            Text("Settings")
                .memoraTitle()
                .foregroundStyle(tokens.ink)
                .padding(.bottom, 30)

            accountGroup
            appearanceGroup
            accessibilityGroup
            writingGroup
            pencilGroup
            intelligenceGroup
            notebookGroup

            Text(Brand.versionLine)
                .font(MemoraFont.caption)
                .foregroundStyle(tokens.ink3)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 8)
        }
    }

    // MARK: Account / iCloud

    /// iOS does not expose the person's Apple Account display name to third-
    /// party apps. The approved prototype uses a sample name, so the native
    /// implementation keeps the same visual account row without inventing a
    /// real person's identity.
    private var accountGroup: some View {
        // The row shows a chevron, so it has to go somewhere. It used to do
        // nothing at all when tapped.
        Button { navigator.push(.iCloud) } label: {
            accountRow
        }
        .buttonStyle(.plain)
        .padding(.bottom, 30)
        .accessibilityLabel("iCloud notebook sync")
        .accessibilityHint("Shows where your notebook is stored")
    }

    private var accountRow: some View {
        SettingsGroup {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Color.clear)
                        .glassSurface(.g2, cornerRadius: 28)
                    Glyph(.cloud, size: 21)
                        .foregroundStyle(tokens.ink2)
                }
                .frame(width: 56, height: 56)

                VStack(alignment: .leading, spacing: 2) {
                    Text("iCloud")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(tokens.ink)
                    Text(AppConfig.isCloudSyncAvailable ? "Apple Account · notebook sync" : "Notebook saved on this device")
                        .font(MemoraFont.foot)
                        .foregroundStyle(tokens.ink3)
                }

                Spacer(minLength: 8)
                Glyph(.chevron, size: 14).foregroundStyle(tokens.ink3)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 15)
            .contentShape(Rectangle())
        }
    }

    // MARK: Appearance

    private var appearanceGroup: some View {
        Group {
            GroupTitle("Appearance")
            SettingsGroup {
                SettingsRow(icon: .moon, label: "Dark Mode") {
                    MemoraToggle(isOn: Binding(
                        get: { appearance.isDark },
                        set: { settings.theme = $0 ? .dark : .light }
                    ))
                }

                SettingsRow(
                    icon: .text,
                    label: "Dynamic Type",
                    detail: "System",
                    showsSeparator: false
                ) {
                    EmptyView()
                }
            }
        }
        .padding(.bottom, 30)
    }

    // MARK: Accessibility

    private var accessibilityGroup: some View {
        Group {
            GroupTitle("Accessibility")
            SettingsGroup {
                SettingsRow(icon: .layers, label: "Reduce Transparency") {
                    MemoraToggle(isOn: Binding(
                        get: { settings.reduceTransparency },
                        set: { settings.reduceTransparency = $0 }
                    ))
                }

                SettingsRow(icon: .contrast, label: "Increase Contrast") {
                    MemoraToggle(isOn: Binding(
                        get: { settings.increaseContrast },
                        set: { settings.increaseContrast = $0 }
                    ))
                }

                SettingsRow(icon: .motion, label: "Reduce Motion", showsSeparator: false) {
                    MemoraToggle(isOn: Binding(
                        get: { settings.reduceMotion },
                        set: { settings.reduceMotion = $0 }
                    ))
                }
            }
        }
        .padding(.bottom, 30)
    }

    // MARK: Writing

    /// The input group. Hidden on a Mac, where the pointer already writes and
    /// the switch would have nothing on the other side of it, and on an iPhone,
    /// where the page always takes the fingertip because no Pencil can be
    /// attached to fall back to.
    @ViewBuilder
    private var writingGroup: some View {
        #if targetEnvironment(macCatalyst)
        EmptyView()
        #else
        if PencilAvailability.canAttachApplePencil {
            Group {
                GroupTitle("Writing")
                SettingsGroup {
                    SettingsRow(
                        icon: .trackpad,
                        label: "Write with the trackpad",
                        detail: "A trackpad, mouse or fingertip can draw. Two fingers still scroll the page.",
                        showsSeparator: false
                    ) {
                        MemoraToggle(isOn: Binding(
                            get: { settings.trackpadWriting },
                            set: { settings.trackpadWriting = $0 }
                        ))
                    }
                }

                Text("Turn this on where there is no Apple Pencil — an iPad with just a keyboard case, or the Simulator. It takes precedence over “Only draw with Apple Pencil” while it is on, and leaves that preference untouched for the iPad you write on.")
                    .font(MemoraFont.foot)
                    .foregroundStyle(tokens.ink3)
                    .padding(.horizontal, 4)
                    .padding(.top, 10)
            }
            .padding(.bottom, 30)
        }
        #endif
    }

    // MARK: Apple Pencil

    /// Hidden entirely on a Mac, and on an iPhone. Every row here configures
    /// Apple Pencil hardware that cannot be attached to either, and a group of
    /// four permanently inert controls is worse than no group at all. The
    /// stored preferences are untouched, so the reader's iPad keeps its
    /// settings.
    @ViewBuilder
    private var pencilGroup: some View {
        #if targetEnvironment(macCatalyst)
        EmptyView()
        #else
        if PencilAvailability.canAttachApplePencil {
            Group {
                GroupTitle("Apple Pencil")
                SettingsGroup {
                    Button { navigator.push(.pencilSqueeze) } label: {
                        SettingsRow(
                            icon: .pen,
                            label: "Squeeze",
                            detail: pencilActionLabel(settings.squeezeAction)
                        ) {
                            Glyph(.chevron, size: 14).foregroundStyle(tokens.ink3)
                        }
                    }
                    .buttonStyle(.plain)

                    Button { navigator.push(.pencilDoubleTap) } label: {
                        SettingsRow(
                            icon: .tap,
                            label: "Double Tap",
                            detail: pencilActionLabel(settings.doubleTapAction)
                        ) {
                            Glyph(.chevron, size: 14).foregroundStyle(tokens.ink3)
                        }
                    }
                    .buttonStyle(.plain)

                    SettingsRow(icon: .roll, label: "Barrel Roll") {
                        MemoraToggle(isOn: Binding(
                            get: { settings.barrelRollEnabled },
                            set: { settings.barrelRollEnabled = $0 }
                        ))
                    }

                    SettingsRow(icon: .hand, label: "Only draw with Apple Pencil", showsSeparator: false) {
                        MemoraToggle(isOn: Binding(
                            get: { settings.onlyPencilDraws },
                            set: { settings.onlyPencilDraws = $0 }
                        ))
                    }
                }
            }
            .padding(.bottom, 30)
        }
        #endif
    }

    private func pencilActionLabel(_ action: AppSettings.PencilAction) -> String {
        switch action {
        case .swap: "Switch to previous tool"
        case .eraser: "Switch to eraser"
        case .palette: "Show tool palette"
        case .undo: "Undo"
        case .none: "Nothing"
        }
    }

    // MARK: Intelligence

    private var intelligenceGroup: some View {
        Group {
            GroupTitle("Intelligence")
            SettingsGroup {
                SettingsRow(icon: .sparkle, label: "Recognise handwriting") {
                    MemoraToggle(isOn: Binding(
                        get: { settings.recogniseHandwriting },
                        set: { settings.recogniseHandwriting = $0 }
                    ))
                }

                SettingsRow(icon: .calendar, label: "Suggest calendar events") {
                    MemoraToggle(isOn: Binding(
                        get: { settings.suggestCalendarEvents },
                        set: { settings.suggestCalendarEvents = $0 }
                    ))
                }
                .disabled(!settings.recogniseHandwriting)
                .opacity(settings.recogniseHandwriting ? 1 : 0.45)

                SettingsRow(icon: .clock, label: "Daily and weekly summaries") {
                    MemoraToggle(isOn: Binding(
                        get: { settings.periodicSummaries },
                        set: { settings.periodicSummaries = $0 }
                    ))
                }
                .disabled(!settings.recogniseHandwriting)
                .opacity(settings.recogniseHandwriting ? 1 : 0.45)

                Button { navigator.push(.processing) } label: {
                    SettingsRow(
                        icon: .lock,
                        label: "Processing",
                        detail: "OCR on this iPad",
                        showsSeparator: false
                    ) {
                        Glyph(.chevron, size: 14).foregroundStyle(tokens.ink3)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.bottom, 30)
    }

    // MARK: Notebook

    private var notebookGroup: some View {
        Group {
            GroupTitle("Notebook")
            SettingsGroup {
                if AppConfig.isCloudSyncAvailable {
                    SettingsRow(
                        icon: .cloud,
                        label: "iCloud Sync",
                        detail: cloudStatusDetail
                    ) {
                        MemoraToggle(isOn: Binding(
                            get: { settings.iCloudSync },
                            set: { value in
                                settings.iCloudSync = value
                                toast.show("iCloud Sync will update after Memora restarts")
                            }
                        ))
                    }
                    .disabled(PersistenceController.didFallBackToMemory)
                } else {
                    // This build keeps the notebook on the device; there is
                    // nothing to switch, so the row states it rather than
                    // offering a toggle that would do nothing.
                    SettingsRow(icon: .cloud, label: "iCloud Sync", detail: "On this device") {
                        EmptyView()
                    }
                }

                Button { navigator.push(.export) } label: {
                    SettingsRow(icon: .share, label: "Export", detail: "PDF · Text · Images") {
                        EmptyView()
                    }
                }
                .buttonStyle(.plain)

                Button { navigator.push(.privacy) } label: {
                    SettingsRow(
                        icon: .lock,
                        label: "Privacy",
                        showsSeparator: AppConfig.current.showsDebugTools
                    ) {
                        Glyph(.chevron, size: 14).foregroundStyle(tokens.ink3)
                    }
                }
                .buttonStyle(.plain)

                // A diagnostic, not a feature. It draws the notebook's own
                // structure over the page so a spot that will not take a
                // stroke can say why, instead of the reader having to describe
                // a feeling. Development and staging builds only.
                if AppConfig.current.showsDebugTools {
                    SettingsRow(
                        icon: .warning,
                        label: "Show page diagnostics",
                        detail: "Draws segment edges and which areas accept the pen",
                        showsSeparator: false
                    ) {
                        MemoraToggle(isOn: Binding(
                            get: { settings.showsNotebookDiagnostics },
                            set: { settings.showsNotebookDiagnostics = $0 }
                        ))
                    }
                }
            }
        }
        .padding(.bottom, 30)
    }

    private var cloudStatusDetail: String? {
        if PersistenceController.didFallBackToMemory {
            return "Unavailable"
        }
        if PersistenceController.didDisableCloudForSession {
            return "Saved locally this session"
        }
        return nil
    }
}

// MARK: - Pushed settings pages

/// Where the notebook lives. Honest about this build: with iCloud sync not
/// offered, the notebook is on this device only, and the page says how to
/// keep a copy instead of showing a switch that does nothing.
struct ICloudView: View {
    @Environment(\.tokens) private var tokens
    @Environment(\.dismiss) private var dismiss
    @Environment(\.navigator) private var navigator
    @Environment(\.appSettings) private var settings

    var body: some View {
        MemoraPage {
            BackRow(title: "iCloud") { dismiss() }

            if AppConfig.isCloudSyncAvailable {
                section("Notebook sync",
                        "Your notebook syncs through your Apple Account to your other iPad, iPhone and Mac signed in with it. Changing this takes effect the next time Memora opens.")
                SettingsGroup {
                    SettingsRow(icon: .cloud, label: "iCloud Sync", showsSeparator: false) {
                        MemoraToggle(isOn: Binding(get: { settings.iCloudSync }, set: { settings.iCloudSync = $0 }))
                    }
                }
                .padding(.bottom, 26)
            } else {
                section("Saved on this device",
                        "Your notebook — every stroke, note and task — is stored on this device, and it works completely offline. It is not synced to iCloud in this version of Memora.")
                section("Keeping a copy",
                        "Your device's own iCloud Backup includes Memora when it is turned on (Settings › your name › iCloud › iCloud Backup). You can also export the whole notebook as a PDF, images or text at any time.")
                Button { navigator.push(.export) } label: {
                    SettingsGroup {
                        SettingsRow(icon: .share, label: "Export notebook", detail: "PDF · Text · Images", showsSeparator: false) {
                            Glyph(.chevron, size: 14).foregroundStyle(tokens.ink3)
                        }
                    }
                }
                .buttonStyle(.plain)
                .padding(.bottom, 26)
            }
        }
    }

    private func section(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).memoraHeadline().foregroundStyle(tokens.ink)
            Text(body).memoraParagraph().foregroundStyle(tokens.ink2).measure(56)
        }
        .padding(.bottom, 26)
    }
}

struct PrivacyView: View {
    @Environment(\.tokens) private var tokens
    @Environment(\.dismiss) private var dismiss
    @Environment(\.weatherStore) private var weather

    var body: some View {
        MemoraPage {
            BackRow(title: "Privacy") { dismiss() }

            ForEach(Self.sections, id: \.0) { section in
                VStack(alignment: .leading, spacing: 8) {
                    Text(section.0)
                        .memoraHeadline()
                        .foregroundStyle(tokens.ink)
                    Text(section.1)
                        .memoraParagraph()
                        .foregroundStyle(tokens.ink2)
                        .measure(56)
                }
                .padding(.bottom, 26)
            }

            // WeatherKit's attribution, wherever the reader might look for it.
            if weather.snapshot != nil, let attribution = weather.attribution {
                WeatherAttributionView(attribution: attribution)
                    .padding(.bottom, 26)
            }
        }
    }

    private static let sections: [(String, String)] = [
        ("Your handwriting stays yours",
         "The strokes you draw are stored on your device. They are the original, and they are never replaced by a reading of them."),
        ("What leaves your device",
         "When Memora has read a page, only the recognised text is sent to Memora’s service and its configured analysis processor — never the strokes, never an image of the page, and never your name or device identifiers."),
        ("What is never recorded",
         "Memora's diagnostic logs never contain note content, recognised text, titles or search terms. A note appears in a log only as a short anonymous tag."),
        ("Turning it off",
         "Switching off “Read my handwriting” stops the whole pipeline immediately. Nothing is read, nothing is sent, and the notebook works exactly as before."),
        ("Calendar and Reminders",
         "Memora only ever adds something after you tap to confirm it. If you decline the permission, the notebook is unaffected."),
        ("The weather beside the date",
         "Memora asks iOS for your approximate location — never your exact position — only while the app is open, and only to look up the temperature shown beside today's date. It is not stored and never reaches Memora's service.")
    ]
}

struct ProcessingView: View {
    @Environment(\.tokens) private var tokens
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MemoraPage {
            BackRow(title: "How your writing is handled") { dismiss() }

            VStack(alignment: .leading, spacing: 18) {
                step(1, "You write", "Strokes are saved to your device as you go, with pressure and tilt intact.")
                step(2, "The page is read", "Apple's on-device Vision framework reads the handwriting into text. This happens on your device and works offline.")
                step(3, "The text is analysed", "The recognised text — text only — is sent to Memora’s service and its configured analysis processor, which returns summaries, tasks and dates.")
                step(4, "You decide", "Anything that looks like a date or a task is offered to you. Nothing is added to your calendar or reminders unless you tap to confirm.")
            }
            .padding(.bottom, 30)

            Text("If any step fails, the step before it still stands. A failed analysis never affects a saved page.")
                .font(MemoraFont.foot)
                .foregroundStyle(tokens.ink3)
                .measure(52)
        }
    }

    private func step(_ number: Int, _ title: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(MemoraFont.caption)
                .fontWeight(.semibold)
                .foregroundStyle(tokens.blue)
                .frame(width: 26, height: 26)
                .background(Circle().fill(tokens.blueSoft))

            VStack(alignment: .leading, spacing: 4) {
                Text(title).memoraHeadline().foregroundStyle(tokens.ink)
                Text(body)
                    .font(MemoraFont.callout)
                    .foregroundStyle(tokens.ink2)
                    .measure(52)
            }
        }
    }
}

struct ExportView: View {
    @Environment(\.tokens) private var tokens
    @Environment(\.dismiss) private var dismiss
    @Environment(\.notebookStore) private var store
    @Environment(\.toastCenter) private var toast

    @State private var isExporting = false
    @State private var sharePayload: ExportSharePayload?

    private enum Format { case pdf, images, text }

    var body: some View {
        MemoraPage {
            BackRow(title: "Export notebook") { dismiss() }

            Text("Export what you've written as a PDF, plain text, or page images. PDF and image exports render your original PencilKit strokes and typed text locally on this device.")
                .memoraParagraph()
                .foregroundStyle(tokens.ink2)
                .measure(52)
                .padding(.bottom, 26)

            SettingsGroup {
                exportButton(
                    icon: .share,
                    label: "Export as PDF",
                    detail: "Paginated paper · original ink",
                    format: .pdf
                )

                exportButton(
                    icon: .text,
                    label: "Export as text",
                    detail: "Recognised and typed text",
                    format: .text
                )

                exportButton(
                    icon: .layers,
                    label: "Export as images",
                    detail: "PNG pages",
                    format: .images,
                    showsSeparator: false
                )
            }

            if isExporting {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Preparing export…")
                        .font(MemoraFont.foot)
                        .foregroundStyle(tokens.ink2)
                }
                .padding(.top, 18)
                .accessibilityElement(children: .combine)
            }
        }
        .sheet(item: $sharePayload) { payload in
            ActivityShareSheet(items: payload.urls)
        }
    }

    private func exportButton(
        icon: MemoraIcon,
        label: String,
        detail: String,
        format: Format,
        showsSeparator: Bool = true
    ) -> some View {
        Button {
            runExport(format)
        } label: {
            SettingsRow(icon: icon, label: label, detail: detail, showsSeparator: showsSeparator) {
                Glyph(.chevron, size: 14).foregroundStyle(tokens.ink4)
            }
        }
        .buttonStyle(.plain)
        .disabled(isExporting)
        .opacity(isExporting ? 0.55 : 1)
    }

    private func runExport(_ format: Format) {
        guard !isExporting else { return }
        isExporting = true
        Task {
            defer { isExporting = false }
            let documentID = await store.primaryDocumentID()
            do {
                let urls: [URL]
                switch format {
                case .pdf:
                    urls = [try await NotebookExportService.exportPDF(store: store, documentID: documentID)]
                case .images:
                    urls = try await NotebookExportService.exportImages(store: store, documentID: documentID)
                case .text:
                    urls = [try await NotebookExportService.exportText(store: store, documentID: documentID)]
                }
                sharePayload = ExportSharePayload(urls: urls)
                Haptics.shared.confirm()
            } catch {
                toast.show((error as? LocalizedError)?.errorDescription ?? "The notebook couldn't be exported.")
            }
        }
    }
}

private struct ExportSharePayload: Identifiable {
    let id = UUID()
    let urls: [URL]
}

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// The Apple Pencil gesture pickers. These mirror the system settings rather
/// than overriding them — if the gesture is off in iOS, the row says so.
struct PencilActionPicker: View {
    enum Kind { case squeeze, doubleTap }

    let kind: Kind

    @Environment(\.tokens) private var tokens
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appSettings) private var settings

    private var options: [(String, String, String)] {
        switch kind {
        case .doubleTap:
            return [
                ("swap", "Switch tools", "Back to the last tool you used"),
                ("eraser", "Switch to eraser", "And back again"),
                ("palette", "Show the tool palette", "Opens the toolbar"),
                ("none", "Nothing", "Ignore double tap")
            ]
        case .squeeze:
            return [
                ("palette", "Show the tool palette", "Opens the toolbar"),
                ("swap", "Switch tools", "Back to the last tool you used"),
                ("undo", "Undo", "Undo the last stroke"),
                ("none", "Nothing", "Ignore squeeze")
            ]
        }
    }

    private var title: String { kind == .squeeze ? "Squeeze" : "Double tap" }

    private var selection: AppSettings.PencilAction {
        kind == .squeeze ? settings.squeezeAction : settings.doubleTapAction
    }

    var body: some View {
        MemoraPage {
            BackRow(title: title) { dismiss() }

            SettingsGroup {
                ForEach(Array(options.enumerated()), id: \.element.0) { index, option in
                    Button {
                        let action = AppSettings.PencilAction(rawValue: option.0) ?? .none
                        if kind == .squeeze { settings.squeezeAction = action } else { settings.doubleTapAction = action }
                        Haptics.shared.selectionChanged()
                    } label: {
                        SettingsRow(
                            icon: nil,
                            label: option.1,
                            detail: option.2,
                            showsSeparator: index < options.count - 1
                        ) {
                            if selection.rawValue == option.0 {
                                Glyph(.check, size: 15).foregroundStyle(tokens.blue)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            Text("If you've turned this gesture off in iOS Settings, Memora respects that and does nothing.")
                .font(MemoraFont.caption)
                .foregroundStyle(tokens.ink3)
                .measure(52)
                .padding(.top, 12)
        }
    }
}

/// Shared back affordance for pushed pages.
struct BackRow: View {
    let title: String
    let action: () -> Void

    @Environment(\.tokens) private var tokens

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Button(action: action) {
                HStack(spacing: 6) {
                    Glyph(.back, size: 15)
                    Text("Back").font(MemoraFont.foot).fontWeight(.medium)
                }
                .foregroundStyle(tokens.ink2)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .glassCapsule(.g1, interactive: true)
            }
            .buttonStyle(ToolButtonStyle())
            .accessibilityLabel("Back")

            Text(title)
                .memoraTitle2()
                .foregroundStyle(tokens.ink)
        }
        .padding(.bottom, 26)
    }
}
