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
        XCTAssertTrue(app.descendants(matching: .any)["readerImage"].waitForExistence(timeout: 10))
        // Full-screen reader starts with chrome hidden; tap center to reveal floating controls.
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let next = app.buttons["下一页"]
        if !next.exists { center.tap() }
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        // Start the fixture at page 1 even after a prior test run.
        while app.buttons["上一页"].isEnabled { app.buttons["上一页"].tap() }
        next.tap()
        XCTAssertTrue(app.descendants(matching: .any)["readerImage"].waitForExistence(timeout: 10))
        if !app.buttons["阅读方式"].exists { center.tap() }
        app.buttons["阅读方式"].tap()
        app.buttons["长条滚动"].tap()
        let strip = app.descendants(matching: .any)["comicStrip"].firstMatch
        XCTAssertTrue(strip.waitForExistence(timeout: 8))
        if !app.buttons["下一页"].exists { center.tap() }
        app.buttons["下一页"].tap()
        app.buttons["上一页"].tap()
        if !app.buttons["阅读方式"].exists { center.tap() }
        app.buttons["阅读方式"].tap()
        app.buttons["单页翻阅"].tap()
        if !app.buttons["closeViewer"].exists { center.tap() }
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
                XCTAssertFalse(app.buttons["上一个"].exists)
                XCTAssertFalse(app.buttons["下一个"].exists)
                if !app.buttons["closeViewer"].exists { center.tap() }
                XCTAssertTrue(app.buttons["closeViewer"].waitForExistence(timeout: 6))
                app.buttons["closeViewer"].tap()
            } else if kind == "音频" {
                XCTAssertTrue(app.buttons["track-1"].waitForExistence(timeout: 8))
                XCTAssertTrue(app.buttons["播放速度"].waitForExistence(timeout: 8))
                app.buttons["播放速度"].tap()
                app.buttons["1.25×"].tap()
                // Wait for AVPlayer to decode real fixture media and write a position.
                try await Task.sleep(for: .seconds(4))
                app.buttons["closeViewer"].tap()
                XCTAssertTrue(app.descendants(matching: .any)["savedPosition"].firstMatch.waitForExistence(timeout: 8))
            } else {
                // Immersive X-style video player + Telegram horizontal swipe switching.
                XCTAssertTrue(element("nativePlayer", in: app).waitForExistence(timeout: 8))
                XCTAssertFalse(app.buttons["上一个"].exists)
                XCTAssertFalse(app.buttons["下一个"].exists)
                // Swipe horizontally in the middle of the screen to switch to neighboring video and back.
                let midRight = app.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: 0.50))
                let midLeft = app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.50))
                midLeft.press(forDuration: 0.05, thenDragTo: midRight)
                try await Task.sleep(for: .seconds(1))
                center.tap()
                XCTAssertTrue(element("video-fullscreen-toggle", in: app).waitForExistence(timeout: 6))
                XCTAssertTrue(app.staticTexts["1 / 2"].waitForExistence(timeout: 6))
                let videoShot = XCTAttachment(screenshot: app.screenshot())
                videoShot.name = "全屏视频播放器"
                videoShot.lifetime = .keepAlways
                add(videoShot)
                midRight.press(forDuration: 0.05, thenDragTo: midLeft)
                // Wait for AVPlayer to decode real fixture media and write a position.
                try await Task.sleep(for: .seconds(4))
                if !app.buttons["closeViewer"].exists { center.tap() }
                XCTAssertTrue(app.buttons["closeViewer"].waitForExistence(timeout: 6))
                app.buttons["closeViewer"].tap()
                XCTAssertTrue(app.descendants(matching: .any)["savedPosition"].firstMatch.waitForExistence(timeout: 8))
            }
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        app.tabBars.buttons["更多"].tap()
        for _ in 0..<4 where !app.buttons["数据看板"].exists && app.navigationBars.buttons.firstMatch.exists {
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        app.buttons["数据看板"].tap()
        XCTAssertTrue(element("stats-dashboard-view", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["资产结构"].waitForExistence(timeout: 8))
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

    @MainActor func testNativeXSourceJourney() async throws {
        let app = try await startFixture()

        switchTab("发现", in: app)
        let xCatalog = element("external-catalog-X", in: app)
        XCTAssertTrue(xCatalog.waitForExistence(timeout: 10), app.debugDescription)
        xCatalog.tap()
        XCTAssertTrue(element("x-source-view", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Fixture X"].waitForExistence(timeout: 10))

        let importedPost = element("x-post-1", in: app)
        XCTAssertTrue(scrollDownTo(importedPost, in: app, maxSwipes: 6), "应显示已导入的 X 帖子 900001")
        importedPost.tap()
        let importedMediaTile = app.staticTexts["Fixture image"].firstMatch
        XCTAssertTrue(importedMediaTile.waitForExistence(timeout: 10), "已导入的 X 帖子应展示关联的本地媒体")
        importedMediaTile.tap()
        XCTAssertTrue(app.buttons["openMedia"].waitForExistence(timeout: 10))
        back(app)
        back(app)

        let syncButton = element("x-sync-button", in: app)
        XCTAssertTrue(scrollUpTo(syncButton, in: app, maxSwipes: 6))
        XCTAssertTrue(syncButton.isEnabled)
        syncButton.tap()

        let syncedPhotoText = app.staticTexts["Fixture X synced photo"].firstMatch
        XCTAssertTrue(waitAndScrollDownTo(syncedPhotoText, in: app, timeout: 15, maxSwipes: 8), "同步后应出现 900005 帖子")
        keepScreenshot(app, name: "X 收藏与同步")

        let selectToggle = element("x-select-toggle", in: app)
        XCTAssertTrue(selectToggle.waitForExistence(timeout: 8))
        selectToggle.tap()
        let pendingSelect = element("x-select-2", in: app)
        XCTAssertTrue(scrollDownTo(pendingSelect, in: app, maxSwipes: 8) || scrollUpTo(pendingSelect, in: app, maxSwipes: 8))
        pendingSelect.tap()
        let downloadBarButton = app.buttons["服务器下载"]
        XCTAssertTrue(downloadBarButton.waitForExistence(timeout: 8))
        downloadBarButton.tap()
        let startImportButton = app.buttons["开始服务器导入"]
        XCTAssertTrue(startImportButton.waitForExistence(timeout: 8))
        startImportButton.tap()
        XCTAssertTrue(app.navigationBars["X 导入详情"].waitForExistence(timeout: 10))

        let retryFailed = element("x-job-retry-failed", in: app)
        XCTAssertTrue(waitAndScrollDownTo(retryFailed, in: app, timeout: 25, maxSwipes: 8), "首次导入 900003 应失败一次并出现仅重试失败项按钮")
        keepScreenshot(app, name: "X 导入任务")
        retryFailed.tap()

        XCTAssertTrue(waitForXImportComplete(in: app, timeout: 25), "重试失败项后导入任务应完成")

        switchTab("更多", in: app)
        popToMoreRoot(app)
        tapMoreRow("下载任务", in: app)
        let xJobRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "x-import-job-")).firstMatch
        XCTAssertTrue(scrollDownTo(xJobRow, in: app, maxSwipes: 8), "下载任务中心应显示 X 导入任务")

        let token = try await adminToken()
        let postsJSON = try await apiJSON("x/sources/1/posts?limit=50", token: token)
        let posts = try XCTUnwrap(postsJSON as? [[String: Any]])
        let statusByTweetID = Dictionary(uniqueKeysWithValues: posts.compactMap { row -> (String, String)? in
            guard let tid = row["tweet_id"] as? String, let st = row["status"] as? String else { return nil }
            return (tid, st)
        })
        XCTAssertEqual(statusByTweetID["900002"], "completed")
        XCTAssertEqual(statusByTweetID["900003"], "completed")
        XCTAssertEqual(statusByTweetID["900005"], "completed")
        XCTAssertEqual(statusByTweetID["900006"], "completed")

        let xMediaJSON = try await apiJSON("media?source_site=x&limit=50", token: token)
        let xMedia = try XCTUnwrap(xMediaJSON as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(xMedia.count, 5, "X 导入完成后媒体库应有新增的 X 媒体")

        signOutFromMore(app)
    }

    @MainActor func testNativePawchiveJourney() async throws {
        let app = try await startFixture()

        switchTab("发现", in: app)
        let pawCatalog = element("external-catalog-Pawchive", in: app)
        XCTAssertTrue(pawCatalog.waitForExistence(timeout: 10), app.debugDescription)
        pawCatalog.tap()
        XCTAssertTrue(element("pawchive-view", in: app).waitForExistence(timeout: 10))
        XCTAssertFalse(element("pawchive-disabled", in: app).exists)

        let searchField = element("pawchive-search", in: app)
        XCTAssertTrue(searchField.waitForExistence(timeout: 10))
        searchField.tap()
        searchField.typeText("Fixture Artist\n")

        let creatorRow = element("pawchive-creator-fanbox:fixture-artist", in: app)
        XCTAssertTrue(creatorRow.waitForExistence(timeout: 10))
        creatorRow.tap()

        let post101 = element("pawchive-post-pawchive:fanbox:fixture-artist:post-101", in: app)
        XCTAssertTrue(post101.waitForExistence(timeout: 12))
        keepScreenshot(app, name: "Pawchive 作者与作品")

        let loadMore = element("pawchive-load-more-posts", in: app)
        XCTAssertTrue(scrollDownTo(loadMore, in: app, maxSwipes: 30), "应能滚动到 Pawchive 游标分页的载入更多按钮")
        loadMore.tap()
        let post152 = element("pawchive-post-pawchive:fanbox:fixture-artist:post-152", in: app)
        XCTAssertTrue(waitAndScrollDownTo(post152, in: app, timeout: 12, maxSwipes: 6), "点击载入更多后应加载第二页帖子 post-152")

        // Re-enter creator detail to jump cleanly back to post-101 at the top.
        back(app)
        XCTAssertTrue(creatorRow.waitForExistence(timeout: 8))
        creatorRow.tap()
        XCTAssertTrue(post101.waitForExistence(timeout: 10))
        post101.tap()

        let previewButton = element("pawchive-preview-download", in: app)
        XCTAssertTrue(previewButton.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForEnabled(previewButton, timeout: 10))
        previewButton.tap()

        let submitButton = element("pawchive-submit-download", in: app)
        XCTAssertTrue(submitButton.waitForExistence(timeout: 12))
        XCTAssertTrue(waitForEnabled(submitButton, timeout: 12))
        submitButton.tap()

        XCTAssertTrue(app.navigationBars["任务详情"].waitForExistence(timeout: 12))
        let importedAttachment = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pawchive-attachment-media-")).firstMatch
        XCTAssertTrue(waitAndScrollDownTo(importedAttachment, in: app, timeout: 25, maxSwipes: 6), "Pawchive 下载完成后应展示可跳转的已入库附件")
        keepScreenshot(app, name: "Pawchive 下载详情")

        importedAttachment.tap()
        XCTAssertTrue(app.buttons["openMedia"].waitForExistence(timeout: 10))

        switchTab("更多", in: app)
        popToMoreRoot(app)
        tapMoreRow("下载任务", in: app)
        let pawJobRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pawchive-job-")).firstMatch
        XCTAssertTrue(scrollDownTo(pawJobRow, in: app, maxSwipes: 8), "下载任务中心应展示 Pawchive 下载任务")

        let token = try await adminToken()
        let jobsPayloadRaw = try await apiJSON("external/pawchive/downloads?limit=50", token: token)
        let jobsPayload = try XCTUnwrap(jobsPayloadRaw as? [String: Any])
        let jobs = try XCTUnwrap(jobsPayload["items"] as? [[String: Any]])
        XCTAssertTrue(jobs.contains { ($0["status"] as? String) == "completed" }, "服务端应记录已完成的 Pawchive 下载任务")

        signOutFromMore(app)
    }

    @MainActor func testNativeM3M4M5ManagementAndGalleries() async throws {
        let app = try await startFixture()
        let token = try await adminToken()

        // 1. M3 Detail & WorkEditor + Creators
        let mangaCard = app.buttons["media-4"]
        XCTAssertTrue(mangaCard.waitForExistence(timeout: 12))
        mangaCard.tap()
        XCTAssertTrue(app.buttons["openMedia"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Fixture Studio"].waitForExistence(timeout: 8))
        XCTAssertTrue(scrollDownTo(app.buttons["查看原链接"].firstMatch, in: app, maxSwipes: 4) || app.links["查看原链接"].exists)
        let sourceRow = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "WNACG", "WNACG")).firstMatch
        XCTAssertTrue(sourceRow.exists)

        let editButton = app.navigationBars.buttons["整理作品"]
        XCTAssertTrue(editButton.waitForExistence(timeout: 8))
        editButton.tap()
        XCTAssertTrue(app.navigationBars["整理作品"].waitForExistence(timeout: 8))

        let tagField = app.textFields["标签名称（支持 namespace:标签）"]
        XCTAssertTrue(scrollDownTo(tagField, in: app, maxSwipes: 6))
        tagField.tap()
        tagField.typeText("FixtureAddedTag")
        let addTagButton = app.buttons["添加标签"]
        XCTAssertTrue(scrollDownTo(addTagButton, in: app, maxSwipes: 3))
        addTagButton.tap()

        let removeAddedTag = app.buttons["移除 FixtureAddedTag"]
        XCTAssertTrue(waitAndScrollUpTo(removeAddedTag, in: app, timeout: 10, maxSwipes: 4))
        let mediaAfterAddRaw = try await apiJSON("media/4", token: token)
        let mediaAfterAdd = try XCTUnwrap(mediaAfterAddRaw as? [String: Any])
        let tagsAfterAdd = (mediaAfterAdd["tags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertTrue(tagsAfterAdd.contains("FixtureAddedTag"))

        removeAddedTag.tap()
        XCTAssertTrue(waitForDisappearance(removeAddedTag, timeout: 10))
        let mediaAfterRemoveRaw = try await apiJSON("media/4", token: token)
        let mediaAfterRemove = try XCTUnwrap(mediaAfterRemoveRaw as? [String: Any])
        let tagsAfterRemove = (mediaAfterRemove["tags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertFalse(tagsAfterRemove.contains("FixtureAddedTag"))

        app.navigationBars.buttons["完成"].tap()
        XCTAssertTrue(app.buttons["openMedia"].waitForExistence(timeout: 8))
        back(app)

        // Creators
        switchTab("更多", in: app)
        popToMoreRoot(app)
        tapMoreRow("创作者", in: app)
        XCTAssertTrue(element("creators-view", in: app).waitForExistence(timeout: 8))
        let mangaChip = app.buttons["漫画"].firstMatch
        XCTAssertTrue(mangaChip.waitForExistence(timeout: 8))
        mangaChip.tap()
        let studioRow = app.staticTexts["Fixture Studio"].firstMatch
        XCTAssertTrue(studioRow.waitForExistence(timeout: 8))
        studioRow.tap()
        XCTAssertTrue(element("creator-detail-filter", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Fixture manga"].waitForExistence(timeout: 8))
        popToMoreRoot(app)

        // 2. M4 Stats Dashboard & Drill-Down
        tapMoreRow("数据看板", in: app)
        XCTAssertTrue(element("stats-dashboard-view", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["资产结构"].waitForExistence(timeout: 8))
        keepScreenshot(app, name: "数据看板")
        XCTAssertTrue(scrollDownTo(app.staticTexts["入库趋势"].firstMatch, in: app, maxSwipes: 8))
        XCTAssertTrue(scrollDownTo(app.staticTexts["年度活动热力图"].firstMatch, in: app, maxSwipes: 6))

        let drillManga = element("stats-drill-manga", in: app)
        XCTAssertTrue(scrollUpTo(drillManga, in: app, maxSwipes: 10, requireHittable: true))
        drillManga.tap()
        let libraryTab = app.tabBars.buttons["媒体库"]
        let selectedExp = expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: libraryTab)
        await fulfillment(of: [selectedExp], timeout: 8)
        XCTAssertTrue(app.buttons["media-4"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["media-2"].exists)
        if app.buttons["全部"].exists { app.buttons["全部"].tap() }

        // 3. M4 Tags Management & Zero-Ref Cleanup
        switchTab("更多", in: app)
        popToMoreRoot(app)
        tapMoreRow("标签管理", in: app)
        XCTAssertTrue(element("tags-management-view", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(element("tag-row-Landscape", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(scrollDownTo(element("tag-row-ZeroRefFixtureTag", in: app), in: app, maxSwipes: 4))

        let cleanupButton = element("tags-cleanup-zero", in: app)
        XCTAssertTrue(cleanupButton.waitForExistence(timeout: 8))
        XCTAssertTrue(waitForEnabled(cleanupButton, timeout: 8))
        cleanupButton.tap()
        let confirmCleanup = app.sheets.buttons["清理零引用标签"].firstMatch
        XCTAssertTrue(confirmCleanup.waitForExistence(timeout: 6))
        confirmCleanup.tap()
        let noticeOK = app.alerts.buttons["好"].firstMatch
        XCTAssertTrue(noticeOK.waitForExistence(timeout: 10))
        noticeOK.tap()
        XCTAssertTrue(waitForDisappearance(element("tag-row-ZeroRefFixtureTag", in: app), timeout: 10))

        let tagsAfterCleanupRaw = try await apiJSON("tags", token: token)
        let tagsAfterCleanup = try XCTUnwrap(tagsAfterCleanupRaw as? [[String: Any]])
        let remainingTagNames = tagsAfterCleanup.compactMap { $0["name"] as? String }
        XCTAssertFalse(remainingTagNames.contains("ZeroRefFixtureTag"))
        XCTAssertTrue(remainingTagNames.contains("Landscape"))
        popToMoreRoot(app)

        // 4. M4 Dedup & Discarded
        tapMoreRow("重复媒体管理", in: app)
        XCTAssertTrue(element("dedup-view", in: app).waitForExistence(timeout: 8))
        let pairRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dedup-pair-")).firstMatch
        XCTAssertTrue(scrollDownTo(pairRow, in: app, maxSwipes: 8), "应显示预设的待处理重复媒体对")
        pairRow.tap()
        XCTAssertTrue(app.navigationBars["对比重复媒体"].waitForExistence(timeout: 8))
        let keepBoth = element("dedup-action-keep-both", in: app)
        XCTAssertTrue(scrollDownTo(keepBoth, in: app, maxSwipes: 8))
        keepBoth.tap()
        XCTAssertTrue(element("dedup-view", in: app).waitForExistence(timeout: 10))

        let dedupSummaryRaw = try await apiJSON("dedup/summary", token: token)
        let dedupSummary = try XCTUnwrap(dedupSummaryRaw as? [String: Any])
        XCTAssertEqual(dedupSummary["pending_pairs"] as? Int, 0)
        popToMoreRoot(app)

        tapMoreRow("丢弃记录", in: app)
        XCTAssertTrue(element("discarded-view", in: app).waitForExistence(timeout: 8))
        let discardSearch = element("discarded-search", in: app)
        XCTAssertTrue(discardSearch.waitForExistence(timeout: 8))
        discardSearch.tap()
        discardSearch.typeText("Restore")
        let restoreRow = element("discarded-row-fixture-discard-restore", in: app)
        XCTAssertTrue(restoreRow.waitForExistence(timeout: 10))
        let allowButton = element("discarded-allow-fixture-discard-restore", in: app)
        XCTAssertTrue(scrollDownTo(allowButton, in: app, maxSwipes: 4))
        allowButton.tap()
        let confirmAllow = app.alerts.buttons["恢复下载资格"].firstMatch
        XCTAssertTrue(confirmAllow.waitForExistence(timeout: 6))
        confirmAllow.tap()
        XCTAssertTrue(waitForDisappearance(restoreRow, timeout: 10))

        let discardRaw = try await apiJSON("discard", token: token)
        let discardJSON = try XCTUnwrap(discardRaw as? [String: Any])
        let discardItems = try XCTUnwrap(discardJSON["items"] as? [[String: Any]])
        let discardIDs = Set(discardItems.compactMap { $0["id"] as? String })
        XCTAssertFalse(discardIDs.contains("fixture-discard-restore"))
        XCTAssertTrue(discardIDs.contains("fixture-discard"))
        popToMoreRoot(app)

        // 5. M4 Users, Settings & Assistant
        tapMoreRow("用户管理", in: app)
        XCTAssertTrue(element("users-management-view", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(element("user-row-ios-fixture", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(element("user-row-ios-reader", in: app).waitForExistence(timeout: 8))

        element("users-add-button", in: app).tap()
        let newUsername = app.textFields["用户名"]
        XCTAssertTrue(newUsername.waitForExistence(timeout: 8))
        newUsername.tap()
        newUsername.typeText("ios-temp-qa")
        let newPassword = app.secureTextFields["密码"]
        newPassword.tap()
        newPassword.typeText("ios-temp-pass-123")
        app.navigationBars.buttons["保存"].tap()

        let tempUserRow = element("user-row-ios-temp-qa", in: app)
        XCTAssertTrue(tempUserRow.waitForExistence(timeout: 10))
        let usersAfterCreateRaw = try await apiJSON("users", token: token)
        let usersAfterCreate = try XCTUnwrap(usersAfterCreateRaw as? [[String: Any]])
        XCTAssertTrue(usersAfterCreate.contains { ($0["username"] as? String) == "ios-temp-qa" })

        tempUserRow.tap()
        let deleteUserButton = app.buttons["删除用户"]
        XCTAssertTrue(scrollDownTo(deleteUserButton, in: app, maxSwipes: 4))
        deleteUserButton.tap()
        let confirmDelete = app.alerts.buttons["删除"].firstMatch
        XCTAssertTrue(confirmDelete.waitForExistence(timeout: 6))
        confirmDelete.tap()
        XCTAssertTrue(waitForDisappearance(tempUserRow, timeout: 10))
        let usersAfterDeleteRaw = try await apiJSON("users", token: token)
        let usersAfterDelete = try XCTUnwrap(usersAfterDeleteRaw as? [[String: Any]])
        XCTAssertFalse(usersAfterDelete.contains { ($0["username"] as? String) == "ios-temp-qa" })
        popToMoreRoot(app)

        tapMoreRow("服务器设置", in: app)
        XCTAssertTrue(element("server-settings-view", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(scrollDownTo(app.staticTexts["存储状态"].firstMatch, in: app, maxSwipes: 8))
        XCTAssertTrue(scrollDownTo(app.staticTexts["数据库备份"].firstMatch, in: app, maxSwipes: 6))
        keepScreenshot(app, name: "服务器设置")
        XCTAssertTrue(scrollDownTo(app.staticTexts["元数据与标签索引"].firstMatch, in: app, maxSwipes: 6))
        popToMoreRoot(app)

        tapMoreRow("媒体库管家", in: app)
        XCTAssertTrue(element("assistant-disabled", in: app).waitForExistence(timeout: 10))
        popToMoreRoot(app)

        // 6. M5 Galleries (BD2 & Live2D)
        tapMoreRow("角色鉴赏", in: app)
        XCTAssertTrue(element("bd2-gallery-view", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(element("bd2-asset-char:fixture_char_01", in: app).waitForExistence(timeout: 10))
        keepScreenshot(app, name: "角色鉴赏")
        popToMoreRoot(app)

        tapMoreRow("碧蓝航线", in: app)
        XCTAssertTrue(element("live2d-gallery-view", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(element("live2d-model-fixture_ship_1", in: app).waitForExistence(timeout: 10))
        keepScreenshot(app, name: "碧蓝航线")
        popToMoreRoot(app)

        // 7. Role Boundary Check (non-admin ios-reader)
        signOut(app)
        try enterFixture(app, username: "ios-reader")
        switchTab("更多", in: app)
        popToMoreRoot(app)

        for visible in ["创作者", "数据看板", "标签管理", "角色鉴赏", "碧蓝航线"] {
            XCTAssertTrue(scrollDownTo(app.buttons[visible].firstMatch, in: app, maxSwipes: 4) || scrollUpTo(app.buttons[visible].firstMatch, in: app, maxSwipes: 4),
                          "普通用户应能看到「\(visible)」")
        }
        XCTAssertTrue(scrollDownTo(app.staticTexts["设备外观"].firstMatch, in: app, maxSwipes: 4), "普通用户应能看到「设备外观」")
        for hidden in ["下载任务", "媒体库管家", "重复媒体管理", "丢弃记录", "用户管理", "服务器设置"] {
            XCTAssertFalse(app.buttons[hidden].exists, "普通用户不应看到管理员入口「\(hidden)」")
        }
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
        let logout = app.buttons["退出登录"]
        if !logout.exists || !logout.isHittable {
            _ = scrollUpTo(logout, in: app, maxSwipes: 6)
        }
        logout.tap()
        let confirmation = app.alerts.buttons["退出登录"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 4))
        confirmation.tap()
        XCTAssertTrue(app.buttons["submit"].waitForExistence(timeout: 8))
    }

    @MainActor private func popToMoreRoot(_ app: XCUIApplication) {
        for _ in 0..<6 where !app.navigationBars["更多"].exists && app.navigationBars.buttons.firstMatch.exists {
            back(app)
        }
    }

    @MainActor private func tapMoreRow(_ title: String, in app: XCUIApplication) {
        let row = app.buttons[title].firstMatch
        if !isSafelyVisible(row, in: app, requireHittable: true) {
            if !scrollDownTo(row, in: app, maxSwipes: 6, requireHittable: true) {
                _ = scrollUpTo(row, in: app, maxSwipes: 6, requireHittable: true)
            }
        }
        XCTAssertTrue(row.waitForExistence(timeout: 8), "更多页面应包含「\(title)」")
        row.tap()
    }

    @MainActor private func isSafelyVisible(_ target: XCUIElement, in app: XCUIApplication, requireHittable: Bool = false) -> Bool {
        guard target.exists else { return false }
        let frame = target.frame
        guard !frame.isEmpty else { return false }
        let windowHeight = app.frame.height
        if requireHittable {
            return target.isHittable && frame.midY > 130 && frame.midY < windowHeight - 115
        }
        return frame.maxY > 90 && frame.minY < windowHeight - 90
    }

    @MainActor private func scrollDownTo(_ target: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 10, requireHittable: Bool = false) -> Bool {
        if isSafelyVisible(target, in: app, requireHittable: requireHittable) { return true }
        for _ in 0..<maxSwipes {
            app.swipeUp()
            if isSafelyVisible(target, in: app, requireHittable: requireHittable) { return true }
        }
        return requireHittable ? (target.exists && target.isHittable) : target.exists
    }

    @MainActor private func scrollUpTo(_ target: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 8, requireHittable: Bool = false) -> Bool {
        if isSafelyVisible(target, in: app, requireHittable: requireHittable) { return true }
        for _ in 0..<maxSwipes {
            app.swipeDown()
            if isSafelyVisible(target, in: app, requireHittable: requireHittable) { return true }
        }
        return requireHittable ? (target.exists && target.isHittable) : target.exists
    }

    @MainActor private func waitAndScrollDownTo(_ target: XCUIElement, in app: XCUIApplication, timeout: TimeInterval, maxSwipes: Int = 8) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if target.exists && target.isHittable { return true }
            if target.exists {
                app.swipeUp()
                if target.isHittable { return true }
            } else {
                app.swipeUp()
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        return scrollDownTo(target, in: app, maxSwipes: maxSwipes)
    }

    @MainActor private func waitAndScrollUpTo(_ target: XCUIElement, in app: XCUIApplication, timeout: TimeInterval, maxSwipes: Int = 6) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if target.exists && target.isHittable { return true }
            app.swipeDown()
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        return scrollUpTo(target, in: app, maxSwipes: maxSwipes)
    }

    @MainActor private func waitForEnabled(_ target: XCUIElement, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "exists == true AND isEnabled == true")
        let exp = expectation(for: predicate, evaluatedWith: target)
        return XCTWaiter.wait(for: [exp], timeout: timeout) == .completed
    }

    @MainActor private func waitForDisappearance(_ target: XCUIElement, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "exists == false")
        let exp = expectation(for: predicate, evaluatedWith: target)
        return XCTWaiter.wait(for: [exp], timeout: timeout) == .completed
    }

    @MainActor private func waitForXImportComplete(in app: XCUIApplication, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if app.staticTexts["已完成"].firstMatch.exists || app.buttons["查看已入库媒体"].firstMatch.exists {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        return false
    }

    private func adminToken() async throws -> String {
        var login = URLRequest(url: URL(string: endpoint + "/auth/login")!)
        login.httpMethod = "POST"
        login.setValue("application/json", forHTTPHeaderField: "Content-Type")
        login.httpBody = try JSONSerialization.data(withJSONObject: ["username": "ios-fixture", "password": "ios-test-only"])
        let (loginBody, loginResponse) = try await URLSession.shared.data(for: login)
        XCTAssertEqual((loginResponse as? HTTPURLResponse)?.statusCode, 200)
        let tokenReply = try JSONSerialization.jsonObject(with: loginBody) as? [String: Any]
        return try XCTUnwrap(tokenReply?["access_token"] as? String)
    }

    private func apiJSON(_ path: String, token: String) async throws -> Any {
        var request = URLRequest(url: URL(string: endpoint + "/" + path)!)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, "GET /\(path) failed")
        return try JSONSerialization.jsonObject(with: data)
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
