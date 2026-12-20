import AppKit

/// One handset, one code glyph. The menu-bar master has extra space between
/// the brackets so the silhouette survives a one-colour 18-point rendering.
enum DialMark {
    static let colorSpace = CGColorSpace(name:CGColorSpace.sRGB)!
    private static func color(_ hex: Int, _ a:CGFloat=1) -> CGColor {
        CGColor(srgbRed:CGFloat((hex >> 16) & 255)/255,green:CGFloat((hex >> 8) & 255)/255,
                blue:CGFloat(hex&255)/255,alpha:a)
    }
    private static func tile() -> CGPath {
        let p = CGMutablePath()
        p.move(to:.init(x:512,y:96))
        for i in 0..<4 {
            let rotation = CGAffineTransform(translationX:512,y:512).rotated(by:CGFloat(i)*(.pi/2))
            func v(_ x:CGFloat,_ y:CGFloat)->CGPoint { CGPoint(x:x-512,y:y-512).applying(rotation) }
            p.addLine(to:v(620,96))
            p.addCurve(to:v(868,156),control1:v(751,96),control2:v(819,108))
            p.addCurve(to:v(928,404),control1:v(916,205),control2:v(928,273))
            p.addLine(to:v(928,512))
        }
        p.closeSubpath()
        return p
    }
    private static func receiver() -> CGPath {
        let p = CGMutablePath()
        func v(_ x:CGFloat,_ y:CGFloat)->CGPoint {CGPoint(x:x,y:y)}
        func curve(_ x1:CGFloat,_ y1:CGFloat,_ x2:CGFloat,_ y2:CGFloat,_ x:CGFloat,_ y:CGFloat) {
            p.addCurve(to:v(x,y),control1:v(x1,y1),control2:v(x2,y2))
        }
        p.move(to:v(240,269))
        curve(264,244,293,222,333,214)
        curve(365,208,384,222,397,249)
        p.addLine(to:v(449,362))
        curve(463,392,456,412,436,430)
        p.addLine(to:v(387,475))
        curve(373,487,372,502,383,519)
        curve(412,563,461,612,505,641)
        curve(522,652,537,651,549,637)
        p.addLine(to:v(594,588))
        curve(612,568,632,561,662,575)
        p.addLine(to:v(775,627))
        curve(802,640,816,659,810,691)
        curve(802,731,780,760,755,784)
        curve(732,806,703,816,660,810)
        curve(484,787,237,540,214,364)
        curve(208,321,218,292,240,269)
        p.closeSubpath()
        return p
    }
    private static func code(_ g:CGContext, compact:Bool) {
        g.setLineCap(.round)
        g.setLineJoin(.round)
        let center = compact ? 668.0 : 669.0
        let y = compact ? 325.0 : 353.0
        g.setLineWidth(compact ? 55:50)
        let dx = compact ? 91.0 : 86.0
        for sign in [-1.0,1.0] {
            g.move(to:.init(x:center+sign*dx,y:y-67))
            g.addLine(to:.init(x:center+sign*(dx+70),y:y))
            g.addLine(to:.init(x:center+sign*dx,y:y+67))
            g.strokePath()
        }
        g.setLineWidth(compact ? 47:44)
        g.move(to:.init(x:center+31,y:y-100))
        g.addLine(to:.init(x:center-31,y:y+100))
        g.strokePath()
    }
    private static func fill(_ g:CGContext, _ colors:[CGColor], from:CGPoint, to:CGPoint) {
        let gradient = CGGradient(colorsSpace:colorSpace,colors:colors as CFArray,locations:nil)!
        g.drawLinearGradient(gradient,start:from,end:to,options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
    }

    /// Draw in top-left coordinates. No system artwork or font is embedded.
    static func draw(_ g:CGContext, edge:CGFloat, template:Bool=false) {
        g.saveGState()
        defer {g.restoreGState()}
        g.setAllowsAntialiasing(true)
        g.setShouldAntialias(true)
        if template {
            let k = edge/702
            g.scaleBy(x:k,y:k)
            g.translateBy(x:-176,y:-170)
            g.setFillColor(color(0))
            g.addPath(receiver());g.fillPath()
            g.setStrokeColor(color(0))
            code(g,compact:true)
            return
        }
        g.scaleBy(x:edge/1024,y:edge/1024)
        let outline=tile()
        g.saveGState()
        if edge>48 {g.setShadow(offset:CGSize(width:0,height:-12),blur:21,color:color(0x001322,0.26))}
        g.addPath(outline);g.setFillColor(color(0x0c3141));g.fillPath()
        g.restoreGState()
        g.saveGState()
        g.addPath(outline);g.clip()
        fill(g,[color(0x0B7884),color(0x074658),color(0x09223A)],from:.init(x:165,y:89),to:.init(x:821,y:898))
        let glow=CGGradient(colorsSpace:colorSpace,colors:[color(0x23EBC1,0.25),color(0x0E8795,0)] as CFArray,locations:nil)!
        g.drawRadialGradient(glow,startCenter:.init(x:293,y:120),startRadius:0,endCenter:.init(x:293,y:120),endRadius:688,options:[])
        g.setStrokeColor(color(0xC5FAFF,0.2));g.setLineWidth(7)
        g.addPath(outline);g.strokePath()
        g.restoreGState()
        g.saveGState()
        if edge>48 {g.setShadow(offset:CGSize(width:0,height:-10),blur:15,color:color(0x00111B,0.28))}
        g.addPath(receiver());g.setFillColor(color(0xF5FFFD));g.fillPath()
        g.restoreGState()
        g.saveGState()
        g.addPath(receiver());g.clip()
        fill(g,[color(0xFFFFFF),color(0xE1FFFA)],from:.init(x:230,y:280),to:.init(x:615,y:795))
        g.restoreGState()
        g.setStrokeColor(color(0x64F8CD))
        code(g,compact:edge<=40)
    }
    static func symbol(_ size:CGFloat, template:Bool) -> NSImage {
        let result=NSImage(size:.init(width:size,height:size),flipped:true) { _ in
            guard let context=NSGraphicsContext.current?.cgContext else {return false}
            draw(context,edge:size,template:template);return true
        }
        result.isTemplate=template
        result.accessibilityDescription="随声·对话，电话编程"
        return result
    }
}
