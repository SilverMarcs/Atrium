import SwiftUI

/// A chat area tab's own toolbar items: a file's or diff's actions, a
/// page's address, Safari-like, with reload inside it and the page's size
/// after it, or which simulator shows and how big. Another chat has none:
/// the + starts a side chat, and the chat's subagent menu stays at the
/// trailing edge.
struct StageToolbar: ToolbarContent {
    let tab: StageTab
    @Environment(AppModel.self) private var app

    var body: some ToolbarContent {
        if case .editor(let editor) = tab {
            switch editor.content {
            case .file(let url): fileItems(url, in: editor)
            case .diff(let reference): diffItems(reference, in: editor)
            }
        } else if case .browser(let browser) = tab {
            // Among the chat area's own items, centered between equal
            // spacers: as the principal item, it's centered in the window,
            // and left out when the chat area is narrow. The toolbar gives it
            // its ideal width, so that's what fits a narrow chat area.
            ToolbarSpacer(.flexible)
            ToolbarItem {
                StageAddressBar(browser: browser)
                    .frame(idealWidth: 312)
            }
            // The page's size right after the field, in glass of its own.
            ToolbarSpacer(.fixed)
            ToolbarItem {
                Menu {
                    BrowserSizeOptions(browser: browser)
                } label: {
                    Label("Page Size", systemImage: browser.viewport?.device?.symbol ?? "iphone")
                }
                .menuIndicator(.hidden)
                .help("Page Size")
            }
            ToolbarSpacer(.flexible)
        } else if case .simulator(let simulator) = tab {
            // Which simulator, centered in the title's place as a page's
            // address is.
            ToolbarSpacer(.flexible)
            ToolbarItem {
                SimulatorToolbarPicker(tab: simulator)
                    .frame(idealWidth: 312)
            }
            ToolbarSpacer(.flexible)
            // How big it shows, at the trailing edge as a file's Save is.
            ToolbarItemGroup {
                Button("Zoom Out", systemImage: "minus.magnifyingglass", action: simulator.zoomOut)
                    .help("Zoom Out")
                Toggle("Zoom to Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass", isOn: Binding {
                    simulator.zoom == .fit
                } set: { _ in
                    simulator.zoom(.fit)
                })
                .help("Zoom to Fit")
                Toggle("Actual Size", systemImage: "1.magnifyingglass", isOn: Binding {
                    simulator.zoom == .scale(1)
                } set: { _ in
                    simulator.zoom(.scale(1))
                })
                .help("Actual Size")
                Button("Zoom In", systemImage: "plus.magnifyingglass", action: simulator.zoomIn)
                    .help("Zoom In")
            }
        }
    }

    @ToolbarContentBuilder
    private func fileItems(_ url: URL, in editor: EditorTab) -> some ToolbarContent {
        let project = editor.project
        // Where the file is, then on its own, saving it.
        ToolbarItemGroup {
            if ["md", "markdown"].contains(url.pathExtension.lowercased()) {
                Toggle("Preview", systemImage: "doc.richtext", isOn: Binding {
                    editor.showsMarkdownPreview
                } set: {
                    editor.showsMarkdownPreview = $0
                })
                .help(editor.showsMarkdownPreview ? "Show Editor" : "Show Preview")
            }
            Button("Show in File Tree", systemImage: "folder") {
                project.reveal(url)
                app.showInspector(.files, in: project)
            }
            .keyboardShortcut("j", modifiers: [.command, .shift])
            .help("Show in File Tree")
            // Only this Mac's files have a default app to open them here, and can be saved.
            if project.isLocal {
                Button("Open in Default App", systemImage: "macwindow") { NSWorkspace.shared.open(url) }
                    .help("Open in Default App")
            }
        }
        if project.isLocal {
            ToolbarSpacer(.fixed)
            // There while the file is clean too, so the first edit doesn't
            // add an item to the toolbar.
            ToolbarItem {
                Button("Save", systemImage: "square.and.arrow.down", action: editor.save)
                    .disabled(!editor.isDirty)
                    .help("Save")
            }
        }
    }

    @ToolbarContentBuilder
    private func diffItems(_ reference: GitDiffReference, in editor: EditorTab) -> some ToolbarContent {
        ToolbarItemGroup {
            if !reference.fileURL.isPreviewableImage {
                let layout = editor.shownDiffLayout
                Toggle("Side by Side", systemImage: "rectangle.split.2x1", isOn: Binding {
                    layout == .sideBySide
                } set: {
                    editor.diffLayout = $0 ? .sideBySide : .unified
                })
                .help(layout == .sideBySide ? "Show Unified Diff" : "Show Side by Side")
            }
            Button("Open File", systemImage: "arrow.up.forward.square") {
                editor.openFile(reference.fileURL, scrollToLine: editor.scrollAnchor.currentNewFileLine())
            }
            .help("Open File")
        }
    }
}

/// The shown page's address in the toolbar.
private struct StageAddressBar: View {
    let browser: AgentBrowser
    @Environment(AppModel.self) private var app

    var body: some View {
        let focus = app.chatStage?.addressFocus
        BrowserAddressBar(browser: browser, focusTrigger: focus?.tab == ObjectIdentifier(browser) ? focus?.count ?? 0 : 0)
    }
}
