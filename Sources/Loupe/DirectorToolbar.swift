import AppKit

/// Track the thumb locally. Rebuilding a sequence for every intermediate
/// mouse position can interrupt the gesture and replace the displayed shot.
@MainActor final class DirectorSlider:NSSlider {
    private(set) var dragging = false
    var commit:(()->Void)?
    override func mouseDown(with event:NSEvent) {
        guard isEnabled else { return }
        let old = integerValue
        dragging = true
        super.mouseDown(with:event)
        dragging = false
        if old != integerValue { commit?() }
    }
}

@MainActor final class DirectorToolbar:NSObject, NSMenuDelegate {
    enum Parameter { case detail, creativity }
    var change:((Parameter,Int)->Void)?
    var profiles:(()->[String])?
    var selectProfile:((String)->Void)?
    var edit:(()->Void)?
    let row = NSStackView()
    let detail = DirectorSlider()
    let creativity = DirectorSlider()
    let profile = NSPopUpButton()
    let pencil = NSButton()
    private let depthLabel = NSTextField(labelWithString:"")
    private let creativeLabel = NSTextField(labelWithString:"")
    private let depthGroup = NSStackView()
    private let creativeGroup = NSStackView()
    private var sliderWidths = [NSLayoutConstraint]()
    private var titleWidths = [NSLayoutConstraint]()
    private var activeName = ""
    private var directed = false
    private var hasPhoto = false
    private var settings = ContextSettings()

    override init() {
        super.init()
        row.spacing = 14
        row.alignment = .centerY
        for (slider,title,label,group) in [(detail,"Detail",depthLabel,depthGroup),(creativity,"Creativity",creativeLabel,creativeGroup)] {
            slider.identifier = .init("context.toolbar."+title.lowercased())
            slider.controlSize = .large
            slider.heightAnchor.constraint(greaterThanOrEqualToConstant:24).isActive = true
            slider.isContinuous = true
            slider.minValue = 0
            slider.maxValue = 100
            slider.target = self
            slider.action = #selector(changed(_:))
            slider.setAccessibilityLabel(title)
            slider.commit = { [weak self,weak slider] in
                guard let self, let slider else { return }
                changed(slider)
            }
            let name = NSTextField(labelWithString:title)
            name.font = .systemFont(ofSize:12,weight:.medium)
            name.setContentCompressionResistancePriority(.required,for:.horizontal)
            titleWidths.append(name.widthAnchor.constraint(equalToConstant:72))
            label.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
            label.alignment = .right
            label.setAccessibilityElement(false)
            label.widthAnchor.constraint(equalToConstant:42).isActive = true
            group.orientation = .horizontal
            group.spacing = 5
            group.alignment = .centerY
            group.addArrangedSubview(name)
            group.addArrangedSubview(slider)
            group.addArrangedSubview(label)
            let width = slider.widthAnchor.constraint(equalToConstant:112)
            sliderWidths.append(width)
            width.isActive = true
            row.addArrangedSubview(group)
        }
        detail.toolTip = "Detail · Explore more views before moving on"
        creativity.toolTip = "Creativity · Vary combinations, series and framing"
        for group in [depthGroup,creativeGroup] {
            group.toolTip = group === depthGroup ? detail.toolTip : creativity.toolTip
        }
        profile.controlSize = .regular
        profile.identifier = .init("context.toolbar.profile")
        profile.setAccessibilityLabel("Viewing profile")
        profile.menu?.delegate = self
        profile.target = self
        profile.action = #selector(choose)
        profile.widthAnchor.constraint(equalToConstant:116).isActive = true
        profile.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        pencil.image = NSImage(systemSymbolName:"pencil",accessibilityDescription:"Edit director profile")
        pencil.imagePosition = .imageOnly
        pencil.isBordered = false
        pencil.widthAnchor.constraint(equalToConstant:26).isActive = true
        pencil.heightAnchor.constraint(equalToConstant:24).isActive = true
        pencil.identifier = .init("context.toolbar.editor")
        pencil.setAccessibilityLabel("Edit director profile")
        pencil.toolTip = "Edit director profile"
        pencil.target = self
        pencil.action = #selector(openEditor)
        let names = NSStackView(views:[profile,pencil])
        names.spacing = 3
        row.addArrangedSubview(names)
        update(settings,name:"Vision")
    }

    func layout(compact:Bool, wide:Bool) {
        let width:CGFloat = compact ? 174 : wide ? 124 : 90
        guard sliderWidths.first?.constant != width else { return }
        row.orientation = compact ? .vertical : .horizontal
        row.alignment = compact ? .leading : .centerY
        row.spacing = compact ? 10 : 14
        for constraint in sliderWidths { constraint.constant = width }
        for constraint in titleWidths { constraint.isActive = compact }
    }

    func enable(_ value:Bool) {
        hasPhoto = value
        profile.isEnabled = value
        pencil.isEnabled = value
        detail.isEnabled = value && !settings.isClassic
        creativity.isEnabled = value && directed
    }

    func update(_ value:ContextSettings,name:String) {
        if activeName != name {
            activeName = name
            if !profile.itemTitles.contains(name) { profile.addItem(withTitle:name) }
            profile.selectItem(withTitle:name)
            profile.toolTip = "Viewing profile · " + name
        }
        settings = value
        let options = value.activeDirection
        directed = options != nil
        depthGroup.isHidden = value.isClassic
        creativeGroup.isHidden = !directed
        pencil.isHidden = !directed
        if !detail.dragging {
            detail.allowsTickMarkValuesOnly = false
            detail.numberOfTickMarks = directed ? 0 : ContextSettings.Detail.allCases.count
            detail.maxValue = directed ? 100 : 3
            detail.allowsTickMarkValuesOnly = !directed
            detail.integerValue = options?.depth ?? value.detail.rawValue
            display(detail)
        }
        if !creativity.dragging {
            creativity.integerValue = options?.creativity ?? 0
            display(creativity)
        }
        enable(hasPhoto)
    }

    private func display(_ sender:DirectorSlider) {
        let depth = sender === detail
        let v = sender.integerValue
        let text = depth && !directed ? ContextSettings.Detail(rawValue:v)?.title ?? "" : "\(v)%"
        let label = depth ? depthLabel : creativeLabel
        label.stringValue = text
        label.font = .monospacedDigitSystemFont(ofSize:depth && !directed ? 10 : 12,weight:.medium)
        sender.setAccessibilityValueDescription(text)
    }
    @objc private func changed(_ sender:DirectorSlider) {
        display(sender)
        guard !sender.dragging else { return }
        change?(sender === detail ? .detail : .creativity,sender.integerValue)
    }
    func menuNeedsUpdate(_ menu:NSMenu) {
        guard let names = profiles?(), !names.isEmpty, names != profile.itemTitles else { return }
        profile.removeAllItems()
        profile.addItems(withTitles:names)
        profile.selectItem(withTitle:activeName)
    }
    @objc private func choose() {
        if let name = profile.titleOfSelectedItem, name != activeName { selectProfile?(name) }
    }
    @objc private func openEditor() { edit?() }
}

extension ContextSettings {
    mutating func adjustDirector(_ parameter:DirectorToolbar.Parameter, value:Int) {
        guard !isClassic else { return }
        if activeDirection != nil {
            // activeDirection is a resolved view. Only edit the stored controls
            // so a Window change cannot overwrite the independent Story policy.
            var options = direction ?? inheritedDirection
            switch parameter {
            case .detail: options.depth = min(100,max(0,value))
            case .creativity: options.creativity = min(100,max(0,value))
            }
            direction = options
        } else if parameter == .detail, let band = Detail(rawValue:value) { detail = band }
    }
}
