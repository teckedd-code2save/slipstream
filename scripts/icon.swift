import AppKit
let dir = URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("Slipstream.iconset")
try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
func create(_ size:Int, _ name:String) throws {
    let image = NSImage(size:NSSize(width:size,height:size),flipped:false) { rect in
        let n = rect.width
        let bg = NSBezierPath(roundedRect:NSRect(x:n*0.055,y:n*0.055,width:n*0.89,height:n*0.89),xRadius:n*0.22,yRadius:n*0.22)
        NSGradient(starting:NSColor(calibratedRed:0.18,green:0.19,blue:0.29,alpha:1),ending:NSColor(calibratedRed:0.46,green:0.40,blue:0.75,alpha:1))!.draw(in:bg,angle:-60)
        let p=NSBezierPath()
        func q(_ x:CGFloat,_ y:CGFloat)->CGPoint { CGPoint(x:n*(0.19+x*0.62),y:n*(0.19+(1-y)*0.62)) }
        p.move(to:q(0.13,0.60)); p.curve(to:q(0.92,0.12),controlPoint1:q(0.32,0.12),controlPoint2:q(0.61,0.03))
        p.curve(to:q(0.56,0.35),controlPoint1:q(0.76,0.13),controlPoint2:q(0.67,0.20))
        p.curve(to:q(0.13,0.60),controlPoint1:q(0.38,0.63),controlPoint2:q(0.29,0.66)); p.close()
        p.move(to:q(0.08,0.87)); p.curve(to:q(0.81,0.39),controlPoint1:q(0.38,0.87),controlPoint2:q(0.46,0.35))
        p.curve(to:q(0.49,0.86),controlPoint1:q(0.72,0.58),controlPoint2:q(0.66,0.76))
        p.curve(to:q(0.08,0.87),controlPoint1:q(0.33,0.96),controlPoint2:q(0.18,0.93)); p.close()
        NSColor.white.setFill(); p.fill(); return true
    }
    guard let tiff=image.tiffRepresentation, let rep=NSBitmapImageRep(data:tiff), let png=rep.representation(using:.png,properties:[:]) else { fatalError("Unable to render icon") }
    try png.write(to:dir.appendingPathComponent(name))
}
for size in [16,32,128,256,512] {
    try create(size,"icon_\(size)x\(size).png")
    try create(size*2,"icon_\(size)x\(size)@2x.png")
}
