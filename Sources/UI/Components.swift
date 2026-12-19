// 自动化指令 · Components

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

/// 自动化中心与监视器共用的横向货架。
/// 第一张卡对齐左侧页边距，最后一张卡滚到底时与右侧页边距对齐；
/// 上下留白用于让颜色卡片的 26pt 阴影完整扩散，不被 ScrollView 裁成直线。
struct AutomationShelf<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                content
            }
            .padding(.leading, rightPageMargin)
            // 滚到底时保留与页面一致的右侧页边距，最后一张卡不再贴住窗口边缘。
            .padding(.trailing, rightPageMargin)
            .padding(.top, automationShelfShadowTopInset)
            .padding(.bottom, automationShelfShadowBottomInset)
        }
    }
}

enum CardSymbolCategory: String, CaseIterable, Identifiable {
    case communication, weather, maps, objectsandtools, devices, cameraandphotos, connectivity, transportation, privacyandsecurity, human, home, fitness, nature, editing, textformatting, media, commerce, time, health, arrows

    var id: String { rawValue }

    var title: String {
        switch self {
        case .communication: return String(localized: "沟通")
        case .weather: return String(localized: "天气")
        case .maps: return String(localized: "地图")
        case .objectsandtools: return String(localized: "对象与工具")
        case .devices: return String(localized: "设备")
        case .cameraandphotos: return String(localized: "相机与照片")
        case .connectivity: return String(localized: "连接")
        case .transportation: return String(localized: "交通")
        case .privacyandsecurity: return String(localized: "隐私与安全")
        case .human: return String(localized: "人物")
        case .home: return String(localized: "家居")
        case .fitness: return String(localized: "健身")
        case .nature: return String(localized: "自然")
        case .editing: return String(localized: "编辑")
        case .textformatting: return String(localized: "文本格式")
        case .media: return String(localized: "媒体")
        case .commerce: return String(localized: "商业")
        case .time: return String(localized: "时间")
        case .health: return String(localized: "健康")
        case .arrows: return String(localized: "箭头")
        }
    }

    var symbol: String {
        switch self {
        case .communication: return "message"
        case .weather: return "cloud.sun"
        case .maps: return "map"
        case .objectsandtools: return "folder"
        case .devices: return "desktopcomputer"
        case .cameraandphotos: return "camera"
        case .connectivity: return "antenna.radiowaves.left.and.right"
        case .transportation: return "car.fill"
        case .privacyandsecurity: return "lock"
        case .human: return "person.crop.circle"
        case .home: return "house"
        case .fitness: return "figure.run"
        case .nature: return "leaf"
        case .editing: return "slider.horizontal.3"
        case .textformatting: return "textformat"
        case .media: return "playpause"
        case .commerce: return "cart"
        case .time: return "timer"
        case .health: return "heart"
        case .arrows: return "arrow.forward"
        }
    }
}

struct CardSymbolItem: Identifiable {
    let name: String
    let category: CardSymbolCategory
    var id: String { name }
}

enum CardSymbolCatalog {
    /// 500 most-used SF Symbols (25 per category), every name verified against
    /// the macOS 27 system symbol catalog (`name_availability.plist`).
    static let groups: [(CardSymbolCategory, [String])] = [
        (.communication, ["message.fill", "message.badge.fill", "bubble.left.and.bubble.right.fill", "bubble.left.fill", "bubble.right.fill", "envelope.fill", "envelope.open.fill", "envelope.badge.fill", "phone.fill", "phone.arrow.up.right.fill", "video.fill", "video.badge.plus", "mic.fill", "mic.slash.fill", "paperplane.fill", "paperplane.circle.fill", "at", "at.badge.plus", "quote.bubble.fill", "text.bubble.fill", "ellipsis.message.fill", "rectangle.3.group.fill", "person.wave.2.fill", "waveform", "dot.radiowaves.left.and.right"]),
        (.weather, ["sun.max.fill", "sun.min.fill", "moon.stars.fill", "moon.fill", "cloud.fill", "cloud.sun.fill", "cloud.rain.fill", "cloud.heavyrain.fill", "cloud.drizzle.fill", "cloud.bolt.fill", "cloud.bolt.rain.fill", "cloud.snow.fill", "cloud.fog.fill", "cloud.hail.fill", "wind", "wind.snow", "tornado", "hurricane", "thermometer.sun.fill", "thermometer.snowflake", "humidity.fill", "drop.fill", "snowflake", "sunrise.fill", "sunset.fill"]),
        (.maps, ["map.fill", "map", "globe", "globe.americas.fill", "globe.europe.africa.fill", "globe.asia.australia.fill", "mappin", "mappin.circle.fill", "mappin.and.ellipse", "mappin.slash", "location.fill", "location.circle.fill", "location.slash.fill", "location.north.fill", "location.north.circle.fill", "signpost.right.fill", "signpost.left.fill", "arrow.triangle.turn.up.right.diamond.fill", "point.topleft.down.to.point.bottomright.curvepath.fill", "map.circle.fill", "building.2.fill", "building.columns.fill", "house.fill", "flag.fill", "flag.checkered"]),
        (.objectsandtools, ["folder.fill", "folder.badge.plus", "doc.text.fill", "doc.on.doc.fill", "doc.on.clipboard", "trash.fill", "pencil", "square.and.pencil", "paperclip", "link", "link.circle.fill", "gearshape.fill", "gearshape.2.fill", "wrench.and.screwdriver.fill", "hammer.fill", "screwdriver.fill", "paintbrush.fill", "paintpalette.fill", "scissors", "ruler.fill", "magnifyingglass", "magnifyingglass.circle.fill", "archivebox.fill", "tray.fill", "tray.and.arrow.down.fill"]),
        (.devices, ["desktopcomputer", "laptopcomputer", "macmini", "macstudio", "macpro.gen3", "server.rack", "xserve", "iphone", "iphone.gen3", "ipad", "ipad.gen2", "applewatch", "airpods", "airpodspro", "airpods.gen3", "homepod.fill", "appletv.fill", "keyboard.fill", "computermouse.fill", "display", "display.2", "pc", "tv.fill", "radio.fill", "camera.fill"]),
        (.cameraandphotos, ["camera.circle.fill", "camera.aperture", "camera.viewfinder", "camera.macro", "camera.metering.matrix", "photo.fill", "photo.on.rectangle", "photo.stack.fill", "photo.artframe", "rectangle.stack.fill", "rectangle.stack.badge.plus", "square.grid.2x2.fill", "viewfinder", "viewfinder.circle.fill", "crop", "rotate.left", "rotate.right", "slider.horizontal.3", "wand.and.rays", "sparkles.rectangle.stack.fill", "film.fill", "record.circle", "record.circle.fill", "circle.dashed.rectangle", "rectangle.inset.filled.and.person.filled"]),
        (.connectivity, ["wifi", "wifi.circle.fill", "wifi.router.fill", "wifi.exclamationmark", "personalhotspot", "network", "network.badge.shield.half.filled", "bolt.horizontal.fill", "bolt.horizontal.circle.fill", "cable.connector", "cable.connector.horizontal", "airplayvideo", "airplay.audio", "apple.logo", "icloud.fill", "icloud.and.arrow.up.fill", "icloud.and.arrow.down.fill", "link.icloud.fill", "arrow.triangle.2.circlepath", "arrow.triangle.2.circlepath.circle.fill", "shareplay", "shareplay.slash", "antenna.radiowaves.left.and.right.slash", "cellularbars", "externaldrive.connected.to.line.below.fill"]),
        (.transportation, ["car.fill", "car.2.fill", "car.side.fill", "car.side.air.circulate", "bus.fill", "bus.doubledecker.fill", "tram.fill", "tram.circle.fill", "airplane", "airplane.departure", "airplane.arrival", "airplane.circle.fill", "bicycle", "scooter", "motorcycle.fill", "fuelpump.fill", "ev.charger.fill", "bolt.car.fill", "sailboat.fill", "ferry.fill", "train.side.front.car", "cablecar.fill", "parkingsign", "road.lanes", "road.lanes.curved.left"]),
        (.privacyandsecurity, ["lock.fill", "lock.open.fill", "lock.shield.fill", "lock.doc.fill", "key.fill", "key.horizontal.fill", "key.viewfinder", "shield.fill", "shield.lefthalf.filled", "shield.checkered", "checkmark.shield.fill", "exclamationmark.shield.fill", "xmark.shield.fill", "eye.fill", "eye.slash.fill", "eye.trianglebadge.exclamationmark", "hand.raised.fill", "hand.raised.slash.fill", "touchid", "faceid", "personalhotspot.slash", "envelope.badge.shield.half.filled", "seal.fill", "checkmark.seal.fill", "xmark.seal.fill"]),
        (.human, ["person.fill", "person.2.fill", "person.3.fill", "person.crop.circle.fill", "person.crop.circle.badge.plus", "person.crop.circle.badge.checkmark", "person.crop.circle.badge.xmark", "person.crop.square.fill", "person.badge.plus", "person.badge.minus", "person.text.rectangle.fill", "person.and.background.dotted", "figure.stand", "figure.stand.line.dotted.figure.stand", "figure.wave", "figure.dress.line.vertical.figure", "hands.clap.fill", "hands.sparkles.fill", "hand.thumbsup.fill", "hand.thumbsdown.fill", "hand.wave.fill", "hand.point.up.left.fill", "face.smiling", "face.smiling.inverse", "eyes"]),
        (.home, ["house.circle.fill", "building.2.crop.circle.fill", "bed.double.fill", "sofa.fill", "lamp.floor.fill", "lamp.table.fill", "lightbulb.fill", "lightbulb.2.fill", "door.left.hand.open", "window.vertical.open", "window.horizontal", "fork.knife", "cup.and.saucer.fill", "mug.fill", "refrigerator.fill", "oven.fill", "stove.fill", "shower.fill", "bathtub.fill", "toilet.fill", "washer.fill", "dryer.fill", "fan.fill", "air.purifier.fill", "chair.lounge.fill"]),
        (.fitness, ["figure.run", "figure.run.circle.fill", "figure.strengthtraining.traditional", "figure.strengthtraining.functional", "dumbbell.fill", "sportscourt.fill", "figure.yoga", "figure.pool.swim", "figure.outdoor.cycle", "figure.indoor.cycle", "figure.hiking", "figure.climbing", "figure.cooldown", "figure.flexibility", "figure.core.training", "figure.cross.training", "figure.roll", "figure.basketball", "figure.soccer", "figure.tennis", "figure.golf", "figure.skiing.downhill", "figure.snowboarding", "figure.surfing", "figure.rower"]),
        (.nature, ["leaf.fill", "leaf.circle.fill", "tree.fill", "pawprint.fill", "pawprint.circle.fill", "drop.circle.fill", "sun.horizon.fill", "star.fill", "carrot.fill", "fish.fill", "bird.fill", "ant.fill", "ladybug.fill", "tortoise.fill", "hare.fill", "dog.fill", "cat.fill", "lizard.fill", "microbe.fill", "tree.circle.fill", "mountain.2.fill", "sun.dust.fill", "moon.haze.fill", "water.waves", "bird"]),
        (.editing, ["slider.horizontal.below.rectangle", "slider.horizontal.below.square.filled.and.square", "slider.vertical.3", "crop.rotate", "wand.and.stars", "paintbrush.pointed.fill", "eraser.fill", "highlighter", "lasso", "pencil.tip", "scribble", "text.cursor", "character.cursor.ibeam", "selection.pin.in.out", "square.on.square", "square.on.square.dashed", "rectangle.and.pencil.and.ellipsis", "rectangle.and.arrow.up.right.and.arrow.down.left", "rectangle.portrait.and.arrow.right", "arrow.uturn.backward", "arrow.uturn.forward", "arrow.left.and.right", "arrow.up.and.down", "timeline.selection", "pencil.circle.fill"]),
        (.textformatting, ["textformat", "textformat.size", "textformat.size.larger", "textformat.size.smaller", "bold", "italic", "underline", "strikethrough", "text.alignleft", "text.aligncenter", "text.alignright", "text.justify", "text.justify.left", "text.justify.right", "text.word.spacing", "list.bullet", "list.number", "list.dash", "list.bullet.indent", "list.bullet.rectangle", "list.number.rtl", "text.line.first.and.arrowtriangle.forward", "text.line.last.and.arrowtriangle.forward", "text.append", "character"]),
        (.media, ["play.fill", "play.circle.fill", "pause.fill", "pause.circle.fill", "stop.fill", "stop.circle.fill", "backward.fill", "forward.fill", "backward.end.fill", "forward.end.fill", "speaker.wave.3.fill", "speaker.slash.fill", "headphones.circle.fill", "music.note", "music.note.list", "music.quarternote.3", "film.stack.fill", "tv.and.mediabox.fill", "waveform.circle.fill", "guitars.fill", "pianokeys", "metronome.fill", "tuningfork", "music.mic", "shuffle"]),
        (.commerce, ["cart.fill", "cart.badge.plus", "bag.fill", "bag.badge.plus", "creditcard.fill", "creditcard.and.123", "gift.fill", "gift.circle.fill", "tag.fill", "tag.circle.fill", "barcode", "barcode.viewfinder", "qrcode", "qrcode.viewfinder", "dollarsign.circle.fill", "dollarsign.square.fill", "eurosign.circle.fill", "yensign.circle.fill", "sterlingsign.circle.fill", "percent", "shippingbox.fill", "shippingbox.and.arrow.backward.fill", "banknote.fill", "receipt.fill", "signature"]),
        (.time, ["clock.fill", "clock.circle.fill", "alarm.fill", "alarm.waves.left.and.right.fill", "timer.circle.fill", "stopwatch.fill", "calendar", "calendar.badge.clock", "calendar.badge.plus", "calendar.badge.minus", "calendar.badge.checkmark", "calendar.day.timeline.left", "calendar.day.timeline.right", "calendar.circle.fill", "hourglass", "hourglass.circle.fill", "clock.arrow.circlepath", "clock.arrow.2.circlepath", "deskclock.fill", "calendar.badge.exclamationmark", "clock.badge.checkmark.fill", "clock.badge.xmark.fill", "timer.square", "stopwatch", "calendar.and.person"]),
        (.health, ["heart.circle.fill", "heart.text.square.fill", "cross.case.fill", "cross.fill", "stethoscope", "pills.fill", "pill.fill", "pills.circle.fill", "bandage.fill", "syringe.fill", "waveform.path.ecg", "waveform.path.ecg.rectangle.fill", "brain.fill", "lungs.fill", "allergens.fill", "facemask.fill", "testtube.2", "figure.walk.motion", "heart.slash.fill", "bolt.heart.fill", "medical.thermometer.fill", "ivfluid.bag.fill", "cross.vial.fill", "staroflife.fill", "staroflife.circle.fill"]),
        (.arrows, ["arrow.up", "arrow.down", "arrow.left", "arrow.right", "arrow.up.arrow.down", "arrow.left.arrow.right", "arrow.up.right", "arrow.down.left", "arrow.up.left", "arrow.down.right", "arrow.clockwise", "arrow.counterclockwise", "arrow.triangle.capsulepath", "arrow.uturn.left", "arrow.uturn.right", "arrowshape.turn.up.right.fill", "arrowshape.turn.up.left.fill", "chevron.up", "chevron.down", "chevron.left", "chevron.right", "chevron.up.chevron.down", "chevron.left.chevron.right", "chevron.compact.right", "arrow.up.circle.fill"]),
    ]

    static let itemsByCategory: [(CardSymbolCategory, [CardSymbolItem])] = groups.map { category, names in
        (category, names.map { CardSymbolItem(name: $0, category: category) })
    }

    static let items: [CardSymbolItem] = itemsByCategory.flatMap { $0.1 }
}

struct NativePopupPicker<Option: Hashable>: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    let options: [Option]
    let title: (Option) -> String
    @Binding var selection: Option

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.isBordered = false
        button.controlSize = .large
        button.font = NSFont.preferredFont(forTextStyle: .body)
        button.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        button.target = context.coordinator
        button.action = #selector(Coordinator.changed(_:))
        button.cell?.lineBreakMode = .byTruncatingTail
        sync(button)
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        button.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        sync(button)
    }

    private func sync(_ button: NSPopUpButton) {
        let titles = options.map(title)
        if button.itemTitles != titles {
            button.removeAllItems()
            button.addItems(withTitles: titles)
        }
        if let index = options.firstIndex(of: selection) {
            button.selectItem(at: index)
        }
        button.isEnabled = !options.isEmpty
    }

    final class Coordinator: NSObject {
        var parent: NativePopupPicker
        init(_ parent: NativePopupPicker) { self.parent = parent }

        @objc func changed(_ sender: NSPopUpButton) {
            let index = sender.indexOfSelectedItem
            guard parent.options.indices.contains(index) else { return }
            parent.selection = parent.options[index]
        }
    }
}

/// 原生 NSDatePicker 的步进按钮在 macOS 27 里由内部 SwiftUI 图层绘制，
/// 即使关闭 bordered / background，箭头背后仍会带一块半透明底板。
/// 这里保留原生控件、原生箭头和原生点击行为，只清掉内部步进器的背景图层。
/// 该图层在窗口激活或 SwiftUI 重绘时可能被重新创建，所以定时清一次。
private final class BackgroundlessStepperDatePicker: NSDatePicker {
    private var cleanupTimer: Timer?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopCleanup()
        } else {
            startCleanup()
        }
    }

    override func layout() {
        super.layout()
        clearStepperBackgrounds()
    }

    deinit {
        cleanupTimer?.invalidate()
    }

    private func startCleanup() {
        clearStepperBackgrounds()
        guard cleanupTimer == nil else { return }
        let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
            self?.clearStepperBackgrounds()
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        cleanupTimer = timer
    }

    private func stopCleanup() {
        cleanupTimer?.invalidate()
        cleanupTimer = nil
    }

    private func clearStepperBackgrounds() {
        for view in subviews where String(describing: type(of: view)).contains("Stepper") {
            if let layer = view.layer { clearBackgrounds(in: layer) }
            for child in view.subviews {
                if let layer = child.layer { clearBackgrounds(in: layer) }
            }
        }
    }

    private func clearBackgrounds(in layer: CALayer) {
        if layer.backgroundColor != nil {
            layer.backgroundColor = nil
        }
        for sublayer in layer.sublayers ?? [] {
            clearBackgrounds(in: sublayer)
        }
    }
}

/// 自动化配置页的时间调整框。仍使用系统 NSDatePicker 的原生文本与原生步进箭头；
/// 外层玻璃胶囊由 CardControlBox 提供，箭头背后不保留系统步进器的矩形底板。
struct NativeTimeField: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var date: Date

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSDatePicker {
        let picker = BackgroundlessStepperDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = [.hourMinute]
        picker.controlSize = .large
        picker.isBezeled = false
        picker.isBordered = false
        picker.drawsBackground = false
        picker.backgroundColor = .clear
        picker.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        picker.dateValue = date
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.changed(_:))
        return picker
    }

    func updateNSView(_ picker: NSDatePicker, context: Context) {
        context.coordinator.parent = self
        picker.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        if picker.dateValue != date { picker.dateValue = date }
    }

    final class Coordinator: NSObject {
        var parent: NativeTimeField
        init(_ parent: NativeTimeField) { self.parent = parent }
        @objc func changed(_ sender: NSDatePicker) {
            parent.date = sender.dateValue
        }
    }
}

struct CardControlBox<Content: View>: View {
    let width: CGFloat
    let plain: Bool
    let pill: Bool
    @ViewBuilder let content: Content

    init(width: CGFloat, plain: Bool = false, pill: Bool = false, @ViewBuilder content: () -> Content) {
        self.width = width
        self.plain = plain
        self.pill = pill
        self.content = content()
    }

    var body: some View {
        if plain {
            content
                .frame(width: width, height: 32)
                .plainCard()
        } else if pill {
            content
                .frame(width: width, height: 32)
                .liquidGlassPill()
        } else {
            content
                .frame(width: width, height: 32)
                .liquidGlassCard()
        }
    }
}

struct CardMenuPicker<Option: Hashable>: View {
    let options: [Option]
    let title: (Option) -> String
    @Binding var selection: Option
    let width: CGFloat
    var plain: Bool = false
    var pill: Bool = false

    var body: some View {
        CardControlBox(width: width, plain: plain, pill: pill) {
            NativePopupPicker(options: options, title: title, selection: $selection)
                .padding(.horizontal, 7)
        }
    }
}

struct CardTimePicker: View {
    @Binding var date: Date
    let width: CGFloat
    var plain: Bool = false
    var pill: Bool = false

    var body: some View {
        CardControlBox(width: width, plain: plain, pill: pill) {
            NativeTimeField(date: $date)
                .padding(.horizontal, 6)
        }
    }
}

struct RightClickCatcher: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.action = action
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.action = action
    }

    final class CatcherView: NSView {
        var action: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            let type = NSApp.currentEvent?.type
            if type == .rightMouseDown || type == .rightMouseUp { return self }
            return nil
        }

        override func rightMouseDown(with event: NSEvent) {
            action?()
        }
    }
}

struct CardAppearancePopover: View {
    @EnvironmentObject private var model: AppModel
    let defaultIcon: String
    let cardKey: String
    let cardTitle: String
    let cardSubtitle: String
    let resolvedPreviewColor: Color

    private var selectedCategory: CardSymbolCategory { model.cardIconCategory }

    private var currentIcon: String {
        model.cardIcons[cardKey] ?? defaultIcon
    }

    private var selectedPalette: CardPalette? {
        model.cardColors[cardKey].flatMap(CardPalette.stored)
    }

    private var currentPalette: CardPalette? {
        selectedPalette ?? CardPalette.matching(resolvedPreviewColor)
    }

    private var currentTint: Color {
        currentPalette?.color ?? resolvedPreviewColor
    }

    private var previewFill: AnyShapeStyle {
        if let currentPalette {
            return AnyShapeStyle(currentPalette.fill)
        }
        return AnyShapeStyle(resolvedPreviewColor)
    }

    /// 与原生颜色面板相同的两行：第一行 10 色，第二行 5 色。
    private var colorRows: [[CardPalette]] {
        let colors = CardPalette.allCases
        return [Array(colors.prefix(10)), Array(colors.dropFirst(10))]
    }

    private var query: String {
        model.cardIconSearch.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 当前图标可能不在 500 个常用符号里（比如自动化自带的默认图标），
    /// 这时把它补进当前分类的第一位，保证打开面板就能看到并定位到它。
    private var currentIconItem: CardSymbolItem? {
        guard !CardSymbolCatalog.items.contains(where: { $0.name == currentIcon }) else { return nil }
        return CardSymbolItem(name: currentIcon, category: selectedCategory)
    }

    private var visibleItems: [CardSymbolItem] {
        if query.isEmpty {
            var items = CardSymbolCatalog.items.filter { $0.category == selectedCategory }
            if let currentIconItem { items.insert(currentIconItem, at: 0) }
            return items
        }
        let spaced = query.replacingOccurrences(of: ".", with: " ")
        return CardSymbolCatalog.items.filter {
            $0.name.localizedCaseInsensitiveContains(query) ||
            $0.name.replacingOccurrences(of: ".", with: " ").localizedCaseInsensitiveContains(spaced)
        }
    }

    var body: some View {
        let items = visibleItems
        let rowCount = max(1, (items.count + 6) / 7)
        let gridHeight = items.isEmpty
            ? 60
            : min(260, CGFloat(rowCount * 36 + max(0, rowCount - 1) * 6))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(previewFill)
                    .frame(width: 54, height: 54)
                    .overlay {
                        Image(systemName: currentIcon)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    .drawingGroup()
                VStack(alignment: .leading, spacing: 3) {
                    Text(cardTitle)
                        .font(.headline)
                        .lineLimit(1)
                    Text(cardSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Text("颜色").font(.headline)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(colorRows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 12) {
                        ForEach(row) { palette in
                            colorSwatch(palette)
                        }
                    }
                }
            }
            .padding(.leading, 15)

            Divider()

            TextField("搜索符号", text: $model.cardIconSearch)
                .textFieldStyle(.roundedBorder)

            ScrollViewReader { categoryProxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(CardSymbolCategory.allCases) { category in
                            categoryButton(category)
                                .id(category)
                        }
                    }
                    .padding(.vertical, 1)
                }
                .onAppear {
                    categoryProxy.scrollTo(selectedCategory, anchor: .center)
                }
                .onChange(of: model.cardIconCategory) { _, newValue in
                    withAnimation(.snappy(duration: 0.18)) {
                        categoryProxy.scrollTo(newValue, anchor: .center)
                    }
                }
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 6), count: 7), spacing: 6) {
                        ForEach(items) { item in
                            iconButton(item)
                                .id(item.name)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if items.isEmpty {
                        Text("没有匹配的符号")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 60)
                    }
                }
                .frame(height: gridHeight)
                .onAppear { focusCurrentIcon(proxy) }
            }
        }
        .padding(16)
        .frame(width: 340)
    }

    /// 打开面板时直接定位到当前图标所在的分类，并滚动到它。
    private func focusCurrentIcon(_ proxy: ScrollViewProxy) {
        if let item = CardSymbolCatalog.items.first(where: { $0.name == currentIcon }) {
            model.cardIconCategory = item.category
        }
        DispatchQueue.main.async {
            proxy.scrollTo(currentIcon, anchor: .center)
        }
    }

    /// 原生色板圆点：17pt、12pt 间距、上下渐变；选中时在圆点上压一枚白色对勾。
    private func colorSwatch(_ palette: CardPalette) -> some View {
        Button {
            if currentPalette != palette {
                model.setCardColor(palette, key: cardKey)
            }
        } label: {
            Circle()
                .fill(palette.fill)
                .frame(width: 17, height: 17)
                .overlay {
                    if currentPalette == palette {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.22), radius: 0.5, y: 0.5)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(palette.title)
    }

    private func categoryButton(_ category: CardSymbolCategory) -> some View {
        let selected = selectedCategory == category
        let glass: Glass = selected
            ? .regular.tint(Color.accentColor.opacity(0.45)).interactive()
            : .regular.interactive()
        return Button {
            selectCategory(category)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: category.symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(category.title)
                    .font(.caption2.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .glassEffect(glass, in: Capsule())
        }
        .buttonStyle(.plain)
        .contentShape(Capsule())
    }

    private func selectCategory(_ category: CardSymbolCategory) {
        model.cardIconCategory = category
        model.cardIconSearch = ""
    }

    private func iconButton(_ item: CardSymbolItem) -> some View {
        let selected = currentIcon == item.name
        return Button {
            model.setCardIcon(item.name, key: cardKey)
        } label: {
            Image(systemName: item.name)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("图标"))
    }
}

enum TaskCardStyle {
    case automatic
    case grid
    case list
}

/// `TaskCard` 底部的小进度条数据。监视器运行卡片与「列表」形态共用同一套
/// 进度条外观；颜色由卡片底色决定，但线形、标签字号和长条页面一致。
struct TaskCardProgress {
    var value: Double?
    var label: String?
    var indeterminate: Bool

    init(value: Double?, label: String? = nil, indeterminate: Bool = false) {
        self.value = value
        self.label = label
        self.indeterminate = indeterminate
    }
}

/// 监视器长条和运行卡片底部共用的进度行：同一条 `ProgressView`、同一套
/// 等宽数字标签。颜色由调用方传入（长条用强调色，彩色卡片用白色）。
struct AutomationProgressRow: View {
    let value: Double?
    let label: String?
    let indeterminate: Bool
    let tint: Color
    let labelColor: Color

    var body: some View {
        HStack(spacing: 10) {
            if indeterminate {
                ProgressView().controlSize(.small).tint(tint)
            } else if let value {
                ProgressView(value: min(max(value, 0), 1)).tint(tint)
            }
            if let label, !label.isEmpty {
                Text(label)
                    .font(.sectionCaption.monospacedDigit())
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
            }
        }
    }
}

/// 任务卡的依赖提示。只禁用并压暗右上角的圆形勾选键，
/// 卡片本身始终保持原来的颜色。文字样式与「无人值守」依赖提示一致。
struct TaskDependencyHint: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.white.opacity(0.82))
            .lineLimit(1)
    }
}

struct TaskCard<Accessory: View, Footer: View>: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.cardNamespace) private var cardNamespace
    let icon: String
    let title: String
    let subtitle: String
    let tint: Color
    let style: TaskCardStyle
    let progress: TaskCardProgress?
    private let accessory: Accessory
    private let footer: Footer

    init(
        icon: String,
        title: String,
        subtitle: String,
        tint: Color,
        style: TaskCardStyle = .automatic,
        progress: TaskCardProgress? = nil,
        @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder footer: () -> Footer
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.tint = tint
        self.style = style
        self.progress = progress
        self.accessory = accessory()
        self.footer = footer()
    }

    private var appearanceKey: String { "\(cardNamespace).\(title)" }
    private var effectiveIcon: String { model.cardIcon(icon, key: appearanceKey) }
    private var effectiveTint: Color { model.cardTint(tint, key: appearanceKey) }
    private var effectivePalette: CardPalette? {
        model.cardColors[appearanceKey].flatMap(CardPalette.stored) ?? CardPalette.matching(tint)
    }
    private var resolvedTint: Color {
        effectivePalette?.color ?? effectiveTint
    }

    private var usesListStyle: Bool {
        style == .list || (style == .automatic && model.layoutMode == .list)
    }

    var body: some View {
        Group {
            if usesListStyle {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 14) {
                        iconBadge
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title).font(.glassCardTitle).foregroundStyle(.white).lineLimit(1)
                            footer
                        }
                        Spacer(minLength: 8)
                        accessory.frame(minHeight: 32)
                    }
                    if let progress {
                        AutomationProgressRow(value: progress.value,
                                              label: progress.label,
                                              indeterminate: progress.indeterminate,
                                              tint: .white,
                                              labelColor: .white.opacity(0.82))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, automationCardVerticalInset)
                .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                .shortcutCardSurface(resolved: resolvedTint, palette: effectivePalette)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .top) {
                        iconBadge
                        Spacer(minLength: 8)
                        accessory.frame(minHeight: 32)
                    }
                    Spacer(minLength: 6)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.glassCardTitle)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                        footer
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, automationCardVerticalInset)
                .frame(maxWidth: .infinity, minHeight: automationCardHeight, maxHeight: automationCardHeight, alignment: .topLeading)
                .shortcutCardSurface(resolved: resolvedTint, palette: effectivePalette)
            }
        }
        .overlay {
            RightClickCatcher {
                model.cardIconSearch = ""
                model.cardEditorKey = appearanceKey
            }
        }
        .popover(isPresented: Binding(
            get: { model.cardEditorKey == appearanceKey },
            set: { if !$0 && model.cardEditorKey == appearanceKey { model.cardEditorKey = nil } }
        ), attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            CardAppearancePopover(defaultIcon: icon, cardKey: appearanceKey,
                                  cardTitle: title, cardSubtitle: subtitle,
                                  resolvedPreviewColor: resolvedTint)
                .environmentObject(model)
        }
    }

    private var iconBadge: some View {
        Image(systemName: effectiveIcon)
            .resizable()
            .scaledToFit()
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
    }
}

struct ReportInfoCard: View {
    let icon: String
    let title: String
    let value: String
    let tint: Color
    var selected: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                CategoryIconBadge(icon: icon, tint: tint, selected: selected)
                Spacer(minLength: 8)
                Text(value)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.75))
                    .lineLimit(1)
                    .minimumScaleFactor(0.62)
            }
            Text(title)
                .font(.glassCardTitle)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 86, maxHeight: 86, alignment: .center)
        .liquidGlassCard(tint: selected ? tint : nil,
                         fill: selected ? tint.opacity(0.82) : nil)
        .contentShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
    }
}

enum SymbolOptics {
    struct Metrics {
        let pointSize: CGFloat
        let offset: CGSize
    }

    private struct Key: Hashable {
        let name: String
        let targetHeight: CGFloat
        let weight: CGFloat
    }

    private struct Measurement {
        let imageSize: CGSize
        let inkHeight: CGFloat
        let centroid: CGPoint
    }

    private static var cache: [Key: Metrics] = [:]

    /// Symbols whose *main* shape is pulled off-center by an attached badge
    /// or arrow.  The value is a fraction of the point size, so the same
    /// correction works in the 16pt middle badge and the 23pt right column.
    ///
    /// - person…checkmark: center the person's main circle, not the small
    ///   check badge at its lower-left.
    /// - clock…circlepath: center the clock face / hand pivot, not the thin
    ///   arrow that wraps around the left side.
    /// - clock…exclamationmark: center the clock face, not the alert badge at
    ///   its lower-right.
    private static let fineCenterNudges: [String: CGSize] = [
        "person.crop.circle.badge.checkmark": CGSize(width: 0.0544, height: 0.0391),
        "clock.arrow.circlepath": CGSize(width: 0.0194, height: -0.0699),
        "clock.badge.exclamationmark": CGSize(width: 0.1387, height: 0.0757)
    ]

    /// The exam icon is the visual-size reference for the right pane.
    static let rightPaneTargetHeight: CGFloat = {
        measure(name: "graduationcap.fill", pointSize: 20, weight: .regular)?.inkHeight ?? 23
    }()

    /// Scale the native symbol's point size until its visible height matches
    /// the target, then offset the image so its alpha centroid (the visual
    /// center of mass) sits exactly in the middle of the icon frame.
    ///
    /// This is optical sizing, not raster scaling: the displayed image is
    /// still `Image(systemName:)` at a native font size.
    static func metrics(for name: String, targetHeight: CGFloat, weight: NSFont.Weight) -> Metrics {
        let key = Key(name: name, targetHeight: targetHeight, weight: weight.rawValue)
        if let cached = cache[key] { return cached }

        let referenceSize: CGFloat = 20
        guard let reference = measure(name: name, pointSize: referenceSize, weight: weight),
              reference.inkHeight > 0 else {
            let fallback = Metrics(pointSize: referenceSize, offset: .zero)
            cache[key] = fallback
            return fallback
        }

        let pointSize = min(max(referenceSize * targetHeight / reference.inkHeight, 8), 40)
        guard let measured = measure(name: name, pointSize: pointSize, weight: weight) else {
            let fallback = Metrics(pointSize: pointSize, offset: .zero)
            cache[key] = fallback
            return fallback
        }

        let fineNudge = fineCenterNudges[name] ?? .zero
        let offset = CGSize(
            width: measured.imageSize.width / 2 - measured.centroid.x + fineNudge.width * pointSize,
            height: measured.imageSize.height / 2 - measured.centroid.y + fineNudge.height * pointSize
        )
        let metrics = Metrics(pointSize: pointSize, offset: offset)
        cache[key] = metrics
        return metrics
    }

    /// Rasterise only to measure alpha bounds/centroid; the result is cached
    /// metrics, and the view itself is drawn as a native vector symbol.
    private static func measure(name: String, pointSize: CGFloat, weight: NSFont.Weight) -> Measurement? {
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return nil }

        let scale: CGFloat = 8
        let pixelWidth = Int(ceil(image.size.width * scale))
        let pixelHeight = Int(ceil(image.size.height * scale))
        guard pixelWidth > 0, pixelHeight > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: pixelWidth,
                                         pixelsHigh: pixelHeight,
                                         bitsPerSample: 8,
                                         samplesPerPixel: 4,
                                         hasAlpha: true,
                                         isPlanar: false,
                                         colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0,
                                         bitsPerPixel: 0) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.clear.setFill()
        NSRect(x: 0, y: 0, width: CGFloat(pixelWidth), height: CGFloat(pixelHeight)).fill()
        image.draw(in: NSRect(x: 0, y: 0, width: CGFloat(pixelWidth), height: CGFloat(pixelHeight)))
        NSGraphicsContext.restoreGraphicsState()

        guard let data = rep.bitmapData else { return nil }
        let bytesPerRow = rep.bytesPerRow
        var minX = pixelWidth, minY = pixelHeight, maxX = -1, maxY = -1
        var sumAlpha = 0.0, sumX = 0.0, sumY = 0.0
        for y in 0..<pixelHeight {
            let row = y * bytesPerRow
            for x in 0..<pixelWidth {
                let alpha = Double(data[row + x * 4 + 3])
                guard alpha > 8 else { continue }
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
                sumAlpha += alpha
                sumX += Double(x) * alpha
                sumY += Double(y) * alpha
            }
        }
        guard sumAlpha > 0, maxX >= minX, maxY >= minY else { return nil }

        let divisor = Double(scale) * sumAlpha
        let centroid = CGPoint(x: sumX / divisor, y: sumY / divisor)
        let inkHeight = Double(maxY - minY + 1) / Double(scale)
        return Measurement(imageSize: image.size, inkHeight: inkHeight, centroid: centroid)
    }
}

struct CategoryIconBadge: View {
    let icon: String
    let tint: Color
    let selected: Bool

    private let badgeSize: CGFloat = 32
    private let visualHeight: CGFloat = 16

    var body: some View {
        let metrics = SymbolOptics.metrics(for: icon, targetHeight: visualHeight, weight: .semibold)
        ZStack {
            Circle()
                .fill(selected ? Color.white : tint)
            Image(systemName: icon)
                .font(.system(size: metrics.pointSize, weight: .semibold))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(selected ? tint : Color.white)
                .offset(metrics.offset)
        }
        .frame(width: badgeSize, height: badgeSize)
        .accessibilityHidden(true)
    }
}

struct ScheduleCategoryCard: View {
    let icon: String
    let title: String
    let value: String?
    let tint: Color
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center) {
                    CategoryIconBadge(icon: icon, tint: tint, selected: selected)
                    Spacer(minLength: 8)
                    if let value {
                        Text(value)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.75))
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                    }
                }
                Text(title)
                    .font(.glassCardTitle)
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .lineLimit(1)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 86, maxHeight: 86, alignment: .center)
            .liquidGlassCard(tint: selected ? tint : nil,
                             fill: selected ? tint.opacity(0.82) : nil)
            .contentShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct CourseReportFilterCard: View {
    let courses: [String]
    @Binding var selection: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                CategoryIconBadge(icon: "book.closed.fill", tint: CardPalette.green.color, selected: false)
                Spacer(minLength: 8)
                if courses.isEmpty {
                    Text("暂无课程")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Color.primary.opacity(0.75))
                        .lineLimit(1)
                } else {
                    CardMenuPicker(options: courses,
                                   title: { $0 },
                                   selection: $selection,
                                   width: 170)
                }
            }
            Text("课程选择").font(.glassCardTitle).lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 86, maxHeight: 86, alignment: .center)
        .liquidGlassCard()
        .contentShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
    }
}

struct DiscussionCard: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if model.matchesSearch(String(localized: "AI 讨论"), String(localized: "教师主题 所有主题 自动讨论")) {
            TaskCard(
                icon: "sparkles",
                title: String(localized: "AI 讨论"),
                subtitle: model.aiDiscussion
                    ? (model.discussionScope == .teacher
                       ? String(localized: "只回复带“教师参与”的主题")
                       : String(localized: "回复讨论区的全部主题"))
                    : String(localized: "打开后自动参与讨论；视频和文档选项会停用"),
                tint: CardPalette.teal.color,
                accessory: {
                    HStack(spacing: 4) {
                        CardMenuPicker(options: DiscussionScope.allCases,
                                       title: { $0.title },
                                       selection: $model.discussionScope,
                                       width: 96)
                            .help("选择 AI 讨论的主题范围")
                        Toggle("", isOn: Binding(
                            get: { model.aiDiscussion },
                            set: { model.setAIDiscussion($0, site: .mooc) }
                        ))
                        .labelsHidden()
                        .toggleStyle(CircleCheckToggleStyle())
                    }
                    .disabled(model.moocDiscover)
                },
                footer: {
                    if model.moocDiscover {
                        TaskDependencyHint(String(localized: "需先取消勾选“自动检索课程”"))
                    }
                }
            )
        }
    }
}

func speedLabel(_ value: Double) -> String {
    let s = String(format: "%g", value)
    return s + "×"
}

func formatTime(_ seconds: Double?) -> String {
    guard let seconds, seconds.isFinite, seconds >= 0 else { return "--:--" }
    let total = Int(seconds)
    let h = total / 3600
    let m = (total / 60) % 60
    let s = total % 60
    if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
    return String(format: "%d:%02d", m, s)
}

// MARK: - Course report
