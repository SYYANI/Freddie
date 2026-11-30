import Foundation

enum ResearchAgentPreferences {
    /// Optional dedicated model slot for the Research Agent; falls back to the Reading Assistant model when unset.
    static let modelProfileIDKey = "ReadPaper.Agent.ModelProfileID"
    /// Last opened thread ID restored across launches.
    static let selectedThreadIDKey = "ReadPaper.Agent.SelectedThreadID"
    /// Whether the Research Agent may invoke server-side web search when library evidence is insufficient.
    static let externalSearchEnabledKey = "ReadPaper.Agent.ExternalSearchEnabled"

    /// Off unless the reader turns it on for the agent. It does not follow the reading
    /// assistant's setting: the agent sends far more of the reader's own material (notes,
    /// highlights, draft paragraphs), which a searching model may put into its web queries.
    static func isExternalSearchEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: externalSearchEnabledKey)
    }
}
