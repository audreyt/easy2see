import Foundation

/// The runtime first resolves a trusted miniapp origin to its packaged `ui` directory.
/// Native then confines file loading and sibling assets to that canonical directory.
enum DuoDeckResource {
    enum Failure: Error {
        case invalidResource
    }

    struct Resolved {
        let htmlURL: URL
        let readAccessURL: URL
    }

    static func resolve(_ raw: String) throws -> Resolved {
        guard let components = URLComponents(string: raw),
              components.scheme == "file",
              components.host == nil || components.host == "",
              components.query == nil, components.fragment == nil,
              let url = components.url,
              !components.path.split(separator: "/").contains("..")
        else { throw Failure.invalidResource }

        let name = url.lastPathComponent
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard name.hasSuffix(".html"), !name.contains(".."),
              name.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              url.deletingLastPathComponent().lastPathComponent == "ui"
        else { throw Failure.invalidResource }

        let lexicalUI = url.deletingLastPathComponent().standardizedFileURL
        let bundle = lexicalUI.deletingLastPathComponent().resolvingSymlinksInPath()
        let ui = lexicalUI.resolvingSymlinksInPath()
        let file = url.resolvingSymlinksInPath().standardizedFileURL
        guard ui == bundle.appendingPathComponent("ui", isDirectory: true).standardizedFileURL,
              file.deletingLastPathComponent() == ui,
              try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw Failure.invalidResource }

        // A sibling asset must not turn the WebView read scope into an escape hatch.
        guard let entries = FileManager.default.enumerator(
            at: ui, includingPropertiesForKeys: [.isSymbolicLinkKey]
        ) else { throw Failure.invalidResource }
        for case let entry as URL in entries {
            if try entry.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true,
               !contains(entry, in: ui) {
                throw Failure.invalidResource
            }
        }
        return Resolved(htmlURL: file, readAccessURL: ui)
    }

    static func contains(_ url: URL, in root: URL) -> Bool {
        guard url.isFileURL, url.host == nil || url.host == "" else { return false }
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        return path == rootPath || path.hasPrefix(rootPath + "/")
    }
}
