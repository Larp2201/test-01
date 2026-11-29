import Foundation

/// Where the project, imported media and exports live inside the app.
enum Store {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var projectURL: URL {
        documents.appendingPathComponent("project.json")
    }

    static var mediaDirectory: URL { folder("Media") }
    static var exportsDirectory: URL { folder("Exports") }

    static func media(_ name: String) -> URL {
        mediaDirectory.appendingPathComponent(name)
    }

    private static func folder(_ name: String) -> URL {
        let url = documents.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
