import SwiftUI
import VoxCarrelAppCore
import VoxCarrelCore

/// V7; plan 7, V3: the settings, on three tabs: General (the library folder, the folder
/// layout, copying on import, the Audible account, the Kindle's address), Lookup (the sources, the Audible stores, and what a lookup sends) and Watch
/// Folders (the folders watched for books that arrive).
struct SettingsView: View {
    /// Every tab is this wide; the window takes its height from the tab that is shown.
    static let width: CGFloat = 560
    /// How many tabs that width shows before the last are folded into a menu.
    static let tabsThatFit = 8
    /// The width that shows this many tabs: every tab is to be seen, none in a menu.
    static func width(showing tabs: Int) -> CGFloat {
        width + CGFloat(max(0, tabs - tabsThatFit)) * 72
    }
    /// The app's own tabs, before any that are added to it.
    static let ownTabs = 8

    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.settingsTab) {
            GeneralSettings()
                .tabItem {
                    Label("General", systemImage: "gearshape")
                        .accessibilityIdentifier("settings.tab.general")
                }
                .tag("general")
            SidebarSettings()
                .tabItem {
                    Label("Sidebar", systemImage: "sidebar.left")
                        .accessibilityIdentifier("settings.tab.sidebar")
                }
                .tag("sidebar")
            FieldsSettings()
                .tabItem {
                    Label("Fields", systemImage: "list.bullet.rectangle")
                        .accessibilityIdentifier("settings.tab.fields")
                }
                .tag("fields")
            CatalogueTab()
                .tabItem {
                    Label("Catalogue", systemImage: "externaldrive")
                        .accessibilityIdentifier("settings.tab.catalogue")
                }
                .tag("catalogue")
            AccountsSettings()
                .tabItem {
                    Label("Accounts", systemImage: "person.crop.circle")
                        .accessibilityIdentifier("settings.tab.accounts")
                }
                .tag("accounts")
            PatronsSettings()
                .tabItem {
                    Label("People", systemImage: "person.2")
                        .accessibilityIdentifier("settings.tab.people")
                }
                .tag("people")
            LookupSettings()
                .tabItem {
                    Label("Lookup", systemImage: "magnifyingglass")
                        .accessibilityIdentifier("settings.tab.lookup")
                }
                .tag("lookup")
            WatchFolderSettings(model: model)
                .tabItem {
                    Label("Watch Folders", systemImage: "tray.and.arrow.down")
                        .accessibilityIdentifier("settings.tab.watchFolders")
                }
                .tag("watchFolders")
            // The tabs extensions have added, after the app's own.
            ForEach(model.extensions.settingsPanes) { pane in
                pane.view(model)
                    .tabItem {
                        Label(pane.title, systemImage: pane.systemImage)
                            .accessibilityIdentifier("settings.tab.\(pane.id)")
                    }
                    .tag(pane.id)
            }
        }
        .frame(minWidth: Self.width(showing: Self.ownTabs + model.extensions.settingsPanes.count))
        // A question, a message or the preview of a change of folder layout is shown by
        // the main window: it comes in front of this one.
        .onChange(of: model.wantsToBeSeen) { _, wanted in
            if wanted { openWindow(id: "main") }
        }
        .onAppear {
            let openWindow = openWindow
            if MainWindow.open == nil { MainWindow.open = { openWindow(id: "main") } }
        }
    }
}

/// The library folder, how its folders are arranged, and whether importing copies.
private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        Form {
            Section("Library") {
                LabeledContent("Library folder") {
                    Text(model.libraryFolder?.path ?? "No folder chosen")
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(3)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("settings.libraryPath")
                }
                if let note = model.librarySyncNote {
                    Label(note, systemImage: "icloud")
                        .font(.callout)
                        .foregroundStyle(.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.librarySyncNote")
                }
                HStack {
                    Spacer()
                    Button("Reveal in Finder") {
                        model.revealLibraryFolder()
                    }
                    .disabled(model.libraryFolder == nil)
                    .accessibilityIdentifier("settings.revealLibrary")
                    Button("Choose…") {
                        Panels.chooseLibrary(for: model)
                    }
                    .accessibilityIdentifier("settings.chooseLibrary")
                }
            }
            FolderLayoutSettings(model: model)
            Section("Importing") {
                Toggle("Copy files when importing (leave originals in place)", isOn: $model.copyOnImport)
                    .accessibilityIdentifier("settings.copyOnImport")
            }
            Section("Book Details") {
                Toggle("Open books ready to edit", isOn: $model.opensBooksReadyToEdit)
                    .help("Show the form with a book’s details at once, in place of the book’s page")
                    .accessibilityIdentifier("settings.opensReadyToEdit")
            }
            Section("Searching") {
                Toggle("Find books by the words of their highlights", isOn: $model.searchFindsHighlights)
                    .accessibilityIdentifier("settings.searchFindsHighlights")
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsView.width)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Where the catalogue is kept, and its backups. A tab of its own, so that no tab is
/// taller than a small screen.
private struct CatalogueTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            CatalogueSettings(model: model)
            BackupSettings(model: model)
        }
        .formStyle(.grouped)
        .frame(width: SettingsView.width)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The lists the sidebar's Library section shows: a switch for each that can be turned off.
private struct SidebarSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                ForEach(SidebarItem.choices, id: \.self) { item in
                    Toggle(isOn: Binding(
                        get: { model.isInSidebar(item) },
                        set: { model.setInSidebar(item, $0) })
                    ) {
                        Label(model.title(of: item), systemImage: item.symbol)
                    }
                    .accessibilityIdentifier("settings.sidebar.\(String(describing: item))")
                }
            } header: {
                Text(SidebarChoiceText.heading)
            } footer: {
                Text(SidebarChoiceText.intro + " " + SidebarChoiceText.allBooksNote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsView.width)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The fields the owner defines for the books of the library: each with its kind, and
/// buttons to rename it, move it and take it away; and a row to add another.
private struct FieldsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var kind = CustomFieldKind.text
    @State private var choices = ""
    @State private var renaming: Int64?
    @State private var renamed = ""
    @State private var removing: CustomField?
    /// The choice field whose list is being edited, and the list as typed.
    @State private var editingChoices: Int64?
    @State private var choicesTyped = ""

    var body: some View {
        Form {
            Section {
                if model.customFields.isEmpty {
                    Text("No fields yet. A field is something of your own to keep for each book: a translator, where it came from, the day you finished it.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.fields.empty")
                }
                ForEach(model.customFields) { field in
                    row(field)
                }
            } header: {
                Text("Your Fields")
            } footer: {
                Text("Fields are kept in the library's catalogue and shown on each book. They are not written into the books' files.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Add a Field") {
                TextField("Name", text: $name)
                    .accessibilityIdentifier("settings.fields.name")
                Picker("Kind", selection: $kind) {
                    ForEach(AppModel.customFieldKinds, id: \.self) { Text(CustomFieldText.title(of: $0)).tag($0) }
                }
                .accessibilityIdentifier("settings.fields.kind")
                if kind == .choice {
                    TextField("Choices, separated by semicolons", text: $choices)
                        .accessibilityIdentifier("settings.fields.choices")
                }
                Button("Add Field") {
                    let made = (name, kind, AppModel.choices(fromText: choices))
                    name = ""
                    choices = ""
                    Task { await model.addCustomField(named: made.0, kind: made.1, options: made.1 == .choice ? made.2 : []) }
                }
                .disabled(!model.canAddCustomField(named: name))
                .accessibilityIdentifier("settings.fields.add")
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsView.width, height: 520)
        .confirmationDialog(
            "Remove the field “\(removing?.name ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
        ) {
            Button("Remove Field", role: .destructive) {
                if let id = removing?.id { Task { await model.deleteCustomField(id: id) } }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text("What your books hold for it goes with it. No book's file is changed.")
        }
    }

    @ViewBuilder
    private func row(_ field: CustomField) -> some View {
        HStack(spacing: 8) {
            if renaming == field.id {
                TextField("Name", text: $renamed)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { finishRenaming(field) }
                Button("Done") { finishRenaming(field) }
            } else if editingChoices == field.id {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        TextField("Choices, separated by semicolons", text: $choicesTyped)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { finishEditingChoices(field) }
                            .accessibilityIdentifier("settings.fields.choicesText")
                        Button("Done") { finishEditingChoices(field) }
                    }
                    Text("A book keeps its value when that choice is taken off the list.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(field.name)
                    Text(detail(of: field))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button { move(field, up: true) } label: { Image(systemName: "chevron.up") }
                    .help("Move up")
                    .accessibilityLabel("Move \(field.name) up")
                Button { move(field, up: false) } label: { Image(systemName: "chevron.down") }
                    .help("Move down")
                    .accessibilityLabel("Move \(field.name) down")
                if field.kind == .choice {
                    Button("Edit Choices") {
                        choicesTyped = AppModel.choicesText(of: field)
                        renaming = nil
                        editingChoices = field.id
                    }
                    .accessibilityIdentifier("settings.fields.editChoices.\(field.key)")
                }
                Button("Rename") {
                    renamed = field.name
                    editingChoices = nil
                    renaming = field.id
                }
                Button("Remove…") { removing = field }
            }
        }
        .accessibilityIdentifier("settings.fields.row.\(field.key)")
    }

    private func detail(of field: CustomField) -> String {
        guard let kind = field.kind else { return "A kind of field a newer version of VoxCarrel knows. It is kept as it is." }
        var said = CustomFieldText.title(of: kind)
        if kind == .choice, !field.options.isEmpty { said += ": " + field.options.joined(separator: ", ") }
        if field.calibreLabel != nil { said += " · from calibre" }
        return said
    }

    private func move(_ field: CustomField, up: Bool) {
        guard let id = field.id else { return }
        Task { await model.moveCustomField(id: id, up: up) }
    }

    private func finishEditingChoices(_ field: CustomField) {
        let typed = choicesTyped
        editingChoices = nil
        guard let id = field.id else { return }
        Task { await model.setChoices(AppModel.choices(fromText: typed), ofCustomField: id) }
    }

    private func finishRenaming(_ field: CustomField) {
        let name = renamed
        renaming = nil
        guard let id = field.id else { return }
        Task { await model.renameCustomField(id: id, to: name) }
    }
}

/// The accounts and addresses the app uses: Audible, Kindle and Readwise.
private struct AccountsSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            AudibleAccountSettings(model: model)
            HardcoverAccountSettings(model: model)
            KindleAddressSettings(model: model)
            ReadwiseSettings(model: model)
            MetronSettings(model: model)
        }
        .formStyle(.grouped)
        .frame(width: SettingsView.width)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Where the catalogue is kept: with the books, or on this Mac apart from them.
private struct CatalogueSettings: View {
    let model: AppModel
    @State private var isConfirming = false

    var body: some View {
        Section(CatalogueText.heading) {
            Text(model.catalogueStatusText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.catalogue.status")
            HStack {
                Spacer()
                Button(model.catalogueIsOnMac ? CatalogueText.moveBackTitle : CatalogueText.moveTitle) {
                    isConfirming = true
                }
                .disabled(!model.canMoveCatalogue)
                .accessibilityIdentifier("settings.catalogue.move")
            }
        }
        .confirmationDialog(
            model.catalogueIsOnMac ? CatalogueText.confirmBack : CatalogueText.confirmMove, isPresented: $isConfirming
        ) {
            Button(CatalogueText.moveButton) {
                let toMac = !model.catalogueIsOnMac
                Task { await model.moveCatalogue(toMac: toMac) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.catalogueIsOnMac ? CatalogueText.confirmBackMessage : CatalogueText.confirmMoveMessage)
        }
    }
}

/// Backups of the catalogue: when the last was made, making one now, and restoring one.
private struct BackupSettings: View {
    @Bindable var model: AppModel
    /// The backup chosen to restore, in the list.
    @State private var picked: BackupLine.ID?
    @State private var isConfirming = false

    var body: some View {
        Section(BackupText.heading) {
            Text(BackupText.intro)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(model.backupStatusText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.backups.status")
            HStack {
                Spacer()
                Button(BackupText.showTitle) { model.revealBackups() }
                    .disabled(!model.keepsBackups)
                Button(BackupText.restoreTitle) {
                    model.isChoosingBackup = true
                }
                .disabled(!model.canRestoreBackup)
                .accessibilityIdentifier("settings.backups.restore")
                Button(BackupText.backUpNowTitle) {
                    Task { await model.backUpNow() }
                }
                .disabled(!model.canBackUp)
                .accessibilityIdentifier("settings.backups.now")
            }
        }
        .sheet(isPresented: $model.isChoosingBackup) {
            VStack(alignment: .leading, spacing: 12) {
                Text(BackupText.confirmTitle)
                    .font(.headline)
                List(model.backups, selection: $picked) { line in
                    Text(line.text)
                        .lineLimit(1)
                }
                .listStyle(.inset)
                .frame(height: 220)
                .accessibilityIdentifier("settings.backups.list")
                Text(BackupText.confirmMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Cancel") { model.isChoosingBackup = false }
                        .keyboardShortcut(.cancelAction)
                    Button(BackupText.confirmButton) {
                        model.isChoosingBackup = false
                        isConfirming = true
                    }
                    .disabled(picked == nil)
                    .accessibilityIdentifier("settings.backups.choose")
                }
            }
            .padding(20)
            .frame(width: 520)
            .onAppear { picked = picked ?? model.backups.first?.id }
        }
        .confirmationDialog(BackupText.confirmTitle, isPresented: $isConfirming) {
            Button(BackupText.confirmButton, role: .destructive) {
                guard let picked else { return }
                Task { await model.restoreBackup(picked) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(BackupText.confirmMessage)
        }
    }
}

/// The Hardcover account: connecting one while none is; which is connected, and
/// disconnecting it, while one is. In a build made without an app ID for Hardcover, a
/// field for the owner's own.
private struct HardcoverAccountSettings: View {
    @Bindable var model: AppModel

    var body: some View {
        Section(HardcoverText.sectionTitle) {
            if let summary = model.hardcoverSummary {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(summary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("settings.hardcover.summary")
                    Button(HardcoverText.disconnectTitle) {
                        Task { await model.disconnectHardcover() }
                    }
                    .accessibilityIdentifier("settings.hardcover.disconnect")
                }
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.hardcoverReadLines, id: \.self) { line in
                            Text(line)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("settings.hardcover.read")
                    Button(HardcoverText.readNowTitle) {
                        Task { await model.readHardcover() }
                    }
                    .disabled(!model.canReadHardcover)
                    .accessibilityIdentifier("settings.hardcover.readNow")
                }
                Picker(HardcoverSyncText.scopeTitle, selection: $model.hardcoverScope) {
                    ForEach(HardcoverScope.allCases) { scope in
                        Text(scope.title).tag(scope)
                    }
                }
                .accessibilityIdentifier("settings.hardcover.scope")
                if model.hardcoverScope == .all {
                    Text(HardcoverSyncText.allNote)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Toggle(HardcoverSyncText.privateTitle, isOn: $model.hardcoverAddsPrivately)
                    .accessibilityIdentifier("settings.hardcover.private")
                Text(HardcoverText.seriesNote)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.hardcover.series")
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(model.hardcoverIsConnecting ? HardcoverText.waiting : HardcoverText.explanation)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("settings.hardcover.explanation")
                    if model.hardcoverIsConnecting {
                        Button(HardcoverText.cancelTitle) { model.cancelHardcoverConnect() }
                            .accessibilityIdentifier("settings.hardcover.cancel")
                    } else {
                        Button(HardcoverText.connectTitle) {
                            Task { await model.connectHardcover() }
                        }
                        .disabled(!model.canConnectHardcover)
                        .accessibilityIdentifier("settings.hardcover.connect")
                    }
                }
                if model.hardcoverNeedsAppId {
                    TextField(HardcoverText.appIdTitle, text: $model.hardcoverEnteredAppId, prompt: Text(HardcoverText.appIdPrompt))
                        .disabled(model.hardcoverIsConnecting)
                        .accessibilityIdentifier("settings.hardcover.appId")
                    Text(HardcoverText.appIdHelp)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            if let problem = model.hardcoverProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.hardcover.problem")
            }
        }
    }
}

/// The Audible account: linking one while none is linked; which is linked, and
/// unlinking it, while one is. The sheet and the question are the library window's.
private struct AudibleAccountSettings: View {
    let model: AppModel

    var body: some View {
        Section("Audible Account") {
            if let summary = model.audibleAccountSummary {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(summary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("settings.audible.summary")
                    Button("Unlink…") {
                        model.unlinkAudible()
                    }
                    .disabled(!model.canUnlinkAudible)
                    .accessibilityIdentifier("settings.audible.unlink")
                }
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.lastReadLines(), id: \.self) { line in
                            Text(line)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        if let health = model.accountHealth {
                            ForEach(health) { line in
                                Label(line.text, systemImage: line.isWorking ? "checkmark.circle" : "exclamationmark.triangle")
                                    .font(.callout)
                                    .foregroundStyle(line.isWorking ? Color.secondary : Color.warning)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("settings.audible.health.\(line.id)")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("settings.audible.lastRead")
                    Button(model.checkConnectionTitle) {
                        Task { await model.checkConnection() }
                    }
                    .disabled(!model.canCheckConnection)
                    .accessibilityIdentifier("settings.audible.check")
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(model.audibleSettingsText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("settings.audible.explanation")
                    Button("Link Account…") {
                        model.beginAudibleLink()
                    }
                    .disabled(!model.canBeginAudibleLink)
                    .accessibilityIdentifier("settings.audible.link")
                }
            }
        }
    }
}

/// The Kindle's email address, for Send to Kindle when Amazon's app is not installed.
/// What is typed is kept as it is typed; the model says when it is not an address.
private struct KindleAddressSettings: View {
    let model: AppModel

    var body: some View {
        @Bindable var model = model

        Section("Kindle") {
            LabeledContent(KindleText.addressTitle) {
                TextField(KindleText.addressTitle, text: $model.kindleAddress)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .accessibilityLabel(KindleText.addressTitle)
                    .accessibilityIdentifier("settings.kindle.address")
            }
            if let problem = model.kindleAddressProblem {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.kindle.addressProblem")
            }
            Text(KindleText.addressHelp)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.kindle.addressHelp")
        }
    }
}

/// The Metron token, for looking comics up: a field to paste it into while none is
/// saved; that one is saved, and the button that removes it, while one is. A saved
/// token is never shown.
private struct MetronSettings: View {
    let model: AppModel

    var body: some View {
        @Bindable var model = model

        Section("Metron") {
            if model.hasMetronToken {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(model.metronSavedText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("settings.metron.saved")
                    Button("Remove") {
                        model.removeMetronToken()
                    }
                    .disabled(!model.canRemoveMetronToken)
                    .accessibilityIdentifier("settings.metron.remove")
                }
            } else {
                Text(model.metronSettingsText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.metron.explanation")
                HStack(spacing: 12) {
                    SecureField("API token", text: $model.metronTokenDraft)
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .onSubmit { model.saveMetronToken() }
                        .accessibilityLabel("Metron API token")
                        .accessibilityIdentifier("settings.metron.token")
                    Button("Save") {
                        model.saveMetronToken()
                    }
                    .disabled(!model.canSaveMetronToken)
                    .accessibilityIdentifier("settings.metron.save")
                }
            }
        }
    }
}

/// The account at Readwise: signing in, or pasting a token in its place, while there is
/// none; what can be brought in, and disconnecting, while there is. A saved token is never shown.
private struct ReadwiseSettings: View {
    let model: AppModel
    /// Whether the field for a token is shown: signing in is offered first.
    @State private var usesToken = false

    var body: some View {
        Section(ReadwiseText.sectionTitle) {
            if model.isReadwiseConnected {
                connected
            } else if model.readwiseIsConnecting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(ReadwiseText.waiting)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(ReadwiseText.cancelTitle) { model.cancelReadwiseConnect() }
                        .accessibilityIdentifier("settings.readwise.cancel")
                }
            } else {
                signIn
            }
            if let problem = model.readwiseProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.readwise.problem")
            }
        }
    }

    @ViewBuilder private var connected: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(model.isSignedInToReadwise ? ReadwiseText.connected : ReadwiseText.connectedByToken)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("settings.readwise.saved")
            Button(ReadwiseText.disconnectTitle) {
                usesToken = false
                Task { await model.disconnectReadwise() }
            }
            .disabled(!model.canDisconnectReadwise)
            .accessibilityIdentifier("settings.readwise.remove")
        }
        row(
            ReadwiseText.highlightsTitle, model.readwiseHighlightsLine, button: ReadwiseText.importTitle, id: "highlights",
            isOn: model.canImportHighlights
        ) { model.beginHighlightsImport() }
        row(
            ReadwiseText.booksTitle, model.readwiseBooksLine, button: ReadwiseText.bringInTitle, id: "books",
            isOn: model.canBringInReadwiseBooks
        ) { model.beginReadwiseBooks() }
    }

    /// Something that can be brought in, with when it last was. Its sheet is the library window's.
    private func row(
        _ title: String, _ line: String, button: String, id: String, isOn: Bool, action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(line).font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(button) {
                action()
                MainWindow.show()
            }
            .disabled(!isOn)
            .accessibilityLabel("\(button) \(title)")
            .accessibilityIdentifier("settings.readwise.\(id)")
        }
    }

    @ViewBuilder private var signIn: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(ReadwiseText.intro)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(ReadwiseText.signInTitle) { Task { await model.connectReadwise() } }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canConnectReadwise)
                .accessibilityIdentifier("settings.readwise.connect")
        }
        Text(model.readwiseExplanation)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("settings.readwise.signInExplanation")
        if usesToken {
            token
        } else {
            Button(ReadwiseText.useTokenTitle) { usesToken = true }
                .buttonStyle(.link)
                .accessibilityIdentifier("settings.readwise.useToken")
        }
    }

    @ViewBuilder private var token: some View {
        @Bindable var model = model
        Text(model.readwiseSettingsText)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("settings.readwise.explanation")
        HStack(spacing: 12) {
            SecureField("Access token", text: $model.readwiseTokenDraft)
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .onSubmit { model.saveReadwiseToken() }
                .accessibilityLabel("Readwise access token")
                .accessibilityIdentifier("settings.readwise.token")
            Button("Save") {
                model.saveReadwiseToken()
            }
            .disabled(!model.canSaveReadwiseToken)
            .accessibilityIdentifier("settings.readwise.save")
        }
        if model.offersReadwiseTokenOnThisMac {
            Button(model.useReadwiseTokenTitle) {
                model.useReadwiseTokenOnThisMac()
            }
            .accessibilityIdentifier("settings.readwise.useExisting")
        }
    }
}

/// Plan 7, V3: the lookup sources, each with its switch; under Audible, its stores; and
/// at the foot what a lookup sends. The tab has a height of its own and scrolls within
/// it, so that the window is no taller on a small screen.
private struct LookupSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Sources") {
                ForEach(model.lookupSourceRows) { row in
                    VStack(alignment: .leading, spacing: 8) {
                        SourceRow(row: row)
                        if row.source == .audible {
                            AudibleStores()
                        }
                    }
                }
            }
            Section("Series") {
                Toggle(isOn: Binding(get: { model.asksWikidataForSeries }, set: { model.asksWikidataForSeries = $0 })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Wikidata")
                        Text("Asked what books a series holds, and in what order, when you check a series. It is sent the series' name, or a book's title, and nothing else. Wikidata is open data, and is asked when Audible has no list or is off.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityIdentifier("settings.lookup.wikidata")
            }
            Section {
                Text(model.lookupPrivacyText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("settings.lookupPrivacy")
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsView.width, height: 700)
    }
}

/// One source: its name and what it is good for, its switch, and under them anything
/// there is to warn about.
private struct SourceRow: View {
    @Environment(AppModel.self) private var model
    let row: LookupSourceRow

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                    Text(row.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Its name is the switch's label for VoiceOver; it is written beside it.
                .accessibilityHidden(true)
                Toggle(row.title, isOn: isOn)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .accessibilityHint(row.detail)
                    .accessibilityIdentifier("settings.source.\(row.source.rawValue)")
            }
            if let note = row.note {
                Label(note, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.source.\(row.source.rawValue).note")
            }
        }
    }

    private var isOn: Binding<Bool> {
        let model = model
        let source = row.source
        return Binding(
            get: { row.isOn },
            set: { model.setLookupSource(source, on: $0) })
    }
}

/// Under Audible: which store is the user's own, and which others a lookup searches.
/// The user's own is always searched. The list cannot be changed while Audible is off.
private struct AudibleStores: View {
    private static let columns = [GridItem(.adaptive(minimum: 180), spacing: 12, alignment: .leading)]

    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        VStack(alignment: .leading, spacing: 8) {
            // Not only a lookup's: it is also where a book marked as on Audible is taken
            // to be, so it can be chosen while Audible is off as a source.
            HStack(spacing: 8) {
                Text("Your store")
                Picker("Your Audible store", selection: $model.audibleStore) {
                    ForEach(AppModel.audibleStoreChoices) { choice in
                        Text(choice.title).tag(choice.store)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Your Audible store")
                .accessibilityIdentifier("settings.ownAudibleStore")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Stores to search")
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 6) {
                    ForEach(model.audibleStoreRows) { row in
                        StoreTick(row: row)
                    }
                }
            }
            .disabled(!model.audibleStoresAreEnabled)
        }
        .font(.callout)
        .padding(.leading, 16)
    }
}

/// One store's tick. The user's own store says so, and its tick cannot be taken off.
private struct StoreTick: View {
    @Environment(AppModel.self) private var model
    let row: AudibleStoreRow

    var body: some View {
        Toggle(isOn: isOn) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(row.title)
                    .lineLimit(1)
                if row.isOwn {
                    Text("your store")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .toggleStyle(.checkbox)
        .disabled(!row.isEnabled)
        .accessibilityIdentifier("settings.audibleStore.\(row.store.rawValue)")
    }

    private var isOn: Binding<Bool> {
        let model = model
        let store = row.store
        return Binding(
            get: { row.isOn },
            set: { model.setAudibleStore(store, searched: $0) })
    }
}

/// The folders watched for books that arrive, each with its settings; under them, adding
/// one. The tab has a height of its own and scrolls within it. Nothing can be changed
/// while no library is open: the folders belong to the library.
///
/// The model is handed down, not read from the environment: a row of the list may be
/// drawn once more after the list it was in has gone.
private struct WatchFolderSettings: View {
    let model: AppModel

    var body: some View {
        Form {
            Section {
                ForEach(model.watchFolderRows) { row in
                    WatchFolderRowView(model: model, row: row)
                }
                HStack {
                    Spacer()
                    Button("Add Folder…") {
                        Panels.addWatchFolder(for: model)
                    }
                    .accessibilityIdentifier("settings.watchFolders.add")
                }
            } header: {
                Text("Watch Folders")
            } footer: {
                Text(
                    "VoxCarrel watches these folders while it is open. Books that arrive are listed in the Inbox; "
                        + "nothing is moved until you review them."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("settings.watchFolders.caption")
            }
        }
        .formStyle(.grouped)
        .disabled(!model.isLibraryOpen)
        .frame(width: SettingsView.width, height: 460)
    }
}

/// One watch folder: where it is and its switch; whether its books are moved or copied,
/// whether PDFs count, and its buttons; and under them why it is not being watched.
///
/// Each control shows what the row says and asks the model for the change: the row
/// changes when the library has saved it.
private struct WatchFolderRowView: View {
    let model: AppModel
    let row: WatchFolderRow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Text(row.path)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(row.path)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("settings.watchFolder.\(row.id).path")
                Toggle("Watch \(row.path)", isOn: isEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .accessibilityIdentifier("settings.watchFolder.\(row.id).enabled")
            }
            HStack(spacing: 12) {
                Picker("When reviewed", selection: mode) {
                    Text("Move").tag(WatchFolderMode.move)
                    Text("Copy").tag(WatchFolderMode.copy)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Whether a book reviewed from this folder is moved into the library or copied")
                .accessibilityLabel("Move or copy books from \(row.path)")
                .accessibilityIdentifier("settings.watchFolder.\(row.id).mode")
                Toggle("Include PDFs", isOn: includesPDFs)
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("settings.watchFolder.\(row.id).includesPDFs")
                Spacer(minLength: 0)
                Button("Scan Existing Files") {
                    Task { await model.scanExisting(inWatchFolder: row.id) }
                }
                .help("List the books that were in this folder when it was added")
                .accessibilityIdentifier("settings.watchFolder.\(row.id).scanExisting")
                Button("Remove") {
                    Task { await model.removeWatchFolder(row.id) }
                }
                .help("Stop watching this folder. Its files are left as they are.")
                .accessibilityIdentifier("settings.watchFolder.\(row.id).remove")
            }
            .font(.callout)
            .controlSize(.small)
            if let note = row.note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.watchFolder.\(row.id).note")
            }
        }
    }

    private var isEnabled: Binding<Bool> {
        let model = model
        let id = row.id
        return Binding(
            get: { row.isEnabled },
            set: { enabled in
                Task { await model.setWatchFolder(id, enabled: enabled) }
            })
    }

    private var includesPDFs: Binding<Bool> {
        let model = model
        let id = row.id
        return Binding(
            get: { row.includesPDFs },
            set: { included in
                Task { await model.setWatchFolder(id, includesPDFs: included) }
            })
    }

    private var mode: Binding<WatchFolderMode> {
        let model = model
        let id = row.id
        return Binding(
            get: { row.mode },
            set: { mode in
                Task { await model.setWatchFolder(id, mode: mode) }
            })
    }
}
