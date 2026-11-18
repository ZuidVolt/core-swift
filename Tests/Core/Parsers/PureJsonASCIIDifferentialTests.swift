// Tests/Core/Parsers/PureJsonASCIIDifferentialTests.swift — living proof that
// the embedded ASCII key-mapping core agrees with the Unicode implementation
// on ASCII input. Runs on hosted (the byte bodies compile on all
// configurations, so no `#if true` forcing is needed — that manual ritual is
// retired by this file). If the splitting rule ever changes, this fails until
// both implementations are updated together.
@testable import Core
import Testing

@Suite("PureJSON ASCII differential (embedded fallback vs Unicode)")
struct PureJsonASCIIDifferential {
    @Test("byte fallback agrees with Unicode implementation on ASCII")
    func asciiAgreement() throws {
        let corpus = [
            "", "a", "Z", "user_name", "myURLProperty", "my_URL_value",
            "FOO_BAR", "ALL_CAPS", "ALLCAPS", "_leading", "trailing_",
            "___", "_", "__a__b__", "a_b_c", "URL", "PDFFile", "u_rl",
            "a1_b2", "aBcDeF", "ABC_DEF_GHI", "a1B2c3", "test123Test",
            "already_snake_case", "MiXeD_CaSe_KeY", "key2_name3", "9lives",
            "_a", "a_", "A_B", "z9_8y", "a__b", "x_ijssel", "PDF",
        ]
        for key in corpus {
            #expect(PureJson.convertToSnakeCaseASCII(key) == PureJson.convertToSnakeCase(key))
            #expect(PureJson.convertFromSnakeCaseASCII(key) == PureJson.convertFromSnakeCase(key))
        }
    }

    @Test("documented divergence: non-ASCII case differs")
    func documentedDivergence() throws {
        // Embedded passes non-ASCII bytes through caseless; hosted applies
        // Unicode case properties. The divergence is about more than case
        // mapping: an uppercase non-ASCII letter (É) opens a word boundary
        // hosted but not embedded (`aÉb_Cd` → `a_éb__cd` vs `aÉb__cd`).
        // Both directions pinned here so the divergence can only change
        // deliberately.
        #expect(PureJson.convertToSnakeCaseASCII("École") == "École")
        #expect(PureJson.convertToSnakeCase("École") == "école")
        #expect(PureJson.convertFromSnakeCaseASCII("ÉCOLE_TEST") == "ÉcoleTest")
        #expect(PureJson.convertFromSnakeCase("ÉCOLE_TEST") == "écoleTest")
        #expect(PureJson.convertToSnakeCaseASCII("aÉb_Cd") == "aÉb__cd")
        #expect(PureJson.convertToSnakeCase("aÉb_Cd") == "a_éb__cd")
    }
}
