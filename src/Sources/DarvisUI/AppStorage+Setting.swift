import SwiftUI
import DarvisCore

package extension AppStorage where Value == Bool {
    init(_ setting: Setting<Bool>, store: UserDefaults? = nil) { self.init(wrappedValue: setting.defaultValue, setting.key, store: store) }
}

package extension AppStorage where Value == Double {
    init(_ setting: Setting<Double>, store: UserDefaults? = nil) { self.init(wrappedValue: setting.defaultValue, setting.key, store: store) }
}

package extension AppStorage where Value == Int {
    init(_ setting: Setting<Int>, store: UserDefaults? = nil) { self.init(wrappedValue: setting.defaultValue, setting.key, store: store) }
}

package extension AppStorage where Value == String {
    init(_ setting: Setting<String>, store: UserDefaults? = nil) { self.init(wrappedValue: setting.defaultValue, setting.key, store: store) }
}
