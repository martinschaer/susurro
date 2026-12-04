import AppKit
import FluidAudio
import SwiftUI

@main
struct SusurroApp: App {
    @State private var engine = Engine()
    @State private var docs = ContextDocs()     // app lifetime, not window lifetime
    @State private var agent = Agent()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        MenuBarExtra {
            Toggle("Listening", isOn: Binding(
                get: { engine.enabled },
                set: { engine.setEnabled($0) }
            ))
            .keyboardShortcut("l")

            if engine.loading {
                Text("Loading model…").foregroundStyle(.secondary)
            }
            if !engine.modelsReady {
                Divider()
                if let status = engine.downloading {
                    Text(status).foregroundStyle(.secondary)
                } else {
                    Button("Download models (2.8 GB)…") { engine.downloadModels() }
                }
            }
            if let problem = engine.problem {
                Divider()
                Text(problem).foregroundStyle(.secondary)
            }

            Divider()
            Button("Live transcript…") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "live")
            }
            Button("Open transcripts…") {
                NSWorkspace.shared.activateFileViewerSelecting([Transcriber.defaultDir])
            }
            Button("Meetings…") {
                NSApp.activate(ignoringOtherApps: true)   // an LSUIElement app is never frontmost
                openWindow(id: "meetings")
            }

            Divider()
            Button("Quit Susurro") {
                engine.setEnabled(false)
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        } label: {
            Image(systemName: engine.listening ? "waveform" : "waveform.slash")
        }

        Window("Meetings", id: "meetings") { TranscriptsView() }
            .defaultSize(width: 640, height: 640)

        Window("Live transcript", id: "live") {
            LiveView(engine: engine, live: engine.live, docs: docs, agent: agent)
        }
    }
}

/// Which voice, in which meeting. The pair is the key everything below is addressed by:
/// naming `user-3` is naming them *here*, and the same id in another transcript is very
/// possibly somebody else.
private struct VoiceKey: Hashable {
    let transcript: URL, voice: String
}

/// A meeting's whole transcript, as opposed to a `URL`, which is the meeting's own page.
private struct TranscriptKey: Hashable {
    let transcript: URL
}

/// Every transcript, and who the voices in each one turned out to be.
///
/// One reference type, read by all three views, is what keeps a rename visible. Handing a
/// detail view a value copy plus a refresh callback left it holding pre-rename state: the
/// roster kept saying `unnamed` and the field re-seeded itself blank off the stale copy.
/// Views carry a key — a URL, or a `VoiceKey` — and look the value up.
@Observable
final class Transcripts {
    private(set) var meetings: [TranscriptSnippets.Meeting] = []

    /// Transcripts accumulate while the window is closed, so this runs on every appearance.
    func reload() {
        TranscriptNames.adoptSidecars(in: Transcriber.defaultDir)   // one release's worth
        meetings = TranscriptSnippets.meetings()
    }

    func meeting(_ url: URL) -> TranscriptSnippets.Meeting? { meetings.first { $0.url == url } }

    func voice(_ label: String, in transcript: URL) -> TranscriptSnippets.Voice? {
        meeting(transcript)?.voices.first { $0.label == label }
    }

    func name(_ voice: String, in transcript: URL) -> String? {
        self.voice(voice, in: transcript)?.name
    }

    /// How a line's `speaker` should read on screen: the name if this meeting has one, the
    /// raw `user-N` otherwise.
    func display(_ voice: String, in transcript: URL) -> String {
        name(voice, in: transcript) ?? voice
    }

    func suggestions(for voice: String, in transcript: URL) -> [TranscriptSnippets.Suggestion] {
        TranscriptSnippets.suggestions(for: voice, excluding: transcript, in: meetings)
    }

    /// Writes the names onto the transcript's own lines — a whole-file rewrite, which is
    /// why the view calls this on commit and not on every keystroke.
    func rename(_ voices: [String: String], in transcript: URL) {
        guard !voices.isEmpty else { return }
        TranscriptNames.apply(voices, to: transcript)
        // Re-read the one file that changed, so the roster and the suggestions follow.
        guard let i = meetings.firstIndex(where: { $0.url == transcript }),
              let fresh = TranscriptSnippets.meetings(dir: transcript.deletingLastPathComponent())
                  .first(where: { $0.url.lastPathComponent == transcript.lastPathComponent })
        else { return }
        meetings[i] = fresh
    }

    /// Title and attendees: a small sidecar write, so no re-read of the transcript.
    func save(_ details: MeetingDetails, in transcript: URL) {
        guard let i = meetings.firstIndex(where: { $0.url == transcript }),
              meetings[i].details != details else { return }
        details.save(for: transcript)
        meetings[i].details = details
    }
}

/// The roster: one row per meeting. Naming starts here rather than at a voice because the
/// meeting is what makes a `user-N` answerable — you remember who was in Tuesday's call.
struct TranscriptsView: View {
    @State private var transcripts = Transcripts()

    /// Driven explicitly rather than by `NavigationLink`s all the way down. A link inside a
    /// `List` row hands the *whole row* to navigation, which ate every click meant for the
    /// name field and the suggestions menu sitting in it.
    @State private var path = NavigationPath()

    /// nil = every meeting.
    @State private var tagFilter: String?

    private var allTags: [String] {
        Set(transcripts.meetings.flatMap { $0.details.tags ?? [] }).sorted()
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if transcripts.meetings.isEmpty {
                    Text("No transcripts yet. Switch Listening on, and a file appears "
                         + "the first time somebody speaks.")
                        .foregroundStyle(.secondary)
                }
                ForEach(transcripts.meetings.filter {
                    tagFilter == nil || ($0.details.tags ?? []).contains(tagFilter!)
                }) { m in
                    NavigationLink(value: m.url) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text(m.title)
                                if FileManager.default.fileExists(atPath: Summarizer.file(for: m.url).path) {
                                    Image(systemName: "text.document").foregroundStyle(.secondary)
                                        .help("Summarised")
                                }
                            }
                            Text(subtitle(m)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu { Button("Copy path") { copyPath(m.url) } }
                }
            }
            .safeAreaInset(edge: .top) {
                if !allTags.isEmpty {
                    HStack {
                        Picker("Tag", selection: $tagFilter) {
                            Text("All tags").tag(String?.none)
                            ForEach(allTags, id: \.self) { Text($0).tag(String?.some($0)) }
                        }
                        .labelsHidden().fixedSize()
                        Spacer()
                    }
                    .padding(.horizontal).padding(.vertical, 6)
                }
            }
            .navigationDestination(for: URL.self) {
                MeetingView(transcript: $0, transcripts: transcripts, path: $path)
            }
            .navigationDestination(for: VoiceKey.self) {
                VoiceView(key: $0, transcripts: transcripts)
            }
            .navigationDestination(for: TranscriptKey.self) {
                TranscriptReadView(key: $0, transcripts: transcripts)
            }
        }
        .frame(minWidth: 460, minHeight: 500)
        .onAppear(perform: transcripts.reload)
        // Already open behind another window when a meeting ends: onAppear will not fire.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            transcripts.reload()
        }
    }

    /// Unnamed first, because that is the reason to open the row.
    private func subtitle(_ m: TranscriptSnippets.Meeting) -> String {
        let unnamed = m.voices.filter { transcripts.name($0.label, in: m.url) == nil }.count
        let voices = "\(m.voices.count) voice\(m.voices.count == 1 ? "" : "s")"
        let stamp = (m.details.title == nil ? "" : "\(m.stamp) · ")
            + (m.details.tags ?? []).map { $0 }.joined(separator: " ")
            + ((m.details.tags ?? []).isEmpty ? "" : " · ")
        return stamp + (unnamed == 0 ? "\(voices) · \(m.lines) lines"
                                     : "\(unnamed) unnamed of \(voices) · \(m.lines) lines")
    }
}

private func copyPath(_ url: URL) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(url.path, forType: .string)
}

/// One meeting: name every voice in it. The name lands in this transcript's sidecar and
/// nowhere else — the same `user-N` next week starts unnamed again, with whatever you
/// typed here offered as a suggestion.
private struct MeetingView: View {
    let transcript: URL
    let transcripts: Transcripts
    @Binding var path: NavigationPath

    /// What is being typed *right now*, by voice. Only that: the stored name is read
    /// straight off `transcripts`, and this holds nothing until a key is pressed.
    ///
    /// Seeding it on appear instead is what made every field render empty. `.onAppear`
    /// runs after the first layout, and the rows of a `List` did not pick the values up —
    /// they arrived on the next keystroke, which is the one redraw nobody had to wait for.
    /// Nothing in this view mutates state after a render any more.
    @State private var typed: [String: String] = [:]

    /// Voices edited since the last write. Saving a name rewrites the whole transcript, so
    /// it happens on Enter, on picking a suggestion, and on leaving — never per keystroke.
    @State private var dirty: Set<String> = []

    /// Title and attendees being typed, same rule as `typed`: nil until a key is pressed.
    @State private var typedTitle: String?
    @State private var typedAttendees: String?
    @State private var typedTags: String?
    @State private var summarizer = Summarizer()

    private var voices: [TranscriptSnippets.Voice] { transcripts.meeting(transcript)?.voices ?? [] }
    private var details: MeetingDetails { transcripts.meeting(transcript)?.details ?? MeetingDetails() }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading) {
                GridRow {
                    Text("Title").foregroundStyle(.secondary)
                    TextField("Title", text: Binding(
                        get: { typedTitle ?? details.title ?? "" },
                        set: { typedTitle = $0 }),
                        prompt: Text(transcripts.meeting(transcript)?.stamp ?? ""))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(commit)
                }
                GridRow {
                    Text("Attendees").foregroundStyle(.secondary)
                    TextField("Attendees", text: Binding(
                        get: { typedAttendees ?? details.attendees.joined(separator: ", ") },
                        set: { typedAttendees = $0 }),
                        prompt: Text("Comma-separated"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(commit)
                }
                GridRow {
                    Text("Tags").foregroundStyle(.secondary)
                    TextField("Tags", text: Binding(
                        get: { typedTags ?? (details.tags ?? []).joined(separator: ", ") },
                        set: { typedTags = $0 }),
                        prompt: Text("Comma-separated, e.g. a customer"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(commit)
                }
            }
            HStack {
                Text("Voices").font(.headline)
                Spacer()
                Button("Copy path", systemImage: "doc.on.doc") { copyPath(transcript) }
                Button("Read transcript", systemImage: "text.alignleft") {
                    path.append(TranscriptKey(transcript: transcript))
                }
                Menu {
                    if summarizer.text != nil {
                        Button("Show last summary") { summarizer.showing = true }
                        Divider()
                    }
                    ForEach([Summarizer.Engine.claude, .local], id: \.self) { e in
                        Button(e.rawValue) {
                            summarizer.run(e, transcript: transcript,
                                           title: transcripts.meeting(transcript)?.title ?? "",
                                           attendees: details.attendees)
                        }
                    }
                } label: {
                    Label(summarizer.running.map { "Summarising (\($0.rawValue))…" } ?? "Summarise",
                          systemImage: "sparkles")
                }
                .menuStyle(.button)
                .fixedSize()
                .disabled(summarizer.running != nil)
            }
            if voices.isEmpty {
                Text("Only your own voice in this one — `me` needs no naming.")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                List(voices) { row($0) }
                Text("Saved when you press Return or leave. Clearing a name removes it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .navigationTitle(transcripts.meeting(transcript)?.title ?? "Meeting")
        // Catches the edit that is typed and then navigated away from, which is how a name
        // got silently dropped before there was anywhere to drop it from.
        .onDisappear(perform: commit)
        .onAppear { summarizer.load(transcript) }
        .sheet(isPresented: $summarizer.showing) {
            VStack(alignment: .leading, spacing: 10) {
                if let e = summarizer.error {
                    Text(e).foregroundStyle(.red).textSelection(.enabled)
                } else {
                    ScrollView {
                        Text((try? AttributedString(
                            markdown: summarizer.text ?? "",
                            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                             ?? AttributedString(summarizer.text ?? ""))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                HStack {
                    if summarizer.error == nil {
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(summarizer.text ?? "", forType: .string)
                        }
                    }
                    Spacer()
                    Button("Close") { summarizer.showing = false }.keyboardShortcut(.cancelAction)
                }
            }
            .padding()
            .frame(minWidth: 480, minHeight: 360)
        }
    }

    private func row(_ v: TranscriptSnippets.Voice) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(v.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 54, alignment: .trailing)
                TextField(v.label, text: binding(v.label), prompt: Text("unnamed"))
                    .textFieldStyle(.roundedBorder)   // or it reads as a label, not a field
                    .onSubmit(commit)
                suggestions(v.label)
                // The way down, as its own button: everything this voice said here, with
                // the turn either side.
                Button {
                    path.append(VoiceKey(transcript: transcript, voice: v.label))
                } label: {
                    Image(systemName: "chevron.right").font(.caption)
                }
                .buttonStyle(.borderless)
                .help("What this voice said")
            }
            // The sample is the identification: the longest thing it said, because the
            // first thing is usually "yeah".
            HStack(alignment: .top, spacing: 6) {
                Text("\(v.lines)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 54, alignment: .trailing)
                Text(v.sample).lineLimit(2).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
    }

    /// Names this voice went by in other meetings. Empty for a voice nobody has ever named,
    /// which is every voice until the first time somebody does — hence the disabled menu
    /// rather than a missing control that moves the layout around.
    private func suggestions(_ voice: String) -> some View {
        Menu {
            // Tallied here rather than cached in `@State`: the scan is a handful of
            // forty-byte files, and state filled in after a render is the bug above.
            let options = transcripts.suggestions(for: voice, in: transcript)
            if options.isEmpty {
                Text("No other meeting has named this voice")
            }
            ForEach(options) { s in
                Button("\(s.name) (\(s.count))") { set(voice, to: s.name); commit() }
            }
        } label: {
            Image(systemName: "person.crop.circle.badge.questionmark")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Named elsewhere — pick one")
    }

    private func set(_ voice: String, to name: String) {
        typed[voice] = name
        dirty.insert(voice)
    }

    /// Write every edited voice at once. Blank clears; see `TranscriptNames`.
    private func commit() {
        transcripts.rename(dirty.reduce(into: [:]) { $0[$1] = typed[$1] ?? "" },
                           in: transcript)
        dirty = []

        var d = details
        if let t = typedTitle?.trimmingCharacters(in: .whitespacesAndNewlines) {
            d.title = t.isEmpty ? nil : t     // blank goes back to the stamp
        }
        if let a = typedAttendees {
            d.attendees = a.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        if let t = typedTags {
            d.tags = t.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        transcripts.save(d, in: transcript)
        typedTitle = nil
        typedAttendees = nil
        typedTags = nil
    }

    /// Falls back to the stored name, so the very first render already shows it. The
    /// buffer wins once there is one, or a half-typed "Ana " would lose its space to the
    /// trim on the way to disk.
    private func binding(_ voice: String) -> Binding<String> {
        Binding(get: { typed[voice] ?? transcripts.name(voice, in: transcript) ?? "" },
                set: { set(voice, to: $0) })
    }
}

/// A whole meeting, line by line: time, who, what.
///
/// Who is each line's own `name`, not the voice's: a "just this line" pick from the live
/// window is written onto that line only, and resolving by voice would hide it.
private struct TranscriptReadView: View {
    let key: TranscriptKey
    let transcripts: Transcripts

    @State private var lines: [TranscriptLine] = []

    var body: some View {
        // By index: the same sentence can honestly turn up twice in one meeting.
        List(lines.indices, id: \.self) { i in
            let l = lines[i]
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(l.ts.dropFirst(11).prefix(8))      // "…T14:32:07+02:00" → "14:32:07"
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text(l.name ?? l.speaker)
                    .font(.caption)
                    .foregroundStyle(l.name != nil || l.speaker == "me" ? Color.accentColor : .secondary)
                    .lineLimit(1)
                    .frame(width: 90, alignment: .leading)
                Text(l.text).textSelection(.enabled)
                Spacer(minLength: 0)
            }
        }
        .overlay {
            if lines.isEmpty { Text("Nothing in this transcript.").foregroundStyle(.secondary) }
        }
        .navigationTitle(transcripts.meeting(key.transcript)?.title ?? "Transcript")
        // Decodable lines only: a torn tail is not a line anybody can read.
        .onAppear { lines = TranscriptSnippets.decode(key.transcript).compactMap { $0 } }
    }
}

/// One voice in one meeting, in full and in order. Read as a conversation it identifies a
/// speaker far better than the line alone: `me` either side means this voice was answering
/// you, which places them faster than anything they said by themselves.
private struct VoiceView: View {
    let key: VoiceKey
    let transcripts: Transcripts

    @State private var snippets: [TranscriptSnippets.Snippet] = []
    @State private var expanded: Set<Int> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if snippets.isEmpty {
                Text("No lines for this voice.").foregroundStyle(.secondary)
                Spacer()
            } else {
                // By index: a snippet is a line of text, and the same sentence can honestly
                // turn up twice in one meeting.
                List(snippets.indices, id: \.self) { i in
                    // A Button, not an onTapGesture, so a row stays keyboard-reachable.
                    Button { toggle(i) } label: { row(i) }
                        .buttonStyle(.plain)
                }
            }
        }
        .padding()
        .navigationTitle(transcripts.display(key.voice, in: key.transcript))
        .onAppear { snippets = TranscriptSnippets.lines(for: key.voice, in: key.transcript) }
    }

    /// One line, collapsed to three lines of text; expanded, the turn either side of it as
    /// well — chronological, so the exchange reads top to bottom.
    private func row(_ i: Int) -> some View {
        let s = snippets[i]
        let open = expanded.contains(i)
        return VStack(alignment: .leading, spacing: 3) {
            if open, let before = s.before { turn(before) }

            HStack(alignment: .top, spacing: 6) {
                if open {
                    speakerTag(s.line.speaker)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: tagWidth, alignment: .trailing)
                }
                Text(s.line.text)
                    .lineLimit(open ? nil : 3)   // expanded shows the complete message
                Spacer(minLength: 0)
            }

            if open, let after = s.after { turn(after) }

            Text(s.ts.prefix(16).replacingOccurrences(of: "T", with: " "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, tagWidth + 6)
        }
        .contentShape(Rectangle())   // the gaps are part of the click target
    }

    /// A neighbouring turn: whose it was is the whole point.
    private func turn(_ t: TranscriptSnippets.Turn) -> some View {
        HStack(alignment: .top, spacing: 6) {
            speakerTag(t.speaker)
            Text(t.text)
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    /// Fixed width, trailing-aligned, so the three turns line up as a column. Resolved
    /// through this meeting's sidecar: a neighbour you have named reads `Ana`, not `user-7`.
    private func speakerTag(_ who: String) -> some View {
        Text(transcripts.display(who, in: key.transcript))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(width: tagWidth, alignment: .trailing)
    }

    private var tagWidth: CGFloat { 54 }

    private func toggle(_ i: Int) {
        if expanded.contains(i) { expanded.remove(i) } else { expanded.insert(i) }
    }
}

/// Owns the model and both capture graphs. Enabling loads, disabling frees.
///
/// Deliberately not persisted across launches: an always-on recorder that resumes
/// silently on login is worse than one you have to switch on.
@Observable
final class Engine {
    private(set) var enabled = false          // intent — flips as soon as you click
    private(set) var loading = false          // model is being loaded off the main thread
    private(set) var problem: String?
    private(set) var downloading: String?     // last line out of models.sh, nil when idle

    /// Stored rather than computed: `@Observable` only tracks stored properties, and the
    /// menu has to lose its Download item the moment the download finishes.
    private(set) var modelsReady = Engine.checkModels()

    static let modelsDir = URL(fileURLWithPath: NSHomeDirectory() + "/.susurro/models")

    static func checkModels() -> Bool {
        FileManager.default.fileExists(
            atPath: modelsDir.appendingPathComponent(Config.load().model).path)
    }

    /// Actually capturing, as opposed to merely switched on and still loading.
    var listening: Bool { enabled && !loading }

    /// What the live window shows. Outlives any one `Transcriber`: toggling Listening off
    /// and on mid-call keeps the lines, the selection and the pause state.
    let live = LiveTranscript()

    private var transcriber: Transcriber?
    private var segmenters: [Segmenter] = []
    private var mic: MicCapture?
    private var system: SystemCapture?
    private var generation = 0                // invalidates an in-flight load on toggle-off
    private var download: Process?            // held so it outlives this call

    func setEnabled(_ on: Bool) { on ? start() : stop() }

    /// Pause or resume the live window. Capture never stops — the file keeps every word —
    /// but both streams are cut right here, so the press is a segment boundary too.
    func togglePause() {
        let e = live.toggle()
        segmenters.forEach { $0.cut(to: e) }
        syncPreviews()
    }

    /// Whether the live window is on screen. Previews cost a whisper pass every two
    /// seconds of speech, so they run only while it is — and not while paused.
    func setWatching(_ on: Bool) {
        watching = on
        syncPreviews()
    }

    private var watching = false

    /// End the meeting now and start the next one on the next line. The window clears only
    /// once the old file is published, so lines already queued for it arrive first and are
    /// cleared with it rather than spilling into the new one. Speech still being spoken at
    /// the press goes to the new file.
    func newTranscript() {
        guard let t = transcriber else { live.clear(); return }
        let files = Set(live.lines.compactMap(\.file))
        t.rotate { [live, self] in
            DispatchQueue.main.async { self.saveTitle(files); live.clear() }
        }
    }

    /// Typed on the start screen; goes on every file the meeting spans, once published.
    var title = ""

    /// Stop listening, which publishes the file, then title it and empty the window.
    func endMeeting() {
        let files = Set(live.lines.compactMap(\.file))
        setEnabled(false)
        saveTitle(files)
        live.clear()
        title = ""
    }

    private func saveTitle(_ files: Set<URL>) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        for f in files {
            let published = Transcriber.defaultDir.appendingPathComponent(f.lastPathComponent)
            var d = MeetingDetails.load(for: published)
            d.title = t
            d.save(for: published)
        }
    }

    /// Send the window's name picks for `file` wherever they belong now: to the transcriber
    /// while it may still hold the file, or straight onto the published copy once Listening
    /// is off — `close` published everything it had.
    func syncNames(_ file: URL) {
        let picks = live.picks(in: file)
        if let t = transcriber {
            t.setNames(picks, for: file)
        } else {
            TranscriptNames.vote(picks, in: Transcriber.defaultDir
                .appendingPathComponent(file.lastPathComponent))
        }
    }

    private func syncPreviews() {
        transcriber?.setPreviews(watching && !live.paused)
    }

    /// Runs the `models.sh` bundled in Resources — the same script `setup.sh` calls, so
    /// there is one fetch path and not two. It is idempotent and resumable, so a failed
    /// run is fixed by clicking again.
    ///
    /// The script's stdout is one short line per file and goes straight in the menu;
    /// curl's progress bar is on stderr and goes to a log, because \r-redrawing a
    /// progress bar into a menu item is not a thing.
    func downloadModels() {
        guard download == nil,
              let script = Bundle.main.path(forResource: "models", ofType: "sh")
        else { return }

        downloading = "starting…"
        let log = URL(fileURLWithPath: NSHomeDirectory() + "/.susurro/models-download.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [script]
        p.standardError = try? FileHandle(forWritingTo: log)

        let out = Pipe()
        p.standardOutput = out
        out.fileHandleForReading.readabilityHandler = { h in
            guard let text = String(data: h.availableData, encoding: .utf8),
                  let line = text.split(separator: "\n").last(where: { !$0.isEmpty })
            else { return }
            DispatchQueue.main.async { self.downloading = String(line) }
        }

        p.terminationHandler = { proc in
            out.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                self.download = nil
                self.modelsReady = Engine.checkModels()
                // Exit status alone is not enough: the script can succeed while the
                // configured model is one it does not fetch.
                self.downloading = self.modelsReady && proc.terminationStatus == 0
                    ? nil : "download failed — see ~/.susurro/models-download.log"
            }
        }

        do {
            try p.run()
            download = p
        } catch {
            downloading = "could not start: \(error.localizedDescription)"
        }
    }

    private func start() {
        guard !enabled else { return }
        problem = nil

        let cfg = Config.load()
        let models = Self.modelsDir
        let model = models.appendingPathComponent(cfg.model)
        guard FileManager.default.fileExists(atPath: model.path) else {
            problem = "Missing model: \(cfg.model) — use Download models"
            return
        }
        let vad = models.appendingPathComponent("ggml-silero-v5.1.2.bin")
        let vadURL = FileManager.default.fileExists(atPath: vad.path) ? vad : nil

        enabled = true
        loading = true
        generation += 1
        let gen = generation

        // Off the main thread: the first ever load compiles the Core ML encoder for the
        // ANE, measured at ~36 s here. macOS caches the result, so later loads are <1 s —
        // but that first one would freeze the menu bar solid.
        DispatchQueue.global(qos: .userInitiated).async {
            // Missing speaker models must not cost you the transcript: without them every
            // system line is simply labelled "unknown".
            let voices = VoicePrints(models: models)
            let t = Transcriber(model: model, vad: vadURL, voices: voices,
                                gapSec: cfg.sessionGapMin * 60,
                                clusterThreshold: cfg.clusterThreshold,
                                minSpeakerSec: cfg.minSpeakerSec)
            DispatchQueue.main.async {
                guard gen == self.generation, self.enabled else {
                    t?.close()                // toggled off mid-load; discard it
                    return
                }
                guard let t else {
                    self.problem = "Could not load \(cfg.model)"
                    self.enabled = false
                    self.loading = false
                    return
                }
                self.transcriber = t
                t.onLine = { [live = self.live] written, epoch in
                    DispatchQueue.main.async { live.receive(written, epoch: epoch) }
                }
                t.onPreview = { [live = self.live] source, text, epoch in
                    DispatchQueue.main.async { live.preview(text, source: source, epoch: epoch) }
                }
                self.syncPreviews()

                // Two segmenters, one per source: that split is the speaker attribution.
                let ms = Segmenter(config: cfg) { [weak t] s, e in
                    t?.submit(s, source: "mic", epoch: e)
                }
                let ss = Segmenter(config: cfg) { [weak t] s, e in
                    t?.submit(s, source: "system", epoch: e)
                }
                ms.onPreview = { [weak t] s, e in t?.preview(s, source: "mic", epoch: e) }
                ss.onPreview = { [weak t] s, e in t?.preview(s, source: "system", epoch: e) }
                self.segmenters = [ms, ss]
                self.segmenters.forEach { $0.cut(to: self.live.epoch) }   // paused stays paused
                let m = MicCapture(seg: ms)
                let s = SystemCapture(seg: ss)

                // One source failing must not take the other down.
                var failures: [String] = []
                if voices == nil { failures.append("speaker models missing — use Download models") }
                do { try m.start() } catch {
                    failures.append("mic: \(error.localizedDescription)")
                }
                do { try s.start() } catch {
                    failures.append("system: \(error.localizedDescription)")
                }

                self.mic = m
                self.system = s
                self.loading = false
                if !failures.isEmpty { self.problem = failures.joined(separator: " · ") }
            }
        }
    }

    private func stop() {
        guard enabled else { return }
        generation += 1               // any in-flight load will now discard itself
        mic?.stop()
        system?.stop()
        mic = nil
        system = nil
        segmenters = []
        transcriber?.close()          // drains in-flight segments before freeing
        transcriber = nil
        enabled = false
        loading = false
    }
}
