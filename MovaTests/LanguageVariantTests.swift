import Testing
import Foundation
@testable import Mova

@Suite struct LanguageVariantTests {
    let supported = ["en-US", "en-GB", "hi-IN", "zh-Hans-CN", "zh-Hant-TW", "pt-BR", "pt-PT"].map { Locale.Language(identifier: $0) }

    @Test func plainEnglishIncludesBothRegions() {
        let ids = LanguageVariants.variants(of: Locale.Language(identifier: "en"), in: supported).map(\.maximalIdentifier)
        #expect(ids.first == "en-Latn-US")
        #expect(ids.contains("en-Latn-GB"))
        #expect(ids.count == 2)
    }

    @Test func explicitRegionStaysThatRegion() {
        let ids = LanguageVariants.variants(of: Locale.Language(identifier: "en-GB"), in: supported).map(\.maximalIdentifier)
        #expect(ids == ["en-Latn-GB"])
    }

    @Test func chineseScriptsAreNotMixed() {
        let ids = LanguageVariants.variants(of: Locale.Language(identifier: "zh-Hans"), in: supported).map(\.maximalIdentifier)
        #expect(!ids.contains { $0.contains("Hant") })
    }

    @Test func otherLanguagesAreExcluded() {
        let ids = LanguageVariants.variants(of: Locale.Language(identifier: "hi"), in: supported).map(\.maximalIdentifier)
        #expect(ids == ["hi-Deva-IN"])
    }
}
