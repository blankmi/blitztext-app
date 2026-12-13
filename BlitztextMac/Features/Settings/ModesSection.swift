import AppKit
import SwiftUI

/// "Modi": every mode in one list, the built-in ones first, then the user's own. A row opens
/// in place to the mode's settings and shortcuts, one at a time.
struct ModesSection: View {
    @Bindable var appState: AppState
    /// `WorkflowType.rawValue` of the open row.
    @State private var expandedID: String?

    #if DEBUG
    /// Row (`WorkflowType.rawValue`) the snapshot renderer shows open; nil in normal use.
    static var debugExpandedID: String?
    #endif

    private var modes: [CustomMode] { appState.appSettings.customModes }

    /// Templates whose name is not taken yet, as on iOS.
    private var openTemplates: [CustomModeTemplate] {
        let names = Set(modes.map(\.name))
        return CustomModeTemplate.all.filter { !names.contains($0.name) }
    }

    var body: some View {
        SettingsSection(title: "Modi und K\u{00FC}rzel") {
            Text("Ein Klick auf einen Modus zeigt seine Einstellungen und Kürzel. Eigene Modi bekommen eine Anweisung für das KI-Modell, etwa eine E-Mail oder Stichpunkte. Sie stehen im Menü neben den anderen Modi und lassen sich unter „Modus je App“ wählen.")
                .font(.ui(12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(WorkflowType.builtIn) { type in
                item(type) {
                    BuiltInModeEditor(appState: appState, type: type)
                }
            }

            ForEach(modes) { mode in
                item(.custom(mode.id)) {
                    CustomModeEditor(appState: appState, modeID: mode.id) {
                        expandedID = nil
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    add(.new(name: "Neuer Modus"))
                } label: {
                    Label("Neuer Modus", systemImage: "plus")
                }
                .buttonStyle(.glassAction)

                if !openTemplates.isEmpty {
                    Menu {
                        ForEach(openTemplates) { template in
                            Button(template.name) { add(template.makeMode()) }
                        }
                    } label: {
                        Label("Aus Vorlage", systemImage: "square.on.square")
                            .font(.ui(11, .medium))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Legt eine fertige Anweisung als eigenen Modus an. Danach kannst du sie anpassen.")
                }
            }
        }
        .onAppear {
            #if DEBUG
            if let id = Self.debugExpandedID { expandedID = id }
            #endif
        }
    }

    /// The row and, when open, its editor below it, framed together.
    private func item<Editor: View>(_ type: WorkflowType, @ViewBuilder editor: () -> Editor) -> some View {
        let isExpanded = expandedID == type.rawValue
        return VStack(alignment: .leading, spacing: 12) {
            row(type, isExpanded: isExpanded)
            if isExpanded {
                editor()
            }
        }
        // The same inset open or closed, so a row does not jump when it opens.
        .padding(.horizontal, 8)
        .padding(.vertical, isExpanded ? 8 : 0)
        .background {
            if isExpanded {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(BlitztextTheme.subtleStroke, lineWidth: 1)
            }
        }
    }

    private func row(_ type: WorkflowType, isExpanded: Bool) -> some View {
        let mode = type.customModeID.flatMap { id in modes.first { $0.id == id } }
        let name = appState.displayName(for: type)
        // The working shortcut, compact (⌃⌥D) for an own one, as written for an fn chord.
        let shortcut = appState.workingCustomHotkey(for: type)
            .map { $0.displayLabel.replacingOccurrences(of: " + ", with: "") }
            ?? appState.appSettings.fnChord(for: type)?.label

        return Button {
            withAnimation(.easeOut(duration: 0.15)) {
                expandedID = isExpanded ? nil : type.rawValue
            }
        } label: {
            HStack(spacing: 10) {
                if let mode {
                    ModeIcon(icon: mode.icon, tint: mode.colorChoice.source.primary, size: 28)
                } else {
                    ModeIcon(type: type, size: 28)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                        .font(.ui(12.5, .semibold))
                        .lineLimit(1)
                    Text(mode.map(Self.summary(of:)) ?? type.subtitle)
                        .font(.ui(11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 6)
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 10.5, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.ui(10, .semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isExpanded ? "Zuklappen" : "Bearbeiten")
        .accessibilityLabel("\(name) bearbeiten")
    }

    /// The start of the instruction, so modes are easy to tell apart.
    private static func summary(of mode: CustomMode) -> String {
        guard mode.hasInstruction else { return "Ohne Anweisung: wortgenau" }
        return mode.prompt
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines)
            .first ?? ""
    }

    private func add(_ mode: CustomMode) {
        let id = appState.addCustomMode(mode)
        withAnimation(.easeOut(duration: 0.15)) {
            expandedID = id.rawValue
        }
    }
}

/// A labelled block inside an open mode.
private struct ModeField<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.ui(12))
                .foregroundStyle(.secondary)
            content
        }
    }
}

/// The settings of a built-in mode. Instructions are shown directly, not behind a disclosure.
private struct BuiltInModeEditor: View {
    @Bindable var appState: AppState
    let type: WorkflowType

    private var dampfPromptIsCustom: Bool {
        appState.dampfAblassenSettings.systemPrompt != ModePrompts.dampfAblassenDefault
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch type {
            case .textImprover:
                ModeField(title: "Schreibstil") {
                    SegmentedToggle(
                        options: TextImprovementSettings.TextTone.allCases,
                        selection: $appState.textImprovementSettings.tone,
                        label: { $0.displayName }
                    )
                }
                ModeField(title: "Kontext") {
                    TextField("z.B. \"E-Mails im Bereich Unternehmensberatung\"", text: $appState.textImprovementSettings.context)
                        .textFieldStyle(.roundedBorder)
                        .font(.ui(12))
                }
                ModeField(title: "Eigene Anweisung") {
                    PromptEditor(
                        text: $appState.textImprovementSettings.systemPrompt,
                        placeholder: "z.B. \"Schreibe prägnant und ohne Füllwörter.\"",
                        height: 64
                    )
                }
            case .dampfAblassen:
                ModeField(title: dampfPromptIsCustom ? "Anweisung (angepasst)" : "Anweisung (Standard)") {
                    PromptEditor(
                        text: $appState.dampfAblassenSettings.systemPrompt,
                        placeholder: "z.B. \"Formuliere den Text sachlich und freundlich um.\"",
                        height: 110
                    )
                    if dampfPromptIsCustom {
                        Button("Standard wiederherstellen") {
                            appState.dampfAblassenSettings.systemPrompt = ModePrompts.dampfAblassenDefault
                        }
                        .buttonStyle(SubtleButtonStyle())
                    }
                }
            case .emojiText:
                ModeField(title: "Emoji-Dichte") {
                    SegmentedToggle(
                        options: EmojiTextSettings.EmojiDensity.allCases,
                        selection: $appState.emojiTextSettings.emojiDensity,
                        label: { $0.displayName }
                    )
                }
            case .tapTalk, .localTapTalk, .custom:
                EmptyView()
            }

            ModeShortcutField(appState: appState, type: type)
        }
    }
}

/// fn chord and own shortcut of one mode, each with a visible way to remove it.
struct ModeShortcutField: View {
    @Bindable var appState: AppState
    let type: WorkflowType

    private var chord: FnChord? {
        appState.appSettings.fnChord(for: type)
    }

    private var chordBinding: Binding<FnChord?> {
        Binding(
            get: { chord },
            set: { appState.appSettings.assignFnChord($0, to: type) }
        )
    }

    var body: some View {
        ModeField(title: "Kürzel") {
            HStack(spacing: 8) {
                Text("fn-Kürzel")
                    .font(.ui(11.5))
                    .frame(width: 86, alignment: .leading)
                Picker("fn-Kürzel", selection: chordBinding) {
                    Text("Kein fn-Kürzel").tag(FnChord?.none)
                    Divider()
                    ForEach(FnChord.allCases) { option in
                        Text(entryTitle(option)).tag(Optional(option))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .help("fn-Kürzel gehen nur auf Apple-Tastaturen. Ein Kürzel, das ein anderer Modus hat, wechselt hierher.")
                if chord != nil {
                    Button {
                        appState.appSettings.assignFnChord(nil, to: type)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.ui(10.5))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(SubtleButtonStyle())
                    .help("fn-Kürzel entfernen")
                    .accessibilityLabel("fn-Kürzel entfernen")
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Text("Eigenes")
                    .font(.ui(11.5))
                    .frame(width: 86, alignment: .leading)
                HotkeyRecorderButton(appState: appState, type: type)
                Spacer(minLength: 0)
            }

            Text(note)
                .font(.ui(11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// "fn + Cmd · Emoji" when another mode holds the chord now.
    private func entryTitle(_ option: FnChord) -> String {
        guard let owner = appState.appSettings.resolvedFnChords[option], owner != type else { return option.label }
        return "\(option.label) · \(appState.displayName(for: owner))"
    }

    private var note: String {
        // Only a registered own shortcut replaces the chord; a refused one leaves fn active.
        if let chord, appState.workingCustomHotkey(for: type) != nil {
            return "Dein eigenes Kürzel ersetzt \(chord.label). Entfernst du es, startet \(chord.label) den Modus wieder."
        }
        if chord == nil && appState.workingCustomHotkey(for: type) == nil {
            return "Diesem Modus ist kein aktives Kürzel zugewiesen. Für externe Tastaturen ein eigenes Kürzel aufnehmen, z.\u{202F}B. ⌃⌥D oder F13, dort geht fn nicht."
        }
        return "Für externe Tastaturen ein eigenes Kürzel aufnehmen, z.\u{202F}B. ⌃⌥D oder F13, dort geht fn nicht. ⌃Space und ⌃⌥Space belegt macOS für die Eingabequelle."
    }
}

/// Name, symbol, colour, instruction and shortcut of one own mode. Changes are saved as you type.
private struct CustomModeEditor: View {
    @Bindable var appState: AppState
    let modeID: String
    let onDelete: () -> Void

    private var type: WorkflowType { .custom(modeID) }

    private var mode: Binding<CustomMode> {
        Binding(
            get: { appState.appSettings.customModes.first { $0.id == modeID } ?? CustomMode(id: modeID, name: "", icon: "wand.and.stars", prompt: "") },
            set: { appState.updateCustomMode($0) }
        )
    }

    private static let symbolColumns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 6)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ModeField(title: "Name") {
                TextField("z. B. Als E-Mail", text: mode.name)
                    .textFieldStyle(.roundedBorder)
                    .font(.ui(12))
            }

            ModeField(title: "Symbol") {
                LazyVGrid(columns: Self.symbolColumns, spacing: 6) {
                    ForEach(CustomMode.symbols, id: \.self) { symbol in
                        symbolButton(symbol)
                    }
                }
            }

            ModeField(title: "Farbe") {
                HStack(spacing: 10) {
                    ForEach(CustomModeColor.allCases) { color in
                        colorButton(color)
                    }
                    Text(mode.wrappedValue.colorChoice.displayName)
                        .font(.ui(11.5))
                        .foregroundStyle(.secondary)
                }
            }

            ModeField(title: "Anweisung") {
                PromptEditor(
                    text: mode.prompt,
                    placeholder: "z. B. „Formuliere den Text als kurze, freundliche Antwort an einen Kunden.“",
                    height: 96
                )
                Text("Geht mit deinem gesprochenen Text an das KI-Modell. Ohne Anweisung bleibt der Text wortgenau.")
                    .font(.ui(11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if mode.wrappedValue.hasInstruction {
                ModeField(title: "KI-Modell") {
                    Picker("", selection: mode.model) {
                        ForEach(modelOptions, id: \.self) { option in
                            Text(modelLabel(option)).tag(option)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    let note = engineNote
                    Text(note.text)
                        .font(.ui(11))
                        .foregroundStyle(note.isProblem ? BlitztextTheme.danger : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .task(id: serverIdentity) {
                    await LocalServerSettings.shared.refreshModels()
                }

                ModeField(title: "Text am Cursor") {
                    Picker("", selection: mode.seesFieldContext) {
                        Text(appState.appSettings.aiSeesFieldContext ? "Standard (Ein)" : "Standard (Aus)").tag(Bool?.none)
                        Text("Ein").tag(Bool?.some(true))
                        Text("Aus").tag(Bool?.some(false))
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Text("Ein: Die Anweisung bekommt den Text rund um den Cursor als Kontext, etwa die Mail, auf die du antwortest. Aus, wenn der Modus nur das Gesprochene verarbeiten soll. Standard folgt der Einstellung unter Modelle.")
                        .font(.ui(11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ModeShortcutField(appState: appState, type: type)

            Button(role: .destructive) {
                confirmDelete()
            } label: {
                Label("Modus löschen", systemImage: "trash")
                    .font(.ui(11.5, .medium))
                    .foregroundStyle(BlitztextTheme.danger)
            }
            .buttonStyle(SubtleButtonStyle())
        }
    }

    private func symbolButton(_ symbol: String) -> some View {
        let isSelected = mode.wrappedValue.icon == symbol
        let tint = mode.wrappedValue.colorChoice.source.primary
        return Button {
            mode.wrappedValue.icon = symbol
        } label: {
            Image(systemName: symbol)
                .font(.ui(13, .semibold))
                .foregroundStyle(isSelected ? tint : Color.secondary)
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSelected ? tint.opacity(0.16) : BlitztextTheme.inset)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isSelected ? tint : .clear, lineWidth: 1.2)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(symbol)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func colorButton(_ color: CustomModeColor) -> some View {
        let isSelected = mode.wrappedValue.colorChoice == color
        return Button {
            mode.wrappedValue.colorChoice = color
        } label: {
            Circle()
                .fill(color.source.primary)
                .frame(width: 20, height: 20)
                .overlay {
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.ui(9, .bold))
                            .foregroundStyle(BlitztextTheme.onAccent)
                    }
                }
                .padding(3)
                .overlay(Circle().strokeBorder(isSelected ? color.source.primary : .clear, lineWidth: 1.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(color.displayName)
        .accessibilityLabel(color.displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Where the instruction runs, from the mode's own choice and the route it resolves to.
    private var engineNote: (text: String, isProblem: Bool) {
        ModeAI.note(
            choice: mode.wrappedValue.model,
            route: appState.aiRoute(for: type),
            seesFieldContext: appState.seesFieldContext(type)
        )
    }

    private var serverIdentity: String {
        LocalServerSettings.shared.config.map { "\($0.kind.rawValue):\($0.port)" } ?? "none"
    }

    /// Standard, Apple Intelligence, the models of the server set up under Modelle and the
    /// provider. The saved choice always stays listed, also when the server does not answer.
    private var modelOptions: [ModeModel?] {
        var options: [ModeModel?] = [nil, .appleIntelligence]
        if LocalServerSettings.shared.config != nil {
            options += LocalServerSettings.shared.modelNames.map { ModeModel?.some(.localServer(model: $0)) }
        }
        if appState.aiProvider != nil {
            options.append(.provider)
        }
        let saved = mode.wrappedValue.model
        if let saved, !options.contains(saved) {
            options.append(saved)
        }
        return options
    }

    private func modelLabel(_ option: ModeModel?) -> String {
        let server = LocalServerSettings.shared.config
        guard let option else {
            return "Standard (\(Self.shortName(of: appState.aiRoute)))"
        }
        let label = ModeAI.pickerLabel(option, server: server, provider: appState.aiProvider)
        if case .localServer(let model) = option,
           server == nil || (LocalServerSettings.shared.models != .searching && !LocalServerSettings.shared.modelNames.contains(model)) {
            return "\(label) (nicht gefunden)"
        }
        return label
    }

    private static func shortName(of route: TextRewriter.Route) -> String {
        switch route {
        case .onDevice: return "Apple Intelligence"
        case .localServer(let server): return server.model.isEmpty ? "\(server.kind.displayName), kein Modell" : server.modelDescription
        case .provider(let config): return config.provider.displayName
        case .none: return "nicht eingerichtet"
        }
    }

    private func confirmDelete() {
        let alert = NSAlert()
        alert.messageText = "„\(WorkflowType.customName(mode.wrappedValue))“ löschen?"
        alert.informativeText = "Das eigene Kürzel wird entfernt. Apps und Websites mit diesem Modus nutzen wieder Blitztext."
        alert.addButton(withTitle: "Löschen")
        alert.addButton(withTitle: "Abbrechen")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        onDelete()
        appState.deleteCustomMode(id: modeID)
    }
}
