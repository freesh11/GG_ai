import XCTest

final class UITests: XCTestCase {
    let app = XCUIApplication()
    static var n = 0

    override func setUp() {
        continueAfterFailure = true
        addUIInterruptionMonitor(withDescription: "system") { a in
            for t in ["Allow", "OK"] where a.buttons[t].exists { a.buttons[t].tap(); return true }
            return false
        }
        app.launch()
        unlock()
    }

    func unlock() {
        guard app.buttons["="].waitForExistence(timeout: 15) else { note("no calculator"); return }
        if UITests.n == 0 { shot("calculator") }
        for k in ["2", "2", "2", "1", "="] { app.buttons[k].tap() }
        sleep(2)
        if app.buttons["="].exists, app.buttons["Calculator mode"].exists {
            if app.buttons["AC"].exists { app.buttons["AC"].tap() }
            for k in ["0", "1", "2", "3", "="] { app.buttons[k].tap() }
            sleep(2)
        }
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if sb.buttons["Allow"].waitForExistence(timeout: 2) { sb.buttons["Allow"].tap() }
        sleep(1)
    }

    func open(_ who: String) {
        let e = app.staticTexts[who].firstMatch
        for _ in 0..<3 where !(e.exists && e.isHittable) { app.swipeUp() }
        tap(e, who); sleep(2)
    }
    func note(_ s: String) { print("NOTE \(String(format: "%.2f", Date().timeIntervalSince1970)) \(name): \(s)") }
    func shot(_ s: String) {
        UITests.n += 1
        let dev = ProcessInfo.processInfo.environment["SHOTS"] ?? "x"
        let f = "/tmp/shots/\(dev)-\(String(format: "%02d", UITests.n))-\(s).png"
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: f))
    }
    @discardableResult func tap(_ e: XCUIElement, _ what: String) -> Bool {
        guard e.waitForExistence(timeout: 5) else { note("missing: \(what)"); shot("missing-\(what.prefix(20).replacingOccurrences(of: "/", with: "-"))"); return false }
        if e.isHittable { e.tap() } else { note("not hittable: \(what)"); e.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap() }
        usleep(900_000)
        return true
    }
    func tab(_ t: String) { tap(app.buttons.matching(identifier: t).allElementsBoundByIndex.last ?? app.buttons[t], "tab \(t)") }
    func bottom(_ times: Int) { for _ in 0..<times { app.swipeUp(velocity: .fast) }; sleep(1) }

    func test1Chats() {
        shot("chats")
        note("bar chats \(app.buttons["Settings"].frame) window \(app.windows.firstMatch.frame)")
        bottom(3); shot("chats-bottom")
        app.swipeDown(); app.swipeDown()
        let f = app.textFields["Search characters"]
        if tap(f, "search") { f.typeText("ri"); sleep(1); shot("search-typing"); f.typeText("zzzz"); sleep(1); shot("search-none") }
        app.terminate(); app.launch(); unlock()
        app.staticTexts["Vera"].firstMatch.press(forDuration: 1.2); sleep(1); shot("row-menu")
        if app.buttons["Edit"].exists {
            tap(app.buttons["Edit"], "Edit"); shot("editor-top")
            app.swipeUp(); sleep(1); shot("editor-mid"); bottom(3); shot("editor-bottom")
            tap(app.buttons["Cancel"], "Cancel")
        }
        tap(app.buttons["Add character"], "add"); shot("add-menu")
    }

    func test2Chat() {
        open("Riley"); shot("chat-end")
        app.swipeDown(); app.swipeDown(); sleep(1); shot("chat-scrolled-up")
        app.swipeUp(); app.swipeUp(); app.swipeUp(); sleep(1)
        let box = app.textViews["Message"].exists ? app.textViews["Message"] : app.textFields["Message"]
        tap(box, "message box"); sleep(1); shot("chat-keyboard")
        box.typeText("hey are you home? this is a longer message so the field has to grow to several lines and we can see if it still looks right"); shot("chat-long-input")
        tap(app.buttons["Send"], "Send"); shot("chat-waiting"); sleep(3); shot("chat-streaming"); sleep(5); shot("chat-replied")
        tap(app.buttons["Reroll"], "Reroll"); sleep(8); shot("chat-rerolled")
        tap(app.buttons["Previous version"], "prev"); shot("chat-prev")
        // New chat while a reply is being written
        tap(app.buttons["Reroll"], "Reroll2")
        tap(app.buttons["Chat options"], "options"); shot("chat-menu")
        tap(app.buttons["New chat"], "New chat"); shot("newchat-confirm")
        tap(app.buttons["Clear this chat"], "Clear"); sleep(8); shot("newchat-after")
        tap(app.buttons["Chat options"], "options"); tap(app.buttons["Author's note"], "note"); shot("authors-note")
        tap(app.buttons["Cancel"], "Cancel")
        app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'controller'")).firstMatch.press(forDuration: 1.2); sleep(1); shot("message-menu")
        if app.buttons["Edit"].exists { tap(app.buttons["Edit"], "Edit"); shot("edit-message"); tap(app.buttons["Cancel"], "Cancel") }
        tap(app.navigationBars.buttons.firstMatch, "back"); shot("back-from-chat")
        if !app.buttons["Discover"].exists { note("tab bar missing after chat") }
    }

    func test3bFeatures() {
        open("Riley")
        tap(box, "box"); box.typeText("hey"); tap(app.buttons["Send"], "send"); sleep(8)
        tap(app.buttons["Thumbs down"], "thumbs"); shot("thumbs-menu"); tap(app.buttons["Repeated ending"], "reason"); shot("thumbs-saved"); tap(app.buttons["OK"], "ok")
        tap(app.buttons["Chat options"], "options"); shot("new-chat-menu")
        tap(app.buttons["Memory"], "Memory"); shot("memory-empty")
        tap(app.buttons["Add a moment"], "add moment")
        let f = app.textFields["What happened"].exists ? app.textFields["What happened"] : app.textViews["What happened"]
        tap(f, "moment"); f.typeText("Alex promised to do the dishes"); shot("memory-moment"); tap(app.buttons["Save"], "save")
        tap(app.buttons["Chat options"], "options"); tap(app.buttons["Memory"], "Memory"); shot("memory-kept"); tap(app.buttons["Cancel"], "cancel")
        app.swipeDown(); sleep(1)
        app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'controller'")).firstMatch.press(forDuration: 1.2); sleep(1); shot("long-press")
        if tap(app.buttons["Branch from here"], "branch") {
            shot("branched")
            tap(app.buttons["Chat options"], "options"); tap(app.buttons["Saved paths"], "paths"); shot("saved-paths")
            tap(app.buttons.containing(NSPredicate(format: "label CONTAINS 'messages:'")).firstMatch, "path"); shot("switched-back")
        }
        tap(app.navigationBars.buttons.firstMatch, "back"); tab("Settings")
        var k = 0; while !(app.buttons["Share reply feedback"].exists && app.buttons["Share reply feedback"].isHittable) && k < 10 { app.swipeUp(velocity: .slow); k += 1 }
        shot("share-feedback")
    }

    var box: XCUIElement { app.textViews["Message"].exists ? app.textViews["Message"] : app.textFields["Message"] }
    func home() { XCUIDevice.shared.press(.home); sleep(2); app.activate(); sleep(1) }

    func test2bTypingAndDraft() {
        tap(app.staticTexts["Vera"].firstMatch, "Vera"); sleep(1); tap(box, "box"); sleep(1)
        note("TYPING START"); box.typeText("this is a draft that must survive the lock"); note("TYPING END"); sleep(1)
        home(); unlock(); shot("draft-after-lock")
        note("draft kept: \((box.value as? String) ?? "nil")")
    }

    func test1cScrollUpDuringReply() {
        open("Riley"); shot("opened-at-bottom")
        tap(app.buttons["Reroll"], "Reroll"); sleep(2); app.swipeDown(); usleep(500_000); shot("reading-back-1"); sleep(2); shot("reading-back-2")
        sleep(6); shot("reading-back-3-done")
        app.swipeUp(); app.swipeUp(); sleep(1); shot("reading-back-4-bottom")
    }

    func test2dEditorKeepsEdits() {
        app.staticTexts["Vera"].firstMatch.press(forDuration: 1.2); sleep(1); tap(app.buttons["Edit"], "Edit")
        let name = app.textFields["Name"]; tap(name, "Name"); name.typeText("nica"); home(); unlock()
        app.staticTexts["Vera"].firstMatch.press(forDuration: 1.2); sleep(1); tap(app.buttons["Edit"], "Edit"); shot("editor-restored")
        note("name after lock: \((app.textFields["Name"].value as? String) ?? "nil")")
        bottom(3); tap(app.buttons["Add lorebook entry"], "add lore"); sleep(1); shot("lore-added")
        let e = app.staticTexts["keyword"].firstMatch.exists ? app.staticTexts["keyword"].firstMatch : app.buttons["keyword"].firstMatch
        tap(e, "keyword row"); sleep(1); bottom(1)
        let keys = app.textFields["Keys, comma separated"].firstMatch
        if tap(keys, "keys") { keys.typeText(", second, third"); sleep(1); shot("lore-keys"); note("keys: \((keys.value as? String) ?? "nil")") }
        tap(app.buttons["Cancel"], "Cancel"); shot("editor-cancelled")
    }

    func test9ZeroCode() {
        tab("Settings")
        let code = app.textFields["Unlock code"]
        var k = 0; while !(code.exists && code.isHittable) && k < 8 { app.swipeUp(velocity: .slow); k += 1 }
        tap(code, "Unlock code"); code.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "0123"); sleep(1); shot("code-changed")
        app.terminate(); app.launch(); sleep(2)
        for k in ["0", "1", "2", "3", "="] { app.buttons[k].tap() }
        sleep(2); shot("zero-code"); note("opened with 0123: \(app.buttons["Discover"].exists)")
        app.terminate()
    }

    func test1bTabs() {
        for t in ["Discover", "Computer", "Models", "Settings", "Chats", "Models", "Settings", "Computer", "Chats"] { note("TAB \(t)"); tab(t) }
    }

    func test3Discover() { tab("Discover"); sleep(9); shot("discover"); bottom(4); shot("discover-bottom") }

    func test4Computer() {
        tab("Computer"); sleep(3); shot("computer")
        app.swipeUp(); sleep(1); shot("computer-2"); app.swipeUp(); sleep(1); shot("computer-3"); bottom(4); shot("computer-bottom")
        app.swipeDown(); app.swipeDown(); app.swipeDown(); app.swipeDown()
        let own = app.buttons.containing(NSPredicate(format: "label CONTAINS 'my-own'")).firstMatch
        if own.waitForExistence(timeout: 3) { if !own.isHittable { app.swipeUp() }; tap(own, "own model"); sleep(2); shot("computer-use-failed") } else { note("own model row missing") }
        let mel = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Melody'")).firstMatch
        if mel.exists { if !mel.isHittable { app.swipeUp() }; tap(mel, "melody"); shot("computer-download-ask")
            let b = app.alerts.buttons.element(boundBy: 0); if b.exists { b.tap() }; sleep(3); shot("computer-downloading") }
    }

    func test5Models() { tab("Models"); shot("models"); bottom(1); shot("models-2"); bottom(4); shot("models-bottom") }

    func test6Settings() {
        tab("Settings"); shot("settings-1")
        let nm = app.textFields["Your name"]; tap(nm, "name0"); note("SETTINGS TYPING START"); nm.typeText("ander the great"); note("SETTINGS TYPING END"); app.swipeUp(velocity: .slow); app.swipeDown(velocity: .fast)
        for i in 2...7 { app.swipeUp(velocity: .slow); sleep(1); shot("settings-\(i)") }
        bottom(4); shot("settings-bottom")
        for _ in 0..<8 { app.swipeDown(velocity: .fast) }
        let name = app.textFields["Your name"]
        if tap(name, "Your name") { sleep(1); shot("settings-keyboard") }
        app.terminate(); app.launch(); unlock(); tab("Settings")
        for t in ["Font", "Chai (short texting)"] {
            let r = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", t == "Font" ? t : "Chai (short texting), 170")).element(boundBy: 0)
            var k = 0; while !(r.exists && r.isHittable) && k < 8 { app.swipeUp(velocity: .slow); k += 1 }
            tap(r, t); sleep(1); shot("sub-\(t.prefix(4))"); bottom(3); shot("sub-\(t.prefix(4))-bottom")
            app.navigationBars.buttons.firstMatch.tap(); sleep(1)
            for _ in 0..<8 { app.swipeDown(velocity: .fast) }
        }
    }

    func test7LockInChat() {
        tap(app.staticTexts["Vera"].firstMatch, "Vera"); sleep(1)
        let box = app.textViews["Message"].exists ? app.textViews["Message"] : app.textFields["Message"]
        tap(box, "box"); XCUIDevice.shared.press(.home); sleep(2); app.activate(); sleep(1); shot("relocked"); unlock(); shot("unlocked-again")
        tap(app.navigationBars.buttons.firstMatch, "back"); shot("back-after-relock")
        if !app.buttons["Discover"].exists { note("tab bar missing after relock") }
        tap(app.buttons["Calculator mode"].exists ? app.buttons["Calculator mode"] : app.buttons["Lock (back to calculator)"], "lock"); shot("locked-by-button")
        tap(app.buttons["Calculator mode"], "mode"); shot("calc-mode"); tap(app.buttons["Scientific"], "sci"); shot("calc-scientific")
        tap(app.buttons["Calculator mode"], "mode"); tap(app.buttons["Basic"], "basic")
    }
}
