// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: share sensor eligibility and constrain each dragged coordinate.

import SwiftUI

struct FanControlCurveEditor: View {
    let strings: FanControlFeatureStrings
    @Binding var curves: [FanControlCurve]
    let snapshot: FanControlSnapshot
    let temperatureUnit: TemperatureUnit
    let disabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(curves.indices, id: \.self) { index in
                curveRule(at: index)
                if index < curves.count - 1 { Divider().opacity(0.55) }
            }

            if let source = nextAvailableSource {
                Button {
                    curves.append(FanControlCurve(
                        sensor: source,
                        points: FanControlConfiguration.defaultCurve.points
                    ))
                } label: {
                    Label(strings.addSensor, systemImage: "plus.circle")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .disabled(disabled)
            }
        }
    }

    @ViewBuilder
    private func curveRule(at curveIndex: Int) -> some View {
        let curve = curveBinding(at: curveIndex)
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Picker(strings.sensor, selection: curve.sensor) {
                    ForEach(sourceOptions(at: curveIndex)) { source in
                        Text(sourceName(source)).tag(source)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .disabled(disabled)

                Spacer(minLength: 4)

                if let temperature = temperature(for: curve.wrappedValue.sensor) {
                    Text(formattedTemperature(temperature))
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if curves.count > 1 {
                    Button {
                        curves.remove(at: curveIndex)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(OrbitPress())
                    .foregroundStyle(.secondary)
                    .help(strings.removeSensor)
                    .accessibilityLabel(strings.removeSensor)
                    .disabled(disabled)
                }
            }

            FanControlCurveGraph(points: curve.points,
                                 accessibilityLabel: strings.curveGraph,
                                 disabled: disabled)
                .frame(height: 92)

            HStack {
                Text(strings.temperature)
                Spacer()
                Text(strings.fanSpeed)
                Spacer().frame(width: 20)
            }
            .font(.system(size: 9.5))
            .foregroundStyle(.secondary)

            ForEach(curve.wrappedValue.points.indices, id: \.self) { pointIndex in
                pointRow(curveIndex: curveIndex, pointIndex: pointIndex)
            }

            if curve.wrappedValue.points.count < FanControlPolicy.maximumCurvePointCount,
               FanControlPolicy.nextCurvePoint(for: curve.wrappedValue.points) != nil {
                Button {
                    guard let updated = FanControlPolicy.addingCurvePoint(to: curves[curveIndex].points) else { return }
                    curves[curveIndex].points = updated
                } label: {
                    Label(strings.addPoint, systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .controlSize(.mini)
                .disabled(disabled)
            }
        }
    }

    private func pointRow(curveIndex: Int, pointIndex: Int) -> some View {
        let point = curves[curveIndex].points[pointIndex]
        return HStack(spacing: 5) {
            Text(formattedTemperature(Double(point.temperature)))
                .font(.system(size: 10).monospacedDigit())
                .frame(width: 42, alignment: .trailing)
            Stepper(strings.temperature,
                    value: temperatureBinding(curveIndex: curveIndex,
                                              pointIndex: pointIndex),
                    in: temperatureRange(curveIndex: curveIndex, pointIndex: pointIndex))
                .labelsHidden()
                .controlSize(.mini)
                .accessibilityValue(formattedTemperature(Double(point.temperature)))
                .disabled(disabled)

            Spacer(minLength: 4)

            Text("\(point.coolingLevel)%")
                .font(.system(size: 10).monospacedDigit())
                .frame(width: 34, alignment: .trailing)
            Stepper(strings.fanSpeed,
                    value: levelBinding(curveIndex: curveIndex,
                                        pointIndex: pointIndex),
                    in: levelRange(curveIndex: curveIndex, pointIndex: pointIndex),
                    step: FanControlPolicy.coolingLevelStep)
                .labelsHidden()
                .controlSize(.mini)
                .accessibilityValue("\(point.coolingLevel)%")
                .disabled(disabled)

            Button {
                var points = curves[curveIndex].points
                points.remove(at: pointIndex)
                curves[curveIndex].points = points
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold, design: .rounded))
            }
            .buttonStyle(OrbitPress())
            .foregroundStyle(.secondary)
            .frame(width: 16)
            .help(strings.removePoint)
            .accessibilityLabel(strings.removePoint)
            .disabled(disabled
                      || curves[curveIndex].points.count <= FanControlPolicy.minimumCurvePointCount)
        }
    }

    private func curveBinding(at index: Int) -> Binding<FanControlCurve> {
        Binding(
            get: { curves[index] },
            set: { curves[index] = $0 }
        )
    }

    private func temperatureBinding(curveIndex: Int, pointIndex: Int) -> Binding<Int> {
        Binding(
            get: { curves[curveIndex].points[pointIndex].temperature },
            set: { curves[curveIndex].points[pointIndex].temperature = $0 }
        )
    }

    private func levelBinding(curveIndex: Int, pointIndex: Int) -> Binding<Int> {
        Binding(
            get: { curves[curveIndex].points[pointIndex].coolingLevel },
            set: { curves[curveIndex].points[pointIndex].coolingLevel = $0 }
        )
    }

    private func temperatureRange(curveIndex: Int, pointIndex: Int) -> ClosedRange<Int> {
        bounds(curves[curveIndex].points, at: pointIndex, key: \.temperature,
               limits: FanControlPolicy.minimumCurveTemperature...FanControlPolicy.maximumCurveTemperature,
               separation: 1)
    }

    private func levelRange(curveIndex: Int, pointIndex: Int) -> ClosedRange<Int> {
        bounds(curves[curveIndex].points, at: pointIndex, key: \.coolingLevel,
               limits: FanControlPolicy.minimumCoolingLevel...FanControlPolicy.maximumCoolingLevel,
               separation: 0)
    }

    private func bounds(_ points: [FanControlCurvePoint], at index: Int, key: KeyPath<FanControlCurvePoint, Int>,
                        limits: ClosedRange<Int>, separation: Int) -> ClosedRange<Int> {
        let previous = points[..<index].last.map { $0[keyPath: key] + separation }
        let next = points.dropFirst(index + 1).first.map { $0[keyPath: key] - separation }
        let lower = previous ?? limits.lowerBound
        return lower...max(lower, next ?? limits.upperBound)
    }

    private func availableSensors(keeping current: FanControlTemperatureSource?) -> [FanControlTemperatureSource] {
        var candidates = snapshot.availableTemperatureSources
        if candidates.isEmpty { candidates.formUnion(FanControlTemperatureSource.allCases) }
        candidates.subtract(curves.map(\.sensor))
        if let current { candidates.insert(current) }
        return FanControlTemperatureSource.allCases.filter(candidates.contains)
    }

    private func sourceOptions(at index: Int) -> [FanControlTemperatureSource] {
        availableSensors(keeping: curves[index].sensor)
    }

    private var nextAvailableSource: FanControlTemperatureSource? {
        availableSensors(keeping: nil).first
    }

    private func temperature(for source: FanControlTemperatureSource) -> Double? {
        snapshot.temperatures?.first { $0.source == source }?.celsius
    }

    private func formattedTemperature(_ celsius: Double) -> String {
        MetricFormat.temperature(celsius, unit: temperatureUnit)
    }

    private func sourceName(_ source: FanControlTemperatureSource) -> String {
        switch source {
        case .averageSoC: return strings.averageSoC
        case .hottestSoC: return strings.hottestSoC
        case .averageCPU: return strings.averageCPU
        case .hottestCPU: return strings.hottestCPU
        case .hottestGPU: return strings.hottestGPU
        }
    }
}

private struct FanControlCurveGraph: View {
    @Binding var points: [FanControlCurvePoint]
    let accessibilityLabel: String
    let disabled: Bool
    @State private var draggedPoint: Int?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let curvePath = Path { path in
                for (index, point) in points.enumerated() {
                    let position = position(for: point, in: size)
                    index == 0 ? path.move(to: position) : path.addLine(to: position)
                }
            }
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(UtilityStyle.peach.opacity(0.055))

                ForEach(0..<5, id: \.self) { index in
                    let fraction = CGFloat(index) / 4
                    Path { path in
                        path.move(to: CGPoint(x: 6, y: 6 + fraction * (geometry.size.height - 12)))
                        path.addLine(to: CGPoint(x: geometry.size.width - 6,
                                                 y: 6 + fraction * (geometry.size.height - 12)))
                    }
                    .stroke(Color.secondary.opacity(0.14), lineWidth: 0.5)
                }

                curvePath.stroke(UtilityStyle.accent,
                                 style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                ForEach(points.indices, id: \.self) { index in
                    Circle()
                        .fill(UtilityStyle.peach)
                        .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 1))
                        .frame(width: draggedPoint == index ? 10 : 8,
                               height: draggedPoint == index ? 10 : 8)
                        .position(position(for: points[index], in: geometry.size))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3)
                .onChanged { value in
                    if draggedPoint == nil {
                        draggedPoint = nearestPoint(to: value.startLocation, in: size)
                    }
                    guard let draggedPoint else { return }
                    movePoint(at: draggedPoint, to: value.location, in: size)
                }
                .onEnded { _ in draggedPoint = nil }
                .exclusively(before: SpatialTapGesture().onEnded { value in
                    let location = value.location
                    let hitStyle = StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round)
                    let hitArea = curvePath.strokedPath(hitStyle)
                    let clickedTemperature = temperature(at: location.x, in: size)
                    guard hitArea.contains(location),
                          !points.contains(where: {
                              squaredDistance(position(for: $0, in: size), location) <= 36
                          }),
                          let updated = FanControlPolicy.addingCurvePoint(to: points,
                                                                        at: clickedTemperature) else { return }
                    points = updated
                }))
            .allowsHitTesting(!disabled)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private func position(for point: FanControlCurvePoint, in size: CGSize) -> CGPoint {
        let width = max(1, size.width - 12)
        let height = max(1, size.height - 12)
        let x = Double(point.temperature - FanControlPolicy.minimumCurveTemperature)
            / Double(FanControlPolicy.maximumCurveTemperature
                     - FanControlPolicy.minimumCurveTemperature)
        let y = 1 - Double(point.coolingLevel) / Double(FanControlPolicy.maximumCoolingLevel)
        return CGPoint(x: 6 + CGFloat(x) * width, y: 6 + CGFloat(y) * height)
    }

    private func nearestPoint(to location: CGPoint, in size: CGSize) -> Int? {
        var winner: (index: Int, distance: CGFloat)?
        for (index, point) in points.enumerated() {
            let d = squaredDistance(position(for: point, in: size), location)
            if let winner, !(d < winner.distance) { continue }
            winner = (index, d)
        }
        return winner?.index
    }

    private func squaredDistance(_ lhs: CGPoint, _ rhs: CGPoint) -> CGFloat {
        let x = lhs.x - rhs.x
        let y = lhs.y - rhs.y
        return x * x + y * y
    }

    private func temperature(at x: CGFloat, in size: CGSize) -> Int {
        let width = max(1, size.width - 12)
        let fraction = min(1, max(0, (x - 6) / width))
        let temperatureRange = FanControlPolicy.maximumCurveTemperature
            - FanControlPolicy.minimumCurveTemperature
        return FanControlPolicy.minimumCurveTemperature
            + Int((fraction * CGFloat(temperatureRange)).rounded())
    }

    private func movePoint(at index: Int, to location: CGPoint, in size: CGSize) {
        guard points.indices.contains(index) else { return }
        let height = max(1, size.height - 12)
        let y = min(1, max(0, (location.y - 6) / height))
        func constrain(_ raw: Int, key: KeyPath<FanControlCurvePoint, Int>, gap: Int,
                       minimum: Int, maximum: Int) -> Int {
            let previous = points[..<index].last.map { $0[keyPath: key] + gap }
            let next = points.dropFirst(index + 1).first.map { $0[keyPath: key] - gap }
            let bounded = min(next ?? Int.max, max(previous ?? Int.min, raw))
            return min(maximum, max(minimum, bounded))
        }

        let step = FanControlPolicy.coolingLevelStep
        let steps = (1 - y) * CGFloat(FanControlPolicy.maximumCoolingLevel) / CGFloat(step)
        let level = constrain(Int(steps.rounded()) * step, key: \.coolingLevel, gap: 0,
                              minimum: FanControlPolicy.minimumCoolingLevel,
                              maximum: FanControlPolicy.maximumCoolingLevel)
        let degrees = constrain(temperature(at: location.x, in: size), key: \.temperature, gap: 1,
                                minimum: FanControlPolicy.minimumCurveTemperature,
                                maximum: FanControlPolicy.maximumCurveTemperature)
        points[index] = FanControlCurvePoint(temperature: degrees, coolingLevel: level)
    }
}
