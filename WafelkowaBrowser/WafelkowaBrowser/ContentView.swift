import SwiftUI
import WebKit
import Combine

private let accent = Color(red: 0.05, green: 0.52, blue: 0.55)

// MARK: - Wyszukiwarki

enum SearchEngine: String, CaseIterable, Identifiable {
    case google = "Google"
    case duckDuckGo = "DuckDuckGo"
    case brave = "Brave"

    var id: String { rawValue }

    func searchURL(for query: String) -> URL? {
        let base: String
        switch self {
        case .google: base = "https://www.google.com/search"
        case .duckDuckGo: base = "https://duckduckgo.com/"
        case .brave: base = "https://search.brave.com/search"
        }
        var components = URLComponents(string: base)
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        return components?.url
    }

    func resolve(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()

        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return URL(string: text)
        }
        if !text.contains(" ") {
            if lower.hasPrefix("localhost") || lower.hasPrefix("127.0.0.1") {
                return URL(string: "http://" + text)
            }
            if text.contains(".") {
                return URL(string: "https://" + text)
            }
        }
        return searchURL(for: text)
    }
}

// MARK: - Karta

@MainActor
final class BrowserTab: NSObject, ObservableObject, Identifiable {
    let id = UUID()
    let webView: WKWebView

    @Published var title = ""
    @Published var url: URL?
    @Published var isLoading = false
    @Published var progress = 0.0
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var error: String?
    @Published var notice: String?

    var openTab: ((WKWebViewConfiguration) -> WKWebView)?
    var close: (() -> Void)?

    init(configuration: WKWebViewConfiguration? = nil) {
        let config = configuration ?? WKWebViewConfiguration()
        if configuration == nil {
            config.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
            config.preferences.isElementFullscreenEnabled = true
            if #available(macOS 15.4, *) {
                config.webExtensionController = Extensions.shared.controller
            }
        }
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()

        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.navigationDelegate = self
        webView.uiDelegate = self

        webView.publisher(for: \.title).map { $0 ?? "" }.assign(to: &$title)
        webView.publisher(for: \.url).assign(to: &$url)
        webView.publisher(for: \.isLoading).assign(to: &$isLoading)
        webView.publisher(for: \.estimatedProgress).assign(to: &$progress)
        webView.publisher(for: \.canGoBack).assign(to: &$canGoBack)
        webView.publisher(for: \.canGoForward).assign(to: &$canGoForward)
    }

    var displayTitle: String {
        if !title.isEmpty { return title }
        return url?.host ?? "Nowa karta"
    }

    func load(_ input: String, engine: SearchEngine) {
        guard let target = engine.resolve(input) else { return }
        error = nil
        webView.load(URLRequest(url: target))
        webView.window?.makeFirstResponder(webView)
    }

    private func show(_ failure: Error) {
        let e = failure as NSError
        if e.code == NSURLErrorCancelled || (e.domain == "WebKitErrorDomain" && e.code == 102) { return }
        error = e.localizedDescription
    }
}

extension BrowserTab: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        error = nil
        notice = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        show(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        show(error)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.shouldPerformDownload { return .download }
        if let url = action.request.url, ["mailto", "tel", "facetime"].contains(url.scheme ?? "") {
            NSWorkspace.shared.open(url)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        response.canShowMIMEType ? .allow : .download
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        var target = folder.appendingPathComponent(suggestedFilename)
        if FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(UUID().uuidString.prefix(6))-\(suggestedFilename)")
        }
        notice = "Pobieranie: \(target.lastPathComponent)"
        return target
    }

    func downloadDidFinish(_ download: WKDownload) {
        notice = "Pobrano do folderu Pobrane"
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        notice = "Nie udało się pobrać: \(error.localizedDescription)"
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        openTab?(configuration)
    }

    func webViewDidClose(_ webView: WKWebView) {
        close?()
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        let alert = NSAlert()
        alert.messageText = message
        alert.runModal()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Anuluj")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return panel.runModal() == .OK ? panel.urls : nil
    }
}

// MARK: - Model przeglądarki

@MainActor
final class Browser: ObservableObject {
    @Published var tabs: [BrowserTab] = []
    @Published var selectedID = UUID()
    let focusAddress = PassthroughSubject<Void, Never>()

    var current: BrowserTab? { tabs.first { $0.id == selectedID } }

    init() { newTab() }

    @discardableResult
    func newTab(configuration: WKWebViewConfiguration? = nil) -> BrowserTab {
        let tab = BrowserTab(configuration: configuration)
        tab.openTab = { [weak self] config in
            self?.newTab(configuration: config).webView ?? WKWebView(frame: .zero, configuration: config)
        }
        tab.close = { [weak self, weak tab] in
            if let tab { self?.close(tab) }
        }
        tabs.append(tab)
        selectedID = tab.id
        return tab
    }

    func close(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tab.webView.stopLoading()
        tab.webView.loadHTMLString("", baseURL: nil) // zatrzymuje dźwięk i wideo
        tabs.remove(at: index)
        if tabs.isEmpty {
            newTab()
        } else if selectedID == tab.id {
            selectedID = tabs[min(index, tabs.count - 1)].id
        }
    }
}

// MARK: - Widoki

struct ContentView: View {
    @StateObject private var browser = Browser()

    var body: some View {
        VStack(spacing: 0) {
            UpdateBanner()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(browser.tabs) { tab in
                        TabChip(tab: tab, browser: browser)
                            .transition(.scale.combined(with: .opacity))
                    }
                    Button { openEmptyTab() } label: {
                        Image(systemName: "plus").frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .help("Nowa karta (⌘T)")
                }
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .animation(.spring(response: 0.35, dampingFraction: 0.8), value: browser.tabs.map(\.id))
                .animation(.easeInOut(duration: 0.2), value: browser.selectedID)
            }

            if let tab = browser.current {
                Page(tab: tab, browser: browser)
                    .id(tab.id)
            }
        }
        .frame(minWidth: 800, minHeight: 520)
        .tint(accent)
        .background(shortcuts)
        .task {
            if #available(macOS 15.4, *) { await Extensions.shared.loadSaved() }
        }
    }

    private func openEmptyTab() {
        browser.newTab()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { browser.focusAddress.send() }
    }

    private var shortcuts: some View {
        Group {
            Button("") { openEmptyTab() }.keyboardShortcut("t")
            Button("") { if let t = browser.current { browser.close(t) } }.keyboardShortcut("w")
            Button("") { browser.focusAddress.send() }.keyboardShortcut("l")
            Button("") { browser.current?.webView.reload() }.keyboardShortcut("r")
            Button("") { browser.current?.webView.goBack() }.keyboardShortcut("[")
            Button("") { browser.current?.webView.goForward() }.keyboardShortcut("]")
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}

struct TabChip: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject var browser: Browser

    private var selected: Bool { browser.selectedID == tab.id }

    var body: some View {
        HStack(spacing: 6) {
            Button { browser.selectedID = tab.id } label: {
                Text(tab.displayTitle)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            Button { browser.close(tab) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
            .help("Zamknij kartę (⌘W)")
        }
        .buttonStyle(.plain)
        .font(.callout)
        .padding(.horizontal, 10)
        .frame(width: 180, height: 28)
        .background(selected ? accent.opacity(0.18) : Color.primary.opacity(0.05),
                    in: RoundedRectangle(cornerRadius: 8))
        .modifier(HoverZoom())
    }
}

struct Page: View {
    @ObservedObject var tab: BrowserTab
    let browser: Browser

    @AppStorage("searchEngine") private var engine: SearchEngine = .google
    @State private var address = ""
    @AppStorage("favorites") private var saved = "[]"
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            ProgressView(value: tab.progress)
                .progressViewStyle(.linear)
                .frame(height: 3)
                .opacity(tab.isLoading ? 1 : 0)

            ZStack {
                WebContainer(webView: tab.webView)
                if let error = tab.error {
                    message("wifi.exclamationmark", "Nie udało się otworzyć strony", error)
                } else if tab.url == nil && !tab.isLoading {
                    StartPage { tab.load($0, engine: engine) }
                }
            }

            if let notice = tab.notice {
                Text(notice).font(.caption).padding(6)
            }
        }
        .onReceive(tab.$url) { url in
            if !focused { address = url?.absoluteString ?? "" }
        }
        .onReceive(browser.focusAddress) { focused = true }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            icon("chevron.left", "Wstecz") { tab.webView.goBack() }
                .disabled(!tab.canGoBack)
            icon("chevron.right", "Dalej") { tab.webView.goForward() }
                .disabled(!tab.canGoForward)
            icon(tab.isLoading ? "xmark" : "arrow.clockwise", tab.isLoading ? "Zatrzymaj" : "Odśwież") {
                if tab.isLoading { tab.webView.stopLoading() } else { tab.webView.reload() }
            }

            HStack(spacing: 8) {
                Image(systemName: tab.url?.scheme == "https" ? "lock.fill" : "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Szukaj lub wpisz adres", text: $address)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit {
                        focused = false
                        tab.load(address, engine: engine)
                    }
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .overlay(Capsule().stroke(focused ? accent : .clear, lineWidth: 2))

            icon("star", "Dodaj do ulubionych") {
                guard let url = tab.url?.absoluteString, url.hasPrefix("http") else { return }
                var list = Favorite.decode(saved)
                if !list.contains(where: { $0.url == url }) {
                    list.append(Favorite(name: tab.displayTitle, url: url))
                    saved = Favorite.encode(list)
                }
            }

            if #available(macOS 15.4, *) {
                icon("puzzlepiece.extension", "Wczytaj rozszerzenie") { Extensions.shared.choose() }
            }

            Picker("Wyszukiwarka", selection: $engine) {
                ForEach(SearchEngine.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .frame(width: 120)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func icon(_ name: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private func message(_ symbol: String, _ title: String, _ detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 42)).foregroundStyle(accent)
            Text(title).font(.title2.weight(.semibold))
            Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct WebContainer: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

// MARK: - Ulubione i strona startowa

struct Favorite: Codable, Identifiable {
    var name: String
    var url: String
    var id: String { url }

    static func decode(_ text: String) -> [Favorite] {
        (try? JSONDecoder().decode([Favorite].self, from: Data(text.utf8))) ?? []
    }
    static func encode(_ list: [Favorite]) -> String {
        guard let data = try? JSONEncoder().encode(list) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}

struct WaffleLogo: View {
    private let dough = Color(red: 0.93, green: 0.68, blue: 0.28)
    private let hole = Color(red: 0.72, green: 0.46, blue: 0.14)

    var body: some View {
        VStack(spacing: 7) {
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: 7) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 5).fill(hole).frame(width: 22, height: 22)
                    }
                }
            }
        }
        .padding(10)
        .background(dough, in: RoundedRectangle(cornerRadius: 18))
        .accessibilityHidden(true)
    }
}

struct StartPage: View {
    let open: (String) -> Void
    @AppStorage("favorites") private var saved = "[]"
    @State private var adding = false
    @State private var newName = ""
    @State private var newURL = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                WaffleLogo()
                Text("Wafelkownia")
                    .font(.system(size: 48, weight: .heavy, design: .rounded))

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 100))], spacing: 16) {
                    ForEach(Favorite.decode(saved)) { fav in
                        Button { open(fav.url) } label: { tile(fav) }
                            .buttonStyle(.plain)
                            .modifier(HoverZoom())
                            .transition(.scale.combined(with: .opacity))
                            .contextMenu {
                                Button("Usuń z ulubionych") {
                                    saved = Favorite.encode(Favorite.decode(saved).filter { $0.url != fav.url })
                                }
                            }
                    }
                    addTile
                }
                .frame(maxWidth: 520)
                .animation(.spring(response: 0.35, dampingFraction: 0.8), value: saved)
            }
            .padding(.top, 50)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .topLeading) { clock }
    }

    private var clock: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 2) {
                Text(context.date, format: .dateTime.hour().minute())
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(context.date, format: .dateTime.weekday(.wide).day().month(.wide))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
    }

    private var addTile: some View {
        Button { adding = true } label: {
            VStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 30))
                    .frame(width: 80, height: 80)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
                Text("Dodaj").font(.caption)
            }
            .frame(width: 100)
        }
        .buttonStyle(.plain)
        .modifier(HoverZoom())
        .popover(isPresented: $adding) {
            VStack(spacing: 10) {
                TextField("Nazwa", text: $newName)
                TextField("Adres, np. youtube.com", text: $newURL)
                Button("Dodaj", action: add)
                    .keyboardShortcut(.defaultAction)
            }
            .textFieldStyle(.roundedBorder)
            .padding()
            .frame(width: 260)
        }
    }

    private func add() {
        var address = newURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return }
        if !address.contains("://") { address = "https://" + address }
        guard let host = URL(string: address)?.host else { return }

        var list = Favorite.decode(saved)
        if !list.contains(where: { $0.url == address }) {
            list.append(Favorite(name: newName.isEmpty ? host : newName, url: address))
            saved = Favorite.encode(list)
        }
        newName = ""
        newURL = ""
        adding = false
    }

    private func tile(_ fav: Favorite) -> some View {
        let host = URL(string: fav.url)?.host ?? ""
        return VStack(spacing: 8) {
            AsyncImage(url: URL(string: "https://www.google.com/s2/favicons?domain=\(host)&sz=128")) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Image(systemName: "globe").font(.largeTitle)
            }
            .frame(width: 44, height: 44)
            .frame(width: 80, height: 80)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))

            Text(fav.name).font(.caption).lineLimit(1)
        }
        .frame(width: 100)
    }
}

// MARK: - Animacje

struct HoverZoom: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(hovering ? 1.06 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: hovering)
            .onHover { hovering = $0 }
    }
}

// MARK: - Rozszerzenia MacOS 15.4+

@available(macOS 15.4, *)
@MainActor
final class Extensions {
    static let shared = Extensions()
    let controller = WKWebExtensionController()
    private var context: WKWebExtensionContext?

    private var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Extension", isDirectory: true)
    }

    func loadSaved() async {
        guard context == nil, FileManager.default.fileExists(atPath: folder.path) else { return }
        do { try await load() } catch { show(error.localizedDescription) }
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Wybierz rozpakowany folder z plikiem manifest.json"
        guard panel.runModal() == .OK, let source = panel.url else { return }
        guard FileManager.default.fileExists(atPath: source.appendingPathComponent("manifest.json").path) else {
            show("W tym folderze nie ma pliku manifest.json")
            return
        }

        Task {
            do {
                if let context { try controller.unload(context) }
                context = nil
                let files = FileManager.default
                try files.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? files.removeItem(at: folder)
                try files.copyItem(at: source, to: folder)
                try await load()
                show("Rozszerzenie wczytane. Uruchom ponownie przeglądarke.")
            } catch {
                show(error.localizedDescription)
            }
        }
    }

    private func load() async throws {
        let webExtension = try await WKWebExtension(resourceBaseURL: folder)
        let new = WKWebExtensionContext(for: webExtension)
        new.uniqueIdentifier = "wafelkownia-extension"
        for permission in webExtension.requestedPermissions {
            new.setPermissionStatus(.grantedExplicitly, for: permission)
        }
        for pattern in webExtension.allRequestedMatchPatterns {
            new.setPermissionStatus(.grantedExplicitly, for: pattern)
        }
        try controller.load(new)
        context = new
    }

    private func show(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.runModal()
    }
}

struct UpdateInfo: Decodable {
    let version: String
    let url: URL
}

struct UpdateBanner: View {
    @State private var update: UpdateInfo?
    private let feed = URL(string: "https://raw.githubusercontent.com/Kropciak24/WafelkowaBrowserUpdates/main/version.json")!

    var body: some View {
        VStack {
            if let update {
                HStack {
                    Text("Dostępna aktualizacja \(update.version)")
                    Spacer()
                    Link("Pobierz teraz", destination: update.url)
                }
                .padding(10)
                .background(Color.orange.opacity(0.2))
            }
        }
        .task { await check() }
    }

    private func check() async {
        let request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData)
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let info = try? JSONDecoder().decode(UpdateInfo.self, from: data),
              let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              info.version.compare(current, options: .numeric) == .orderedDescending
        else { return }
        update = info
    }
}
