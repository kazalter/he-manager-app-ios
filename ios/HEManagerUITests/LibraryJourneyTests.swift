import XCTest

final class LibraryJourneyTests: XCTestCase {
    private let endpoint = ProcessInfo.processInfo.environment["HE_FIXTURE_ENDPOINT"] ?? "http://127.0.0.1:18642"

    @MainActor private func mediaKindSwitcher(in app: XCUIApplication) -> XCUIElement {
        if #available(iOS 26.0, *) {
            app.tabBars["library-media-kind"]
        } else {
            app.segmentedControls["library-media-kind"]
        }
    }

    @MainActor func testWorthBrowsing() async throws {
        let app = try await startFixture()
        switchTab("收藏", in: app)
        let switcher = mediaKindSwitcher(in: app)
        XCTAssertTrue(switcher.waitForExistence(timeout: 5))
        XCTAssertEqual(switcher.buttons.count, 5)
        switcher.buttons["音频"].tap()
        XCTAssertTrue(switcher.buttons["音频"].isSelected)
        switcher.buttons["全部"].tap()
        let favoritesSize = switcher.frame.size
        keepScreenshot(app, name: "收藏-全部")
        let link = app.navigationBars.buttons["推荐收藏"]
        XCTAssertTrue(link.waitForExistence(timeout: 8))
        link.tap()
        let manga = app.buttons["media-4"]
        let video = app.buttons["media-2"]
        XCTAssertTrue(app.staticTexts["3 次 · 3 天"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["4 次 · 2 天"].exists)
        XCTAssertTrue(manga.exists && video.exists)
        XCTAssertFalse(app.buttons["media-5"].exists)
        XCTAssertLessThan(manga.frame.minX, video.frame.minX)
        XCTAssertEqual(switcher.buttons.count, 3)
        XCTAssertEqual(switcher.frame.size, favoritesSize)
        keepScreenshot(app, name: "推荐收藏")
        switcher.buttons["视频"].tap()
        XCTAssertTrue(switcher.buttons["视频"].isSelected)
        XCTAssertTrue(video.waitForExistence(timeout: 5))
        XCTAssertTrue(manga.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["media-5"].exists)
        back(app)
        switchTab("更多", in: app)
        tapMoreRow("推荐收藏", in: app)
        let heart = app.buttons["worth-favorite-4"]
        XCTAssertTrue(heart.waitForExistence(timeout: 8))
        heart.tap()
        XCTAssertTrue(manga.waitForNonExistence(timeout: 8))
        XCTAssertTrue(video.exists)
        switchTab("收藏", in: app)
        XCTAssertTrue(manga.waitForExistence(timeout: 8))
        manga.press(forDuration: 0.8)
        app.buttons["作品详情"].tap()
        let favorite = app.buttons["favorite"]
        XCTAssertTrue(favorite.waitForExistence(timeout: 8))
        XCTAssertEqual(favorite.label, "取消收藏")
        favorite.tap()
        XCTAssertTrue(favorite.wait(for: \.label, toEqual: "加入收藏", timeout: 8))
        back(app)
        switchTab("更多", in: app)
        XCTAssertTrue(heart.waitForExistence(timeout: 8))
    }

    @MainActor func testPersonalPreferences() async throws {
        let app = try await startFixture()
        switchTab("更多", in: app)
        tapMoreRow("数据看板", in: app)
        let preferences = element("stats-preferences", in: app)
        XCTAssertTrue(preferences.waitForExistence(timeout: 10))
        preferences.tap()
        XCTAssertTrue(element("personal-preferences", in: app).waitForExistence(timeout: 8))
        for range in ["7 天", "90 天", "30 天"] {
            let button = app.segmentedControls.buttons[range].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            button.tap()
            XCTAssertTrue(app.staticTexts["有效观看"].waitForExistence(timeout: 8))
        }
        keepScreenshot(app, name: "个人偏好")
    }

    @MainActor func testLibraryMediaKindSwitcher() async throws {
        let app = try await startFixture()
        switchTab("媒体库", in: app)
        let switcher = mediaKindSwitcher(in: app)
        XCTAssertTrue(switcher.waitForExistence(timeout: 5))
        let all = switcher.buttons["全部"]
        XCTAssertTrue(all.isSelected)
        let switcherTop = switcher.frame.minY
        keepScreenshot(app, name: "媒体库-全部")

        let kinds = [("视频", 2), ("漫画", 4), ("图片", 3), ("音频", 1)]
        for (label, id) in kinds {
            let segment = switcher.buttons[label]
            segment.tap()
            XCTAssertTrue(segment.isSelected)
            XCTAssertFalse(all.isSelected)
            XCTAssertEqual(switcher.frame.minY, switcherTop, accuracy: 1)
            XCTAssertTrue(app.buttons["media-\(id)"].waitForExistence(timeout: 8))
            for (_, otherID) in kinds where otherID != id {
                XCTAssertFalse(app.buttons["media-\(otherID)"].exists)
            }
        }
        keepScreenshot(app, name: "媒体库-音频")

        for (label, _) in kinds.reversed() {
            switcher.buttons[label].tap()
        }
        all.tap()
        XCTAssertTrue(all.isSelected)
        XCTAssertTrue(app.buttons["media-4"].waitForExistence(timeout: 8))
        XCTAssertTrue(scrollDownTo(app.buttons["media-2"], in: app, maxSwipes: 3))
        signOutFromMore(app)
    }

    @MainActor func testDirectViewingAndDetailsBrowser() async throws {
        let app = try await startFixture()
        switchTab("媒体库", in: app)
        for (kind, id, viewer) in [("漫画", 4, "readerImage"), ("图片", 3, "readerImage"),
                                   ("视频", 2, "nativePlayer"), ("音频", 1, "track-1")] {
            app.buttons[kind].tap()
            let card = app.buttons["media-\(id)"]
            XCTAssertTrue(card.waitForExistence(timeout: 8))
            card.tap()
            XCTAssertTrue(element(viewer, in: app).waitForExistence(timeout: 10), kind)
            closeDirectViewer(app)
            XCTAssertTrue(card.waitForExistence(timeout: 8))
            XCTAssertFalse(app.buttons["openMedia"].exists)
        }

        switchTab("更多", in: app)
        tapMoreRow("作品详情", in: app)
        XCTAssertTrue(app.textFields["library-search"].waitForExistence(timeout: 8))
        app.buttons["漫画"].tap()
        let manga = app.buttons["media-4"]
        XCTAssertTrue(manga.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["media-1"].exists)
        manga.tap()
        XCTAssertTrue(app.buttons["openMedia"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["favorite"].exists)
        back(app)
        XCTAssertTrue(app.buttons["漫画"].isSelected)
        switchTab("媒体库", in: app)
        let audio = app.buttons["media-1"]
        XCTAssertTrue(audio.waitForExistence(timeout: 8))
        XCTAssertFalse(manga.exists)
        audio.press(forDuration: 0.8)
        app.buttons["作品详情"].tap()
        XCTAssertTrue(app.buttons["openMedia"].waitForExistence(timeout: 8))
        back(app)
        signOutFromMore(app)
    }

    @MainActor private func closeDirectViewer(_ app: XCUIApplication) {
        let close = app.buttons["closeViewer"]
        if !close.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        close.tap()
        XCTAssertTrue(waitForDisappearance(close, timeout: 6))
        XCTAssertFalse(app.buttons["openMedia"].exists)
    }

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
        let clearFilters = app.buttons["清除 1 项筛选"]
        clearFilters.tap()
        XCTAssertTrue(waitForDisappearance(clearFilters, timeout: 8))
        app.buttons["显示方式"].tap()
        app.buttons["2 列海报"].tap()
        app.buttons["漫画"].tap()
        XCTAssertTrue(book.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["media-2"].exists)
        book.press(forDuration: 0.8)
        app.buttons["作品详情"].tap()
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
        let currentPage = element("readerImage", in: app)
        while app.buttons["上一页"].isEnabled {
            let previousLabel = currentPage.label
            app.buttons["上一页"].tap()
            let pageChanged = expectation(for: NSPredicate(format: "exists == true AND label != %@", previousLabel),
                                          evaluatedWith: currentPage)
            await fulfillment(of: [pageChanged], timeout: 8)
        }
        next.tap()
        let pageTwo = expectation(for: NSPredicate(format: "label == %@", "第 2 页"), evaluatedWith: currentPage)
        await fulfillment(of: [pageTwo], timeout: 10)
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

        book.tap()
        XCTAssertTrue(element("readerImage", in: app).waitForExistence(timeout: 10))
        closeDirectViewer(app)
        XCTAssertTrue(book.waitForExistence(timeout: 8))

        app.tabBars.buttons["更多"].tap()
        app.buttons["创作者"].tap()
        app.staticTexts["Fixture Studio"].tap()
        let creatorWork = app.buttons["creator-work-4"]
        XCTAssertTrue(creatorWork.waitForExistence(timeout: 8))
        creatorWork.tap()
        XCTAssertTrue(element("readerImage", in: app).waitForExistence(timeout: 8))
        closeDirectViewer(app)

        app.tabBars.buttons["发现"].tap()
        XCTAssertTrue(app.staticTexts["已同步收藏"].waitForExistence(timeout: 8))
        let discoverShot = XCTAttachment(screenshot: app.screenshot())
        discoverShot.name = "发现"
        discoverShot.lifetime = .keepAlways
        add(discoverShot)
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

    @MainActor func testDirectPlaybackAndProgress() async throws {
        let app = try await startFixture()
        switchTab("媒体库", in: app)
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        for (kind, id) in [("图片", 3), ("视频", 2), ("音频", 1)] {
            app.buttons[kind].tap()
            let work = app.buttons["media-\(id)"]
            XCTAssertTrue(work.waitForExistence(timeout: 8))
            work.tap()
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
            } else {
                // Immersive X-style video player + Telegram horizontal swipe switching.
                XCTAssertTrue(element("nativePlayer", in: app).waitForExistence(timeout: 8))
                XCTAssertFalse(app.buttons["上一个"].exists)
                XCTAssertFalse(app.buttons["下一个"].exists)
                // Swipe horizontally in the middle of the screen to switch to neighboring video and back.
                let midRight = app.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.50))
                let midLeft = app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.50))
                midLeft.press(forDuration: 0.05, thenDragTo: midRight, withVelocity: .fast, thenHoldForDuration: 0)
                try await Task.sleep(for: .seconds(1))
                center.tap()
                XCTAssertTrue(element("video-fullscreen-toggle", in: app).waitForExistence(timeout: 6))
                XCTAssertTrue(app.staticTexts["1 / 2"].waitForExistence(timeout: 6))
                let videoShot = XCTAttachment(screenshot: app.screenshot())
                videoShot.name = "全屏视频播放器"
                videoShot.lifetime = .keepAlways
                add(videoShot)
                midRight.press(forDuration: 0.05, thenDragTo: midLeft, withVelocity: .fast, thenHoldForDuration: 0)
                // Wait for AVPlayer to decode real fixture media and write a position.
                try await Task.sleep(for: .seconds(4))
                if !app.buttons["closeViewer"].exists { center.tap() }
                XCTAssertTrue(app.buttons["closeViewer"].waitForExistence(timeout: 6))
                app.buttons["closeViewer"].tap()
            }
            XCTAssertTrue(work.waitForExistence(timeout: 8))
            XCTAssertFalse(app.buttons["openMedia"].exists)
            if kind != "图片" {
                let token = try await adminToken()
                let saved = try await apiJSON("mobile/media/\(id)", token: token) as? [String: Any]
                XCTAssertGreaterThan(saved?["progress"] as? Int ?? 0, 0)
            }
        }
        signOutFromMore(app)
    }

    @MainActor func testVideoLoopsAndPausesAtEnd() async throws {
        let app = try await startFixture()
        switchTab("媒体库", in: app)
        app.buttons["视频"].tap()
        let video = app.buttons["media-2"]
        XCTAssertTrue(video.waitForExistence(timeout: 8))
        video.tap()
        XCTAssertTrue(element("nativePlayer", in: app).waitForExistence(timeout: 8))

        let order = app.buttons["video-order-toggle"]
        let progress = element("视频进度", in: app)
        let playerTap = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        let position = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["1 / 2", "2 / 2"])).firstMatch
        let play = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "播放", "openMedia")).firstMatch
        let pause = app.buttons["暂停"].firstMatch

        func revealControls() {
            for _ in 0..<3 {
                if order.exists { return }
                playerTap.tap()
                if order.waitForExistence(timeout: 2) { return }
            }
            XCTFail("视频播放控件未显示")
        }

        func selectOrder(_ name: String) {
            for _ in 0..<4 {
                revealControls()
                if order.value as? String == name { return }
                order.tap()
            }
            XCTAssertEqual(order.value as? String, name)
        }

        func playNearEnd() {
            revealControls()
            if pause.exists { pause.tap() }
            XCTAssertTrue(play.waitForExistence(timeout: 5))
            progress.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: 0.5)).tap()
            XCTAssertEqual(progress.value as? String, "0:06")
            play.tap()
        }

        selectOrder("循环本视频")
        let originalPosition = position.label
        playNearEnd()
        let restarted = expectation(
            for: NSPredicate(format: "value IN %@", ["0:00", "0:01", "0:02"]),
            evaluatedWith: progress
        )
        await fulfillment(of: [restarted], timeout: 4)
        revealControls()
        XCTAssertTrue(pause.exists, "循环从头播放后应继续播放")
        XCTAssertEqual(position.label, originalPosition)

        selectOrder("播放完暂停")
        playNearEnd()
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        XCTAssertEqual(progress.value as? String, "0:08")
        XCTAssertEqual(position.label, originalPosition)
        app.buttons["closeViewer"].tap()
    }

    @MainActor func testVideoPlaylistAndCinemaControls() async throws {
        // A resumed eight-second fixture can otherwise auto-advance during the manual switch check.
        let app = try await startFixture(extraArguments: ["-videoPlaybackOrder", "pauseAtEnd"])
        switchTab("媒体库", in: app)
        app.buttons["视频"].tap()
        let video = app.buttons["media-2"]
        XCTAssertTrue(video.waitForExistence(timeout: 8))
        video.tap()
        XCTAssertTrue(element("nativePlayer", in: app).waitForExistence(timeout: 8))

        let playerTap = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        let playlistButton = app.buttons["video-playlist-toggle"]
        let lockButton = app.buttons["video-lock-toggle"]
        let position = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["1 / 2", "2 / 2"])).firstMatch

        func revealControls() {
            for _ in 0..<3 {
                if playlistButton.exists { return }
                playerTap.tap()
                if playlistButton.waitForExistence(timeout: 2) { return }
            }
            XCTFail("视频播放控件未显示")
        }

        revealControls()
        let pause = app.buttons["暂停"].firstMatch
        if pause.exists { pause.tap() }
        keepScreenshot(app, name: "美化后视频播放器控件")
        XCTAssertTrue(app.buttons["video-favorite-toggle"].exists)
        XCTAssertTrue(app.buttons["video-more-menu"].exists)
        XCTAssertTrue(lockButton.exists)

        app.buttons["video-fullscreen-toggle"].tap()
        XCTAssertTrue(app.buttons["video-aspect-toggle"].waitForExistence(timeout: 5))
        let landscape = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        landscape.name = "视频播放器-横屏"
        landscape.lifetime = .keepAlways
        add(landscape)
        app.buttons["video-fullscreen-toggle"].tap()
        XCTAssertTrue(app.buttons["video-aspect-toggle"].waitForNonExistence(timeout: 5))

        let startPosition = position.label
        playlistButton.tap()
        XCTAssertTrue(app.staticTexts["播放列表"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["playlist-item-0"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["playlist-item-1"].waitForExistence(timeout: 5))
        keepScreenshot(app, name: "视频播放列表抽屉")

        // Verify scrolling down or swiping horizontally inside the open playlist drawer does not
        // dismiss the video or switch videos.
        let listTop = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.68))
        let listBottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.90))
        listTop.press(forDuration: 0.05, thenDragTo: listBottom)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(element("nativePlayer", in: app).exists, "展开播放列表时下滑不应退出视频")
        XCTAssertTrue(app.staticTexts["播放列表"].exists)

        let listRight = app.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: 0.72))
        let listLeft = app.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: 0.72))
        listRight.press(forDuration: 0.05, thenDragTo: listLeft)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(app.staticTexts["播放列表"].exists, "展开播放列表时左右滑不应切换视频")

        let targetItem = startPosition == "1 / 2" ? "playlist-item-1" : "playlist-item-0"
        let expectedPosition = startPosition == "1 / 2" ? "2 / 2" : "1 / 2"
        app.buttons[targetItem].tap()
        try await Task.sleep(for: .milliseconds(700))
        revealControls()
        XCTAssertEqual(position.label, expectedPosition)

        // Screen lock & unlock
        lockButton.tap()
        let unlockButton = app.buttons["video-unlock-button"]
        XCTAssertTrue(unlockButton.waitForExistence(timeout: 5))
        XCTAssertFalse(playlistButton.exists)
        unlockButton.tap()
        XCTAssertTrue(playlistButton.waitForExistence(timeout: 5))

        app.buttons["closeViewer"].tap()
    }

    @MainActor func testViewerStripZoomImageStripAndLandscapeCentering() async throws {
        let app = try await startFixture()
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))

        // 1. Manga strip double-tap zoom in & zoom out
        app.buttons["漫画"].tap()
        let manga = app.buttons["media-4"]
        XCTAssertTrue(manga.waitForExistence(timeout: 8))
        manga.tap()
        XCTAssertTrue(app.descendants(matching: .any)["readerImage"].waitForExistence(timeout: 10)
                      || element("comicStrip", in: app).waitForExistence(timeout: 2))
        if !app.buttons["阅读方式"].exists { center.tap() }
        XCTAssertTrue(app.buttons["阅读方式"].waitForExistence(timeout: 6))
        app.buttons["阅读方式"].tap()
        app.buttons["长条滚动"].tap()
        let strip = element("comicStrip", in: app)
        XCTAssertTrue(strip.waitForExistence(timeout: 8))
        let stripCenter = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        stripCenter.doubleTap()
        try await Task.sleep(for: .milliseconds(450))
        stripCenter.doubleTap()
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertTrue(strip.exists)
        if !app.buttons["阅读方式"].exists { center.tap() }
        XCTAssertTrue(app.buttons["阅读方式"].waitForExistence(timeout: 6))
        app.buttons["阅读方式"].tap()
        app.buttons["单页翻阅"].tap()
        if !app.buttons["closeViewer"].exists { center.tap() }
        XCTAssertTrue(app.buttons["closeViewer"].waitForExistence(timeout: 6))
        app.buttons["closeViewer"].tap()
        XCTAssertTrue(manga.waitForExistence(timeout: 8))

        // 2. Image strip mode toggle + zoom
        app.buttons["图片"].tap()
        let photo = app.buttons["media-3"]
        XCTAssertTrue(photo.waitForExistence(timeout: 8))
        photo.tap()
        XCTAssertTrue(element("readerImage", in: app).waitForExistence(timeout: 8)
                      || element("imageStrip", in: app).waitForExistence(timeout: 2))
        if !app.buttons["阅读方式"].exists { center.tap() }
        XCTAssertTrue(app.buttons["阅读方式"].waitForExistence(timeout: 6))
        app.buttons["阅读方式"].tap()
        app.buttons["长条滚动"].tap()
        let imageStrip = element("imageStrip", in: app)
        XCTAssertTrue(imageStrip.waitForExistence(timeout: 8))
        let imageStripCenter = imageStrip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        imageStripCenter.doubleTap()
        try await Task.sleep(for: .milliseconds(450))
        imageStripCenter.doubleTap()
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertTrue(imageStrip.exists)
        if !app.buttons["阅读方式"].exists { center.tap() }
        XCTAssertTrue(app.buttons["阅读方式"].waitForExistence(timeout: 6))
        app.buttons["阅读方式"].tap()
        app.buttons["单页翻阅"].tap()
        XCTAssertTrue(element("readerImage", in: app).waitForExistence(timeout: 8))
        if !app.buttons["closeViewer"].exists { center.tap() }
        XCTAssertTrue(app.buttons["closeViewer"].waitForExistence(timeout: 6))
        app.buttons["closeViewer"].tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 8))

        // 3. Landscape fullscreen video exact centering
        app.buttons["视频"].tap()
        let video = app.buttons["media-2"]
        XCTAssertTrue(video.waitForExistence(timeout: 8))
        video.tap()
        let player = element("nativePlayer", in: app)
        XCTAssertTrue(player.waitForExistence(timeout: 8))
        center.tap()
        let fullscreenToggle = element("video-fullscreen-toggle", in: app)
        XCTAssertTrue(fullscreenToggle.waitForExistence(timeout: 6))
        if app.buttons["暂停"].exists { app.buttons["暂停"].tap() }
        fullscreenToggle.tap()
        let landscapeDeadline = Date().addingTimeInterval(8)
        while Date() < landscapeDeadline {
            if app.frame.width > app.frame.height && player.frame.width > player.frame.height {
                break
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        try await Task.sleep(for: .milliseconds(400))
        let appFrame = app.frame
        let playerFrame = player.frame
        XCTAssertGreaterThan(appFrame.width, appFrame.height, "应进入横屏全屏: appFrame=\(appFrame)")
        XCTAssertEqual(playerFrame.minX, appFrame.minX, accuracy: 1.5, "appFrame=\(appFrame) playerFrame=\(playerFrame)")
        XCTAssertEqual(playerFrame.minY, appFrame.minY, accuracy: 1.5, "appFrame=\(appFrame) playerFrame=\(playerFrame)")
        XCTAssertEqual(playerFrame.midX, appFrame.midX, accuracy: 1.5, "appFrame=\(appFrame) playerFrame=\(playerFrame)")
        XCTAssertEqual(playerFrame.midY, appFrame.midY, accuracy: 1.5, "appFrame=\(appFrame) playerFrame=\(playerFrame)")
        XCTAssertEqual(playerFrame.width, appFrame.width, accuracy: 1.5, "appFrame=\(appFrame) playerFrame=\(playerFrame)")
        XCTAssertEqual(playerFrame.height, appFrame.height, accuracy: 1.5, "appFrame=\(appFrame) playerFrame=\(playerFrame)")
        keepScreenshot(app, name: "横屏全屏视频")

        let landscapeCenter = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        if !fullscreenToggle.exists { landscapeCenter.tap() }
        XCTAssertTrue(fullscreenToggle.waitForExistence(timeout: 6))
        fullscreenToggle.tap()
        let portraitDeadline = Date().addingTimeInterval(8)
        while Date() < portraitDeadline {
            if app.frame.height > app.frame.width { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertGreaterThan(app.frame.height, app.frame.width)
        if !app.buttons["closeViewer"].exists { center.tap() }
        XCTAssertTrue(app.buttons["closeViewer"].waitForExistence(timeout: 6))
        app.buttons["closeViewer"].tap()
        XCTAssertTrue(video.waitForExistence(timeout: 8))

        signOutFromMore(app)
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
        XCTAssertTrue(element("readerImage", in: app).waitForExistence(timeout: 8))
        closeDirectViewer(app)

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
        XCTAssertTrue(element("readerImage", in: app).waitForExistence(timeout: 8))
        closeDirectViewer(app)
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
        XCTAssertTrue(app.buttons["track-1"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["track-2"].exists)
        app.buttons["closeViewer"].tap()

        try await verifyExternalReadback(imported: [301], pending: [])
        signOutFromMore(app)
        try enterFixture(app, username: "ios-reader")
        switchTab("发现", in: app)
        XCTAssertTrue(app.staticTexts["暂无发现内容"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["随机漫游"].exists)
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
        XCTAssertTrue(element("readerImage", in: app).waitForExistence(timeout: 10))
        closeDirectViewer(app)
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
        let app = try await startFixture(readyMediaID: nil, extraArguments: ["-videoPlaybackOrder", "pauseAtEnd"])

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

        let pagePicker = element("pagination-jump", in: app)
        XCTAssertFalse(pagePicker.isHittable, "帖子分页应放在列表末尾")
        XCTAssertTrue(scrollDownTo(pagePicker, in: app, maxSwipes: 30, requireHittable: true))
        pagePicker.tap()
        let secondPage = app.buttons["pagination-page-2"]
        XCTAssertTrue(secondPage.waitForExistence(timeout: 8))
        secondPage.tap()
        let post151 = element("pawchive-post-pawchive:fanbox:fixture-artist:post-151", in: app)
        XCTAssertTrue(waitAndScrollDownTo(post151, in: app, timeout: 12, maxSwipes: 6))
        post151.tap()
        let openReader = element("pawchive-open-image-reader", in: app)
        XCTAssertTrue(openReader.waitForExistence(timeout: 8))
        openReader.tap()
        let activeImage = element("readerImage", in: app)
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        if !activeImage.waitForExistence(timeout: 4), element("imageStrip", in: app).exists {
            if !app.buttons["阅读方式"].exists { center.tap() }
            app.buttons["阅读方式"].tap()
            app.buttons["单页翻阅"].tap()
        }
        XCTAssertTrue(activeImage.waitForExistence(timeout: 8))
        let toPrevious = app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.5))
        toPrevious.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.5)))
        await fulfillment(of: [expectation(for: NSPredicate(format: "label == %@", "art-150.jpg"), evaluatedWith: activeImage)], timeout: 8)
        if !app.buttons["closeViewer"].exists { center.tap() }
        app.buttons["closeViewer"].tap()
        XCTAssertTrue(app.staticTexts["Fixture Pawchive gallery entry 150"].waitForExistence(timeout: 8))
        back(app)

        let post152 = element("pawchive-post-pawchive:fanbox:fixture-artist:post-152", in: app)
        XCTAssertTrue(waitAndScrollDownTo(post152, in: app, timeout: 12, maxSwipes: 6))
        XCTAssertFalse(post101.isHittable)
        post152.tap()

        let attachmentLayout = app.buttons["pawchive-attachments-display-mode"]
        XCTAssertTrue(attachmentLayout.waitForExistence(timeout: 8))
        attachmentLayout.tap()
        app.buttons["4 列网格"].tap()
        XCTAssertFalse(pagePicker.isHittable, "附件分页应放在列表末尾")
        XCTAssertTrue(scrollDownTo(pagePicker, in: app, maxSwipes: 12, requireHittable: true))
        pagePicker.tap()
        let pageInput = app.textFields["pagination-input"]
        XCTAssertTrue(pageInput.waitForExistence(timeout: 8))
        pageInput.tap()
        pageInput.typeText("2")
        app.buttons["pagination-go"].tap()
        XCTAssertTrue(app.staticTexts["gallery-36.jpg"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["art-152.jpg"].isHittable)
        attachmentLayout.tap()
        app.buttons["详细列表"].tap()
        back(app)

        XCTAssertTrue(post152.waitForExistence(timeout: 8), "从详情返回时保留当前帖子页")
        let previousPage = app.buttons["pagination-prev"]
        XCTAssertTrue(scrollDownTo(previousPage, in: app, maxSwipes: 6, requireHittable: true))
        previousPage.tap()
        XCTAssertTrue(post101.waitForExistence(timeout: 10))
        post101.tap()

        let clip = app.staticTexts["clip.mp4"]
        XCTAssertTrue(waitAndScrollDownTo(clip, in: app, timeout: 10, maxSwipes: 5))
        clip.tap()
        let player = element("pawchiveActiveVideo", in: app)
        XCTAssertTrue(player.waitForExistence(timeout: 8))
        XCTAssertEqual(player.frame.minY, app.frame.minY, accuracy: 4)
        XCTAssertEqual(player.frame.maxY, app.frame.maxY, accuracy: 4)
        XCTAssertFalse(app.navigationBars["clip.mp4"].exists)
        let playerTap = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        let settings = app.buttons["video-more-menu"]
        if !settings.exists { playerTap.tap() }
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        XCTAssertTrue(element("视频进度", in: app).waitForExistence(timeout: 8))
        keepScreenshot(app, name: "Pawchive 全屏视频控件")
        let close = app.buttons["closeViewer"]
        if !close.exists { playerTap.tap() }
        close.tap()
        XCTAssertTrue(app.navigationBars["帖子详情"].waitForExistence(timeout: 8))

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
        XCTAssertTrue(element("readerImage", in: app).waitForExistence(timeout: 10)
                      || element("nativePlayer", in: app).waitForExistence(timeout: 5))
        closeDirectViewer(app)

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

    @MainActor func testDiscoverViewModes() async throws {
        let app = try await startFixture(readyMediaID: nil)

        switchTab("发现", in: app)
        let discoverDisplay = element("discover-synced-display-mode", in: app)
        XCTAssertTrue(discoverDisplay.waitForExistence(timeout: 8))
        for catalog in ["WNACG", "X", "ASMR", "Pawchive"] {
            XCTAssertTrue(element("external-catalog-\(catalog)", in: app).exists)
        }
        XCTAssertFalse(app.staticTexts["随机漫游"].exists)
        XCTAssertFalse(app.buttons["换一批"].exists)
        keepScreenshot(app, name: "发现-来源和已同步收藏")
        discoverDisplay.tap()
        app.buttons["2 列网格"].tap()
        discoverDisplay.tap()
        app.buttons["详细列表"].tap()

        // WNACG view modes + status filter
        element("external-catalog-WNACG", in: app).tap()
        let work101 = element("external-work-101", in: app)
        XCTAssertTrue(work101.waitForExistence(timeout: 10))
        let extDisplay = element("external-display-mode", in: app)
        extDisplay.tap()
        app.buttons["2 列网格"].tap()
        XCTAssertTrue(work101.waitForExistence(timeout: 8))
        element("external-filter-imported", in: app).tap()
        XCTAssertTrue(work101.waitForExistence(timeout: 6))
        XCTAssertFalse(element("external-work-102", in: app).exists)
        element("external-filter-all", in: app).tap()
        XCTAssertTrue(element("external-work-102", in: app).waitForExistence(timeout: 6))
        extDisplay.tap()
        app.buttons["详细列表"].tap()
        back(app)

        // X posts display mode
        element("external-catalog-X", in: app).tap()
        XCTAssertTrue(element("x-source-view", in: app).waitForExistence(timeout: 10))
        let xDisplay = element("x-posts-display-mode", in: app)
        XCTAssertTrue(scrollDownTo(xDisplay, in: app, maxSwipes: 6, requireHittable: true))
        xDisplay.tap()
        app.buttons["2 列网格"].tap()
        XCTAssertTrue(scrollDownTo(element("x-post-1", in: app), in: app, maxSwipes: 6))
        XCTAssertTrue(scrollUpTo(xDisplay, in: app, maxSwipes: 4, requireHittable: true))
        xDisplay.tap()
        app.buttons["详细列表"].tap()
        back(app)
        signOutFromMore(app)
    }

    @MainActor func testPawchiveMixedReader() async throws {
        let app = try await startFixture(readyMediaID: nil, extraArguments: ["-videoPlaybackOrder", "pauseAtEnd"])
        switchTab("发现", in: app)
        element("external-catalog-Pawchive", in: app).tap()
        XCTAssertTrue(element("pawchive-view", in: app).waitForExistence(timeout: 10))
        let creatorsDisplay = element("pawchive-creators-display-mode", in: app)
        XCTAssertTrue(creatorsDisplay.waitForExistence(timeout: 8))
        creatorsDisplay.tap()
        app.buttons["2 列网格"].tap()

        let searchField = element("pawchive-search", in: app)
        XCTAssertTrue(searchField.waitForExistence(timeout: 8))
        searchField.tap()
        searchField.typeText("Fixture Artist\n")

        let creatorRow = element("pawchive-creator-fanbox:fixture-artist", in: app)
        XCTAssertTrue(creatorRow.waitForExistence(timeout: 10))
        creatorRow.tap()

        let post101 = element("pawchive-post-pawchive:fanbox:fixture-artist:post-101", in: app)
        XCTAssertTrue(post101.waitForExistence(timeout: 12))
        let postsDisplay = element("pawchive-posts-display-mode", in: app)
        XCTAssertTrue(postsDisplay.waitForExistence(timeout: 8))
        postsDisplay.tap()
        app.buttons["2 列网格"].tap()
        XCTAssertTrue(post101.waitForExistence(timeout: 8))
        postsDisplay.tap()
        app.buttons["详细列表"].tap()
        XCTAssertTrue(post101.waitForExistence(timeout: 8))
        post101.tap()

        let openReader = element("pawchive-open-image-reader", in: app)
        XCTAssertTrue(openReader.waitForExistence(timeout: 10))
        openReader.tap()

        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let readerImage = element("readerImage", in: app)
        let existingStrip = element("imageStrip", in: app)
        if !readerImage.waitForExistence(timeout: 4), existingStrip.exists {
            if !app.buttons["阅读方式"].exists { center.tap() }
            if app.buttons["阅读方式"].waitForExistence(timeout: 6) {
                app.buttons["阅读方式"].tap()
                app.buttons["单页翻阅"].tap()
            }
        }
        XCTAssertTrue(readerImage.waitForExistence(timeout: 10))

        let swipeStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.5))
        let swipeEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.5))

        swipeStart.press(forDuration: 0.05, thenDragTo: swipeEnd)
        await fulfillment(of: [expectation(for: NSPredicate(format: "label == %@", "page2.jpg"), evaluatedWith: readerImage)], timeout: 8)

        swipeStart.press(forDuration: 0.05, thenDragTo: swipeEnd)
        let video = element("pawchiveActiveVideo", in: app)
        XCTAssertTrue(video.waitForExistence(timeout: 8), "同帖的图片应顺序接上视频")
        swipeStart.press(forDuration: 0.05, thenDragTo: swipeEnd)
        let post102Notice = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Fixture Pawchive retry gallery")).firstMatch
        XCTAssertTrue(post102Notice.waitForExistence(timeout: 8), "视频应接上下一帖的图片")

        swipeStart.press(forDuration: 0.05, thenDragTo: swipeEnd)
        XCTAssertTrue(video.waitForExistence(timeout: 8), "应跳过不支持的附件并进入下一篇视频帖")

        let fullscreen = app.buttons["video-fullscreen-toggle"]
        if !fullscreen.exists { center.tap() }
        XCTAssertTrue(fullscreen.waitForExistence(timeout: 8))
        fullscreen.tap()
        await fulfillment(of: [expectation(for: NSPredicate { _, _ in app.frame.width > app.frame.height },
                                            evaluatedWith: app)], timeout: 8)
        swipeStart.press(forDuration: 0.05, thenDragTo: swipeEnd)
        await fulfillment(of: [expectation(for: NSPredicate(format: "label == %@", "art-105.jpg"), evaluatedWith: readerImage)], timeout: 8)
        XCTAssertGreaterThan(app.frame.width, app.frame.height, "横屏切到图片后保持横屏")
        swipeEnd.press(forDuration: 0.05, thenDragTo: swipeStart)
        XCTAssertTrue(video.waitForExistence(timeout: 8))
        if !fullscreen.exists { center.tap() }
        XCTAssertTrue(fullscreen.waitForExistence(timeout: 8))
        fullscreen.tap()
        await fulfillment(of: [expectation(for: NSPredicate { _, _ in app.frame.height > app.frame.width },
                                            evaluatedWith: app)], timeout: 8)

        let pullStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.24))
        let pullEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.79))
        pullStart.press(forDuration: 0.05, thenDragTo: pullEnd)
        XCTAssertTrue(app.staticTexts["Fixture Pawchive video only"].waitForExistence(timeout: 8), "下滑退出后应显示正在看的帖子详情")
        XCTAssertTrue(app.navigationBars["帖子详情"].exists)
        back(app)

        let post102 = element("pawchive-post-pawchive:fanbox:fixture-artist:post-102", in: app)
        XCTAssertTrue(waitAndScrollDownTo(post102, in: app, timeout: 10, maxSwipes: 4))
        post102.tap()
        XCTAssertTrue(openReader.waitForExistence(timeout: 8))
        openReader.tap()
        XCTAssertTrue(readerImage.waitForExistence(timeout: 8))
        if !app.buttons["阅读方式"].exists { center.tap() }
        XCTAssertTrue(app.buttons["阅读方式"].waitForExistence(timeout: 6))
        app.buttons["阅读方式"].tap()
        app.buttons["长条滚动"].tap()

        let strip = element("imageStrip", in: app)
        XCTAssertTrue(strip.waitForExistence(timeout: 8))
        if !app.buttons["closeViewer"].exists { center.tap() }
        let pageInput = app.buttons["reader-page-input"]
        XCTAssertTrue(pageInput.waitForExistence(timeout: 6))
        let countBeforeLabel = pageInput.staticTexts.firstMatch.label
        let beforeTotal = Int(countBeforeLabel.split(separator: "/").last?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
        center.tap()

        let bottomStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        let bottomEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.14))
        // Scroll to bottom and pull up past 78pt threshold to append the next image post directly
        bottomStart.press(forDuration: 0.05, thenDragTo: bottomEnd)
        try await Task.sleep(for: .seconds(0.8))
        bottomStart.press(forDuration: 0.05, thenDragTo: bottomEnd)
        try await Task.sleep(for: .seconds(1.8))

        // Scroll slightly further into the appended image and verify total slide count grew
        bottomStart.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)))
        try await Task.sleep(for: .seconds(0.6))
        center.tap()
        XCTAssertTrue(pageInput.waitForExistence(timeout: 6))
        let countAfterLabel = pageInput.staticTexts.firstMatch.label
        let afterTotal = Int(countAfterLabel.split(separator: "/").last?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
        XCTAssertGreaterThan(afterTotal, beforeTotal, "卷轴模式触底上拉后总图片数应增加（\(countBeforeLabel) -> \(countAfterLabel)）")
        XCTAssertTrue(element("strip-bottom-footer", in: app).exists)

        if app.buttons["closeViewer"].exists { center.tap() }
        let edgeStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        let edgeEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.5))
        edgeStart.press(forDuration: 0.05, thenDragTo: edgeEnd)
        XCTAssertTrue(openReader.waitForExistence(timeout: 8), "卷轴模式从屏幕左缘右滑应返回帖子详情")

        openReader.tap()
        XCTAssertTrue(strip.waitForExistence(timeout: 8))
        center.tap()
        app.buttons["阅读方式"].tap()
        app.buttons["单页翻阅"].tap()
        XCTAssertTrue(readerImage.waitForExistence(timeout: 8))
        edgeStart.press(forDuration: 0.05, thenDragTo: edgeEnd)
        XCTAssertTrue(element("pawchiveMediaPager", in: app).exists, "单页翻阅中的右滑仍在混排阅读器内")
        if !app.buttons["closeViewer"].exists { center.tap() }
        app.buttons["closeViewer"].tap()
        back(app)
        back(app)
        if creatorsDisplay.waitForExistence(timeout: 6) {
            creatorsDisplay.tap()
            app.buttons["详细列表"].tap()
        }
        signOutFromMore(app)
    }

    @MainActor func testLibraryPaginationAndCrossPageReading() async throws {
        let app = try await startFixture(readyMediaID: nil)
        let nextButton = element("pagination-next", in: app)
        guard scrollDownTo(nextButton, in: app, maxSwipes: 20, requireHittable: true) else {
            throw XCTSkip("此测试需使用 HE_FIXTURE_EXTRA_IMAGES=40 HE_FIXTURE_EXTRA_MANGA=1 启动测试库。")
        }

        let jumpButton = element("pagination-jump", in: app)
        XCTAssertTrue(jumpButton.label.contains("1 / 2"))
        nextButton.tap()
        let page2Label = NSPredicate(format: "label CONTAINS %@", "2 / 2")
        let reachedPage2 = expectation(for: page2Label, evaluatedWith: jumpButton)
        await fulfillment(of: [reachedPage2], timeout: 10)
        let prevButton = element("pagination-prev", in: app)
        XCTAssertTrue(scrollDownTo(prevButton, in: app, maxSwipes: 10, requireHittable: true))
        prevButton.tap()
        let backToPage1 = expectation(for: NSPredicate(format: "label CONTAINS %@", "1 / 2"), evaluatedWith: jumpButton)
        await fulfillment(of: [backToPage1], timeout: 10)

        // Filter images (41 total: 36 on page 1, 5 on page 2) and read across page boundary.
        // Backend default sort=date orders by media.id desc, so 41 images are 139..100 + 3 (36th = media-104, 37th = media-103).
        let imageChip = app.buttons["图片"]
        XCTAssertTrue(scrollUpTo(imageChip, in: app, maxSwipes: 6, requireHittable: true))
        imageChip.tap()
        let lastOnPage1 = app.buttons["media-104"]
        XCTAssertTrue(scrollDownTo(lastOnPage1, in: app, maxSwipes: 22, requireHittable: true), "第 1 页第 36 张图片 media-104 应存在")
        lastOnPage1.tap()

        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let readerImage = element("readerImage", in: app)
        let existingStrip = element("imageStrip", in: app)
        if !readerImage.waitForExistence(timeout: 4), existingStrip.exists {
            if !app.buttons["阅读方式"].exists { center.tap() }
            if app.buttons["阅读方式"].waitForExistence(timeout: 6) {
                app.buttons["阅读方式"].tap()
                app.buttons["单页翻阅"].tap()
            }
        }
        XCTAssertTrue(readerImage.waitForExistence(timeout: 10))

        center.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "36 / 41")).firstMatch.waitForExistence(timeout: 6))
        center.tap()

        // Swipe forward across page 1 -> page 2 boundary
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.5)))
        try await Task.sleep(for: .seconds(1))
        center.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "37 / 41")).firstMatch.waitForExistence(timeout: 8), "图片阅读应支持跨分页继续翻页到 37 / 41")
        if !app.buttons["closeViewer"].exists { center.tap() }
        app.buttons["closeViewer"].tap()

        // Filter manga (2 total: media-200 then media-4) and step across books
        let mangaChip = app.buttons["漫画"]
        XCTAssertTrue(scrollUpTo(mangaChip, in: app, maxSwipes: 22, requireHittable: true))
        mangaChip.tap()
        let manga1 = app.buttons["media-200"]
        XCTAssertTrue(manga1.waitForExistence(timeout: 8))
        manga1.tap()
        XCTAssertTrue(readerImage.waitForExistence(timeout: 10))
        center.tap()
        app.buttons["阅读方式"].tap()
        let nextBookMenu = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "下一部")).firstMatch
        XCTAssertTrue(nextBookMenu.waitForExistence(timeout: 6))
        nextBookMenu.tap()
        XCTAssertTrue(readerImage.waitForExistence(timeout: 10))
        if !app.buttons["closeViewer"].exists { center.tap() }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "2 / 2")).firstMatch.waitForExistence(timeout: 8))
        app.buttons["closeViewer"].tap()

        signOutFromMore(app)
    }

    @MainActor func testNativeM3M4M5ManagementAndGalleries() async throws {
        let app = try await startFixture()
        let token = try await adminToken()

        // 1. M3 Detail & WorkEditor + Creators
        switchTab("更多", in: app)
        tapMoreRow("作品详情", in: app)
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
        XCTAssertTrue(app.buttons["creator-work-4"].waitForExistence(timeout: 8))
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

        // Interactive galleries are available to every signed-in account.
        tapMoreRow("交错战线", in: app)
        XCTAssertTrue(app.navigationBars["交错战线"].waitForExistence(timeout: 8))
        popToMoreRoot(app)

        tapMoreRow("BD2 动态", in: app)
        XCTAssertTrue(app.navigationBars["BD2 动态"].waitForExistence(timeout: 8))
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

        for visible in ["创作者", "数据看板", "标签管理", "BD2 动态", "碧蓝航线", "交错战线"] {
            XCTAssertTrue(scrollDownTo(app.buttons[visible].firstMatch, in: app, maxSwipes: 4) || scrollUpTo(app.buttons[visible].firstMatch, in: app, maxSwipes: 4),
                          "普通用户应能看到「\(visible)」")
        }
        XCTAssertTrue(scrollDownTo(app.staticTexts["设备外观"].firstMatch, in: app, maxSwipes: 4), "普通用户应能看到「设备外观」")
        for hidden in ["下载任务", "媒体库管家", "重复媒体管理", "丢弃记录", "用户管理", "服务器设置"] {
            XCTAssertFalse(app.buttons[hidden].exists, "普通用户不应看到管理员入口「\(hidden)」")
        }
        signOut(app)
    }

    @MainActor func testBD2EmbeddedViewerKeepsStageAcrossFullscreen() async throws {
        guard ProcessInfo.processInfo.environment["HE_TEST_BD2_WEB"] == "1" else {
            throw XCTSkip("Run serve_fixture.py with the built BD2 web frontend.")
        }
        let app = try await startFixture()
        switchTab("更多", in: app)
        popToMoreRoot(app)
        tapMoreRow("BD2 动态", in: app)
        let browser = app.webViews.firstMatch
        let controls = browser.descendants(matching: .any)
        let stageFullscreen = browser.buttons["全屏"].firstMatch
        XCTAssertTrue(stageFullscreen.waitForExistence(timeout: 25))
        XCTAssertTrue(controls["角色立绘"].firstMatch.exists, browser.debugDescription)
        let skill = controls["技能演出"].firstMatch
        XCTAssertTrue(skill.exists, browser.debugDescription)
        let guest = controls["有缘之客"].firstMatch
        XCTAssertTrue(guest.exists, browser.debugDescription)
        keepScreenshot(app, name: "BD2 内嵌角色预览")

        skill.tap()
        XCTAssertTrue(stageFullscreen.waitForExistence(timeout: 15))
        guest.tap()
        let guestCamera = controls["调整画面"].firstMatch
        XCTAssertTrue(guestCamera.waitForExistence(timeout: 15))
        XCTAssertTrue(stageFullscreen.waitForExistence(timeout: 15))
        stageFullscreen.tap()
        let exit = app.buttons["bd2-exit-fullscreen"]
        XCTAssertTrue(exit.waitForExistence(timeout: 8))
        XCTAssertFalse(app.navigationBars["BD2 动态"].exists)
        keepScreenshot(app, name: "BD2 内嵌全屏")
        exit.tap()
        XCTAssertTrue(app.navigationBars["BD2 动态"].waitForExistence(timeout: 8))
        XCTAssertTrue(stageFullscreen.waitForExistence(timeout: 8))
        XCTAssertTrue(guestCamera.exists)
        XCTAssertTrue(browser.staticTexts["Fixture BD2"].firstMatch.exists)
        popToMoreRoot(app)
        XCTAssertFalse(browser.exists)
    }

    @MainActor func testAssistantResultShowsCoverAndImagePreview() async throws {
        guard ProcessInfo.processInfo.environment["HE_TEST_ASSISTANT_PREVIEW"] == "1" else {
            throw XCTSkip("Run the assistant preview fixture.")
        }
        let app = try await startFixture()
        switchTab("更多", in: app)
        tapMoreRow("媒体库管家", in: app)
        XCTAssertTrue(app.staticTexts["Fixture photograph"].waitForExistence(timeout: 12))
        let preview = app.images["媒体库管家图片预览"]
        XCTAssertTrue(preview.waitForExistence(timeout: 12))
        keepScreenshot(app, name: "Assistant preview and cover")
    }

    @MainActor func testLive2DWebQualityAndGestures() async throws {
        guard ProcessInfo.processInfo.environment["HE_TEST_LIVE2D_WEB"] == "1" else {
            throw XCTSkip("Point the fixture at the web viewer and model files.")
        }
        for original in [true, false] {
            let args = ["--live2d-web", "--measure-live2d"] + (original ? ["--original-live2d-quality"] : [])
            let app = try await startFixture(extraArguments: args)
            switchTab("更多", in: app)
            popToMoreRoot(app)
            tapMoreRow("碧蓝航线", in: app)
            for id in ["tiancheng_3", "lafeiii_3"] {
                let skin = element("live2d-model-\(id)", in: app)
                XCTAssertTrue(skin.waitForExistence(timeout: 10))
                skin.tap()
                let timing = app.staticTexts["live2d-timing"]
                XCTAssertTrue(timing.waitForExistence(timeout: 45))
                if !original { XCTAssertTrue(timing.label.contains("2x · no MSAA")) }
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.48))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.70, dy: 0.48))
                start.press(forDuration: 0.12, thenDragTo: end)
                let input = expectation(for: NSPredicate(format: "label CONTAINS %@", "触控到绘制"), evaluatedWith: timing)
                await fulfillment(of: [input], timeout: 10)
                let attachment = XCTAttachment(string: "\(id) \(original ? "original" : "optimized") \(timing.label)")
                attachment.lifetime = .keepAlways
                add(attachment)
                app.buttons["返回"].firstMatch.tap()
                XCTAssertTrue(element("live2d-gallery-view", in: app).waitForExistence(timeout: 8))
            }
            app.terminate()
        }
    }

    @MainActor func testLive2DNativeModels() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["HE_TEST_LIVE2D_NATIVE"] == "1" else {
            throw XCTSkip("为测试服务配置 HE_FIXTURE_LIVE2D_MODELS，并安装 Cubism SDK。")
        }
        let app = try await startFixture(extraArguments: ["--measure-live2d"])
        switchTab("更多", in: app)
        popToMoreRoot(app)
        tapMoreRow("碧蓝航线", in: app)
        let gallery = element("live2d-gallery-view", in: app)
        XCTAssertTrue(gallery.waitForExistence(timeout: 10))

        for id in ["tiancheng_3", "lafeiii_3"] {
            let skin = element("live2d-model-\(id)", in: app)
            XCTAssertTrue(skin.waitForExistence(timeout: 8))
            skin.tap()
            let stage = element("live2d-metal-stage", in: app)
            let timing = app.staticTexts["live2d-timing"]
            XCTAssertTrue(stage.waitForExistence(timeout: 45))
            XCTAssertTrue(timing.waitForExistence(timeout: 10))
            let center = stage.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            center.tap()
            let input = expectation(for: NSPredicate(format: "label CONTAINS %@", "触控到"), evaluatedWith: timing)
            await fulfillment(of: [input], timeout: 10)
            let timingSample = XCTAttachment(string: "\(id) Metal \(timing.label)")
            timingSample.lifetime = .keepAlways
            add(timingSample)

            center.press(forDuration: 0.12, thenDragTo: stage.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.45)))
            XCTAssertTrue(stage.exists)
            let fullscreen = app.buttons["live2d-viewer-fullscreen"].firstMatch
            fullscreen.tap()
            XCTAssertTrue(app.buttons["live2d-close"].firstMatch.exists)
            keepScreenshot(app, name: "Live2D-\(id)-Metal")
            fullscreen.tap()

            if environment["HE_TEST_LIVE2D_WEB"] == "1" {
                app.buttons["live2d-player-options"].firstMatch.tap()
                app.buttons["对照网页版"].firstMatch.tap()
                let webTiming = app.staticTexts.matching(identifier: "live2d-timing")
                    .matching(NSPredicate(format: "label CONTAINS %@", "2x · no MSAA")).firstMatch
                XCTAssertTrue(webTiming.waitForExistence(timeout: 45))
                let webSample = XCTAttachment(string: "\(id) WebKit \(webTiming.label)")
                webSample.lifetime = .keepAlways
                add(webSample)
                app.buttons["live2d-web-options"].firstMatch.tap()
                app.buttons["返回原生版"].firstMatch.tap()
                XCTAssertTrue(stage.waitForExistence(timeout: 30))
            }

            app.buttons["live2d-close"].firstMatch.tap()
            XCTAssertTrue(gallery.waitForExistence(timeout: 8))
        }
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

    @MainActor private func startFixture(readyMediaID: String? = "media-4", extraArguments: [String] = []) async throws -> XCUIApplication {
        guard (try? await URLSession.shared.data(from: URL(string: endpoint + "/auth/status")!)) != nil else {
            throw XCTSkip("先运行 Tests/serve_fixture.py 以启动独立测试库。")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-lastServer", endpoint, "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] + extraArguments
        app.launch()
        try enterFixture(app, username: "ios-fixture", readyMediaID: readyMediaID)
        return app
    }

    @MainActor private func enterFixture(_ app: XCUIApplication, username: String, readyMediaID: String? = "media-4") throws {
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
        let readyTarget: XCUIElement = if let readyMediaID {
            app.buttons[readyMediaID]
        } else {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "media-")).firstMatch
        }
        XCTAssertTrue(readyTarget.waitForExistence(timeout: 12))
        // Exercise the persisted session and start the tab journeys from a cold app launch.
        app.terminate()
        app.launch()
        XCTAssertTrue(readyTarget.waitForExistence(timeout: 12))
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
