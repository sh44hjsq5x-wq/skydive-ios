import DeviceHubMedia
import SwiftUI
import DeviceHubClient
import DeviceHubCore
import NetworkExtension
import Network
import UIKit
import UserNotifications

struct PhoneSetup: View {
    @Bindable var model: ProbeModel
    var continueToNotifications: (() -> Void)? = nil
    @State private var offerNotifications = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("glide.connectedOnce") private var returning = false
    @State private var journey = SetupJourney(emit: SkyPhoneAnalytics.setup)
    @Environment(\.scenePhase) private var phase
    @State private var stage: Stage = .welcome
    @State private var work: Task<Void,Never>?
    @State private var missingImage: DeviceSummary?
    @State private var preparingImage = false
    @State private var showingFeedback = false
    @State private var connectionSource: SetupJourney.ConnectionSource?
    @State private var phoneCheck: PhoneCheck?
    @State private var preparationStep: PreparationStep?
    @State private var issue = ""
    @State private var openSettings = false
    @State private var retryPair = false
    private enum DiscoveryStatus {
        case checking, visibleLocally, unavailable, notVisible, denied, stopped

        var message: String {
            switch self {
            case .checking: "Checking the local network…"
            case .visibleLocally: "SkyPhone is visible on the local network. Check Developer Mode in Settings."
            case .unavailable: "SkyPhone couldn’t start discovery. Check Wi-Fi and Local Network access before retrying."
            case .notVisible: "SkyPhone couldn’t find its pairing service. Check Wi-Fi and Local Network access before retrying."
            case .denied: "Local Network access is blocked. Open SkyPhone settings, turn on Local Network, then return and try again."
            case .stopped: "Discovery stopped. If Developer Mode is still missing, try again."
            }
        }
    }
    @State private var discoveryStatus: DiscoveryStatus = .checking
    @State private var retriedDiscovery = false
    @State private var helpExpanded = false
    @State private var returningFromNetworkSettings = false
    @State private var needsReplacementCode = false
    @State private var handoff = SetupJourney.Handoff()
    @State private var refreshedCode = false
    @State private var showModeHelp = false
    // Only the user can confirm the switch. A Bonjour result is not that confirmation.
    @State private var completedModeStep = false
    @State private var modeDisabled = false
    @State private var tools = false

    enum Stage {
        case welcome, starting, reveal, preparingPairing, pair, pairing, expired, choose, finding, ready, failed
        var progress: Int {
            switch self {
            case .welcome, .starting: 1
            case .reveal, .preparingPairing: 2
            default: 3
            }
        }
    }

    private var waitingForPeer: Bool {
        guard stage == .pairing, model.pairing, model.pairingCode != nil,
              let attempt = model.pairingAttempt else { return false }
        return attempt.phase == .codeShown && attempt.failure == nil && !attempt.expired()
    }

    private func recordHandoff(_ phase: ScenePhase) {
        if phase == .background {
            if let event = handoff.leave(waitingForPeer: waitingForPeer) {
                journey.record(.handoff(event))
            }
            journey.record(.background)
        } else if phase == .active {
            journey.record(.resumed)
            let attempt = model.pairingAttempt
            let reachedPeer = attempt?.phase == .peerConnected || attempt?.phase == .saving ||
                attempt?.phase == .saved || attempt?.phase == .ready
            let expired = attempt?.failure == .backgroundDenied || attempt?.failure == .backgroundExpired || attempt?.failure == .timedOut ||
                attempt?.expired() == true
            if let event = handoff.resume(waitingForPeer: waitingForPeer, reachedPeer: reachedPeer, expired: expired) {
                journey.record(.handoff(event))
            }
        }
    }

    private var needsModeCheck: Bool {
        modeDisabled || (!returning && !completedModeStep && model.devices.isEmpty && !model.hasSession)
    }

    private var busy: Bool { [.starting,.reveal,.preparingPairing,.pairing,.finding].contains(stage) }
    private var pairingStep: Bool { stage == .pair || stage == .pairing }
    private var showingMode: Bool { stage == .reveal || (stage == .welcome && modeDisabled) }
    private var compactHeader: Bool { pairingStep || showingMode }
    private var deviceName: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }
    private var appName: String { Bundle.main.object(forInfoDictionaryKey:"CFBundleDisplayName") as? String ?? "SkyPhone" }
    private var title: String {
        switch stage {
        case .welcome:
            if modeDisabled { "Turn on Developer Mode" }
            else { returning ? "Reconnect your iPhone" : "Give SkyPhone control" }
        case .reveal: discoveryStatus == .denied ? "Allow Local Network" : "Turn on Developer Mode"
        case .preparingPairing: "Preparing to pair"
        case .starting: "Setting up SkyPhone"
        case .pair: UIDevice.current.userInterfaceIdiom == .pad ? "Pair this iPad" : "Pair this iPhone"
        case .pairing:
            model.pairingAttempt?.phase == .saving ? "Saving pairing" :
                (model.pairingCode != nil ? (refreshedCode ? "Your new pairing code" : "Your pairing code") : "Preparing your code")
        case .expired: "Your code expired"
        case .choose: "Which iPhone is this?"
        case .finding: preparingImage ? "Preparing your iPhone" : "Checking your iPhone"
        case .ready: "You’re all set"
        case .failed: missingImage == nil ? "Let’s try again" : (preparationStep == nil ? "Prepare phone control" : "Preparation stopped")
        }
    }
    private var modeDetail: String { "\(appName) needs this to control your \(deviceName)." }
    private var detail: String? {
        switch stage {
        case .welcome:
            if modeDisabled { return modeDetail }
            return returning ? "SkyPhone will use your saved pairing. Keep your iPhone unlocked and Wi-Fi on." : "SkyPhone needs a local connection to see your screen and tap for you. You choose when to share with OpenAI."
        case .reveal:
            return discoveryStatus == .denied ? "SkyPhone needs access to find this iPhone." : modeDetail
        case .preparingPairing: return nil
        case .starting: return "Allow the requests from iOS. You may need to enter your iPhone passcode."
        case .pair: return nil
        case .pairing:
            if model.pairingAttempt?.phase == .saving { return "Finishing the connection. Keep this iPhone unlocked." }
            return model.pairingCode == nil ? "Stay here until your six-digit code appears." : nil
        case .expired: return "The old code no longer works. You’ll need to pair again."
        case .choose: return "Choose only the iPhone you’re holding."
        case .finding:
            if let phoneCheck { return phoneCheck.rawValue + "… Keep SkyPhone open and your iPhone unlocked." }
            return preparingImage ? (preparationStep?.activity ?? "Connecting to your iPhone") + "… Keep this screen open and your iPhone unlocked." : "Keep Wi-Fi on. SkyPhone is checking the screen and touch controls."
        case .ready: return "Your iPhone is connected. Screen sharing with OpenAI starts only when you start a live session."
        case .failed: return issue
        }
    }
    private var symbol: String {
        switch stage {
        case .reveal where discoveryStatus == .denied: "network"
        case .welcome, .starting, .reveal: "lock.shield.fill"
        case .pair, .pairing: "gearshape.fill"
        case .ready: "checkmark"
        case .expired: "clock.arrow.circlepath"
        case .failed: "arrow.clockwise"
        default: "iphone"
        }
    }

    private var setupReport: String {
        let device = UIDevice.current
        let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "unknown"
        let vpn = model.localConnection.status == .connected ? "connected" : "not connected"
        let network = (stage == .reveal && discoveryStatus == .denied) || model.lastFailure == .localNetworkDenied ? "denied" : "unknown"
        return [
            "SkyPhone \(build), \(device.model), \(device.systemName) \(device.systemVersion)",
            "VPN now: \(vpn), local network permission: \(network)",
            connectionSource.map { "Connection source: " + $0.rawValue },
            phoneCheck.map { "Last check: " + $0.rawValue }, model.pairingSummary, journey.summary
        ].compactMap { $0 }.joined(separator:"\n")
    }

    @ViewBuilder private var reportButton: some View {
        if SendFeedback.endpoint != nil {
            Button("Report setup issue") { showingFeedback = true }
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing:20) {
                if stage != .ready && stage != .failed && !returning {
                    HStack(spacing:6) {
                        ForEach(1...3,id:\.self) { i in
                            Capsule().fill(i <= stage.progress ? Color.blue : Color.blue.opacity(0.14)).frame(height:5)
                        }
                    }.frame(width:116).accessibilityLabel("Step \(stage.progress) of 3")
                }
                if stage != .pairing || model.pairingCode == nil {
                    Image(systemName:symbol).font(.system(size:compactHeader ? 25 : 36,weight:.medium))
                        .foregroundStyle(.white).frame(width:compactHeader ? 58 : 86,height:compactHeader ? 58 : 86)
                        .background(LinearGradient(colors:[.cyan,.blue,.indigo],startPoint:.topLeading,endPoint:.bottomTrailing),in:Circle())
                        .shadow(color:.blue.opacity(0.2),radius:14,y:7).accessibilityHidden(true)
                }
                VStack(spacing:10) {
                    Text(title).font(.title.bold()).tracking(-0.6).accessibilityAddTraits(.isHeader)
                    if let detail {
                        Text(detail).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                }.multilineTextAlignment(.center)
                if busy && stage != .reveal && !(stage == .pairing && model.pairingCode != nil) { ProgressView().accessibilityLabel(title) }
                instructions
                if showingMode { buttons }
            }.padding(.horizontal,24).padding(.vertical,20).frame(maxWidth:.infinity)
        }
        // Start the code screen at the top even if the instructions were scrolled.
        .id(stage == .pairing)
        .background(LinearGradient(
            colors:[colorScheme == .dark ? Color.blue.opacity(0.15) : Color(red:0.9,green:0.95,blue:1),
                    Color(uiColor:.systemBackground)],
            startPoint:.top,endPoint:.bottom
        ).ignoresSafeArea())
        .safeAreaInset(edge:.bottom) {
            if !busy && !showingMode && stage != .choose && stage != .pair {
                VStack(spacing:12) { buttons }.frame(maxWidth:.infinity)
                    .padding(.horizontal,24).padding(.vertical,12)
            }
        }
        .navigationTitle("Phone setup").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.cancellationAction) {
                Button((busy && stage != .reveal) || stage == .choose ? "Cancel" : "Close") {
                    journey.record(.exited)
                    if stage == .reveal { endDiscovery() }
                    else if busy || stage == .choose { disconnect() }
                    dismiss()
                }
            }
            if !busy && (model.hasSession || !model.devices.isEmpty || model.localConnection.status == .connected) {
                ToolbarItem(placement:.primaryAction) {
                    Menu {
                        if model.hasSession || model.agentRun != nil {
                            Button("Other controls",systemImage:"slider.horizontal.3") { tools = true }
                        }
                        if model.hasSession || model.localConnection.status == .connected {
                            Button("Disconnect",systemImage:"power",role:.destructive) { disconnect() }
                        }
                        if !model.devices.isEmpty {
                            Button("Pair again",systemImage:"arrow.clockwise") { journey.record(.recovery(.pairAgain)); begin(forcePair:true) }
                        }
                    } label: { Image(systemName:"ellipsis.circle") }.accessibilityLabel("More options")
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onChange(of: phase) { _, phase in
            recordHandoff(phase)
            if phase == .active && returningFromNetworkSettings && stage == .reveal && discoveryStatus == .denied {
                returningFromNetworkSettings = false
                retryDiscovery(.discoveryRetry)
            }
        }
        .onDisappear {
            if !showModeHelp && !tools && !showingFeedback { journey.record(.exited) }
            if stage == .reveal { endDiscovery() }
        }
        .task {
            guard continueToNotifications != nil, !returning, SessionNotifications.preferred else { return }
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            offerNotifications = settings.authorizationStatus == .notDetermined
        }
        .onAppear {
            journey.start(returning:returning)
            guard stage == .welcome else { return }
            guard !modeDisabled else { return }
            if model.phoneReady { journey.record(.step(.ready)); stage = .ready }
            else if model.initialized && !model.hasSession {
                if model.devices.isEmpty { showUnpairedSetup() }
                else if model.devices.count > 1 || (UserDefaults.standard.string(forKey:"glide.lastPhone").map { saved in
                    !model.devices.contains { $0.id.rawValue == saved }
                } ?? false) { journey.record(.step(.choose)); stage = .choose }
            }
            else if model.agentRun != nil { tools = true }
        }
        .onChange(of:model.phoneReady) { _, ready in
            if stage == .ready && !ready && !tools { stage = .welcome }
        }
        .sheet(isPresented:$showingFeedback) {
            if let endpoint = SendFeedback.endpoint {
                NavigationStack {
                    SendFeedback(endpoint:endpoint, pairingSummary:setupReport, diagnostics:true)
                        .toolbar {
                            ToolbarItem(placement:.cancellationAction) {
                                Button("Close") { showingFeedback = false }
                            }
                        }
                }
            }
        }
        .sheet(isPresented:$showModeHelp) {
            NavigationStack {
                ScrollView {
                    VStack(alignment:.leading,spacing:16) {
                        Text("Check this \(deviceName) first").font(.title.bold()).accessibilityAddTraits(.isHeader)
                        item("wifi","Check Wi-Fi","In Settings → Wi-Fi, turn on Wi-Fi and join a network.")
                        item("network","Allow Local Network access","In Settings → Privacy & Security → Local Network, turn on \(appName).")
                        primary("Try again on this \(deviceName)") {
                            showModeHelp = false
                            retryDiscovery(.retryAfterHelp)
                        }
                        Divider()
                        Text("Optional Mac setup").font(.title.bold()).accessibilityAddTraits(.isHeader)
                        item("1.circle.fill","Connect your \(deviceName)","Connect by cable to a trusted Mac with Xcode installed. Tap Trust if prompted.")
                        item("2.circle.fill","Start pairing in Xcode","Choose Xcode → Open Developer Tool → Device Hub. Select your \(deviceName) and click Pair if shown.")
                        item("3.circle.fill","Check Settings again","On your \(deviceName), reopen Settings → Privacy & Security and look for Developer Mode.")
                        Link("Apple’s Developer Mode guide",destination:URL(string:"https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device")!)
                            .font(.subheadline.weight(.semibold)).frame(minHeight:44)
                    }.padding(24)
                }
                .navigationTitle("Developer Mode missing?").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { showModeHelp = false } }
            }.presentationDetents([.large])
        }
        .sheet(isPresented:$tools,onDismiss:{ stage = model.phoneReady ? .ready : .welcome }) {
            NavigationStack {
                ScrollView { GlidePanel(model:model).padding() }
                    .navigationTitle("Other controls").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { tools = false } }
            }
        }
    }

    @ViewBuilder private var instructions: some View {
        switch stage {
        case .welcome where modeDisabled:
            developerModeInstructions
        case .welcome, .starting:
            VStack(spacing:18) {
                item("shield","VPN configuration","Tap Allow for local phone control. SkyPhone can replace your current VPN. If you need it for ChatGPT, live sessions may fail. Use a network where ChatGPT works without another VPN. Other internet traffic stays outside SkyPhone.")
                item("network","Local network","Tap Allow so SkyPhone can find this iPhone.")
            }.card()
        case .reveal where discoveryStatus == .denied:
            VStack(alignment:.leading,spacing:16) {
                item("1.circle.fill","Turn on Local Network","Use the button below to open SkyPhone’s settings.")
                Divider()
                item("2.circle.fill","Come back to SkyPhone","We’ll check again when you return.")
            }.card()
        case .reveal:
            developerModeInstructions
        case .expired:
            VStack(alignment:.leading,spacing:14) {
                item("1.circle.fill","Get a new code","Tap the button below and wait for your new six-digit code.")
                item("2.circle.fill","Return to Settings","Tap “Pair with SkyPhone” again. Use the new code only when asked for a pairing code.")
            }.card()
        case .pair, .pairing:
            if let code = model.pairingCode, stage == .pairing {
                VStack(spacing:8) {
                    item("lock.fill","If you see “Enter Passcode”","Use the passcode that unlocks this \(deviceName). Never enter the pairing code there.")
                    Divider()
                    Text("Only when asked for a pairing code")
                        .font(.headline).multilineTextAlignment(.center)
                    Text(verbatim:code)
                        .font(.system(size:40,weight:.bold,design:.monospaced))
                        .tracking(4).minimumScaleFactor(0.65).lineLimit(1)
                        .foregroundStyle(.blue)
                    if model.pairingAttempt?.phase == .peerConnected {
                        Text("Settings connected. Return here when pairing is complete.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    } else if handoff.offerHelp && waitingForPeer {
                        Text("Still waiting for Settings. Reopen Developer Mode and tap “Pair with SkyPhone”. If SkyPhone isn’t listed, restart pairing below for a new code.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    } else if refreshedCode {
                        Text("In Settings, select “Pair with SkyPhone” again.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }.card()
            }
            if stage == .pair {
                VStack(alignment:.leading,spacing:16) {
                    item("1.circle.fill","Get Settings ready","Open Settings → Privacy & Security → Developer Mode, then come back here.")
                    Divider()
                    item("2.circle.fill","Start pairing","Remember the six digits. Switch back to Settings and tap “Pair with SkyPhone”.")
                }.card()
                Label {
                    Text("“Enter Passcode” means your usual \(deviceName) unlock passcode.").font(.subheadline.weight(.medium)).fixedSize(horizontal:false,vertical:true)
                } icon: { Image(systemName:"lock.fill").foregroundStyle(.secondary) }
                .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,12)
                primary("Start pairing") { pair() }
                Button("Developer Mode missing?") { retryDiscovery(.pairingModeMissing) }
                    .font(.subheadline.weight(.medium)).tint(.secondary).frame(minHeight:44)
            } else if model.pairingCode != nil {
                VStack(alignment:.leading,spacing:12) {
                    item("gearshape.fill","Switch to Settings now","In Developer Mode, tap “Pair with SkyPhone”.")
                    Button("Developer Mode missing?") { retryDiscovery(.pairingModeMissing) }
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight:44).padding(.leading,38)
                        .accessibilityHint("Tries to make Developer Mode appear in Settings.")
                }.card()

                Button("Restart pairing") {
                    Task { @MainActor in
                        // Recheck at cancellation time. Saving may have started since the tap.
                        guard stage == .pairing, model.pairing, !model.pairedNow,
                              model.pairingAttempt?.canRetryDeveloperMode == true else { return }
                        journey.record(.recovery(.restartPairing))
                        work?.cancel()
                        stage = .starting
                        // Let the old host release its listener before advertising again.
                        await model.cancelPairing()
                        guard stage == .starting, !Task.isCancelled else { return }
                        pair(refreshed:true)
                    }
                }.buttonStyle(.bordered)
            }
        case .choose:
            ForEach(model.devices) { device in
                Button(device.name) { work = Task { await find(device) } }.buttonStyle(.bordered)
            }
        case .ready:
            VStack(spacing:16) {
                item("checkmark.circle.fill","Screen connected","SkyPhone can see this iPhone locally.")
                item("hand.tap.fill","Touch controls ready","Return to SkyPhone during a live session to stop it.")
            }.card()
        default: EmptyView()
        }
    }

    private var developerModeInstructions: some View {
        VStack(alignment:.leading,spacing:12) {
            if retriedDiscovery {
                item("1.circle.fill","Check Settings again","Back out to the main Settings screen. Reopen Settings → Privacy & Security → Developer Mode. Turn it on and follow the prompts.")
            } else {
                item("1.circle.fill","Open Settings","Go to Privacy & Security → Developer Mode. Turn it on and follow the prompts.")
            }
            if !modeDisabled {
                Button {
                    withAnimation { helpExpanded.toggle() }
                    if helpExpanded { retryDiscovery(.discoveryHelpExpanded) }
                } label: {
                    HStack {
                        Text("Developer Mode not showing?")
                        Spacer(minLength:4)
                        Image(systemName:"chevron.right")
                            .rotationEffect(.degrees(helpExpanded ? 90 : 0))
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight:44)
                    .contentShape(Rectangle())
                }
                .font(.subheadline.weight(.semibold))
                .padding(.leading,38)
                .accessibilityValue(helpExpanded ? "Expanded" : "Collapsed")
                .accessibilityHint(helpExpanded ? "Hides help." : "Shows help and tries to reveal Developer Mode in Settings.")
                if helpExpanded {
                    VStack(spacing:8) {
                        HStack {
                            if discoveryStatus == .checking { ProgressView().controlSize(.small) }
                            Text(discoveryStatus.message)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal:false,vertical:true)
                        }
                        Button("Still missing?") {
                            journey.record(.recovery(.macHelp))
                            showModeHelp = true
                        }
                        .frame(minHeight:44)
                        .accessibilityHint("Shows Wi-Fi, Local Network and optional Mac steps.")
                        Button(action:{ retryDiscovery(.discoveryRetry) }) {
                            Label("Try showing Developer Mode again",systemImage:"arrow.clockwise")
                                .multilineTextAlignment(.center)
                                .frame(maxWidth:.infinity,minHeight:36)
                        }
                        .buttonStyle(.bordered)
                        .disabled(discoveryStatus == .checking)
                        reportButton
                    }
                    .font(.subheadline.weight(.semibold))
                }
            }
            Divider()
            item("2.circle.fill","Return to \(appName)", needsReplacementCode
                 ? "Your previous code expired. Once Developer Mode is on, tap Get a new code."
                 : "Tap Continue once Developer Mode is on.")
            if modeDisabled { reportButton }
        }.card()
    }

    private var appSettingsButton: some View {
        Button("Open SkyPhone settings") {
            journey.record(.recovery(.openSettings))
            UIApplication.shared.open(URL(string:UIApplication.openSettingsURLString)!)
        }
    }

    private func retryDiscovery(_ source: SetupJourney.Recovery) {
        if stage == .pairing {
            guard model.pairing, !model.pairedNow, model.pairingCode != nil,
                  model.pairingAttempt?.canRetryDeveloperMode == true else { return }
            // A fresh pairing host owns a different challenge. Do not count
            // deliberate Developer Mode recovery as abandoning setup.
            model.pairingFailed(.developerModeRetry)
            needsReplacementCode = true
        }
        journey.record(.recovery(source))
        retriedDiscovery = true
        helpExpanded = true
        reveal()
    }

    private func item(_ icon:String,_ name:String,_ body:String) -> some View {
        HStack(alignment:.top,spacing:12) {
            Image(systemName:icon).font(.title3).foregroundStyle(.blue).frame(width:26)
            VStack(alignment:.leading,spacing:4) {
                Text(name).font(.headline)
                Text(body).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    @ViewBuilder private var buttons: some View {
        switch stage {
        case .welcome where modeDisabled:
            primary("Continue") { journey.record(.step(.continued)); continueAfterModeCheck() }
        case .reveal where discoveryStatus == .denied:
            primary("Open SkyPhone Settings") {
                returningFromNetworkSettings = true
                journey.record(.recovery(.openSettings))
                UIApplication.shared.open(URL(string:UIApplication.openSettingsURLString)!) { opened in
                    if !opened { returningFromNetworkSettings = false }
                }
            }
            Menu {
                Button("Try again") { retryDiscovery(.discoveryRetry) }
                Button("Developer Mode help") { journey.record(.recovery(.macHelp)); showModeHelp = true }
                reportButton
            } label: {
                Label("Need help?",systemImage:"questionmark.circle").font(.subheadline.weight(.medium)).foregroundStyle(.secondary).frame(minHeight:44)
            }.tint(.secondary)
        case .reveal:
            primary(needsReplacementCode ? "Get a new code" : "Continue") {
                journey.record(.step(.continued))
                if needsReplacementCode { journey.record(.recovery(.newCodeRequested)) }
                endDiscovery(continueSetup:true)
            }
        case .welcome:
            primary(returning ? "Reconnect" : "Continue") { begin() }
        case .expired:
            primary("Get a new code") {
                guard stage == .expired, !model.pairedNow else { return }
                journey.record(.recovery(.newCodeRequested))
                pair(refreshed:true)
            }
        case .ready:
            if offerNotifications, let continueToNotifications {
                primary("Continue", action:continueToNotifications)
            } else {
                primary("Done") { dismiss() }
            }
        case .failed:
            if let phone = missingImage {
                primary(preparationStep == nil ? "Prepare iPhone" : "Retry preparation") {
                    journey.record(.recovery(.preparePhone))
                    work = Task { await find(phone, prepareImage:true) }
                }
                Button("Check again without downloading") { journey.record(.recovery(.checkWithoutDownload)); begin() }
            } else {
                if openSettings { appSettingsButton }
                if phoneCheck == .discovery && connectionSource == .saved && !retryPair {
                    Button("Pair again") {
                        journey.record(.recovery(.pairAgain))
                        begin(forcePair:true)
                    }.frame(minHeight:44)
                }
                primary(retryPair ? (connectionSource == .saved ? "Pair again" : "Get a new code") : "Try again") {
                    journey.record(.recovery(retryPair ? .pairAgain : .retry))
                    begin(forcePair:retryPair)
                }
            }
            reportButton
        default: EmptyView()
        }
    }

    private func primary(_ text:String, action:@escaping ()->Void) -> some View {
        Button(action:action) {
            Text(text).font(.headline).frame(maxWidth:.infinity,minHeight:56)
                .foregroundStyle(.white).background(Color(red:0.14,green:0.35,blue:0.88),in:RoundedRectangle(cornerRadius:20))
        }.disabled(model.closing)
    }

    private func showUnpairedSetup() {
        if needsModeCheck {
            helpExpanded = false
            retriedDiscovery = false
            reveal()
        } else {
            journey.record(.step(.pair))
            stage = .pair
        }
    }

    // Publication alone doesn't
    // confirm local visibility, and neither signal tells us the iOS switch state.
    private func reveal() {
        let previous = work
        previous?.cancel()
        discoveryStatus = .checking
        journey.record(.step(.mode))
        stage = .reveal
        work = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await model.cancelPairing()
            guard !Task.isCancelled else { return }
            await model.prepare()
            guard !Task.isCancelled else { return }
            // Saved devices can load asynchronously during first preparation.
            if !retriedDiscovery && !needsModeCheck {
                stage = .welcome
                return
            }
            guard model.canStart, let name = try? await model.pairingServiceName(),
                  !Task.isCancelled, model.canStart else {
                if !Task.isCancelled {
                    journey.record(.blocked(.discoveryUnavailable))
                    discoveryStatus = .unavailable
                    helpExpanded = true
                }
                return
            }
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-simulateDiscoveryDenied") {
                showDiscoveryDenial()
                return
            }
            #endif
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = true
            let browser = NWBrowser(for: .bonjour(type:"_remotepairing-pairable-host._tcp", domain:"local."), using:parameters)
            browser.start(queue:.main)
            defer { browser.cancel() }
            model.startPairing(discoveryOnly:true)
            var visibleLocally = false
            let start = ContinuousClock.now
            while model.pairing && !Task.isCancelled {
                // An empty browse alone says nothing about permission.
                switch browser.state {
                case .waiting(.dns(-65570)), .failed(.dns(-65570)):
                    showDiscoveryDenial()
                    await model.cancelPairing()
                    return
                default: break
                }
                if !visibleLocally && model.advertising && browser.browseResults.contains(where: {
                    guard case let .service(found, _, _, _) = $0.endpoint else { return false }
                    return found == name
                }) {
                    discoveryStatus = .visibleLocally
                    visibleLocally = true
                    journey.record(.step(.visible))
                }
                if start.duration(to:.now) > .seconds(visibleLocally ? 120 : 20) { break }
                do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            let denied = model.lastFailure == .localNetworkDenied
            await model.cancelPairing()
            guard !Task.isCancelled else { return }
            if denied {
                showDiscoveryDenial()
            } else if visibleLocally {
                discoveryStatus = .stopped
            } else {
                journey.record(.blocked(.discoveryNotVisible))
                discoveryStatus = .notVisible
                helpExpanded = true
            }
        }
    }

    private func showDiscoveryDenial() {
        journey.record(.blocked(.localNetworkDenied))
        discoveryStatus = .denied
        helpExpanded = true
    }

    private func continueAfterModeCheck() {
        retriedDiscovery = false
        if needsReplacementCode {
            needsReplacementCode = false
            begin(forcePair:true, refreshed:true)
        } else if modeDisabled {
            modeDisabled = false
            begin()
        } else {
            completedModeStep = true
            if model.initialized && model.devices.isEmpty {
                showUnpairedSetup()
            } else {
                // Recheck the tunnel if Settings interrupted the connection.
                begin()
            }
        }
    }

    private func endDiscovery(continueSetup:Bool = false) {
        let previous = work
        previous?.cancel()
        stage = .preparingPairing
        work = Task {
            await previous?.value
            await model.cancelPairing()
            guard !Task.isCancelled else { return }
            if continueSetup { continueAfterModeCheck() } else { stage = .welcome }
        }
    }

    private func disconnect() {
        work?.cancel()
        model.clearVPNWarning()
        model.localConnection.disconnect()
        stage = .welcome
        work = Task { await model.stop() }
    }

    private var simulatedVPN: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-simulateSetupVPN") { return true }
        #endif
        return false
    }

    private func begin(forcePair:Bool = false, refreshed:Bool = false) {
        phoneCheck = nil
        connectionSource = nil
        preparationStep = nil
        missingImage = nil
        stage = .starting
        openSettings = false
        retryPair = false
        // A timeout is shown immediately. Serialize a subsequent retry with
        // the previous transport shutdown, even when disconnect takes time.
        let previous = work
        work = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            if model.hasSession || model.agentRun != nil || model.initialized { await model.stop() }
            guard !Task.isCancelled else { return }
            journey.record(.step(.vpn))
            do {
                if !simulatedVPN { try await model.connectLocalVPN() }
            }
            catch {
                if !Task.isCancelled { journey.record(.blocked(.vpnFailed)); fail("Allow SkyPhone to add a VPN configuration. If another VPN is active, pause it first.") }
                return
            }
            guard !Task.isCancelled else { return }
            journey.record(.step(.connected))
            await model.prepare()
            guard !Task.isCancelled else { return }
            guard model.initialized else { journey.record(.blocked(.networkUnavailable)); fail("Turn on Wi-Fi and allow Local Network in SkyPhone’s settings.",settings:true); return }
            model.startDiscovery()
            if forcePair {
                // Only an explicit request for a replacement code may skip the walkthrough.
                if refreshed { pair(refreshed:true) }
                else { journey.record(.step(.pair)); stage = .pair }
            }
            else if model.devices.isEmpty { showUnpairedSetup() }
            else if model.devices.count == 1 { await find(model.devices[0]) }
            else { journey.record(.step(.choose)); stage = .choose }
        }
    }

    private func pair(refreshed: Bool = false) {
        handoff = SetupJourney.Handoff()
        refreshedCode = refreshed
        journey.record(.step(.pairing))
        stage = .pairing
        guard model.canStart else { journey.record(.blocked(.busy)); fail("Please wait a moment and try again.",pair:true); return }
        model.startPairing(journey:journey)
        work = Task {
            while model.pairing {
                guard !Task.isCancelled else { return }
                if model.pairingAttempt?.expired() == true {
                    model.pairingFailed(.timedOut)
                    await model.cancelPairing()
                    break
                }
                do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            guard model.pairedNow, let selected = model.justPairedDevice else {
                // A lost acknowledgement can leave a usable record. Re-enter normal
                // discovery first instead of forcing a second pairing over it.
                if model.needsPairingSaveRecovery {
                    journey.record(.blocked(.pairingRejected))
                    fail("SkyPhone couldn’t confirm the pairing was saved. Keep this iPhone unlocked and tap Try again to check for a saved pairing.")
                    return
                }
                switch model.pairingAttempt?.failure {
                case .backgroundDenied, .backgroundExpired:
                    let denied = model.pairingAttempt?.failure == .backgroundDenied
                    journey.record(.blocked(denied ? .backgroundDenied : .backgroundExpired))
                    // Only replace an issued challenge, never a pending keychain write.
                    guard model.pairingAttempt?.canRefreshCode == true else {
                        fail("Pairing was interrupted. Try pairing again.",pair:true)
                        return
                    }
                    stage = .expired
                case .timedOut:
                    journey.record(.blocked(model.pairingAttempt?.phase == .starting ? .codeTimeout : .pairingTimeout))
                    if model.pairingAttempt?.canRefreshCode == true { stage = .expired; return }
                    fail(model.pairingAttempt?.phase == .starting
                         ? "SkyPhone couldn’t start pairing. Check Wi-Fi and Local Network access, then try again."
                         : "Pairing timed out. Get a new code, then select SkyPhone again in Developer Mode.",pair:true)
                case .connectionLost, .secureConnectionFailed:
                    journey.record(.blocked(model.pairingAttempt?.failure == .connectionLost ? .connectionLost : .secureConnectionFailed))
                    fail("The connection closed before pairing finished. Keep Wi-Fi on and select SkyPhone again with a new code.",pair:true)
                case .incorrectCode:
                    journey.record(.blocked(.incorrectCode))
                    fail("That code didn’t match. Select SkyPhone again and enter the new six-digit code.",pair:true)
                default:
                    explain("Pairing didn’t finish. Get a new code and select SkyPhone again in Developer Mode.",pair:true)
                }
                return
            }
            await find(selected, justPaired:true)
        }
    }

    private func find(_ selected: DeviceSummary, prepareImage: Bool = false, justPaired: Bool = false) async {
        preparationStep = nil
        missingImage = nil
        phoneCheck = nil
        let source: SetupJourney.ConnectionSource = prepareImage ? .preparation : (justPaired ? .newPairing : .saved)
        connectionSource = source
        preparingImage = prepareImage
        defer {
            preparingImage = false
        }
        journey.record(.step(.finding))
        if prepareImage { journey.record(.step(.prepare)) }
        while model.backgrounded {
            do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
        }
        stage = .finding
        do {
            try Task.checkCancellation()
            try await model.waitForPhone(selected, preparingImage:prepareImage, savedPairing:source == .saved, check: { check in
                phoneCheck = check
                journey.record(.step(check.diagnosticStep))
            }) { step in
                phoneCheck = nil
                preparationStep = step
                journey.record(.step(step.diagnosticStep))
            }
            guard !Task.isCancelled else { return }
            if justPaired { model.pairingAdvanced(.ready) }
            journey.record(.step(.ready))
            returning = true
            stage = .ready
            return
        } catch let issue as DiscoveryIssue {
            guard !Task.isCancelled else { return }
            if justPaired { model.pairingFailed(.connectionFailed) }
            let reason: SetupJourney.Reason = switch issue {
            case .localNetworkDenied: .localNetworkDenied
            case .vpnDisconnected: .vpnFailed
            case .verificationRejected: .authenticationFailed
            case .verificationFailed: .secureConnectionFailed
            case .browserStopped: .discoveryUnavailable
            case .noResponse: source.discoveryFailure
            }
            journey.record(.blocked(reason))
            fail(issue.guidance, settings:issue == .localNetworkDenied || issue == .noResponse,
                 pair:issue == .verificationRejected)
            return
        } catch GlideReconnectError.busy {
            if justPaired { model.pairingFailed(.connectionFailed) }
            journey.record(.blocked(.busy))
            // The active preparation owns its connection and consent.
            fail("Phone control is busy. Wait for preparation to finish and try again.")
            return
        } catch {
            guard !Task.isCancelled else { return }
        }
        let failure = model.lastFailure
        if failure == nil, let check = phoneCheck, check != .discovery {
            if justPaired { model.pairingFailed(.connectionFailed) }
            journey.record(.blocked(check.failure))
            fail(check.rawValue + " timed out. " + check.recovery, settings:true)
            if model.hasSession || model.connecting { await model.stop() }
            return
        }
        if model.hasSession || model.connecting { await model.stop() }
        guard !Task.isCancelled else { return }
        let disclosure = "SkyPhone downloads Apple’s developer image (21 MB) from GitHub or jsDelivr, verifies it, and sends device identifiers to Apple for signing. If an old image is registered but no longer mounted, SkyPhone replaces it."
        // Discovery precedes connect(), which resets lastFailure. An earlier
        // attempt's transport error cannot explain this discovery timeout.
        if phoneCheck == .discovery {
            if justPaired { model.pairingFailed(.connectionFailed) }
            journey.record(.blocked(source.discoveryFailure))
            let hint = source == .saved ? "If you removed SkyPhone in Developer Mode, tap Pair again for a new code. Otherwise, check Wi-Fi and Local Network access and try again." : PhoneCheck.discovery.recovery
            fail("SkyPhone couldn’t find your paired iPhone. " + hint, settings:true)
            return
        }
        if let step = preparationStep,
           offersPhonePreparation(failure) ||
           failure == .connectionLost || failure == .deviceOffline || failure == nil {
            missingImage = selected
            journey.record(.blocked(step.diagnosticFailure))
            fail(step.activity + "\n" + step.recovery + "\n\n" + disclosure)
            return
        }
        if offersPhonePreparation(failure) {
            if justPaired { model.pairingFailed(.developerImage) }
            journey.record(.blocked(failure == .developerImageIncompatible ? .imageIncompatible : .imageRequired))
            missingImage = selected
            let reason = failure == .developerImageIncompatible
                ? "SkyPhone couldn’t start screen and touch control. Tap Prepare iPhone to check for an existing image first."
                : "Prepare “" + selected.name + "” for screen and touch control."
            fail(reason + " " + disclosure)
            return
        }
        if justPaired { model.pairingFailed(.connectionFailed) }
        explain("SkyPhone couldn’t reach this iPhone. Keep Wi-Fi on, unlock your phone and check Local Network in SkyPhone’s settings.",settings:true)
    }

    private func fail(_ text:String,settings:Bool = false,pair:Bool = false) {
        issue = text; openSettings = settings; retryPair = pair; stage = .failed
    }

    private func explain(_ fallback:String,settings:Bool = false,pair:Bool = false) {
        let reason: SetupJourney.Reason = switch model.lastFailure {
        case .localNetworkDenied: .localNetworkDenied
        case .developerModeDisabled: .developerModeDisabled
        case .connectionLost: .connectionLost
        case .secureConnectionFailed: .secureConnectionFailed
        case .deviceOffline: .deviceOffline
        case .deviceLocked: .deviceLocked
        case .deviceBusy: .busy
        case .developerImageUnavailable: .imageRequired
        case .developerImageIncompatible: .imageIncompatible
        case .needsPairing: .needsPairing
        case .pairingTimedOut: .pairingTimeout
        case .pairingRejected: .pairingRejected
        case .incorrectPairingCode: .incorrectCode
        case .corruptPairingRecord: .corruptRecord
        case .peerAuthenticationFailed: .authenticationFailed
        case .decoderFailed, .mediaStalled: .mediaFailed
        default: pair ? .pairingFailed : .phoneUnreachable
        }
        journey.record(.blocked(reason))
        switch model.lastFailure {
        case .localNetworkDenied: fail("Turn on Local Network for SkyPhone, then come back and try again.",settings:true)
        case .developerModeDisabled:
            modeDisabled = true
            stage = .welcome
        case .deviceLocked: fail("Unlock this iPhone and try again.")
        case .deviceBusy: fail("End any other phone control session, then try again.")
        case .secureConnectionFailed where phoneCheck == .firstFrame && connectionSource == .saved:
            fail("SkyPhone found your paired iPhone but couldn’t open a secure screen connection. Keep it unlocked with Wi-Fi on and tap Try again.")
        case .developerImageUnavailable,.developerImageIncompatible:
            fail("Your pairing is saved. Reopen Phone control and tap Reconnect to check this iPhone’s developer image.")
        case .needsPairing,.pairingTimedOut,.pairingRejected,.incorrectPairingCode,.corruptPairingRecord,.peerAuthenticationFailed:
            fail("Start pairing again. Select SkyPhone in Developer Mode and enter the latest code.",pair:true)
        case .decoderFailed,.mediaStalled: fail("Hold this iPhone upright, unlock it and try again.")
        default: fail(fallback,settings:settings,pair:pair)
        }
    }
}

private extension View {
    func card() -> some View {
        padding(20).frame(maxWidth:.infinity).background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:24))
            .shadow(color:.blue.opacity(0.07),radius:16,y:6)
    }
}

private extension PreparationStep {
    var diagnosticStep: SetupJourney.Step {
        switch self {
        case .connecting: .connectingImage
        case .checking: .checkingImage
        case .download: .download
        case .verify: .verify
        case .identifiers: .identifiers
        case .signing: .signing
        case .transfer: .transfer
        case .confirm: .confirm
        case .controls: .controls
        }
    }

    // The last observed phase localizes the failure, not necessarily its root cause.
    var diagnosticFailure: SetupJourney.Reason {
        switch self {
        case .connecting: .phoneUnreachable
        case .checking: .imageCheckFailed
        case .download: .downloadFailed
        case .verify: .verificationFailed
        case .identifiers: .deviceCheckFailed
        case .signing: .signingFailed
        case .transfer: .transferFailed
        case .confirm: .confirmationFailed
        case .controls: .controlsFailed
        }
    }
}

private extension PhoneCheck {
    var diagnosticStep: SetupJourney.Step {
        switch self {
        case .discovery: .locating
        case .connection: .opening
        case .firstFrame: .firstFrame
        case .freshFrame: .freshFrame
        case .touch: .touch
        case .controls: .controlGate
        }
    }

    var failure: SetupJourney.Reason {
        switch self {
        case .discovery: .discoveryStalled
        case .connection: .connectionStalled
        case .firstFrame: .firstFrameStalled
        case .freshFrame: .staleFrame
        case .touch: .touchStalled
        case .controls: .controlsStalled
        }
    }
}
