import Foundation
import Testing
@testable import SquadsMac

@Suite("Sign in")
struct SignInTests {
    @Test("the device code line carries the code and the page")
    func readsTheCode() throws {
        let line = #"{"event":"device_code","user_code":"H7KQ2XJYN","verification_url":"https://microsoft.com/devicelogin","expires_in":900}"#
        let event = try #require(LoginEvent.decode(line))
        #expect(event == .code(DeviceCode(user: "H7KQ2XJYN", url: "https://microsoft.com/devicelogin")))
    }

    @Test("the token being stored ends the login")
    func readsTheEnd() {
        #expect(LoginEvent.decode(#"{"event":"authenticated"}"#) == .authenticated)
    }

    /// The CLI puts tracing warnings on stdout, and a login half told is no
    /// use: the window has nothing to show without both fields.
    @Test("anything that is not an event is skipped")
    func skipsTheRest() {
        #expect(LoginEvent.decode("  INFO squads_cli: starting") == nil)
        #expect(LoginEvent.decode(#"{"event":"message","chat_id":"19:x"}"#) == nil)
        #expect(LoginEvent.decode(#"{"event":"device_code","user_code":"A"}"#) == nil)
    }

    @Test("a login that printed no code names the version that can")
    func explainsAnOlderCLI() {
        #expect(SignIn.reason(0, "").contains("0.5.0"))
        #expect(
            SignIn.reason(1, "Error: Authentication timed out. Please try again.")
                == "Authentication timed out. Please try again."
        )
        // The update nag is on stderr of every run and is never the reason.
        #expect(SignIn.reason(1, "Update available: 0.6.0\nError: no network\n") == "no network")
    }
}
