import AppKit
import SwiftUI
import AVFoundation
import Darwin

/// The reverse channel accepts short text to display/read, never a tool call.
final class ReplyPipe {
    private var fd:Int32 = -1
    private var data=Data()
    init(path:String?,channel:LabChannel) {
        guard let path,channel.openForTests,!channel.demo else{return}
        let p=URL(fileURLWithPath:path).deletingLastPathComponent().appendingPathComponent("answers")
        let n=open(p.path,O_RDONLY|O_NONBLOCK|O_NOFOLLOW)
        var info=stat()
        guard n>=0,fstat(n,&info)==0,(info.st_mode & S_IFMT)==S_IFIFO,info.st_uid==getuid(),info.st_mode & 0o077==0 else{
            if n>=0 {Darwin.close(n)}
            return
        }
        fd=n
    }
    var usable:Bool {fd>=0}
    func poll(_ deliver:([String:String])->Void)->Bool {
        if fd<0 {return false}
        var bytes=[UInt8](repeating:0,count:4096)
        let n=Darwin.read(fd,&bytes,bytes.count)
        if n<0 {return errno==EAGAIN || errno==EINTR}
        if n==0 {return false}
        data.append(contentsOf:bytes.prefix(n))
        if data.count>8192 {return false}
        while let cut=data.firstIndex(of:10) {
            let part=data.prefix(upTo:cut)
            if let msg=try? JSONDecoder().decode([String:String].self,from:part) {deliver(msg)}
            if fd<0 {return false}
            data.removeSubrange(...cut)
        }
        return true
    }
    func finish(){if fd>=0{Darwin.close(fd);fd = -1};data=Data()}
    deinit{finish()}
}
