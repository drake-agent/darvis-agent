import Foundation
import DarvisCore

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "decide" { exit(AgentInbox.runDecide(Array(arguments.dropFirst()))) }
AgentInbox.runHook(arguments)
exit(0)
