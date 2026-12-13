import SwiftUI

/// Morning plan and evening review for the selected day, under the planned-task strip.
struct DailyCheckInPanel: View {
  @Environment(\.dayflowTheme) private var theme
  @ObservedObject private var assistant = TaskAssistant.shared
  let day: Date
  /// Fixed content for previews and snapshot tests; skips the database.
  var fixture: [DailyCheckIn]?
  @State private var loaded: [DailyCheckIn] = []

  private var checkIns: [DailyCheckIn] { fixture ?? loaded }

  private var dayString: String { DateFormatter.yyyyMMdd.string(from: day) }
  private var isToday: Bool { Calendar.current.isDateInToday(day) }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) { content }
      .task(id: dayString) { reload() }
      .onReceive(NotificationCenter.default.publisher(for: .dailyCheckInsUpdated)) { _ in reload() }
  }

  @ViewBuilder private var content: some View {
    let preferences = TaskAssistantPreferences.load()
    let showMorning = preferences.morningEnabled || checkIn(.morning) != nil
    let showEvening = preferences.eveningEnabled || checkIn(.evening) != nil
    if (showMorning || showEvening) && (isToday || !checkIns.isEmpty) {
      VStack(alignment: .leading, spacing: 8) {
        HStack(alignment: .top, spacing: 10) {
          if showMorning { card(.morning, icon: "sunrise") }
          if showEvening { card(.evening, icon: "moon.stars") }
        }
        if isToday, let line = assistant.statusLine {
          HStack(spacing: 5) {
            Image(systemName: line.isError ? "exclamationmark.circle" : "sparkles")
              .foregroundStyle(line.isError ? Color.orange : theme.textTertiary)
            Text(line.text).lineLimit(1).truncationMode(.tail)
          }
          .font(.custom("Figtree", size: 11))
          .foregroundStyle(theme.textSecondary)
          .help(line.text)
          .accessibilityLabel("Task assistant status: \(line.text)")
        }
      }
    }
  }

  private func checkIn(_ kind: DailyCheckIn.Kind) -> DailyCheckIn? {
    checkIns.first { $0.kind == kind }
  }

  private func reload() {
    guard fixture == nil else { return }
    let day = dayString
    Task {
      let loaded = await Task.detached(priority: .userInitiated) {
        StorageManager.shared.fetchCheckIns(day: day)
      }.value
      self.loaded = loaded
    }
  }

  @ViewBuilder
  private func card(_ kind: DailyCheckIn.Kind, icon: String) -> some View {
    let entry = checkIn(kind)
    let job: TaskAssistantJob = kind == .morning ? .morning : .evening
    let running = assistant.runningJob == job
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Label(kind.title, systemImage: icon)
          .font(.custom("Figtree", size: 12).weight(.semibold))
          .foregroundStyle(theme.textPrimary)
        Spacer(minLength: 4)
        if isToday {
          if running {
            ProgressView().controlSize(.small)
          } else {
            Button(entry == nil ? (kind == .morning ? "Plan my day" : "Review my day") : "Refresh") {
              assistant.runNow(job)
            }
            .buttonStyle(.plain)
            .font(.custom("Figtree", size: 11).weight(.medium))
            .foregroundStyle(theme.accentText)
            .disabled(assistant.runningJob != nil)
            .accessibilityLabel(entry == nil ? "Generate \(kind.title.lowercased()) now" : "Regenerate \(kind.title.lowercased())")
          }
        }
      }
      if let entry {
        VStack(alignment: .leading, spacing: 3) {
          ForEach(Array(entry.lines().prefix(kind == .morning ? 12 : 10).enumerated()), id: \.offset) { _, line in
            Text(line)
              .font(.custom("Figtree", size: 12))
              .foregroundStyle(theme.textSecondary)
              .fixedSize(horizontal: false, vertical: true)
              .textSelection(.enabled)
          }
        }
        if let note = entry.aiNote {
          Text(note)
            .font(.custom("Figtree", size: 11))
            .foregroundStyle(theme.textTertiary)
            .lineLimit(2)
        }
      } else {
        Text(placeholder(kind))
          .font(.custom("Figtree", size: 12))
          .foregroundStyle(theme.textTertiary)
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .background(theme.targetsFill, in: RoundedRectangle(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.targetsBorder, lineWidth: 1))
  }

  private func placeholder(_ kind: DailyCheckIn.Kind) -> String {
    guard isToday else { return "None for this day." }
    let preferences = TaskAssistantPreferences.load()
    let minutes = kind == .morning ? preferences.morningMinutes : preferences.eveningMinutes
    let time = TaskAssistantPreferences.date(Date(), minutes: minutes)
      .formatted(date: .omitted, time: .shortened)
    return "Arrives after \(time) on workdays."
  }
}
