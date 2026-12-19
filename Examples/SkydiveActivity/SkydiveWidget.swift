import ActivityKit
import SwiftUI
import WidgetKit

private struct Badge: View {
    let size: CGFloat
    var turns = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack {
            SkydiveEmblem(size:size,compact:true)
                .rotationEffect(.degrees(reduceMotion ? 0 : Double(turns)*36))
                .animation(reduceMotion ? nil : .smooth(duration:0.46),value:turns)
            // Keep the original center aligned. Blend outside the cursor's
            // full radius so no rotated cursor edges peek through.
            SkydiveEmblem(size:size,compact:true)
                .mask {
                    RadialGradient(colors:[.black,.clear],center:.center,
                                   startRadius:size*0.29,endRadius:size*0.36)
                }
                .accessibilityHidden(true)
        }
    }
}

private struct NotePreview: View {
    let note: SessionNote
    var maxLines = 3
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Text(verbatim:note.text)
            .font(.subheadline)
            .lineLimit(textSize.isAccessibilitySize ? 1 : maxLines)
            .fixedSize(horizontal:false,vertical:true)
            .privacySensitive()
    }
}

private struct NoteBadge: View {
    let note: SessionNote

    var body: some View {
        let symbol = note.kind == .help ? "exclamationmark.circle.fill" : "bubble.left.fill"
        let tint: Color = note.kind == .help ? .orange : .cyan
        Image(systemName:symbol)
            .font(.caption2)
            .foregroundStyle(tint)
            .accessibilityLabel(note.kind == .help ? "Skydive needs help" : "Skydive reply")
    }
}

@main struct SkydiveWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for:SkydiveAttributes.self) { context in
            HStack(spacing:14) {
                Badge(size:48,turns:context.state.turns)
                VStack(alignment:.leading,spacing:3) {
                    HStack(spacing:6) {
                        Text("Skydive").font(.headline)
                        if let note = context.state.feedbackNote, note.needsAlert {
                            Text(context.state.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                    if let issue = context.state.issue {
                        Text(issue.title).font(.subheadline).foregroundStyle(.secondary)
                    } else if let note = context.state.feedbackNote, note.needsAlert {
                        NotePreview(note:note)
                    } else {
                        Text(context.state.sharingActive ? "Sharing screen and microphone" : context.state.title)
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName:"chevron.right").foregroundStyle(.secondary)
            }.padding(18)
        } dynamicIsland: { context in
            let hasReply = context.state.feedbackNote?.kind == .reply
            let previewLines = hasReply && context.state.issue == nil ? 4 : 3
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Badge(size:40,turns:context.state.turns) }
                DynamicIslandExpandedRegion(.trailing) {
                    if hasReply {
                        Link(destination:SkydiveAttributes.replyURL) {
                            Image(systemName:"chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width:44,height:44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Read full reply")
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing:3) {
                        Text("Skydive").font(.headline)
                        if !hasReply {
                            Text(context.state.title).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment:.leading,spacing:4) {
                        if let issue = context.state.issue {
                            Text(issue.hint).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(context.state.feedbackNote == nil ? nil : 1)
                        }
                        if case .feedback(let note) = context.state.phase {
                            NotePreview(note:note,maxLines:previewLines)
                                .frame(maxWidth:.infinity,alignment:.leading)
                        }
                    }
                    .padding(.horizontal,8).padding(.bottom,6)
                }
            } compactLeading: {
                Badge(size:22,turns:context.state.turns)
            } compactTrailing: {
                if context.state.issue != nil {
                    Image(systemName:"exclamationmark.circle").foregroundStyle(.orange)
                        .accessibilityLabel(context.state.title)
                } else if let note = context.state.feedbackNote, note.needsAlert {
                    NoteBadge(note:note)
                } else if context.state.sharingActive {
                    VoiceBars(levels:context.state.levels)
                } else if context.state.phase == .ready {
                    Image(systemName:"ellipsis")
                } else {
                    Image(systemName:"pause.fill").font(.caption2).foregroundStyle(.secondary)
                }
            } minimal: {
                if let note = context.state.feedbackNote, note.needsAlert {
                    NoteBadge(note:note)
                } else {
                    Badge(size:22,turns:context.state.turns)
                }
            }
            .widgetURL(hasReply ? SkydiveAttributes.replyURL : nil)
        }
    }
}

private struct VoiceBars: View {
    let levels: [Int]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing:2) {
            ForEach(levels.indices,id:\.self) { i in
                let taper = 1 - CGFloat(abs(i-2))*0.16
                Capsule()
                    .fill(LinearGradient(colors:[Color(red:0.72,green:0.98,blue:1),.cyan,.blue],
                                         startPoint:.top,endPoint:.bottom))
                    .frame(width:3,height:3+CGFloat(levels[i])*2*taper)
            }
        }
        .frame(width:27,height:20)
        .animation(reduceMotion ? nil : .easeOut(duration:0.12),value:levels)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel("Microphone level")
        .accessibilityValue("\(levels.max() ?? 0) of 8")
    }
}
