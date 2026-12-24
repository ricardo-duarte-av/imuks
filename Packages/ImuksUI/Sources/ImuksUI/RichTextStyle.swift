import ImuksRichText
import SwiftUI

extension AttributedString {
    /// For showing, not tapping: links are only text, and spoilers stay covered.
    init(_ text: RichText, onOneLine: Bool = false) {
        self.init()
        for run in text.runs {
            if run.attributes.spoiler != nil {
                // The text itself would still be read out.
                append(AttributedString(String(repeating: "▇", count: min(run.text.count, 12))))
            } else {
                append(AttributedString(onOneLine ? run.text.replacing("\n", with: " ") : run.text, style: run.attributes.style))
            }
        }
    }

    init(_ text: String, style: RichText.Style) {
        self.init(text)
        var intent: InlinePresentationIntent = []
        if style.contains(.bold) { intent.insert(.stronglyEmphasized) }
        if style.contains(.italic) { intent.insert(.emphasized) }
        if style.contains(.strikethrough) { intent.insert(.strikethrough) }
        if style.contains(.code) { intent.insert(.code) }
        if !intent.isEmpty { self.inlinePresentationIntent = intent }
        if style.contains(.underline) { self.swiftUI.underlineStyle = .single }
    }
}
