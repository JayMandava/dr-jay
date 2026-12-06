import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Swift owns the factual longitudinal interpretation. The selected model may
/// add only a roast tied to the deterministic priority.
enum InsightsNarrativeGenerator {
    static func generate(
        report: LongitudinalInsightReport,
        intensity: RoastIntensity,
        foodRoastsEnabled: Bool,
        provider: BrainDumpModelProvider,
        previousRoast: String? = nil
    ) async -> ReportCommentary {
        let facts = narrativeFacts(report)
        let target = roastTarget(
            report: report,
            direction: facts.direction,
            foodRoastsEnabled: foodRoastsEnabled
        )

        guard report.hasMinimumData else {
            return ReportCommentary(
                assessment: facts.verdict,
                roast: RoastStyleContract.fallback(target: target, intensity: intensity, excluding: previousRoast),
                action: facts.action
            )
        }

        let generated: String?
        switch provider {
        case .gemma, .gemmaE4B, .medGemma:
            generated = await generateWithGemma(
                provider: provider,
                target: target,
                intensity: intensity,
                previousRoast: previousRoast
            )
        case .apple:
            #if canImport(FoundationModels)
            if #available(iOS 26.0, *) {
                generated = await generateWithApple(
                    target: target,
                    intensity: intensity,
                    previousRoast: previousRoast
                )
            } else {
                generated = nil
            }
            #else
            generated = nil
            #endif
        }

        let validated = RoastStyleContract.validated(generated, target: target, intensity: intensity)
        let roast = validated.flatMap { line in
            previousRoast?.localizedCaseInsensitiveCompare(line) == .orderedSame ? nil : line
        } ?? RoastStyleContract.fallback(target: target, intensity: intensity, excluding: previousRoast)
        let exercise = report.metrics.first { $0.id == "exercise" && $0.value != "—" }
        let detail = exercise.map { metric in
            ReportCommentary.Detail(
                label: "Exercise",
                value: "\(metric.value) of goal · \(metric.detail)"
            )
        }
        return ReportCommentary(assessment: facts.verdict, roast: roast, action: facts.action, detail: detail)
    }

    private static func generateWithGemma(
        provider: BrainDumpModelProvider,
        target: RoastTarget,
        intensity: RoastIntensity,
        previousRoast: String?
    ) async -> String? {
        do {
            return try await GemmaBrainDumpService.shared.respond(
                to: [BrainDumpConversationTurn(
                    role: "user",
                    text: variationPrompt(previousRoast: previousRoast)
                )],
                instructions: RoastStyleContract.modelInstructions(
                    target: target,
                    intensity: intensity
                ),
                provider: provider
            )
        } catch {
            AppLogger.report(error, operation: "Generate Gemma insights roast", logger: AppLogger.food)
            return nil
        }
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private static func generateWithApple(
        target: RoastTarget,
        intensity: RoastIntensity,
        previousRoast: String?
    ) async -> String? {
        guard case .available = SystemLanguageModel.default.availability else { return nil }

        let session = LanguageModelSession(
            instructions: RoastStyleContract.modelInstructions(
                target: target,
                intensity: intensity
            )
        )
        do {
            let response = try await session.respond(
                to: variationPrompt(previousRoast: previousRoast),
                generating: GeneratedRoast.self,
                options: GenerationOptions(temperature: 0.9, maximumResponseTokens: 80)
            )
            return response.content.roast
        } catch {
            AppLogger.report(error, operation: "Generate insights roast", logger: AppLogger.food)
            return nil
        }
    }

    @available(iOS 26.0, *)
    @Generable
    fileprivate struct GeneratedRoast {
        @Guide(description: "One fresh roast sentence obeying the supplied target and intensity contract.")
        var roast: String
    }
    #endif

    private static func variationPrompt(previousRoast: String?) -> String {
        let previous = previousRoast ?? "None"
        let cue = ["bureaucratic failure", "clinical absurdity", "failed competence", "case-file embarrassment"]
            .randomElement() ?? "clinical absurdity"
        return """
        Optional comic angle: \(cue).
        Previous roast, supplied only to prevent repetition: <previous>\(previous)</previous>
        Write a different roast without reusing its distinctive wording.
        """
    }

    private static func narrativeFacts(
        _ report: LongitudinalInsightReport
    ) -> (verdict: String, action: String, direction: InsightDirection) {
        guard report.hasMinimumData else {
            let dayWord = report.remainingBaselineDays == 1 ? "day" : "days"
            return (
                "The baseline is incomplete.",
                "Log \(report.remainingBaselineDays) more \(dayWord) before treating this as a trend.",
                .buildingBaseline
            )
        }

        let directions = report.metrics.map(\.direction)
        if directions.contains(.slipping) {
            return ("At least one core metric is slipping.", report.recommendedAction, .slipping)
        }
        if directions.contains(.improving) {
            return ("The overall direction is improving.", report.recommendedAction, .improving)
        }
        if report.hasComparisonBaseline {
            return ("The overall pattern is steady.", report.recommendedAction, .steady)
        }
        return (
            "The current baseline is usable, but comparison history is still thin.",
            report.recommendedAction,
            .buildingBaseline
        )
    }

    private static func roastTarget(
        report: LongitudinalInsightReport,
        direction: InsightDirection,
        foodRoastsEnabled: Bool
    ) -> RoastTarget {
        guard report.hasMinimumData else { return .baselineThin }

        if report.primaryMetricID == "steps" { return .stepsConsistency }
        if report.primaryMetricID == "exercise" { return .exerciseConsistency }

        let average = report.metrics.compactMap(\.score)
        let band = average.isEmpty
            ? DailySummaryBand.ugly
            : DailySummaryBand.classify(Int((average.reduce(0, +) / Double(average.count)).rounded()))

        if band == .good, direction == .improving { return .trendImproving }
        if band == .good, direction == .steady { return .allGood }

        switch report.primaryMetricID {
        case "sleep": return .sleepConsistency
        case "water": return .waterConsistency
        case "food" where foodRoastsEnabled: return .foodQuality
        default: break
        }

        switch direction {
        case .improving: return .trendImproving
        case .steady: return .trendSteady
        case .slipping: return .trendSlipping
        case .buildingBaseline: return .baselineThin
        }
    }
}
