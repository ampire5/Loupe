import LoupeDirector

typealias DirectorPolicy = LoupeDirector.DirectorPolicy

extension ContextSettings.Direction {
    var policy:DirectorPolicy { editing ?? DirectorPolicy(weights:priorities) }
    mutating func apply(_ next:DirectorPolicy, window:Bool, both:Bool) {
        let old = editing ?? DirectorPolicy(weights:priorities)
        let prior = windowEditing ?? old
        if window || both { previousWindowEditing = prior; windowEditing = next }
        else { windowEditing = prior }
        if !window || both { previousEditing = old; editing = next; priorities = next.weights }
    }
}

extension SequenceLabPlan.Beat {
    var directorStyle:DirectorPolicy.Style {
        if layout.isFilm { return .theme }
        if panels.count >= 4 { return .puzzle }
        if panels.count == 3 { return .angles }
        if layout.overlay || nativeCell != nil { return .reveal }
        switch phraseRole {
        case .rhyme: return .rhyme
        case .answer: return .dialogue
        case .echo: return .reprise
        case .double: return .counter
        case .variation: return .variation
        case .rest: return .bridge
        default: break
        }
        switch cut {
        case .series: return .theme
        case .preview: return .bridge
        case .arrival: return .rise
        default: return panels.count > 1 ? .contrast : .variation
        }
    }
}
