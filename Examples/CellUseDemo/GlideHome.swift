import SwiftUI
import SkydiveLocalization
import SafariServices
import UniformTypeIdentifiers

private struct ApprovalPage: Identifiable {
    let url: URL
    let id = UUID()
}

private struct ApprovalBrowser: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url:url)
    }
    func updateUIViewController(_ controller:SFSafariViewController,context:Context) {}
}

struct GlideHome: View {
    @State private var model = ProbeModel()
    @Binding private var language: SkydiveLanguage
    @State private var account = GlideAccount()
    @State private var live = GlideLive()
    @AppStorage("glide.connectedOnce") private var returning = false
    @State private var reconnect: Task<Void,Never>?
    private var canStart: Bool { returning || model.phoneReady }
    @State private var login: Task<Void,Never>?
    @State private var settings = false
    @State private var setup = false
    @State private var authorize = false
    @State private var page: ApprovalPage?
    @State private var usingCode = false
    @State private var copied = false
    @AppStorage("skydive.shareConsent.v2") private var shareConsent = false
    @State private var share = false
    @State private var problem = ""
    @State private var showReply = false
    @State private var inbox = ReplyInbox.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric private var orbSize = 164.0
    private let ink = Color(red:0.09,green:0.16,blue:0.26)
    private let blue = Color(red:0.14,green:0.35,blue:0.88)
    init(language: Binding<SkydiveLanguage>) {
        self._language = language
    }

    private var title: String {
        if reconnect != nil { return String(localized:"Getting ready…", bundle: language.bundle(in: .main), locale: language.locale) }
        if live.connected {
            if let issue = live.issue { return issue.title }
            if live.paused { return String(localized:"Paused", bundle: language.bundle(in: .main), locale: language.locale) }
            if live.quietInput { return String(localized:"No sound detected", bundle: language.bundle(in: .main), locale: language.locale) }
            if let note = live.note {
                switch note.kind {
                case .reply: return String(localized:"Reply", bundle: language.bundle(in: .main), locale: language.locale)
                case .done: return String(localized:"Done", bundle: language.bundle(in: .main), locale: language.locale)
                case .help: return String(localized:"Needs help", bundle: language.bundle(in: .main), locale: language.locale)
                case .progress: return String(localized:"Working", bundle: language.bundle(in: .main), locale: language.locale)
                }
            }
            return live.audioReady ? String(localized:"Listening", bundle: language.bundle(in: .main), locale: language.locale) : String(localized:"Connecting…", bundle: language.bundle(in: .main), locale: language.locale)
        }
        if live.active { return String(localized:"Connecting…", bundle: language.bundle(in: .main), locale: language.locale) }
        if account.busy { return account.code.isEmpty ? String(localized:"Connecting…", bundle: language.bundle(in: .main), locale: language.locale) : String(localized:"Approve on OpenAI", bundle: language.bundle(in: .main), locale: language.locale) }
        if !account.signedIn { return String(localized:"Talk to your iPhone", bundle: language.bundle(in: .main), locale: language.locale) }
        return canStart ? String(localized:"Ready to dive?", bundle: language.bundle(in: .main), locale: language.locale) : String(localized:"Connect this iPhone", bundle: language.bundle(in: .main), locale: language.locale)
    }
    private var subtitle: String {
        if reconnect != nil { return String(localized:"Keep your iPhone upright while Skydive connects.", bundle: language.bundle(in: .main), locale: language.locale) }
        if let issue = live.issue { return issue.hint }
        if live.active { return live.quietInput || live.paused ? live.message : live.note?.text ?? live.message }
        if account.busy {
            if account.code.isEmpty { return String(localized:"Finish signing in with OpenAI.", bundle: language.bundle(in: .main), locale: language.locale) }
            return copied ? String(localized:"Paste the code on OpenAI’s page and approve. Tap Done to return.", bundle: language.bundle(in: .main), locale: language.locale) : String(localized:"Copy the code and open OpenAI in one tap.", bundle: language.bundle(in: .main), locale: language.locale)
        }
        if !account.signedIn { return String(localized:"Use your voice to navigate apps.", bundle: language.bundle(in: .main), locale: language.locale) }
        return canStart ? String(localized:"Starting a session shares your screen and microphone with OpenAI.", bundle: language.bundle(in: .main), locale: language.locale) : String(localized:"Set up screen sharing and touch control.", bundle: language.bundle(in: .main), locale: language.locale)
    }
    private var actionTitle: String {
        if reconnect != nil { return String(localized:"Cancel", bundle: language.bundle(in: .main), locale: language.locale) }
        if live.active { return String(localized:"Stop session", bundle: language.bundle(in: .main), locale: language.locale) }
        if account.busy { return String(localized:"Cancel sign-in", bundle: language.bundle(in: .main), locale: language.locale) }
        if !account.signedIn { return String(localized:"Connect ChatGPT", bundle: language.bundle(in: .main), locale: language.locale) }
        return canStart ? String(localized:"Start session", bundle: language.bundle(in: .main), locale: language.locale) : String(localized:"Set up phone control", bundle: language.bundle(in: .main), locale: language.locale)
    }

    private func handleShortcut() {
        guard phase == .active, SkydiveLaunch.shared.consume() else { return }
        guard !live.active, reconnect == nil, !account.busy, !setup, !authorize,
              !share, !inbox.presented, page == nil else { return }
        if settings {
            settings = false
            problem = String(localized:"Settings closed. Tap Start session when you’re ready.", bundle: language.bundle(in: .main), locale: language.locale)
            return
        }
        account.restoreIfNeeded()
        beginSharing()
    }

    private func beginSharing() {
        if !account.signedIn { usingCode = false; authorize = true }
        else if !canStart { setup = true }
        else if shareConsent { startSession() }
        else { share = true }
    }

    private func startSession() {
        guard reconnect == nil, !live.active, account.signedIn else { return }
        problem = ""
        let tap = ProcessInfo.processInfo.systemUptime
        reconnect = Task { @MainActor in
            defer { reconnect = nil }
            do {
                guard !Task.isCancelled else { return }
                let meter = Task { await account.usage() }
                do { try await model.restorePhone() }
                catch { meter.cancel(); throw error }
                guard !Task.isCancelled, phase == .active, !model.backgrounded, account.signedIn else {
                    meter.cancel()
                    if !model.closing { await model.stop() }
                    return
                }
                live.start(model,account,meter:meter,tappedAt:tap)
            } catch {
                guard !Task.isCancelled else { return }
                switch error as? GlideReconnectError {
                case .pairing, .choose: setup = true
                case .tunnel: problem = String(localized:"Skydive couldn’t start its local VPN. Check for another active VPN and try again.", bundle: language.bundle(in: .main), locale: language.locale)
                case .network: problem = String(localized:"Check Wi-Fi and Skydive’s Local Network permission, then try again.", bundle: language.bundle(in: .main), locale: language.locale)
                case .portrait: problem = String(localized:"Hold your iPhone upright and tap Start again.", bundle: language.bundle(in: .main), locale: language.locale)
                case .busy: problem = String(localized:"Phone control is busy. Try again in a moment.", bundle: language.bundle(in: .main), locale: language.locale)
                default:
                    switch model.lastFailure {
                    case .needsPairing, .corruptPairingRecord, .peerAuthenticationFailed:
                        problem = String(localized:"Skydive couldn’t verify your pairing. Open Settings, then Phone control to pair again.", bundle: language.bundle(in: .main), locale: language.locale)
                    case .developerModeDisabled: problem = String(localized:"Turn on Developer Mode in Settings under Privacy & Security.", bundle: language.bundle(in: .main), locale: language.locale)
                    case .deviceLocked: problem = String(localized:"Unlock this iPhone and try again.", bundle: language.bundle(in: .main), locale: language.locale)
                    default: problem = String(localized:"Skydive couldn’t reach this iPhone. Check Wi-Fi and tap Start to retry.", bundle: language.bundle(in: .main), locale: language.locale)
                    }
                }
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 690 || textSize >= .xxLarge
            let content = VStack(spacing:0) {
                HStack(spacing:7) { Image("SkydiveMark").resizable().frame(width:23,height:23); Text(String(localized:"Skydive", bundle: language.bundle(in: .main), locale: language.locale)) }.font(.title2.bold()).padding(.top,compact ? 16 : 26)
                    .frame(maxWidth:.infinity)
                    .overlay(alignment:.topLeading) {
                        if account.signedIn {
                            Button { inbox.open() } label: {
                                Image(systemName:"bubble.left.and.text.bubble.right").font(.title3).padding(12)
                            }.accessibilityLabel(String(localized:"Replies", bundle: language.bundle(in: .main), locale: language.locale)).padding(.top,14).disabled(reconnect != nil)
                        }
                    }
                    .overlay(alignment:.topTrailing) {
                        Button { settings = true } label: {
                            Image(systemName:"gearshape").font(.title3).padding(12)
                        }.accessibilityLabel(String(localized:"Settings", bundle: language.bundle(in: .main), locale: language.locale))
                        .padding(.top,14).disabled(live.active || account.busy || reconnect != nil)
                    }
                Spacer(minLength:compact ? 12 : 30)
                let d = min(orbSize,geo.size.width*0.46,geo.size.height*(compact ? 0.15 : 0.25))
                SkydiveBloom(size:d,listening:live.streaming,
                             visible:!setup && !settings && page == nil && !share && !authorize)
                    .scaleEffect(reduceMotion ? 1 : (live.streaming ? 1.055 : (live.active || reconnect != nil ? 0.96 : 1)))
                    .animation(reduceMotion ? nil : .spring(duration:0.45,bounce:0.19),value:live.streaming)
                    .animation(reduceMotion ? nil : .easeInOut(duration:0.22),value:live.active || reconnect != nil)
                Text(title).font(.system(size:30,weight:.bold)).tracking(-0.9).padding(.top,compact ? 16 : 40)
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : .easeInOut(duration:0.2),value:title)
                Text(verbatim:subtitle)
                    .lineLimit(live.note == nil ? nil : 3)
                    .privacySensitive(live.note != nil)
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : .easeInOut(duration:0.2),value:subtitle)
                    .font(.body).lineSpacing(3).foregroundStyle(ink.opacity(0.73))
                    .frame(maxWidth:320).fixedSize(horizontal:false,vertical:true).padding(.top,12)
                if live.note != nil && !live.quietInput {
                    Button(String(localized:"Read full message", bundle: language.bundle(in: .main), locale: language.locale)) {
                        if let saved = inbox.items.first, saved.note == live.note { inbox.open(saved.id) }
                        else { showReply = true }
                    }
                        .font(.subheadline.weight(.medium)).padding(.top,8)
                }
                if !account.code.isEmpty {
                    Text(account.code).font(.title2.monospaced().bold()).privacySensitive().padding(.vertical,14)
                    Button {
                        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier:account.code]],
                            options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(120)])
                        copied = true
                        page = ApprovalPage(url:URL(string:"https://auth.openai.com/codex/device")!)
                    } label: {
                        Label(String(localized:"Copy code & open OpenAI", bundle: language.bundle(in: .main), locale: language.locale),systemImage:"doc.on.doc")
                    }.buttonStyle(.borderedProminent)
                } else if account.busy {
                    ProgressView().padding(.top,16)
                }
                if live.connected {
                    Button {
                        if live.paused { live.resumeFromButton(model) } else { live.pause() }
                    } label: {
                        Label(live.needsUnmute ? String(localized:"Unmute and resume", bundle: language.bundle(in: .main), locale: language.locale) : live.paused ? String(localized:"Resume", bundle: language.bundle(in: .main), locale: language.locale) : String(localized:"Pause", bundle: language.bundle(in: .main), locale: language.locale),systemImage:live.paused ? "play.fill" : "pause.fill")
                            .font(.subheadline.weight(.semibold)).padding(.horizontal,20).frame(minHeight:46)
                            .background(.white.opacity(0.85),in:Capsule())
                    }.buttonStyle(.plain).padding(.top,22)
                }
                if !live.active && !account.busy && reconnect == nil {
                    if !problem.isEmpty { Text(problem).foregroundStyle(.red).padding(.top,16) }
                    else if !live.message.isEmpty && account.signedIn {
                        Text(live.message).font(.subheadline).foregroundStyle(.secondary).padding(.top,14)
                    }
                }
                Spacer(minLength:compact ? 16 : 40)
                Button {
                    if let reconnect { reconnect.cancel() }
                    else if live.active { live.stop() }
                    else if account.busy { login?.cancel() }
                    else { beginSharing() }
                } label: {
                    HStack(spacing:10) {
                        if live.active { Image(systemName:"stop.fill") }
                        else if reconnect == nil && !account.busy && account.signedIn && canStart {
                            Image(systemName:"waveform").font(.title3.weight(.semibold))
                        }
                        Text(actionTitle).font(.headline)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal,20).padding(.vertical,15)
                    .frame(maxWidth:.infinity,minHeight:60)
                    .background {
                        Capsule().fill(LinearGradient(colors:live.active
                            ? [Color(red:0.85,green:0.17,blue:0.23),Color(red:0.72,green:0.08,blue:0.17)]
                            : [Color(red:0.07,green:0.42,blue:0.92),blue,Color(red:0.18,green:0.23,blue:0.78)],
                            startPoint:.topLeading,endPoint:.bottomTrailing))
                            .overlay(Capsule().strokeBorder(.white.opacity(0.24),lineWidth:1))
                            .shadow(color:(live.active ? Color.red : blue).opacity(0.20),radius:14,y:7)
                    }
                    .contentShape(Capsule())
                }.buttonStyle(.plain).frame(maxWidth:380)
                    .animation(reduceMotion ? nil : .easeInOut(duration:0.24),value:live.active)
                if !account.busy && !account.signedIn {
                    Button(String(localized:"Sign in with a code instead", bundle: language.bundle(in: .main), locale: language.locale)) { usingCode = true; authorize = true }
                        .font(.subheadline).padding(.top,16)
                }
                if live.streaming {
                    Label(String(localized:"Sharing screen and microphone with OpenAI", bundle: language.bundle(in: .main), locale: language.locale),systemImage:"dot.radiowaves.left.and.right")
                        .font(.footnote).foregroundStyle(ink.opacity(0.75)).padding(.top,18)
                } else if !live.active && account.signedIn && canStart && reconnect == nil {
                    Text(String(localized:"Pause or stop anytime", bundle: language.bundle(in: .main), locale: language.locale)).font(.footnote).foregroundStyle(ink.opacity(0.67))
                        .padding(.top,18)
                }
                Color.clear.frame(height:compact ? 12 : 30).accessibilityHidden(true)
            }.padding(.horizontal,24)
            if textSize.isAccessibilitySize {
                ScrollView { content.frame(minHeight:geo.size.height) }
                    .scrollBounceBehavior(.basedOnSize)
            } else {
                content.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }
        .multilineTextAlignment(.center).foregroundStyle(ink).tint(blue)
        .background(LinearGradient(colors:[Color(red:0.88,green:0.94,blue:1),Color(red:0.98,green:0.99,blue:1)],startPoint:.top,endPoint:.bottom).ignoresSafeArea())
        .preferredColorScheme(.light)
        .sensoryFeedback(.impact(weight:.light,intensity:0.75),trigger:live.connected) { was, now in !was && now }
        .sensoryFeedback(.impact(weight:.medium,intensity:0.85),trigger:live.connected) { was, now in was && !now }
        .onChange(of:language) { _,_ in
            problem = ""
            live.refreshLanguagePresentation()
            model.refreshLanguagePresentation()
        }
        .onChange(of:live.note) { _, note in if note == nil { showReply = false } }
        .onChange(of:account.signedIn) { _, signedIn in
            if !signedIn { inbox.presented = false; inbox.clear() }
        }
        .sheet(isPresented:$inbox.presented) { ReplyHistory(live:live,inbox:inbox) }
        .sheet(isPresented:$showReply) {
            NavigationStack {
                ScrollView {
                    Text(verbatim:live.note?.text ?? "").privacySensitive()
                        .frame(maxWidth:.infinity,alignment:.leading).padding()
                }.navigationTitle(String(localized:"Skydive", bundle: language.bundle(in: .main), locale: language.locale)).navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button(String(localized:"Done", bundle: language.bundle(in: .main), locale: language.locale)) { showReply = false } }
                    .safeAreaInset(edge:.bottom) {
                        Button(String(localized:"Stop session", bundle: language.bundle(in: .main), locale: language.locale),role:.destructive) { live.stop() }.padding()
                    }
            }.presentationDetents([.medium,.large])
        }
        .sheet(isPresented:$settings) {
            SkydiveSettings(model:model,account:account,diagnostics:live.diagnostics,language:$language)
                .environment(\.locale, language.locale)
                .onDisappear { if !account.signedIn { problem = "" } }
        }
        .sheet(isPresented:$setup) {
            NavigationStack {
                PhoneSetup(model:model)
            }
        }
        .onChange(of:account.browserURL) { _, url in
            page = url.map { ApprovalPage(url:$0) }
        }
        .onChange(of:account.busy) { _, busy in
            if !busy { page = nil }
        }
        .sheet(item:$page,onDismiss:{
            if account.browserURL != nil { login?.cancel() }
        }) { browser in
            ApprovalBrowser(url:browser.url).ignoresSafeArea()
        }
        .alert(String(localized:"Connect ChatGPT?", bundle: language.bundle(in: .main), locale: language.locale),isPresented:$authorize) {
            Button(String(localized:"Continue", bundle: language.bundle(in: .main), locale: language.locale)) {
                problem = ""
                login = Task {
                    copied = false
                    do {
                        if usingCode { try await account.login() }
                        else { try await account.browserLogin() }
                    }
                    catch { if !Task.isCancelled { problem = error.localizedDescription } }
                }
            }
            Button(String(localized:"Cancel", bundle: language.bundle(in: .main), locale: language.locale),role:.cancel) {}
        } message: {
            Text(String(localized:"Sign in on OpenAI’s page. You may see Codex access. This client is unofficial and saves your sign-in in this iPhone’s Keychain until you sign out. Your screen and microphone stay off during sign-in.", bundle: language.bundle(in: .main), locale: language.locale))
        }
        .alert(String(localized:"Share screen and microphone?", bundle: language.bundle(in: .main), locale: language.locale),isPresented:$share) {
            Button(String(localized:"Start listening", bundle: language.bundle(in: .main), locale: language.locale)) { shareConsent = true; startSession() }
            Button(String(localized:"Cancel", bundle: language.bundle(in: .main), locale: language.locale),role:.cancel) {}
        } message: {
            Text(String(localized:"When you tap Start or run the Start Skydive shortcut, your screen and microphone, including visible notifications, will stream to OpenAI. Sharing continues when you return here until you tap Pause or Stop.", bundle: language.bundle(in: .main), locale: language.locale))
        }
        .onChange(of:SkydiveLaunch.shared.pending,initial:true) { _,_ in handleShortcut() }
        .onChange(of:phase) { _, phase in
            if phase == .background { reconnect?.cancel(); live.background(true) }
            if phase == .active { account.restoreIfNeeded(); live.background(false) }
            model.sceneChanged(isBackground:phase == .background, streamingAudio:live.streaming)
            if phase == .active { handleShortcut() }
        }
    }
}

private struct SkydiveSettings: View {
    let model: ProbeModel
    let account: GlideAccount
    let diagnostics: GlideDiagnostics
    @Environment(\.dismiss) private var dismiss
    @Binding var language: SkydiveLanguage
    @AppStorage("skydive.shareConsent.v2") private var consent = false
    @AppStorage("launch.disabled") private var launchDisabled = false
    @AppStorage("launch.alarmRoutine") private var alarmRoutine = false
    @State private var checkingPhone = false
    @State private var screenCheck = ""
    @State private var confirmSignOut = false

    private func runPhoneCheck() async {
        defer { checkingPhone = false }
        screenCheck = String(localized:"Checking screen capture…", bundle: language.bundle(in: .main), locale: language.locale)
        do {
            try await model.restorePhone()
            try Task.checkCancellation()
            screenCheck = String(localized:"Screen capture is working.", bundle: language.bundle(in: .main), locale: language.locale)
        } catch {
            screenCheck = String(localized:"Couldn’t connect. Check Phone control and try again.", bundle: language.bundle(in: .main), locale: language.locale)
        }
        if !model.closing && (model.hasSession || model.connecting) { await model.stop() }
    }
    @State private var logoutError = false
    @State private var destination: Destination?
    private enum Destination: String, Identifiable {
        case phone, usage
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        LanguageSettings(language: $language)
                            .environment(\.locale, language.locale)
                    } label: {
                        LabeledContent {
                            Text(verbatim: LanguageSettings.name(for: language, in: language))
                        } label: {
                            Label(String(localized: "Language", bundle: language.bundle(in: .main), locale: language.locale), systemImage: "globe")
                        }
                    }
                    .disabled(checkingPhone)
                } footer: {
                    Text(String(localized:"System permission prompts and Siri may use your iPhone’s language.", bundle: language.bundle(in: .main), locale: language.locale))
                }
                Section {
                    Button { destination = .phone } label: {
                        Label(String(localized:"Phone control", bundle: language.bundle(in: .main), locale: language.locale),systemImage:"iphone")
                    }
                    NavigationLink {
                        Form {
                            Section(String(localized:"Set up the Action Button", bundle: language.bundle(in: .main), locale: language.locale)) {
                                Text(String(localized:"1. Open iPhone Settings and choose Action Button.", bundle: language.bundle(in: .main), locale: language.locale))
                                Text(String(localized:"2. Swipe to Shortcut, then tap Choose a Shortcut.", bundle: language.bundle(in: .main), locale: language.locale))
                                Text(String(localized:"3. Search for Start Skydive and select it.", bundle: language.bundle(in: .main), locale: language.locale))
                            }
                            Section {
                                Text(String(localized:"Press and hold the Action Button to open Skydive. Unlock your iPhone if asked.", bundle: language.bundle(in: .main), locale: language.locale))
                                Text(String(localized:"Once set up, this starts sharing your screen and microphone with OpenAI. Your sharing confirmation setting still applies.", bundle: language.bundle(in: .main), locale: language.locale))
                            }
                        }.navigationTitle(String(localized:"Action Button", bundle: language.bundle(in: .main), locale: language.locale))
                    } label: {
                        Label(String(localized:"Action Button", bundle: language.bundle(in: .main), locale: language.locale),systemImage:"button.vertical.left.press")
                    }
                    NavigationLink { MicrophoneCheck() } label: {
                        Label(String(localized:"Test microphone", bundle: language.bundle(in: .main), locale: language.locale),systemImage:"mic")
                    }
                    Button { destination = .usage } label: {
                        Label(String(localized:"Usage & history", bundle: language.bundle(in: .main), locale: language.locale),systemImage:"chart.bar")
                    }
                }
                Section {
                    Toggle(String(localized:"Open apps directly", bundle: language.bundle(in: .main), locale: language.locale),isOn:Binding(get:{ !launchDisabled },set:{ launchDisabled = !$0 }))
                    if !launchDisabled { Toggle(String(localized:"Use my alarm shortcut", bundle: language.bundle(in: .main), locale: language.locale),isOn:$alarmRoutine) }
                } footer: {
                    if alarmRoutine && !launchDisabled {
                        Text(String(localized:"Say “Run my alarm shortcut” to run your saved Skydive Alarms shortcut once per session. Only enable this if you trust its actions.", bundle: language.bundle(in: .main), locale: language.locale))
                    } else if !launchDisabled {
                        Text(String(localized:"Clock, Spotify and Maps can open without Search. The optional alarm routine requires a trusted shortcut named Skydive Alarms.", bundle: language.bundle(in: .main), locale: language.locale))
                    }
                }
                ReplyPreferences()
                Section {
                    Button { checkingPhone = true } label: {
                        HStack {
                            Label(String(localized:"Test phone control", bundle: language.bundle(in: .main), locale: language.locale),systemImage:"checkmark.circle")
                            Spacer()
                            if checkingPhone { ProgressView() }
                        }
                    }
                    if !screenCheck.isEmpty {
                        Label(screenCheck,systemImage:"iphone").font(.subheadline)
                    }
                } footer: {
                    Text(String(localized:"Tests screen capture on this iPhone using the local VPN. No ChatGPT session starts.", bundle: language.bundle(in: .main), locale: language.locale))
                }
                if account.signedIn {
                    if consent {
                        Section {
                            Button(String(localized:"Ask before sharing next time", bundle: language.bundle(in: .main), locale: language.locale)) { consent = false }
                        } footer: {
                            Text(String(localized:"Start session shares your screen and microphone with OpenAI until you pause or stop.", bundle: language.bundle(in: .main), locale: language.locale))
                        }
                    }
                    Section {
                        Button(String(localized:"Sign out", bundle: language.bundle(in: .main), locale: language.locale),role:.destructive) { confirmSignOut = true }
                    }
                }
                Section {
                    let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "—"
                    let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "—"
                    LabeledContent(String(localized:"Skydive", bundle: language.bundle(in: .main), locale: language.locale),value:String(localized:"\(version) (build \(build))", bundle: language.bundle(in: .main), locale: language.locale))
                } footer: {
                    Text(String(localized:"An unofficial client for personal use.", bundle: language.bundle(in: .main), locale: language.locale))
                }
            }
            .disabled(checkingPhone)
            .interactiveDismissDisabled(checkingPhone)
            .onChange(of:language) { _,_ in screenCheck = "" }
            .task(id:checkingPhone) { if checkingPhone { await runPhoneCheck() } }
            .navigationTitle(String(localized:"Settings", bundle: language.bundle(in: .main), locale: language.locale))
            .toolbar { Button(String(localized:"Done", bundle: language.bundle(in: .main), locale: language.locale)) { dismiss() }.disabled(checkingPhone) }
            .sheet(item:$destination) { item in
                switch item {
                case .phone: NavigationStack { PhoneSetup(model:model) }
                case .usage: RunDetails(diagnostics:diagnostics,account:account)
                }
            }
            .confirmationDialog(String(localized:"Sign out of Skydive?", bundle: language.bundle(in: .main), locale: language.locale),isPresented:$confirmSignOut,titleVisibility:.visible) {
                Button(String(localized:"Sign out", bundle: language.bundle(in: .main), locale: language.locale),role:.destructive) {
                    do { try account.logout(); consent = false; dismiss() }
                    catch { logoutError = true }
                }
            }
            .alert(String(localized:"Couldn’t sign out", bundle: language.bundle(in: .main), locale: language.locale),isPresented:$logoutError) {
                Button(String(localized:"OK", bundle: language.bundle(in: .main), locale: language.locale),role:.cancel) {}
            } message: { Text(String(localized:"Unlock your iPhone and try again.", bundle: language.bundle(in: .main), locale: language.locale)) }
        }
        .multilineTextAlignment(.leading)
    }
}

private struct LanguageSettings: View {
    @Binding var language: SkydiveLanguage

    static func name(for option: SkydiveLanguage, in selected: SkydiveLanguage) -> String {
        switch option {
        case .system:
            String(localized: "Follow System", bundle: selected.bundle(in: .main), locale: selected.locale)
        case .simplifiedChinese: "简体中文"
        case .english: "English"
        }
    }

    var body: some View {
        Form {
            ForEach(SkydiveLanguage.allCases, id: \.self) { option in
                Button {
                    language = option
                } label: {
                    HStack {
                        Text(verbatim: Self.name(for: option, in: language))
                            .foregroundStyle(.primary)
                        Spacer()
                        if option == language {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(option == language ? .isSelected : [])
            }
        }
        .navigationTitle(String(localized: "Language", bundle: language.bundle(in: .main), locale: language.locale))
    }
}

private struct RunDetails: View {
    let diagnostics: GlideDiagnostics
    let account: GlideAccount
    @State private var usage: AccountUsage?
    @State private var loading = true
    @State private var measuring = true
    @State private var history: [GlideReport] = []
    @State private var selected = 0
    @State private var confirmDelete = false

    private func label(_ index: Int) -> String {
        let stamp = history[index].startedAt?.formatted(.dateTime.year().month(.abbreviated).day().hour().minute().second().locale(.skydive)) ?? String(localized:"Earlier run", bundle: .skydive, locale: .skydive)
        return index == 0 ? String(localized:"Latest · \(stamp)", bundle: .skydive, locale: .skydive) : stamp
    }
    @Environment(\.dismiss) private var dismiss
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List {
                if account.signedIn {
                    Section(String(localized:"Account usage", bundle: .skydive, locale: .skydive)) {
                        if let usage {
                            ForEach(usage.windows.indices,id:\.self) { i in
                                let window = usage.windows[i]
                                VStack(alignment:.leading,spacing:5) {
                                    LabeledContent(window.label,value:String(localized:"\(window.remaining) left", bundle: .skydive, locale: .skydive))
                                    ProgressView(value:100-window.used_percent,total:100)
                                    Text(String(localized:"Resets \(Date(timeIntervalSince1970:Double(window.reset_at)).formatted(.dateTime.year().month(.abbreviated).day().hour().minute().locale(.skydive)))", bundle: .skydive, locale: .skydive))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } else if loading { ProgressView() }
                        else { Text(String(localized:"Account limits unavailable. Pull down to retry.", bundle: .skydive, locale: .skydive)) }
                    }
                }
                if history.indices.contains(selected) {
                    let run = history[selected]
                    Section(String(localized:"Session history", bundle: .skydive, locale: .skydive)) {
                        Picker(String(localized:"Run", bundle: .skydive, locale: .skydive),selection:$selected) {
                            ForEach(history.indices,id:\.self) { i in Text(label(i)).tag(i) }
                        }.pickerStyle(.navigationLink)
                        if let build = run.build { LabeledContent(String(localized:"Build", bundle: .skydive, locale: .skydive),value:build) }
                        LabeledContent(String(localized:"Actions delivered", bundle: .skydive, locale: .skydive),value:String(run.accepted))
                        LabeledContent(String(localized:"Commands declined", bundle: .skydive, locale: .skydive),value:String(run.declined))
                        let helps = run.actions.filter { $0.notice == .help }
                        if let last = helps.last {
                            let resumed = run.actions.contains { $0.atMs > last.atMs && $0.result == .accepted }
                            LabeledContent(String(localized:"Help shown", bundle: .skydive, locale: .skydive),value:String(helps.count))
                            LabeledContent(String(localized:"Input after last Help", bundle: .skydive, locale: .skydive),value:resumed ? String(localized:"Yes", bundle: .skydive, locale: .skydive) : String(localized:"None", bundle: .skydive, locale: .skydive))
                        }
                        if let last = run.performance?.lastInputMs {
                            LabeledContent(String(localized:"Time after last input", bundle: .skydive, locale: .skydive),value:String(format:String(localized:"%.1f s", bundle: .skydive, locale: .skydive),Double(max(0,run.durationMs-last))/1000))
                        }
                        if let timeouts = run.performance?.navigationTimeouts {
                            LabeledContent(String(localized:"Screen update timeouts", bundle: .skydive, locale: .skydive),value:String(timeouts))
                        }
                    }

                    Section {
                        LabeledContent(String(localized:"Time sharing", bundle: .skydive, locale: .skydive),value:String(localized:"\(run.sharingMs/1000) s", bundle: .skydive, locale: .skydive))
                        if let changes = run.usageChange, !changes.isEmpty {
                            ForEach(changes.indices,id:\.self) { i in
                                let change = changes[i]
                                let label = change.seconds == 604800 ? String(localized:"Weekly", bundle: .skydive, locale: .skydive) : String(localized:"\(change.seconds/3600) hour", bundle: .skydive, locale: .skydive)
                                LabeledContent(label,value:change.points == 0 ? String(localized:"No visible change", bundle: .skydive, locale: .skydive) : String(format:String(localized:"%.2f%% used", bundle: .skydive, locale: .skydive),change.points))
                            }
                        } else if measuring && selected == 0 { Text(String(localized:"Checking account change…", bundle: .skydive, locale: .skydive)).foregroundStyle(.secondary) }
                        else { Text(String(localized:"No comparable usage readings yet.", bundle: .skydive, locale: .skydive)).foregroundStyle(.secondary) }
                    } header: { Text(String(localized:"Estimated usage", bundle: .skydive, locale: .skydive)) }
                    footer: { Text(String(localized:"Based on account changes during the run. Other sessions, rounding and delayed updates can affect this estimate.", bundle: .skydive, locale: .skydive)) }

                    if let perf = run.performance {
                        Section {
                            if let span = perf.inputSpanMs {
                                LabeledContent(String(localized:"First to last input", bundle: .skydive, locale: .skydive),value:String(format:String(localized:"%.2f s", bundle: .skydive, locale: .skydive),Double(span)/1000))
                            }
                            if let frames = perf.navigationFrames, frames > 0 {
                                LabeledContent(String(localized:"Screen update after navigation", bundle: .skydive, locale: .skydive),value:String(localized:"\((perf.navigationDelayMs ?? 0)/frames) ms avg", bundle: .skydive, locale: .skydive))
                            }
                            if let packets = perf.audioPackets {
                                LabeledContent(String(localized:"Audio packets sent", bundle: .skydive, locale: .skydive),value:String(packets))
                                LabeledContent(String(localized:"Video packets sent", bundle: .skydive, locale: .skydive),value:String(perf.videoPackets ?? 0))
                                if let signal = perf.signalDetected {
                                    LabeledContent(String(localized:"WebRTC signal", bundle: .skydive, locale: .skydive),value:signal ? String(localized:"Detected", bundle: .skydive, locale: .skydive) : String(localized:"Silent", bundle: .skydive, locale: .skydive))
                                }
                                if let signal = perf.microphoneSignal {
                                    LabeledContent(String(localized:"Microphone signal", bundle: .skydive, locale: .skydive),value:signal ? String(localized:"Detected", bundle: .skydive, locale: .skydive) : String(localized:"Silent", bundle: .skydive, locale: .skydive))
                                }
                                if let count = perf.audioRestarts {
                                    LabeledContent(String(localized:"Microphone retries", bundle: .skydive, locale: .skydive),value:String(count))
                                }
                            }
                            if let taps = perf.tapFrames, taps > 0 {
                                LabeledContent(String(localized:"Screen update after tap", bundle: .skydive, locale: .skydive),value:String(localized:"\((perf.tapDelayMs ?? 0)/taps) ms avg", bundle: .skydive, locale: .skydive))
                            }
                            if let moving = perf.movingFrames {
                                LabeledContent(String(localized:"Moving frames held back", bundle: .skydive, locale: .skydive),value:String(moving))
                            }
                            if let hits = perf.settleLimitHits {
                                LabeledContent(String(localized:"Scroll waits reaching 2 seconds", bundle: .skydive, locale: .skydive),value:String(hits))
                            }
                            LabeledContent(String(localized:"Stale commands blocked", bundle: .skydive, locale: .skydive),value:String(run.actions.filter { $0.result == .oldView }.count))
                            LabeledContent(String(localized:"Command batches", bundle: .skydive, locale: .skydive),value:String(perf.batches))
                            LabeledContent(String(localized:"Waiting for frames", bundle: .skydive, locale: .skydive),value:String(localized:"\(perf.frameWaitMs) ms", bundle: .skydive, locale: .skydive))
                            LabeledContent(String(localized:"Wait commands", bundle: .skydive, locale: .skydive),value:String(format:String(localized:"%.2f s", bundle: .skydive, locale: .skydive),Double(perf.sleepMs)/1000))
                            LabeledContent(String(localized:"Average frame processing", bundle: .skydive, locale: .skydive),value:String(localized:"\(perf.renderMs/max(1,perf.rendered)) ms", bundle: .skydive, locale: .skydive))
                            LabeledContent(String(localized:"Duplicate frames skipped", bundle: .skydive, locale: .skydive),value:String(perf.skipped))
                        } header: { Text(String(localized:"Performance", bundle: .skydive, locale: .skydive)) }
                        footer: { Text(String(localized:"Frame processing includes resizing and duplicate checks. Input timing excludes startup and the final voice reply.", bundle: .skydive, locale: .skydive)) }
                    }
                    Section(String(localized:"Session", bundle: .skydive, locale: .skydive)) {
                        LabeledContent(String(localized:"End reason", bundle: .skydive, locale: .skydive),value:run.end.map { PanelLocalization.display($0.rawValue) } ?? String(localized:"Incomplete report", bundle: .skydive, locale: .skydive))
                        if let code = run.serviceCode {
                            LabeledContent(String(localized:"Service error", bundle: .skydive, locale: .skydive),value:code)
                            if let matched = run.errorReferencesLastReply {
                                LabeledContent(String(localized:"Error references last reply", bundle: .skydive, locale: .skydive),value:matched ? String(localized:"Yes", bundle: .skydive, locale: .skydive) : String(localized:"No", bundle: .skydive, locale: .skydive))
                            }
                            if let ms = run.errorAfterReplyMs {
                                LabeledContent(ms < 0 ? String(localized:"Error before reply", bundle: .skydive, locale: .skydive) : String(localized:"Error after reply", bundle: .skydive, locale: .skydive),value:String(localized:"\(abs(ms)) ms", bundle: .skydive, locale: .skydive))
                            }
                            if let ms = run.errorQueueMs { LabeledContent(String(localized:"Error queued", bundle: .skydive, locale: .skydive),value:String(localized:"\(ms) ms", bundle: .skydive, locale: .skydive)) }
                        }
                        LabeledContent(String(localized:"Duration", bundle: .skydive, locale: .skydive),value:String(localized:"\(run.durationMs/1000) s", bundle: .skydive, locale: .skydive))
                        if let ms = run.phoneSetupMs { LabeledContent(String(localized:"Phone setup time", bundle: .skydive, locale: .skydive),value:String(localized:"\(ms) ms", bundle: .skydive, locale: .skydive)) }
                        if let ms = run.firstSoundMs { LabeledContent(String(localized:"Start to first sound", bundle: .skydive, locale: .skydive),value:String(localized:"\(ms) ms", bundle: .skydive, locale: .skydive)) }
                        if let ms = run.connectionMs { LabeledContent(String(localized:"Live connection", bundle: .skydive, locale: .skydive),value:String(localized:"\(ms) ms", bundle: .skydive, locale: .skydive)) }
                        LabeledContent(String(localized:"Audio interruptions", bundle: .skydive, locale: .skydive),value:String(run.interruptions))
                        LabeledContent(String(localized:"Screen frames per second", bundle: .skydive, locale: .skydive),value:String(format:"%.1f",run.fps))
                        LabeledContent(String(localized:"Average frame age", bundle: .skydive, locale: .skydive),value:String(localized:"\(run.meanFrameAgeMs) ms", bundle: .skydive, locale: .skydive))
                        LabeledContent(String(localized:"Control stalls", bundle: .skydive, locale: .skydive),value:String(run.stalls))
                    }
                    Section(String(localized:"Timeline · newest first", bundle: .skydive, locale: .skydive)) {
                        if run.omitted > 0 { Text(String(localized:"\(run.omitted) earlier events omitted", bundle: .skydive, locale: .skydive)) }
                        ForEach(run.actions.indices.reversed(),id:\.self) { i in
                            let action = run.actions[i]
                            RunEventRow(action:action)
                        }
                    }
                    Section {
                        Button(String(localized:"Delete history", bundle: .skydive, locale: .skydive),role:.destructive) { confirmDelete = true }
                            .confirmationDialog(String(localized:"Delete all local session reports?", bundle: .skydive, locale: .skydive),isPresented:$confirmDelete,titleVisibility:.visible) {
                                Button(String(localized:"Delete all reports", bundle: .skydive, locale: .skydive),role:.destructive) {
                                    do { try diagnostics.delete(); dismiss() } catch { failed = true }
                                }
                            }
                        if failed { Text(String(localized:"Couldn’t delete the report.", bundle: .skydive, locale: .skydive)) }
                    } footer: {
                        Text(String(localized:"The last 20 runs stay on this iPhone. Reports contain timing and action categories, never screenshots, audio, typed text or replies.", bundle: .skydive, locale: .skydive))
                    }
                } else {
                    Text(String(localized:"No report yet. Your next live session will save a report here.", bundle: .skydive, locale: .skydive))
                }
            }
            .navigationTitle(String(localized:"Usage & history", bundle: .skydive, locale: .skydive))
            .task {
                history = diagnostics.history()
                usage = await account.usage()
                loading = false
                await diagnostics.waitForUsage()
                history = diagnostics.history()
                measuring = false
            }
            .refreshable { usage = await account.usage() }
            .toolbar { Button(String(localized:"Done", bundle: .skydive, locale: .skydive)) { dismiss() } }
        }
    }
}

private struct RunEventRow: View {
    let action: GlideReport.Action
    var body: some View {
        VStack(alignment:.leading,spacing:4) {
            HStack {
                Text(PanelLocalization.display(action.notice?.rawValue ?? action.kind.rawValue, capitalized: true))
                    .font(.subheadline.weight(.medium))
                if let scroll = action.scroll { Text(PanelLocalization.display(scroll.rawValue)).font(.caption) }
                Spacer()
                Text(String(format:String(localized:"%.2f s", bundle: .skydive, locale: .skydive),Double(action.atMs)/1000)).monospacedDigit()
            }
            if action.notice == nil {
                Text(String(localized:"\(PanelLocalization.display(action.result.rawValue)) · \(action.durationMs) ms", bundle: .skydive, locale: .skydive))
                if let link = action.link { Text(link.label) }
                if let pickup = action.pickupMs, let service = action.serviceMs {
                    Text(String(localized:"Pickup \(pickup) ms · App service \(service) ms", bundle: .skydive, locale: .skydive))
                }
                if let ms = action.screenMs { Text(String(localized:"Screen updated in \(ms) ms", bundle: .skydive, locale: .skydive)) }
                if action.timedOut == true { Text(String(localized:"Screen update timed out", bundle: .skydive, locale: .skydive)).foregroundStyle(.orange) }
                if let delay = action.queueMs, delay > 0 { Text(String(localized:"Queued for \(delay) ms", bundle: .skydive, locale: .skydive)) }
            }
        }.font(.caption).foregroundStyle(.secondary)
    }
}
