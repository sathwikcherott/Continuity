import ContinuityCore
import SwiftUI

private final class PhoneSMSViewState: ObservableObject {
    @Published var selection: Int64?
    @Published var query = ""
    @Published var address = ""
    @Published var bodyText = ""
    @Published var replies: [Int64: String] = [:]
    var sendingReply: Int64?
    @Published var composing = false
    @Published var showRecipients = false
}

private struct SMSRecipient: Identifiable {
    let name: String
    let number: String
    var id: String { number }
}

private enum SMSConversationRow: Identifiable {
    case text(Wire.SMS)
    case file(ChatMessage)

    var id: String {
        switch self {
        case .text(let message): return "sms-\(message.id)"
        case .file(let message): return message.id.uuidString
        }
    }

    var time: Date {
        switch self {
        case .text(let message): return Date(timeIntervalSince1970: Double(message.date) / 1_000)
        case .file(let message): return message.time
        }
    }
}

struct PhoneSMSView: View {
    @ObservedObject var model: MacModel
    @StateObject private var viewState = PhoneSMSViewState()
    @Environment(\.colorScheme) private var colorScheme

    private var threads: [[Wire.SMS]] {
        Dictionary(grouping: model.smsMessages, by: \.thread).values
            .map { $0.sorted { ($0.date, $0.id) > ($1.date, $1.id) } }
            .sorted { ($0[0].date, $0[0].id) > ($1[0].date, $1[0].id) }
    }

    private var selected: [Wire.SMS] {
        threads.first { $0.first?.thread == viewState.selection } ?? []
    }

    private var filtered: [[Wire.SMS]] {
        viewState.query.isEmpty ? threads : threads.filter { thread in
            thread.contains { $0.address.localizedStandardContains(viewState.query) || $0.body.localizedStandardContains(viewState.query) }
        }
    }

    private var recipientQuery: String {
        viewState.address.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var recipients: [SMSRecipient] {
        let query = recipientQuery
        let digits = query.filter { $0.isASCII && $0.isNumber }
        let numberQuery = !digits.isEmpty && query.allSatisfy { "0123456789+() -".contains($0) }
        var choices: [SMSRecipient] = []
        var seen = Set<String>()
        for contact in model.contacts {
            let matchesName = query.isEmpty || contact.name.localizedStandardContains(query)
            for number in contact.phones {
                guard Wire.smsDraft(address: number, body: "x") != nil else { continue }
                let normalized = number.filter { $0.isASCII && $0.isNumber }
                guard matchesName || (numberQuery && normalized.contains(digits)),
                      seen.insert(number.hasPrefix("+") ? "+" + normalized : normalized).inserted else { continue }
                choices.append(SMSRecipient(name: contact.name, number: number))
                if choices.count == 8 { return choices }
            }
        }
        return choices
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(model.smsStatus)
                    .font(.subheadline)
                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise", action: model.refreshSMS)
                    .buttonStyle(GooglePillButtonStyle(role: .outlined, compact: true))
                Button("New SMS", systemImage: "square.and.pencil", action: startDraft)
                    .buttonStyle(GooglePillButtonStyle(role: .filled, compact: true))
                    .disabled(model.smsSending)
            }
            .disabled(!model.smsAvailable)

            if let status = model.smsSendStatus {
                GoogleStatusPill(text: status, icon: "info.circle", showDot: false, tone: .primary)
            }

            HSplitView {
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                        TextField("Search SMS", text: $viewState.query)
                            .textFieldStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(GoogleTheme.surfaceTonal(for: colorScheme), in: Capsule())
                    .padding(.horizontal, 10)
                    .padding(.top, 10)

                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(filtered.compactMap(\.first)) { message in
                                let isSelected = viewState.selection == message.thread
                                Button {
                                    viewState.selection = message.thread
                                } label: {
                                    HStack(spacing: 10) {
                                        GoogleMonogramAvatar(name: message.address, size: 34)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(message.address)
                                                .font(.subheadline.weight(.semibold))
                                                .lineLimit(1)
                                            Text(message.body)
                                                .font(.caption)
                                                .foregroundStyle(isSelected
                                                                 ? GoogleTheme.onPrimaryContainer(for: colorScheme).opacity(0.85)
                                                                 : GoogleTheme.onSurfaceVariant(for: colorScheme))
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .background(
                                        isSelected ? GoogleTheme.primaryContainer(for: colorScheme) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    )
                                    .foregroundStyle(isSelected
                                                     ? GoogleTheme.onPrimaryContainer(for: colorScheme)
                                                     : GoogleTheme.onSurface(for: colorScheme))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                    }
                }
                .frame(minWidth: 210, idealWidth: 270)
                .googleCard(cornerRadius: 18)

                VStack(alignment: .leading, spacing: 12) {
                    if let latest = selected.first {
                        HStack(spacing: 10) {
                            GoogleMonogramAvatar(name: latest.address, size: 34)
                            Text(latest.address)
                                .font(.title3.weight(.semibold))
                            Spacer()
                        }
                        .padding(.bottom, 4)
                        Divider().opacity(0.5)
                        conversation(thread: latest.thread)
                        replyComposer(to: latest)
                    } else {
                        VStack(spacing: 10) {
                            GoogleIconBadge(systemImage: "bubble.left.and.bubble.right.fill", tone: .primary, size: 46, iconSize: 20, circular: true)
                            Text("Select a conversation")
                                .font(.headline)
                                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .padding(16)
                .frame(minWidth: 290)
                .googleCard(cornerRadius: 18)
            }
        }
        .onAppear {
            if viewState.selection == nil { viewState.selection = threads.first?.first?.thread }
        }
        .onChange(of: model.paired) { paired in
            if !paired {
                viewState.selection = nil
                viewState.replies.removeAll()
                viewState.sendingReply = nil
                viewState.composing = false
                viewState.bodyText = ""
                viewState.address = ""
            }
        }
        .onChange(of: model.smsMessages.first?.id) { _ in
            if viewState.selection == nil || selected.isEmpty { viewState.selection = threads.first?.first?.thread }
        }
        .onChange(of: model.smsSendStatus) { value in
            guard let value else { return }
            if let thread = viewState.sendingReply {
                if value == "SMS sent." { viewState.replies[thread] = nil }
                viewState.sendingReply = nil
            } else if value == "SMS sent.", viewState.composing {
                viewState.composing = false
                viewState.bodyText = ""
            }
        }
        .sheet(isPresented: $viewState.composing) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    GoogleIconBadge(systemImage: "square.and.pencil", tone: .primary, size: 38, iconSize: 16, circular: true)
                    Text("New SMS").font(.title3.weight(.semibold))
                }
                recipientField
                TextEditor(text: $viewState.bodyText)
                    .font(.body)
                    .frame(minHeight: 120)
                    .padding(6)
                    .background(GoogleTheme.surfaceTonal(for: colorScheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(GoogleTheme.outlineVariant(for: colorScheme), lineWidth: 1)
                    }
                    .accessibilityLabel("SMS message")
                HStack {
                    Button("Cancel") { viewState.composing = false }
                        .buttonStyle(GooglePillButtonStyle(role: .outlined))
                        .keyboardShortcut(.cancelAction)
                        .disabled(model.smsSending)
                    Spacer()
                    Button(model.smsSending ? "Sending…" : "Send SMS") {
                        model.sendSMS(address: recipientQuery, body: viewState.bodyText)
                    }
                    .buttonStyle(GooglePillButtonStyle(role: .filled))
                    .disabled(!model.directSMSAllowed || model.smsSending ||
                              Wire.smsDraft(address: recipientQuery, body: viewState.bodyText) == nil)
                }
                if !model.smsAvailable {
                    Text("Connect your phone to send SMS.").foregroundStyle(.secondary).font(.callout)
                } else if !model.directSMSAvailable {
                    Text("Update Continuity on Android to send SMS from this Mac.").foregroundStyle(.secondary).font(.callout)
                } else if !model.directSMSAllowed {
                    Text("On Android, open Continuity → Device → Allow sending SMS from Mac.")
                        .foregroundStyle(.secondary).font(.callout)
                } else if let status = model.smsSendStatus {
                    Text(status).foregroundStyle(.secondary).font(.callout)
                }
            }
            .padding(24)
            .frame(width: 480)
            .background(GoogleTheme.canvas(for: colorScheme))
        }
    }

    private func conversation(thread: Int64) -> some View {
        let files = model.chatMessages.filter { $0.smsThread == thread && $0.attachment != nil }
        let rows = (selected.reversed().map(SMSConversationRow.text) + files.map(SMSConversationRow.file))
            .sorted { $0.time < $1.time }

        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(rows) { row in
                        switch row {
                        case .text(let item):
                            VStack(alignment: item.outgoing ? .trailing : .leading, spacing: 4) {
                                Text(item.body)
                                    .textSelection(.enabled)
                                    .foregroundStyle(item.outgoing
                                                     ? GoogleTheme.onPrimary(for: colorScheme)
                                                     : GoogleTheme.onSurface(for: colorScheme))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .background(
                                        item.outgoing
                                            ? GoogleTheme.primary(for: colorScheme)
                                            : GoogleTheme.surfaceTonal(for: colorScheme),
                                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    )
                                Text(row.time.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                                    .padding(.horizontal, 4)
                            }
                            .frame(maxWidth: 380, alignment: item.outgoing ? .trailing : .leading)
                            .frame(maxWidth: .infinity, alignment: item.outgoing ? .trailing : .leading)
                        case .file(let item):
                            MacChatBubble(message: item, model: model)
                        }
                    }
                    Color.clear.frame(height: 1).id("conversation-bottom")
                }
            }
            .frame(maxHeight: .infinity)
            .onAppear { proxy.scrollTo("conversation-bottom", anchor: .bottom) }
            .onChange(of: rows.last?.id) { _ in
                proxy.scrollTo("conversation-bottom", anchor: .bottom)
            }
        }
        .id(thread)
    }

    private func replyComposer(to message: Wire.SMS) -> some View {
        let thread = message.thread
        let draft = Binding(
            get: { viewState.replies[thread, default: ""] },
            set: { viewState.replies[thread] = $0.isEmpty ? nil : $0 }
        )
        let canReply = Wire.smsDraft(address: message.address, body: "x") != nil
        let isSending = model.smsSending && viewState.sendingReply == thread
        let canSend = model.smsAvailable && model.directSMSAllowed && !model.smsSending &&
            Wire.smsDraft(address: message.address, body: draft.wrappedValue) != nil

        return VStack(alignment: .leading, spacing: 6) {
            if isSending {
                Text("Sending SMS…").font(.caption).foregroundStyle(.secondary)
            } else if !canReply {
                Text("This sender can’t receive SMS replies.").font(.caption).foregroundStyle(.secondary)
            } else if !model.directSMSAllowed {
                Text(model.directSMSAvailable
                    ? "On Android, open Continuity → Device → Allow sending SMS from Mac."
                    : "Update Continuity on Android to send SMS from this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if draft.wrappedValue.utf8.count > Wire.textLimit {
                Text("Message is too long.").font(.caption).foregroundStyle(.secondary)
            }
            GlowingMessageField(
                text: draft,
                isEnabled: canSend,
                canAttach: model.canChooseFile,
                attach: { model.chooseChatAttachment(smsThread: thread) },
                send: {
                    guard canSend else { return }
                    viewState.sendingReply = thread
                    model.sendSMS(address: message.address, body: draft.wrappedValue)
                },
                placeholder: "Reply by SMS…",
                composerLabel: "SMS reply",
                sendLabel: "Send SMS reply",
                attachmentHelp: "Send a file to your paired phone over Continuity",
                canEdit: canReply && !isSending
            )
        }
        .padding(.top, 2)
        .padding(.bottom, 6)
    }

    private var recipientField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Name or phone number", text: Binding(
                    get: { viewState.address },
                    set: { viewState.address = $0; viewState.showRecipients = true }
                ))
                .textFieldStyle(.roundedBorder)
                Button("Contacts", systemImage: "person.crop.circle") {
                    viewState.showRecipients.toggle()
                }
            }
            if viewState.showRecipients {
                let choices = recipients
                if choices.isEmpty {
                    Text(model.contacts.isEmpty ? "Sync contacts to see suggestions." : "No matching contacts.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(choices) { choice in
                                Button {
                                    viewState.address = choice.number
                                    viewState.showRecipients = false
                                } label: {
                                    HStack {
                                        Text(choice.name.isEmpty ? choice.number : choice.name).lineLimit(1)
                                        Spacer()
                                        if !choice.name.isEmpty { Text(choice.number).foregroundStyle(.secondary) }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(height: CGFloat(min(choices.count, 4)) * 27)
                }
            }
        }
        .disabled(model.smsSending)
    }

    private func startDraft() {
        viewState.address = ""
        viewState.bodyText = ""
        viewState.showRecipients = false
        model.clearSMSSendStatus()
        viewState.composing = true
    }
}
