import AppKit

@MainActor final class DirectorEditor:NSObject {
    let sheet = NSPanel(contentRect:NSRect(x:0,y:0,width:710,height:570),styleMask:[.titled],backing:.buffered,defer:false)
    let section = NSSegmentedControl(labels:["Overview","Subjects","Techniques","Review"],trackingMode:.selectOne,target:nil,action:nil)
    let closeRate = NSSegmentedControl(labels:ContextSettings.CloseRate.allCases.map(\.rawValue),trackingMode:.selectOne,target:nil,action:nil)
    let nativeRate = NSSegmentedControl(labels:ContextSettings.NativeRate.allCases.map(\.rawValue),trackingMode:.selectOne,target:nil,action:nil)
    let mix = NSPopUpButton()
    let accent = NSPopUpButton()
    private let rateNote = NSTextField(labelWithString:"")
    private let allowsInserts:Bool
    let motion = NSSegmentedControl(labels:ContextSettings.CameraMotion.allCases.map(\.rawValue),trackingMode:.selectOne,target:nil,action:nil)
    let pace = NSSegmentedControl(labels:ContextSettings.Hold.allCases.map(\.rawValue),trackingMode:.selectOne,target:nil,action:nil)
    private let reviewBox = NSStackView()
    private let list = NSScrollView()
    let weights = NSTableView()
    private var syncing = false
    private let direction = NSStackView()
    let detail = NSSlider(value:0,minValue:0,maxValue:100,target:nil,action:nil)
    let creativity = NSSlider(value:0,minValue:0,maxValue:100,target:nil,action:nil)
    let priority = NSPopUpButton()
    let qualityGuard = NSPopUpButton()
    let zoomCeiling = NSPopUpButton()
    private let detailValue = NSTextField(labelWithString:"")
    private let creativityValue = NSTextField(labelWithString:"")
    private let hint = NSTextField(labelWithString:"")
    private let subjects = NSStackView()
    private let techniques = NSStackView()
    private let earlier = NSButton(title:"Previous page",target:nil,action:nil)
    private let later = NSButton(title:"Next page",target:nil,action:nil)
    let solo = NSPopUpButton()
    let topic = NSPopUpButton()
    private var makeTopics:(() -> [String])?
    private var topics = [String]()
    private let styles = DirectorPolicy.Style.allCases.map(\.rawValue) + SequenceLabPlan.Phrase.Kind.allCases.map(\.rawValue)
    private var topicRow = 0
    private var styleRow = 0
    let weight = NSSlider(value:100,minValue:0,maxValue:200,target:nil,action:nil)
    let weightLabel = NSTextField(labelWithString:"100%")
    let timing = NSPopUpButton()
    let gap = NSPopUpButton()
    let style = NSPopUpButton()
    let strength = NSSlider(value:100,minValue:0,maxValue:200,target:nil,action:nil)
    let strengthLabel = NSTextField(labelWithString:"100%")
    let pairs = NSButton(checkboxWithTitle:"Prefer subject pairs",target:nil,action:nil)
    let face = NSButton(checkboxWithTitle:"Portraits in interactions only",target:nil,action:nil)
    let triples = NSButton(checkboxWithTitle:"Favor triptychs",target:nil,action:nil)
    let mirror = NSButton(checkboxWithTitle:"Mirror outer panels at 80%+ creativity",target:nil,action:nil)
    let both = NSButton(checkboxWithTitle:"Use weights in both modes",target:nil,action:nil)
    let tabs = NSSegmentedControl(labels:["Changes","Photos","Frequency"],trackingMode:.selectOne,target:nil,action:nil)
    let summary = NSTextField(labelWithString:"")
    let output = NSTextView()
    let previous = NSButton(title:"Restore previous weights",target:nil,action:nil)
    private let pages = NSTextField(labelWithString:"")
    private var start = 0
    private let original:ContextSettings
    private var settings:ContextSettings
    private var policy:DirectorPolicy
    private var initial:DirectorPolicy
    private let review:DirectorReview?
    private var result:DirectorReview.Result?
    private var preview:Task<Void,Never>?
    private var baseline:Task<[SequenceLabPlan.Beat],Error>?
    private let apply:(ContextSettings)->Void

    init(_ settings:ContextSettings, keys:@autoclosure @escaping () -> [String], chain:[String], review:DirectorReview?, allowsInserts:Bool = true, apply:@escaping(ContextSettings)->Void) {
        original = settings
        self.settings = settings
        self.review = review
        self.allowsInserts = allowsInserts
        self.apply = apply
        var p = settings.activeDirection?.policy ?? DirectorPolicy()
        if p.combinations.isEmpty {
            p.combinations = chain.map { $0.components(separatedBy:"+") }.filter { $0.count == 2 }
        }
        initial = p
        policy = p
        super.init()
        sheet.title = "Director profile — " + (settings.mode == 1 ? "Sequence" : "Story")
        sheet.autorecalculatesKeyViewLoop = true
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false
        let parent = sheet.contentView!
        parent.addSubview(root)
        NSLayoutConstraint.activate([root.leadingAnchor.constraint(equalTo:parent.leadingAnchor,constant:20),
                                     root.topAnchor.constraint(equalTo:parent.topAnchor,constant:18),
                                     root.trailingAnchor.constraint(equalTo:parent.trailingAnchor,constant:-20),
                                     root.bottomAnchor.constraint(equalTo:parent.bottomAnchor,constant:-18)])
        var group = root
        func row(_ views:NSView...) {
            let line = NSStackView(views:views)
            line.spacing = 10
            group.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo:root.widthAnchor).isActive = true
        }
        func title(_ s:String) -> NSTextField {
            let label = NSTextField(labelWithString:s)
            label.font = .systemFont(ofSize:13,weight:.semibold)
            return label
        }
        func button(_ title:String,_ action:Selector) -> NSButton {
            NSButton(title:title,target:self,action:action)
        }
        solo.addItems(withTitles:DirectorPolicy.Solo.allCases.map(\.rawValue))
        solo.setAccessibilityLabel("Solo close-ups in photos with interactions")
        solo.toolTip = "Only affects this subject on its own when this photo shows an interaction. Fewer is the default. Normal removes the spacing limit."
        makeTopics = keys
        for popup in [topic,style] {
            NotificationCenter.default.addObserver(self,selector:#selector(populate(_:)),
                name:NSPopUpButton.willPopUpNotification,object:popup)
        }
        timing.addItems(withTitles:DirectorPolicy.Timing.allCases.map(\.rawValue))
        if let first = styles.first { style.addItem(withTitle:first) }
        gap.addItems(withTitles:["Off","1 step","2 steps","3 steps","4 steps","5 steps"])
        for (control,name) in [(topic,"Subject"),(timing,"Placement"),(style,"Editing technique"),(gap,"Minimum topic gap")] {
            control.setAccessibilityLabel(name)
        }
        for (slider,name) in [(weight,"Subject weight"),(strength,"Technique weight")] {
            slider.setAccessibilityLabel(name)
            slider.isContinuous = true
        }
        for v in [topic,style] { v.widthAnchor.constraint(equalToConstant:188).isActive = true }
        for v in [weightLabel,strengthLabel] { v.widthAnchor.constraint(equalToConstant:50).isActive = true }
        previous.target = self
        previous.action = #selector(undoEdit)
        previous.isEnabled = prior != nil
        section.selectedSegment = 0
        section.setEnabled(review != nil,forSegment:3)
        section.target = self
        section.action = #selector(selectSection)
        section.setAccessibilityLabel("Profile settings")
        row(section,NSView(),both)
        for panel in [direction,subjects,techniques] {
            panel.orientation = .vertical
            panel.spacing = 10
            panel.alignment = .leading
            root.addArrangedSubview(panel)
        }
        group = direction
        func heading(_ text:String) {
            let line = NSBox()
            line.boxType = .separator
            let label = title(text)
            label.textColor = .secondaryLabelColor
            row(label,line)
        }
        func caption(_ name:String) -> NSTextField {
            let label = title(name)
            label.widthAnchor.constraint(equalToConstant:102).isActive = true
            return label
        }
        heading("Shot selection")
        priority.addItems(withTitles:ContextSettings.Direction.Profile.allCases.map(\.rawValue))
        priority.item(at:0)?.title = "Default"
        priority.lastItem?.toolTip = "Favor strong compositions, clear details and dramatic reveals."
        priority.setAccessibilityLabel("Selection priority")
        priority.target = self
        priority.action = #selector(tune(_:))
        mix.addItems(withTitles:ContextSettings.Mix.allCases.map(\.rawValue))
        accent.addItems(withTitles:ContextSettings.Accent.allCases.map(\.rawValue))
        for (menu,name) in [(mix,"Mix"),(accent,"Focus")] {
            menu.setAccessibilityLabel(name)
            menu.target = self
            menu.action = #selector(playbackChanged(_:))
        }
        row(caption("Prioritize"),priority,NSView(),title("Mix"),mix,title("Focus"),accent)
        for (slider,name,value,help) in [(detail,"Detail",detailValue,"Explore more angles and close-ups."),
                                            (creativity,"Creativity",creativityValue,"Vary combinations, series and framing.")] {
            slider.setAccessibilityLabel(name)
            slider.toolTip = help
            slider.target = self
            slider.action = #selector(tune(_:))
            slider.isContinuous = true
            let label = title(name)
            label.widthAnchor.constraint(equalToConstant:102).isActive = true
            value.widthAnchor.constraint(equalToConstant:48).isActive = true
            value.alignment = .right
            value.font = .monospacedDigitSystemFont(ofSize:13,weight:.medium)
            row(label,slider,value)
        }
        heading("Framing")
        for (control,name) in [(closeRate,"Close-ups"),(nativeRate,"Extreme"),(motion,"Camera"),(pace,"Pace")] {
            control.target = self
            control.action = #selector(playbackChanged(_:))
            control.setAccessibilityLabel(name)
        }
        nativeRate.toolTip = "Frequency of inserts near 100% on clear subjects"
        row(caption("Close-ups"),closeRate,NSView(),title("Extreme"),nativeRate)
        rateNote.font = .systemFont(ofSize:12)
        rateNote.textColor = .secondaryLabelColor
        row(rateNote,NSView())
        qualityGuard.addItems(withTitles:DetailLimit.Level.allCases.map(\.rawValue))
        zoomCeiling.addItems(withTitles:DetailLimit.Ceiling.allCases.map(\.title))
        for (menu,name) in [(qualityGuard,"Zoom guard"),(zoomCeiling,"Pixel limit")] {
            menu.setAccessibilityLabel(name)
            menu.target = self
            menu.action = #selector(qualityChanged)
        }
        qualityGuard.toolTip = "Reduce automatic magnification when softness, grain, halos or compression are visible."
        zoomCeiling.toolTip = "100% aims for one display pixel per source pixel. The frame still fills its cell."
        row(caption("Zoom guard"),qualityGuard,NSView(),title("Pixel limit"),zoomCeiling)
        heading("Automatic playback")
        row(caption("Camera"),motion,NSView(),title("Pace"),pace)
        let noteMotion = NSTextField(labelWithString:"Focus moves toward one subject. Explore can continue to a second subject.")
        noteMotion.textColor = .secondaryLabelColor
        noteMotion.font = .systemFont(ofSize:12)
        row(noteMotion,NSView())
        group = subjects
        row(title("Subject"),topic,title("Priority"),weight,weightLabel)
        row(title("Placement"),timing,NSView(),title("Minimum topic gap"),gap)
        row(title("Solo close-ups"),solo,NSTextField(labelWithString:"When this photo shows an interaction"),NSView())
        row(pairs,face,NSView())
        group = techniques
        row(title("Technique"),style,title("Frequency"),strength,strengthLabel)
        row(triples,mirror,NSView())
        let note = NSTextField(labelWithString:"Mirroring applies only to the side panels of triptychs.")
        note.textColor = .secondaryLabelColor
        row(note,NSView())
        group = root
        let divider = NSBox()
        divider.boxType = .separator
        root.addArrangedSubview(divider)
        divider.widthAnchor.constraint(equalTo:root.widthAnchor).isActive = true
        for v in [topic,solo,timing,style,gap,weight,strength,pairs,face,triples,mirror] as [NSControl] {
            v.target = self
            v.action = #selector(update(_:))
        }
        for (name,width) in [("Name",240),("Weight",100),("Placement",150),("Solo",115)] {
            let column = NSTableColumn(identifier:.init(name))
            column.title = name
            column.width = CGFloat(width)
            weights.addTableColumn(column)
        }
        weights.usesAlternatingRowBackgroundColors = true
        weights.allowsColumnReordering = false
        weights.rowHeight = 24
        weights.dataSource = self
        weights.delegate = self
        list.documentView = weights
        list.hasVerticalScroller = true
        list.borderType = .bezelBorder
        root.addArrangedSubview(list)
        list.widthAnchor.constraint(equalTo:root.widthAnchor).isActive = true
        list.heightAnchor.constraint(greaterThanOrEqualToConstant:140).isActive = true
        reviewBox.orientation = .vertical
        reviewBox.alignment = .leading
        root.addArrangedSubview(reviewBox)
        group = reviewBox
        tabs.target = self
        tabs.action = #selector(selectTab)
        earlier.target = self
        earlier.action = #selector(back)
        later.target = self
        later.action = #selector(forward)
        earlier.isHidden = true
        later.isHidden = true
        tabs.selectedSegment = 1
        row(tabs,NSView(),pages,earlier,later)
        summary.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        reviewBox.addArrangedSubview(summary)
        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        output.isEditable = false
        output.isVerticallyResizable = true
        output.autoresizingMask = [.width]
        output.textContainer?.widthTracksTextView = true
        output.textContainerInset = NSSize(width:8,height:8)
        output.font = .monospacedSystemFont(ofSize:12,weight:.regular)
        scroll.documentView = output
        reviewBox.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo:root.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant:140).isActive = true

        let cancel = button("Cancel",#selector(cancel)), commit = button("Apply",#selector(commitDraft))
        cancel.keyEquivalent = "\u{1b}"
        commit.keyEquivalent = "\r"
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize:12)
        group = root
        selectSection()
        root.addArrangedSubview(hint)
        row(previous,button("Reset draft",#selector(reset)),NSView(),cancel,commit)
        refresh()
    }

    private var prior:DirectorPolicy? {
        settings.mode == 1 ? settings.direction?.previousWindowEditing : settings.direction?.previousEditing
    }
    private var proposed:ContextSettings {
        var s = settings
        var d = s.direction ?? s.inheritedDirection
        if policy != initial || both.state == .on {
            d.apply(policy,window:s.mode == 1,both:both.state == .on)
        }
        s.direction = d
        return s
    }
    @objc func selectSection() {
        let page = section.selectedSegment
        for (index,panel) in [direction,subjects,techniques].enumerated() {
            panel.isHidden = page != index
            panel.setAccessibilityHidden(panel.isHidden)
        }
        let editing = page == 1 || page == 2
        let height:CGFloat = page == 0 ? 510 : 550
        if sheet.contentView?.bounds.height != height { sheet.setContentSize(NSSize(width:710,height:height)) }
        list.isHidden = !editing
        reviewBox.isHidden = page != 3 || review == nil
        schedule()
        both.isHidden = !editing && both.state != .on
        previous.isHidden = !editing
        if page == 0 { updateDirectionHint() } else {
            hint.stringValue = [
                "Select a subject to adjust it. At 0% it can still appear in the original photo.",
                "Select a technique to adjust its frequency. 100% is the profile default.",
                "Compare the current plan with your draft before applying it."
            ][page-1]
        }
        if editing {
            weights.tableColumns[0].title = page == 1 ? "Subject" : "Technique"
            weights.tableColumns[3].isHidden = page != 1
            weights.tableColumns[2].isHidden = page != 1
            weights.setAccessibilityLabel(page == 1 ? "Subject priorities" : "Technique frequencies")
            if page == 1, let makeTopics {
                topics = makeTopics()
                self.makeTopics = nil
                if let first = topics.first { topic.addItem(withTitle:first) }
                refresh()
            } else {
                syncList()
            }
        }
    }

    @objc private func playbackChanged(_ sender:NSControl) {
        if sender === closeRate { settings.closeRate = ContextSettings.CloseRate.allCases[closeRate.selectedSegment] }
        if sender === nativeRate { settings.nativeRate = ContextSettings.NativeRate.allCases[nativeRate.selectedSegment] }
        if sender === mix { settings.mix = ContextSettings.Mix.allCases[mix.indexOfSelectedItem] }
        if sender === accent { settings.accent = ContextSettings.Accent.allCases[accent.indexOfSelectedItem] }
        updateFraming()
        if sender === motion { settings.cameraMotion = ContextSettings.CameraMotion.allCases[motion.selectedSegment] }
        if sender === pace { settings.hold = ContextSettings.Hold.allCases[pace.selectedSegment] }
        schedule()
    }

    @objc private func qualityChanged() {
        settings.artifactLimit = DetailLimit.Level.allCases[qualityGuard.indexOfSelectedItem]
        settings.zoomCeiling = DetailLimit.Ceiling.allCases[zoomCeiling.indexOfSelectedItem]
        zoomCeiling.isEnabled = settings.artifactLimit != .off
        schedule()
    }
    @objc private func tune(_ sender:NSControl) {
        var next = settings.direction ?? settings.inheritedDirection
        next.depth = detail.integerValue
        next.creativity = creativity.integerValue
        next.profile = ContextSettings.Direction.Profile.allCases[priority.indexOfSelectedItem]
        settings.direction = next
        updateValues()
        schedule()
    }
    private func updateDirectionHint() {
        if priority.titleOfSelectedItem == ContextSettings.Direction.Profile.wow.rawValue {
            hint.stringValue = "Wow · Hold striking shots longer and favor strong framing over variety."
        } else {
            hint.stringValue = "Detail sets how many views each photo gets. Creativity varies framing and combinations."
        }
    }

    private func updateFraming() {
        let explores = settings.planningDetail.explores
        mix.isEnabled = explores
        accent.isEnabled = explores && settings.mix != .profile
        nativeRate.isEnabled = accent.isEnabled && allowsInserts
        if !allowsInserts {
            rateNote.stringValue = "Extreme inserts require automatic panels with extra close-ups enabled."
        } else if !explores {
            rateNote.stringValue = "Increase Detail above 40% to enable Mix, Focus and extreme inserts."
        } else if settings.mix == .profile {
            rateNote.stringValue = "Choose Balanced or More variety to enable Focus and extreme inserts."
        } else {
            rateNote.stringValue = "Extreme inserts show fine detail near 100% when the source is clear enough."
        }
    }
    private func updateValues() {
        updateFraming()
        if section.selectedSegment == 0 { updateDirectionHint() }
        for (slider,label) in [(detail,detailValue),(creativity,creativityValue)] {
            label.stringValue = "\(slider.integerValue)%"
            slider.setAccessibilityValueDescription(label.stringValue)
        }
    }
    private func refresh() {
        let options = settings.activeDirection ?? settings.inheritedDirection
        closeRate.selectedSegment = ContextSettings.CloseRate.allCases.firstIndex(of:settings.closeRate) ?? 1
        nativeRate.selectedSegment = ContextSettings.NativeRate.allCases.firstIndex(of:settings.nativeRate) ?? 2
        mix.selectItem(withTitle:settings.mix.rawValue)
        accent.selectItem(withTitle:settings.accent.rawValue)
        motion.selectedSegment = ContextSettings.CameraMotion.allCases.firstIndex(of:settings.cameraMotion ?? .explore) ?? 2
        pace.selectedSegment = ContextSettings.Hold.allCases.firstIndex(of:settings.hold) ?? 1
        detail.integerValue = options.depth
        creativity.integerValue = options.creativity
        priority.selectItem(at:ContextSettings.Direction.Profile.allCases.firstIndex(of:options.profile) ?? 0)
        qualityGuard.selectItem(withTitle:(settings.artifactLimit ?? .normal).rawValue)
        zoomCeiling.selectItem(withTitle:(settings.zoomCeiling ?? .automatic).title)
        zoomCeiling.isEnabled = settings.artifactLimit != .off
        updateValues()
        if !list.isHidden { syncList() }
        let key = topic.titleOfSelectedItem ?? ""
        weight.integerValue = policy.weights[key] ?? 100
        strength.integerValue = policy.styles[style.titleOfSelectedItem ?? ""] ?? 100
        weightLabel.stringValue = "\(weight.integerValue)%"
        strengthLabel.stringValue = "\(strength.integerValue)%"
        solo.selectItem(withTitle:policy.soloRate(key).rawValue)
        timing.selectItem(withTitle:(policy.order[key] ?? .any).rawValue)
        gap.selectItem(at:max(0,min(5,policy.gap)))
        for (button,on) in [(pairs,policy.pairs),(face,policy.pairedFace),(triples,policy.triples),(mirror,policy.wings)] {
            button.state = on ? .on : .off
        }
    }
    @objc func update(_ sender:NSControl) {
        if sender === topic || sender === style {
            if sender === topic { topicRow = topic.indexOfSelectedItem }
            else { styleRow = style.indexOfSelectedItem }
            refresh()
            return
        }
        if sender === solo, let key = topic.titleOfSelectedItem,
           let title = solo.titleOfSelectedItem, let value = DirectorPolicy.Solo(rawValue:title) {
            var rates = policy.solo ?? [:]
            rates[key] = value == .fewer ? nil : value
            policy.solo = rates.isEmpty ? nil : rates
        }
        if sender === weight || sender === timing, let key = topic.titleOfSelectedItem {
            policy.weights[key] = weight.integerValue == 100 ? nil : weight.integerValue
            policy.order[key] = DirectorPolicy.Timing.allCases[timing.indexOfSelectedItem]
        }
        if sender === strength, let key = style.titleOfSelectedItem { policy.styles[key] = strength.integerValue }
        policy.gap = gap.indexOfSelectedItem
        policy.pairs = pairs.state == .on
        policy.triples = triples.state == .on
        policy.wings = mirror.state == .on
        policy.pairedFace = face.state == .on
        weightLabel.stringValue = "\(weight.integerValue)%"
        strengthLabel.stringValue = "\(strength.integerValue)%"
        if weights.selectedRow >= 0 {
            weights.reloadData(forRowIndexes:IndexSet(integer:weights.selectedRow),columnIndexes:IndexSet(1...3))
        }
        schedule()
    }
    private func schedule() {
        preview?.cancel()
        guard section.selectedSegment == 3 else { return }
        if baseline == nil, let review {
            let original = original
            baseline = Task { try await review.render(original) }
        }
        guard let review, let baseline else {
            summary.stringValue = "Open a sequence to preview this profile."
            return
        }
        summary.stringValue = "Comparing plans…"
        let next = proposed
        preview = Task { [weak self] in
            do {
                try await Task.sleep(for:.milliseconds(140))
                let old = try await baseline.value
                try Task.checkCancellation()
                let value = try await review.compare(old,next)
                guard let self, !Task.isCancelled else { return }
                result = value
                summary.stringValue = value.summary
                selectTab()
            } catch {
                if !Task.isCancelled { self?.summary.stringValue = "Preview unavailable" }
            }
        }
    }
    @objc private func back() { start = max(0,start-80); draw() }
    @objc private func forward() { start += 80; draw() }
    @objc private func selectTab() { start = 0; draw() }
    private func draw() {
        guard let result else { return }
        let lines = [result.changes,result.photos,result.counts][tabs.selectedSegment]
        start = min(start,max(0,lines.count-1)/80*80)
        let end = min(lines.count,start+80)
        earlier.isHidden = lines.count <= 80
        later.isHidden = lines.count <= 80
        earlier.isEnabled = start > 0
        later.isEnabled = end < lines.count
        pages.stringValue = lines.count <= 80 ? "" : "\(start+1)–\(end) of \(lines.count)"
        output.string = lines.isEmpty ? "No changes in this selection." : lines[start..<end].joined(separator:"\n\n")
        output.scrollToBeginningOfDocument(nil)
    }
    @objc private func undoEdit() { if let prior { policy = prior; refresh(); schedule() } }
    @objc private func reset() { settings = original; both.state = .off; policy = initial; refresh(); schedule() }
    @objc func cancel() { preview?.cancel(); baseline?.cancel(); sheet.sheetParent?.endSheet(sheet) }
    @objc func commitDraft() { apply(proposed); cancel() }
}

extension DirectorEditor:NSTableViewDataSource,NSTableViewDelegate {
    private var menu:NSPopUpButton { section.selectedSegment == 1 ? topic : style }

    private var rows:[String] { menu === topic ? topics : styles }

    @objc private func populate(_ notification:Notification) {
        guard let popup = notification.object as? NSPopUpButton else { return }
        let choices = popup === topic ? topics : styles
        guard choices.count > popup.numberOfItems else { return }
        // Add directly to the menu. NSPopUpButton.addItems also searches for
        // duplicate titles for every insert, even with a unique row model.
        popup.removeAllItems()
        for title in choices { popup.menu?.addItem(withTitle:title,action:nil,keyEquivalent:"") }
        popup.selectItem(at:popup === topic ? topicRow : styleRow)
    }

    private func syncList() {
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }
        let index = menu === topic ? topicRow : styleRow
        weights.reloadData()
        if rows.indices.contains(index) {
            weights.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
            weights.scrollRowToVisible(index)
        }
    }

    func numberOfRows(in tableView:NSTableView) -> Int { rows.count }

    func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int) -> NSView? {
        guard let column = tableColumn, rows.indices.contains(row) else { return nil }
        let key = rows[row]
        let label = tableView.makeView(withIdentifier:column.identifier,owner:nil) as? NSTextField
            ?? NSTextField(labelWithString:"")
        label.identifier = column.identifier
        label.lineBreakMode = .byTruncatingTail
        let value = (section.selectedSegment == 1 ? policy.weights[key] : policy.styles[key]) ?? 100
        switch column.identifier.rawValue {
        case "Weight":
            label.stringValue = "\(value)%"
            label.font = .monospacedDigitSystemFont(ofSize:13,weight:value == 100 ? .regular : .semibold)
            label.textColor = value == 100 ? .secondaryLabelColor : .controlAccentColor
        case "Solo": label.stringValue = policy.soloRate(key).rawValue
        case "Placement": label.stringValue = (policy.order[key] ?? .any).rawValue
        default: label.stringValue = key
        }
        return label
    }

    func tableViewSelectionDidChange(_ notification:Notification) {
        let row = weights.selectedRow
        guard !syncing, !list.isHidden, rows.indices.contains(row) else { return }
        syncing = true
        if menu === topic { topicRow = row } else { styleRow = row }
        if menu.numberOfItems == rows.count { menu.selectItem(at:row) }
        else { menu.item(at:0)?.title = rows[row]; menu.synchronizeTitleAndSelectedItem() }
        refresh()
        syncing = false
    }
}
