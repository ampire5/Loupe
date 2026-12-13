package enum NightPagePolicy {
    package static func keepOriginal(protected: Bool, containsPhoto: Bool, certain: Bool) -> Bool {
        protected && (containsPhoto || !certain)
    }
}
