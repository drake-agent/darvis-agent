import Foundation
import DarvisChrome

guard CommandLine.arguments.count == 2,
      CommandLine.arguments[1].range(of: #"^chrome-extension://[a-p]{32}/$"#, options: .regularExpression) != nil else {
    exit(1)
}
var portName = ChromeTabReader.portName
if let override = ProcessInfo.processInfo.environment["DARVIS_CHROME_PORT"],
   override.range(of: #"^app\.darvis\.chrome\.[A-Za-z0-9._-]{1,64}$"#, options: .regularExpression) != nil {
    portName = override
}
do { try ChromeNativeBridge().run(portName: portName) }
catch {
    FileHandle.standardError.write(Data("Darvis Chrome connection could not start.\n".utf8))
    exit(1)
}
