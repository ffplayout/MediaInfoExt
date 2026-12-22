import AppKit
import SwiftUI

struct InspectorView: View {
    @ObservedObject var model: InspectorModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            switch model.tab {
            case .details: details
            case .settings: settings
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button("Open File…", systemImage: "folder", action: model.chooseFile)
            }
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $model.tab) {
                    ForEach(InspectorModel.Tab.allCases, id: \.self) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 240)
            }
            ToolbarItem(placement: .primaryAction) {
                if let report = model.report, model.tab == .details {
                    Button("Copy JSON", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(report.json, forType: .string)
                    }
                }
            }
        }
        .onAppear {
            model.showWindow = { [openWindow] in openWindow(id: "inspector") }
        }
    }

    @ViewBuilder private var details: some View {
        if let file = model.file {
            HStack(spacing: 12) {
                Image(systemName: "film")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.lastPathComponent).font(.title2.weight(.semibold))
                    Text(file.deletingLastPathComponent().path)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer()
                if model.report != nil {
                    TextField("Filter Metadata", text: $model.query)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                }
            }
            .padding(20)
            Divider()
        }

        if model.loading {
            ProgressView("Reading media information…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let report = model.report {
            trackList(report)
        } else if let error = model.error {
            ContentUnavailableView("Unable to Read File", systemImage: "exclamationmark.triangle", description: Text(error))
        } else {
            ContentUnavailableView {
                Label("Media Details", systemImage: "waveform")
            } actions: {
                Button("Open File…", action: model.chooseFile)
            }
        }
    }

    private func trackList(_ report: MediaReport) -> some View {
        let search = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let tracks = report.tracks.compactMap { track -> MediaReport.Track? in
            let fields = search.isEmpty || track.title.localizedCaseInsensitiveContains(search)
                ? track.fields
                : track.fields.filter {
                    $0.id.localizedCaseInsensitiveContains(search) || $0.value.localizedCaseInsensitiveContains(search)
                }
            return fields.isEmpty ? nil : .init(id: track.id, title: track.title, fields: fields)
        }

        return Group {
            if tracks.isEmpty {
                ContentUnavailableView("No Results", systemImage: "magnifyingglass")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(tracks) { track in
                            Section {
                                ForEach(track.fields) { field in
                                    HStack(alignment: .firstTextBaseline, spacing: 18) {
                                        Text(field.id)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 210, alignment: .leading)
                                        Text(field.value)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 6)
                                    Divider().padding(.leading, 20)
                                }
                            } header: {
                                Text(track.title)
                                    .font(.headline)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 9)
                                    .background(.regularMaterial)
                            }
                        }
                    }
                }
            }
        }
    }

    private var settings: some View {
        Form {
            Section("Context Menu Details") {
                if MenuSettings.sharedFile == nil {
                    Label("This local build uses the default fields. To share settings, sign the app and Finder extension with the same Apple Developer team.", systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
                Group {
                    ForEach(MenuField.allCases) { field in
                        Toggle(field.title, isOn: Binding(
                            get: { model.settings.fields.contains(field) },
                            set: { model.setField(field, enabled: $0) }
                        ))
                    }
                    Button("Restore Defaults", action: model.resetFields)
                }
                .disabled(MenuSettings.sharedFile == nil)
                Text("The Finder menu shows data from the first video and audio tracks.")
                    .foregroundStyle(.secondary)
            }
            Section("Monitored Folders") {
                ForEach(MenuSettings.defaultFolders, id: \.self) { url in
                    Label(FileManager.default.displayName(atPath: url.path), systemImage: "folder")
                }
                ForEach(model.settings.folderPaths, id: \.self) { path in
                    HStack {
                        Label(path, systemImage: "folder")
                        Spacer()
                        if model.settings.folderBookmarks?[path] == nil || model.foldersNeedingAccess.contains(path) {
                            Button("Grant Access…") { model.addFolder(replacing: path) }
                        }
                        Button("Remove", systemImage: "minus.circle") { model.removeFolder(path) }
                            .labelStyle(.iconOnly)
                    }
                }
                Button("Add Folder…", systemImage: "plus") { model.addFolder() }
                    .disabled(MenuSettings.sharedFile == nil)
            }
            if let error = model.settingsError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
    }
}
