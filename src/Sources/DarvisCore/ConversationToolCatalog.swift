import Foundation

public struct ConversationToolSpec: Sendable, Equatable {
    public enum Group: Sendable { case shared, computer, settings, routine, trigger, wait, goal, darvisSelf, own }
    public enum Screen: Sendable { case none, looks, acts }
    public enum Undo: Sendable { case reversible, irreversible, whenGated }

    public let name: String
    public let group: Group
    public let screen: Screen
    public let chip: String?
    public let undo: Undo

    init(_ name: String, _ group: Group, screen: Screen = .none, chip: String? = nil, undo: Undo = .reversible) {
        self.name = name; self.group = group; self.screen = screen; self.chip = chip; self.undo = undo
    }
}

public enum ConversationToolCatalog {
    static let looking = "화면 보는 중", searching = "검색 중", clicking = "클릭 중", typing = "입력 중",
               scrolling = "스크롤 중", opening = "앱 여는 중"

    public static let all: [ConversationToolSpec] = [
        .init("get_weather", .shared, chip: searching),
        .init("read_page", .shared, chip: searching),
        .init("open_app", .shared, screen: .acts, chip: opening),
        .init("open_in_browser", .shared, screen: .acts, chip: opening),
        .init("calculate", .shared),
        .init("current_apps", .shared),
        .init("hide_app", .shared),
        .init("read_chrome_tab", .shared, chip: looking),
        .init("textedit_new_document", .shared, chip: opening),
        .init("textedit_write", .shared, chip: typing, undo: .irreversible),
        .init("remember", .shared),
        .init("forget", .shared, undo: .irreversible),
        .init("recall", .shared, chip: searching),
        .init("arrange_windows", .shared),
        .init("start_mission", .shared),
        .init("dasks_turns", .shared),
        .init("dasks_status", .shared, chip: searching),
        .init("dasks_ready", .shared, chip: searching),
        .init("dasks_doing", .shared, chip: searching),
        .init("dasks_create_card", .shared, undo: .irreversible),
        .init(DasksSteerDraft.toolName, .shared, undo: .irreversible),
        .init(DasksStopDraft.toolName, .shared, undo: .irreversible),
        .init(DasksPriorityDraft.toolName, .shared, undo: .irreversible),
        .init(DasksHandoffDraft.toolName, .shared, undo: .irreversible),

        .init("look_at_screen", .computer, screen: .looks, chip: looking),
        .init("point_at", .computer, screen: .looks, chip: looking),
        .init("click", .computer, screen: .acts, chip: clicking, undo: .whenGated),
        .init("type_text", .computer, screen: .acts, chip: typing, undo: .whenGated),
        .init("press_key", .computer, screen: .acts, chip: typing, undo: .whenGated),
        .init("open_any_app", .computer, screen: .acts, chip: opening),
        .init("read_screen_text", .computer, screen: .looks, chip: looking),
        .init("read_lines", .computer, screen: .looks, chip: looking),
        .init("scroll", .computer, screen: .acts, chip: scrolling),
        .init("list_elements", .computer),
        .init("press_element", .computer, screen: .acts, undo: .whenGated),
        .init("set_element_value", .computer, screen: .acts, chip: typing, undo: .whenGated),
        .init("wait_for_element", .computer, screen: .looks, chip: looking),
        .init("calendar_events", .computer),
        .init("create_event", .computer, undo: .irreversible),
        .init("media_control", .computer),
        .init("find_files", .computer),
        .init("open_file", .computer, screen: .acts),

        .init("change_setting", .settings, undo: .irreversible),
        .init("undo_setting", .settings, undo: .irreversible),
        .init("setting_options", .settings),

        .init("create_routine", .routine),
        .init("list_routines", .routine),
        .init("pause_routine", .routine),
        .init("resume_routine", .routine),
        .init("delete_routine", .routine, undo: .irreversible),
        .init("list_playbooks", .routine),
        .init("adopt_playbook", .routine),

        .init("create_trigger", .trigger),
        .init("list_triggers", .trigger),
        .init("pause_trigger", .trigger),
        .init("resume_trigger", .trigger),
        .init("delete_trigger", .trigger, undo: .irreversible),

        .init("await_event", .wait),
        .init("list_waits", .wait),
        .init("close_wait", .wait),

        .init("create_goal", .goal),
        .init("list_goals", .goal),
        .init("update_goal", .goal),

        .init("darvis_self_status", .darvisSelf),
        .init("darvis_self_models", .darvisSelf),
        .init("darvis_self_new_generation", .darvisSelf),
        .init("darvis_self_instructions", .darvisSelf),

        .init("set_plan", .own),
        .init("live_page", .own, undo: .whenGated),
        .init(DasksBatchTriageDraft.toolName, .own, undo: .irreversible),
        .init(dispatchCoding, .own, undo: .irreversible),
        .init(CodingStatusFilter.toolName, .own, chip: searching),
        .init(CodingFollowUpDraft.toolName, .own, undo: .irreversible),
        .init(CodingStopDraft.toolName, .own, undo: .irreversible),
        .init(CodingHandoffDraft.toolName, .own, undo: .irreversible),
        .init(GrokBotConstants.t3StatusToolName, .own, chip: searching),
        .init(T3CodeDispatchDraft.toolName, .own, undo: .irreversible),
        .init(GrokBotConstants.statusToolName, .own, chip: looking),
        .init(GrokBotSendDraft.toolName, .own, undo: .irreversible),
        .init(canvasDiagram, .own, undo: .reversible),
        .init(compareAgents, .own, undo: .irreversible),
        .init(comparePick, .own, undo: .irreversible),
        .init("pick_variant", .own),
        .init("list_sub_sessions", .own, chip: searching),
        .init("read_sub_session", .own, chip: searching),
        .init("instant_run_start", .own),
        .init("instant_run_status", .own),
        .init("instant_run_resume", .own),
        .init("instant_run_finish", .own, undo: .whenGated)
    ]

    public static let dispatchCoding = "dispatch_coding"
    public static let canvasDiagram = "canvas_diagram"
    public static let compareAgents = "compare_agents"
    public static let comparePick = "compare_pick"

    public static func names(_ group: ConversationToolSpec.Group) -> [String] {
        all.filter { $0.group == group }.map(\.name)
    }

    public static func spec(named name: String) -> ConversationToolSpec? {
        all.first { $0.name == name }
    }

    public static func irreversibleMark(_ tool: String, gated: Bool = true) -> String? {
        switch spec(named: tool)?.undo {
        case .irreversible: tool
        case .whenGated: gated ? tool : nil
        case .reversible, nil: nil
        }
    }
}
