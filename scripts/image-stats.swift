// SPDX-License-Identifier: GPL-3.0-or-later
// Measures how much visual information a PNG really has. Used by the QA suite to tell
// "the panel rendered" from "screencapture returned a flat/blank image" without a human
// looking at the file. Pure Foundation/AppKit, no packages.
//
// Usage: image-stats <file.png>
// Output (one line, stable for awk):
//   width=1920 height=1080 samples=57600 mean=… stdev=… unique=… edges=…
//
// stdev  — standard deviation of luminance (0…255). A flat image is ~0.
// unique — distinct sRGB colours in the sample grid.
// edges  — fraction of neighbouring samples whose luminance differs by more than 8.

import Foundation
import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: image-stats <file.png>\n".utf8))
    exit(2)
}

let path = arguments[1]
guard let image = NSImage(contentsOfFile: path),
      let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff) else {
    print("error=unreadable path=\(path)")
    exit(2)
}

let pixelsWide = rep.pixelsWide
let pixelsHigh = rep.pixelsHigh
guard pixelsWide > 0, pixelsHigh > 0 else {
    print("error=empty path=\(path)")
    exit(2)
}

// Sample a fixed grid so runtime and thresholds do not depend on the capture resolution.
let grid = 240
var luminance: [Double] = []
luminance.reserveCapacity(grid * grid)
var colours = Set<UInt32>()

for gy in 0..<grid {
    let y = min(pixelsHigh - 1, gy * pixelsHigh / grid)
    for gx in 0..<grid {
        let x = min(pixelsWide - 1, gx * pixelsWide / grid)
        guard let raw = rep.colorAt(x: x, y: y),
              let colour = raw.usingColorSpace(.sRGB) else { continue }
        let r = max(0, min(1, colour.redComponent))
        let g = max(0, min(1, colour.greenComponent))
        let b = max(0, min(1, colour.blueComponent))
        luminance.append((0.2126 * r + 0.7152 * g + 0.0722 * b) * 255)
        let ri = UInt32(r * 255), gi = UInt32(g * 255), bi = UInt32(b * 255)
        colours.insert((ri << 16) | (gi << 8) | bi)
    }
}

guard !luminance.isEmpty else {
    print("error=empty path=\(path)")
    exit(2)
}

let mean = luminance.reduce(0, +) / Double(luminance.count)
let variance = luminance.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(luminance.count)
let stdev = variance.squareRoot()

var edgeCount = 0
var comparisons = 0
for gy in 0..<grid {
    for gx in 0..<grid {
        let index = gy * grid + gx
        if gx + 1 < grid {
            comparisons += 1
            if abs(luminance[index] - luminance[index + 1]) > 8 { edgeCount += 1 }
        }
        if gy + 1 < grid {
            comparisons += 1
            if abs(luminance[index] - luminance[index + grid]) > 8 { edgeCount += 1 }
        }
    }
}
let edges = comparisons == 0 ? 0 : Double(edgeCount) / Double(comparisons)

print(String(format: "width=%d height=%d samples=%d mean=%.2f stdev=%.2f unique=%d edges=%.4f",
             pixelsWide, pixelsHigh, luminance.count, mean, stdev, colours.count, edges))
