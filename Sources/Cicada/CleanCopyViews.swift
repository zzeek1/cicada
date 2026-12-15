import AppKit
import SwiftUI

struct CleanCopyView: View {
    @ObservedObject var engine: CleanCopyEngine
    let session: Session
    let header: AnyView
    let onJump: (Double) -> Void

    var body: some View {
        let _ = engine.revision
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header.padding(.bottom, 16)
                content
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 40).padding(.vertical, 36)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private var content: some View {
        let state = engine.states[session.id]
        if state == .working {
            HStack(spacing: 10) {
                Spinner()
                HStack(spacing: 0) { Text("正在生成顺稿"); AnimatedDots() }
                    .font(.system(size: 15, weight: .bold))
            }
            .padding(.top, 8)
        } else if let c = engine.copy(session.id), !c.paragraphs.isEmpty {
            if c.covered != session.lines.count {
                notice(L("文字记录有变化，顺稿可能不全"))
            }
            if state == .failed { notice(L("重新生成没有成功，下面是上一版")) }
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(Array(c.paragraphs.enumerated()), id: \.offset) { _, p in
                    paragraph(p)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(state == .noKey ? L("顺稿需要 AI 服务，先在设置里填好 key")
                     : state == .failed ? L("顺稿没有生成成功")
                     : L("把文字记录去掉口头语、重复和改口，整理成通顺的文字；原文不变"))
                    .font(.system(size: 13)).foregroundStyle(Palette.secondary)
                Button(state == .failed ? L("重试") : L("生成顺稿")) { engine.generate(session.id) }
                    .disabled(session.endedAt == nil)
            }
            .padding(.top, 8)
        }
    }

    private func notice(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Palette.secondary).padding(.bottom, 12)
    }

    private func paragraph(_ p: CleanParagraph) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                TimeLink(text: TranscriptExport.clock(p.t), t: p.t, onJump: onJump).padding(.leading, -6)
                if let who = speaker(p) {
                    Text(who).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.secondary)
                }
            }
            Text(p.text).font(.system(size: 14)).foregroundStyle(Palette.ink).lineSpacing(4).textSelection(.enabled)
        }
    }

    private func speaker(_ p: CleanParagraph) -> String? {
        let numbers = TranscriptExport.speakerNumbers(session)
        guard TranscriptExport.saysWho(session, numbers), let l = session.lines.first(where: { $0.id == p.from }) else { return nil }
        return TranscriptExport.speakerName(l, numbers, SpeakerLabels.names(session))
    }
}

struct CleanCopyTools: View {
    @ObservedObject var engine: CleanCopyEngine
    let session: Session

    var body: some View {
        let _ = engine.revision
        if let c = engine.copy(session.id), !c.paragraphs.isEmpty, engine.states[session.id] != .working {
            HStack(spacing: 22) {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(CleanCopy.plain(c), forType: .string)
                } label: {
                    Text("复制顺稿").font(.system(size: 13)).foregroundStyle(Palette.secondary)
                }
                .buttonStyle(.plain)
                Button { engine.generate(session.id) } label: {
                    Text("重新生成").font(.system(size: 13)).foregroundStyle(Palette.secondary)
                }
                .buttonStyle(.plain)
                .help(L("用现在的文字记录重新整理一遍"))
            }
        }
    }
}
