import Foundation
import Darwin

/// Local rendezvous for a subsequent Codex turn. Only a fresh session folder
/// name is valid. A request can never open the microphone, play a reply, or
/// replace a connected session. The menu button is still required to connect.
@MainActor final class Invitation {
    static var root: URL {
        DialoguePaths.pipes
    }
    private var fd: Int32 = -1
    private var timer: Timer?
    private var data = Data()
    private let path: String
    init?(_ accept:@escaping (String)->Void) {
        let root = Self.root
        guard DialoguePaths.preparePipes() else {return nil}
        path = root.appendingPathComponent("resident-voice-\(getpid())").path
        guard mkfifo(path,0o600)==0 else {return nil}
        fd = open(path,O_RDWR|O_NOFOLLOW|O_NONBLOCK)
        guard fd>=0 else {unlink(path);return nil}
        let task = Timer(timeInterval:0.35,repeats:true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.take(accept) }
        }
        timer = task
        RunLoop.main.add(task,forMode:.common)
    }
    private func take(_ accept:(String)->Void) {
        var bytes = [UInt8](repeating:0,count:1024)
        let n = Darwin.read(fd,&bytes,bytes.count)
        guard n>0 else {return}
        data.append(contentsOf:bytes.prefix(n))
        if data.count>2048 {data.removeAll();return}
        while let cut=data.firstIndex(of:10) {
            let name = String(decoding:data.prefix(upTo:cut),as:UTF8.self)
            data.removeSubrange(...cut)
            guard name.range(of:"^trial-[a-zA-Z0-9_-]{6,36}$",options:.regularExpression) != nil else {continue}
            let dir=Self.root.appendingPathComponent(name)
            var info=stat()
            guard lstat(dir.path,&info)==0,(info.st_mode&S_IFMT)==S_IFDIR,info.st_uid==getuid(),
                  info.st_mode&0o077==0 else {continue}
            accept(dir.appendingPathComponent("events").path)
        }
    }
    func close() {
        timer?.invalidate();timer=nil
        if fd>=0 {Darwin.close(fd);fd = -1;unlink(path)}
    }
}
