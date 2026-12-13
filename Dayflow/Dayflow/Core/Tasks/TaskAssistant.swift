import AppKit
import Foundation
import GRDB

/// Runs task discovery, planning and the daily check-ins inside Dayflow. A five-minute tick,
/// app activation and finished meetings trigger it; jobs run one at a time.
@MainActor
final class TaskAssistant: ObservableObject {
  static let shared = TaskAssistant()

  @Published private(set) var statuses: [String: TaskAssistantJobStatus] = TaskAssistantStatusStore.load()
  @Published private(set) var runningJob: TaskAssistantJob?

  private var timer: Timer?
  private var observers: [NSObjectProtocol] = []
  private var isRunning = false
  private var tickRequested = false
  private lazy var engine = TaskAssistantEngine(environment: Self.appEnvironment())

  private init() {}

  func start() {
    guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil, timer == nil else {
      return
    }
    timer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { _ in
      Task { @MainActor in TaskAssistant.shared.tick() }
    }
    let center = NotificationCenter.default
    for name in [Notification.Name.meetingInsightsReady, .taskAssistantPreferencesChanged, NSApplication.didBecomeActiveNotification] {
      observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
        Task { @MainActor in TaskAssistant.shared.tick() }
      })
    }
    // Let launch work settle before the first scan.
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.tick() }
  }

  func stop() {
    timer?.invalidate()
    timer = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers.removeAll()
  }

  /// Runs whatever is due. Requests that arrive mid-run collapse into one follow-up tick.
  func tick() {
    guard !isRunning else {
      tickRequested = true
      return
    }
    isRunning = true
    Task { @MainActor in
      defer {
        isRunning = false
        runningJob = nil
        if tickRequested {
          tickRequested = false
          tick()
        }
      }
      let now = Date()
      guard let state = try? await engine.triggerState(now: now) else { return }
      for job in TaskAssistantTriggers.due(now: now, preferences: .load(), state: state) {
        await run(job, now: Date())
      }
    }
  }

  /// Runs a job now, regardless of schedule (Daily view and Settings buttons).
  func runNow(_ job: TaskAssistantJob) {
    guard !isRunning else { return }
    isRunning = true
    Task { @MainActor in
      defer {
        isRunning = false
        runningJob = nil
      }
      await run(job, now: Date())
    }
  }

  private func run(_ job: TaskAssistantJob, now: Date) async {
    runningJob = job
    let status: TaskAssistantJobStatus
    switch job {
    case .meetings: status = await engine.discover(now: now, meetingsOnly: true)
    case .cards: status = await engine.discover(now: now)
    case .plan: status = await engine.plan(now: now)
    case .morning: status = await engine.morning(now: now).1
    case .evening: status = await engine.evening(now: now).1
    }
    TaskAssistantStatusStore.record(status)
    statuses = TaskAssistantStatusStore.load()
    NotificationCenter.default.post(name: .tasksUpdated, object: nil)
    if job == .morning || job == .evening {
      NotificationCenter.default.post(name: .dailyCheckInsUpdated, object: nil)
    }
  }

  var statusLine: (text: String, isError: Bool)? {
    if let runningJob { return ("\(runningJob.rawValue) running…", false) }
    return TaskAssistantStatusStore.summaryLine(statuses)
  }

  // MARK: Environment

  /// Uses the provider chosen for Daily. GitHub Copilot and a custom endpoint go through the
  /// same configured routing as the Daily recap; other choices use Dayflow's text provider.
  nonisolated static func resolveModel(
    defaults: UserDefaults = .standard
  ) -> Result<TaskAssistantModel, TaskAssistantEngine.TaskAssistantUnavailable> {
    let provider = DailyRecapProvider.load(from: defaults)
    switch provider {
    case .none:
      return .failure(.init(reason: "No Daily provider selected; choose one in Daily to enable AI task features."))
    case .copilot, .custom:
      do {
        let configured = try DailyRecapGenerator.makeConfiguredProvider(provider, from: defaults)
        return .success(TaskAssistantModel(label: provider.displayName) { prompt in
          try await configured.generateText(prompt: prompt).text
        })
      } catch {
        return .failure(.init(reason: TaskAssistantEngine.message(error)))
      }
    default:
      return .success(TaskAssistantModel(label: provider.displayName) { prompt in
        try await LLMService.shared.generateText(prompt: prompt)
      })
    }
  }

  private static func appEnvironment() -> TaskAssistantEngine.Environment {
    TaskAssistantEngine.Environment(
      database: { StorageManager.shared.db },
      model: { resolveModel() },
      meetings: {
        // Reads transcripts off the main thread.
        await MeetingInsights.shared.refresh()
        return await MainActor.run { MeetingInsights.shared.meetings }
          .sorted { $0.startTs < $1.startTs }.map(TaskDiscoveryMeeting.init)
      },
      actualFocusMinutes: { day, cards in
        await MainActor.run {
          guard let plan = StorageManager.shared.fetchDayGoalPlan(forDay: day),
            !plan.focusCategories.isEmpty, let date = TaskAssistantEngine.date(day: day)
          else { return TaskAssistantEngine.deepWorkMinutes(cards) }
          let snapshot = DaySummaryStats.makeGoalReviewSnapshot(
            dayInfo: date.getDayInfoFor4AMBoundary(), storageManager: StorageManager.shared,
            categories: CategoryStore.shared.categories)
          return Int(snapshot.focusDuration / 60)
        }
      },
      setDayGoal: { day, minutes in
        await MainActor.run {
          let storage = StorageManager.shared
          guard storage.fetchDayGoalPlan(forDay: day) == nil,
            var plan = storage.fetchMostRecentDayGoalPlan(beforeOrOn: day)?.forDay(day)
          else { return }
          plan.focusTargetMinutes = minutes
          storage.saveDayGoalPlan(plan)
        }
      })
  }
}

extension TaskAssistantEngine {
  static func date(day: String) -> Date? {
    guard let start = try? TaskValidation.dayDate(day) else { return nil }
    return Calendar.current.date(byAdding: .hour, value: 12, to: start)
  }
}
