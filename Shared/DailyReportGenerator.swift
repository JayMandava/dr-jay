import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Swift owns every factual sentence. The selected model may contribute only
/// a target-bound roast, which is validated before it reaches the UI.
enum DailyReportGenerator {
    static func generate(
        input: DailySummaryInput,
        result: DailySummaryResult,
        intensity: RoastIntensity,
        provider: BrainDumpModelProvider,
        previousRoast: String? = nil
    ) async -> ReportCommentary {
        let facts = narrativeFacts(input: input, result: result)
        if !input.exposures.isEmpty {
            return ReportCommentary(
                assessment: facts.verdict,
                roast: input.exposures.roast,
                action: "Do not add more alcohol or cigarettes. No amount is risk-free; these points are an app policy, not a medical risk score.",
                detail: .init(label: "Alcohol and smoke", value: input.exposures.detail)
            )
        }
        guard let target = result.roastTarget else {
            return ReportCommentary(assessment: facts.verdict, roast: result.fallbackCommentary, action: facts.action)
        }
        let generated: String?

        switch provider {
        case .gemma, .gemmaE4B, .medGemma:
            generated = await generateWithGemma(
                provider: provider,
                target: target,
                intensity: intensity
            )
        case .apple:
            #if canImport(FoundationModels)
            if #available(iOS 26.0, *) {
                generated = await generateWithApple(
                    target: target,
                    intensity: intensity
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
        return ReportCommentary(assessment: facts.verdict, roast: roast, action: facts.action)
    }

    private static func generateWithGemma(
        provider: BrainDumpModelProvider,
        target: RoastTarget,
        intensity: RoastIntensity
    ) async -> String? {
        do {
            return try await GemmaBrainDumpService.shared.respond(
                to: [BrainDumpConversationTurn(
                    role: "user",
                    text: DailyReportPrompt.variation()
                )],
                instructions: RoastStyleContract.modelInstructions(
                    target: target,
                    intensity: intensity
                ),
                provider: provider
            )
        } catch {
            AppLogger.report(error, operation: "Generate Gemma daily report roast", logger: AppLogger.food)
            return nil
        }
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private static func generateWithApple(
        target: RoastTarget,
        intensity: RoastIntensity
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
                to: DailyReportPrompt.variation(),
                generating: GeneratedRoast.self,
                options: GenerationOptions(temperature: 0.9, maximumResponseTokens: 80)
            )
            return response.content.roast
        } catch {
            AppLogger.report(error, operation: "Generate daily report roast", logger: AppLogger.food)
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

    private static func narrativeFacts(
        input: DailySummaryInput,
        result: DailySummaryResult
    ) -> (verdict: String, action: String) {
        guard result.isComplete else {
            if let coverage = input.foodCoverage,
               coverage.totalEntryCount > 0, !coverage.isComplete {
                return (
                    "The report is provisional. Food: \(coverage.coverageDescription).",
                    input.sleepHours == nil
                        ? "Log your sleep and review the unassessed food entries in History."
                        : "Review the unassessed food entries in History; recognised entries already count."
                )
            }
            return (
                "The report is incomplete.",
                "Log the missing sleep or food data before asking for another reading."
            )
        }

        let verdict = switch result.band {
        case .good: "The day lands in good territory."
        case .bad: "The day is salvageable, not successful."
        case .ugly: "The day lands firmly in ugly territory."
        }

        let assessment: String
        if result.focus == .complete || !input.exposures.isEmpty {
            assessment = verdict
        } else {
            let explanation = switch result.focus {
            case .stepsUnavailable: "Steps contributed zero because a reading was unavailable."
            case .exerciseUnlogged: "Exercise contributed zero because no duration was logged."
            default: "The largest weighted shortfall was \(result.focus.label.lowercased())."
            }
            assessment = "\(verdict) \(explanation)"
        }
        return (assessment, result.focus.action)
    }
}
