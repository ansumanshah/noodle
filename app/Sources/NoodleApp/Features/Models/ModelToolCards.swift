import AppKit
import NoodleCore
import SwiftUI

extension NSAttributedString.Key {
    /// `toggle:<id>` or `undo:<id>`: clicking the run expands the card or undoes the write.
    static let modelToolAction = NSAttributedString.Key("NoodleModelToolAction")
    /// The glyph the transcript covers with a spinner while the call runs.
    static let modelToolRunning = NSAttributedString.Key("NoodleModelToolRunning")
}

/// Tool cards as transcript text: one compact line per call, details in a code panel when expanded.
enum ModelToolCardText {
    static func cards(_ calls: [ModelToolCall], expanded: Set<String>, undoable: Set<String>) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for call in calls {
            result.append(line(call, undoable: undoable.contains(call.id)))
            if expanded.contains(call.id) { result.append(details(call)) }
            if let image = thumbnail(call) { result.append(image) }
        }
        return result
    }

    static let thumbnailHeight: CGFloat = 120

    /// The image a tool returned, on its own line under the card.
    static func thumbnail(_ call: ModelToolCall, home: URL = NoodlePaths.resolve().root) -> NSAttributedString? {
        guard let name = call.image, let data = ModelChatAttachments.load(name, home: home),
              let image = NSImage(data: data), image.size.height > 0 else { return nil }
        let attachment = NSTextAttachment()
        attachment.image = image
        let scale = min(1, thumbnailHeight / image.size.height)
        attachment.bounds = CGRect(x: 0, y: 0, width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        image.accessibilityDescription = String(localized: "Image from \(call.name)")
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 6
        let line = NSMutableAttributedString(attachment: attachment)
        line.append(NSAttributedString(string: "\n"))
        line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
        return line
    }

    private static var font: NSFont { .systemFont(ofSize: 12.5) }

    private static func symbol(_ call: ModelToolCall) -> (String, NSColor) {
        switch call.state {
        case .failed: ("exclamationmark.triangle", .systemRed)
        case .denied: ("hand.raised", .secondaryLabelColor)
        case .undone: ("arrow.uturn.backward", .secondaryLabelColor)
        case .running, .done:
            (["read_web_page": "globe", "list_folder": "folder", "read_file": "doc.text", "write_file": "square.and.pencil"][call.name]
                ?? "wrench.and.screwdriver", .secondaryLabelColor)
        }
    }

    private static func line(_ call: ModelToolCall, undoable: Bool) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 6
        let base: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: call.state == .failed ? NSColor.labelColor : NSColor.secondaryLabelColor,
            .paragraphStyle: style, .modelToolAction: "toggle:\(call.id)",
        ]
        let line = NSMutableAttributedString()
        let attachment = NSTextAttachment()
        let (name, color) = symbol(call)
        let configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium).applying(.init(paletteColors: [color]))
        // While running, a clear placeholder of the same size sits under the spinner.
        attachment.image = call.state == .running ? NSImage(size: NSSize(width: 13, height: 13))
            : NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        attachment.bounds = CGRect(x: 0, y: -2, width: 13, height: 13)
        let icon = NSMutableAttributedString(attachment: attachment)
        icon.addAttributes(base, range: NSRange(location: 0, length: icon.length))
        if call.state == .running { icon.addAttribute(.modelToolRunning, value: true, range: NSRange(location: 0, length: icon.length)) }
        line.append(icon)
        line.append(NSAttributedString(string: "  " + call.summary, attributes: base))
        if undoable, call.state == .done {
            var undo = base
            undo[.modelToolAction] = "undo:\(call.id)"
            undo[.foregroundColor] = NSColor(WorkspaceStyle.models.ink)
            undo[.font] = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
            line.append(NSAttributedString(string: "  ·  ", attributes: base))
            line.append(NSAttributedString(string: String(localized: "Undo"), attributes: undo))
        }
        line.append(NSAttributedString(string: "\n", attributes: base))
        return line
    }

    private static func details(_ call: ModelToolCall) -> NSAttributedString {
        let arguments = (try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8)))
            .flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) }
            .map { String(decoding: $0, as: UTF8.self) } ?? call.arguments
        var text = String(localized: "Asked for") + "\n" + ModelTools.excerpt(arguments)
        if !call.detail.isEmpty { text += "\n\n" + String(localized: "Result") + "\n" + call.detail }
        let style = NSMutableParagraphStyle()
        style.headIndent = ModelChatMarkdown.codeInset
        style.firstLineHeadIndent = ModelChatMarkdown.codeInset
        style.tailIndent = -ModelChatMarkdown.codeInset
        let block = NSMutableAttributedString(string: text.trimmingCharacters(in: .newlines), attributes: [
            .font: ModelChatMarkdown.codeFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
            .modelCodeBlock: true, .modelToolAction: "toggle:\(call.id)",
        ])
        // Air above the panel goes on its first line only: every line is its own paragraph.
        let start = style.mutableCopy() as? NSMutableParagraphStyle ?? style
        start.paragraphSpacingBefore = Space.s
        let firstBreak = (block.string as NSString).range(of: "\n")
        block.addAttribute(.paragraphStyle, value: start,
                           range: NSRange(location: 0, length: firstBreak.location == NSNotFound ? block.length : firstBreak.location))
        // Air under the panel goes on its last line, as `ModelChatMarkdown.closeCodeBlock` does.
        let end = style.mutableCopy() as? NSMutableParagraphStyle ?? style
        end.paragraphSpacing = 12
        let lastBreak = (block.string as NSString).range(of: "\n", options: .backwards)
        let lastLine = lastBreak.location == NSNotFound ? 0 : lastBreak.upperBound
        block.addAttribute(.paragraphStyle, value: end, range: NSRange(location: lastLine, length: block.length - lastLine))
        block.append(NSAttributedString(string: "\n", attributes: [.font: ModelChatMarkdown.codeFont, .paragraphStyle: end,
                                                                  .modelCodeBlock: true]))
        return block
    }
}

/// Asks before the model writes a file: the path, what changes, and three answers.
struct ModelToolApprovalCard: View {
    let approval: ModelToolApproval
    let decide: (ModelToolApproval.Decision) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                Image(systemName: "square.and.pencil").foregroundStyle(WorkspaceStyle.models.base).accessibilityHidden(true)
                Text(approval.creates ? "Create this file?" : "Change this file?").font(.callout.weight(.semibold))
            }
            Text(approval.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            ScrollView {
                Text(approval.diff).font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled).padding(Space.s)
            }
            // Short diffs take their own height; long ones scroll inside a capped box.
            .frame(maxHeight: 140)
            .fixedSize(horizontal: false, vertical: true)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Radius.control, style: .continuous))
            HStack(spacing: Control.gap) {
                Button("Allow Once") { decide(.once) }.buttonStyle(.neutralAction)
                Button("Always for This Folder") { decide(.always) }.buttonStyle(.neutralAction)
                    .help("Writes in \((approval.folder as NSString).lastPathComponent) won’t ask again in this chat")
                Spacer(minLength: 0)
                Button("Deny") { decide(.deny) }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .frame(height: Control.height).contentShape(Rectangle())
            }
        }
        .cardSurface()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(approval.creates ? "Create \(approval.path)?" : "Change \(approval.path)?")
    }
}

/// The chat's folders for the file tools, each removable.
struct ModelToolFolderChips: View {
    let folders: [String]
    let remove: (String) -> Void

    var body: some View {
        HStack(spacing: Space.s) {
            ForEach(folders, id: \.self) { path in
                HStack(spacing: Space.xs) {
                    Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text((path as NSString).lastPathComponent).lineLimit(1)
                    Button("Remove folder", systemImage: "xmark.circle.fill") { remove(path) }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
                .font(.callout)
                .padding(.horizontal, Space.s)
                .controlSurface()
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Folder \((path as NSString).lastPathComponent)")
                .accessibilityAction(named: "Remove folder") { remove(path) }
                // After the combined accessibility element, so the path is the tooltip once, not once per merged child.
                .help(path)
            }
        }
    }
}
