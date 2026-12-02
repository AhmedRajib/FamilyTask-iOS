import SwiftUI

/// Task comments (tablet design T1): face + bubble with name and time, then "Write a comment…".
/// Long-press a comment to react (or delete your own; parents can delete any).
struct CommentsSection: View {
    @EnvironmentObject private var store: FamilyStore
    let task: FamilyTask

    @State private var draft = ""
    @FocusState private var isWriting: Bool
    /// The comment whose reaction bar is open (long-press). Owned by the task screen so a tap
    /// anywhere on it closes the bar.
    @Binding var pickingFor: UUID?
    /// The comment whose "who reacted" sheet is open.
    @State private var showingReactions: UUID?

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let comments = task.allComments
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                SectionLabel("Comments")
                if !comments.isEmpty {
                    Text("\(comments.count)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.ink3)
                        .contentTransition(.numericText())
                }
            }

            ForEach(comments) { comment in
                row(comment)
                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                            removal: .opacity))
            }

            composer
        }
        .animation(Theme.spring, value: comments.map(\.id))
        .animation(Theme.spring, value: comments.map { $0.allReactions })
        .onChange(of: isWriting) { writing in if writing { withAnimation(Theme.spring) { pickingFor = nil } } }
        #if DEBUG
        // Simulator checks: `-pickReaction` opens the reaction bar on the last comment.
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-pickReaction") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { withAnimation(Theme.spring) { pickingFor = comments.last?.id } }
            }
        }
        #endif
        .sheet(item: Binding(get: { showingReactions.map(SheetID.init) }, set: { showingReactions = $0?.id })) { item in
            ReactionsSheet(taskID: task.id, commentID: item.id)
                .environmentObject(store)
        }
    }

    private struct SheetID: Identifiable { let id: UUID }

    /// Messenger-style: other people's comments on the left with their face, mine on the right
    /// in a brand-tinted bubble without a face. Long-press a bubble for reactions (and delete);
    /// reactions show in a small pill under the bubble — tap it to see who reacted.
    private func row(_ comment: TaskComment) -> some View {
        let author = store.member(comment.authorID)
        let isMe = comment.authorID == store.me.id
        let isPicking = pickingFor == comment.id
        let summary = comment.reactionSummary
        return HStack(alignment: .top, spacing: 10) {
            if isMe {
                Spacer(minLength: 48)
            } else if let author {
                AvatarView(member: author, size: 30)
            } else {
                Circle().fill(Theme.surface2).frame(width: 30, height: 30)
            }
            VStack(alignment: isMe ? .trailing : .leading, spacing: -6) {
                bubble(comment, author: author, isMe: isMe)
                    .overlay(alignment: isMe ? .topTrailing : .topLeading) {
                        if isPicking {
                            reactionBar(comment)
                                .offset(y: -50)
                                .transition(.scale(scale: 0.6, anchor: isMe ? .bottomTrailing : .bottomLeading)
                                    .combined(with: .opacity))
                        }
                    }
                if !summary.isEmpty {
                    reactionPill(comment, summary: summary)
                        .padding(.horizontal, 10)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                }
            }
            if !isMe { Spacer(minLength: 24) }
        }
        .padding(.top, isPicking ? 46 : 0)
        .zIndex(isPicking ? 1 : 0)
    }

    private func bubble(_ comment: TaskComment, author: Member?, isMe: Bool) -> some View {
        let time = timeText(comment.createdAt)
        let who = isMe ? "You" : author?.name ?? "Someone"
        return VStack(alignment: isMe ? .trailing : .leading, spacing: 3) {
            Text(isMe ? time : "\(who) · \(time)")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.ink2)
            Text(comment.text)
                .font(.system(size: 14.5))
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(isMe ? Theme.brandSoft : Theme.surface,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(isMe ? Theme.brand.opacity(0.18) : Theme.line))
        .scaleEffect(pickingFor == comment.id ? 1.03 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture { if pickingFor != nil { withAnimation(Theme.spring) { pickingFor = nil } } }
        .onLongPressGesture(minimumDuration: 0.35) {
            Haptic.selection.play()
            isWriting = false
            withAnimation(Theme.spring) { pickingFor = pickingFor == comment.id ? nil : comment.id }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(who), \(time): \(comment.text)")
        .accessibilityValue(reactionsSpoken(comment))
        .accessibilityHint("Long-press to react")
        .accessibilityActions {
            ForEach(Reactions.quick, id: \.self) { emoji in
                Button("React \(emoji)") { react(emoji, to: comment) }
            }
            if store.canDeleteComment(comment) {
                Button("Delete comment") { delete(comment) }
            }
        }
    }

    /// Floating bar over a long-pressed bubble: the quick emoji, then copy and delete.
    private func reactionBar(_ comment: TaskComment) -> some View {
        let mine = comment.allReactions[store.me.id]
        return HStack(spacing: 2) {
            ForEach(Reactions.quick, id: \.self) { emoji in
                Button { react(emoji, to: comment) } label: {
                    Text(emoji)
                        .font(.system(size: 24))
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(mine == emoji ? Theme.brandSoft : .clear))
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(mine == emoji ? "Remove \(emoji)" : "React \(emoji)")
            }
            Rectangle().fill(Theme.line).frame(width: 1, height: 24).padding(.horizontal, 4)
            Button {
                UIPasteboard.general.string = comment.text
                Haptic.light.play()
                withAnimation(Theme.spring) { pickingFor = nil }
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink2)
                    .frame(width: 34, height: 38)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Copy")
            if store.canDeleteComment(comment) {
                Button { delete(comment) } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.urgent)
                        .frame(width: 34, height: 38)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Delete comment")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Theme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.line))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .fixedSize()
    }

    /// "👍❤️ 3" under the bubble; tap to see who reacted.
    private func reactionPill(_ comment: TaskComment, summary: [(emoji: String, count: Int)]) -> some View {
        let total = comment.allReactions.count
        let mine = comment.allReactions[store.me.id] != nil
        return Button { showingReactions = comment.id } label: {
            HStack(spacing: 2) {
                ForEach(summary.prefix(3), id: \.emoji) { Text($0.emoji).font(.system(size: 13)) }
                if total > 1 {
                    Text("\(total)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.ink2)
                        .padding(.leading, 2)
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(mine ? Theme.brandSoft : Theme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(mine ? Theme.brand.opacity(0.25) : Theme.line))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Reactions: \(reactionsSpoken(comment))")
        .accessibilityHint("Shows who reacted")
    }

    private func react(_ emoji: String, to comment: TaskComment) {
        Haptic.light.play()
        withAnimation(Theme.spring) {
            store.react(emoji, to: comment.id, in: task.id)
            pickingFor = nil
        }
    }

    private func delete(_ comment: TaskComment) {
        withAnimation(Theme.spring) {
            pickingFor = nil
            store.deleteComment(comment.id, from: task.id)
        }
    }

    private func reactionsSpoken(_ comment: TaskComment) -> String {
        comment.reactionSummary.map { "\($0.emoji) \($0.count)" }.joined(separator: ", ")
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Write a comment…", text: $draft, axis: .vertical)
                .font(.system(size: 14.5))
                .lineLimit(1...5)
                .focused($isWriting)
                .submitLabel(.send)
                .onSubmit(send)
            if !trimmed.isEmpty {
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(Theme.brand)
                }
                .buttonStyle(PressableStyle())
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel("Send comment")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(isWriting ? Theme.ink3 : Theme.line))
        .animation(.quick(0.2), value: trimmed.isEmpty)
    }

    private func send() {
        guard !trimmed.isEmpty else { return }
        Haptic.light.play()
        withAnimation(Theme.spring) { store.addComment(to: task.id, text: trimmed) }
        draft = ""
    }

    /// "1:05 PM" today, otherwise "Mon 1:05 PM" / "23 Nov".
    private func timeText(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if let days = calendar.dateComponents([.day], from: date, to: .now).day, days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// Who reacted to a comment, with what. Tapping my own row takes my reaction away.
private struct ReactionsSheet: View {
    @EnvironmentObject private var store: FamilyStore
    @Environment(\.dismiss) private var dismiss
    let taskID: UUID
    let commentID: UUID

    private var comment: TaskComment? {
        store.task(taskID)?.allComments.first { $0.id == commentID }
    }

    var body: some View {
        let rows = (comment?.allReactions ?? [:])
            .compactMap { id, emoji in store.member(id).map { (member: $0, emoji: emoji) } }
            .sorted { a, b in
                if (a.member.id == store.me.id) != (b.member.id == store.me.id) { return a.member.id == store.me.id }
                return a.member.name < b.member.name
            }
        VStack(alignment: .leading, spacing: 0) {
            Text("Reactions")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 20)
                .padding(.top, 22)
                .padding(.bottom, 8)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(rows, id: \.member.id) { row in
                        let isMe = row.member.id == store.me.id
                        Button {
                            guard isMe else { return }
                            Haptic.light.play()
                            store.react(row.emoji, to: commentID, in: taskID)
                            if (comment?.allReactions.isEmpty ?? true) { dismiss() }
                        } label: {
                            HStack(spacing: 12) {
                                AvatarView(member: row.member, size: 34)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(isMe ? "You" : row.member.name)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Theme.ink)
                                    if isMe {
                                        Text("Tap to remove")
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(Theme.ink3)
                                    }
                                }
                                Spacer()
                                Text(row.emoji).font(.system(size: 24))
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 9)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!isMe)
                        .accessibilityHint(isMe ? "Removes your reaction" : "")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.background.ignoresSafeArea())
        .presentationDetents([.height(CGFloat(min(rows.count, 6)) * 54 + 90), .medium])
        .presentationDragIndicator(.visible)
        .sheetCornerRadius(26)
    }
}
