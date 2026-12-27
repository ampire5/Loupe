import Foundation
import LoupeDirector

typealias DirectorExample = LoupeDirector.DirectorExample
typealias DirectorTaste = LoupeDirector.DirectorTaste

extension DirectorExample {
    struct Book {
        let profile: String
        let defaults: UserDefaults
        private var key: String { "director.examples.v1." + profile }
        var examples: [DirectorExample] {
            guard let data = defaults.data(forKey:key) else { return [] }
            return (try? JSONDecoder().decode([DirectorExample].self,from:data)) ?? []
        }

        @discardableResult
        func toggle(_ reason: Reason, for example: DirectorExample) -> Bool {
            var list = examples
            var entry = example
            if let i = list.firstIndex(where:{ $0.matches(example) }) { entry = list.remove(at:i) }
            let added = !entry.reasons.contains(reason)
            if added { entry.reasons.append(reason) }
            else { entry.reasons.removeAll { $0 == reason } }
            if !entry.reasons.isEmpty { list.append(entry) }
            if let data = try? JSONEncoder().encode(list) { defaults.set(data,forKey:key) }
            return added
        }
    }
}

extension DirectorTaste {
    static func load(_ profile:String,mode:Int) -> Self {
        Self(DirectorExample.Book(profile:profile,defaults:Settings.detectorStore()).examples,mode:mode)
    }
}
