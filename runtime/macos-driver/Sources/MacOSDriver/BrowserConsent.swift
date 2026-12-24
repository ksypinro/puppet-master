import CoreFoundation
import Foundation

/// Asks the person at the Mac to approve a browser step. The answer never travels through the
/// request, so the assistant that asked for the step cannot give it.
enum BrowserConsent {
    /// Injected by tests. Production always uses the system alert.
    typealias Prompt = (String) -> Bool

    static func require(_ message: String, environment: [String: String] = ProcessInfo.processInfo.environment,
                        prompt: Prompt = systemAlert) throws {
        // Unattended runs can refuse without showing an alert. There is no setting that approves.
        if environment["MACOS_DRIVER_BROWSER_CONSENT"] == "deny" {
            throw DriverError(code: "USER_APPROVAL_UNAVAILABLE", message: "This step needs the user's approval, and approval prompts are turned off here.")
        }
        guard prompt(message) else {
            throw DriverError(code: "USER_DECLINED", message: "The user did not approve this step. Do not try it another way; ask what they want instead.")
        }
    }

    /// "Don't Allow" is the default button, so a stray Return key cannot approve.
    private static func systemAlert(_ message: String) -> Bool {
        var response: CFOptionFlags = 0
        let status = CFUserNotificationDisplayAlert(55, CFOptionFlags(kCFUserNotificationCautionAlertLevel), nil, nil, nil,
            "Allow this browser step?" as CFString, message as CFString,
            "Don’t Allow" as CFString, "Allow" as CFString, nil, &response)
        return approved(status: status, response: response)
    }

    /// Only the "Allow" button approves. A timeout, a failure to show the alert and the default button do not.
    static func approved(status: Int32, response: CFOptionFlags) -> Bool {
        status == 0 && response & 0x3 == CFOptionFlags(kCFUserNotificationAlternateResponse)
    }
}

/// How core browsing is journaled. A page that does not load, a crash or a lost reply must never
/// block later work: there is no recovery command for browser steps, so the record says that input
/// may have been sent, and the assistant is told to look before it tries again.
enum CoreBrowsing {
    static let unverified = "dispatched_not_verified"
    static let mutations: Set<String> = ["browser.launch", "browser.sites.allow", "browser.navigate", "browser.tabs.create",
                                         "browser.tabs.close", "browser.pointer", "browser.keys", "browser.fill"]

    static func failure(_ error: Error) -> (dispatch: String, outcome: String, reported: Error) {
        guard let known = error as? DriverError else { return ("may_have_dispatched", unverified, error) }
        if known.dispatch == "not_dispatched" { return ("not_dispatched", "failed_before_dispatch", known) }
        return ("may_have_dispatched", unverified, DriverError(code: known.code,
            message: known.message + " Input may have reached the page: look at it before trying again.", dispatch: "may_have_dispatched"))
    }
}
