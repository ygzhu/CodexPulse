import Foundation

enum AppLanguage: String, CaseIterable {
    case chinese = "zh-CN"
    case english = "en"

    var name: String {
        switch self {
        case .chinese: "简体中文"
        case .english: "English"
        }
    }

    var locale: Locale {
        Locale(identifier: self == .english ? "en_US" : "zh_CN")
    }

    func text(_ chinese: String, _ english: String) -> String {
        self == .english ? english : chinese
    }

    func dateAndTime(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale))
    }

    func sampleTime(_ timestamp: Int) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        return date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute().locale(locale))
    }
}

// Keep asynchronous status messages in both languages until the view displays them.
struct AppMessage: Equatable {
    let chinese: String
    let english: String

    init(_ chinese: String, _ english: String) {
        self.chinese = chinese
        self.english = english
    }

    func text(in language: AppLanguage) -> String {
        language.text(chinese, english)
    }
}
