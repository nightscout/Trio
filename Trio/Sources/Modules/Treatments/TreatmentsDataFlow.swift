enum Treatments {
    enum Config {}
}

protocol TreatmentsProvider: Provider {
    func getPumpSettings() async -> PumpSettings
    /// Throws rather than return other values when the stored ones cannot be read.
    func getTherapySettings() throws -> TrioTherapyProfile
}
