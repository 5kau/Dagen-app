import SwiftUI

/// Holder et spørsmål fra assistenten til Oliver har svart Ja/Nei.
@MainActor
final class ConfirmBox: ObservableObject {
    @Published var question: String?
    private var cont: CheckedContinuation<Bool, Never>?
    func ask(_ q: String) async -> Bool {
        await withCheckedContinuation { c in cont = c; question = q }
    }
    func answer(_ yes: Bool) { question = nil; cont?.resume(returning: yes); cont = nil }
}

struct AssistantCard: View {
    /// Kalles når assistenten er ferdig, så kalender/innboks oppdateres med en gang.
    var onDone: () async -> Void = {}
    @FocusState private var typing: Bool
    init(onDone: @escaping () async -> Void = {}) { self.onDone = onDone }
    @AppStorage("hub-chat-v1") private var stored = Data()
    @State private var messages: [ClaudeClient.Msg] = []
    @State private var input = ""
    @State private var busy = false
    @State private var status: String?
    @State private var streaming = ""
    @State private var error: String?
    @StateObject private var confirm = ConfirmBox()
    @StateObject private var voice = VoiceNote()

    var body: some View {
        GlassCard(title: "Assistent", symbol: "bubble.left.fill", tint: Hub.blue, glassTint: Hub.blue.opacity(0.16)) {
            VStack(spacing: 8) {
                if messages.isEmpty {
                    Text("Spør om dagen din, be meg flytte en avtale, svare på en e-post – eller hold inne mikrofonen for et hurtignotat.")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !messages.isEmpty {
                    HStack {
                        Spacer()
                        Button {
                            withAnimation(.snappy) { messages = []; error = nil; stored = Data() }
                        } label: {
                            Label("Tøm", systemImage: "trash").font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.glass)
                        .disabled(busy)
                    }
                }
                ForEach(Array(messages.suffix(8).enumerated()), id: \.offset) { _, m in bubble(m) }
                if busy && !streaming.isEmpty { bubble(.init(role: "assistant", content: streaming)) }

                if let q = confirm.question { confirmCard(q) }
                if busy && confirm.question == nil && (streaming.isEmpty || status != nil) {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(status ?? "Tenker …").font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if voice.recording {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "waveform").foregroundStyle(Hub.red).symbolEffect(.variableColor.iterative)
                        Text(voice.transcript.isEmpty ? "Lytter …" : voice.transcript)
                            .font(.subheadline).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if let e = error ?? voice.problem { Text(e).font(.caption).foregroundStyle(Hub.red) }

                HStack(spacing: 8) {
                    TextField("Skriv en melding", text: $input, axis: .vertical)
                        .lineLimit(1...4)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .focused($typing)
                        .onSubmit { send(input) }
                    if input.trimmingCharacters(in: .whitespaces).isEmpty {
                        micButton
                    } else {
                        Button { send(input) } label: { circle("arrow.up", Hub.blue) }.disabled(busy)
                    }
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Ferdig") { typing = false }
            }
        }
        .onAppear { messages = (try? JSONDecoder().decode([ClaudeClient.Msg].self, from: stored)) ?? [] }
    }

    var micButton: some View {
        circle(voice.recording ? "stop.fill" : "mic.fill", voice.recording ? Hub.red : Hub.blue)
            .scaleEffect(voice.recording ? 1.15 : 1)
            .animation(.spring, value: voice.recording)
            .onTapGesture { Task { await toggleVoice() } }
            .disabled(busy)
    }

    func toggleVoice() async {
        if voice.recording {
            let text = await voice.stop()
            if !text.isEmpty { send("Hurtignotat: " + text) }
        } else {
            await voice.start()
        }
    }

    func circle(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol).font(.headline).foregroundStyle(.white)
            .frame(width: 38, height: 38).background(color, in: .circle)
    }

    func confirmCard(_ q: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(q).font(.subheadline.weight(.semibold))
            HStack {
                Button("Ja, gjør det") { confirm.answer(true) }.buttonStyle(.glassProminent)
                Button("Nei") { confirm.answer(false) }.buttonStyle(.glass)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(Hub.blue.opacity(0.15)), in: .rect(cornerRadius: 20))
    }

    func bubble(_ m: ClaudeClient.Msg) -> some View {
        let mine = m.role == "user"
        let note = mine && m.content.hasPrefix("Hurtignotat: ")
        return HStack {
            if mine { Spacer(minLength: 40) }
            HStack(alignment: .top, spacing: 6) {
                if note { Image(systemName: "mic.fill").font(.caption) }
                Text(LocalizedStringKey(note ? String(m.content.dropFirst(13)) : m.content))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .foregroundStyle(mine ? .white : .primary)
            .background(mine ? AnyShapeStyle(Hub.blue) : AnyShapeStyle(.white.opacity(0.6)), in: .rect(cornerRadius: 18))
            .textSelection(.enabled)
            if !mine { Spacer(minLength: 40) }
        }
    }

    func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        if raw == input { input = "" }
        typing = false
        error = nil; busy = true; status = nil; streaming = ""
        messages.append(.init(role: "user", content: text))
        let tools = AssistantTools.all.filter { t in
            if t.name == "dropbox_sok" { return DropboxAuth.shared.signedIn }
            if t.name == "spotify_lytting" { return SpotifyAuth.shared.signedIn }
            if t.name.contains("paaminnelse") || ["vaer", "reisetid", "bursdager", "husk", "glem"].contains(t.name) { return true }
            return GoogleAuth.shared.signedIn
        }
        Task {
            do {
                let client = ClaudeClient(model: .opus, effort: "medium",
                                          onText: { t in await MainActor.run { streaming = t; status = nil } })
                let reply = try await client.run(
                    history: Array(messages.suffix(16)), tools: tools,
                    confirm: { q in await confirm.ask(q) },
                    status: { name in await MainActor.run { status = AssistantTools.statusText[name] } })
                messages.append(.init(role: "assistant", content: reply))
            } catch {
                self.error = error.localizedDescription
                messages.removeLast()
                if input.isEmpty && !text.hasPrefix("Hurtignotat: ") { input = text }
            }
            busy = false; status = nil; streaming = ""
            await onDone()
            stored = (try? JSONEncoder().encode(Array(messages.suffix(30)))) ?? Data()
        }
    }
}
