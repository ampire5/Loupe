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
    enum Parameter { case detail, creativity, priority }
    var change:((Parameter,Int)->Void)?
    var profiles:(()->[String])?
    var selectProfile:((String)->Void)?
    var edit:(()->Void)?
    let row = NSStackView()
    let detail = DirectorSlider()
    let creativity = DirectorSlider()
    let profile = NSPopUpButton()
    let editor = NSButton()
    let priority = NSPopUpButton()
    private var compact = false
    private let depthLabel = NSTextField(labelWithString:"")
    private let creativeLabel = NSTextField(labelWithString:"")
    private let depthGroup = NSStackView()
    private let creativeGroup = NSStackView()
    private var sliderWidths = [NSLayoutConstraint]()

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
            let name = NSImageView()
            name.image = NSImage(systemSymbolName:slider === detail ? "square.stack.3d.up" : "wand.and.stars",accessibilityDescription:title)
            name.contentTintColor = .secondaryLabelColor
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
        priority.identifier = .init("context.toolbar.priority")
        priority.addItems(withTitles:ContextSettings.Direction.Profile.allCases.map(\.rawValue))
        priority.item(at:0)?.title = "Default"
        priority.lastItem?.image = NSImage(systemSymbolName:"sparkles",accessibilityDescription:nil)
        priority.setAccessibilityLabel("Director priority")
        priority.toolTip = "Director priority · Wow favors striking shots over variety"
        priority.target = self
        priority.action = #selector(choosePriority)
        priority.widthAnchor.constraint(equalToConstant:110).isActive = true
        editor.image = NSImage(systemSymbolName:"slider.horizontal.3",accessibilityDescription:nil)
        editor.title = "Director"
        editor.imagePosition = .imageLeading
        editor.bezelStyle = .toolbar
        editor.isBordered = false
        editor.widthAnchor.constraint(greaterThanOrEqualToConstant:86).isActive = true
        editor.heightAnchor.constraint(equalToConstant:24).isActive = true
        editor.identifier = .init("context.toolbar.editor")
        editor.setAccessibilityLabel("Edit director profile")
        editor.toolTip = "Director · Camera, pace, framing, subjects and techniques"
        editor.target = self
        editor.action = #selector(openEditor)
        row.addArrangedSubview(editor)
        row.addArrangedSubview(priority)
        row.addArrangedSubview(depthGroup)
        row.addArrangedSubview(creativeGroup)
        row.addArrangedSubview(profile)
        update(settings,name:"Vision")
    }

    func layout(compact:Bool, wide:Bool) {
        self.compact = compact
        row.spacing = wide ? 10 : 6
        for constraint in sliderWidths { constraint.constant = wide ? 108 : 74 }
        updateVisibility()
    }

    private func updateVisibility() {
        depthGroup.isHidden = settings.isClassic || (compact && directed)
        creativeGroup.isHidden = compact || !directed
        priority.isHidden = !directed
        editor.isHidden = !directed
    }

    @objc private func choosePriority() { change?(.priority,priority.indexOfSelectedItem) }

    func enable(_ value:Bool) {
        hasPhoto = value
        profile.isEnabled = value
        priority.isEnabled = value && directed
        editor.isEnabled = value && directed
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
        updateVisibility()
        if let options { priority.selectItem(at:ContextSettings.Direction.Profile.allCases.firstIndex(of:options.profile) ?? 0) }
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
            case .priority:
                guard Direction.Profile.allCases.indices.contains(value) else { return }
                options.profile = Direction.Profile.allCases[value]
            case .detail: options.depth = min(100,max(0,value))
            case .creativity: options.creativity = min(100,max(0,value))
            }
            direction = options
        } else if parameter == .detail, let band = Detail(rawValue:value) { detail = band }
    }
}
