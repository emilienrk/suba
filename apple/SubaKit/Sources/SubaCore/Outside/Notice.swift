import Foundation

/// What a notification of the server says beside its words, by the names of `docs/api.md`.
public struct Notice: Equatable, Sendable {
    /// The `aps.category`.
    public enum Category: String, Sendable {
        case answer = "ANSWER", failure = "FAILURE", question = "QUESTION", phone = "PHONE", approval = "APPROVAL", hidden = "HIDDEN"
    }

    public var category: Category?
    public var conversation: String
    /// The answer that it is about. The question of an answer that is not over has the same.
    public var message: String
    /// Missing when the content is hidden, like the options and what is asked of the iPhone.
    public var agent: String?
    public var block: String?
    /// What the server had written when it sent this. Missing for an incognito conversation, and from an older server.
    public var revision: Int?
    /// That of the message, like the revision.
    public var position: Int?
    // To be shown, never to act on: the server cuts what is too long for a notification.
    public var options: [String]
    public var phone: Block.PhoneRequest?

    /// Null when it does not come from the server.
    public init?(category: String, _ info: [AnyHashable: Any]) {
        guard let conversation = info["conversation"] as? String, let message = info["message"] as? String else { return nil }
        self.category = Category(rawValue: category)
        (self.conversation, self.message) = (conversation, message)
        (agent, block, revision) = (info["agent"] as? String, info["block"] as? String, info["rev"] as? Int)
        position = info["position"] as? Int
        options = info["options"] as? [String] ?? []
        phone = (info["phone"] as? [String: Any]).map { request in
            func words(_ key: String) -> String { request[key] as? String ?? "" }  // the server leaves the empty ones out
            return Block.PhoneRequest(
                action: .init(rawValue: words("action")) ?? .unknown, title: words("title"), notes: words("notes"), list: words("list"),
                start: words("start"), end: words("end"), place: words("place"), repeat: words("repeat"), id: words("id"),
                newTitle: words("new_title"))
        }
    }

    /// The same again, for a notification of our own about the same thing.
    public var info: [String: Any] {
        var info: [String: Any] = ["conversation": conversation, "message": message, "options": options]
        (info["agent"], info["block"], info["rev"], info["position"]) = (agent, block, revision, position)
        info["phone"] = phone.map { request in
            ["action": request.action.rawValue, "title": request.title, "notes": request.notes, "list": request.list,
             "start": request.start, "end": request.end, "place": request.place, "repeat": request.repeat ?? "",
             "id": request.id ?? "", "new_title": request.newTitle ?? ""]
        }
        return info
    }
}

extension Notice {
    /// The buttons of a notification, by the identifier that iOS gives back.
    public enum Button: Hashable, Sendable {
        case reply, read, retry, accept, refuse, open
        /// One of `options`, by its place.
        case option(Int)

        public init?(id: String) {
            let known: [Button] = [.reply, .read, .retry, .accept, .refuse, .open]
            let place = id.hasPrefix("option-") ? Int(id.dropFirst("option-".count)) : nil
            guard let button = place.map(Button.option) ?? known.first(where: { $0.id == id }) else { return nil }
            self = button
        }

        public var id: String {
            if case .option(let place) = self { "option-\(place)" } else { "\(self)" }
        }
    }
}

extension DeviceChanges.Push {
    /// Of the app or the extension that runs.
    public init(_ token: Data) {
        self.init(token: token.map { String(format: "%02x", $0) }.joined(), environment: .mine)
    }
}

extension DeviceChanges.Push.Environment {
    static var mine: Self {
        #if targetEnvironment(simulator)
        .development  // signed for nobody
        #else
        .init(profile: Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) })
        #endif
    }

    /// Apple has two servers, and a token is only good for one of them: the one that the app was signed for. `profile` is its
    /// `embedded.mobileprovision`. An app from the App Store has none.
    public init(profile: Data?) {
        struct Profile: Decodable {
            struct Rights: Decodable {
                var environment: String?
                enum CodingKeys: String, CodingKey { case environment = "aps-environment" }
            }
            var rights: Rights
            enum CodingKeys: String, CodingKey { case rights = "Entitlements" }
        }
        // The profile is signed: the list is in the middle of it, in clear.
        guard let profile, let start = profile.firstRange(of: Data("<?xml".utf8)), let end = profile.firstRange(of: Data("</plist>".utf8)),
              start.lowerBound < end.lowerBound,
              let read = try? PropertyListDecoder().decode(Profile.self, from: profile[start.lowerBound..<end.upperBound]) else {
            self = .production
            return
        }
        self = read.rights.environment == "development" ? .development : .production
    }
}
