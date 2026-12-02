import XCTest

final class LibraryJourneyTests: XCTestCase {
    @MainActor func testLibraryJourney() async throws {
        let endpoint = "http://127.0.0.1:18642"
        guard (try? await URLSession.shared.data(from: URL(string: endpoint + "/auth/status")!)) != nil else {
            throw XCTSkip("先运行 Tests/serve_fixture.py 以启动独立测试库。")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-lastServer", endpoint, "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let connect = app.buttons["submit"]
        if !connect.waitForExistence(timeout: 3) {
            app.tabBars.buttons["设置"].tap()
            guard app.staticTexts[endpoint].exists, app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "ios-fixture")).count > 0 else {
                throw XCTSkip("请使用已退出登录的独立测试模拟器。")
            }
            signOut(app)
        }
        XCTAssertEqual(app.textFields["address"].value as? String, endpoint)
        connect.tap()
        let user = app.textFields["username"]
        XCTAssertTrue(user.waitForExistence(timeout: 12))
        user.tap()
        user.typeText("ios-fixture")
        app.secureTextFields["password"].tap()
        app.secureTextFields["password"].typeText("ios-test-only\n")

        let book = app.buttons["media-4"]
        XCTAssertTrue(book.waitForExistence(timeout: 15))
        // Verify that the session survives a process restart.
        app.terminate()
        app.launch()
        XCTAssertTrue(book.waitForExistence(timeout: 12))

        app.buttons["漫画"].tap()
        XCTAssertTrue(book.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["media-2"].exists)
        book.tap()
        let heart = app.buttons["favorite"]
        XCTAssertTrue(heart.waitForExistence(timeout: 8))
        if heart.label == "取消收藏" { heart.tap() }
        let add = NSPredicate(format: "label == %@", "加入收藏")
        let changed = expectation(for: add, evaluatedWith: heart)
        await fulfillment(of: [changed], timeout: 8)
        heart.tap()
        let favorited = expectation(for: NSPredicate(format: "label == %@", "取消收藏"), evaluatedWith: heart)
        await fulfillment(of: [favorited], timeout: 8)
        app.buttons["openMedia"].tap()
        let next = app.buttons["下一页"]
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        // Start the fixture at page 1 even after a prior test run.
        while app.buttons["上一页"].isEnabled { app.buttons["上一页"].tap() }
        next.tap()
        XCTAssertTrue(app.descendants(matching: .any)["readerImage"].waitForExistence(timeout: 10))
        app.buttons["closeViewer"].tap()
        let position = app.descendants(matching: .any)["savedPosition"].firstMatch
        XCTAssertTrue(position.waitForExistence(timeout: 8))
        XCTAssertEqual(position.value as? String, "2")
        app.tabBars.buttons["收藏"].tap()
        XCTAssertTrue(book.waitForExistence(timeout: 10))

        app.tabBars.buttons["创作者"].tap()
        app.staticTexts["Fixture Studio"].tap()
        app.staticTexts["Fixture manga"].tap()
        XCTAssertTrue(app.buttons["openMedia"].waitForExistence(timeout: 8))

        app.tabBars.buttons["媒体库"].tap()
        if app.buttons["openMedia"].exists { app.navigationBars.buttons.element(boundBy: 0).tap() }
        for (kind, id) in [("图片", 3), ("视频", 2), ("音频", 1)] {
            app.buttons[kind].tap()
            let work = app.buttons["media-\(id)"]
            XCTAssertTrue(work.waitForExistence(timeout: 8))
            work.tap()
            app.buttons["openMedia"].tap()
            if kind == "图片" {
                XCTAssertTrue(app.descendants(matching: .any)["readerImage"].waitForExistence(timeout: 8))
            } else {
                if kind == "音频" { XCTAssertTrue(app.buttons["track-1"].waitForExistence(timeout: 8)) }
                // Wait for AVPlayer to decode real fixture media and write a position.
                try await Task.sleep(for: .seconds(4))
            }
            app.buttons["closeViewer"].tap()
            if kind != "图片" { XCTAssertTrue(app.descendants(matching: .any)["savedPosition"].firstMatch.waitForExistence(timeout: 8)) }
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        app.tabBars.buttons["设置"].tap()
        signOut(app)
        XCTAssertTrue(connect.waitForExistence(timeout: 8))
    }

    @MainActor func testServerConnectionAfterLibraryJourney() throws {
        guard let address = ProcessInfo.processInfo.environment["HE_LIVE_SERVER"] else {
            throw XCTSkip("指定 TEST_RUNNER_HE_LIVE_SERVER 可以只读检查实际服务器。")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-lastServer", address]
        app.launch()
        let connect = app.buttons["submit"]
        guard connect.waitForExistence(timeout: 5) else { throw XCTSkip("此检查需要已退出登录的模拟器。") }
        connect.tap()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = system.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["允许", "Allow", "OK", "好"])).firstMatch
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        XCTAssertTrue(app.textFields["username"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.secureTextFields["password"].exists)
    }

    @MainActor private func signOut(_ app: XCUIApplication) {
        app.buttons["退出登录"].tap()
        let confirmation = app.alerts.buttons["退出登录"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 4))
        confirmation.tap()
        XCTAssertTrue(app.buttons["submit"].waitForExistence(timeout: 8))
    }
}
