import AppKit
import NoodleCore
import SwiftUI

/// The attributed text the transcript lays out: message bodies, headings, attachment strips and user bubbles.
extension ModelChatScrollView {
    func appendMessage(_ message: ModelChatMessage, to document: NSMutableAttributedString, width: CGFloat,
                       tools: ModelToolState) {
        var status: String?
        switch message.state {
        case .cancelled: status = String(localized: "Response cancelled")
        case .failed: status = String(localized: "Response interrupted")
        case .truncated: status = String(localized: "Shortened in saved history")
        default: break
        }
        if message.role == .user {
            if let status { document.append(heading(status, trailing: true)) }
            if let strip = attachmentStrip(message.attachments ?? [], documents: message.documents ?? []) { document.append(strip) }
            document.append(userBubble(message.content, width: width))
        } else {
            document.append(heading("Noodle", status: status))
            let parsed = ModelReasoning(message.content)
            document.append(ModelReasoningText.saved(parsed, message: message, expanded: tools.expanded))
            if let calls = message.tools {
                document.append(ModelToolCardText.cards(calls, expanded: tools.expanded, undoable: tools.undoable))
            }
            if let cached = cachedMessages[message.id], cached.content == message.content {
                document.append(cached.rendered)
            } else {
                let rendered = ModelChatMarkdown.render(parsed.answer, font: bodyFont)
                cachedMessages[message.id] = (message.content, rendered)
                document.append(rendered)
            }
        }
        document.append(turnBreak)
    }

    var bodyAttributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = ModelChatMarkdown.proseLineHeight
        return [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
    }

    /// Ends a turn and leaves air before the next one; the empty line is sized, not a stack of newlines.
    var turnBreak: NSAttributedString {
        let gap = NSMutableParagraphStyle()
        // Tall enough for the hover icons (18 pt) under a user bubble (10 pt padding) without touching it.
        gap.minimumLineHeight = 32
        gap.maximumLineHeight = 32
        return NSAttributedString(string: "\n\n", attributes: [.font: NSFont.systemFont(ofSize: 11), .paragraphStyle: gap])
    }

    /// What a saved attachment shows: the image, a video's first frame with its duration, or an audio chip.
    static func preview(_ name: String, _ data: Data, index: Int, count: Int) -> (NSImage, String)? {
        switch name.split(separator: ".").last {
        case "vid":
            guard let clip = try? JSONDecoder().decode(ModelVideoClip.self, from: data), let first = clip.frames.first,
                  let frame = NSImage(data: first) else { return nil }
            return (ModelChatMedia.badged(frame, duration: clip.duration), String(localized: "Attached video, \(ModelChatMedia.clock(clip.duration))"))
        case "wav":
            let seconds = ModelChatMedia.wavDuration(data)
            return (ModelChatMedia.audioChip(duration: seconds, height: 36), String(localized: "Attached audio, \(ModelChatMedia.clock(seconds))"))
        default:
            return NSImage(data: data).map { ($0, String(localized: "Attached image \(index + 1) of \(count)")) }
        }
    }

    /// Thumbnails of a user message's images, right-aligned above its bubble. The home is the app's own.
    func attachmentStrip(_ names: [String], documents: [ModelChatDocument] = []) -> NSAttributedString? {
        let home = NoodlePaths.resolve().root
        let thumbnailHeight: CGFloat = 96
        let strip = NSMutableAttributedString()
        for document in documents {
            let renderer = ImageRenderer(content: ModelDocumentChip(document: document))
            renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
            guard let image = renderer.nsImage else { continue }
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(origin: .zero, size: image.size)
            image.accessibilityDescription = String(localized: "Attached document \(document.name), \(document.detail)")
            strip.append(NSAttributedString(attachment: attachment))
            strip.append(NSAttributedString(string: " "))
        }
        for (index, name) in names.enumerated() {
            guard let data = ModelChatAttachments.load(name, home: home), let (image, label) = Self.preview(name, data, index: index, count: names.count),
                  image.size.height > 0 else { continue }
            let attachment = NSTextAttachment()
            attachment.image = image
            // An audio chip keeps its own compact height.
            let height = name.hasSuffix(".wav") ? image.size.height : thumbnailHeight
            let scale = height / image.size.height
            attachment.bounds = CGRect(x: 0, y: 0, width: (image.size.width * scale).rounded(), height: height)
            image.accessibilityDescription = label
            strip.append(NSAttributedString(attachment: attachment))
            strip.append(NSAttributedString(string: " "))
        }
        guard strip.length > 0 else { return nil }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .right
        paragraph.tailIndent = -ModelsChrome.bubblePaddingH
        paragraph.paragraphSpacingBefore = ModelsChrome.bubblePaddingV
        strip.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: strip.length))
        strip.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraph, .font: bodyFont]))
        return strip
    }

    /// A user turn: leading-aligned text, pushed right so the bubble hugs its widest line.
    func userBubble(_ content: String, width: CGFloat) -> NSAttributedString {
        let padding = ModelsChrome.bubblePaddingH
        let maximum = max(120, (width * 0.78).rounded() - padding * 2)
        let measure: [NSAttributedString.Key: Any] = [.font: bodyFont]
        let widest = content.components(separatedBy: "\n").map {
            ceil(($0 as NSString).size(withAttributes: measure).width)
        }.max() ?? 0
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.2
        paragraph.tailIndent = -padding
        let indent = max(0, width - padding - min(widest + 1, maximum))
        paragraph.firstLineHeadIndent = indent
        paragraph.headIndent = indent
        paragraph.paragraphSpacingBefore = ModelsChrome.bubblePaddingV
        return NSAttributedString(string: content, attributes: [
            .font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph, .modelUserBubble: true,
        ])
    }

    func heading(_ name: String, status: String? = nil, trailing: Bool = false) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 6
        if trailing { style.alignment = .right }
        let result = NSMutableAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: trailing ? NSColor.secondaryLabelColor : NSColor(WorkspaceStyle.models.ink),
            .paragraphStyle: style,
        ])
        if let status {
            result.append(NSAttributedString(string: "  ·  " + status, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
            ]))
        }
        result.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: style, .font: NSFont.systemFont(ofSize: 12)]))
        return result
    }

}
