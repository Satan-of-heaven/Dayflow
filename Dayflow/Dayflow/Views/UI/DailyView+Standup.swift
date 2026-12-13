import AppKit
import Foundation
import SwiftUI
import UserNotifications

extension DailyView {
  @ViewBuilder
  func actionButtons(scale: CGFloat) -> some View {
    HStack(spacing: 10 * scale) {
      if hasPersistedStandupEntry {
        standupCopyButton(scale: scale)
      }
      standupRegenerateButton(scale: scale)
      dailyProviderButton(scale: scale)
    }
  }

  /// "Before" layout: buttons in their own trailing-aligned row below the
  /// workflow grid instead of inline with the standup heading.
  @ViewBuilder
  func actionRow(scale: CGFloat) -> some View {
    HStack {
      Spacer(minLength: 0)
      actionButtons(scale: scale)
    }
  }
  /// Peach "glass" pill shared by the Daily action buttons (Figma: Copy and
  /// paste for standup).
  var dailyControlPillBackground: some View {
    Capsule(style: .continuous)
      .fill(theme.controlFill)
      .overlay(
        InnerGlow(shape: Capsule(style: .continuous), color: theme.controlInnerGlow, radius: 3)
      )
      .overlay(Capsule(style: .continuous).strokeBorder(theme.controlBorder, lineWidth: 0.75))
  }
  func standupCopyButton(scale: CGFloat) -> some View {
    let transition = AnyTransition.opacity.combined(with: .scale(scale: 0.5))

    return Button(action: copyStandupUpdateToClipboard) {
      HStack(spacing: 6 * scale) {
        ZStack {
          if standupCopyState == .copied {
            Image(systemName: "checkmark")
              .font(.system(size: 12 * scale, weight: .semibold))
              .transition(transition)
          } else {
            Image("Copy")
              .resizable()
              .interpolation(.high)
              .renderingMode(.template)
              .scaledToFit()
              .frame(width: 16 * scale, height: 16 * scale)
              .transition(transition)
          }
        }
        .frame(width: 16 * scale, height: 16 * scale)

        ZStack(alignment: .leading) {
          Text("Copy standup update")
            .font(.custom("Figtree-Medium", size: 14 * scale))
            .lineLimit(1)
            .opacity(standupCopyState == .copied ? 0 : 1)

          Text("Copied")
            .font(.custom("Figtree-Medium", size: 14 * scale))
            .lineLimit(1)
            .opacity(standupCopyState == .copied ? 1 : 0)
        }
        .frame(minWidth: 136 * scale, alignment: .leading)
      }
      .foregroundStyle(theme.controlText)
      .padding(.horizontal, 12 * scale)
      .padding(.vertical, 10 * scale)
      .background(dailyControlPillBackground)
      .contentShape(Capsule(style: .continuous))
    }
    .buttonStyle(DailyCopyPressButtonStyle())
    .animation(.easeInOut(duration: 0.22), value: standupCopyState)
    .pointingHandCursorOnHover(reassertOnPressEnd: true)
    .accessibilityLabel(
      Text(
        standupCopyState == .copied
          ? String(localized: "Copied standup update") : String(localized: "Copy standup update")))
  }
  func standupRegenerateButton(scale: CGFloat) -> some View {
    let transition = AnyTransition.opacity.combined(with: .scale(scale: 0.5))

    return Button(action: regenerateStandupFromTimeline) {
      HStack(spacing: 6 * scale) {
        ZStack {
          if standupRegenerateState == .regenerating {
            ProgressView()
              .progressViewStyle(.circular)
              .scaleEffect(0.5 * scale)
              .tint(theme.controlText)
          } else if standupRegenerateState == .regenerated {
            Image(systemName: "checkmark")
              .font(.system(size: 12 * scale, weight: .semibold))
              .transition(transition)
          } else if standupRegenerateState == .noData {
            Image(systemName: "exclamationmark.circle")
              .font(.system(size: 12 * scale, weight: .semibold))
              .transition(transition)
          } else {
            Image(systemName: "arrow.clockwise")
              .font(.system(size: 12 * scale, weight: .semibold))
              .transition(transition)
          }
        }
        .frame(width: 16 * scale, height: 16 * scale)

        ZStack(alignment: .leading) {
          Text(regenerateButtonLabel)
            .font(.custom("Figtree-Medium", size: 14 * scale))
            .lineLimit(1)
            .opacity(transientRegenerateButtonLabel == nil ? 1 : 0)

          Text(transientRegenerateButtonLabel ?? "")
            .font(.custom("Figtree-Medium", size: 14 * scale))
            .lineLimit(1)
            .opacity(transientRegenerateButtonLabel == nil ? 0 : 1)
        }
        .frame(minWidth: stylePreviewAfter ? nil : 108 * scale, alignment: .leading)
      }
      .foregroundStyle(theme.controlText)
      .padding(.horizontal, 12 * scale)
      .padding(.vertical, 10 * scale)
      .background(dailyControlPillBackground)
      .contentShape(Capsule(style: .continuous))
    }
    .buttonStyle(DailyCopyPressButtonStyle())
    .animation(.easeInOut(duration: 0.22), value: standupRegenerateState)
    .disabled(!canRegenerateStandup)
    .pointingHandCursorOnHover(
      enabled: canRegenerateStandup, reassertOnPressEnd: true
    )
    .accessibilityLabel(Text("Regenerate standup highlights"))
    .help(regenerateButtonHelpText)
    .background {
      if standupRegenerateState == .regenerating {
        Color.clear
          .onReceive(Timer.publish(every: 0.45, on: .main, in: .common).autoconnect()) { _ in
            standupRegeneratingDotsPhase = (standupRegeneratingDotsPhase % 3) + 1
          }
      }
    }
    .onChange(of: standupRegenerateState) {
      if standupRegenerateState != .regenerating {
        standupRegeneratingDotsPhase = 1
      }
    }
  }
  @ViewBuilder
  func highlightsAndTasksSection(
    useSingleColumn: Bool,
    contentWidth: CGFloat,
    scale: CGFloat,
    heading: String,
    titles: DailyStandupSectionTitles
  ) -> some View {
    VStack(alignment: .leading, spacing: 8 * scale) {
      if let standupBoardError {
        Label(standupBoardError, systemImage: "exclamationmark.triangle")
          .font(.custom("Figtree-Regular", size: 13 * scale))
          .foregroundStyle(theme.textPrimary)
      }
      if stylePreviewAfter {
        HStack(alignment: .center, spacing: 12 * scale) {
          Text(heading)
            .font(.custom("InstrumentSerif-Regular", size: 22 * scale))
            .foregroundStyle(theme.textSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)

          Spacer(minLength: 0)

          actionButtons(scale: scale)
        }
      } else {
        Text(heading)
          .font(.custom("InstrumentSerif-Regular", size: 24 * scale))
          .foregroundStyle(theme.textSecondary)
      }

      if useSingleColumn {
        VStack(alignment: .leading, spacing: 12 * scale) {
          DailyBulletCard(
            style: .highlights,
            seamMode: .standalone,
            title: titles.highlights,
            items: standupItemsBinding(highlights: true),
            blockersTitle: $standupDraft.blockersTitle,
            blockersBody: $standupDraft.blockersBody,
            blockerItems: standupBlockersBinding,
            scale: scale, onCommit: commitStandupBullets, onOpenTask: onOpenTask
          )
          DailyBulletCard(
            style: .tasks,
            seamMode: .standalone,
            title: titles.tasks,
            items: standupItemsBinding(highlights: false),
            blockersTitle: $standupDraft.blockersTitle,
            blockersBody: $standupDraft.blockersBody,
            blockerItems: standupBlockersBinding,
            scale: scale, onCommit: commitStandupBullets, onOpenTask: onOpenTask
          )
        }
      } else {
        // Figma overlaps borders by ~1px to avoid a visible gutter.
        let cardSpacing = -1 * scale
        let cardWidth = (contentWidth - cardSpacing) / 2
        HStack(alignment: .top, spacing: cardSpacing) {
          DailyBulletCard(
            style: .highlights,
            seamMode: .joinedLeading,
            title: titles.highlights,
            items: standupItemsBinding(highlights: true),
            blockersTitle: $standupDraft.blockersTitle,
            blockersBody: $standupDraft.blockersBody,
            blockerItems: standupBlockersBinding,
            scale: scale, onCommit: commitStandupBullets, onOpenTask: onOpenTask
          )
          .frame(width: cardWidth)

          DailyBulletCard(
            style: .tasks,
            seamMode: .joinedTrailing,
            title: titles.tasks,
            items: standupItemsBinding(highlights: false),
            blockersTitle: $standupDraft.blockersTitle,
            blockersBody: $standupDraft.blockersBody,
            blockerItems: standupBlockersBinding,
            scale: scale, onCommit: commitStandupBullets, onOpenTask: onOpenTask
          )
          .frame(width: cardWidth)
        }
      }
    }
  }
  func copyStandupUpdateToClipboard() {
    commitStandupBullets()
    let clipboardText = standupClipboardText(for: selectedDate)
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(clipboardText, forType: .string)

    standupCopyResetTask?.cancel()

    withAnimation(.easeInOut(duration: 0.22)) {
      standupCopyState = .copied
    }

    AnalyticsService.shared.capture(
      "daily_standup_copied",
      [
        "timeline_day": workflowDayString(for: selectedDate),
        "highlights_count": standupDraft.highlights.count,
        "tasks_count": standupDraft.tasks.count,
      ])

    standupCopyResetTask = Task {
      try? await Task.sleep(nanoseconds: 2_000_000_000)
      guard !Task.isCancelled else { return }

      await MainActor.run {
        withAnimation(.easeInOut(duration: 0.22)) {
          standupCopyState = .idle
        }
        standupCopyResetTask = nil
      }
    }
  }
  func regenerateStandupFromTimeline() {
    guard standupRegenerateState != .regenerating else { return }
    commitStandupBullets()
    let regenerateRunId = UUID().uuidString

    let targetDay = workflowDayInfo(for: selectedDate)
    let storageDayString = targetDay.dayString
    let selectedProvider = dailyRecapProvider
    let usesDayflowInputs = selectedProvider.usesDayflowInputs

    guard selectedProvider.canGenerate && selectedProviderAvailability.isAvailable else {
      regenerateBoardOnly()
      return
    }
    let providerProps: [String: Any] = [
      "daily_provider": selectedProvider.analyticsName,
      "daily_provider_label": selectedProvider.displayName,
      "daily_runtime": selectedProvider.runtimeLabel,
      "daily_model_or_tool": selectedProvider.modelOrTool as Any,
    ]
    let sourceDayInfo = boardSourceDay(for: targetDay)

    let dayString = sourceDayInfo.dayString
    let dayStartTs = Int(sourceDayInfo.startOfDay.timeIntervalSince1970)
    let dayEndTs = Int(sourceDayInfo.endOfDay.timeIntervalSince1970)
    let standupTitles = standupSectionTitles(for: selectedDate, sourceDay: sourceDayInfo)
    let currentHighlightsTitle = standupTitles.highlights
    let currentTasksTitle = standupTitles.tasks
    let currentBlockersTitle = standupTitles.blockers

    standupRegenerateTask?.cancel()
    standupRegenerateResetTask?.cancel()

    AnalyticsService.shared.capture(
      "daily_standup_regenerate_clicked",
      providerProps.merging(
        [
          "timeline_day": storageDayString,
          "source": "regenerate_button",
        ],
        uniquingKeysWith: { _, new in new }
      ))
    print(
      "[Daily] Regenerate started run_id=\(regenerateRunId) day=\(dayString) provider=\(selectedProvider.analyticsName) model=\(selectedProvider.modelOrTool ?? "default")"
    )

    standupRegenerateState = .regenerating

    standupRegenerateTask = Task.detached(priority: .userInitiated) {
      let startedAt = Date()
      let cards = StorageManager.shared.fetchTimelineCards(forDay: dayString)
      guard !cards.isEmpty else {
        guard !Task.isCancelled else { return }
        await MainActor.run {
          guard isStillViewingWorkflowDay(storageDayString) else { return }
          standupRegenerateTask = nil
          regenerateBoardOnly()
        }
        return
      }

      let observations =
        usesDayflowInputs
        ? StorageManager.shared.fetchObservations(startTs: dayStartTs, endTs: dayEndTs) : []
      let priorEntries =
        usesDayflowInputs
        ? StorageManager.shared.fetchRecentDailyStandups(
          limit: priorStandupHistoryLimit,
          excludingDay: dayString
        ) : []
      let cardsText = DailyRecapGenerator.makeCardsText(day: dayString, cards: cards)
      let observationsText =
        usesDayflowInputs
        ? DailyRecapGenerator.makeObservationsText(day: dayString, observations: observations)
        : ""
      let priorDailyText =
        usesDayflowInputs ? DailyRecapGenerator.makePriorDailyText(entries: priorEntries) : ""
      let preferencesText =
        usesDayflowInputs
        ? DailyRecapGenerator.makePreferencesText(
          highlightsTitle: currentHighlightsTitle,
          tasksTitle: currentTasksTitle,
          blockersTitle: currentBlockersTitle
        ) : ""

      AnalyticsService.shared.capture(
        "daily_generation_payload_built",
        providerProps.merging(
          [
            "timeline_day": dayString,
            "source": "regenerate_button",
            "input_mode": usesDayflowInputs ? "cards_observations_prior" : "cards_only",
            "cards_count": cards.count,
            "observations_count": observations.count,
            "prior_daily_count": priorEntries.count,
            "cards_text_chars": cardsText.count,
            "observations_text_chars": observationsText.count,
            "prior_daily_text_chars": priorDailyText.count,
            "preferences_text_chars": preferencesText.count,
          ],
          uniquingKeysWith: { _, new in new }
        ))
      print(
        "[Daily] Regenerate payload run_id=\(regenerateRunId) day=\(dayString) "
          + "cards=\(cards.count) observations=\(observations.count) prior_daily=\(priorEntries.count) input_mode=\(usesDayflowInputs ? "cards_observations_prior" : "cards_only")"
      )

      do {
        let context = DailyRecapGenerationContext(
          targetDayString: storageDayString,
          sourceDayString: dayString,
          cards: cards,
          observations: observations,
          priorEntries: priorEntries,
          highlightsTitle: currentHighlightsTitle,
          tasksTitle: currentTasksTitle,
          blockersTitle: currentBlockersTitle,
          board: try StorageManager.shared.fetchStandupBoard(day: storageDayString)
        )
        let generated = try await DailyRecapGenerator.shared.generate(context: context)
        guard !Task.isCancelled else { return }
        let regeneratedDraft = await MainActor.run {
          isStillViewingWorkflowDay(storageDayString)
            ? DailyStandupBoardMapper.sync(standupDraft, with: generated) : generated
        }

        guard let payloadJSON = regeneratedDraft.encodedJSONString() else {
          guard !Task.isCancelled else { return }
          print(
            "[Daily] Regenerate failed run_id=\(regenerateRunId) day=\(dayString) "
              + "reason=encode_failed"
          )
          await MainActor.run {
            AnalyticsService.shared.capture(
              "daily_generation_failed",
              providerProps.merging(
                [
                  "timeline_day": storageDayString,
                  "source": "regenerate_button",
                  "reason": "encode_failed",
                ],
                uniquingKeysWith: { _, new in new }
              ))

            guard isStillViewingWorkflowDay(storageDayString) else { return }

            standupRegenerateState = .idle
            standupRegenerateTask = nil
          }
          return
        }

        StorageManager.shared.saveDailyStandup(forDay: storageDayString, payloadJSON: payloadJSON)

        guard !Task.isCancelled else { return }
        let latencyMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        let blockersCount = regeneratedDraft.blockersBody
          .split(whereSeparator: \.isNewline)
          .count
        print(
          "[Daily] Regenerate succeeded run_id=\(regenerateRunId) day=\(dayString) cards=\(cards.count) observations=\(observations.count) highlights=\(regeneratedDraft.highlights.count) tasks=\(regeneratedDraft.tasks.count) blockers=\(blockersCount) latency_ms=\(latencyMs)"
        )

        let shouldApplyVisibleResult = await MainActor.run {
          isStillViewingWorkflowDay(storageDayString)
        }

        await MainActor.run {
          AnalyticsService.shared.capture(
            "daily_standup_regenerated",
            providerProps.merging(
              [
                "timeline_day": storageDayString,
                "highlights_count": regeneratedDraft.highlights.count,
                "tasks_count": regeneratedDraft.tasks.count,
                "blockers_count": blockersCount,
              ],
              uniquingKeysWith: { _, new in new }
            ))
          AnalyticsService.shared.capture(
            "daily_generation_succeeded",
            providerProps.merging(
              [
                "timeline_day": storageDayString,
                "source": "regenerate_button",
                "highlights_count": regeneratedDraft.highlights.count,
                "tasks_count": regeneratedDraft.tasks.count,
                "blockers_count": blockersCount,
                "latency_ms": latencyMs,
              ],
              uniquingKeysWith: { _, new in new }
            ))
          print(
            "[Daily] Regenerate notification enqueue run_id=\(regenerateRunId) "
              + "day=\(storageDayString)"
          )
          NotificationService.shared.scheduleDailyRecapReadyNotification(forDay: storageDayString)

          guard shouldApplyVisibleResult else { return }

          standupDraft = regeneratedDraft
          standupBoardError = nil
          loadedStandupDraftDay = storageDayString
          loadedStandupFallbackSourceDay = sourceDayInfo.dayString
          standupSourceDay = sourceDayInfo
          hasPersistedStandupEntry = true
          standupRegenerateTask = nil
          standupRegenerateState = .regenerated

          scheduleStandupRegenerateReset()
        }
      } catch {
        let nsError = error as NSError
        guard !Task.isCancelled else { return }
        print(
          "[Daily] Regenerate failed run_id=\(regenerateRunId) day=\(dayString) reason=api_error error_domain=\(nsError.domain) error_code=\(nsError.code) error_message=\(nsError.localizedDescription)"
        )
        await MainActor.run {
          AnalyticsService.shared.capture(
            "daily_generation_failed",
            providerProps.merging(
              [
                "timeline_day": storageDayString,
                "source": "regenerate_button",
                "reason": "api_error",
                "error_domain": nsError.domain,
                "error_code": nsError.code,
              ],
              uniquingKeysWith: { _, new in new }
            ))

          guard isStillViewingWorkflowDay(storageDayString) else { return }

          standupRegenerateState = .idle
          standupBoardError = "Could not regenerate standup: \(error.localizedDescription)"
          standupRegenerateTask = nil
        }
      }
    }
  }
  func standupClipboardText(for date: Date) -> String {
    let targetDay = workflowDayInfo(for: date)
    let sourceDay = standupSourceDay ?? boardSourceDay(for: targetDay)
    let titles = standupSectionTitles(for: date, sourceDay: sourceDay)
    let yesterdayItems = sanitizedStandupItems(standupDraft.highlights)
    let todayItems = sanitizedStandupItems(standupDraft.tasks)
    let blockersItems = sanitizedBlockers(standupDraft.blockersBody)

    var lines: [String] = []
    lines.append(titles.highlights)
    if yesterdayItems.isEmpty {
      lines.append(String(localized: "- None right now"))
    } else {
      yesterdayItems.forEach { lines.append("- \($0)") }
    }
    lines.append("")

    lines.append(titles.tasks)
    if todayItems.isEmpty {
      lines.append(String(localized: "- None right now"))
    } else {
      todayItems.forEach { lines.append("- \($0)") }
    }
    lines.append("")

    lines.append(titles.blockers)
    if blockersItems.isEmpty {
      lines.append(String(localized: "- None right now"))
    } else {
      blockersItems.forEach { lines.append("- \($0)") }
    }

    return lines.joined(separator: "\n")
  }
  func sanitizedStandupItems(_ items: [DailyBulletItem]) -> [String] {
    items.compactMap { sanitizedBulletText($0.text) }
  }
  func sanitizedBlockers(_ text: String) -> [String] {
    let segments = text.split(whereSeparator: \.isNewline).map(String.init)
    if segments.isEmpty {
      return sanitizedBulletText(text).map { [$0] } ?? []
    }
    return segments.compactMap(sanitizedBulletText)
  }
  func sanitizedBulletText(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    guard
      trimmed.caseInsensitiveCompare(DailyStandupPlaceholder.notGeneratedMessage) != .orderedSame
    else {
      return nil
    }
    guard
      trimmed.caseInsensitiveCompare(DailyStandupPlaceholder.todayNotGeneratedMessage)
        != .orderedSame
    else {
      return nil
    }
    guard
      trimmed.caseInsensitiveCompare(DailyStandupPlaceholder.insufficientHistoryMessage)
        != .orderedSame
    else {
      return nil
    }
    guard
      trimmed.caseInsensitiveCompare(DailyStandupPlaceholder.noProviderSelectedMessage)
        != .orderedSame
    else {
      return nil
    }
    return trimmed
  }
  func refreshStandupDraftIfNeeded(
    storageDayString: String,
    sourceDay: DailyStandupDayInfo?
  ) {
    let fallbackSourceDayString = sourceDay?.dayString
    let isSameDraftDay = loadedStandupDraftDay == storageDayString
    let isSameFallbackSourceDay = loadedStandupFallbackSourceDay == fallbackSourceDayString
    let entry = StorageManager.shared.fetchDailyStandup(forDay: storageDayString)
    hasPersistedStandupEntry = entry != nil

    if entry != nil {
      guard !isSameDraftDay else { return }
    } else {
      guard !isSameDraftDay || !isSameFallbackSourceDay else { return }
    }

    loadedStandupDraftDay = storageDayString
    loadedStandupFallbackSourceDay = fallbackSourceDayString

    guard let entry,
      let data = entry.payloadJSON.data(using: .utf8),
      var decoded = try? JSONDecoder().decode(DailyStandupDraft.self, from: data)
    else {
      standupDraft = placeholderStandupDraft(sourceDay: sourceDay)
      syncStandupFromBoard()
      return
    }

    if decoded.generation == nil {
      decoded.generation = .legacyDayflow
    }
    standupDraft = decoded
    standupDraft.prepareBlockers()
    syncStandupFromBoard()
  }
  func scheduleStandupDraftSave() {
    guard let dayString = loadedStandupDraftDay else { return }
    let draftToSave = standupDraft

    standupDraftSaveTask?.cancel()
    standupDraftSaveTask = Task.detached(priority: .utility) {
      try? await Task.sleep(nanoseconds: 250_000_000)
      guard !Task.isCancelled else { return }

      let existing = StorageManager.shared.fetchDailyStandup(forDay: dayString)
      let placeholderDrafts: [DailyStandupDraft] = [
        .default,
        .insufficientHistory,
      ]
      if draftToSave == .noProviderSelected {
        return
      }
      if existing == nil && placeholderDrafts.contains(draftToSave) {
        return
      }

      guard let data = try? JSONEncoder().encode(draftToSave),
        let json = String(data: data, encoding: .utf8)
      else {
        return
      }

      StorageManager.shared.saveDailyStandup(forDay: dayString, payloadJSON: json)
      await MainActor.run {
        if loadedStandupDraftDay == dayString {
          hasPersistedStandupEntry = true
        }
      }
    }
  }
  func placeholderStandupDraft(sourceDay: DailyStandupDayInfo?) -> DailyStandupDraft {
    if dailyRecapProvider == .none {
      return DailyStandupDraft(
        highlightsTitle: "Yesterday's highlights", highlights: [],
        tasksTitle: "Today's tasks", tasks: [],
        blockersTitle: "Blockers", blockersBody: "")
    }

    if sourceDay == nil {
      return .insufficientHistory
    }

    return .default
  }
  var regenerateButtonLabel: String {
    switch standupRegenerateState {
    case .regenerating:
      return String(localized: "Regenerating")
        + String(repeating: ".", count: standupRegeneratingDotsPhase)
    case .idle, .regenerated, .noData:
      return String(localized: "Regenerate")
    }
  }
  var transientRegenerateButtonLabel: String? {
    switch standupRegenerateState {
    case .regenerated:
      return String(localized: "Regenerated")
    case .noData:
      return String(localized: "No data")
    case .idle, .regenerating:
      return nil
    }
  }
  func scheduleStandupRegenerateReset() {
    standupRegenerateResetTask?.cancel()
    standupRegenerateResetTask = Task {
      try? await Task.sleep(nanoseconds: 2_000_000_000)
      guard !Task.isCancelled else { return }

      await MainActor.run {
        standupRegenerateState = .idle
        standupRegenerateResetTask = nil
      }
    }
  }
  func standupSectionTitles(for date: Date, sourceDay: DailyStandupDayInfo?)
    -> DailyStandupSectionTitles
  {
    let targetDay = workflowDayInfo(for: date)
    return DailyStandupSectionTitles(
      highlights: standupHighlightsTitle(for: sourceDay),
      tasks: standupTasksTitle(for: targetDay),
      blockers: String(localized: "Blockers")
    )
  }
  func boardSourceDay(for target: DailyStandupDayInfo) -> DailyStandupDayInfo {
    let source = DailyStandupBoardMapper.sourceDay(before: target.startOfDay)
    return DailyStandupDayInfo(
      dayString: DateFormatter.yyyyMMdd.string(from: source),
      startOfDay: source, endOfDay: target.startOfDay)
  }

  func standupItemsBinding(highlights: Bool) -> Binding<[DailyBulletItem]> {
    Binding(
      get: { highlights ? standupDraft.highlights : standupDraft.tasks },
      set: { items in
        let previous = standupDraft
        if highlights { standupDraft.highlights = items }
        else { standupDraft.tasks = items }
        standupDraft.rememberDeletions(from: previous)
      })
  }

  var standupBlockersBinding: Binding<[DailyBulletItem]> {
    Binding(
      get: { standupDraft.blockers ?? [] },
      set: { items in
        let previous = standupDraft
        standupDraft.blockers = items
        standupDraft.updateBlockersBody()
        standupDraft.rememberDeletions(from: previous)
      })
  }

  func commitStandupBullets() {
    guard let day = loadedStandupDraftDay else { return }
    do {
      let linked = try StorageManager.shared.linkStandupTasks(standupDraft, day: day)
      if linked != standupDraft {
        standupDraft = linked
        NotificationCenter.default.post(name: .tasksUpdated, object: nil)
      }
      standupBoardError = nil
      persistStandupNow()
    } catch {
      standupBoardError = "Could not save standup tasks: \(error.localizedDescription)"
    }
  }

  func persistStandupNow() {
    guard let day = loadedStandupDraftDay, let payload = standupDraft.encodedJSONString() else { return }
    standupDraftSaveTask?.cancel()
    StorageManager.shared.saveDailyStandup(forDay: day, payloadJSON: payload)
    hasPersistedStandupEntry = true
  }

  @discardableResult
  func syncStandupFromBoard() -> Bool {
    let target = workflowDayInfo(for: selectedDate)
    guard loadedStandupDraftDay == target.dayString else { return false }
    do {
      let board = try StorageManager.shared.fetchStandupBoard(day: target.dayString)
      var fallback = standupDraft
      fallback.highlights = fallback.timelineFallback?.highlights
        ?? fallback.highlights.filter { $0.taskId == nil && $0.isUserAdded != true }
      fallback.tasks = fallback.timelineFallback?.tasks
        ?? fallback.tasks.filter { $0.taskId == nil && $0.isUserAdded != true }
      fallback.blockersBody = fallback.timelineFallback?.blockersBody
        ?? (fallback.blockers?.filter { $0.taskId == nil && $0.isUserAdded != true }
          .map(\.text).joined(separator: "\n") ?? fallback.blockersBody)
      var projection = DailyStandupBoardMapper.map(
        board: board, targetStart: target.startOfDay, targetDay: target.dayString, fallback: fallback)
      if projection.generation == nil && projection.hasGeneratedContent {
        projection.generation = DailyStandupGenerationMetadata(
          provider: .none, runtime: "tasks_board", sourceDay: boardSourceDay(for: target).dayString)
      }
      standupDraft = DailyStandupBoardMapper.sync(standupDraft, with: projection)
      // Protected text still reflects the current task status in its indicator.
      for index in standupDraft.highlights.indices {
        if let task = board.tasks.first(where: { $0.id == standupDraft.highlights[index].taskId }) {
          standupDraft.highlights[index].taskStatus = task.status
        }
      }
      for index in standupDraft.tasks.indices {
        if let task = board.tasks.first(where: { $0.id == standupDraft.tasks[index].taskId }) {
          standupDraft.tasks[index].taskStatus = task.status
        }
      }
      if var blockers = standupDraft.blockers {
        for index in blockers.indices {
          if let task = board.tasks.first(where: { $0.id == blockers[index].taskId }) {
            blockers[index].taskStatus = task.status
          }
        }
        standupDraft.blockers = blockers
      }
      standupSourceDay = boardSourceDay(for: target)
      standupBoardError = nil
      return true
    } catch {
      standupBoardError = "Could not refresh standup tasks: \(error.localizedDescription)"
      return false
    }
  }

  func regenerateBoardOnly() {
    guard syncStandupFromBoard() else {
      standupRegenerateState = .idle
      return
    }
    standupDraft.generation = DailyStandupGenerationMetadata(
      provider: .none, runtime: "tasks_board", sourceDay: standupSourceDay?.dayString)
    persistStandupNow()
    standupRegenerateState = .regenerated
    scheduleStandupRegenerateReset()
  }
  func standupSectionHeading(for date: Date) -> String {
    String(localized: "Standup for \(dailyDateTitle(for: date))")
  }
  func standupHighlightsTitle(for sourceDay: DailyStandupDayInfo?) -> String {
    guard let sourceDay else { return String(localized: "Recent highlights") }

    let label = standupDayLabelText(for: sourceDay.startOfDay)
    return String(localized: "Highlights from \(label)")
  }
  func standupTasksTitle(for targetDay: DailyStandupDayInfo) -> String {
    let label = standupDayLabelText(for: targetDay.startOfDay)
    return String(localized: "Tasks for \(label)")
  }
  func standupDayLabelText(for date: Date) -> String {
    let calendar = Calendar.current
    let displayDate = normalizedTimelineDate(date)
    let timelineToday = timelineDisplayDate(from: Date())

    if calendar.isDate(displayDate, inSameDayAs: timelineToday) {
      return String(localized: "Today")
    }

    guard let timelineYesterday = calendar.date(byAdding: .day, value: -1, to: timelineToday)
    else {
      return dailyOtherDayDisplayFormatter.string(from: displayDate)
    }

    if calendar.isDate(displayDate, inSameDayAs: timelineYesterday) {
      return String(localized: "Yesterday")
    }

    let daysAgo = calendar.dateComponents([.day], from: displayDate, to: timelineToday).day ?? 99
    if (2...6).contains(daysAgo) {
      return dailyStandupWeekdayFormatter.string(from: displayDate)
    }

    return dailyOtherDayDisplayFormatter.string(from: displayDate)
  }
}
