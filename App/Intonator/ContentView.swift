import IntonationCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var session: PracticeSession
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                GeometryReader { proxy in
                    Group {
                        if let score = session.score {
                            ScoreWebView(svgPages: score.svgPages, overlay: overlay)
                        } else if let error = session.errorMessage {
                            ContentUnavailableView("Can't show this piece", systemImage: "music.note",
                                                   description: Text(error))
                        } else {
                            ProgressView()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .onAppear { session.layout(width: proxy.size.width) }
                    .onChange(of: proxy.size.width) { _, width in session.layout(width: width) }
                }
                .background(Color.white)

                Divider()
                FeedbackBar()
            }
            .navigationTitle(session.piece.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .alert("Microphone", isPresented: micAlertBinding) {
                Button("OK", role: .cancel) { session.errorMessage = nil }
            } message: {
                Text(session.errorMessage ?? "")
            }
        }
    }

    private var overlay: ScoreWebView.Overlay {
        ScoreWebView.Overlay(marks: session.marks,
                             names: session.noteNames,
                             current: session.isListening || session.currentIndex > 0 ? session.currentNote?.id : nil)
    }

    /// Only microphone problems show as an alert; score problems show in place of the score.
    private var micAlertBinding: Binding<Bool> {
        Binding(get: { session.score != nil && session.errorMessage != nil },
                set: { if !$0 { session.errorMessage = nil } })
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Picker("Piece", selection: $session.piece) {
                    ForEach(BuiltInPieces.all) { piece in
                        Text(piece.title).tag(piece)
                    }
                }
            } label: {
                Label("Pieces", systemImage: "music.note.list")
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Picker("Instrument", selection: $session.instrument) {
                Text("Violin").tag(Instrument.violin)
                Text("Viola").tag(Instrument.viola)
            }
            .pickerStyle(.segmented)
            .frame(width: 160)

            Button {
                showSettings = true
            } label: {
                Label("Settings", systemImage: "slider.horizontal.3")
            }

            Button {
                session.restart()
            } label: {
                Label("Start over", systemImage: "arrow.counterclockwise")
            }
            .disabled(session.marks.isEmpty && session.currentIndex == 0)

            Button {
                session.toggleListening()
            } label: {
                Label(session.isListening ? "Stop" : "Listen",
                      systemImage: session.isListening ? "stop.fill" : "mic.fill")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.borderedProminent)
            .tint(session.isListening ? .red : .accentColor)
            .disabled(session.score == nil)
        }
    }
}

/// Bottom bar: live tuner for the current note, feedback on the last note, legend.
struct FeedbackBar: View {
    @EnvironmentObject private var session: PracticeSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 16) {
                if let target = session.currentNote, session.isListening {
                    Text(session.name(of: target.pitch))
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                        .frame(minWidth: 70)
                    TunerMeter(cents: session.liveCents)
                        .frame(height: 34)
                } else if let summary = session.summary {
                    Label(summary, systemImage: "checkmark.seal")
                        .font(.title3)
                } else {
                    Text(session.isListening ? "Listening…" : "Tap Listen, then play the highlighted note.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            HStack {
                Text(session.feedback ?? " ")
                    .font(.body)
                    .lineLimit(2)
                Spacer()
                Legend()
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }
}

/// Horizontal cents meter, -50 ... +50, with the in-tune band shaded.
struct TunerMeter: View {
    var cents: Double?

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let x: (Double) -> CGFloat = { c in CGFloat((max(-50, min(50, c)) + 50) / 100) * w }
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.15))
                Rectangle()
                    .fill(Color.green.opacity(0.25))
                    .frame(width: x(10) - x(-10))
                    .offset(x: x(-10))
                Rectangle()
                    .fill(Color.primary.opacity(0.5))
                    .frame(width: 1.5)
                    .offset(x: x(0) - 0.75)
                if let c = cents {
                    Circle()
                        .fill(abs(c) <= 10 ? Color.green : (abs(c) <= 25 ? Color.orange : Color.red))
                        .frame(width: proxy.size.height * 0.8, height: proxy.size.height * 0.8)
                        .offset(x: x(c) - proxy.size.height * 0.4)
                        .animation(.easeOut(duration: 0.08), value: c)
                }
            }
            .overlay(alignment: .leading) { Text("♭").font(.caption).foregroundStyle(.secondary).padding(.leading, 6) }
            .overlay(alignment: .trailing) { Text("♯").font(.caption).foregroundStyle(.secondary).padding(.trailing, 6) }
        }
    }
}

struct Legend: View {
    var body: some View {
        HStack(spacing: 12) {
            item(Color(red: 0.11, green: 0.62, blue: 0.46), "in tune")
            item(Color(red: 0.73, green: 0.46, blue: 0.09), "a bit off")
            item(Color(red: 0.85, green: 0.35, blue: 0.19), "a lot off")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func item(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(text)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var session: PracticeSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Reference A", selection: $session.referenceA) {
                        ForEach([438.0, 440, 441, 442, 443], id: \.self) { a in
                            Text("\(Int(a)) Hz").tag(a)
                        }
                    }
                } footer: {
                    Text("Use the A your teacher tunes to. Most use 440 Hz; some orchestras use 442.")
                }
                Section("Note names") {
                    Picker("Show names", selection: $session.nameDisplay) {
                        ForEach(PracticeSession.NameDisplay.allCases) { d in
                            Text(d.label).tag(d)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
