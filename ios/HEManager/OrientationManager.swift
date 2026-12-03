import SwiftUI
import UIKit

@MainActor
final class OrientationLock: ObservableObject {
    static let shared = OrientationLock()

    private static var defaultMask: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }

    @Published private(set) var isLandscape = false

    var mask: UIInterfaceOrientationMask {
        didSet {
            guard mask != oldValue else { return }
            notifySupportedOrientationsChanged()
        }
    }

    private var relaxTask: Task<Void, Never>?

    private init() {
        self.mask = Self.defaultMask
        self.isLandscape = currentSceneIsLandscape()
    }

    func enterVideoPortrait() {
        relaxTask?.cancel()
        relaxTask = nil
        let currentlyLandscape = currentSceneIsLandscape()
        if currentlyLandscape || mask == .landscape {
            mask = .portrait
            isLandscape = false
            requestGeometry(.portrait)
            scheduleRelaxToDefault()
        } else {
            mask = Self.defaultMask
            isLandscape = false
        }
    }

    func toggleLandscape() {
        if isLandscape || currentSceneIsLandscape() {
            exitLandscapeToPortrait()
        } else {
            relaxTask?.cancel()
            relaxTask = nil
            mask = .landscape
            isLandscape = true
            requestGeometry(.landscapeRight)
        }
    }

    func exitLandscapeToPortrait() {
        relaxTask?.cancel()
        relaxTask = nil
        mask = .portrait
        isLandscape = false
        requestGeometry(.portrait)
        scheduleRelaxToDefault()
    }

    func restoreDefault() {
        relaxTask?.cancel()
        relaxTask = nil
        let wasForcedLandscape = mask == .landscape
        mask = Self.defaultMask
        isLandscape = false
        if wasForcedLandscape {
            requestGeometry(.portrait)
        }
    }

    func syncFromCurrentScene() {
        if mask == .landscape {
            if !isLandscape { isLandscape = true }
            return
        }
        if mask == .portrait {
            if isLandscape { isLandscape = false }
            return
        }
        guard let orientation = activeWindowScene?.interfaceOrientation, orientation != .unknown else { return }
        let landscape = orientation.isLandscape
        if isLandscape != landscape {
            isLandscape = landscape
        }
    }

    private var activeWindowScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
    }

    private func currentSceneIsLandscape() -> Bool {
        activeWindowScene?.interfaceOrientation.isLandscape ?? false
    }

    private func notifySupportedOrientationsChanged() {
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
        }
    }

    private func requestGeometry(_ orientations: UIInterfaceOrientationMask) {
        guard let scene = activeWindowScene else { return }
        let preferences = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: orientations)
        scene.requestGeometryUpdate(preferences) { _ in }
    }

    private func scheduleRelaxToDefault() {
        relaxTask?.cancel()
        relaxTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.mask = Self.defaultMask
            self.syncFromCurrentScene()
        }
    }
}

@MainActor
final class AppOrientationDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        OrientationLock.shared.mask
    }
}
