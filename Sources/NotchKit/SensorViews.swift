import SwiftUI

/// 센서 탭: 화면 각도 + 트랙패드 저울
struct SensorPanel: View {
    @Environment(\.notchSize) var n
    @ObservedObject var model: NotchModel

    var body: some View {
        VStack(spacing: 10) {
            gauges
            if let r = model.ring { RingRow(ring: r, read: { model.onRingRead?() }, heart: { model.onRingHeart?() }) }
        }
        .padding(.horizontal, 26)
        .padding(.top, n.height + 10)
    }

    private var gauges: some View {
        HStack(alignment: .center, spacing: 26) {
            LidGauge(angle: model.lidAngle).fixedSize()
            Divider().frame(height: 70).overlay(.white.opacity(0.12))
            VStack(alignment: .leading, spacing: 4) {
                Text("트랙패드 저울").font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.45))
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(model.trackpadTouching ? String(format: "%.0f", max(0, model.trackpadGrams ?? 0)) : "—")
                        .font(.system(size: 34, weight: .semibold).monospacedDigit())
                        .contentTransition(.numericText())
                    Text("g").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
                }
                .foregroundStyle(.white)
                .animation(.easeOut(duration: 0.15), value: model.trackpadGrams)
                Text(model.trackpadTouching ? "손가락을 댄 채로 물건을 올리세요" : "손가락 하나를 트랙패드에 대 보세요")
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            Button { model.onTare?() } label: {
                Text("영점").font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(.white.opacity(0.12)))
                    .fixedSize()
            }
            .buttonStyle(.plain).foregroundStyle(.white)
        }
    }
}

/// 스마트링 한 줄: 배터리 · 걸음 · 심박 + 버튼
private struct RingRow: View {
    let ring: RingInfo
    let read: () -> Void
    let heart: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "circle.circle")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(batteryColor)
            if let b = ring.battery {
                stat("\(b)%", ring.charging ? "충전 중" : "반지")
            }
            if let s = ring.steps {
                stat(s.formatted(), String(format: "걸음 · %.1fkm", Double(ring.meters ?? 0) / 1000))
            }
            if let h = ring.heart {
                stat("\(h)", "bpm" + (ring.heartAt.map { " · " + $0.formatted(date: .omitted, time: .shortened) } ?? ""))
            }
            if let note = ring.note {
                Text(note).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
            }
            Spacer(minLength: 0)
            pill("새로고침", read)
            pill("심박 재기", heart)
        }
        .frame(height: 30)
        .disabled(ring.busy)
        .opacity(ring.busy ? 0.75 : 1)
    }

    private var batteryColor: Color {
        guard let b = ring.battery else { return .white.opacity(0.5) }
        return b >= 50 ? .green : b >= 20 ? .orange : .red
    }

    private func stat(_ big: String, _ small: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(big).font(.system(size: 15, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
                .contentTransition(.numericText())
            Text(small).font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
        }
    }

    private func pill(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(.white.opacity(0.12)))
        }
        .buttonStyle(.plain).foregroundStyle(.white)
    }
}

/// 뚜껑 각도 — 바닥선 위로 화면이 열린 모양을 그린다
private struct LidGauge: View {
    let angle: Int?
    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomLeading) {
                Rectangle().fill(.white.opacity(0.35)).frame(width: 54, height: 3)
                Rectangle().fill(.white)
                    .frame(width: 48, height: 3)
                    .rotationEffect(.degrees(-Double(angle ?? 0)), anchor: .leading)
                    .animation(.spring(response: 0.35, dampingFraction: 0.8), value: angle)
            }
            .frame(width: 58, height: 58, alignment: .bottomLeading)
            VStack(alignment: .leading, spacing: 2) {
                Text("화면 각도").font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.45))
                Text(angle.map { "\($0)°" } ?? "—")
                    .font(.system(size: 30, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.15), value: angle)
                    .fixedSize()
            }
        }
    }
}
