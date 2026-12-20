import AppKit
@main struct ExportMark {
    static func main() throws {
        let base = URL(fileURLWithPath:CommandLine.arguments[1])
        let set = base.appendingPathComponent("DialCode.iconset")
        try FileManager.default.createDirectory(at:set,withIntermediateDirectories:true)
        func render(_ edge:Int,into url:URL,template:Bool = false) throws {
            let g = CGContext(data:nil,width:edge,height:edge,bitsPerComponent:8,bytesPerRow:edge*4,
                              space:DialMark.colorSpace,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
            g.translateBy(x:0,y:CGFloat(edge));g.scaleBy(x:1,y:-1)
            DialMark.draw(g,edge:CGFloat(edge),template:template)
            let r=NSBitmapImageRep(cgImage:g.makeImage()!)
            try r.representation(using:.png,properties:[:])!.write(to:url)
        }
        for n in [16,32,128,256,512] {
            for scale in [1,2] {
                let name = "icon_\(n)x\(n)" + (scale==2 ? "@2x" : "") + ".png"
                try render(n*scale,into:set.appendingPathComponent(name))
            }
        }
    }
}
