import Foundation
import DarvisCore

let arguments = Array(CommandLine.arguments.dropFirst())
let output = await LocalAsk.main(arguments, socket: LocalAsk.socketPath())
if LocalAsk.wantsJSON(arguments) {
    print(output.json)
} else {
    let text = output.lines.joined(separator: "\n")
    if output.outcome == .done || output.outcome == .waitingOnPerson { print(text) }
    else { FileHandle.standardError.write(Data((text + "\n").utf8)) }
}
exit(output.outcome.rawValue)
