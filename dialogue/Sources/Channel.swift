import Foundation
import SwiftUI
import AppKit
import AVFoundation
import Darwin

/// Session-specific, one-way named pipe. Never create a regular log file.
final class LabChannel {
    private var fd: Int32 = -1
    let demo: Bool
    init(path: String?) {
        demo = path == nil
        guard let path else { return }
        let root = DialoguePaths.pipes
        let p = URL(fileURLWithPath:path).standardizedFileURL
        guard DialoguePaths.privateDirectory(DialoguePaths.base), DialoguePaths.privateDirectory(root),
              p.deletingLastPathComponent().deletingLastPathComponent().path == root.path,
              DialoguePaths.privateDirectory(p.deletingLastPathComponent()),
              p.lastPathComponent == "events", p.deletingLastPathComponent().lastPathComponent.hasPrefix("trial-") else {return}
        let n = open(p.path, O_WRONLY | O_NONBLOCK | O_NOFOLLOW)
        var info = stat()
        guard n >= 0, fstat(n,&info) == 0, (info.st_mode & S_IFMT) == S_IFIFO,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            if n >= 0 {Darwin.close(n)}
            return
        }
        fd=n
        _=fcntl(fd,F_SETNOSIGPIPE,1)
    }
    var openForTests:Bool { fd >= 0 || demo }
    @discardableResult func send(_ status:String, info:[String:String]=[:])->Bool {
        guard !demo else {print("DEMO",status,info);return true}
        guard fd >= 0 else{return false}
        var data=info
        data["event"]=status
        guard var line=try? JSONSerialization.data(withJSONObject:data,options:[.sortedKeys]) else{return false}
        line.append(10)
        return line.withUnsafeBytes { p in Darwin.write(fd,p.baseAddress,p.count)==p.count }
    }
    func finish(){if fd>=0 {Darwin.close(fd);fd = -1}}
    deinit {finish()}
}
