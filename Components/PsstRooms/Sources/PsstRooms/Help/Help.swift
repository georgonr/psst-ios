// PSST (R-2701-UX C/H): help in the app. The content lives on the web (https://psst.pro/docs/<sk|en>/<slug>); the app
// only lists the topics and opens the pages, so no text is duplicated. <lang> = sk when the UI is Slovak, else en.
import SwiftUI

public enum PsstHelp {
    public static let baseURL = "https://psst.pro/docs/"

    /// The topics in the order of the spec table.
    public static let topics: [String] = [
        "first-steps", "account", "verification", "chats", "groups", "channels", "communities", "threads",
        "walkie-talkie", "calls", "round-video", "screen-protection", "welcome", "lora", "notifications", "desktop-web",
        "install", "privacy", "faq", "changelog"
    ]

    /// `sk` when the UI (this package's strings) is Slovak, else `en`.
    public static func language(_ uiLanguage: String = PsstPlural.currentLanguage) -> String {
        uiLanguage.hasPrefix("sk") ? "sk" : "en"
    }

    /// The documentation index, `https://psst.pro/docs/<lang>/`.
    public static func indexURL(language: String = language()) -> URL {
        URL(string: "\(baseURL)\(language)/")!
    }

    /// A topic page, `https://psst.pro/docs/<lang>/<slug>`.
    public static func url(topic slug: String, language: String = language()) -> URL {
        URL(string: "\(baseURL)\(language)/\(slug)")!
    }

    /// The localized title of a topic (keys `help_topic_<slug with _>`).
    public static func title(topic slug: String) -> String {
        roomsTr(titleKey(topic: slug))
    }

    static func titleKey(topic slug: String) -> String {
        "help_topic_" + slug.replacingOccurrences(of: "-", with: "_")
    }
}

/// „Pomocník“: the topic list; a tap opens the web page (through `openURL`, i.e. the system browser).
public struct PsstHelpTopicsView: View {
    @Environment(\.openURL) private var openURL

    public init() { }

    public var body: some View {
        List {
            Section {
                ForEach(PsstHelp.topics, id: \.self) { slug in
                    Button {
                        openURL(PsstHelp.url(topic: slug))
                    } label: {
                        HStack {
                            Text(PsstHelp.title(topic: slug))
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            Section {
                Button {
                    openURL(PsstHelp.indexURL())
                } label: {
                    Label(roomsTr("help_documentation"), systemImage: "book")
                }
            }
        }
        .navigationTitle(roomsTr("help_title"))
    }
}

/// The small „Viac v pomocníkovi“ link of an empty state.
public struct PsstHelpLink: View {
    @Environment(\.openURL) private var openURL
    let slug: String
    let title: String

    public init(topic slug: String, title: String = roomsTr("help_more")) {
        self.slug = slug
        self.title = title
    }

    public var body: some View {
        Button(title) {
            openURL(PsstHelp.url(topic: slug))
        }
        .font(.footnote)
    }
}

/// PSST (R-2701-UX B5): the empty state of the thread list, with the „Viac v pomocníkovi“ link.
public struct PsstThreadsEmptyState: View {
    public init() { }

    public var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(roomsTr("threads_empty"))
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            PsstHelpLink(topic: "threads")
        }
        .padding(24)
        .frame(maxWidth: 480)
    }
}
