import Testing
@testable import Trio

@Suite("App icon designs") struct IconDesignTests {
    @Test("The picker shows every icon once: no two of a design share a style") func everyIconOnce() {
        let listed = IconDesign.allCases.flatMap(\.icons)
        #expect(listed.count == Icon_.allCases.count)
        #expect(Set(listed) == Set(Icon_.allCases))
    }

    @Test("A style a design doesn't have shows the design's first icon") func missingStyle() {
        #expect(IconDesign.catWithPod.icon(preferring: .color) == .catWithPod)
        #expect(IconDesign.catWithPod.icon(preferring: .dark) == .catWithPodWhite)
        #expect(IconDesign.diabeetus.icon(preferring: .liquidGlass) == .wilford)
    }
}
