import ImuksRichText
import SwiftUI

extension AttributedString {
    /// For showing, not tapping: links are only text, and spoilers stay covered.
    init(_ text: RichText, onOneLine: Bool = false) {
        self.init()
        for run in text.runs {
            var part = AttributedString(onOneLine ? run.text.replacing("\n", with: " ") : run.text)
            let style = run.attributes.style
            var intent: InlinePresentationIntent = []
            if style.contains(.bold) { intent.insert(.stronglyEmphasized) }
            if style.contains(.italic) { intent.insert(.emphasized) }
            if style.contains(.strikethrough) { intent.insert(.strikethrough) }
            if style.contains(.code) { intent.insert(.code) }
            if !intent.isEmpty { part.inlinePresentationIntent = intent }
            if style.contains(.underline) { part.swiftUI.underlineStyle = .single }
            if run.attributes.spoiler != nil {
                // The text itself would still be read out.
                part = AttributedString(String(repeating: "▇", count: min(run.text.count, 12)))
            }
            append(part)
        }
    }
}
