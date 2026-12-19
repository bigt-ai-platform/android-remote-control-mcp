import Foundation

@MainActor
final class FileTools {
    private let fileManager = FileManager.default

    private var documentsURL: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0].standardizedFileURL
    }

    private func resolve(_ path: String) throws -> URL {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return documentsURL
        }
        if trimmed.hasPrefix("/") {
            throw StaticToolError("path must be relative to the app's Documents directory")
        }
        let url = documentsURL.appendingPathComponent(trimmed).standardizedFileURL
        let documentsPath = documentsURL.path
        guard url.path == documentsPath || url.path.hasPrefix(documentsPath + "/") else {
            throw StaticToolError("path escapes the app's Documents directory")
        }
        return url
    }

    private func fileSize(_ url: URL) -> Int {
        let attributes = try? fileManager.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.intValue ?? 0
    }

    func list(path: String) throws -> [JSONObject] {
        let url = try resolve(path)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw StaticToolError("Path not found: \(path)")
        }
        if !isDirectory.boolValue {
            return [
                [
                    "name": url.lastPathComponent,
                    "is_directory": false,
                    "size": fileSize(url),
                ],
            ]
        }
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        let items = try fileManager.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )
        return try items
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            .map { item in
                let values = try item.resourceValues(forKeys: Set(keys))
                return [
                    "name": item.lastPathComponent,
                    "is_directory": values.isDirectory ?? false,
                    "size": values.fileSize ?? 0,
                ] as JSONObject
            }
    }

    func read(path: String, maxBytes: Int) throws -> String {
        let url = try resolve(path)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw StaticToolError("File not found: \(path)")
        }
        let size = fileSize(url)
        guard size <= maxBytes else {
            throw StaticToolError("File is too large (\(size) bytes, limit \(maxBytes))")
        }
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw StaticToolError("File is not valid UTF-8")
        }
        return text
    }

    func write(path: String, content: String, append: Bool) throws -> Int {
        let url = try resolve(path)
        let parent = url.deletingLastPathComponent().standardizedFileURL
        let documentsPath = documentsURL.path
        guard parent.path == documentsPath || parent.path.hasPrefix(documentsPath + "/") else {
            throw StaticToolError("path escapes the app's Documents directory")
        }
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let data = Data(content.utf8)
        if append, fileManager.fileExists(atPath: url.path) {
            var existing = try Data(contentsOf: url)
            existing.append(data)
            try existing.write(to: url, options: [.atomic])
        } else {
            try data.write(to: url, options: [.atomic])
        }
        return data.count
    }
}
