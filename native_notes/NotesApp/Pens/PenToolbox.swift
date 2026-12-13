import UIKit

/// 編集画面がペンの道具箱に頼むこと。
@MainActor
protocol PenToolboxHost: UIViewController {
    /// ペンの設定が変わった時。rebuildItems はペンの数・並びが変わった時（ツールバーのボタンを作り直す）。
    func penToolboxPensDidChange(_ toolbox: PenToolbox, rebuildItems: Bool)
    /// ペンを選ぶ（設定を変えたペンを、そのまま使えるようにする）。
    func penToolbox(_ toolbox: PenToolbox, selectPenAt index: Int)
    /// 消しゴムの設定が変わった時。
    func penToolboxEraserDidChange(_ toolbox: PenToolbox)
    /// 「ページを消去」（いま見ているページの手書きを全部消す）。
    func penToolboxClearPage(_ toolbox: PenToolbox)
    /// ペンのボタン（ポップオーバーの出どころ）。
    func penToolbox(_ toolbox: PenToolbox, barItemForPenAt index: Int) -> UIBarButtonItem?
}

/// ペンケース（ペンの並び・色・太さ・種類）、自分で作った色、よく使う色・太さ、消しゴムの設定を持ち、
/// 保存し、長押しのメニュー・色を作る画面・ペンの設定の画面を出す（今のアプリの pen_slot_panel・pen_preset_strip・
/// color_picker_sheet・eraser_settings の役目）。
@MainActor
final class PenToolbox: NSObject, UIColorPickerViewControllerDelegate {
    private let store: PenStore
    private(set) var pens: [PenSettings]
    private(set) var customColors: [Int]
    private(set) var presets: PenPresets
    private(set) var eraser: EraserSettings
    weak var host: PenToolboxHost?
    /// 開いているペンの設定の画面（変わったら読み直させる）。
    private weak var settingsController: PenSettingsViewController?
    /// 色を作る画面で、色を変えているペンと、開いた時の色。
    private var colorPickerPen: String?
    private var colorPickerInitial: Int?

    init(store: PenStore = PenStore()) {
        self.store = store
        pens = store.loadPens()
        customColors = store.loadCustomColors()
        presets = store.loadPresets()
        eraser = store.loadEraser()
        super.init()
    }

    // MARK: 変える

    func index(ofPen id: String) -> Int? {
        pens.firstIndex { $0.id == id }
    }

    func updatePen(at index: Int, _ change: (inout PenSettings) -> Void) {
        guard pens.indices.contains(index) else { return }
        let before = pens[index]
        change(&pens[index])
        guard pens[index] != before else { return }
        store.savePens(pens)
        notifyPens(rebuild: pens[index].type != before.type)
    }

    /// 種類を変える。色と太さは、その種類の既定にそろえる（蛍光ペンから・へ変えた時に色が合わないため）。
    func setType(_ type: PenType, at index: Int) {
        updatePen(at: index) { pen in
            guard pen.type != type else { return }
            let wasMarker = pen.type.isMarker
            pen.type = type
            if wasMarker != type.isMarker {
                pen.color = type.defaultColor
                pen.size = type.defaultSize
            }
        }
    }

    /// 新しいペンを後ろに足して、その番号を返す（数がいっぱいなら nil）。
    @discardableResult
    func addPen(_ type: PenType) -> Int? {
        guard pens.count < PenStore.maxPens else { return nil }
        pens.append(PenSettings.defaults(type))
        store.savePens(pens)
        notifyPens(rebuild: true)
        return pens.count - 1
    }

    @discardableResult
    func duplicatePen(at index: Int) -> Int? {
        guard pens.indices.contains(index), pens.count < PenStore.maxPens else { return nil }
        var copy = pens[index]
        copy.id = NoteID.make()
        pens.insert(copy, at: index + 1)
        store.savePens(pens)
        notifyPens(rebuild: true)
        return index + 1
    }

    func removePen(at index: Int) {
        guard pens.indices.contains(index), pens.count > 1 else { return }
        pens.remove(at: index)
        store.savePens(pens)
        notifyPens(rebuild: true)
    }

    func movePen(from source: Int, to destination: Int) {
        guard pens.indices.contains(source), pens.indices.contains(destination), source != destination else { return }
        let pen = pens.remove(at: source)
        pens.insert(pen, at: destination)
        store.savePens(pens)
        notifyPens(rebuild: true)
    }

    func resetPen(at index: Int) {
        updatePen(at: index) { pen in
            let fresh = PenSettings.defaults(pen.type, id: pen.id)
            pen = fresh
        }
    }

    func addCustomColor(_ color: Int) {
        customColors = PenPalette.adding(color, to: customColors)
        store.saveCustomColors(customColors)
    }

    func removeCustomColor(_ color: Int) {
        customColors.removeAll { $0 == color }
        store.saveCustomColors(customColors)
        notifyPens(rebuild: false)
    }

    func setPresetColor(at slot: Int, to color: Int, for type: PenType) {
        presets.setColor(color, at: slot, for: type)
        store.savePresets(presets)
        notifyPens(rebuild: false)
    }

    func setPresetSize(at slot: Int, to size: Double, for type: PenType) {
        presets.setSize(size, at: slot, for: type)
        store.savePresets(presets)
        notifyPens(rebuild: false)
    }

    func updateEraser(_ change: (inout EraserSettings) -> Void) {
        let before = eraser
        change(&eraser)
        guard eraser != before else { return }
        store.saveEraser(eraser)
        host?.penToolboxEraserDidChange(self)
    }

    private func notifyPens(rebuild: Bool) {
        host?.penToolboxPensDidChange(self, rebuildItems: rebuild)
        settingsController?.reload()
    }

    // MARK: ペンの長押しメニュー

    /// ペンのボタンの長押しメニュー: よく使う色・自分の色・色を作る、よく使う太さ、種類、図形、設定、追加・削除。
    func menu(forPenAt index: Int) -> UIMenu {
        guard pens.indices.contains(index) else { return UIMenu(children: []) }
        let pen = pens[index]
        let id = pen.id

        var colorItems: [UIMenuElement] = presets.colors(for: pen.type).map { argb -> UIMenuElement in
            colorAction(argb, current: pen.color, pen: id)
        }
        let customs = customColors.reversed().filter { !presets.colors(for: pen.type).contains($0) }
        if !customs.isEmpty {
            colorItems.append(UIMenu(title: "自分の色", image: UIImage(systemName: "swatchpalette"),
                                     children: customs.map { colorAction($0, current: pen.color, pen: id) }))
        }
        colorItems.append(UIAction(title: "色を作る…", image: UIImage(systemName: "eyedropper")) { [weak self] _ in
            self?.presentColorPicker(forPen: id, from: nil)
        })

        let sizeNames = ["細", "中", "太"]
        let sizes = presets.sizes(for: pen.type).enumerated().map { slot, size in
            UIAction(title: "\(sizeNames[min(slot, sizeNames.count - 1)])（\(Self.format(size))）",
                     image: Self.widthSymbol(size: size),
                     state: abs(pen.size - size) < 0.001 ? .on : .off) { [weak self] _ in
                self?.change(pen: id) { $0.size = size }
            }
        }

        let types = PenType.allCases.map { type in
            UIAction(title: type.label, image: UIImage(systemName: type.symbolName), state: pen.type == type ? .on : .off) { [weak self] _ in
                guard let self, let i = self.index(ofPen: id) else { return }
                self.setType(type, at: i)
                self.host?.penToolbox(self, selectPenAt: i)
            }
        }

        var shapeItems: [UIMenuElement] = [
            UIAction(title: "描いて止めると図形に直す", image: UIImage(systemName: "scribble.variable"),
                     state: pen.holdToShape ? .on : .off) { [weak self] _ in
                self?.change(pen: id) { $0.holdToShape.toggle() }
            },
        ]
        if pen.type == .highlighter {
            shapeItems.append(UIAction(title: "直線で引く", image: UIImage(systemName: "line.diagonal"),
                                       state: pen.straightLine ? .on : .off) { [weak self] _ in
                self?.change(pen: id) { $0.straightLine.toggle() }
            })
        }

        var manage: [UIMenuElement] = [
            UIAction(title: "ペンの設定…", image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                guard let self, let i = self.index(ofPen: id) else { return }
                self.presentSettings(forPenAt: i)
            },
        ]
        if pens.count < PenStore.maxPens {
            manage.append(UIMenu(title: "ペンを追加", image: UIImage(systemName: "plus"), children: PenType.allCases.map { type in
                UIAction(title: type.label, image: UIImage(systemName: type.symbolName)) { [weak self] _ in
                    guard let self, let i = self.addPen(type) else { return }
                    self.host?.penToolbox(self, selectPenAt: i)
                }
            }))
        }
        if pens.count > 1 {
            manage.append(UIAction(title: "このペンを削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                guard let self, let i = self.index(ofPen: id) else { return }
                self.removePen(at: i)
            })
        }

        return UIMenu(title: pen.type.label, children: [
            UIMenu(title: "色", options: .displayInline, children: colorItems),
            UIMenu(title: "太さ", options: .displayInline, children: sizes),
            UIMenu(title: "種類", image: UIImage(systemName: pen.type.symbolName), children: types),
            // 線の種類（実線・破線・点線。EditorTools/InkPatterns.swift）。開くたびに今の値を読む。
            UIMenu(title: "線の種類", image: UIImage(systemName: "line.diagonal"), children: [
                UIDeferredMenuElement.uncached { completion in
                    let current = InkPatternStore.pattern(forPen: id)
                    completion(InkPattern.allCases.map { pattern in
                        UIAction(title: pattern.label, state: pattern == current ? .on : .off) { _ in
                            InkPatternStore.set(pattern, forPen: id)
                        }
                    })
                },
            ]),
            UIMenu(title: "図形", options: .displayInline, children: shapeItems),
            UIMenu(title: "", options: .displayInline, children: manage),
        ])
    }

    private func colorAction(_ argb: Int, current: Int, pen id: String) -> UIAction {
        UIAction(title: PenPalette.name(of: argb), image: Self.swatch(argb), state: current == argb ? .on : .off) { [weak self] _ in
            self?.change(pen: id) { $0.color = argb }
        }
    }

    /// id のペンを変えて、そのペンを選ぶ。
    func change(pen id: String, _ change: (inout PenSettings) -> Void) {
        guard let i = index(ofPen: id) else { return }
        updatePen(at: i, change)
        host?.penToolbox(self, selectPenAt: i)
    }

    // MARK: 消しゴムのメニュー

    func eraserMenu() -> UIMenu {
        let current = eraser
        let types = EraserType.allCases.map { type in
            UIAction(title: type.label, subtitle: type.help, state: current.type == type ? .on : .off) { [weak self] _ in
                self?.updateEraser { $0.type = type }
            }
        }
        let sizes = EraserSettings.sizePresets.map { preset in
            UIAction(title: preset.name, image: Self.eraserSymbol(preset.width),
                     attributes: current.type == .stroke ? .disabled : [],
                     state: abs(current.width - preset.width) < 0.001 ? .on : .off) { [weak self] _ in
                self?.updateEraser { $0.width = preset.width }
            }
        }
        return UIMenu(title: "消しゴム", children: [
            UIMenu(title: "種類", options: .displayInline, children: types),
            UIMenu(title: "大きさ", options: .displayInline, children: sizes),
            UIAction(title: "自動で選択解除", subtitle: "消し終えたら前のペンに戻ります",
                     state: current.autoDeselect ? .on : .off) { [weak self] _ in
                self?.updateEraser { $0.autoDeselect.toggle() }
            },
            UIMenu(title: "", options: .displayInline, children: [
                UIAction(title: "ページを消去", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    guard let self else { return }
                    self.host?.penToolboxClearPage(self)
                },
            ]),
        ])
    }

    // MARK: 色を作る（UIColorPickerViewController）

    /// 色を作る画面を出す。from が nil なら、ペンのボタンから（iPad はポップオーバー）。
    func presentColorPicker(forPen id: String, from presenter: UIViewController?) {
        guard let host, let index = index(ofPen: id) else { return }
        let picker = UIColorPickerViewController()
        picker.title = "色を作る"
        picker.supportsAlpha = pens[index].type.hasOpacity
        picker.selectedColor = InkBridge.uiColor(pens[index].color)
        picker.delegate = self
        colorPickerPen = id
        colorPickerInitial = pens[index].color
        if let presenter {
            picker.modalPresentationStyle = .formSheet
            presenter.present(picker, animated: true)
        } else {
            picker.modalPresentationStyle = .popover
            if let item = host.penToolbox(self, barItemForPenAt: index) {
                picker.popoverPresentationController?.sourceItem = item
            } else {
                picker.popoverPresentationController?.sourceView = host.view
                picker.popoverPresentationController?.sourceRect = CGRect(x: host.view.bounds.midX, y: 0, width: 1, height: 1)
            }
            host.present(picker, animated: true)
        }
    }

    func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
        guard !continuously, let id = colorPickerPen else { return }
        let argb = InkBridge.argb(from: color)
        change(pen: id) { $0.color = argb }
    }

    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
        guard let id = colorPickerPen else { return }
        colorPickerPen = nil
        let argb = InkBridge.argb(from: viewController.selectedColor)
        defer { colorPickerInitial = nil }
        // 色を変えずに閉じたときは何もしない。
        guard argb != colorPickerInitial else { return }
        // 決めた色は「自分の色」に覚える（パレットにある色は覚えない）。
        if !PenPalette.colors.contains(argb) { addCustomColor(argb) }
        change(pen: id) { $0.color = argb }
    }

    // MARK: ペンの設定の画面

    func presentSettings(forPenAt index: Int) {
        guard let host, pens.indices.contains(index) else { return }
        let settings = PenSettingsViewController(toolbox: self, penID: pens[index].id)
        settingsController = settings
        let navigation = UINavigationController(rootViewController: settings)
        navigation.modalPresentationStyle = .popover
        navigation.preferredContentSize = CGSize(width: 380, height: 640)
        if let popover = navigation.popoverPresentationController {
            if let item = host.penToolbox(self, barItemForPenAt: index) {
                popover.sourceItem = item
            } else {
                popover.sourceView = host.view
                popover.sourceRect = CGRect(x: host.view.bounds.midX, y: 0, width: 1, height: 1)
            }
            // 狭い画面（iPhone・分割表示）では、下からのシートにする。
            let sheet = popover.adaptiveSheetPresentationController
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        host.present(navigation, animated: true)
    }

    // MARK: 見本の絵

    static func swatch(_ argb: Int) -> UIImage? {
        let symbol = (argb & 0x00FF_FFFF) == 0xFFFFFF ? "circle.circle.fill" : "circle.fill"
        return UIImage(systemName: symbol)?
            .withTintColor(InkBridge.uiColor(argb).withAlphaComponent(1), renderingMode: .alwaysOriginal)
    }

    static func widthSymbol(size: Double) -> UIImage? {
        let weight: UIImage.SymbolWeight = size < 1 ? .ultraLight : (size < 2 ? .regular : (size < 6 ? .bold : .black))
        return UIImage(systemName: "line.diagonal", withConfiguration: UIImage.SymbolConfiguration(weight: weight))
    }

    static func eraserSymbol(_ width: Double) -> UIImage? {
        let scale: UIImage.SymbolScale = width <= 10 ? .small : (width <= 20 ? .medium : .large)
        return UIImage(systemName: "circle", withConfiguration: UIImage.SymbolConfiguration(scale: scale))
    }

    /// 太さの数（小数1桁。整数なら小数なし）。
    static func format(_ size: Double) -> String {
        let rounded = (size * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
    }
}
