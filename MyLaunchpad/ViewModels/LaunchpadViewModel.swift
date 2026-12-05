//
//  LaunchpadViewModel.swift
//  MyLaunchpad
//
//  Created by Furkan Tatar on 23.05.2026.
//

import SwiftUI
import AppKit
import Observation

/// Sürüklenen simgenin ekrandaki konumu. Ayrı tutuluyor ki fare her kıpırdadığında
/// bütün simge ızgarası değil, sadece sürüklenen simge yeniden çizilsin.
@Observable
final class DragOverlayState {
    var position: CGPoint = .zero
}

@Observable
final class LaunchpadViewModel {
    var apps: [AppItem] = []
    var currentPage: Int = 0 {
        didSet {
            UserDefaults.standard.set(currentPage, forKey: "LastLaunchpadPage")
            moveSelectionToCurrentPage()
        }
    }
    var isEditing = false
    /// Klasörlerin içindekiler (anahtar: klasör kimliği) ve şu an açık olan klasör
    var folderApps: [String: [AppItem]] = [:]
    var openFolderID: String?
    var isFolderOpen: Bool { openFolderID != nil }
    var isSettingsOpen = false
    /// Klasör ya da ayarlar paneli açıkken ızgarada gezinme/sürükleme/kaydırma durur
    var isPanelOpen: Bool { isFolderOpen || isSettingsOpen }
    static let utilitiesFolderName = "Diğer"
    static let utilitiesFolderPath = "folder://utilities"
    private static let utilitiesDirectory = "/System/Applications/Utilities/"
    var searchText = "" {
        didSet { searchChanged(from: oldValue) }
    }
    var dragOffset: CGFloat = 0
    
    /// Sayfa genişliği (ContentView ekran boyutuna göre günceller)
    @ObservationIgnored var pageWidth: CGFloat = 1440

    /// Klavye ve sayfa noktaları için standart sayfa geçişi (zıplamasız yay)
    static let pageAnimation = Animation.spring(duration: 0.5, bounce: 0)
    /// Bırakınca devralınan hızın üst sınırı (yükseldikçe sayfa "fırlar")
    private let maxSnapVelocity: Double = 3

    @ObservationIgnored private var scrollMonitor: Any?
    @ObservationIgnored private var snapWorkItem: DispatchWorkItem?

    // Sürükleme durumu
    @ObservationIgnored private var isDragging = false
    @ObservationIgnored private var velocity: CGFloat = 0          // nokta/saniye
    @ObservationIgnored private var lastEventTime: TimeInterval = 0

    // Sayfa değiştirme eşikleri
    private let distanceThreshold: CGFloat = 0.3   // sayfa genişliğinin %30'u kadar sürükleyince
    /// Hızlı fırlatma eşiği; kaydırma hassasiyetiyle birlikte ölçeklenir
    private var flickVelocity: CGFloat { 1000 * CGFloat(settings.scrollSensitivity) / 2.4 }
    private var settings: SettingsStore { .shared }
    /// Bir sayfadaki uygulama sayısı (ayarlardaki sütun × satır)
    var appsPerPage: Int { settings.appsPerPage }
    private let edgeResistance: CGFloat = 0.3      // ilk/son sayfada lastik efekti
    // Kaydırma hassasiyeti ve yerine oturma süresi ayarlardan gelir (SettingsStore)

    private var pageCount: Int { max(1, displayedApps.chunked(into: appsPerPage).count) }

    init() {
        self.currentPage = UserDefaults.standard.integer(forKey: "LastLaunchpadPage")
    }

    func setupMonitor() {
        if scrollMonitor != nil { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.handleScroll(event)
            return event
        }
    }

    private func handleScroll(_ event: NSEvent) {
        if isPanelOpen { return }
        // Parmak kalktıktan sonra macOS'un gönderdiği "momentum" olaylarını yok say:
        // sayfa zaten parmağın kalktığı anda yerine oturmaya başladı.
        if !event.momentumPhase.isEmpty { return }

        // Trackpad hareketinin bittiği an: hemen yerine oturt (bekleme yok)
        if event.phase == .ended || event.phase == .cancelled {
            if isDragging { endDrag() }
            return
        }

        let rawDX = event.scrollingDeltaX
        let isHorizontal = abs(rawDX) > abs(event.scrollingDeltaY)
        // Fare tekerleği (phase yok) zaten büyük adımlarla gelir, onu büyütme
        let dx = event.phase.isEmpty ? rawDX : rawDX * CGFloat(settings.scrollSensitivity)
        guard isDragging || isHorizontal, dx != 0 else { return }

        // Parmak hızını ölç (yumuşatılmış)
        let now = event.timestamp
        let dt = now - lastEventTime
        if !isDragging || dt <= 0 || dt > 0.1 {
            velocity = 0
        } else {
            velocity = velocity * 0.6 + (dx / CGFloat(dt)) * 0.4
        }
        lastEventTime = now
        isDragging = true

        // İlk/son sayfanın kenarında lastik gibi direnç
        let atLeftEdge = currentPage == 0 && dragOffset + dx > 0
        let atRightEdge = currentPage == pageCount - 1 && dragOffset + dx < 0
        dragOffset += (atLeftEdge || atRightEdge) ? dx * edgeResistance : dx

        // Fare tekerleği gibi "phase" göndermeyen cihazlar için yedek: kısa bekleme sonrası oturt
        if event.phase.isEmpty {
            snapWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in self?.endDrag() }
            snapWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: workItem)
        }
    }

    private func endDrag() {
        snapWorkItem?.cancel()
        isDragging = false
        let width = max(pageWidth, 1)

        // Hızlı fırlatma varsa yönü hız belirler, yoksa sürüklenen mesafe
        var target = currentPage
        if abs(velocity) > flickVelocity {
            target += velocity < 0 ? 1 : -1
        } else if dragOffset < -width * distanceThreshold {
            target += 1
        } else if dragOffset > width * distanceThreshold {
            target -= 1
        }
        target = max(0, min(target, pageCount - 1))

        // Animasyon parmağın bıraktığı hızla başlasın, sonra yumuşakça yavaşlasın
        let fromX = -CGFloat(currentPage) * width + dragOffset
        let toX = -CGFloat(target) * width
        let distance = toX - fromX
        var relativeVelocity: Double = 0
        if abs(distance) > 1 {
            relativeVelocity = min(max(Double(velocity / distance), 0), maxSnapVelocity)
        }
        velocity = 0

        let before = currentPage
        withAnimation(.interpolatingSpring(duration: settings.snapDuration, bounce: 0, initialVelocity: relativeVelocity)) {
            currentPage = target
            dragOffset = 0
        }
        // Elinde simge varken kaydırarak sayfa değiştirildiyse simge de yeni sayfaya geçsin
        if draggingPath != nil, target != before {
            draggedDidChangePage(forward: target > before)
        }
    }

    func turnPage(direction: Int) {
        let target = max(0, min(currentPage + direction, pageCount - 1))
        withAnimation(Self.pageAnimation) {
            currentPage = target
            dragOffset = 0
        }
    }

    func goToPage(_ page: Int) {
        let target = max(0, min(page, pageCount - 1))
        withAnimation(Self.pageAnimation) {
            currentPage = target
            dragOffset = 0
        }
    }
    
    func cleanup() {
        if let monitor = scrollMonitor { NSEvent.removeMonitor(monitor); scrollMonitor = nil }
        if let monitor = optionMonitor { NSEvent.removeMonitor(monitor); optionMonitor = nil }
        if let monitor = dragMouseMonitor { NSEvent.removeMonitor(monitor); dragMouseMonitor = nil }
        folderWatchers.forEach { $0.cancel() }
        folderWatchers.removeAll()
    }

    // MARK: - Yeni/silinen uygulamaları otomatik algılama

    @ObservationIgnored private var folderWatchers: [DispatchSourceFileSystemObject] = []
    @ObservationIgnored private var reloadWorkItem: DispatchWorkItem?

    /// Uygulamalar klasörlerini izler; bir uygulama eklenince, silinince
    /// ya da güncellenince listeyi kendiliğinden yeniler.
    func startWatchingAppFolders() {
        guard folderWatchers.isEmpty else { return }
        // Sistem klasörleri (/System/Applications) salt okunur, izlemeye gerek yok
        for dir in ["/Applications", "\(NSHomeDirectory())/Applications"] {
            let fd = Darwin.open(dir, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete],
                queue: .main
            )
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.scheduleReload() }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            folderWatchers.append(source)
        }
    }

    private func scheduleReload() {
        // Bir kurulum art arda çok sayıda değişiklik yapar; hepsi bitince tek sefer yenile
        reloadWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.loadApps()
            // Büyük uygulamaların kopyalanması sürebilir; simgesi tam gelsin diye bir kez daha yenile
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.loadApps() }
        }
        reloadWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }
    
    /// Üst üste başlayan yüklemelerden sadece en sonuncusu uygulansın
    @ObservationIgnored private var loadGeneration = 0

    func loadApps() {
        // Sürükleme sırasında liste değişmesin; bırakınca zaten kaydedilecek
        if draggingPath != nil { scheduleReload(); return }
        loadGeneration += 1
        let generation = loadGeneration
        // Klasör tarama ve simge okuma arka planda; ana thread (animasyonlar) takılmasın
        Task {
            let loaded = await Task.detached(priority: .userInitiated) { Self.scanApplications() }.value
            guard generation == self.loadGeneration else { return }
            if self.draggingPath != nil { self.scheduleReload(); return }
            self.applyLoadedApps(loaded)
        }
    }

    /// Uygulama klasörlerini tarar (arka plan thread'inde çalışır)
    nonisolated private static func scanApplications() -> [AppItem] {
        let fm = FileManager.default
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "\(NSHomeDirectory())/Applications"]
        var loaded: [AppItem] = [], added: Set<String> = []
        for dir in dirs {
            let url = URL(fileURLWithPath: dir)
            if let urls = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                for u in urls where u.pathExtension == "app" {
                    // Aynı uygulamanın iki kopyası varsa ilki alınır (dosya adına göre)
                    let fileName = u.deletingPathExtension().lastPathComponent
                    if !added.contains(fileName) {
                        let attrs = try? fm.attributesOfItem(atPath: u.path)
                        loaded.append(AppItem(name: displayName(of: u, fileName: fileName), path: u.path, icon: NSWorkspace.shared.icon(forFile: u.path), creationDate: attrs?[.creationDate] as? Date ?? Date.distantPast, isSystemApp: u.path.hasPrefix("/System")))
                        added.insert(fileName)
                    }
                }
            }
        }
        return loaded
    }

    /// Finder'da görünen (sistem diline göre çevrilmiş) ad: "Calculator" yerine "Hesap Makinesi"
    nonisolated private static func displayName(of url: URL, fileName: String) -> String {
        var name = FileManager.default.displayName(atPath: url.path)
        // "Tüm dosya uzantılarını göster" açıksa ad ".app" ile gelir
        if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
        return name.isEmpty ? fileName : name
    }

    /// Taranan uygulamaları kayıtlı sıra ve klasörlerle birleştirip ızgaraya yerleştirir
    private func applyLoadedApps(_ loaded: [AppItem]) {
        let byPath = Dictionary(loaded.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let saved = UserDefaults.standard.stringArray(forKey: Self.orderKey) ?? []
        let savedSet = Set(saved)

        // Klasörler: kaydedilenler; hiç kayıt yoksa Yardımcı Programlar "Diğer" klasöründe toplanır
        let utilities = loaded.filter { $0.path.hasPrefix(Self.utilitiesDirectory) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var records = savedFolders() ?? (utilities.isEmpty ? [] : [
            FolderRecord(id: Self.utilitiesFolderPath, name: Self.utilitiesFolderName, appPaths: utilities.map(\.path))
        ])
        var placed = Set<String>()
        var contents: [String: [AppItem]] = [:]
        for record in records {
            contents[record.id] = record.appPaths.compactMap { path in
                guard let app = byPath[path], !placed.contains(path) else { return nil }
                placed.insert(path)
                return app
            }
        }
        // Yeni gelen yardımcı programlar (hiçbir yere yerleştirilmemiş) "Diğer" klasörüne girer
        if contents[Self.utilitiesFolderPath] != nil {
            let newUtilities = utilities.filter { !placed.contains($0.path) && !savedSet.contains($0.path) }
            contents[Self.utilitiesFolderPath]?.append(contentsOf: newUtilities)
            newUtilities.forEach { placed.insert($0.path) }
        }
        records.removeAll { contents[$0.id]?.isEmpty ?? true }
        self.folderApps = contents.filter { !$0.value.isEmpty }

        let mainApps = loaded.filter { !placed.contains($0.path) }
        var defaultOrder = mainApps.sorted { $0.isSystemApp != $1.isSystemApp ? $0.isSystemApp : ($0.isSystemApp ? $0.name < $1.name : $0.creationDate < $1.creationDate) }
        let folders = records.map { Self.folderItem(id: $0.id, name: $0.name) }
        // Klasörlerin varsayılan yeri: sistem uygulamalarının hemen arkası
        let index = defaultOrder.firstIndex(where: { !$0.isSystemApp }) ?? defaultOrder.count
        defaultOrder.insert(contentsOf: folders, at: index)

        // Kullanıcının kaydettiği sıra varsa onu kullan; yeni uygulamalar sona eklenir
        if saved.isEmpty {
            self.apps = defaultOrder
        } else {
            let itemsByPath = Dictionary(defaultOrder.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            self.apps = saved.compactMap { itemsByPath[$0] } + defaultOrder.filter { !savedSet.contains($0.path) }
        }
    }

    private static func folderItem(id: String, name: String) -> AppItem {
        AppItem(name: name, path: id, icon: NSImage(), creationDate: .distantPast, isSystemApp: true, isFolder: true)
    }

    /// Ana ızgarada ya da bir klasörün içinde, yoluna göre uygulama
    func item(at path: String) -> AppItem? {
        if let app = apps.first(where: { $0.path == path }) { return app }
        for contents in folderApps.values {
            if let app = contents.first(where: { $0.path == path }) { return app }
        }
        return nil
    }

    // MARK: - Klavye: ok tuşlarıyla gezinme, Return ile açma

    /// Klavyeyle seçili uygulama (nil = seçim yok)
    var selectedPath: String?

    /// Sayfa değişince (Cmd+Ok, kaydırma, noktalar) klavye seçimi de yeni sayfada
    /// aynı konuma geçer; o konum boşsa sayfanın son uygulamasına
    private func moveSelectionToCurrentPage() {
        let items = displayedApps
        guard let path = selectedPath,
              let index = items.firstIndex(where: { $0.path == path }),
              index / appsPerPage != currentPage else { return }
        let slot = index % appsPerPage
        let newIndex = min(currentPage * appsPerPage + slot, items.count - 1)
        selectedPath = items[newIndex].path
    }

    func isMatch(_ app: AppItem) -> Bool {
        if searchText.isEmpty { return true }
        if app.isFolder { return (folderApps[app.path] ?? []).contains { $0.name.localizedStandardContains(searchText) } }
        return app.name.localizedStandardContains(searchText)
    }

    // MARK: - Arama: ızgarada sadece eşleşenler (eski Launchpad'deki gibi)

    /// Izgarada gösterilenler. Arama yokken kullanıcının düzeni; arama varken sadece
    /// eşleşen uygulamalar (klasörlerin içindekiler dahil, klasörün kendisi değil).
    /// Adı ya da adındaki bir kelime aramayla başlayanlar öne gelir, gerisi ızgara sırasıyla.
    var displayedApps: [AppItem] {
        guard !searchText.isEmpty else { return apps }
        let candidates = apps.flatMap { $0.isFolder ? (folderApps[$0.path] ?? []) : [$0] }
        let matches = candidates.filter { $0.name.localizedStandardContains(searchText) }
        let leading = matches.filter { startsWithSearch($0.name) }
        let others = matches.filter { !startsWithSearch($0.name) }
        return leading + others
    }

    private func startsWithSearch(_ name: String) -> Bool {
        let options: String.CompareOptions = [.anchored, .caseInsensitive, .diacriticInsensitive]
        // Tam ad da denenir ki boşluklu aramalar ("visual st") da öne gelsin
        if name.range(of: searchText, options: options) != nil { return true }
        return name.split(separator: " ").contains { $0.range(of: searchText, options: options) != nil }
    }

    /// Aramaya başlamadan önce bulunulan sayfa; arama silinince oraya dönülür
    @ObservationIgnored private var pageBeforeSearch: Int?

    private func searchChanged(from oldValue: String) {
        guard searchText != oldValue else { return }
        if oldValue.isEmpty { pageBeforeSearch = currentPage }
        dragOffset = 0
        if searchText.isEmpty {
            selectedPath = nil
            currentPage = min(pageBeforeSearch ?? 0, pageCount - 1)
            pageBeforeSearch = nil
        } else {
            // Sonuçlar ilk sayfadan başlar, ilk sonuç seçili gelir (Return ile açılır)
            currentPage = 0
            selectedPath = displayedApps.first?.path
        }
    }

    // MARK: - Klasörler

    /// Açık klasör panelinde gösterilenler. Bir uygulama klasörden dışarı sürüklenirken
    /// panel kapanana kadar eski liste kalır ki sürükleme hareketi kopmasın.
    var panelApps: [AppItem] {
        if isFolderPanelHidden { return frozenPanelApps }
        return openFolderID.flatMap { folderApps[$0] } ?? []
    }
    private var frozenPanelApps: [AppItem] = []

    var openFolderName: String {
        apps.first(where: { $0.path == openFolderID })?.name ?? ""
    }

    func renameOpenFolder(_ name: String) {
        guard let index = apps.firstIndex(where: { $0.path == openFolderID }) else { return }
        apps[index].name = name
        saveOrder()
    }

    func openFolder(_ id: String) {
        guard !(folderApps[id] ?? []).isEmpty else { return }
        isFolderPanelHidden = false
        frozenPanelApps = []
        withAnimation(.easeOut(duration: 0.2)) { openFolderID = id }
    }

    func closeFolder() {
        // Adı boş bırakılan klasör isimsiz kalmasın
        if isFolderOpen, openFolderName.trimmingCharacters(in: .whitespaces).isEmpty {
            renameOpenFolder(Self.defaultFolderName)
        }
        withAnimation(.easeOut(duration: 0.2)) { openFolderID = nil }
    }

    // Klasör adı ilk uygulamanın App Store kategorisinden gelir (eski Launchpad'deki gibi)
    private static let defaultFolderName = "Klasör"
    private static let categoryNames: [String: String] = [
        "public.app-category.business": "İş",
        "public.app-category.developer-tools": "Geliştirici Araçları",
        "public.app-category.education": "Eğitim",
        "public.app-category.entertainment": "Eğlence",
        "public.app-category.finance": "Finans",
        "public.app-category.games": "Oyunlar",
        "public.app-category.graphics-design": "Grafik ve Tasarım",
        "public.app-category.health-fitness": "Sağlık ve Fitness",
        "public.app-category.lifestyle": "Yaşam Tarzı",
        "public.app-category.music": "Müzik",
        "public.app-category.news": "Haberler",
        "public.app-category.photography": "Fotoğraf",
        "public.app-category.productivity": "Verimlilik",
        "public.app-category.reference": "Başvuru",
        "public.app-category.social-networking": "Sosyal Ağ",
        "public.app-category.travel": "Seyahat",
        "public.app-category.utilities": "İzlenceler",
        "public.app-category.video": "Video",
        "public.app-category.weather": "Hava Durumu",
    ]

    private static func folderName(for apps: [AppItem]) -> String {
        let categories = apps.compactMap {
            Bundle(url: URL(fileURLWithPath: $0.path))?.infoDictionary?["LSApplicationCategoryType"] as? String
        }
        guard let category = categories.first else { return defaultFolderName }
        // Oyunların alt kategorileri var (action-games, puzzle-games...)
        if category.hasSuffix("-games") { return categoryNames["public.app-category.games"] ?? defaultFolderName }
        return categoryNames[category] ?? defaultFolderName
    }

    // MARK: - Ayarlar paneli

    func openSettings() {
        isEditing = false
        closeFolder()
        withAnimation(.easeOut(duration: 0.2)) { isSettingsOpen = true }
    }

    func closeSettings() {
        withAnimation(.easeOut(duration: 0.2)) { isSettingsOpen = false }
    }

    /// Kaydedilmiş simge sırasını ve klasörleri siler, varsayılan düzene döner
    func resetOrder() {
        UserDefaults.standard.removeObject(forKey: Self.orderKey)
        UserDefaults.standard.removeObject(forKey: Self.foldersKey)
        loadApps()
    }

    /// Launchpad gizlenince klasör ve titreme modu kapansın (eski Launchpad'deki gibi)
    @ObservationIgnored private var hideObserver: NSObjectProtocol?
    func setupHideObserver() {
        guard hideObserver == nil else { return }
        hideObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didHideNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.closeFolder()
                self?.isSettingsOpen = false
                self?.isEditing = false
            }
        }
    }

    /// dx: sağ/sol (±1), dy: aşağı/yukarı (±1)
    func moveSelection(dx: Int, dy: Int) {
        // Aramada sadece sonuçlar arasında gezinilir
        let items = displayedApps
        guard !items.isEmpty, !isEditing, !isPanelOpen else { return }
        let perPage = appsPerPage
        let columns = settings.columns

        // İlk basışta bulunduğun sayfanın ilk uygulamasını seç
        guard let path = selectedPath,
              let index = items.firstIndex(where: { $0.path == path }) else {
            selectedPath = items[min(currentPage * perPage, items.count - 1)].path
            return
        }

        var newIndex = index + dx
        if dy != 0 {
            let row = (index % perPage) / columns
            let newRow = row + dy
            // Sayfanın içinde kal; sayfa değiştirmek için sağ/sol ya da Cmd+Ok
            if newRow >= 0, newRow < perPage / columns { newIndex = index + dy * columns }
        }
        newIndex = min(max(newIndex, 0), items.count - 1)
        selectedPath = items[newIndex].path

        // Seçim başka sayfaya geçtiyse o sayfayı göster
        let page = newIndex / perPage
        if page != currentPage { goToPage(page) }
    }

    /// Return: seçili uygulamayı aç; aramada seçim yoksa ilk sonucu aç
    func openSelected() {
        guard !isEditing, !isPanelOpen else { return }
        let items = displayedApps
        if let selected = items.first(where: { $0.path == selectedPath }) {
            open(selected)
        } else if !searchText.isEmpty, let first = items.first {
            open(first)
        }
    }

    func open(_ app: AppItem) {
        if app.isFolder { openFolder(app.path); return }
        NSWorkspace.shared.open(URL(fileURLWithPath: app.path))
        LaunchpadPresenter.shared.hide()
    }

    /// Sağ tık → Finder'da Göster: uygulamayı Finder'da seçili gösterir, Launchpad kapanır
    func revealInFinder(_ app: AppItem) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.path)])
        LaunchpadPresenter.shared.hide()
    }

    // MARK: - Option tuşu: basılı tutarken titreme modu

    @ObservationIgnored private var optionMonitor: Any?
    @ObservationIgnored private var optionStartedEditing = false

    func setupOptionKeyMonitor() {
        guard optionMonitor == nil else { return }
        optionMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleModifiers(event.modifierFlags)
            return event
        }
    }

    private func handleModifiers(_ flags: NSEvent.ModifierFlags) {
        let optionDown = flags.contains(.option)
        if optionDown, !isEditing, searchText.isEmpty {
            optionStartedEditing = true
            isEditing = true
        } else if !optionDown, optionStartedEditing {
            // Option ile başladıysa bırakınca biter; o sırada sürükleme varsa titreme sürer
            optionStartedEditing = false
            if draggingPath == nil { isEditing = false }
        }
    }

    // MARK: - Sürükleyerek yer değiştirme

    private static let orderKey = "AppOrder"
    private static let foldersKey = "AppFolders"

    /// Şu an sürüklenen uygulamanın yolu (nil = sürükleme yok)
    var draggingPath: String?
    /// Sürüklenen uygulama bırakılırsa içine gireceği simge (uygulama → yeni klasör, klasör → içine)
    var mergeTargetPath: String?
    /// Klasörden dışarı sürüklerken panel gizlenir; kapatılmaz ki sürükleme hareketi kopmasın
    var isFolderPanelHidden = false
    let dragOverlay = DragOverlayState()
    /// Her simgenin ekrandaki yeri (izlenmez, sadece hedef bulmak için).
    /// Parmakla kaydırma sırasında güncellenmez, sayfa yerine oturunca güncellenir (bkz. AppIconView).
    @ObservationIgnored var iconFrames: [String: CGRect] = [:]
    /// Açık klasör panelindeki simgelerin ve panelin kendisinin yeri
    @ObservationIgnored var folderIconFrames: [String: CGRect] = [:]
    @ObservationIgnored var folderPanelFrame: CGRect = .zero
    /// Yeni oluşturulan klasör açılınca adı düzenlenmeye hazır gelsin
    @ObservationIgnored var shouldFocusFolderName = false

    @ObservationIgnored private var grabOffset: CGSize = .zero
    /// Sürükleme bir klasörün içinden başladıysa o klasör
    @ObservationIgnored private var dragSourceFolderID: String?
    @ObservationIgnored private var edgeWorkItem: DispatchWorkItem?
    @ObservationIgnored private var edgeDirection = 0
    private let edgeZone: CGFloat = 60              // ekran kenarına bu kadar yaklaşınca
    private let edgeDelay: TimeInterval = 0.6       // bu kadar bekleyince sayfa değişir
    /// Kenarda kalmaya devam edince sonraki sayfa için bekleme (geçiş animasyonu dahil).
    /// İmleç ekran kenarına dayanıp orada kaldığı için kısa olursa sayfalar art arda atlanır.
    private let edgeRepeatDelay: TimeInterval = 1.2
    /// Sayfa değiştikten sonra yeni sayfa yerine oturana kadar yer değiştirme yapılmaz
    @ObservationIgnored private var hoverLockedUntil: TimeInterval = 0
    private let reorderAnimation = Animation.spring(duration: 0.3, bounce: 0)

    /// İmlecin üzerinde beklediği simge: ortasındaysa içine bırakma, kenarındaysa yer değiştirme
    private struct HoverTarget: Equatable {
        let path: String
        let merge: Bool
    }
    @ObservationIgnored private var hoverTarget: HoverTarget?
    @ObservationIgnored private var hoverWorkItem: DispatchWorkItem?
    private let reorderDelay: TimeInterval = 0.2    // simgenin kenarında bu kadar bekleyince yer değişir
    private let mergeDelay: TimeInterval = 0.3      // ortasında bu kadar bekleyince klasörleme vurgusu çıkar

    /// Sürükleme başladıktan sonra fareyi pencereden dinler. Simge başka sayfaya ya da
    /// klasörden ızgaraya geçince görünümü yeniden oluşur ve SwiftUI'nin sürükleme
    /// hareketi kopar; bu sayede sürükleme yine de devam eder ve bırakma algılanır.
    @ObservationIgnored private var dragMouseMonitor: Any?
    /// Pencere koordinatlarından "launchpad" koordinat alanına geçiş farkı
    @ObservationIgnored private var windowToLaunchpad: CGSize = .zero

    func dragChanged(_ app: AppItem, start: CGPoint, location: CGPoint) {
        guard searchText.isEmpty, !isPanelOpen, draggingPath == nil,
              let frame = iconFrames[app.path] else { return }
        beginDrag(app.path, start: start, location: location, frame: frame)
    }

    /// Klasör panelinin içindeki bir uygulama sürükleniyor
    func folderDragChanged(_ app: AppItem, start: CGPoint, location: CGPoint) {
        guard searchText.isEmpty, let folderID = openFolderID, draggingPath == nil,
              let frame = folderIconFrames[app.path] else { return }
        dragSourceFolderID = folderID
        beginDrag(app.path, start: start, location: location, frame: frame)
    }

    private func beginDrag(_ path: String, start: CGPoint, location: CGPoint, frame: CGRect) {
        isEditing = true
        grabOffset = CGSize(width: start.x - frame.midX, height: start.y - frame.midY)
        dragOverlay.position = CGPoint(x: frame.midX, y: frame.midY)
        draggingPath = path

        // Bu hareketi başlatan fare olayıyla iki koordinat alanı arasındaki farkı ölç
        windowToLaunchpad = .zero
        if let event = NSApp.currentEvent, let point = Self.windowLocation(of: event) {
            windowToLaunchpad = CGSize(width: location.x - point.x, height: location.y - point.y)
        }
        dragMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            if event.type == .leftMouseUp {
                self.dragEnded()
            } else if let point = Self.windowLocation(of: event) {
                self.moveDrag(to: CGPoint(x: point.x + self.windowToLaunchpad.width,
                                          y: point.y + self.windowToLaunchpad.height))
            }
            return event
        }
        moveDrag(to: location)
    }

    /// Fare olayının pencere içindeki yeri (sol üst köşe başlangıç)
    private static func windowLocation(of event: NSEvent) -> CGPoint? {
        guard let view = event.window?.contentView else { return nil }
        let point = view.convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x, y: view.isFlipped ? point.y : view.bounds.height - point.y)
    }

    private func moveDrag(to location: CGPoint) {
        dragOverlay.position = CGPoint(x: location.x - grabOffset.width, y: location.y - grabOffset.height)
        // Klasörün içindeyken sadece klasördeki sıra değişir; panelden çıkınca uygulama klasörden çıkar
        if let folderID = dragSourceFolderID, !isFolderPanelHidden {
            if folderPanelFrame.contains(location) {
                reorderInFolder(folderID, at: location)
                return
            }
            moveOutOfFolder(folderID)
        }
        updateHover(at: location)
        handleEdge(at: location)
    }

    func dragEnded() {
        // Hem fare monitörü hem SwiftUI hareketi bildirebilir; sadece ilki işlensin
        guard let monitor = dragMouseMonitor else { return }
        NSEvent.removeMonitor(monitor)
        dragMouseMonitor = nil
        edgeWorkItem?.cancel()
        edgeDirection = 0
        guard let path = draggingPath else { return }
        let mergeTarget = mergeTargetPath
        clearHover()
        let sourceFolder = dragSourceFolderID
        dragSourceFolderID = nil

        // Simgenin süzüleceği yer: bırakıldığı simge, klasördeki ya da ızgaradaki kendi yuvası
        var landingFrame: CGRect?
        var createdFolderID: String?
        if let target = mergeTarget, let folderID = merge(path, into: target) {
            landingFrame = iconFrames[target]
            if folderID != target { createdFolderID = folderID }
        } else if sourceFolder != nil, !isFolderPanelHidden {
            landingFrame = folderIconFrames[path]
        } else {
            landingFrame = iconFrames[path]
        }

        // Klasörden dışarı çıkarıldıysa panel artık kapanır; tek uygulama kaldıysa klasör dağılır
        if let sourceFolder, isFolderPanelHidden {
            closeFolder()
            dissolveFolderIfNeeded(sourceFolder)
        }
        saveOrder()

        // Simge bırakıldığı yerden yuvasına süzülsün, sonra gerçek simge görünsün
        if let frame = landingFrame {
            withAnimation(reorderAnimation) {
                dragOverlay.position = CGPoint(x: frame.midX, y: frame.midY)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, self.draggingPath == path else { return }
                self.draggingPath = nil
            }
        } else {
            draggingPath = nil
        }

        // Yeni klasör açılsın ve adı düzenlenebilsin (eski Launchpad'deki gibi)
        if let createdFolderID {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.shouldFocusFolderName = true
                self?.openFolder(createdFolderID)
            }
        }
    }

    // MARK: Izgarada hedef bulma

    private func updateHover(at location: CGPoint) {
        guard let dragging = draggingPath else { return }
        // Sayfalar hareket halindeyken (kaydırma ya da geçiş animasyonu) simgelerin
        // ekrandaki yeri kayıtlı yerleriyle uyuşmaz; yanlış simgeyle yer değiştirmesin
        if isDragging || dragOffset != 0 || ProcessInfo.processInfo.systemUptime < hoverLockedUntil {
            if hoverTarget != nil { clearHover() }
            return
        }
        let draggingFolder = apps.first(where: { $0.path == dragging })?.isFolder ?? false

        // Sadece bulunduğun sayfadaki simgelere bak (diğer sayfaların yerleri ekran dışında)
        let start = currentPage * appsPerPage
        let pageApps = start < apps.count ? apps[start..<min(start + appsPerPage, apps.count)] : []
        var newTarget: HoverTarget?
        for app in pageApps where app.path != dragging {
            guard let frame = iconFrames[app.path], frame.contains(location) else { continue }
            // Simge resminin ortası; klasörler başka bir şeyin içine giremez
            let iconSize = CGFloat(settings.iconSize)
            let center = CGPoint(x: frame.midX, y: frame.minY + iconSize / 2)
            let half = iconSize * 0.3
            let inCenter = !draggingFolder && abs(location.x - center.x) < half && abs(location.y - center.y) < half
            newTarget = HoverTarget(path: app.path, merge: inCenter)
            break
        }

        guard newTarget != hoverTarget else { return }
        hoverTarget = newTarget
        hoverWorkItem?.cancel()
        if mergeTargetPath != nil {
            withAnimation(.easeOut(duration: 0.15)) { mergeTargetPath = nil }
        }
        guard let target = newTarget else { return }

        // Simgelerin üzerinden geçerken hemen bir şey olmasın; kısa bir süre bekleyince olsun
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.hoverTarget == target else { return }
            if target.merge {
                withAnimation(.easeOut(duration: 0.15)) { self.mergeTargetPath = target.path }
            } else {
                self.reorder(to: target.path)
            }
        }
        hoverWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + (target.merge ? mergeDelay : reorderDelay), execute: item)
    }

    private func clearHover() {
        hoverWorkItem?.cancel()
        hoverTarget = nil
        mergeTargetPath = nil
    }

    private func reorder(to targetPath: String) {
        guard let dragging = draggingPath,
              let from = apps.firstIndex(where: { $0.path == dragging }),
              let to = apps.firstIndex(where: { $0.path == targetPath }) else { return }
        withAnimation(reorderAnimation) {
            let item = apps.remove(at: from)
            apps.insert(item, at: to)
        }
    }

    // MARK: Klasöre koyma / klasörden çıkarma

    /// Sürüklenen uygulamayı hedefe bırakır: hedef klasörse içine eklenir, uygulamaysa
    /// ikisinden yeni bir klasör oluşur. İçine girdiği klasörün kimliğini döndürür.
    private func merge(_ path: String, into targetPath: String) -> String? {
        guard let from = apps.firstIndex(where: { $0.path == path }), !apps[from].isFolder,
              let targetIndex = apps.firstIndex(where: { $0.path == targetPath }) else { return nil }
        let app = apps[from]
        let target = apps[targetIndex]
        let folderID = target.isFolder ? target.path : "folder://" + UUID().uuidString

        withAnimation(reorderAnimation) {
            if target.isFolder {
                folderApps[folderID, default: []].append(app)
            } else {
                // Yeni klasör hedef uygulamanın yerini alır
                folderApps[folderID] = [target, app]
                apps[targetIndex] = Self.folderItem(id: folderID, name: Self.folderName(for: [target, app]))
            }
            apps.remove(at: from)
        }
        return folderID
    }

    private func reorderInFolder(_ folderID: String, at location: CGPoint) {
        guard let dragging = draggingPath, var items = folderApps[folderID],
              let from = items.firstIndex(where: { $0.path == dragging }),
              let to = items.firstIndex(where: { item in
                  guard item.path != dragging, let frame = folderIconFrames[item.path] else { return false }
                  // Kenar paylarında değiştirme, titreşmesin
                  return frame.insetBy(dx: frame.width * 0.2, dy: frame.height * 0.2).contains(location)
              }) else { return }
        withAnimation(reorderAnimation) {
            let item = items.remove(at: from)
            items.insert(item, at: to)
            folderApps[folderID] = items
        }
    }

    /// Uygulama panelin dışına sürüklendi: klasörden çıkıp ızgarada klasörün hemen arkasına girer,
    /// oradan sürüklenmeye devam eder
    private func moveOutOfFolder(_ folderID: String) {
        guard let dragging = draggingPath,
              let app = folderApps[folderID]?.first(where: { $0.path == dragging }) else { return }
        frozenPanelApps = panelApps
        folderApps[folderID]?.removeAll { $0.path == dragging }
        let index = apps.firstIndex(where: { $0.path == folderID }).map { $0 + 1 } ?? apps.count
        apps.insert(app, at: index)
        withAnimation(.easeOut(duration: 0.2)) { isFolderPanelHidden = true }
    }

    /// İçinde tek uygulama kalan klasör o uygulamaya dönüşür, boş kalan kaldırılır
    private func dissolveFolderIfNeeded(_ folderID: String) {
        let contents = folderApps[folderID] ?? []
        guard contents.count <= 1, let index = apps.firstIndex(where: { $0.path == folderID }) else { return }
        withAnimation(reorderAnimation) {
            if let last = contents.first {
                apps[index] = last
            } else {
                apps.remove(at: index)
            }
            folderApps[folderID] = nil
        }
    }

    private func handleEdge(at location: CGPoint) {
        let direction = location.x < edgeZone ? -1 : (location.x > pageWidth - edgeZone ? 1 : 0)
        guard direction != edgeDirection else { return }
        edgeDirection = direction
        edgeWorkItem?.cancel()
        if direction != 0 { scheduleEdgeTurn(after: edgeDelay) }
    }

    private func scheduleEdgeTurn(after delay: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.draggingPath != nil, self.edgeDirection != 0 else { return }
            let direction = self.edgeDirection
            let before = self.currentPage
            self.turnPage(direction: direction)
            if self.currentPage != before {
                self.draggedDidChangePage(forward: direction > 0)
            }
            // Kenarda beklemeye devam ederse bir sonraki sayfaya da geç (daha uzun bekleyerek)
            self.scheduleEdgeTurn(after: self.edgeRepeatDelay)
        }
        edgeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Simge sürüklenirken sayfa değişti: simgeyi yeni sayfaya taşı (ileri giderken başına,
    /// geri giderken sonuna) ve sayfa yerine oturana kadar yer değiştirmeyi durdur
    private func draggedDidChangePage(forward: Bool) {
        clearHover()
        // Kenardan geçiş 0,5 sn, kaydırarak geçiş ayarlardaki oturma süresi kadar sürer
        hoverLockedUntil = ProcessInfo.processInfo.systemUptime + max(0.5, settings.snapDuration)
        moveDragged(toPage: currentPage, atStart: forward)
    }

    private func moveDragged(toPage page: Int, atStart: Bool) {
        guard let dragging = draggingPath,
              let from = apps.firstIndex(where: { $0.path == dragging }),
              from / appsPerPage != page else { return }
        var items = apps
        let item = items.remove(at: from)
        let wanted = atStart ? page * appsPerPage : page * appsPerPage + appsPerPage - 1
        items.insert(item, at: min(max(wanted, 0), items.count))
        withAnimation(reorderAnimation) { apps = items }
    }

    private func saveOrder() {
        UserDefaults.standard.set(apps.map(\.path), forKey: Self.orderKey)
        let records = apps.filter(\.isFolder).map {
            FolderRecord(id: $0.path, name: $0.name, appPaths: (folderApps[$0.path] ?? []).map(\.path))
        }
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: Self.foldersKey)
        }
    }

    /// Kaydedilmiş klasörler; hiç kayıt yoksa nil (ilk açılış)
    private func savedFolders() -> [FolderRecord]? {
        guard let data = UserDefaults.standard.data(forKey: Self.foldersKey) else { return nil }
        return try? JSONDecoder().decode([FolderRecord].self, from: data)
    }
    
    /// Silmeden önce eski Launchpad'deki gibi onay sorar
    func confirmDelete(_ app: AppItem) {
        let alert = NSAlert()
        alert.messageText = "“\(app.name)” Çöp Sepeti'ne taşınsın mı?"
        alert.informativeText = "Fikrini değiştirirsen uygulamayı Çöp Sepeti'nden geri alabilirsin."
        alert.icon = app.icon
        alert.addButton(withTitle: "Çöp Sepeti'ne Taşı")
        alert.addButton(withTitle: "Vazgeç")
        alert.buttons[0].hasDestructiveAction = true
        alert.buttons[1].keyEquivalent = "\u{1b}" // Esc = Vazgeç

        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            if response == .alertFirstButtonReturn { self?.deleteApp(app) }
        }
        // Tam ekran pencerenin üstünde görünmesi için ona bağlı açılır
        if let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }) {
            alert.beginSheetModal(for: window, completionHandler: handler)
        } else {
            handler(alert.runModal())
        }
    }

    func deleteApp(_ app: AppItem) {
        NSWorkspace.shared.recycle([URL(fileURLWithPath: app.path)]) { _, _ in
            DispatchQueue.main.async {
                self.apps.removeAll { $0.id == app.id }
                // Sağ tık menüsüyle klasörün içinden de silinebilir
                for key in self.folderApps.keys { self.folderApps[key]?.removeAll { $0.id == app.id } }
            }
        }
    }
}
