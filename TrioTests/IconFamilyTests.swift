import Testing
@testable import Trio

@Suite("App icon families") struct IconFamilyTests {
    @Test("Every icon is in exactly one family, so the picker shows it once") func everyIconOnce() {
        let listed = IconFamily.allCases.flatMap(\.icons)
        #expect(listed.count == Icon_.allCases.count)
        #expect(Set(listed) == Set(Icon_.allCases))
    }
}
