#!/usr/bin/env swift
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
guard arguments.count == 3 else { fatalError("Usage: render_app_icon.swift tokens.json output-directory") }
let tokens = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath:arguments[1]))) as! [String:Any]
let brand = tokens["brandFamily"] as! [String:Any]
func color(_ key:String) -> CGColor {
    let hex = brand[key] as! String
    let v = UInt32(hex.dropFirst(),radix:16)!
    return CGColor(red:CGFloat((v>>16)&255)/255,green:CGFloat((v>>8)&255)/255,blue:CGFloat(v&255)/255,alpha:1)
}
let directory = URL(fileURLWithPath:arguments[2])
try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
func render(_ size:Int, _ url:URL) throws {
    let space = CGColorSpace(name:CGColorSpace.sRGB)!
    let context = CGContext(data:nil,width:size,height:size,bitsPerComponent:8,bytesPerRow:size*4,space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x:CGFloat(size)/1024,y:CGFloat(size)/1024)
    // Superellipse with a continuous tangent; inset is 100/1024 on all sides.
    let path = CGMutablePath()
    for step in 0...2048 {
        let angle = Double(step)*2*Double.pi/2048
        func superCoordinate(_ value:Double)->Double { (value < 0 ? -1 : 1)*pow(abs(value),0.5) }
        let point = CGPoint(x:512+412*superCoordinate(cos(angle)),y:512+412*superCoordinate(sin(angle)))
        if step == 0 { path.move(to:point) } else { path.addLine(to:point) }
    }
    path.closeSubpath()
    context.saveGState();context.addPath(path);context.clip()
    let gradient = CGGradient(colorsSpace:space,colors:[color("iconGradientEnd"),color("iconGradientStart")] as CFArray,locations:[0,1])!
    context.drawLinearGradient(gradient,start:CGPoint(x:512,y:100),end:CGPoint(x:512,y:924),options:[])
    context.addPath(path);context.setStrokeColor(CGColor(gray:1,alpha:0.12));context.setLineWidth(3);context.strokePath()
    context.restoreGState()
    context.setStrokeColor(CGColor(gray:1,alpha:1));context.setLineWidth(35.4);context.setLineCap(.round);context.setLineJoin(.round)
    func point(_ x:CGFloat,_ y:CGFloat)->CGPoint { CGPoint(x:100+x*0.8047,y:1024-(100+y*0.8047)) }
    func circle(_ x:CGFloat,_ y:CGFloat,_ radius:CGFloat) {
        let p=point(x,y), r=radius*0.8047
        context.strokeEllipse(in:CGRect(x:p.x-r,y:p.y-r,width:r*2,height:r*2))
    }
    func line(_ values:[(CGFloat,CGFloat)]) {
        context.beginPath();context.move(to:point(values[0].0,values[0].1))
        for (x,y) in values.dropFirst() { context.addLine(to:point(x,y)) };context.strokePath()
    }
    circle(490,366,62);line([(490,428),(490,488)]);line([(319,546),(319,488),(661,488),(661,535)])
    circle(319,608,62);circle(661,613,78);line([(716,668),(772,724)])
    let image=context.makeImage()!
    let output=CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil)!
    CGImageDestinationAddImage(output,image,nil)
    guard CGImageDestinationFinalize(output) else { throw NSError(domain:"IconWrite",code:1) }
}
for size in [16,32,128,256,512] {
    for scale in [1,2] { try render(size*scale,directory.appendingPathComponent("icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png")) }
}
try render(1024,directory.deletingLastPathComponent().appendingPathComponent("icon.png"))
