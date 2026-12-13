import AppKit
import SwiftUI

/// Settings for the in-app task assistant. Everything defaults to on.
struct SettingsTasksTabView: View {
  @ObservedObject private var assistant = TaskAssistant.shared
  @State private var preferences = TaskAssistantPreferences.load()

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsStyle.sectionSpacing) {
      SettingsSection(
        title: String(localized: "Task assistant"),
        subtitle: String(
          localized:
            "Finds your commitments in the timeline and meetings, keeps Today planned and writes a morning plan and evening review. It uses the provider chosen for Daily; nothing else leaves this Mac.")
      ) {
        VStack(alignment: .leading, spacing: 0) {
          SettingsRow(
            label: String(localized: "Find tasks"),
            subtitle: String(
              localized:
                "Scans new activity at most every 30 minutes and each meeting once it finishes. Dismissed and pinned tasks are never recreated or edited.")
          ) { SettingsToggle(isOn: binding(\.discoveryEnabled)) }

          SettingsRow(
            label: String(localized: "Plan tasks automatically"),
            subtitle: String(
              localized:
                "Puts Today and urgent tasks into free time between meetings, at most 5 hours a day with a 20% buffer, and moves slots you missed.")
          ) { SettingsToggle(isOn: binding(\.autoPlanningEnabled)) }

          SettingsRow(label: String(localized: "Working hours")) {
            HStack(spacing: 6) {
              timePicker(\.workdayStartMinutes)
              Text(verbatim: "–").foregroundColor(SettingsStyle.secondary)
              timePicker(\.workdayEndMinutes)
            }
          }

          SettingsRow(
            label: String(localized: "Morning plan"),
            subtitle: String(localized: "Day goal, up to three focus tasks, expected meetings and one tip, on workdays.")
          ) {
            HStack(spacing: 10) {
              timePicker(\.morningMinutes).disabled(!preferences.morningEnabled)
              SettingsToggle(isOn: binding(\.morningEnabled))
            }
          }

          SettingsRow(
            label: String(localized: "Evening review"),
            subtitle: String(localized: "What got done, what carries over to the next workday, and focus time.")
          ) {
            HStack(spacing: 10) {
              timePicker(\.eveningMinutes).disabled(!preferences.eveningEnabled)
              SettingsToggle(isOn: binding(\.eveningEnabled))
            }
          }

          SettingsRow(
            label: String(localized: "Coach folder"),
            subtitle: String(
              localized:
                "Check-ins are also saved as markdown in reports/daily inside this folder. Skipped when the folder doesn't exist.")
          ) {
            HStack(spacing: 8) {
              Text(preferences.coachFolder)
                .font(.custom("Figtree", size: 12))
                .foregroundColor(SettingsStyle.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 170, alignment: .trailing)
                .help(preferences.coachFolder)
              SettingsSecondaryButton(title: String(localized: "Choose…"), action: chooseFolder)
            }
          }

          SettingsRow(
            label: assistant.statusLine?.text ?? String(localized: "Not run yet"),
            subtitle: String(localized: "Last assistant run."),
            showsDivider: false
          ) {
            SettingsSecondaryButton(
              title: String(localized: "Find tasks now"), systemImage: "sparkles",
              isDisabled: assistant.runningJob != nil || !preferences.discoveryEnabled,
              action: { assistant.runNow(.cards) })
          }
        }
      }
    }
  }

  private func binding(_ keyPath: WritableKeyPath<TaskAssistantPreferences, Bool>) -> Binding<Bool> {
    Binding(
      get: { preferences[keyPath: keyPath] },
      set: {
        preferences[keyPath: keyPath] = $0
        preferences.save()
      })
  }

  private func timePicker(_ keyPath: WritableKeyPath<TaskAssistantPreferences, Int>) -> some View {
    DatePicker(
      "",
      selection: Binding(
        get: { TaskAssistantPreferences.date(Date(), minutes: preferences[keyPath: keyPath]) },
        set: {
          var updated = preferences
          updated[keyPath: keyPath] = TaskAssistantPreferences.minutesOfDay($0)
          guard updated.workdayEndMinutes - updated.workdayStartMinutes >= 60 else { return }
          preferences = updated
          preferences.save()
        }),
      displayedComponents: .hourAndMinute
    )
    .labelsHidden()
    .datePickerStyle(.field)
    .frame(width: 80)
  }

  private func chooseFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.directoryURL = preferences.coachFolderURL
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    preferences.coachFolder = url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
    preferences.save()
  }
}
