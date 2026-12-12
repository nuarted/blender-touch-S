// Renders -=S=-'s 1000x500 splash: the S mark alone, centred on black, in the mark's solid
// yellow (#FFB02B, as release/ios/SHARiT.icon/icon.json fills it; the interface's yellow). The mark's shape is the icon's own (release/ios/SHARiT.icon/Assets/S.svg, 1024x1024,
// used as a mask). Run from the repository root:
//   swift release/ios/tools/make_splash.swift release/ios/SHARiT.icon/Assets/S.svg release/datafiles/splash.png
import AppKit

let args = CommandLine.arguments
let (markPath, outPath) = (args[1], args[2])
let W = 1000, H = 500
/** The S.svg box's side on the splash: the mark itself fills about 75% of its height. */
let box = 440
let cs = CGColorSpace(name: CGColorSpace.sRGB)!

/* The mark's shape as an alpha mask, the size it is drawn at. */
let maskCtx = CGContext(data: nil, width: box, height: box, bitsPerComponent: 8, bytesPerRow: 0,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let mark = NSImage(contentsOfFile: markPath)!
NSGraphicsContext.current = NSGraphicsContext(cgContext: maskCtx, flipped: false)
mark.draw(in: CGRect(x: 0, y: 0, width: box, height: box))
NSGraphicsContext.current = nil
let maskImage = maskCtx.makeImage()!

let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(CGColor(colorSpace: cs, components: [0, 0, 0, 1])!)
ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

let rect = CGRect(x: (W - box) / 2, y: (H - box) / 2, width: box, height: box)
ctx.saveGState()
/* `clip(to:mask:)` takes a grey mask; the alpha one is turned into it by drawing it white. */
let greyCtx = CGContext(data: nil, width: box, height: box, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceGray(),
                        bitmapInfo: CGImageAlphaInfo.none.rawValue)!
greyCtx.setFillColor(gray: 0, alpha: 1)
greyCtx.fill(CGRect(x: 0, y: 0, width: box, height: box))
greyCtx.clip(to: CGRect(x: 0, y: 0, width: box, height: box), mask: maskImage)
greyCtx.setFillColor(gray: 1, alpha: 1)
greyCtx.fill(CGRect(x: 0, y: 0, width: box, height: box))
ctx.clip(to: rect, mask: greyCtx.makeImage()!)
ctx.setFillColor(CGColor(colorSpace: cs, components: [1.0, 0xB0 / 255.0, 0x2B / 255.0, 1])!)
ctx.fill(rect)
ctx.restoreGState()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: outPath))
print("wrote", outPath)
