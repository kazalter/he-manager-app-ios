import JavaScriptCore
import QuartzCore

final class Live2DInteraction {
    private let context: JSContext
    private let scene: JSValue

    init(renderer: HELive2DRenderer, assets: Live2DAssets, storageKey: String) throws {
        guard let context = JSContext() else { throw ServerError("无法初始化 Live2D 互动。") }
        func register(_ name: String, _ value: Any) { context.setObject(value, forKeyedSubscript: name as NSString) }
        register("nativeNow", { CACurrentMediaTime() * 1_000 } as @convention(block) () -> Double)
        register("nativeMotionFinished", { renderer.isMotionFinished } as @convention(block) () -> Bool)
        register("nativePlay", { file, loop, fadeIn, fadeOut in
            renderer.playMotion(file, loop: loop, fadeIn: Float(fadeIn), fadeOut: Float(fadeOut))
        } as @convention(block) (String, Bool, Double, Double) -> Bool)
        register("nativeParameterIndex", { renderer.parameterIndex($0) } as @convention(block) (String) -> Int)
        register("nativeParameterCount", { renderer.parameterCount } as @convention(block) () -> Int)
        register("nativeParameterDefault", { Double(renderer.defaultParameter(at: $0)) } as @convention(block) (Int) -> Double)
        register("nativeParameterValue", { Double(renderer.parameter(at: $0)) } as @convention(block) (Int) -> Double)
        register("nativeSetParameter", { renderer.setParameter(at: $0, value: Float($1)) } as @convention(block) (Int, Double) -> Void)
        register("nativePartIndex", { renderer.partIndex($0) } as @convention(block) (String) -> Int)
        register("nativePartCount", { renderer.partCount } as @convention(block) () -> Int)
        register("nativePartOpacity", { Double(renderer.partOpacity(at: $0)) } as @convention(block) (Int) -> Double)
        register("nativeSetPartOpacity", { renderer.setPartOpacity(at: $0, value: Float($1)) } as @convention(block) (Int, Double) -> Void)
        register("nativeStorageRead", { key in
            UserDefaults.standard.string(forKey: storageKey + "." + key)
        } as @convention(block) (String) -> String?)
        register("nativeStorageWrite", { key, value in
            UserDefaults.standard.set(value, forKey: storageKey + "." + key)
        } as @convention(block) (String, String) -> Void)

        let motions = Set((assets.model.files.motions ?? [:]).values.flatMap { $0.map(\.file) })
        let motionData = assets.files.filter { motions.contains($0.key) }
        register("nativeMotionJSON", { file in
            motionData[file].flatMap { String(data: $0, encoding: .utf8) }
        } as @convention(block) (String) -> String?)
        context.evaluateScript("""
            const performance = { now: nativeNow }
            const localStorage = { getItem: nativeStorageRead, setItem: nativeStorageWrite }
            function fetch(file) {
              const json = nativeMotionJSON(file)
              return Promise.resolve({ ok: !!json, json: () => JSON.parse(json) })
            }
            """)

        for name in ["Live2DInteractionEngine", "Live2DInteractionHost"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "js") else {
                throw ServerError("缺少 Live2D 互动规则。")
            }
            context.evaluateScript(try String(contentsOf: url, encoding: .utf8), withSourceURL: url)
            if let exception = context.exception {
                throw ServerError("Live2D 互动规则载入失败。\n\(exception)")
            }
        }
        func json(_ bytes: Data?) -> String {
            bytes.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        let arguments = [json(assets.modelJSON), json(assets.controller), json(assets.interaction), json(assets.fades)]
        guard let scene = context.objectForKeyedSubscript("makeLive2DInteraction")?.call(withArguments: arguments),
              scene.isObject else { throw ServerError("该模型的互动配置无法载入。\n\(context.exception?.toString() ?? "")") }
        self.context = context
        self.scene = scene
    }

    @discardableResult
    func call(_ name: String, _ arguments: [Any] = []) -> JSValue? {
        scene.invokeMethod(name, withArguments: arguments)
    }
}
