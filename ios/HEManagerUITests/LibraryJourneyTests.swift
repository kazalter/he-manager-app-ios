import XCTest

final class LibraryJourneyTests: XCTestCase {
    private let endpoint = "http://127.0.0.1:18642"

    @MainActor func testLibraryJourney() async throws {
        guard (try? await URLSession.shared.data(from: URL(string: endpoint + "/auth/status")!)) != nil else {
            throw XCTSkip("先运行 Tests/serve_fixture.py 以启动独立测试库。")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-lastServer", endpoint, "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let connect = app.buttons["submit"]
        if !connect.waitForExistence(timeout: 3) {
            app.tabBars.buttons["更多"].tap()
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
        XCTAssertFalse(app.navigationBars["媒体库"].exists)
        XCTAssertTrue(app.textFields["library-search"].exists)

        let galleryShot = XCTAttachment(screenshot: app.screenshot())
        galleryShot.name = "媒体库首页"
        galleryShot.lifetime = .keepAlways
        add(galleryShot)
        app.buttons["显示方式"].tap()
        app.buttons["紧凑列表"].tap()
        app.buttons["作品筛选"].tap()
        app.buttons["包含Landscape"].tap()
        app.buttons["应用"].tap()
        XCTAssertTrue(book.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["media-2"].exists)
        app.buttons["清除 1 项筛选"].tap()
        app.buttons["显示方式"].tap()
        app.buttons["2 列海报"].tap()
        app.buttons["漫画"].tap()
        XCTAssertTrue(book.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["media-2"].exists)
        book.tap()
        let heart = app.buttons["favorite"]
        XCTAssertTrue(heart.waitForExistence(timeout: 8))
        if heart.label == "取消收藏" { heart.tap() }
        let canFavorite = NSPredicate(format: "label == %@", "加入收藏")
        let changed = expectation(for: canFavorite, evaluatedWith: heart)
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
        app.buttons["阅读方式"].tap()
        app.buttons["长条滚动"].tap()
        let strip = app.descendants(matching: .any)["comicStrip"].firstMatch
        XCTAssertTrue(strip.waitForExistence(timeout: 8))
        app.buttons["下一页"].tap()
        app.buttons["上一页"].tap()
        app.buttons["阅读方式"].tap()
        app.buttons["单页翻阅"].tap()
        app.buttons["closeViewer"].tap()
        let position = app.descendants(matching: .any)["savedPosition"].firstMatch
        XCTAssertTrue(position.waitForExistence(timeout: 8))
        XCTAssertEqual(position.value as? String, "2")
        app.tabBars.buttons["收藏"].tap()
        XCTAssertTrue(book.waitForExistence(timeout: 10))

        app.tabBars.buttons["更多"].tap()
        app.buttons["创作者"].tap()
        app.staticTexts["Fixture Studio"].tap()
        app.staticTexts["Fixture manga"].tap()
        XCTAssertTrue(app.buttons["openMedia"].waitForExistence(timeout: 8))

        app.tabBars.buttons["发现"].tap()
        XCTAssertTrue(app.staticTexts["已同步收藏"].waitForExistence(timeout: 8))
        let discoverShot = XCTAttachment(screenshot: app.screenshot())
        discoverShot.name = "发现"
        discoverShot.lifetime = .keepAlways
        add(discoverShot)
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
                if kind == "音频" {
                    XCTAssertTrue(app.buttons["track-1"].waitForExistence(timeout: 8))
                    XCTAssertTrue(app.buttons["播放速度"].waitForExistence(timeout: 8))
                    app.buttons["播放速度"].tap()
                    app.buttons["1.25×"].tap()
                } else {
                    let previous = app.buttons["上一个"]
                    XCTAssertTrue(previous.waitForExistence(timeout: 8))
                    previous.tap()
                    XCTAssertTrue(app.navigationBars["Fixture second video"].waitForExistence(timeout: 8))
                    app.buttons["下一个"].tap()
                }
                // Wait for AVPlayer to decode real fixture media and write a position.
                try await Task.sleep(for: .seconds(4))
            }
            app.buttons["closeViewer"].tap()
            if kind != "图片" { XCTAssertTrue(app.descendants(matching: .any)["savedPosition"].firstMatch.waitForExistence(timeout: 8)) }
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        app.tabBars.buttons["更多"].tap()
        for _ in 0..<4 where !app.buttons["数据看板"].exists && app.navigationBars.buttons.firstMatch.exists {
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        app.buttons["数据看板"].tap()
        XCTAssertTrue(app.staticTexts["类型分布"].waitForExistence(timeout: 8))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        signOut(app)
        XCTAssertTrue(connect.waitForExistence(timeout: 8))
    }

    @MainActor func testNativeWNACGDownloadJourney() async throws {
        let app = try await startFixture()

        switchTab("发现", in: app)
        let wnacg = element("external-catalog-WNACG", in: app)
        XCTAssertTrue(wnacg.waitForExistence(timeout: 10), app.debugDescription)
        wnacg.tap()
        let imported = element("external-work-101", in: app)
        XCTAssertTrue(imported.waitForExistence(timeout: 10))
        imported.tap()
        XCTAssertTrue(app.buttons["openMedia"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Fixture manga"].exists)
        back(app)

        let search = app.textFields["external-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        search.typeText("discarded")
        XCTAssertTrue(element("external-work-105", in: app).waitForExistence(timeout: 8))
        XCTAssertFalse(element("external-work-102", in: app).exists)
        app.buttons["清除搜索"].tap()

        select(app, [102, 103])
        keepScreenshot(app, name: "WNACG 批量选择")
        submit(app)
        let partialStatus = app.staticTexts["部分失败"].firstMatch
        XCTAssertTrue(partialStatus.waitForExistence(timeout: 18))
        XCTAssertTrue(element("download-result-102", in: app).exists)
        keepScreenshot(app, name: "WNACG 下载部分失败")
        back(app)
        back(app)
        let taskShortcut = app.navigationBars.buttons["下载任务"]
        XCTAssertTrue(taskShortcut.waitForExistence(timeout: 8))
        taskShortcut.tap()
        let jobRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "download-job-")).firstMatch
        XCTAssertTrue(jobRow.waitForExistence(timeout: 8))
        let jobIdentifier = jobRow.identifier

        app.terminate()
        app.launch()
        switchTab("更多", in: app)
        app.buttons["下载任务"].tap()
        let restored = element(jobIdentifier, in: app)
        XCTAssertTrue(restored.waitForExistence(timeout: 8))
        restored.tap()
        let retry = app.buttons["仅重试失败项（1）"]
        XCTAssertTrue(retry.waitForExistence(timeout: 8))
        retry.tap()
        let retried = element("download-result-103", in: app)
        XCTAssertTrue(retried.waitForExistence(timeout: 16))
        XCTAssertFalse(element("download-result-102", in: app).exists)
        retried.tap()
        XCTAssertTrue(app.staticTexts["Fixture WNACG retry"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["openMedia"].waitForExistence(timeout: 8))
        try await verifyExternalReadback(imported: [102, 103], pending: [105])
        signOutFromMore(app)
    }

    @MainActor func testNativeWNACGCancelAfterRestart() async throws {
        let app = try await startFixture()
        switchTab("发现", in: app)
        let wnacg = element("external-catalog-WNACG", in: app)
        XCTAssertTrue(wnacg.waitForExistence(timeout: 8))
        wnacg.tap()
        let work = element("external-work-104", in: app)
        XCTAssertTrue(work.waitForExistence(timeout: 8))
        if !work.isHittable { app.swipeUp() }
        work.tap()
        submit(app)
        let cancel = app.buttons["取消下载"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        keepScreenshot(app, name: "WNACG 下载进度")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["media-4"].waitForExistence(timeout: 12))
        switchTab("更多", in: app)
        app.buttons["下载任务"].tap()
        let jobRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "download-job-")).firstMatch
        XCTAssertTrue(jobRow.waitForExistence(timeout: 8))
        jobRow.tap()
        XCTAssertTrue(app.staticTexts["Fixture WNACG slow"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(cancel.waitForExistence(timeout: 8))
        cancel.tap()
        let confirm = app.sheets.buttons["取消下载"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["已取消"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(element("download-result-104", in: app).exists)

        try await verifyExternalReadback(imported: [], pending: [104])
        signOutFromMore(app)
    }

    @MainActor func testNativeASMRDownloadJourney() async throws {
        let app = try await startFixture()
        switchTab("发现", in: app)
        let asmr = element("external-catalog-ASMR", in: app)
        XCTAssertTrue(asmr.waitForExistence(timeout: 8))
        asmr.tap()
        let asmrWork = element("external-work-301", in: app)
        XCTAssertTrue(asmrWork.waitForExistence(timeout: 8))
        app.buttons["来源操作"].tap()
        app.buttons["来源设置"].tap()
        let format = element("asmr-format", in: app)
        XCTAssertTrue(format.waitForExistence(timeout: 8))
        format.tap()
        app.buttons["仅 MP3"].tap()
        element("asmr-version", in: app).tap()
        app.buttons["无音效"].tap()
        let sync = app.buttons["保存并同步收藏"]
        if !sync.isHittable { app.swipeUp() }
        XCTAssertTrue(sync.isEnabled)
        sync.tap()
        XCTAssertTrue(asmrWork.waitForExistence(timeout: 12))
        asmrWork.tap()
        submit(app)
        let audioResult = element("download-result-301", in: app)
        XCTAssertTrue(audioResult.waitForExistence(timeout: 16))
        audioResult.tap()
        XCTAssertTrue(app.buttons["openMedia"].waitForExistence(timeout: 8))
        app.buttons["openMedia"].tap()
        XCTAssertTrue(app.buttons["track-1"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["track-2"].exists)
        app.buttons["closeViewer"].tap()

        try await verifyExternalReadback(imported: [301], pending: [])
        signOutFromMore(app)
        try enterFixture(app, username: "ios-reader")
        switchTab("发现", in: app)
        XCTAssertTrue(app.staticTexts["随机漫游"].waitForExistence(timeout: 8))
        XCTAssertFalse(element("external-catalog-WNACG", in: app).exists)
        XCTAssertFalse(app.navigationBars.buttons["下载任务"].exists)
        switchTab("更多", in: app)
        XCTAssertFalse(app.buttons["下载任务"].exists)
        signOut(app)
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

    @MainActor private func signOutFromMore(_ app: XCUIApplication) {
        switchTab("更多", in: app)
        for _ in 0..<5 where !app.buttons["退出登录"].exists { back(app) }
        signOut(app)
    }

    @MainActor private func startFixture() async throws -> XCUIApplication {
        guard (try? await URLSession.shared.data(from: URL(string: endpoint + "/auth/status")!)) != nil else {
            throw XCTSkip("先运行 Tests/serve_fixture.py 以启动独立测试库。")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-lastServer", endpoint, "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        try enterFixture(app, username: "ios-fixture")
        return app
    }

    @MainActor private func enterFixture(_ app: XCUIApplication, username: String) throws {
        let connect = app.buttons["submit"]
        if !connect.waitForExistence(timeout: 3) {
            switchTab("更多", in: app)
            guard app.staticTexts[endpoint].waitForExistence(timeout: 5) else {
                throw XCTSkip("请使用已退出登录的独立测试模拟器。")
            }
            if app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", username)).firstMatch.exists { return }
            signOut(app)
        }
        connect.tap()
        let field = app.textFields["username"]
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        field.tap()
        field.typeText(username)
        let password = app.secureTextFields["password"]
        password.tap()
        password.typeText("ios-test-only\n")
        XCTAssertTrue(app.buttons["media-4"].waitForExistence(timeout: 12))
        // Exercise the persisted session and start the tab journeys from a cold app launch.
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["media-4"].waitForExistence(timeout: 12))
    }

    @MainActor private func select(_ app: XCUIApplication, _ ids: [Int]) {
        let button = app.buttons["select-external"]
        XCTAssertTrue(button.waitForExistence(timeout: 8))
        button.tap()
        for id in ids {
            let item = element("external-select-\(id)", in: app)
            XCTAssertTrue(item.waitForExistence(timeout: 8))
            item.tap()
        }
        XCTAssertTrue(app.staticTexts["已选 \(ids.count) 部作品"].exists)
    }

    @MainActor private func submit(_ app: XCUIApplication) {
        app.buttons["服务器下载"].tap()
        let directory = app.textFields["download-directory"]
        XCTAssertTrue(directory.waitForExistence(timeout: 8))
        XCTAssertTrue((directory.value as? String)?.contains("downloads-") == true)
        app.buttons["提交下载"].tap()
        XCTAssertTrue(app.navigationBars["下载详情"].waitForExistence(timeout: 10))
    }

    @MainActor private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor private func switchTab(_ name: String, in app: XCUIApplication) {
        let button = app.tabBars.buttons[name]
        XCTAssertTrue(button.waitForExistence(timeout: 8))
        button.tap()
    }

    @MainActor private func back(_ app: XCUIApplication) {
        app.navigationBars.buttons.firstMatch.tap()
    }

    @MainActor private func keepScreenshot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func verifyExternalReadback(imported: [Int], pending: [Int]) async throws {
        var login = URLRequest(url: URL(string: endpoint + "/auth/login")!)
        login.httpMethod = "POST"
        login.setValue("application/json", forHTTPHeaderField: "Content-Type")
        login.httpBody = try JSONSerialization.data(withJSONObject: ["username": "ios-fixture", "password": "ios-test-only"])
        let (loginBody, loginResponse) = try await URLSession.shared.data(for: login)
        XCTAssertEqual((loginResponse as? HTTPURLResponse)?.statusCode, 200)
        let tokenReply = try JSONSerialization.jsonObject(with: loginBody) as? [String: Any]
        let token = try XCTUnwrap(tokenReply?["access_token"] as? String)
        var request = URLRequest(url: URL(string: endpoint + "/external/favorites?limit=50")!)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let items = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let mediaIDs = Dictionary(uniqueKeysWithValues: items.compactMap { entry -> (Int, Int)? in
            guard let id = entry["id"] as? Int, let media = entry["local_media_id"] as? Int else { return nil }
            return (id, media)
        })
        XCTAssertEqual(mediaIDs[101], 4)
        for id in imported { XCTAssertNotNil(mediaIDs[id], "收藏 \(id) 应在媒体库中") }
        for id in pending { XCTAssertNil(mediaIDs[id], "收藏 \(id) 不应写入媒体库") }
    }
}
