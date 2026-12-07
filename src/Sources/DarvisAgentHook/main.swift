import Foundation
import DarvisCore

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "decide": exit(AgentInbox.runDecide(Array(arguments.dropFirst())))
case "ask": exit(AgentInbox.runAsk(Array(arguments.dropFirst())))
case "done": exit(AgentInbox.runDone(Array(arguments.dropFirst())))
default:
    AgentInbox.runHook(arguments)
    exit(0)
}
