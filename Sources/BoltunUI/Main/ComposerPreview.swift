import BoltunMarkup
import SwiftUI

struct ComposerPreview: View {
    let blocks: [MessageBlock]
    let resume: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Preview", systemImage: "eye").foregroundStyle(Theme.textSecondary)
                Spacer()
                Button("Back to writing", action: resume)
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.link)
                    .help("Back to writing (Esc)")
            }
            .scaledFont(12, weight: .semibold)
            ScrollView {
                MessageBody(blocks: blocks, client: nil)
                    .environment(\.loadsMessageImages, false)
                    .environment(\.openURL, OpenURLAction { _ in .discarded })
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: ComposerTextView.maxHeight)
            .fixedSize(horizontal: false, vertical: true)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.escape) { resume(); return .handled }
        .onKeyPress(.return) { .handled }
    }
}
