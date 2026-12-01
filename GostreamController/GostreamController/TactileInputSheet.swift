import SwiftUI
import UIKit

enum TactileInputMode: Equatable, Sendable {
    case ipAddress
    case port
    case streamPath
    case channelName
    case companionPageName
    case companionVarName
    case companionVarValue

    func title(in lang: ResolvedLanguage) -> String {
        switch self {
        case .ipAddress: return L10n.t("input.ipTitle", lang)
        case .port: return L10n.t("input.portTitle", lang)
        case .streamPath: return L10n.t("input.pathTitle", lang)
        case .channelName: return L10n.t("input.channelTitle", lang)
        case .companionPageName: return L10n.t("comp.pageNameTitle", lang)
        case .companionVarName: return L10n.t("comp.varNameTitle", lang)
        case .companionVarValue: return L10n.t("comp.varValueTitle", lang)
        }
    }

    var placeholder: String {
        switch self {
        case .ipAddress: return "192.168.1.50"
        case .port: return "19010"
        case .streamPath: return "/multiview"
        case .channelName: return "CAM 1"
        case .companionPageName: return "Main"
        case .companionVarName: return "cue"
        case .companionVarValue: return "READY"
        }
    }

    func quickPresets(in lang: ResolvedLanguage) -> [String] {
        switch self {
        case .ipAddress:
            return ["192.168.1.", "192.168.0.", "10.0.0.", "127.0.0.1"]
        case .port:
            return ["19010", "8000", "16622", "8889", "8888"]
        case .streamPath:
            return ["/multiview", "/multiview/index.m3u8", "/live/stream", "/pgm"]
        case .channelName:
            switch lang {
            case .zhHant:
                return ["主機位", "全景", "特寫", "講者", "簡報", "電腦", "遠景", "備援"]
            case .en:
                return ["MAIN", "WIDE", "CLOSE", "HOST", "SLIDES", "PC", "STAGE", "BACKUP"]
            case .ja:
                return ["メイン", "引き", "寄り", "登壇者", "スライド", "PC", "全体", "予備"]
            }
        case .companionPageName:
            return ["Main", "Audio", "Cameras", "Macros", "Cues", "PTZ"]
        case .companionVarName:
            return ["cue", "status", "show", "mic_gain"]
        case .companionVarValue:
            return ["intro", "main", "qa", "end", "READY", "LIVE", "BREAK"]
        }
    }
}

@MainActor
struct TactileInputRequest: Identifiable {
    let id = UUID()
    let mode: TactileInputMode
    let initialValue: String
    let onCommit: @MainActor (String) -> Void
}

/// 兼容 iPadOS 系統鍵盤與游標的快速選項輸入彈窗；IP 模式採用 4 格分段輸入（支援繁中／英文／日文）
struct TactileInputSheet: View {
    let request: TactileInputRequest
    @Environment(\.resolvedLanguage) private var lang
    @Environment(\.dismiss) private var dismiss

    @State private var draft: String
    @FocusState private var singleFieldFocused: Bool

    @State private var ipSegments: [String]
    @FocusState private var focusedIPSegment: Int?

    init(request: TactileInputRequest) {
        self.request = request
        _draft = State(initialValue: request.initialValue)

        let rawParts = request.initialValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".", omittingEmptySubsequences: false)
            .map(String.init)
        var segs = ["", "", "", ""]
        for i in 0..<min(4, rawParts.count) {
            segs[i] = rawParts[i].filter(\.isNumber)
        }
        _ipSegments = State(initialValue: segs)
    }

    private var composedIP: String {
        ipSegments.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ".")
    }

    private var isValidComposedIP: Bool {
        ipSegments.allSatisfy { seg in
            guard !seg.isEmpty, let val = Int(seg), val >= 0, val <= 255 else { return false }
            return true
        }
    }

    private var canCommit: Bool {
        switch request.mode {
        case .ipAddress:
            return isValidComposedIP
        case .port:
            if let p = Int(draft.trimmingCharacters(in: .whitespaces)), p > 0, p <= 65535 {
                return true
            }
            return false
        case .streamPath, .channelName, .companionPageName, .companionVarName, .companionVarValue:
            return true
        }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                if request.mode == .ipAddress {
                    ipFourSegmentInputSection
                } else {
                    singleSystemInputSection
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t("input.quickPresets", lang))
                        .font(.caption.bold())
                        .foregroundStyle(Color.secondary)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(request.mode.quickPresets(in: lang), id: \.self) { preset in
                                Button(preset) {
                                    applyPreset(preset)
                                }
                                .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color(uiColor: .secondarySystemFill))
                                .foregroundStyle(Color.primary)
                                .clipShape(Capsule())
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        pasteFromClipboard()
                    } label: {
                        Label(L10n.t("input.paste", lang), systemImage: "doc.on.clipboard")
                            .font(.subheadline)
                    }
                    .buttonStyle(.bordered)

                    Button(role: .destructive) {
                        clearInput()
                    } label: {
                        Label(L10n.t("input.clear", lang), systemImage: "trash")
                            .font(.subheadline)
                    }
                    .buttonStyle(.bordered)

                    Spacer()
                }

                Spacer(minLength: 0)
            }
            .padding(20)
            .navigationTitle(request.mode.title(in: lang))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("input.cancel", lang)) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("input.confirm", lang)) {
                        commitAndDismiss()
                    }
                    .bold()
                    .disabled(!canCommit)
                }
            }
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    if request.mode == .ipAddress {
                        if let firstEmpty = ipSegments.firstIndex(where: { $0.isEmpty }) {
                            focusedIPSegment = firstEmpty
                        } else {
                            focusedIPSegment = 3
                        }
                    } else {
                        singleFieldFocused = true
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var ipFourSegmentInputSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(0..<4, id: \.self) { index in
                    TextField(
                        ipPlaceholder(for: index),
                        text: Binding(
                            get: { ipSegments[index] },
                            set: { handleIPSegmentInput($0, at: index) }
                        )
                    )
                    .keyboardType(.numberPad)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.center)
                    .font(.system(size: 22, weight: .semibold, design: .monospaced))
                    .focused($focusedIPSegment, equals: index)
                    .submitLabel(index < 3 ? .next : .done)
                    .onSubmit {
                        if index < 3 {
                            focusedIPSegment = index + 1
                        } else if canCommit {
                            commitAndDismiss()
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(Color(uiColor: .tertiarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(
                                focusedIPSegment == index ? Color.accentColor : Color(uiColor: .separator),
                                lineWidth: focusedIPSegment == index ? 2 : 1
                            )
                    )

                    if index < 3 {
                        Text(".")
                            .font(.system(size: 26, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.secondary)
                    }
                }
            }

            HStack(spacing: 6) {
                Image(systemName: isValidComposedIP ? "checkmark.circle.fill" : "info.circle")
                    .foregroundStyle(isValidComposedIP ? Color.green : Color.secondary)
                    .font(.caption)
                Text(isValidComposedIP ? L10n.validIPv4(composedIP, lang) : L10n.t("input.ipHint", lang))
                    .font(.caption)
                    .foregroundStyle(isValidComposedIP ? Color.green : Color.secondary)
            }
        }
    }

    private func ipPlaceholder(for index: Int) -> String {
        switch index {
        case 0: return "192"
        case 1: return "168"
        case 2: return "1"
        default: return "50"
        }
    }

    private func handleIPSegmentInput(_ newValue: String, at index: Int) {
        if newValue.contains(".") {
            let splitParts = newValue.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            if splitParts.count >= 4 {
                for i in 0..<4 {
                    ipSegments[i] = clampOctet(splitParts[i])
                }
                focusedIPSegment = 3
                return
            } else {
                let cleaned = clampOctet(newValue)
                ipSegments[index] = cleaned
                if index < 3 {
                    focusedIPSegment = index + 1
                }
                return
            }
        }

        let cleaned = clampOctet(newValue)
        ipSegments[index] = cleaned

        if cleaned.count == 3 && index < 3 {
            focusedIPSegment = index + 1
        }
    }

    private func clampOctet(_ raw: String) -> String {
        let digits = String(raw.filter(\.isNumber).prefix(3))
        guard !digits.isEmpty else { return "" }
        if let val = Int(digits), val > 255 {
            return "255"
        }
        return digits
    }

    private var singleSystemInputSection: some View {
        HStack(spacing: 8) {
            TextField(request.mode.placeholder, text: $draft)
                .keyboardType(systemKeyboardType)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($singleFieldFocused)
                .font(.system(size: 20, weight: .medium, design: .monospaced))
                .onChange(of: draft) { _, newValue in
                    if request.mode == .port {
                        let digits = String(newValue.filter(\.isNumber).prefix(5))
                        if digits != newValue {
                            draft = digits
                        }
                    }
                }
                .onSubmit {
                    if canCommit {
                        commitAndDismiss()
                    }
                }

            if !draft.isEmpty {
                Button {
                    draft = ""
                    singleFieldFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
        .background(Color(uiColor: .tertiarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(singleFieldFocused ? Color.accentColor : Color(uiColor: .separator), lineWidth: singleFieldFocused ? 2 : 1)
        )
    }

    private var systemKeyboardType: UIKeyboardType {
        switch request.mode {
        case .ipAddress, .port: return .numberPad
        case .streamPath: return .URL
        case .channelName, .companionPageName, .companionVarName, .companionVarValue: return .default
        }
    }

    private func applyPreset(_ preset: String) {
        if request.mode == .ipAddress {
            let parts = preset.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            var next = ["", "", "", ""]
            for i in 0..<min(4, parts.count) {
                next[i] = clampOctet(parts[i])
            }
            ipSegments = next
            focusedIPSegment = next.firstIndex(where: { $0.isEmpty }) ?? 3
        } else {
            draft = preset
            singleFieldFocused = true
        }
    }

    private func pasteFromClipboard() {
        guard let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !pasted.isEmpty else { return }

        if request.mode == .ipAddress {
            let parts = pasted.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            var next = ["", "", "", ""]
            for i in 0..<min(4, parts.count) {
                next[i] = clampOctet(parts[i])
            }
            ipSegments = next
            focusedIPSegment = next.firstIndex(where: { $0.isEmpty }) ?? 3
        } else {
            draft = pasted
            singleFieldFocused = true
        }
    }

    private func clearInput() {
        if request.mode == .ipAddress {
            ipSegments = ["", "", "", ""]
            focusedIPSegment = 0
        } else {
            draft = ""
            singleFieldFocused = true
        }
    }

    private func commitAndDismiss() {
        if request.mode == .ipAddress {
            request.onCommit(composedIP)
        } else {
            request.onCommit(draft.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        dismiss()
    }
}

struct TactileValueField: View {
    let icon: String?
    let iconColor: Color
    let placeholder: String
    let value: String
    let onTap: @MainActor () -> Void

    init(
        icon: String? = nil,
        iconColor: Color = .secondary,
        placeholder: String,
        value: String,
        onTap: @MainActor @escaping () -> Void
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.placeholder = placeholder
        self.value = value
        self.onTap = onTap
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon)
                        .foregroundStyle(iconColor)
                        .font(.caption)
                }
                Text(value.isEmpty ? placeholder : value)
                    .font(.system(size: 13.5, design: .monospaced))
                    .foregroundStyle(value.isEmpty ? Color.secondary : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(Color(uiColor: .tertiarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color(uiColor: .separator), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
