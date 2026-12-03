import Foundation
import DarvisCore

public struct WeatherReport: Sendable, Equatable {
    public struct Day: Sendable, Equatable {
        public var date: String
        public var code: Int?
        public var high: Double
        public var low: Double
        public var rainChance: Int?
    }
    public var place: String
    public var temperature: Double
    public var apparent: Double
    public var precipitation: Double
    public var code: Int
    public var today: Day
    public var tomorrow: Day?
    public var localTime: String? = nil
    public var rainFrom: String? = nil
    public var hourlyChecked = false

    public var json: String {
        func day(_ day: Day) -> [String: Any] {
            var value: [String: Any] = ["date": day.date, "high_c": day.high, "low_c": day.low]
            if let code = day.code { value["condition"] = Weather.label(code).noun }
            if let rain = day.rainChance { value["rain_chance_pct"] = rain }
            return value
        }
        var value: [String: Any] = ["source": "Open-Meteo", "place": place, "today": day(today),
                                    "now": ["temperature_c": temperature, "feels_like_c": apparent,
                                            "precipitation_mm": precipitation, "condition": Weather.label(code).noun]]
        if let tomorrow { value["tomorrow"] = day(tomorrow) }
        if let localTime { value["local_time"] = localTime }
        if hourlyChecked { value["rain_likely_from"] = rainFrom ?? "none in the next 24 hours" }
        let data = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

public enum Weather {
    public static let defaultCityKey = "darvis.weather.defaultCity"
    public typealias Lookup = @Sendable (String) async throws -> WeatherReport
    package struct Place: Sendable, Equatable { package let name: String; package let latitude: Double; package let longitude: Double }

    private static let places: [(name: String, aliases: [String], latitude: Double, longitude: Double)] = [
        ("서울", ["서울", "서울시", "서울특별시", "seoul"], 37.5665, 126.9780), ("부산", ["부산", "부산시", "부산광역시", "busan"], 35.1796, 129.0756),
        ("인천", ["인천", "인천시", "인천광역시"], 37.4563, 126.7052), ("대구", ["대구", "대구시", "대구광역시"], 35.8714, 128.6014),
        ("대전", ["대전", "대전시", "대전광역시"], 36.3504, 127.3845), ("광주", ["광주", "광주시", "광주광역시"], 35.1595, 126.8526),
        ("울산", ["울산", "울산시", "울산광역시"], 35.5384, 129.3114), ("세종", ["세종", "세종시"], 36.4800, 127.2890),
        ("수원", ["수원", "수원시"], 37.2636, 127.0286), ("성남", ["성남", "성남시"], 37.4200, 127.1267),
        ("분당", ["분당", "bundang"], 37.3827, 127.1189), ("판교", ["판교", "pangyo"], 37.3947, 127.1112),
        ("강남", ["강남", "강남구", "gangnam"], 37.4979, 127.0276), ("용인", ["용인", "용인시"], 37.2411, 127.1776),
        ("고양", ["고양", "고양시", "일산"], 37.6584, 126.8320), ("제주", ["제주", "제주시", "제주도"], 33.4996, 126.5312),
        ("서귀포", ["서귀포", "서귀포시"], 33.2541, 126.5601), ("강릉", ["강릉", "강릉시"], 37.7519, 128.8761),
        ("춘천", ["춘천", "춘천시"], 37.8813, 127.7298), ("속초", ["속초", "속초시"], 38.2070, 128.5918),
        ("원주", ["원주", "원주시"], 37.3422, 127.9202), ("청주", ["청주", "청주시"], 36.6424, 127.4890),
        ("천안", ["천안", "천안시"], 36.8151, 127.1139), ("전주", ["전주", "전주시"], 35.8242, 127.1480),
        ("여수", ["여수", "여수시"], 34.7604, 127.6622), ("포항", ["포항", "포항시"], 36.0190, 129.3435),
        ("경주", ["경주", "경주시"], 35.8562, 129.2247), ("창원", ["창원", "창원시"], 35.2281, 128.6811),
        ("도쿄", ["도쿄", "동경"], 35.6762, 139.6503), ("오사카", ["오사카"], 34.6937, 135.5023),
        ("후쿠오카", ["후쿠오카"], 33.5904, 130.4017), ("베이징", ["베이징", "북경"], 39.9042, 116.4074),
        ("상하이", ["상하이", "상해"], 31.2304, 121.4737), ("홍콩", ["홍콩"], 22.3193, 114.1694),
        ("타이베이", ["타이베이", "대만"], 25.0330, 121.5654), ("싱가포르", ["싱가포르"], 1.3521, 103.8198),
        ("방콕", ["방콕"], 13.7563, 100.5018), ("다낭", ["다낭"], 16.0544, 108.2022),
        ("뉴욕", ["뉴욕"], 40.7128, -74.0060), ("로스앤젤레스", ["로스앤젤레스", "엘에이", "la"], 34.0522, -118.2437),
        ("샌프란시스코", ["샌프란시스코"], 37.7749, -122.4194), ("런던", ["런던"], 51.5074, -0.1278),
        ("파리", ["파리"], 48.8566, 2.3522), ("시드니", ["시드니"], -33.8688, 151.2093)
    ]

    public static func report(for location: String) async throws -> WeatherReport {
        let place = try await resolve(location)
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [.init(name: "latitude", value: String(format: "%.4f", place.latitude)),
                                 .init(name: "longitude", value: String(format: "%.4f", place.longitude)),
                                 .init(name: "current", value: "temperature_2m,apparent_temperature,precipitation,weather_code"),
                                 .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max"),
                                 .init(name: "hourly", value: "precipitation_probability"), .init(name: "forecast_hours", value: "24"),
                                 .init(name: "forecast_days", value: "2"), .init(name: "timezone", value: "auto")]
        return try parse(try await fetch(components.url!), place: place.name)
    }

    package static func knownPlace(_ name: String) -> Place? {
        let key = name.precomposedStringWithCanonicalMapping.lowercased().replacingOccurrences(of: " ", with: "")
        guard let entry = places.first(where: { $0.aliases.contains(key) }) else { return nil }
        return Place(name: entry.name, latitude: entry.latitude, longitude: entry.longitude)
    }

    private static func resolve(_ location: String) async throws -> Place {
        var name = location.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = UserDefaults.standard.string(forKey: defaultCityKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        if name.isEmpty { name = "서울" }
        guard name.utf8.count <= 100, name.rangeOfCharacter(from: .controlCharacters) == nil else { throw DarvisError.invalidRequest }
        if let known = knownPlace(name) { return known }
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        components.queryItems = [.init(name: "name", value: name), .init(name: "language", value: "ko"), .init(name: "count", value: "10")]
        return try bestPlace(try await fetch(components.url!), query: name)
    }

    private static func fetch(_ url: URL) async throws -> Data {
        try await PublicSourceNetwork.validate(url)
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await ResearchHTTP.data(request, limit: 64_000, timeout: 6)
    }

    package static func bestPlace(_ data: Data, query: String) throws -> Place {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw unreadable }
        let candidates = (root["results"] as? [[String: Any]] ?? []).compactMap { result -> (Place, Int)? in
            guard let name = result["name"] as? String, !name.isEmpty, name.utf8.count <= 200,
                  let latitude = number(result["latitude"]), let longitude = number(result["longitude"]),
                  let population = (result["population"] as? NSNumber)?.intValue, population >= 1_000 else { return nil }
            return (Place(name: name, latitude: latitude, longitude: longitude), population)
        }
        guard let best = candidates.max(by: { $0.1 < $1.1 }) else {
            throw DarvisError.unsupported("‘\(query)’ 위치를 찾지 못했어요. 영어 도시 이름(예: Busan)으로 다시 찾아 주세요.") // copy:prompt
        }
        return best.0
    }

    public static func parse(_ data: Data, place: String) throws -> WeatherReport {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let current = root["current"] as? [String: Any], let daily = root["daily"] as? [String: Any],
              let temperature = number(current["temperature_2m"]), let apparent = number(current["apparent_temperature"]),
              let code = (current["weather_code"] as? NSNumber)?.intValue,
              let dates = daily["time"] as? [String], let highs = daily["temperature_2m_max"] as? [Any],
              let lows = daily["temperature_2m_min"] as? [Any] else { throw unreadable }
        let codes = daily["weather_code"] as? [Any] ?? [], chances = daily["precipitation_probability_max"] as? [Any] ?? []
        func day(_ index: Int) -> WeatherReport.Day? {
            guard index < dates.count, index < highs.count, index < lows.count,
                  let high = number(highs[index]), let low = number(lows[index]) else { return nil }
            return .init(date: dates[index], code: index < codes.count ? (codes[index] as? NSNumber)?.intValue : nil,
                         high: high, low: low, rainChance: index < chances.count ? (chances[index] as? NSNumber)?.intValue : nil)
        }
        guard let today = day(0) else { throw unreadable }
        var report = WeatherReport(place: place, temperature: temperature, apparent: apparent,
                                   precipitation: number(current["precipitation"]) ?? 0, code: code, today: today, tomorrow: day(1))
        report.localTime = current["time"] as? String
        if let hourly = root["hourly"] as? [String: Any], let times = hourly["time"] as? [String],
           let hourChances = hourly["precipitation_probability"] as? [Any], !times.isEmpty {
            let start = String((report.localTime ?? "").prefix(13))
            report.hourlyChecked = true
            report.rainFrom = zip(times, hourChances).prefix(24).first { time, chance in
                String(time.prefix(13)) >= start && ((chance as? NSNumber)?.intValue ?? 0) >= 50
            }?.0
        }
        return report
    }

    public static func label(_ code: Int) -> (noun: String, sentence: String) {
        switch code {
        case 0: return ("맑음", "맑아요")
        case 1: return ("대체로 맑음", "대체로 맑아요")
        case 2: return ("구름 조금", "구름이 조금 있어요")
        case 3: return ("흐림", "흐려요")
        case 45, 48: return ("안개", "안개가 꼈어요")
        case 51, 53, 55: return ("이슬비", "이슬비가 내려요")
        case 56, 57: return ("어는 이슬비", "어는 이슬비가 내려요")
        case 61: return ("약한 비", "약한 비가 와요")
        case 63: return ("비", "비가 와요")
        case 65: return ("강한 비", "비가 많이 와요")
        case 66, 67: return ("어는 비", "어는 비가 와요")
        case 71: return ("약한 눈", "눈이 조금 와요")
        case 73: return ("눈", "눈이 와요")
        case 75: return ("많은 눈", "눈이 많이 와요")
        case 77: return ("싸락눈", "싸락눈이 와요")
        case 80, 81, 82: return ("소나기", "소나기가 와요")
        case 85, 86: return ("소낙눈", "소낙눈이 와요")
        case 95: return ("뇌우", "천둥번개가 쳐요")
        case 96, 99: return ("우박을 동반한 뇌우", "우박과 천둥번개가 있어요")
        default: return ("알 수 없는 날씨", "날씨 상태는 확인하지 못했어요")
        }
    }

    public static func sentence(_ report: WeatherReport, tomorrow: Bool, roll: Int = Int.random(in: 0..<3)) -> String? {
        let hour = report.localTime.flatMap { Int($0.dropFirst(11).prefix(2)) } ?? Calendar.current.component(.hour, from: Date())
        var parts: [String] = []
        if tomorrow {
            guard let day = report.tomorrow else { return nil }
            parts.append("내일 \(topic(report.place)) \(sky(day.code))\(feel((day.high + day.low) / 2)), 아침 \(whole(day.low))에 낮 \(whole(day.high))예요.")
            if let from = report.rainFrom, from.hasPrefix(day.date) { parts.append("\(clock(from, today: report.today.date))부터 비 소식이 있으니 우산 챙기세요.") }
            else { parts.append(contentsOf: umbrella(day.rainChance, feelsLike: day.high, dayWord: "내일", roll: roll)) }
            return parts.joined(separator: " ")
        }
        let raining = [51...67, 80...82, 95...99].contains { $0.contains(report.code) }
        parts.append("\(topic(report.place)) \(sky(report.code))\(feel(report.apparent)), 지금 \(whole(report.temperature))예요.")
        if hour < 5 { parts.append("낮엔 \(whole(report.today.high))까지 올라요.") }
        else if hour < 14, report.today.high - report.temperature >= 2 { parts.append("오후엔 \(whole(report.today.high))까지 올라요.") }
        else if hour >= 18, let next = report.tomorrow { parts.append("내일 아침은 \(whole(next.low)), 낮엔 \(whole(next.high))예요.") }
        if let from = report.rainFrom {
            if raining { parts.append("우산 꼭 챙기세요.") }
            else if from.prefix(13) == (report.localTime ?? "").prefix(13) { parts.append("곧 비가 올 것 같으니 우산 챙기세요.") }
            else { parts.append("\(clock(from, today: report.today.date))부터 비 소식이 있으니 우산 챙기세요.") }
        } else if raining {
            parts.append("우산 챙기세요.")
        } else {
            let chance = report.hourlyChecked ? 0 : (hour >= 18 ? report.tomorrow?.rainChance : report.today.rainChance)
            parts.append(contentsOf: umbrella(chance, feelsLike: report.apparent, dayWord: hour >= 18 ? "내일" : "오늘", roll: roll))
        }
        return parts.joined(separator: " ")
    }

    private static func umbrella(_ chance: Int?, feelsLike: Double, dayWord: String, roll: Int) -> [String] {
        if let chance, chance >= 50 { return ["비 올 확률이 \(chance)%라 우산 챙기세요."] }
        if let chance, chance >= 20 { return ["비 올 확률은 \(chance)%예요."] }
        switch roll {
        case 0 where feelsLike < 12: return ["겉옷은 협상 불가예요."]
        case 0 where feelsLike >= 27: return ["시원한 물 한 병이면 \(dayWord)은 이긴 거예요."]
        case 0: return ["우산은 \(dayWord) 쉬는 날이에요."]
        case 1: return ["비 소식은 없어요."]
        default: return []
        }
    }

    private static func sky(_ code: Int?) -> String {
        switch code {
        case 0, 1: return "맑고 "
        case 2: return "구름이 조금 끼고 "
        case 3: return "흐리고 "
        case 45, 48: return "안개가 끼고 "
        case 51, 53, 55, 56, 57: return "이슬비가 내리고 "
        case 61, 63, 65, 66, 67, 80, 81, 82: return "비가 오고 "
        case 71, 73, 75, 77, 85, 86: return "눈이 오고 "
        case 95, 96, 99: return "천둥번개가 치고 "
        default: return ""
        }
    }

    private static func feel(_ celsius: Double) -> String {
        switch celsius {
        case ..<5: return "추워요"
        case ..<12: return "쌀쌀해요"
        case ..<20: return "선선해요"
        case ..<27: return "딱 좋아요"
        case ..<31: return "더워요"
        default: return "푹푹 쪄요"
        }
    }

    private static func clock(_ time: String, today: String) -> String {
        guard let hour = Int(time.dropFirst(11).prefix(2)) else { return "곧" }
        let day = time.hasPrefix(today) ? "" : "내일 "
        switch hour {
        case 0: return day + "자정쯤"
        case 1..<6: return day + "새벽 \(hour)시쯤"
        case 6..<12: return day + "오전 \(hour)시쯤"
        case 12: return day + "낮 12시쯤"
        case 13..<18: return day + "오후 \(hour - 12)시쯤"
        case 18..<21: return day + "저녁 \(hour - 12)시쯤"
        default: return day + "밤 \(hour - 12)시쯤"
        }
    }

    public static func question(_ prompt: String) -> (location: String, tomorrow: Bool)? {
        let text = prompt.precomposedStringWithCanonicalMapping.lowercased()
            .replacingOccurrences(of: #"[?？!！.~…]+"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty, text.count <= 60 else { return nil }
        let tomorrow = text.range(of: #"내일|tomorrow"#, options: .regularExpression) != nil
        let english = [#"^(?:what(?:'s| is| will be)? (?:the )?|how(?:'s| is)? (?:the )?)?(?:weather|temperature)(?: like)?(?: (?:in|for|at) (.+?))?(?: (?:today|tomorrow|now|right now))?$"#,
                       #"^(?:(?:is it|will it)(?: going to)? rain(?:ing)?|do i need an umbrella)(?: (?:in|at) (.+?))?(?: (?:today|tomorrow|now))?$"#]
        for pattern in english {
            guard let groups = capture(pattern, text) else { continue }
            let place = groups.trimmingCharacters(in: .whitespaces)
            guard place.isEmpty || place.range(of: #"^[a-z][a-z .'-]{0,40}$"#, options: .regularExpression) != nil,
                  !["today", "tomorrow", "now"].contains(place) else { return nil }
            return (place, tomorrow)
        }
        let explicit = [#"(?:날씨|기온)(?:가|는|은)?(?: 좀)?(?: (?:어때|어떤가|어떤지 알려 ?줘|어떻게 돼|어떻게 되나|어떨까|알려 ?줘|알려 ?주세요|알려줄래|말해 ?줘|몇 ?도야|몇 ?도))?"#]
        let implied = [#"몇 ?도(?:야|예|에|래|니|지|일까)?"#,
                       #"비(?:가)? ?(?:와|오나|오니|올까|온대|오려나|내려|내리나|내릴까|소식 있어)"#,
                       #"우산 (?:챙겨야|가져가야|필요해|필요할까|있어야)(?: (?:해|할까|돼|하나))?"#,
                       #"(?:추워|더워|춥나|덥나|추울까|더울까|춥니|덥니)"#]
        for (patterns, open) in [(explicit, true), (implied, false)] {
            for core in patterns {
                guard let prefix = capture("^(.*?) ?(?:" + core + ")(?:요)?$", text) else { continue }
                guard let location = place(in: prefix) else { return nil }
                guard open || location.isEmpty || knownPlace(location) != nil else { return nil }
                return (location, tomorrow)
            }
        }
        return nil
    }

    private static func place(in prefix: String) -> String? {
        guard prefix.range(of: #"앱|app|번역|translate|영어|한국어|검색|노래|추천|뉴스|시를|이메일|메일"#, options: .regularExpression) == nil else { return nil }
        let skipped = #"^(?:오늘|내일|지금|현재|밤|아침|저녁|오후|오전|이번 ?주|주말|today|tomorrow|now|밖|밖에|밖은|바깥|바깥은|여기|여기는|이곳|우리|동네|너무|좀|진짜|많이|엄청|되게)(?:은|는|의|도)?$"#
        var words = prefix.split(separator: " ").map(String.init).filter { $0.range(of: skipped, options: .regularExpression) == nil }
        guard words.count <= 2 else { return nil }
        if var last = words.popLast() {
            if last.count > 2, let range = last.range(of: #"(?:의|에|에서|은|는|이|가)$"#, options: .regularExpression) { last.removeSubrange(range) }
            words.append(last)
        }
        let location = words.joined(separator: " ")
        guard location.isEmpty || location.range(of: #"^[가-힣a-z][가-힣a-z .'-]{0,30}$"#, options: .regularExpression) != nil else { return nil }
        return location
    }

    private static func capture(_ pattern: String, _ text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        guard match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text) else { return "" }
        return String(text[range])
    }

    private static func topic(_ place: String) -> String {
        guard let last = place.unicodeScalars.last, (0xAC00...0xD7A3).contains(last.value) else { return "\(place) 날씨는" }
        return place + ((last.value - 0xAC00) % 28 == 0 ? "는" : "은")
    }

    private static func whole(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return rounded < 0 ? "영하 \(-rounded)도" : "\(rounded)도"
    }

    private static func number(_ value: Any?) -> Double? {
        guard let value = (value as? NSNumber)?.doubleValue, value.isFinite else { return nil }
        return value
    }

    private static var unreadable: DarvisError { .unsupported("날씨 정보를 읽지 못했어요. 잠시 후 다시 물어봐 주세요.") }
}
