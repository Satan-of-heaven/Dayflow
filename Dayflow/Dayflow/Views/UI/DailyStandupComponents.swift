import AppKit
import Foundation
import SwiftUI
import UserNotifications

struct DailyCopyPressButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .dayflowPressScale(
        configuration.isPressed,
        pressedScale: 0.97,
        animation: .easeOut(duration: 0.14)
      )
  }
}

struct DailyBulletCard: View {
  @Environment(\.dayflowTheme) private var theme
  @Environment(\.stylePreviewAfter) private var stylePreviewAfter

  enum SeamMode {
    case standalone
    case joinedLeading
    case joinedTrailing
  }

  enum Style {
    case highlights
    case tasks
  }

  let style: Style
  let seamMode: SeamMode
  let title: String
  @Binding var items: [DailyBulletItem]
  @Binding var blockersTitle: String
  @Binding var blockersBody: String
  @Binding var blockerItems: [DailyBulletItem]
  let scale: CGFloat
  var onCommit: () -> Void = {}
  var onOpenTask: (String) -> Void = { _ in }
  @State private var draggedItemID: UUID? = nil
  @State private var pendingScrollTargetID: UUID? = nil
  @FocusState private var focusedItemID: UUID?
  @State private var keyMonitor: Any? = nil

  private var listViewportHeight: CGFloat {
    style == .tasks ? 142 * scale : 230 * scale
  }

  private var listMinHeight: CGFloat {
    style == .tasks ? 92 * scale : 154 * scale
  }

  private var cardShape: UnevenRoundedRectangle {
    let cornerRadius = 12 * scale
    let cornerRadii: RectangleCornerRadii

    switch seamMode {
    case .standalone:
      cornerRadii = .init(
        topLeading: cornerRadius,
        bottomLeading: cornerRadius,
        bottomTrailing: cornerRadius,
        topTrailing: cornerRadius
      )
    case .joinedLeading:
      cornerRadii = .init(
        topLeading: cornerRadius,
        bottomLeading: cornerRadius,
        bottomTrailing: 0,
        topTrailing: 0
      )
    case .joinedTrailing:
      cornerRadii = .init(
        topLeading: 0,
        bottomLeading: 0,
        bottomTrailing: cornerRadius,
        topTrailing: cornerRadius
      )
    }

    return UnevenRoundedRectangle(cornerRadii: cornerRadii, style: .continuous)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 18 * scale) {
        Text(title)
          .font(.custom("InstrumentSerif-Regular", size: (stylePreviewAfter ? 20 : 24) * scale))
          .foregroundStyle(theme.isDark ? theme.textSecondary : StandupStyle.headingColor)
          .frame(maxWidth: .infinity, alignment: .leading)

        itemListEditor
      }
      .padding(.leading, 26 * scale)
      .padding(.trailing, 26 * scale)
      .padding(.top, 26 * scale)

      addItemButton
        .padding(.leading, style == .highlights ? 16 * scale : 26 * scale)
        .padding(.bottom, style == .tasks ? 24 * scale : 20 * scale)

      if style == .tasks {
        blockersSection
      }
    }
    .frame(maxWidth: .infinity, minHeight: max(180, 394 * scale), alignment: .topLeading)
    .background(cardShape.fill(theme.standupCardGradient))
    .clipShape(cardShape)
    .overlay(
      cardShape
        .stroke(
          theme.isDark ? theme.standupCardBorder : StandupStyle.strokeColor,
          lineWidth: 0.75
        )
    )
    .shadow(
      color: theme.isDark ? Color.black.opacity(0.1) : StandupStyle.shadowColor,
      radius: theme.isDark ? 8 : StandupStyle.shadowBlur,
      x: 0,
      y: theme.isDark ? 4 : StandupStyle.shadowDistance
    )
    .onAppear {
      setupKeyMonitor()
    }
    .onDisappear {
      removeKeyMonitor()
      onCommit()
    }
    .onChange(of: focusedItemID) { old, new in
      if old != nil && old != new { onCommit() }
    }
  }

  @ViewBuilder
  private var blockersSection: some View {
    if stylePreviewAfter {
      GeometryReader { proxy in
        DailyBlockersSection(
          scale: scale,
          title: $blockersTitle,
          items: $blockerItems,
          onCommit: onCommit, onOpenTask: onOpenTask
        )
        .frame(height: proxy.size.height * 0.85, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
      }
    } else {
      DailyBlockersSection(
        scale: scale,
        title: $blockersTitle,
        items: $blockerItems,
        onCommit: onCommit, onOpenTask: onOpenTask
      )
    }
  }

  private var itemListEditor: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical, showsIndicators: items.count > 5) {
        LazyVStack(alignment: .leading, spacing: 10 * scale) {
          ForEach(items) { item in
            let itemID = item.id
            HStack(alignment: .top, spacing: 8 * scale) {
              DailyDragHandleIcon(scale: scale)
                .frame(width: 18 * scale, height: 18 * scale)
                .padding(.top, 2 * scale)
                .contentShape(Rectangle())
                .onDrag {
                  draggedItemID = itemID
                  return NSItemProvider(object: itemID.uuidString as NSString)
                }
                .pointingHandCursorOnHover(reassertOnPressEnd: true)

              TextField("", text: bindingForItemText(id: itemID), axis: .vertical)
                .font(.custom("Figtree-Regular", size: 14 * scale))
                .foregroundStyle(theme.textPrimary)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .focused($focusedItemID, equals: itemID)
                .onSubmit {
                  onCommit()
                  addItem(after: itemID)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
              if let taskId = item.taskId {
                DailyTaskIndicator(
                  taskId: taskId, status: item.taskStatus,
                  isHighlight: style == .highlights, scale: scale, onOpen: onOpenTask)
              }
            }
            .id(itemID)
            .frame(minHeight: 22 * scale, alignment: .top)
            .contextMenu {
              Button("Remove item") { items.removeAll { $0.id == itemID } }
            }
            .onDrop(
              of: ["public.text"],
              delegate: DailyListItemDropDelegate(
                targetItemID: itemID,
                items: $items,
                draggedItemID: $draggedItemID
              )
            )
          }
        }
        .padding(.vertical, 2 * scale)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .frame(minHeight: listMinHeight, maxHeight: listViewportHeight, alignment: .topLeading)
      .onDrop(
        of: ["public.text"],
        delegate: DailyListDropToEndDelegate(
          items: $items,
          draggedItemID: $draggedItemID
        )
      )
      .onChange(of: pendingScrollTargetID) { _, newValue in
        guard let newValue else { return }
        withAnimation(.easeOut(duration: 0.15)) {
          proxy.scrollTo(newValue, anchor: .bottom)
        }
        pendingScrollTargetID = nil
      }
    }
  }

  private func bindingForItemText(id itemID: UUID) -> Binding<String> {
    Binding(
      get: {
        items.first(where: { $0.id == itemID })?.text ?? ""
      },
      set: { newValue in
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[index].text = newValue
        items[index].isUserEdited = true
      }
    )
  }

  private var addItemButton: some View {
    Button(action: { addItem(after: nil) }) {
      HStack(spacing: 6 * scale) {
        Image(systemName: "plus")
          .font(.system(size: 18 * scale, weight: .regular))
          .foregroundStyle(theme.textMuted)
          .frame(width: 18 * scale, height: 18 * scale)

        Text("Add item")
          .font(.custom("Figtree-Regular", size: 13 * scale))
          .foregroundStyle(theme.textMuted)
          .lineLimit(1)
      }
      .padding(.vertical, 6 * scale)
    }
    .buttonStyle(.plain)
    .pointingHandCursorOnHover(reassertOnPressEnd: true)
  }

  private func addItem(after itemID: UUID?) {
    let newItem = DailyBulletItem(text: "", isUserAdded: true)
    if let itemID, let index = items.firstIndex(where: { $0.id == itemID }) {
      items.insert(newItem, at: index + 1)
    } else {
      items.append(newItem)
    }

    pendingScrollTargetID = newItem.id
    focusedItemID = newItem.id
  }

  private func setupKeyMonitor() {
    removeKeyMonitor()
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard event.keyCode == 51 else { return event }
      let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      guard flags.isEmpty else { return event }
      return scheduleFocusedItemRemovalIfEmpty() ? nil : event
    }
  }

  private func removeKeyMonitor() {
    if let monitor = keyMonitor {
      NSEvent.removeMonitor(monitor)
      keyMonitor = nil
    }
  }

  private func scheduleFocusedItemRemovalIfEmpty() -> Bool {
    guard let activeFocusedItemID = focusedItemID,
      let index = items.firstIndex(where: { $0.id == activeFocusedItemID })
    else {
      return false
    }

    guard items.indices.contains(index) else {
      return false
    }

    guard items[index].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return false
    }

    DispatchQueue.main.async {
      removeItemIfStillEmpty(withID: activeFocusedItemID)
    }
    return true
  }

  private func removeItemIfStillEmpty(withID itemID: UUID) {
    guard let index = items.firstIndex(where: { $0.id == itemID }) else {
      return
    }

    guard items.indices.contains(index) else {
      return
    }

    guard items[index].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return
    }

    focusedItemID = nil
    items.remove(at: index)
  }
}

struct DailyDragHandleIcon: View {
  @Environment(\.dayflowTheme) private var theme

  let scale: CGFloat

  var body: some View {
    VStack(spacing: 2 * scale) {
      ForEach(0..<3, id: \.self) { _ in
        HStack(spacing: 2 * scale) {
          Circle()
            .fill(theme.textMuted)
            .frame(width: 2.5 * scale, height: 2.5 * scale)
          Circle()
            .fill(theme.textMuted)
            .frame(width: 2.5 * scale, height: 2.5 * scale)
        }
      }
    }
    .frame(width: 12 * scale, height: 12 * scale, alignment: .center)
  }
}

struct DailyBlockersSection: View {
  @Environment(\.dayflowTheme) private var theme
  @Environment(\.stylePreviewAfter) private var stylePreviewAfter

  let scale: CGFloat
  @Binding var title: String
  @Binding var items: [DailyBulletItem]
  var onCommit: () -> Void = {}
  var onOpenTask: (String) -> Void = { _ in }
  @State private var draggedItemID: UUID?
  @FocusState private var focusedItemID: UUID?

  var body: some View {
    VStack(alignment: .leading, spacing: 8 * scale) {
      TextField("Blockers", text: $title)
        .font(.custom("Figtree-Medium", size: 14 * scale))
        .foregroundStyle(theme.isDark ? theme.textSecondary : StandupStyle.headingColor)
        .textFieldStyle(.plain)

      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 8 * scale) {
          ForEach(items) { item in
            HStack(alignment: .top, spacing: 8 * scale) {
              DailyDragHandleIcon(scale: scale)
                .frame(width: 18 * scale, height: 18 * scale)
                .onDrag {
                  draggedItemID = item.id
                  return NSItemProvider(object: item.id.uuidString as NSString)
                }
              TextField("Fill in any blockers you may have", text: Binding(
                get: { items.first(where: { $0.id == item.id })?.text ?? "" },
                set: { text in
                  guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
                  items[index].text = text
                  items[index].isUserEdited = true
                  if items[index].taskId == nil { items[index].isUserAdded = true }
                }
              ), axis: .vertical)
              .font(.custom("Figtree-Regular", size: 14 * scale))
              .foregroundStyle(theme.textPrimary)
              .textFieldStyle(.plain)
              .lineLimit(1...4)
              .focused($focusedItemID, equals: item.id)
              .onSubmit(onCommit)
              .frame(maxWidth: .infinity, alignment: .leading)
              if let taskId = item.taskId {
                DailyTaskIndicator(
                  taskId: taskId, status: item.taskStatus,
                  scale: scale, onOpen: onOpenTask)
              }
            }
            .contextMenu {
              Button("Remove item") { items.removeAll { $0.id == item.id } }
            }
            .onDrop(of: ["public.text"], delegate: DailyListItemDropDelegate(
              targetItemID: item.id, items: $items, draggedItemID: $draggedItemID))
          }
        }
      }
      .frame(height: min(CGFloat(items.count) * 56, 112) * scale)
      Button {
        let item = DailyBulletItem(text: "", isUserAdded: true)
        items.append(item)
        focusedItemID = item.id
      } label: {
        Label("Add blocker", systemImage: "plus")
          .font(.custom("Figtree-Regular", size: 13 * scale))
          .foregroundStyle(theme.textSecondary)
      }
      .buttonStyle(.plain)
    }
    .padding(.leading, 26 * scale)
    .padding(.trailing, 26 * scale)
    .padding(.top, 14 * scale)
    .padding(.bottom, 16 * scale)
    .frame(
      maxWidth: .infinity, minHeight: 94 * scale,
      maxHeight: stylePreviewAfter ? .infinity : nil, alignment: .topLeading
    )
    .background(theme.standupBlockersFill)
    .overlay {
      Rectangle()
        .stroke(theme.standupBlockersBorder, lineWidth: max(0.7, 1 * scale))
    }
    .onChange(of: focusedItemID) { old, new in
      if old != nil && old != new { onCommit() }
    }
    .onDisappear(perform: onCommit)
  }
}

struct DailyTaskIndicator: View {
  @Environment(\.dayflowTheme) private var theme
  let taskId: String
  var status: TaskStatus?
  var isHighlight = false
  let scale: CGFloat
  var onOpen: (String) -> Void

  private var symbol: String {
    if isHighlight || status == .done { return "checkmark.circle" }
    if status == .waiting { return "clock" }
    if status == .inProgress { return "circle.lefthalf.filled" }
    return "circle"
  }

  var body: some View {
    Button { onOpen(taskId) } label: {
      Image(systemName: symbol)
        .font(.system(size: 12 * scale))
        .foregroundStyle(theme.textSecondary)
        .frame(width: 22 * scale, height: 22 * scale)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Open task in Tasks: \(status?.displayName ?? "Linked")")
    .accessibilityLabel("Open linked task, \(status?.displayName ?? "Linked")")
  }
}

struct DailyListItemDropDelegate: DropDelegate {
  let targetItemID: UUID
  @Binding var items: [DailyBulletItem]
  @Binding var draggedItemID: UUID?

  func dropEntered(info: DropInfo) {
    guard let draggedID = draggedItemID,
      draggedID != targetItemID,
      let fromIndex = items.firstIndex(where: { $0.id == draggedID }),
      let toIndex = items.firstIndex(where: { $0.id == targetItemID })
    else {
      return
    }

    withAnimation(.easeInOut(duration: 0.14)) {
      items.move(
        fromOffsets: IndexSet(integer: fromIndex),
        toOffset: toIndex > fromIndex ? toIndex + 1 : toIndex
      )
    }
  }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    DropProposal(operation: .move)
  }

  func performDrop(info: DropInfo) -> Bool {
    draggedItemID = nil
    return true
  }
}

struct DailyListDropToEndDelegate: DropDelegate {
  @Binding var items: [DailyBulletItem]
  @Binding var draggedItemID: UUID?

  func dropEntered(info: DropInfo) {
    guard let draggedID = draggedItemID,
      let fromIndex = items.firstIndex(where: { $0.id == draggedID })
    else {
      return
    }

    let endIndex = items.count
    guard fromIndex != endIndex - 1 else { return }

    withAnimation(.easeInOut(duration: 0.14)) {
      items.move(fromOffsets: IndexSet(integer: fromIndex), toOffset: endIndex)
    }
  }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    DropProposal(operation: .move)
  }

  func performDrop(info: DropInfo) -> Bool {
    draggedItemID = nil
    return true
  }
}
