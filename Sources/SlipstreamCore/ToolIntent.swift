import Foundation

/// Only fixed destinations are available to intent inference. No user or model text
/// becomes a URL, a recipient, a message body, or a setting change.
public enum ToolIntent: String, CaseIterable, Sendable {
    case composeEmail, outlookDraft, appleMailDraft, gmailDraft, calendar, notes, reminders, calculator, files, messages, maps, browser, wifi, bluetooth, sound, displays, privacy
    public var application: String {
        switch self {
        case .composeEmail: return "Default email app"
        case .outlookDraft: return "Microsoft Outlook"
        case .appleMailDraft: return "Mail"
        case .gmailDraft, .browser: return "default browser"
        case .calendar: return "Calendar"
        case .notes: return "Notes"
        case .reminders: return "Reminders"
        case .calculator: return "Calculator"
        case .files: return "Finder"
        case .messages: return "Messages"
        case .maps: return "Maps"
        case .wifi, .bluetooth, .sound, .displays, .privacy: return "System Settings"
        }
    }
    public var destination: URL? {
        let pane: String
        switch self {
        case .composeEmail, .outlookDraft, .appleMailDraft: return URL(string:"mailto:")
        case .gmailDraft: return URL(string:"https://mail.google.com/mail/?view=cm&fs=1")
        case .wifi: pane = "com.apple.wifi-settings-extension"
        case .bluetooth: pane = "com.apple.BluetoothSettings"
        case .sound: pane = "com.apple.Sound-Settings.extension"
        case .displays: pane = "com.apple.Displays-Settings.extension"
        case .privacy: pane = "com.apple.settings.PrivacySecurity.extension"
        default: return nil
        }
        return URL(string:"x-apple.systempreferences:" + pane)
    }
    public var step: WorkspaceStep { .init(.prepare, app:rawValue) }

    public static func normalized(_ input: String) -> String {
        let value = input.lowercased().replacingOccurrences(of:"’",with:"'")
        return Phrases.words(value).joined(separator:" ")
    }
    public static func isGoal(_ input: String) -> Bool {
        let text = normalized(input)
        return Phrases.starts(text, ["i need","i want","i'd like","i have to","let me","let's","help me","please","could you","can you","i wanna","i gotta"])
            && !isReadOnly(text)
    }
    public static func isReadOnly(_ text: String) -> Bool {
        Phrases.starts(text, ["how","why","what","when","where","if","should","explain","tell me","show me how","do i","can i","who","is it"])
        || Phrases.contains(text, ["don't","not","never","without","how to","how do","how can","whether","do i need","explain","instructions","tutorial","instead of","if i","no longer"])
    }
    public static func match(_ input: String) -> ToolIntent? {
        let text = normalized(input)
        guard !isReadOnly(text), !Phrases.contains(text, ["then","or"]) else { return nil }
        let request = Phrases.request(text)
        let verbs = ["send","write","compose","draft","email","mail","schedule","plan","book","check","take","jot","make","create","set","remind","calculate","browse","manage","adjust","change","connect","pair","find","get","look","view","open","text","message"]
        guard isGoal(text) || Phrases.starts(request, verbs) else { return nil }
        func has(_ terms: [String]) -> Bool { Phrases.contains(request,terms) }
        if has(["email","e mail","mail","gmail"]) && has(["write","compose","send","draft","new","email to","mail to"]) || Phrases.starts(request,["email","mail"]) {
            if has(["gmail"]) { return .gmailDraft }
            if has(["outlook"]) { return .outlookDraft }
            if has(["apple mail"]) { return .appleMailDraft }
            return .composeEmail
        }
        if has(["wifi","wi fi","wireless network"]) && has(["connect","change","settings","manage","adjust","open"]) { return .wifi }
        if has(["bluetooth","headphones","airpods"]) && has(["pair","connect","settings","manage","open"]) { return .bluetooth }
        if has(["volume","audio output","sound settings","sound output"]) && has(["adjust","change","settings","open"]) { return .sound }
        if has(["display settings","screen resolution","display resolution"]) { return .displays }
        if has(["privacy settings","app permissions","privacy and security"]) { return .privacy }
        if has(["meeting","appointment","calendar","schedule","event"]) && has(["schedule","plan","book","check","view","create","see"]) { return .calendar }
        if has(["note","notes","jot down","take notes"]) && has(["write","take","jot","make","create","new"]) { return .notes }
        if has(["remind me","set a reminder","create a reminder","my reminders"]) { return .reminders }
        if has(["calculator","do some math","do a calculation","crunch numbers"]) { return .calculator }
        if has(["my files","my folders","browse files","find a file"]) { return .files }
        if has(["send a message","send a text","text message"]) && !has(["whatsapp","slack","telegram"]) { return .messages }
        if has(["directions","get a route","view a map"]) { return .maps }
        if has(["browse the web","browse the internet","surf the web"]) { return .browser }
        return nil
    }
}
