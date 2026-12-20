import Foundation
import Darwin

/// The public app never reads another edition's pipes, weights or preferences.
enum DialoguePaths {
    static let base = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/FreefallDialogue", isDirectory: true)
    static let pipes = base.appendingPathComponent("tmp", isDirectory: true)

    static func privateDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR &&
            info.st_uid == getuid() && info.st_mode & 0o077 == 0
    }

    static func preparePipes() -> Bool {
        for directory in [base, pipes] {
            guard mkdir(directory.path, 0o700) == 0 || errno == EEXIST,
                  privateDirectory(directory) else { return false }
        }
        return true
    }
}
