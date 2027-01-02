import BudgetKit
import SwiftUI

/// The sums of a review. Siri and the Action button show the same under what is said.
struct ReviewLines: View {
    let review: Review

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading) {
                Text(money(review.spent, review.currency)).font(.largeTitle.bold()).monospacedDigit()
                Text(review.budget == 0 ? "spent in \(review.month)" : "spent in \(review.month), of \(money(review.budget, review.currency))")
                    .foregroundStyle(.secondary)
            }
            ForEach(review.lines, id: \.category) { LineRow(line: $0, currency: review.currency) }
            if review.unsorted != 0 {
                LabeledContent("Not sorted yet", value: money(review.unsorted, review.currency)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LineRow: View {
    let line: Line
    let currency: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(line.category, value: money(line.spent, currency)).monospacedDigit()
            if let budget = line.budget, let left = line.left {
                ProgressView(value: Double(min(max(line.spent, 0), budget)), total: Double(max(budget, 1))).tint(left < 0 ? .red : .accentColor)
                // The words say it too, for those who don't see the colour.
                Text(left < 0 ? "\(money(-left, currency)) over \(money(budget, currency))" : "\(money(left, currency)) left of \(money(budget, currency))")
                    .font(.caption).foregroundStyle(left < 0 ? .red : .secondary)
            } else {
                Text("No budget").font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
