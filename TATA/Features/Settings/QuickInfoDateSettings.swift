import SwiftUI

private enum DateOrder: String, CaseIterable {
    case yearFirst = "Year, Month, Day"
    case monthFirst = "Month, Day, Year"
    case dayFirst = "Day, Month, Year"

    func fields(includeYear: Bool, month: String) -> [String] {
        let fields: [String]
        switch self {
        case .yearFirst: fields = ["yyyy", month, "dd"]
        case .monthFirst: fields = [month, "dd", "yyyy"]
        case .dayFirst: fields = ["dd", month, "yyyy"]
        }
        return fields.filter { includeYear || $0 != "yyyy" }
    }
}

struct SystemQuickInfoFormat {
    private let full: DateFormatter
    private let partial: DateFormatter

    init(locale: Locale? = nil) {
        let formatter = DateFormatter()
        if let locale { formatter.locale = locale }
        formatter.dateStyle = .short
        full = formatter

        let short = DateFormatter()
        if let locale { short.locale = locale }
        // Preserve the user's separators, field order and padding when hiding the year.
        let pattern = formatter.dateFormat ?? ""
        let withoutYear = pattern.replacingOccurrences(
            of: #"^[^MdL]*[yY]+[^MdL]*|[^MdL]*[yY]+[^MdL]*$"#, with: "", options: .regularExpression)
        if withoutYear.contains("d") && (withoutYear.contains("M") || withoutYear.contains("L")) {
            short.dateFormat = withoutYear
        } else {
            short.setLocalizedDateFormatFromTemplate("Md")
        }
        partial = short
    }

    func string(from date: Date, showsCurrentYear: Bool, now: Date = .now) -> String {
        let includeYear = showsCurrentYear || !full.calendar.isDate(date, equalTo: now, toGranularity: .year)
        return (includeYear ? full : partial).string(from: date)
    }
}

extension EnvironmentValues {
    @Entry var systemQuickInfoFormat = SystemQuickInfoFormat()
}

struct SystemQuickInfoFormatObserver: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @State private var format = SystemQuickInfoFormat()

    func body(content: Content) -> some View {
        content
            .environment(\.systemQuickInfoFormat, format)
            .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in
                format = SystemQuickInfoFormat()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { format = SystemQuickInfoFormat() }
            }
    }
}

struct QuickInfoDatePreferences: DynamicProperty {
    @Environment(\.systemQuickInfoFormat) private var systemFormat
    @AppStorage("quickInfoDateUsesSystem") var usesSystem = true
    @AppStorage("quickInfoDateOrder") fileprivate var order = DateOrder.yearFirst
    @AppStorage("quickInfoDateSeparator") var separator = "-"
    @AppStorage("quickInfoAbbreviateMonth") var abbreviateMonth = false
    @AppStorage("quickInfoShowCurrentYear") var showCurrentYear = false
    @AppStorage("quickInfoShowTime") var showTime = false

    func display(_ date: Date) -> String {
        let dateText = usesSystem
            ? systemFormat.string(from: date, showsCurrentYear: showCurrentYear)
            : customDate(date)
        guard showTime else { return dateText }

        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return "\(dateText) \(formatter.string(from: date))"
    }

    private func customDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        if abbreviateMonth {
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
        }
        let includeYear = showCurrentYear || !formatter.calendar.isDate(date, equalTo: .now, toGranularity: .year)
        if abbreviateMonth {
            formatter.dateFormat = includeYear ? "MMM d, yyyy" : "MMM d"
            return formatter.string(from: date)
        }
        formatter.dateFormat = order.fields(includeYear: includeYear, month: "MM").joined(separator: separator)
        return formatter.string(from: date)
    }
}

struct QuickInfoSettings: View {
    @AppStorage(MediaInfoOverlay.preferenceKey) private var showQuickInfo = true
    private var visibility = QuickInfoVisibility()

    var body: some View {
        Form {
            Section {
                Toggle("Show Quick Info", isOn: $showQuickInfo)
            }
            if showQuickInfo {
                Section("Preview") {
                    QuickInfoPreview()
                }
                Section("Visible Information") {
                    Toggle("Date", isOn: visibility.$date)
                    Toggle("File Size and Format", isOn: visibility.$fileDetails)
                    Toggle("Muted Status", isOn: visibility.$mutedStatus)
                    Toggle("Albums", isOn: visibility.$albums)
                }
                if visibility.date {
                    QuickInfoDateFormatSection()
                }
            }
        }
        .navigationTitle("Quick Info")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct QuickInfoDateFormatSection: View {
    private var preferences = QuickInfoDatePreferences()

    var body: some View {
        Section("Date & Time") {
            Picker("Date Format", selection: preferences.$usesSystem) {
                Text("System").tag(true)
                Text("Custom").tag(false)
            }
            if !preferences.usesSystem {
                Toggle("Use Abbreviated Month Names", isOn: preferences.$abbreviateMonth)
                if !preferences.abbreviateMonth {
                    Picker("Date Order", selection: preferences.$order) {
                        ForEach(DateOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Separator", selection: preferences.$separator) {
                        ForEach(["-", "/", "."], id: \.self) { Text($0).tag($0) }
                    }
                }
            }
            Toggle("Show Current Year", isOn: preferences.$showCurrentYear)
            Toggle("Show Time", isOn: preferences.$showTime)
        }
    }
}

private struct QuickInfoPreview: View {
    private var preferences = QuickInfoDatePreferences()
    private var visibility = QuickInfoVisibility()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var labels: [String] {
        var result: [String] = []
        if visibility.date { result.append(preferences.display(.now)) }
        if visibility.fileDetails { result.append("12.4 MB HEIC") }
        if visibility.mutedStatus { result.append("Muted") }
        if visibility.albums { result.append("Favorites") }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if labels.isEmpty {
                Text("Enable an item below to preview Quick Info.")
                    .foregroundStyle(.secondary)
            }
            ForEach(labels, id: \.self) { label in
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(uiColor: .systemGray).opacity(0.55), in: Capsule())
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: labels)
        .padding(.vertical, 6)
    }
}
