import SwiftUI

struct AlgorithmSettingsPDFContent: View {
    let groups: [Stat.StateModel.AlgorithmSettingsGroup]
    var columnCount = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Algorithm Settings")
                .font(.subheadline)
                .fontWeight(.semibold)

            HStack(alignment: .top, spacing: 14) {
                ForEach(columns.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(columns[index].indices, id: \.self) { groupIndex in
                            group(columns[index][groupIndex])
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.gray.opacity(0.07)))
        }
    }

    private var columns: [[Stat.StateModel.AlgorithmSettingsGroup]] {
        var result = Array(repeating: [Stat.StateModel.AlgorithmSettingsGroup](), count: columnCount)
        var heights = Array(repeating: 0, count: columnCount)
        for group in groups {
            let target = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            result[target].append(group)
            heights[target] += group.rows.count + 2
        }
        return result.filter { !$0.isEmpty }
    }

    private func group(_ group: Stat.StateModel.AlgorithmSettingsGroup) -> some View {
        VStack(alignment: .leading, spacing: 1.5) {
            Text(group.title)
                .font(.system(size: 7.5, weight: .semibold))
                .foregroundStyle(Color.secondary)
                .padding(.bottom, 1)
            ForEach(group.rows.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(group.rows[index].label)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text(group.rows[index].value)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .font(.system(size: 7))
                if index < group.rows.count - 1 {
                    Divider().opacity(0.5)
                }
            }
        }
    }
}
