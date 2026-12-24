import ActivityKit
import SwiftUI
import WidgetKit

private struct Badge: View {
    let size: CGFloat
    let unread: Bool
    var body: some View {
        SkydiveEmblem(size:size,compact:true)
            .frame(width:size,height:size)
            .overlay(alignment:.topTrailing) {
                if unread {
                    Circle()
                        .fill(Color(red:0.53, green:0.67, blue:0.78))
                        .frame(width:size * 0.36, height:size * 0.36)
                        .overlay(Circle().stroke(.black, lineWidth:1))
                }
            }
            .accessibilityLabel(unread ? String(localized: "SkyPhone, unread update") : String(localized: "SkyPhone"))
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
            .accessibilityLabel(note.kind == .help ? String(localized: "SkyPhone needs help") : String(localized: "SkyPhone reply"))
    }
}

@main struct SkydiveWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for:SkydiveAttributes.self) { context in
            HStack(spacing:14) {
                Badge(size:48, unread:context.state.hasUnreadUpdate)
                VStack(alignment:.leading,spacing:3) {
                    HStack(spacing:6) {
                        Text("SkyPhone").font(.headline)
                        if let note = context.state.feedbackNote, note.needsAlert {
                            Text(context.state.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                    if let issue = context.state.issue {
                        Text(issue.title).font(.subheadline).foregroundStyle(.secondary)
                    } else if let note = context.state.feedbackNote, note.needsAlert {
                        NotePreview(note:note)
                    } else {
                        Text(context.state.sharingActive ? String(localized: "Sharing screen and microphone") : context.state.title)
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName:"chevron.right").foregroundStyle(.secondary)
            }.padding(18)
            .widgetURL(context.state.hasUnreadUpdate ? SkydiveAttributes.replyURL : nil)
        } dynamicIsland: { context in
            let hasReply = context.state.feedbackNote?.kind == .reply
            let previewLines = hasReply && context.state.issue == nil ? 4 : 3
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Badge(size:40, unread:context.state.hasUnreadUpdate) }
                DynamicIslandExpandedRegion(.trailing) {
                    if hasReply {
                        Link(destination:SkydiveAttributes.replyURL) {
                            Image(systemName:"chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width:44,height:44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(String(localized: "Read full reply"))
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing:3) {
                        Text("SkyPhone").font(.headline)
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
                Badge(size:22, unread:context.state.hasUnreadUpdate)
            } compactTrailing: {
                // Keep the same footprint through listening, progress, alerts and pause.
                Group {
                    if context.state.issue != nil {
                        Image(systemName:"exclamationmark.circle").foregroundStyle(.orange)
                            .accessibilityLabel(context.state.title)
                    } else if let note = context.state.feedbackNote, note.needsAlert {
                        NoteBadge(note:note)
                    } else if context.state.sharingActive {
                        Image(systemName:"mic.fill").foregroundStyle(.cyan).accessibilityLabel(String(localized: "Listening"))
                    } else if context.state.phase == .ready {
                        Image(systemName:"ellipsis")
                    } else {
                        Image(systemName:"pause.fill").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(width:22,height:22)
                .transaction { $0.animation = nil }
            } minimal: {
                Badge(size:22, unread:context.state.hasUnreadUpdate)
            }
            .widgetURL(hasReply || context.state.hasUnreadUpdate ? SkydiveAttributes.replyURL : nil)
        }
    }
}
