#!/usr/bin/env swift
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner
//
// Renders an SVG to an opaque sRGB PNG: swift Tools/render-svg.swift in.svg out.png width height
import AppKit

let args = CommandLine.arguments
guard args.count == 5, let width = Int(args[3]), let height = Int(args[4]), let image = NSImage(contentsOfFile: args[1]),
      let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
else { fatalError("usage: render-svg.swift in.svg out.png width height") }
NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
let output = URL(fileURLWithPath: args[2]) as CFURL
guard let destination = CGImageDestinationCreateWithURL(output, "public.png" as CFString, 1, nil), let result = context.makeImage()
else { fatalError("cannot write \(args[2])") }
CGImageDestinationAddImage(destination, result, nil)
guard CGImageDestinationFinalize(destination) else { fatalError("cannot write \(args[2])") }
