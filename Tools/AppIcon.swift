import AppKit

// Render the same four vertical strokes used in the window toolbar.
// Newer Xcode swift-frontend builds expose driver flags in CommandLine.arguments.
// The destination is the argument after "--" (or the last argument otherwise).
let args = CommandLine.arguments
let destinationPath = (args.firstIndex(of: "--").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }) ?? args.last ?? ""
precondition(!destinationPath.isEmpty && !destinationPath.hasPrefix("-"), "missing icon destination path")
let destination = URL(fileURLWithPath: destinationPath)
var data = Data()
func length(_ n: Int) -> Data {
    var value = UInt32(n).bigEndian
    return withUnsafeBytes(of:&value) { Data($0) }
}
let kinds = [16:["icp4","ic11"],32:["icp5","ic12"],128:["ic07","ic13"],256:["ic08","ic14"],512:["ic09","ic10"]]
for base in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let d = base * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:d,pixelsHigh:d,bitsPerSample:8,
            samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        let ctx = NSGraphicsContext(bitmapImageRep:bitmap)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.cgContext.scaleBy(x:CGFloat(d)/1024, y:CGFloat(d)/1024)
        let back = NSBezierPath(roundedRect:NSRect(x:96,y:96,width:832,height:832),xRadius:195,yRadius:195)
        let gradient = NSGradient(starting:NSColor(srgbRed:0.48,green:0.47,blue:1,alpha:1),
                                  ending:NSColor(srgbRed:0.24,green:0.19,blue:0.82,alpha:1))!
        gradient.draw(in:back,angle:-48)
        NSColor.white.setFill()
        for (i,y) in [322,428,222,350].enumerated() {
            let h = [380,330,390,336][i]
            NSBezierPath(roundedRect:NSRect(x:CGFloat(236+i*154),y:CGFloat(y),width:90,height:CGFloat(h)),xRadius:45,yRadius:45).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let png = bitmap.representation(using:.png,properties:[:])!
        data.append(Data(kinds[base]![scale-1].utf8))
        data.append(length(png.count+8))
        data.append(png)
    }
}
try (Data("icns".utf8) + length(data.count+8) + data).write(to:destination)
