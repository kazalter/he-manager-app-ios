import Foundation

struct Live2DAssets {
    struct Model: Decodable {
        let files: References

        enum CodingKeys: String, CodingKey { case files = "FileReferences" }
    }

    struct References: Decodable {
        let moc: String
        let textures: [String]
        let physics: String?
        let pose: String?
        let motions: [String: [Motion]]?

        enum CodingKeys: String, CodingKey {
            case moc = "Moc", textures = "Textures", physics = "Physics", pose = "Pose", motions = "Motions"
        }
    }

    struct Motion: Decodable {
        let file: String

        enum CodingKeys: String, CodingKey { case file = "File" }

        var name: String {
            URL(fileURLWithPath: file).deletingPathExtension().deletingPathExtension().lastPathComponent
        }
    }

    let model: Model
    let modelJSON: Data
    let files: [String: Data]
    let controller: Data?
    let interaction: Data?
    let fades: Data?

    var framing: (offset: CGPoint, scale: CGFloat)? {
        struct Controller: Decodable {
            let live2dOffset: [Double]?
            enum CodingKeys: String, CodingKey { case live2dOffset = "live2d_offset" }
        }
        guard let controller, let config = try? JSONDecoder().decode(Controller.self, from: controller),
              let values = config.live2dOffset, values.count >= 2 else { return nil }
        let scale = values.count > 3 ? values[3] : 52
        guard scale > 0 else { return nil }
        return (CGPoint(x: values[0], y: values[1]), scale)
    }

    static func load(api: API, modelURL: String) async throws -> Self {
        let root = try ModelDirectory(modelURL)
        let (bytes, _) = try await api.data(root.modelPath)
        let model = try JSONDecoder().decode(Model.self, from: bytes)
        let references = model.files
        guard !references.textures.isEmpty else { throw ServerError("该 Live2D 模型缺少贴图。") }
        let required = Set([references.moc] + references.textures + [references.physics, references.pose].compactMap { $0 }
                           + (references.motions ?? [:]).values.flatMap { $0.map(\.file) })
        let metadataSuffixes = ["l2d.json", "interaction.json", "fades.json"]
        let optional = metadataSuffixes.map { root.stem + "." + $0 }
        let files = try await withThrowingTaskGroup(of: (String, Data?).self) { group in
            let resources = (try required.sorted().map { ($0, try root.assetPath($0), false) })
                + (try optional.map { ($0, try root.assetPath($0), true) })
            var queue = resources.makeIterator()
            func enqueue(_ resource: (String, String, Bool)) {
                let (name, path, optional) = resource
                group.addTask {
                    do {
                        let (data, _) = try await api.data(path, timeout: 60)
                        return (name, data)
                    } catch let error as ServerError where optional && error.status == 404 {
                        return (name, nil)
                    }
                }
            }
            for _ in 0..<min(6, resources.count) {
                if let resource = queue.next() { enqueue(resource) }
            }
            var results: [String: Data] = [:]
            for try await (name, data) in group {
                results[name] = data
                if let resource = queue.next() { enqueue(resource) }
            }
            return results
        }
        return Self(model: model, modelJSON: bytes, files: files,
                    controller: files[optional[0]], interaction: files[optional[1]], fades: files[optional[2]])
    }

    private struct ModelDirectory {
        let modelPath: String
        let directory: String
        let stem: String

        init(_ path: String) throws {
            let suffix = ".model3.json"
            guard path.hasPrefix("/l2d/models/"), let decoded = path.removingPercentEncoding,
                  decoded.hasSuffix(suffix) else { throw Self.invalidPath }
            let components = try Self.components(String(decoded.dropFirst()))
            let filename = components.last ?? ""
            guard components.count >= 5, filename.count > suffix.count else { throw Self.invalidPath }
            modelPath = components.joined(separator: "/")
            directory = components.dropLast().joined(separator: "/")
            stem = String(filename.dropLast(suffix.count))
        }

        func assetPath(_ reference: String) throws -> String {
            let components = try Self.components(reference)
            return ([directory] + components).joined(separator: "/")
        }

        private static func components(_ path: String) throws -> [String] {
            let parts = path.components(separatedBy: "/")
            guard !path.contains("\\"), !path.contains(":"), path.rangeOfCharacter(from: .controlCharacters) == nil,
                  parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
            else { throw invalidPath }
            return parts
        }

        private static let invalidPath = ServerError("Live2D 资源路径无效。")
    }
}
