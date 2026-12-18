import SwiftUI

/// Leser en e-post i appen, med svar laget av assistenten.
struct MailDetailView: View {
    let gid: String
    /// Når true (fra sveip i innboksen) begynner assistenten å skrive svar med en gang.
    var startReply = false
    @State private var mail: GoogleAPI.MailDetail?
    @State private var failed = false
    @State private var draft = ""
    @State private var wish = ""
    @State private var writing = false
    @State private var saved = false
    @State private var error: String?
    @Environment(\.openURL) private var openURL
    @FocusState private var editing: Bool

    var body: some View {
        ZStack {
            HubBackground().onTapGesture { editing = false }
            ScrollView {
                VStack(spacing: 16) {
                    if let mail { content(mail) }
                    else if failed { Text("Kunne ikke hente e-posten.").foregroundStyle(.secondary) }
                    else { ProgressView().padding(40) }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .navigationTitle("E-post")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    if let u = URL(string: "https://mail.google.com/mail/u/0/#inbox/\(gid)") { openURL(u) }
                } label: { Image(systemName: "arrow.up.forward.app") }
            }
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Ferdig") { editing = false } }
        }
        .task {
            do { mail = try await GoogleAPI.mailDetail(id: gid) } catch { failed = true }
            if startReply, let m = mail, draft.isEmpty, !writing { await write(m) }
        }
    }

    @ViewBuilder func content(_ m: GoogleAPI.MailDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(m.subject.isEmpty ? "(uten emne)" : m.subject).font(.title3.bold())
            HStack(alignment: .top) {
                Circle().fill(Hub.blue.gradient).frame(width: 36, height: 36)
                    .overlay(Text(String(m.from.prefix(1)).uppercased()).font(.headline).foregroundStyle(.white))
                VStack(alignment: .leading, spacing: 1) {
                    Text(m.from).font(.subheadline.weight(.semibold))
                    Text(m.fromEmail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let d = m.date {
                    Text(d.formatted(.dateTime.day().month(.abbreviated).hour().minute()))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            Text(m.body).font(.body).textSelection(.enabled)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))

        VStack(alignment: .leading, spacing: 10) {
            Label("Svar med assistenten", systemImage: "sparkles").font(.headline)
            TextField("Hva vil du svare? (valgfritt, f.eks. «takk ja, foreslå fredag»)", text: $wish, axis: .vertical)
                .lineLimit(1...3).focused($editing)
                .padding(12).glassEffect(.regular, in: .rect(cornerRadius: 16))
            Button {
                Task { await write(m) }
            } label: {
                HStack { if writing { ProgressView() }; Text(draft.isEmpty ? "Skriv utkast" : "Skriv på nytt") }
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent).disabled(writing)

            if !draft.isEmpty {
                TextEditor(text: $draft)
                    .focused($editing)
                    .frame(minHeight: 160)
                    .scrollContentBackground(.hidden)
                    .padding(10).glassEffect(.regular, in: .rect(cornerRadius: 16))
                Button {
                    Task { await save(m) }
                } label: {
                    Label(saved ? "Lagret i Gmail-utkast" : "Lagre som utkast i Gmail",
                          systemImage: saved ? "checkmark.circle.fill" : "tray.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass).disabled(saved)
                Text("Utkastet sendes ikke. Du sender det selv fra Gmail.").font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(error).font(.caption).foregroundStyle(Hub.red) }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }

    func write(_ m: GoogleAPI.MailDetail) async {
        editing = false; writing = true; error = nil; saved = false
        defer { writing = false }
        let prompt = """
        Skriv et svar på e-posten under, på samme språk som e-posten. Bare selve svarteksten, uten emnelinje.
        Signer med «Oliver». \(wish.isEmpty ? "" : "Oliver vil svare dette: \(wish)")

        <epost>
        Fra: \(m.from) <\(m.fromEmail)>
        Emne: \(m.subject)

        \(m.body.prefix(6000))
        </epost>
        """
        do {
            let client = ClaudeClient(onText: { t in await MainActor.run { draft = t } })
            draft = try await client.run(history: [.init(role: "user", content: prompt)], tools: [],
                                                 confirm: { _ in false }, status: { _ in })
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch { self.error = error.localizedDescription }
    }

    func save(_ m: GoogleAPI.MailDetail) async {
        let subject = m.subject.lowercased().hasPrefix("re:") ? m.subject : "Re: \(m.subject)"
        do {
            _ = try await GoogleAPI.createDraft(to: m.fromEmail, subject: subject, body: draft,
                                                threadId: m.threadId, inReplyTo: m.messageID)
            saved = true
        } catch { self.error = "Kunne ikke lagre utkastet." }
    }
}
