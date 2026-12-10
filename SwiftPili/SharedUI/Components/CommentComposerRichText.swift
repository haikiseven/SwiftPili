import UIKit

/// Baseline-aligned inline Bilibili sticker attachment for `CommentInputTextView`.
final class CommentEmoteAttachment: NSTextAttachment {
    let token: String
    let imageURL: String
    private var boxHeight: CGFloat
    private var baselineOffset: CGFloat

    init(token: String, imageURL: String, image: UIImage, font: UIFont) {
        self.token = token
        self.imageURL = imageURL
        self.boxHeight = font.emoteBoxHeight
        self.baselineOffset = font.emoteBaselineOffset
        super.init(data: nil, ofType: nil)
        self.image = image
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateFont(_ font: UIFont) {
        boxHeight = font.emoteBoxHeight
        baselineOffset = font.emoteBaselineOffset
    }

    override func attachmentBounds(
        for textContainer: NSTextContainer?,
        proposedLineFragment lineFrag: CGRect,
        glyphPosition position: CGPoint,
        characterIndex charIndex: Int
    ) -> CGRect {
        let ratio: CGFloat
        if let image, image.size.height > 0, image.size.width > 0 {
            ratio = image.size.width / image.size.height
        } else {
            ratio = 1
        }
        let width = max(boxHeight, min(boxHeight * 1.8, ceil(boxHeight * ratio)))
        return CGRect(x: 0, y: baselineOffset, width: width, height: boxHeight)
    }
}

/// Pure UIKit `UITextView` supporting inline emote attachments, lossless plain-text serialization,
/// clean copy/cut/paste, and `⌘↩` send shortcut.
@MainActor
final class CommentInputTextView: UITextView {
    var onCommandReturn: (() -> Void)?
    var onReadinessChange: (() -> Void)?
    var onPastePlainText: ((String) -> Void)?
    var onCutSelection: (() -> Void)?

    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + [
            UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(handleCommandReturn))
        ]
    }

    @objc private func handleCommandReturn() {
        onCommandReturn?()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onReadinessChange?()
    }

    override func copy(_ sender: Any?) {
        let range = Self.clampedRange(selectedRange, length: textStorage.length)
        guard range.length > 0 else {
            super.copy(sender)
            return
        }
        let slice = textStorage.attributedSubstring(from: range)
        UIPasteboard.general.string = Self.serializedPlainText(from: slice)
    }

    override func cut(_ sender: Any?) {
        let range = Self.clampedRange(selectedRange, length: textStorage.length)
        guard range.length > 0 else {
            super.cut(sender)
            return
        }
        let slice = textStorage.attributedSubstring(from: range)
        UIPasteboard.general.string = Self.serializedPlainText(from: slice)
        if let onCutSelection {
            onCutSelection()
        } else {
            super.cut(sender)
        }
    }

    override func paste(_ sender: Any?) {
        if let pasted = UIPasteboard.general.string, let onPastePlainText {
            onPastePlainText(pasted)
            return
        }
        super.paste(sender)
    }

    static func clampedRange(_ range: NSRange, length: Int) -> NSRange {
        guard range.location != NSNotFound else {
            return NSRange(location: length, length: 0)
        }
        let loc = max(0, min(range.location, length))
        let len = max(0, min(range.length, length - loc))
        return NSRange(location: loc, length: len)
    }

    /// Serializes attributed editor contents back to lossless Bilibili plain markup (replacing
    /// inline `CommentEmoteAttachment`s with their exact `"[doge]"` token).
    static func serializedPlainText(from attributed: NSAttributedString) -> String {
        guard attributed.length > 0 else { return "" }
        let full = NSRange(location: 0, length: attributed.length)
        var result = ""
        result.reserveCapacity(attributed.length)
        let ns = attributed.string as NSString
        attributed.enumerateAttribute(.attachment, in: full, options: []) { value, range, _ in
            if let emote = value as? CommentEmoteAttachment {
                for _ in 0..<range.length {
                    result.append(emote.token)
                }
            } else {
                let chunk = ns.substring(with: range)
                if chunk.contains("\u{FFFC}") {
                    result.append(chunk.replacingOccurrences(of: "\u{FFFC}", with: ""))
                } else {
                    result.append(chunk)
                }
            }
        }
        return result
    }

    /// Converts a display-space UTF-16 `NSRange` (where each inline sticker is 1 unit) into a
    /// plain-text UTF-16 `NSRange` (where `"[doge]"` is 6 units).
    static func plainRange(for displayRange: NSRange, in attributed: NSAttributedString) -> NSRange {
        let clamped = clampedRange(displayRange, length: attributed.length)
        let start = plainOffset(forDisplayOffset: clamped.location, in: attributed)
        let end = plainOffset(forDisplayOffset: clamped.location + clamped.length, in: attributed)
        return NSRange(location: start, length: max(0, end - start))
    }

    /// Converts a plain-text UTF-16 `NSRange` back into display-space UTF-16 coordinates.
    static func displayRange(for plainRange: NSRange, in attributed: NSAttributedString) -> NSRange {
        let start = displayOffset(forPlainOffset: max(0, plainRange.location), in: attributed)
        let end = displayOffset(forPlainOffset: max(0, plainRange.location + plainRange.length), in: attributed)
        return NSRange(location: start, length: max(0, end - start))
    }

    private static func plainOffset(forDisplayOffset target: Int, in attributed: NSAttributedString) -> Int {
        guard target > 0, attributed.length > 0 else { return 0 }
        let limit = min(target, attributed.length)
        var plain = 0
        attributed.enumerateAttribute(.attachment, in: NSRange(location: 0, length: limit), options: []) { value, range, _ in
            if let emote = value as? CommentEmoteAttachment {
                plain += (emote.token as NSString).length * range.length
            } else {
                plain += range.length
            }
        }
        return plain
    }

    private static func displayOffset(forPlainOffset target: Int, in attributed: NSAttributedString) -> Int {
        guard target > 0, attributed.length > 0 else { return 0 }
        var plainSoFar = 0
        var display = attributed.length
        attributed.enumerateAttribute(.attachment, in: NSRange(location: 0, length: attributed.length), options: []) { value, range, stop in
            if let emote = value as? CommentEmoteAttachment {
                let tokenLen = (emote.token as NSString).length
                for step in 0..<range.length {
                    if plainSoFar >= target {
                        display = range.location + step
                        stop.pointee = true
                        return
                    }
                    plainSoFar += tokenLen
                    if plainSoFar >= target {
                        display = range.location + step + 1
                        stop.pointee = true
                        return
                    }
                }
            } else {
                if plainSoFar + range.length >= target {
                    display = range.location + (target - plainSoFar)
                    stop.pointee = true
                    return
                }
                plainSoFar += range.length
            }
        }
        return min(display, attributed.length)
    }
}

/// Shared pure-UIKit token patterns & inline rich formatting rules for comment editing.
enum CommentComposerRichTextRules {
    static let mentionStopCharacters: CharacterSet = {
        var set = CharacterSet.whitespacesAndNewlines
        set.insert(charactersIn: "@，。！？、；：）)]}\u{FFFC}")
        return set
    }()

    static let emoteTokenRegex = try? NSRegularExpression(pattern: "\\[[^\\[\\]\\n\u{FFFC}]{1,24}\\]")
    static let mentionHighlightRegex = try? NSRegularExpression(pattern: "@[^@\\s，。！？、；：）)\\]}\u{FFFC}]{1,30}")
    static let topicHighlightRegex = try? NSRegularExpression(pattern: "#[^#\\n\u{FFFC}]{1,32}#")
    static let timestampHighlightRegex = try? NSRegularExpression(
        pattern: "(?<![A-Za-z0-9:.])(?:([0-9]{1,2}):([0-5][0-9]):([0-5][0-9])|([0-5]?[0-9]):([0-5][0-9]))(?![A-Za-z0-9:]|\\.[0-9])"
    )

    static func isEmailLikePrecedingCharacter(_ char: String) -> Bool {
        guard let scalar = char.unicodeScalars.first, char.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return (v >= 0x30 && v <= 0x39) // 0-9
            || (v >= 0x41 && v <= 0x5A) // A-Z
            || (v >= 0x61 && v <= 0x7A) // a-z
            || v == 0x2E || v == 0x5F || v == 0x25 || v == 0x2B || v == 0x2D // ._%+-
    }
}
