import SwiftUI

/// 專為 iPad 觸控設計的 Companion 按鍵設定彈窗
struct CompanionButtonEditorSheet: View {
    @Bindable var companion: CompanionStore
    let coord: CompanionCoord
    let runtime: CompanionKeyRuntimeState?

    @Environment(\.resolvedLanguage) private var lang
    @Environment(\.dismiss) private var dismiss

    @State private var label: String
    @State private var subtitle: String
    @State private var iconName: String
    @State private var bgHex: String?
    @State private var textHex: String?
    @State private var triggerBehavior: CompanionTriggerBehavior
    @State private var syncStyleToServer: Bool

    init(companion: CompanionStore, coord: CompanionCoord, runtime: CompanionKeyRuntimeState?) {
        self.companion = companion
        self.coord = coord
        self.runtime = runtime
        let existing = companion.buttonConfig(page: coord.page, row: coord.row, column: coord.col)
        _label = State(initialValue: existing.label ?? runtime?.text ?? "")
        _subtitle = State(initialValue: existing.subtitle ?? "")
        _iconName = State(initialValue: existing.iconName ?? "")
        _bgHex = State(initialValue: existing.bgHex)
        _textHex = State(initialValue: existing.textHex)
        _triggerBehavior = State(initialValue: existing.triggerBehavior)
        _syncStyleToServer = State(initialValue: existing.syncStyleToServer)
    }

    private var previewBgColor: Color {
        CompanionVisualCodec.color(
            from: bgHex ?? runtime?.colorHex,
            fallback: Color(red: 0.14, green: 0.17, blue: 0.22)
        )
    }

    private var previewTextColor: Color {
        CompanionVisualCodec.color(
            from: textHex ?? runtime?.textColorHex,
            fallback: .white
        )
    }

    private var previewDisplayLabel: String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let rt = runtime?.text, !rt.isEmpty { return rt }
        return coord.key
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    previewAndTemplatesSection
                    textFieldsSection
                    triggerBehaviorSection
                    colorsSection
                    iconsSection
                    syncAndActionsSection
                }
                .padding(20)
            }
            .background(Color(red: 0.08, green: 0.10, blue: 0.13))
            .navigationTitle("\(L10n.t("comp.editorTitle", lang)) · \(coord.key)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("input.cancel", lang)) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("input.confirm", lang)) {
                        saveAndDismiss()
                    }
                    .bold()
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - 預覽鍵帽與快速範本

    private var previewAndTemplatesSection: some View {
        HStack(spacing: 16) {
            VStack(spacing: 6) {
                if !iconName.isEmpty {
                    Image(systemName: iconName)
                        .font(.system(size: 20, weight: .semibold))
                }
                Text(previewDisplayLabel)
                    .font(.system(size: 15, weight: .bold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                if !subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .opacity(0.8)
                        .lineLimit(1)
                }
            }
            .frame(width: 118, height: 96)
            .padding(8)
            .background(previewBgColor)
            .foregroundStyle(previewTextColor)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.white.opacity(0.35), lineWidth: 1.5)
            )
            .overlay(alignment: .topLeading) {
                Text(coord.key)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(previewTextColor.opacity(0.75))
                    .padding(6)
            }
            .overlay(alignment: .topTrailing) {
                if triggerBehavior != .tap {
                    Image(systemName: triggerBehavior.symbolName)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(previewTextColor.opacity(0.85))
                        .padding(6)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.t("comp.editorTemplates", lang))
                    .font(.caption.bold())
                    .foregroundStyle(Color.secondary)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    ForEach(CompanionButtonTemplate.builtIn) { tpl in
                        Button {
                            label = tpl.label
                            bgHex = tpl.bgHex
                            textHex = tpl.textHex
                            iconName = tpl.iconName
                            triggerBehavior = tpl.behavior
                        } label: {
                            Text(tpl.label)
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .frame(maxWidth: .infinity)
                                .frame(height: 34)
                                .background(CompanionVisualCodec.color(from: tpl.bgHex, fallback: .gray))
                                .foregroundStyle(CompanionVisualCodec.color(from: tpl.textHex, fallback: .white))
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(Color(red: 0.11, green: 0.13, blue: 0.18))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - 主標題與副標題

    private var textFieldsSection: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("comp.editorText", lang))
                    .font(.caption.bold())
                    .foregroundStyle(Color.secondary)
                TextField(runtime?.text ?? coord.key, text: $label)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("comp.editorSubtitle", lang))
                    .font(.caption.bold())
                    .foregroundStyle(Color.secondary)
                TextField("Optional note", text: $subtitle)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
            }
        }
    }

    // MARK: - 觸發手感

    private var triggerBehaviorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("comp.editorTrigger", lang))
                .font(.caption.bold())
                .foregroundStyle(Color.secondary)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                ForEach(CompanionTriggerBehavior.allCases) { behavior in
                    let isSelected = triggerBehavior == behavior
                    Button {
                        triggerBehavior = behavior
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: behavior.symbolName)
                                .font(.subheadline)
                            Text(behavior.displayName(in: lang))
                                .font(.system(size: 13, weight: .semibold))
                            Spacer()
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color.blue)
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .background(isSelected ? Color.blue.opacity(0.22) : Color(red: 0.13, green: 0.15, blue: 0.20))
                        .foregroundStyle(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9)
                                .stroke(isSelected ? Color.blue : Color(white: 0.24), lineWidth: isSelected ? 1.5 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 色彩選擇

    private var colorsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.t("comp.editorBgColor", lang))
                        .font(.caption.bold())
                        .foregroundStyle(Color.secondary)
                    Spacer()
                    if bgHex != nil {
                        Button("Auto (Server)") {
                            bgHex = nil
                        }
                        .font(.caption)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(CompanionColorSwatch.backgroundPalette) { swatch in
                            let selected = bgHex?.lowercased() == swatch.hex.lowercased()
                            Button {
                                bgHex = swatch.hex
                            } label: {
                                Circle()
                                    .fill(CompanionVisualCodec.color(from: swatch.hex, fallback: .gray))
                                    .frame(width: 36, height: 36)
                                    .overlay(
                                        Circle()
                                            .stroke(selected ? Color.white : Color.white.opacity(0.25), lineWidth: selected ? 3 : 1)
                                    )
                                    .overlay {
                                        if selected {
                                            Image(systemName: "checkmark")
                                                .font(.caption.bold())
                                                .foregroundStyle(Color.white)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.t("comp.editorTextColor", lang))
                        .font(.caption.bold())
                        .foregroundStyle(Color.secondary)
                    Spacer()
                    if textHex != nil {
                        Button("Auto") {
                            textHex = nil
                        }
                        .font(.caption)
                    }
                }

                HStack(spacing: 10) {
                    ForEach(CompanionColorSwatch.textPalette) { swatch in
                        let selected = textHex?.lowercased() == swatch.hex.lowercased()
                        Button {
                            textHex = swatch.hex
                        } label: {
                            Circle()
                                .fill(CompanionVisualCodec.color(from: swatch.hex, fallback: .white))
                                .frame(width: 30, height: 30)
                                .overlay(
                                    Circle()
                                        .stroke(selected ? Color.blue : Color.gray.opacity(0.6), lineWidth: selected ? 3 : 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - 圖示

    private var iconsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.t("comp.editorIcon", lang))
                .font(.caption.bold())
                .foregroundStyle(Color.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CompanionColorSwatch.iconOptions, id: \.self) { symbol in
                        let selected = iconName == symbol
                        Button {
                            iconName = symbol
                        } label: {
                            Group {
                                if symbol.isEmpty {
                                    Text("None")
                                        .font(.caption2.bold())
                                } else {
                                    Image(systemName: symbol)
                                        .font(.system(size: 16))
                                }
                            }
                            .frame(width: 44, height: 38)
                            .background(selected ? Color.blue.opacity(0.28) : Color(red: 0.14, green: 0.17, blue: 0.22))
                            .foregroundStyle(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(selected ? Color.blue : Color(white: 0.24), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - 同步選項與按鈕列

    private var syncAndActionsSection: some View {
        VStack(spacing: 12) {
            Toggle(L10n.t("comp.editorPushStyle", lang), isOn: $syncStyleToServer)
                .font(.subheadline)

            HStack(spacing: 10) {
                Button {
                    companion.swapSource = coord
                    dismiss()
                } label: {
                    Label(L10n.t("comp.editorSwap", lang), systemImage: "arrow.left.arrow.right")
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                }
                .buttonStyle(.bordered)

                Button(role: .destructive) {
                    companion.clearButtonConfig(page: coord.page, row: coord.row, column: coord.col)
                    dismiss()
                } label: {
                    Label(L10n.t("comp.editorReset", lang), systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func saveAndDismiss() {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSub = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let cfg = CompanionButtonConfig(
            label: trimmedLabel.isEmpty ? nil : trimmedLabel,
            subtitle: trimmedSub.isEmpty ? nil : trimmedSub,
            iconName: iconName.isEmpty ? nil : iconName,
            bgHex: bgHex,
            textHex: textHex,
            triggerBehavior: triggerBehavior,
            syncStyleToServer: syncStyleToServer
        )
        companion.updateButtonConfig(page: coord.page, row: coord.row, column: coord.col, config: cfg)
        dismiss()
    }
}
