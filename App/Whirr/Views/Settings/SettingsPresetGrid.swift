import DesignSystem
import SwiftUI

/// Settings → Playback's chip grid, used for the default speed and the sleep timers. It is the
/// player speed card's `PresetCapsule` in the same balanced grid (six chips are 3 + 3), so
/// Settings and the player read as one control.
///
/// The page's toolbar Edit button drives it through `editMode`: editing gives each removable chip
/// the system's red remove badge, adds a + chip while there is room, and stops chips selecting.
struct SettingsPresetGrid<ID: Hashable>: View {
  struct Chip: Identifiable {
    let id: ID
    let title: String
    let accessibilityLabel: String
    var isSelected = false
    var isRemovable = false
  }

  private enum Cell: Identifiable {
    case chip(Chip)
    case add

    var id: AnyHashable {
      switch self {
      case .chip(let chip): AnyHashable(chip.id)
      case .add: AnyHashable("add")
      }
    }
  }

  let chips: [Chip]
  let offersAdd: Bool
  let addLabel: String
  /// Nil when a chip only shows a value, as the sleep timers do.
  var onSelect: ((ID) -> Void)? = nil
  let onRemove: (ID) -> Void
  let onAdd: () -> Void

  @Environment(\.editMode) private var editMode
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @ScaledMetric(relativeTo: .body) private var addHeight: CGFloat = WhirrMetric.minimumTouchTarget

  private var isEditing: Bool { editMode?.wrappedValue.isEditing == true }

  var body: some View {
    let cells = chips.map(Cell.chip) + (offersAdd ? [Cell.add] : [])
    let columns = max(
      PlaybackRateMenuPresentation.gridColumnCount(
        optionCount: cells.count, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize),
      1)

    // A plain `Grid`, as the speed card uses: equal columns, and the last row left-aligned.
    Grid(horizontalSpacing: WhirrSpacing.xSmall, verticalSpacing: WhirrSpacing.small) {
      ForEach(Array(stride(from: 0, to: cells.count, by: columns)), id: \.self) { start in
        GridRow {
          ForEach(cells[start..<min(start + columns, cells.count)]) { cell in
            switch cell {
            case .chip(let chip): chipView(chip)
            case .add: addButton
            }
          }
        }
      }
    }
    // Room above the first row for the remove badges, which sit over the chips' corners.
    .padding(.vertical, WhirrSpacing.xSmall)
  }

  private func chipView(_ chip: Chip) -> some View {
    PresetCapsule(
      title: chip.title, isSelected: chip.isSelected,
      action: isEditing ? nil : onSelect.map { select in { select(chip.id) } }
    )
    .accessibilityLabel(chip.accessibilityLabel)
    .overlay(alignment: .topLeading) {
      if isEditing && chip.isRemovable {
        removeBadge(chip)
      }
    }
  }

  /// The red minus a List row shows in editing, so removal looks like the system's own.
  private func removeBadge(_ chip: Chip) -> some View {
    Button {
      withAnimation { onRemove(chip.id) }
    } label: {
      Image(systemName: "minus.circle.fill")
        .font(.title3)
        .symbolRenderingMode(.palette)
        .foregroundStyle(.white, .red)
        .frame(width: 28, height: 28)
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .offset(x: -9, y: -9)
    .transition(.scale.combined(with: .opacity))
    .accessibilityLabel("Remove \(chip.accessibilityLabel)")
  }

  private var addButton: some View {
    Button(action: onAdd) {
      Image(systemName: "plus")
        .font(.body.weight(.semibold))
        .foregroundStyle(AppChrome.brandTint)
        .frame(maxWidth: .infinity)
        .frame(height: addHeight)
        .background(Capsule().fill(Color(uiColor: .tertiarySystemFill)))
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .transition(.scale.combined(with: .opacity))
    .accessibilityLabel(addLabel)
  }
}
