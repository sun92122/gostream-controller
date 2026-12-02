import SwiftUI

/// 下層常駐實體感導播控制區：PGM/PVW 8 路紅綠鍵、USK/DSK、Macro、CUT/AUTO/FTB 與虛擬 T-Bar
struct ConsoleView: View {
    @Bindable var store: SwitcherStore
    @State private var ftbBlinkOn = false

    private let styles = ["MIX", "DIP", "WIPE"]

    var body: some View {
        HStack(spacing: 16) {
            // 左側主控區：圖層快取 + PGM + PVW
            VStack(spacing: 12) {
                quickControlBar
                busRow(title: "PGM", isPGM: true)
                busRow(title: "PVW", isPGM: false)
            }
            .frame(maxWidth: .infinity)

            // 右側轉場區：CUT / AUTO / FTB + 虛擬 T-Bar
            HStack(spacing: 14) {
                transitionButtons
                VirtualTBar(
                    value: store.displayedTBar,
                    onChange: { store.setTBar($0) },
                    onEnd: { store.setTBar($0, force: true) }
                )
                .frame(width: 66)
            }
            .padding(.leading, 8)
        }
        .padding(16)
        .background(Color(red: 0.08, green: 0.10, blue: 0.13))
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(Color(white: 0.22)),
            alignment: .top
        )
        .task(id: store.ftbStatus) {
            guard store.ftbStatus == 2 else {
                ftbBlinkOn = false
                return
            }
            while !Task.isCancelled && store.ftbStatus == 2 {
                ftbBlinkOn.toggle()
                try? await Task.sleep(for: .milliseconds(450))
            }
        }
    }

    // MARK: - 上排快取列（USK / DSK / Style / Macro）

    private var quickControlBar: some View {
        let caps = store.capabilities
        return HStack(spacing: 12) {
            if caps.keyCount > 0 {
                // USK
                HStack(spacing: 6) {
                    Text("USK")
                        .font(.caption2.monospaced().bold())
                        .foregroundStyle(.secondary)
                    ForEach(0..<caps.keyCount, id: \.self) { idx in
                        let active = store.uskOnAir[idx] ?? false
                        SmallPadButton(
                            title: "KEY \(idx + 1)",
                            active: active,
                            activeColor: .orange
                        ) {
                            store.toggleUSK(idx)
                        }
                    }
                }

                Divider().frame(height: 28)
            }

            if caps.dskCount > 0 {
                // DSK
                HStack(spacing: 6) {
                    Text("DSK")
                        .font(.caption2.monospaced().bold())
                        .foregroundStyle(.secondary)
                    ForEach(0..<caps.dskCount, id: \.self) { idx in
                        let active = store.dskOnAir[idx] ?? false
                        SmallPadButton(
                            title: "DSK \(idx + 1)",
                            active: active,
                            activeColor: .red
                        ) {
                            store.toggleDSK(idx)
                        }
                    }
                }

                Divider().frame(height: 28)
            }

            // Transition Style
            HStack(spacing: 6) {
                ForEach(styles, id: \.self) { style in
                    SmallPadButton(
                        title: style,
                        active: store.transitionStyle == style,
                        activeColor: .blue
                    ) {
                        store.setTransitionStyle(style)
                    }
                }
            }

            Spacer()

            // Macro Quick Triggers (M1..M4 -> 0-based index 0..3)
            HStack(spacing: 6) {
                Text("MACRO")
                    .font(.caption2.monospaced().bold())
                    .foregroundStyle(.secondary)
                ForEach(1...4, id: \.self) { slot in
                    let running = store.macroRunning[slot - 1] ?? false
                    SmallPadButton(
                        title: "M\(slot)",
                        active: running,
                        activeColor: .purple
                    ) {
                        store.runMacro(slot: slot)
                    }
                }
            }
        }
    }

    // MARK: - PGM / PVW 動態輸入切換列（支援 4/8+ 路機型）

    private func busRow(title: String, isPGM: Bool) -> some View {
        let sources = store.capabilities.inputSources
        return HStack(spacing: 8) {
            Text(title)
                .font(.caption.monospaced().bold())
                .foregroundStyle(isPGM ? Color(red: 1.0, green: 0.45, blue: 0.52) : Color(red: 0.30, green: 0.88, blue: 0.55))
                .frame(width: 38, alignment: .leading)

            if sources.count <= 8 {
                ForEach(sources, id: \.self) { ch in
                    busButton(for: ch, isPGM: isPGM, fixedWidth: nil)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(sources, id: \.self) { ch in
                            busButton(for: ch, isPGM: isPGM, fixedWidth: 78)
                        }
                    }
                }
            }
        }
    }

    private func busButton(for ch: Int, isPGM: Bool, fixedWidth: CGFloat?) -> some View {
        let isActive = isPGM ? (store.pgmIndex == ch) : (store.pvwIndex == ch)
        let badge = GSPSourceCatalog.shortBadge(for: ch, dialect: store.capabilities.dialect)
        let label = store.label(forInputSource: ch)

        return TallyKeyButton(
            badgeText: badge,
            label: label,
            isActive: isActive,
            isPGM: isPGM,
            requiresHold: isPGM && store.pgmSafetyLock,
            fixedWidth: fixedWidth
        ) {
            if isPGM {
                store.selectPGM(ch)
            } else {
                store.selectPVW(ch)
            }
        }
    }

    // MARK: - CUT / AUTO / FTB 轉場按鍵

    private var transitionButtons: some View {
        VStack(spacing: 10) {
            Button {
                store.cut()
            } label: {
                Text("CUT")
                    .font(.headline.monospaced().bold())
                    .frame(width: 78, height: 56)
                    .background(Color(red: 0.28, green: 0.24, blue: 0.12))
                    .foregroundStyle(Color(red: 1.0, green: 0.86, blue: 0.40))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color(red: 0.78, green: 0.62, blue: 0.20), lineWidth: 1.5)
                    )
            }
            .buttonStyle(.plain)

            Button {
                store.autoTransition()
            } label: {
                Text("AUTO")
                    .font(.headline.monospaced().bold())
                    .frame(width: 78, height: 56)
                    .background(Color(red: 0.12, green: 0.22, blue: 0.36))
                    .foregroundStyle(Color(red: 0.52, green: 0.78, blue: 1.0))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color(red: 0.25, green: 0.55, blue: 0.95), lineWidth: 1.5)
                    )
            }
            .buttonStyle(.plain)

            // FTB：預設禁用，需在設定中開啟；狀態 2 時閃爍紅燈
            Button {
                guard store.ftbEnabled else { return }
                store.toggleFTB()
            } label: {
                VStack(spacing: 2) {
                    Text("FTB")
                        .font(.headline.monospaced().bold())
                    Text(ftbSubtitle)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                }
                .frame(width: 78, height: 56)
                .background(ftbBackground)
                .foregroundStyle(store.ftbEnabled ? Color.white : Color.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(ftbBorderColor, lineWidth: 1.5)
                )
            }
            .buttonStyle(.plain)
            .disabled(!store.ftbEnabled)
        }
    }

    private var ftbSubtitle: String {
        guard store.ftbEnabled else { return "LOCKED" }
        switch store.ftbStatus {
        case 2: return "ON AIR"
        case 1: return "FADING"
        default: return "BLACK"
        }
    }

    private var ftbBorderColor: Color {
        guard store.ftbEnabled else { return Color(white: 0.22) }
        return store.ftbStatus == 2 ? Color.red : Color(red: 0.65, green: 0.20, blue: 0.24)
    }

    private var ftbBackground: Color {
        guard store.ftbEnabled else {
            return Color(red: 0.13, green: 0.14, blue: 0.17)
        }
        switch store.ftbStatus {
        case 2:
            return ftbBlinkOn ? Color(red: 0.90, green: 0.12, blue: 0.18) : Color(red: 0.42, green: 0.08, blue: 0.10)
        case 1:
            return Color(red: 0.75, green: 0.42, blue: 0.08)
        default:
            return Color(red: 0.26, green: 0.12, blue: 0.14)
        }
    }
}

// MARK: - 實體感 Tally 按鍵

private struct TallyKeyButton: View {
    let badgeText: String
    let label: String
    let isActive: Bool
    let isPGM: Bool
    let requiresHold: Bool
    let fixedWidth: CGFloat?
    let action: () -> Void

    private var activeFill: Color {
        isPGM ? Color(red: 0.92, green: 0.16, blue: 0.25) : Color(red: 0.08, green: 0.74, blue: 0.42)
    }

    var body: some View {
        let baseView = VStack(spacing: 4) {
            Text(badgeText)
                .font(badgeText.count > 2 ? .headline.monospaced().bold() : .title3.monospaced().bold())
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: fixedWidth == nil ? .infinity : fixedWidth)
        .frame(width: fixedWidth)
        .frame(height: 68)
        .background(isActive ? activeFill : Color(red: 0.14, green: 0.16, blue: 0.20))
        .foregroundStyle(isActive ? .white : Color(white: 0.80))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isActive ? Color.white.opacity(0.65) : Color(white: 0.26), lineWidth: isActive ? 2 : 1)
        )
        .shadow(color: isActive ? activeFill.opacity(0.45) : .clear, radius: 8)

        if requiresHold {
            baseView
                .onLongPressGesture(minimumDuration: 0.35) {
                    action()
                }
        } else {
            Button(action: action) {
                baseView
            }
            .buttonStyle(.plain)
        }
    }
}

private struct SmallPadButton: View {
    let title: String
    let active: Bool
    let activeColor: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.monospaced().bold())
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(active ? activeColor.opacity(0.85) : Color(red: 0.16, green: 0.18, blue: 0.23))
                .foregroundStyle(active ? .white : Color(white: 0.82))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(active ? activeColor : Color(white: 0.28), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 垂直虛擬 T-Bar

private struct VirtualTBar: View {
    let value: Int // 0...100
    let onChange: (Int) -> Void
    let onEnd: (Int) -> Void

    var body: some View {
        GeometryReader { geo in
            let trackHeight = max(1, geo.size.height - 34)
            let progress = CGFloat(max(0, min(100, value))) / 100.0
            let handleY = trackHeight * (1.0 - progress)

            ZStack(alignment: .top) {
                // 溝槽背景
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(red: 0.05, green: 0.06, blue: 0.08))
                    .frame(width: 14)
                    .frame(maxHeight: .infinity)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color(white: 0.22), lineWidth: 1)
                    )

                // 進度亮條
                VStack {
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color(red: 0.96, green: 0.25, blue: 0.37).opacity(0.65))
                        .frame(width: 8, height: trackHeight * progress)
                }
                .padding(.vertical, 14)

                // 金屬感推桿把手
                RoundedRectangle(cornerRadius: 6)
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.72), Color(white: 0.42), Color(white: 0.60)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 56, height: 30)
                    .overlay(
                        Rectangle()
                            .fill(Color.black.opacity(0.45))
                            .frame(height: 2)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.white.opacity(0.35), lineWidth: 1)
                    )
                    .offset(y: handleY)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let clampedY = max(0, min(trackHeight, gesture.location.y - 15))
                        let pct = Int(((1.0 - clampedY / trackHeight) * 100.0).rounded())
                        onChange(pct)
                    }
                    .onEnded { gesture in
                        let clampedY = max(0, min(trackHeight, gesture.location.y - 15))
                        let pct = Int(((1.0 - clampedY / trackHeight) * 100.0).rounded())
                        onEnd(pct)
                    }
            )
        }
        .frame(height: 188)
    }
}
