//
//  SafariWebExtensionHandler.swift
//  XClipper Extension
//
//  Created by urosch on 23. 12. 2026.
//

import SafariServices
import AppKit
import ImageIO
import UniformTypeIdentifiers
import os.log

class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {

    func beginRequest(with context: NSExtensionContext) {
        let request = context.inputItems.first as? NSExtensionItem

        let message: Any?
        if #available(iOS 15.0, macOS 11.0, *) {
            message = request?.userInfo?[SFExtensionMessageKey]
        } else {
            message = request?.userInfo?["message"]
        }

        guard let dict = message as? [String: Any],
              dict["action"] as? String == "SAVE_RTFD",
              let filename = dict["filename"] as? String,
              let segments = dict["segments"] as? [[String: String]] else {
            let response = NSExtensionItem()
            if #available(iOS 15.0, macOS 11.0, *) {
                response.userInfo = [ SFExtensionMessageKey: [ "echo": message ] ]
            }
            context.completeRequest(returningItems: [ response ], completionHandler: nil)
            return
        }

        let convertToHeif = dict["convertToHeif"] as? Bool ?? false

        DispatchQueue.main.async {
            var status = "ok"
            var imageCounter = 0

            do {
                let fullAttrStr = NSMutableAttributedString()

                for seg in segments {
                    let type = seg["type"] ?? ""

                    if type == "text", let rawText = seg["text"] {
                        let cleaned = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !cleaned.isEmpty {
                            fullAttrStr.append(self.formatMarkdownChunk(cleaned))
                            fullAttrStr.append(NSAttributedString(string: "\n\n"))
                        }
                    } else if type == "image",
                              let b64 = seg["base64"],
                              let origExt = seg["ext"],
                              let rawImgData = Data(base64Encoded: b64) {
                        imageCounter += 1

                        var finalData = rawImgData
                        var finalExt = origExt

                        // Convert to HEIC/HEIF if enabled (skip animated GIFs so animation isn't lost)
                        if convertToHeif, origExt != "gif",
                           let heicData = self.encodeAsHeic(rawImgData, quality: 0.78) {
                            finalData = heicData
                            finalExt = "heic"
                        }

                        let wrapper = FileWrapper(regularFileWithContents: finalData)
                        wrapper.preferredFilename = "image_\(imageCounter).\(finalExt)"

                        let attachment = NSTextAttachment(fileWrapper: wrapper)
                        fullAttrStr.append(NSAttributedString(attachment: attachment))
                        fullAttrStr.append(NSAttributedString(string: "\n\n"))
                    }
                }

                let rtfdWrapper = try fullAttrStr.fileWrapper(
                    from: NSRange(location: 0, length: fullAttrStr.length),
                    documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd]
                )

                let downloadsURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
                let safeName = filename.hasSuffix(".rtfd") ? filename : "\(filename).rtfd"
                let destinationURL = downloadsURL.appendingPathComponent(safeName)

                if FileManager.default.fileExists(atPath: destinationURL.path) {
                    try FileManager.default.removeItem(at: destinationURL)
                }

                try rtfdWrapper.write(to: destinationURL, options: .atomic, originalContentsURL: nil)
                os_log(.default, "Saved ordered RTFD (%d images, HEIF: %{public}@) to %{public}@", imageCounter, String(convertToHeif), destinationURL.path)
            } catch {
                status = "error: \(error.localizedDescription)"
                os_log(.error, "Failed to write RTFD: %{public}@", error.localizedDescription)
            }

            let response = NSExtensionItem()
            if #available(iOS 15.0, macOS 11.0, *) {
                response.userInfo = [ SFExtensionMessageKey: [ "status": status ] ]
            }
            context.completeRequest(returningItems: [ response ], completionHandler: nil)
        }
    }

    private func encodeAsHeic(_ data: Data, quality: CGFloat = 0.78) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }

        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.heic.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)

        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return mutableData as Data
    }

    /// Formats Markdown headings, bold text, and clickable links into native NSAttributedString styling.
    private func formatMarkdownChunk(_ text: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let lines = text.components(separatedBy: "\n")

        for (i, line) in lines.enumerated() {
            var font = NSFont.systemFont(ofSize: 14)
            var content = line

            if content.hasPrefix("### ") {
                font = NSFont.boldSystemFont(ofSize: 16)
                content = String(content.dropFirst(4))
            } else if content.hasPrefix("## ") {
                font = NSFont.boldSystemFont(ofSize: 18)
                content = String(content.dropFirst(3))
            } else if content.hasPrefix("# ") {
                font = NSFont.boldSystemFont(ofSize: 20)
                content = String(content.dropFirst(2))
            }

            let lineAttr = NSMutableAttributedString(
                string: content,
                attributes: [.font: font, .foregroundColor: NSColor.textColor]
            )

            // Format clickable Markdown links: [label](https://...)
            if let linkRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\((https?://[^)]+)\)"#) {
                let matches = linkRegex.matches(in: lineAttr.string, range: NSRange(location: 0, length: lineAttr.length))
                for m in matches.reversed() {
                    guard m.numberOfRanges >= 3,
                          let labelRange = Range(m.range(at: 1), in: lineAttr.string),
                          let urlRange = Range(m.range(at: 2), in: lineAttr.string),
                          let url = URL(string: String(lineAttr.string[urlRange])) else { continue }
                    let label = String(lineAttr.string[labelRange])
                    let linkAttr = NSAttributedString(string: label, attributes: [
                        .font: font,
                        .link: url,
                        .foregroundColor: NSColor.linkColor
                    ])
                    lineAttr.replaceCharacters(in: m.range, with: linkAttr)
                }
            }

            // Format **bold** spans
            if let boldRegex = try? NSRegularExpression(pattern: #"\*\*([^*]+)\*\*"#) {
                let boldFont = NSFont.boldSystemFont(ofSize: font.pointSize)
                let matches = boldRegex.matches(in: lineAttr.string, range: NSRange(location: 0, length: lineAttr.length))
                for m in matches.reversed() {
                    guard m.numberOfRanges >= 2,
                          let innerRange = Range(m.range(at: 1), in: lineAttr.string) else { continue }
                    let boldText = String(lineAttr.string[innerRange])
                    lineAttr.replaceCharacters(in: m.range, with: NSAttributedString(string: boldText, attributes: [
                        .font: boldFont,
                        .foregroundColor: NSColor.textColor
                    ]))
                }
            }

            result.append(lineAttr)
            if i < lines.count - 1 {
                result.append(NSAttributedString(string: "\n"))
            }
        }

        return result
    }
}
