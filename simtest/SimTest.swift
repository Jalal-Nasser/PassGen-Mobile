import XCTest

@_silgen_name("notify_post") @discardableResult
func postDarwinNotification(_ name: UnsafePointer<CChar>) -> UInt32

final class SimTest: XCTestCase {
    let passgen = XCUIApplication(bundleIdentifier: "com.mdeploy.passgen")
    let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
    let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let master = "Correct-Horse-9"
    var shotIndex = 0
    var out: String { ProcessInfo.processInfo.environment["SHOTS"] ?? "/tmp/shots" }
    var variant: String { ProcessInfo.processInfo.environment["VARIANT"] ?? "fixed" }

    func shot(_ name: String) {
        shotIndex += 1
        let image = XCUIScreen.main.screenshot().image
        let size = CGSize(width: 130, height: 130 * image.size.height / image.size.width)
        let small = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        try? small.jpegData(compressionQuality: 0.6)?.write(to: URL(fileURLWithPath: String(format: "%@/%02d-%@.jpg", out, shotIndex, name)))
        print("SHOT \(shotIndex) \(name)")
    }
    func dump(_ app: XCUIApplication, _ why: String) {
        print("DUMP-BEGIN \(why)\n\(app.debugDescription)\nDUMP-END")
    }
    func faceMatch() {
        postDarwinNotification("com.apple.BiometricKit_Sim.pearl.match")
    }
    @discardableResult
    func tap(_ element: XCUIElement, _ app: XCUIApplication, timeout: Double = 8, _ name: String) -> Bool {
        guard element.waitForExistence(timeout: timeout) else {
            print("MISSING \(name)"); shot("missing-\(name)"); dump(app, name); return false
        }
        element.tap(); return true
    }
    func allowFaceIDPromptIfAny() {
        for host in [springboard] {
            for label in ["OK", "Allow"] {
                let button = host.alerts.buttons[label]
                if button.exists { button.tap(); print("ALLOWED FaceID permission in \(label)"); return }
            }
        }
    }

    func testFlow() throws {
        continueAfterFailure = true
        // 1. App: create the vault, accept Face ID, add accounts
        passgen.launch()
        tap(passgen.buttons["Skip"], passgen, timeout: 15, "skip")
        let field = passgen.secureTextFields.firstMatch
        XCTAssertTrue(tap(field, passgen, "master"))
        field.typeText(master)
        tap(passgen.buttons["Create Vault"], passgen, "create")
        shot("after-create")
        if !variant.hasPrefix("nobio") {
            tap(passgen.alerts.buttons["Turn On"], passgen, "turn-on-faceid")
            sleep(1); shot("faceid-on")
            tap(passgen.alerts.buttons["OK"], passgen, "faceid-on-ok")
        }
        addEntry(name: "GitHub Test", user: "jalal-test", password: "Pw-GitHub-1", url: "https://gist.github.com")
        addEntry(name: "Bank Test", user: "", password: "Pw-Bank-2", url: "")
        shot("vault")

        // 2. Settings: turn PassGen on for AutoFill
        settings.activate(); _ = settings.staticTexts["General"].firstMatch.waitForExistence(timeout: 60)
        if !settings.staticTexts["General"].firstMatch.exists { settings.launch() }
        tap(settings.staticTexts["General"].firstMatch, settings, "general")
        let auto = settings.staticTexts["AutoFill & Passwords"].firstMatch
        if !auto.waitForExistence(timeout: 4) { settings.swipeUp() }
        tap(auto, settings, "autofill-settings")
        sleep(1); shot("autofill-settings")
        let toggle = settings.switches.matching(NSPredicate(format: "label CONTAINS[c] 'PassGen' AND NOT label CONTAINS[c] 'website'")).firstMatch
        if toggle.waitForExistence(timeout: 5) {
            let inner = toggle.switches.firstMatch
            (inner.exists ? inner : toggle).tap()
        } else { print("MISSING toggle"); dump(settings, "toggle") }
        sleep(3); shot("after-toggle")
        for label in ["Turn On", "OK", "Continue"] where settings.alerts.buttons[label].exists { settings.alerts.buttons[label].tap() }
        sleep(1); shot("config-ui")
        if settings.buttons["Done"].waitForExistence(timeout: 40) { settings.buttons["Done"].tap(); print("CONFIG DONE tapped") } else { dump(settings, "config") }
        sleep(1); shot("after-config")

        // 3. Safari: get past its one-time tip first
        openLogin()
        dismissTip(wait: 30)
        let user = safari.webViews.textFields.firstMatch

        if variant == "quicktype" {
            openLogin()
            tap(user, safari, timeout: 40, "login-field")
            sleep(5); shot("keyboard")
            let suggestion = safari.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'jalal-test'")).firstMatch
            if suggestion.waitForExistence(timeout: 20) {
                print("QUICKTYPE suggestion: \(suggestion.label)")
                suggestion.tap()
                finish("quicktype"); report("quicktype")
            } else { print("QUICKTYPE missing") }
            openLogin()
            tap(user, safari, timeout: 40, "login-field-2")
            sleep(5)
            dismissTip(wait: 2); openPassGenList(); shot("list")
            if tap(safari.staticTexts["GitHub Test"].firstMatch, safari, timeout: 30, "github-row") {
                finish("list"); report("list")
            }
            return
        }

        openLogin()
        tap(user, safari, timeout: 40, "login-field-3")
        sleep(5)
        dismissTip(wait: 2); openPassGenList(); shot("list")
        let search = safari.searchFields.firstMatch
        if tap(search, safari, timeout: 30, "search") {
            search.typeText("bank"); sleep(2); shot("search-bank")
            print("SEARCH bank=\(safari.staticTexts["Bank Test"].exists) github=\(safari.staticTexts["GitHub Test"].exists)")
            tap(safari.staticTexts["Bank Test"].firstMatch, safari, "bank-row")
            sleep(2); shot("bank-confirm")
            tap(safari.alerts.buttons["Fill"], safari, "confirm-fill")
            finish("search"); report("search")
        }
    }

    func addEntry(name: String, user: String, password: String, url: String) {
        tap(passgen.navigationBars.buttons["Add"].exists ? passgen.navigationBars.buttons["Add"] : passgen.navigationBars.buttons.element(boundBy: passgen.navigationBars.buttons.count - 1), passgen, "add")
        func type(_ element: XCUIElement, _ text: String, _ label: String) {
            guard !text.isEmpty else { return }
            var tries = 0
            while !(element.exists && element.isHittable), tries < 5 { passgen.swipeUp(); tries += 1 }
            if tap(element, passgen, label) { element.typeText(text) }
        }
        type(passgen.textFields["Account name"], name, "name")
        type(passgen.textFields["Username"], user, "username")
        type(passgen.secureTextFields["Password"], password, "password")
        type(passgen.textFields["URL"], url, "url")
        shot("editor-\(name.prefix(4))")
        tap(passgen.navigationBars.buttons["Done"], passgen, "done")
        sleep(1)
    }
    var tipDone = false
    func dismissTip(wait: Double) {
        guard !tipDone else { return }
        let tip = safari.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'View Bookmarks'")).firstMatch
        guard tip.waitForExistence(timeout: wait) else { return }
        sleep(1)
        let frame = tip.frame
        for button in safari.buttons.matching(NSPredicate(format: "label == 'Close'")).allElementsBoundByIndex where abs(button.frame.midY - frame.minY) < 40 {
            button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); tipDone = true; print("TIP closed"); break
        }
        sleep(1); shot("tip")
    }
    func openLogin() {
        safari.terminate()
        safari.launch()
        safari.open(URL(string: "https://github.com/login")!)
        sleep(4)
        dismissTip(wait: 6)
    }
    func openPassGenList() {
        // The QuickType key when it is there, otherwise the AutoFill menu.
        let key = safari.descendants(matching: .button).matching(NSPredicate(format: "label IN {'Password Auto-fill', 'Passwords', 'AutoFill Passwords', 'AutoFill Password', 'Passwords…'} OR identifier CONTAINS[c] 'password'")).firstMatch
        if key.waitForExistence(timeout: 5) {
            print("KEY \(key.label)"); key.tap()
        } else {
            let menu = safari.descendants(matching: .any).matching(NSPredicate(format: "label == 'AutoFill'")).firstMatch
            if !menu.exists { safari.webViews.textFields.firstMatch.press(forDuration: 1.2) }
            tap(menu, safari, "autofill-menu")
            tap(safari.buttons["Passwords"].firstMatch, safari, "menu-passwords")
        }
        for _ in 0..<10 where !safari.searchFields.firstMatch.exists { sleep(2); if safari.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'PassGen' AND NOT label CONTAINS[c] 'website'")).firstMatch.exists { break } }
        shot("after-key")
        for host in [safari, springboard] {
            let provider = host.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'PassGen' AND NOT label CONTAINS[c] 'website'")).firstMatch
            if !safari.searchFields.firstMatch.exists, provider.exists { provider.tap(); print("PROVIDER tapped"); _ = safari.searchFields.firstMatch.waitForExistence(timeout: 40); break }
        }
        if !safari.searchFields.firstMatch.exists { dump(safari, "no-list") }
    }
    func filled() -> Bool {
        let pass = safari.webViews.secureTextFields.firstMatch
        guard pass.exists, let value = pass.value as? String else { return false }
        return value.count > 3 && value != "Password"
    }
    func finish(_ name: String) {
        let start = Date()
        while Date().timeIntervalSince(start) < 75 {
            sleep(3)
            shot("unlocking-\(name)")
            let prompt = safari.alerts["Enter Master Password"]
            if prompt.exists {
                print("MASTER PASSWORD PROMPT \(name): \(prompt.staticTexts.allElementsBoundByIndex.map(\.label))")
                prompt.secureTextFields.firstMatch.typeText(master)
                prompt.buttons["Unlock"].tap()
                sleep(3)
            } else {
                allowFaceIDPromptIfAny()
                faceMatch()
            }
            if filled() { break }
        }
        sleep(1); shot("after-\(name)")
    }
    func report(_ name: String) {
        let user = safari.webViews.textFields.firstMatch
        let pass = safari.webViews.secureTextFields.firstMatch
        let u = user.exists ? "\(user.value ?? "nil")" : "no-field"
        let p = pass.exists ? "\((pass.value as? String)?.count ?? -1)" : "no-field"
        print("RESULT \(variant) \(name) username=\(u) passwordLength=\(p)")
    }
}
