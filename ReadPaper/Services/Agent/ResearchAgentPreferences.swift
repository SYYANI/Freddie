import Foundation

enum ResearchAgentPreferences {
    /// Optional dedicated model slot for the Research Agent; falls back to the Reading Assistant model when unset.
    static let modelProfileIDKey = "ReadPaper.Agent.ModelProfileID"
    /// Last opened thread ID restored across launches.
    static let selectedThreadIDKey = "ReadPaper.Agent.SelectedThreadID"
    /// Whether the Research Agent may invoke server-side web search when library evidence is insufficient.
    static let externalSearchEnabledKey = "ReadPaper.Agent.ExternalSearchEnabled"

    static func isExternalSearchEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        if let explicit = defaults.object(forKey: externalSearchEnabledKey) as? Bool {
            return explicit
        }
        return defaults.bool(forKey: SelectionAssistantPreferences.externalSearchEnabledKey)
    }
}
