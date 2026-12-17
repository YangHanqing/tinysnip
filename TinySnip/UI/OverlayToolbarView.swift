import SwiftUI

struct OverlayToolbarView: View {
    @Bindable var session: CaptureSessionState
    enum Part: Equatable {
        case main
        case accessories(above: Bool)
    }

    let part: Part
    var maximumWidth: CGFloat? = nil
    var maximumAccessoryHeight: CGFloat? = nil
    var isConfirmingDiscard = false
    let onCopyText: () -> Void
    let onSavePNG: () -> Void
    let onCancel: () -> Void
    let onCopyImage: () -> Void
    let onCancelOCR: () -> Void
    let onContentMutated: () -> Void
    let onRetryAction: (StatusRetryAction) -> Void
    let onLayoutChange: () -> Void
    var onDiscardConfirmationChange: (Bool) -> Void = { _ in }

    private let accent = Color(nsColor: NSColor(srgbRed: 0.06, green: 0.72, blue: 0.48, alpha: 1))

    var body: some View {
        switch part {
        case .main:
            horizontallyFitted(height: 38) { mainBarView }
                .onChange(of: session.activeTool) { onLayoutChange() }
                .onChange(of: session.visibleStatusBanner) { onLayoutChange() }
                .onChange(of: session.isRedactingText) { onLayoutChange() }
        case .accessories(let above):
            if let maximumAccessoryHeight {
                ScrollView(.vertical) { accessoryStack(above: above) }
                    .scrollIndicators(.hidden)
                    .frame(height: maximumAccessoryHeight)
            } else {
                accessoryStack(above: above)
            }
        }
    }

    private func accessoryStack(above: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 8) {
            if above {
                statusBannerView
            }
            if session.activeTool != nil {
                horizontallyFitted(height: 45) { optionBarView }
            }
            if !above {
                statusBannerView
            }
        }
        .frame(maxWidth: maximumWidth, alignment: .trailing)
    }

    @ViewBuilder
    private func horizontallyFitted<Content: View>(height: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        if let maximumWidth {
            ViewThatFits(in: .horizontal) {
                content()
                ScrollView(.horizontal) { content() }
                    .scrollIndicators(.hidden)
                    .frame(width: maximumWidth, height: height)
            }
            .frame(maxWidth: maximumWidth, alignment: .trailing)
        } else {
            content()
        }
    }

    private var mainBarView: some View {
        HStack(spacing: 4) {
            toolButton(
                systemImage: "cursorarrow",
                help: "选择与移动标注",
                isActive: session.activeTool == nil
            ) {
                session.activeTool = nil
            }
            toolButton(
                systemImage: "arrow.up.right",
                help: "箭头",
                isActive: session.activeTool == .arrow
            ) {
                session.selectTool(.arrow)
            }
            toolButton(
                systemImage: session.selectedShapeKind.systemImage,
                help: "形状（矩形 / 椭圆，按住 Shift 绘制正形）",
                isActive: session.activeTool == .shape
            ) {
                session.selectTool(.shape)
            }
            toolButton(
                systemImage: "scribble.variable",
                help: "画笔",
                isActive: session.activeTool == .brush
            ) {
                session.selectTool(.brush)
            }
            Button {
                session.selectTool(.text)
            } label: {
                Text("T")
                    .font(.system(size: 14.5, weight: .semibold, design: .serif))
                    .foregroundStyle(session.activeTool == .text ? accent : .primary)
                    .frame(width: 28, height: 26)
                    .background(session.activeTool == .text ? accent.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .help("文字")
            .accessibilityLabel("文字")
            toolButton(
                systemImage: session.selectedRedactStyle.systemImage,
                help: "隐私遮盖或装饰性模糊",
                isActive: session.activeTool == .redact
            ) {
                session.selectTool(.redact)
            }

            barDivider

            actionIconButton(systemImage: "trash", help: "删除选中标注 (⌫)") {
                session.deleteSelectedAnnotation()
                onContentMutated()
            }
            .disabled(!session.hasSelectedAnnotation)
            .opacity(session.hasSelectedAnnotation ? 1 : 0.4)

            actionIconButton(systemImage: "arrow.uturn.backward", help: "撤销标注 (⌘Z)") {
                if session.undo() {
                    onContentMutated()
                }
            }
            .disabled(!session.canUndo)
            .opacity(session.canUndo ? 1 : 0.4)

            barDivider

            actionIconButton(
                systemImage: "doc.text.viewfinder",
                help: "识别选区文字并复制纯文本",
                isLoading: session.isRunningOCR,
                action: onCopyText
            )
            .disabled(session.isBusyWithOCR || session.imageDeliveryBlockedByRedaction)
            .opacity(session.imageDeliveryBlockedByRedaction ? 0.45 : 1)

            actionIconButton(systemImage: "square.and.arrow.down", help: "导出带标注的 PNG 文件", action: onSavePNG)
                .disabled(session.imageDeliveryBlockedByRedaction)
                .opacity(session.imageDeliveryBlockedByRedaction ? 0.45 : 1)

            barDivider

            actionIconButton(systemImage: "xmark", help: "取消 (Esc)") {
                onCancel()
            }

            Button(action: onCopyImage) {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .bold))
                }
                .foregroundStyle(.white)
                .frame(width: 30, height: 26)
                .background(accent, in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .disabled(session.imageDeliveryBlockedByRedaction)
            .opacity(session.imageDeliveryBlockedByRedaction ? 0.45 : 1)
            .help("复制图片 (Enter)")
            .accessibilityLabel("复制图片 (Enter)")
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.primary.opacity(0.14), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.22), radius: 10, x: 0, y: 4)
    }

    @ViewBuilder
    private var optionBarView: some View {
        if let tool = session.activeTool {
            HStack(spacing: 8) {
                switch tool {
                case .shape:
                    ForEach(ShapeKind.allCases) { kind in
                        modePill(title: kind.title, systemImage: kind.systemImage, selected: session.selectedShapeKind == kind) {
                            session.selectedShapeKind = kind
                        }
                    }
                    barDivider
                    lineWidthPicker
                    barDivider
                    colorPicker
                case .arrow, .brush:
                    lineWidthPicker
                    barDivider
                    colorPicker
                case .text:
                    fontSizePicker
                    barDivider
                    colorPicker
                case .redact:
                    redactTextOnlyToggle
                    barDivider
                    redactLevelPicker
                    barDivider
                    ForEach([RedactStyle.mosaic, .blur]) { style in
                        modePill(title: style.title, systemImage: style.systemImage, selected: session.selectedRedactStyle == style) {
                            session.selectedRedactStyle = style
                        }
                        .help(style == .mosaic
                              ? String(localized: "不透明方块会完全替换遮盖区域内的原图像素。")
                              : String(localized: "装饰性模糊仍取样原图，不适合隐藏敏感信息。"))
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.12), lineWidth: 0.6))
            .shadow(color: .black.opacity(0.18), radius: 8, x: 0, y: 3)
        }
    }

    @ViewBuilder
    private var statusBannerView: some View {
        if let banner = session.visibleStatusBanner {
            let confirmingDiscard = isConfirmingDiscard && banner.additionalActions.contains(.discardTextRedaction)
            VStack(alignment: .trailing, spacing: 6) {
                if confirmingDiscard {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("放弃后，选区内可能仍有未打码文字。")
                            .font(.system(size: 12, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 6) {
                        Button("取消") { onDiscardConfirmationChange(false) }
                        Button("确认放弃", role: .destructive) {
                            onRetryAction(.discardTextRedaction)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                } else {
                    HStack(spacing: 8) {
                        if banner.isProgress {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                                .foregroundStyle(banner.isError ? Color.orange : accent)
                                .font(.system(size: 12.5))
                        }
                        Text(banner.message)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(banner.message)
                        if banner.canCancelOCR {
                            Button("取消", action: onCancelOCR)
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .fixedSize()
                        } else if banner.additionalActions.isEmpty, let retry = banner.retryAction {
                            statusActionButton(retry)
                        }
                    }
                    if !banner.additionalActions.isEmpty {
                        let actions = (banner.retryAction.map { [$0] } ?? []) + banner.additionalActions
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) { statusActionButtons(actions) }
                            VStack(alignment: .trailing, spacing: 4) { statusActionButtons(actions) }
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.14), lineWidth: 0.6))
            .shadow(color: .black.opacity(0.16), radius: 6, x: 0, y: 2)
        }
    }

    private func statusActionButtons(_ actions: [StatusRetryAction]) -> some View {
        ForEach(actions.indices, id: \.self) { index in
            statusActionButton(actions[index])
        }
    }

    @ViewBuilder
    private func statusActionButton(_ action: StatusRetryAction) -> some View {
        switch action {
        case .approveTextRedaction:
            Button("确认打码") { onRetryAction(action) }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .controlSize(.small)
                .fixedSize()
        case .coverTextRedactionRegion:
            Button("整块遮盖") { onRetryAction(action) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
        case .discardTextRedaction:
            Button("放弃这次打码") { onDiscardConfirmationChange(true) }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .fixedSize()
        default:
            Button("重试") { onRetryAction(action) }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .fixedSize()
        }
    }

    private var lineWidthPicker: some View {
        HStack(spacing: 4) {
            ForEach(CaptureSessionState.lineWidthPresets, id: \.self) { width in
                let isSelected = abs(session.selectedLineWidth - width) < 0.2
                Button {
                    session.selectedLineWidth = width
                } label: {
                    Circle()
                        .fill(isSelected ? accent : Color.primary.opacity(0.7))
                        .frame(width: width + 4, height: width + 4)
                        .frame(width: 22, height: 22)
                        .background(isSelected ? accent.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var fontSizePicker: some View {
        HStack(spacing: 4) {
            ForEach(CaptureSessionState.fontSizePresets, id: \.self) { size in
                let label: LocalizedStringKey = size < 17 ? "小" : (size < 21 ? "中" : "大")
                let isSelected = abs(session.selectedFontSize - size) < 0.5
                compactTextOptionButton(isSelected: isSelected) {
                    session.selectedFontSize = size
                    if let editingID = session.editingTextAnnotationID,
                       let idx = session.annotations.firstIndex(where: { $0.id == editingID }),
                       case let .text(origin, text, color, _) = session.annotations[idx].kind {
                        session.annotations[idx].kind = .text(origin: origin, text: text, color: color, fontSize: size)
                        onContentMutated()
                    }
                } label: {
                    Text(label)
                }
            }
        }
    }

    private var redactLevelPicker: some View {
        HStack(spacing: 4) {
            ForEach(RedactLevel.allCases) { level in
                let isSelected = session.selectedRedactLevel == level
                compactTextOptionButton(isSelected: isSelected) {
                    session.selectedRedactLevel = level
                    guard !session.isRedactingText else { return }
                    if session.applySelectedRedactLevelToLiveTargets() {
                        onContentMutated()
                    }
                } label: {
                    Text(session.selectedRedactStyle == .mosaic ? privacyTileSizeLabel(level) : level.title)
                }
                .help(session.selectedRedactStyle == .mosaic
                      ? String(localized: "只改变方块大小，各档都完全遮盖。")
                      : String(localized: "虚化等级：\(level.title)"))
            }
        }
    }

    private func privacyTileSizeLabel(_ level: RedactLevel) -> String {
        switch level {
        case .light: String(localized: "小格")
        case .medium: String(localized: "中格")
        case .heavy: String(localized: "大格")
        }
    }

    private var redactTextOnlyToggle: some View {
        HStack(spacing: 6) {
            // Checked and unchecked checkboxes report different ideal sizes.
            // Stack both so the slot never changes and the toolbar stays put.
            ZStack(alignment: .leading) {
                textOnlyCheckbox(isOn: .constant(false))
                    .hidden()
                textOnlyCheckbox(isOn: .constant(true))
                    .hidden()
                textOnlyCheckbox(isOn: $session.redactTextOnly)
            }
            if session.isRedactingText {
                ProgressView()
                    .controlSize(.mini)
            }
        }
        .disabled(session.isBusyWithOCR)
        .opacity(session.isBusyWithOCR ? 0.6 : 1)
        .help("只处理框内识别到的文字，可能漏字。敏感内容请遮盖整个区域。")
        .accessibilityLabel("仅处理文字")
    }

    private func textOnlyCheckbox(isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text("仅处理文字")
        }
        .toggleStyle(.checkbox)
        .controlSize(.small)
        .font(.system(size: 12, weight: .medium))
        .tint(accent)
        .fixedSize()
    }

    private func compactTextOptionButton<Label: View>(
        isSelected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) -> some View {
        Button(action: action) {
            label()
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? accent : .primary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(isSelected ? accent.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
    }

    private var colorPicker: some View {
        HStack(spacing: 5) {
            ForEach(AnnotationColor.allCases) { color in
                let isSelected = session.selectedColor == color
                Button {
                    session.selectedColor = color
                    if let editingID = session.editingTextAnnotationID,
                       let idx = session.annotations.firstIndex(where: { $0.id == editingID }),
                       case let .text(origin, text, _, fontSize) = session.annotations[idx].kind {
                        session.annotations[idx].kind = .text(origin: origin, text: text, color: color, fontSize: fontSize)
                        onContentMutated()
                    }
                } label: {
                    Circle()
                        .fill(color.swiftUIColor)
                        .frame(width: 14, height: 14)
                        .overlay(
                            Circle()
                                .stroke(color == .white ? Color.black.opacity(0.35) : Color.white.opacity(0.7), lineWidth: 1)
                        )
                        .overlay(
                            Circle()
                                .stroke(accent, lineWidth: isSelected ? 2 : 0)
                                .padding(-2.5)
                        )
                }
                .buttonStyle(.plain)
                .help(color.title)
            }
        }
    }

    private func toolButton(systemImage: String, help: LocalizedStringKey, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(isActive ? accent : .primary)
                .frame(width: 28, height: 26)
                .background(isActive ? accent.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(Text(help))
    }

    private func actionIconButton(
        systemImage: String,
        help: LocalizedStringKey,
        isLoading: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .opacity(isLoading ? 0 : 1)
                .frame(width: 28, height: 26)
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .overlay {
            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .help(help)
        .accessibilityLabel(Text(help))
    }

    private func modePill(title: String, systemImage: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .medium))
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
            }
            .foregroundStyle(selected ? accent : .primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(selected ? accent.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    private var barDivider: some View {
        Divider()
            .frame(height: 16)
            .padding(.horizontal, 2)
    }
}
