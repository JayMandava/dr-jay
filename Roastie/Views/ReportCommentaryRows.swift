import SwiftUI

struct ReportCommentaryRows: View {
    let commentary: ReportCommentary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("Assessment", commentary.assessment)
            if let detail = commentary.detail {
                row(detail.label, detail.value)
            }
            row("Commentary", commentary.roast, font: .system(.subheadline, design: .serif))
            row("Next step", commentary.action)
        }
    }

    private func row(_ title: String, _ value: String, font: Font = .subheadline) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(font)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
