import AVFoundation
import BudgetKit
import Observation
import SwarmApple
import SwiftUI

/// One category: what was spent, what is left or over.
struct ReviewRow: View {
    let review: Review
    let line: ReviewLine

    private var isOver: Bool { (line.left ?? 0) < 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(line.category)
                Spacer()
                Text(review.state(line))
                    .fontWeight(isOver ? .semibold : .regular)
                    .foregroundStyle(isOver ? Color.red : Color.secondary)
            }
            if let budget = line.budget {
                // Only the length of the bar is a Double.
                ProgressView(value: budget > 0 ? min(1, max(0, Double(line.spent) / Double(budget))) : (line.spent > 0 ? 1 : 0))
                    .tint(isOver ? Color.red : Color.accentColor)
                    .accessibilityHidden(true)
                Text("\(review.text(line.spent)) of \(review.text(budget))").font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// What Siri and the Action button show.
struct ReviewCard: View {
    let review: Review

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(review.month).font(.headline)
            ForEach(Array(review.lines.prefix(6)), id: \.category) { line in ReviewRow(review: review, line: line) }
            if review.lines.count > 6 {
                Text("\(review.lines.count - 6) more in the app").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }
}

/// Reads a review out with the voices of the device.
@Observable @MainActor final class Speaker {
    private(set) var isSpeaking = false
    @ObservationIgnored private let mouth = AppleMouth(locale: Locale(identifier: "en-US"))

    func say(_ text: String) {
        guard !isSpeaking else { return }
        isSpeaking = true
        #if os(iOS)
        // The person asked to hear it, so also with the ringer off.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
        #endif
        Task {
            // It may have been stopped before it began.
            if isSpeaking { _ = try? await mouth.say(text) }
            isSpeaking = false
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            #endif
        }
    }

    func stop() {
        isSpeaking = false
        mouth.stop()
    }
}
