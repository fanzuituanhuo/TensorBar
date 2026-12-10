import SwiftUI

struct MetricCard: View {
    let title: String
    let value: String
    var subtitle: String? = nil
    var accentColor: Color? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: TBSpacing.xs) {
            Text(title)
                .font(TBTypography.caption)
                .foregroundStyle(TBColors.textSecondary)
                .lineLimit(1)

            Text(value)
                .font(TBTypography.metricLarge)
                .foregroundStyle(accentColor ?? TBColors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            // Always reserve the subtitle line so cards in a row share one height.
            Text(subtitle ?? " ")
                .font(TBTypography.micro)
                .foregroundStyle(TBColors.textTertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, TBSpacing.md)
        .padding(.vertical, TBSpacing.md)
        .background(TBColors.surface, in: RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                .stroke(TBColors.border, lineWidth: 1)
        )
    }
}
