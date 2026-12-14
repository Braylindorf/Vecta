import Foundation
import Testing

/// Measures Vecta's public colour API against a local folder of reference conversion tables.
///
/// Disabled during routine `swift test` runs. Enable with:
/// - Report mode: `VECTA_COLOR_REPORT=<output dir> VECTA_COLOR_REFERENCES=<refs dir> swift test --filter ColorReferenceReportTests`
/// - Compare mode: `VECTA_COLOR_REPORT=<output dir> VECTA_COLOR_REPORT_COMPARE=<before.json>:<after.json> swift test --filter ColorReferenceReportTests`
@Suite("Colour Reference Report")
struct ColorReferenceReportTests {
    @Test(.enabled(
        if: ColorReferenceReportConfig.outputDirectory != nil && !ColorReferenceReportConfig.hasCompareEnvVar,
        "Disabled unless VECTA_COLOR_REPORT=<output dir> is set"
    ))
    func generateReferenceReport() throws {
        let outputDir = try #require(ColorReferenceReportConfig.outputDirectory)
        let resolved = ColorReferenceReportConfig.resolveReferencesDirectory()
        guard let referencesDir = resolved.url else {
            print("ColorReferenceReportTests: \(resolved.detail) Skipping report generation.")
            return
        }

        let report = try ColorReferenceEvaluator.run(
            referencesRoot: referencesDir,
            sampleJobID: ColorReferenceReportConfig.sampleJobID
        )
        try ColorReferenceReportWriter.writeReport(report, to: outputDir)

        print(
            "ColorReferenceReportTests: wrote report.md and report.json to \(outputDir.path) "
                + "(evaluated: \(report.overall.evaluatedJobCount), skipped: \(report.overall.skippedJobCount), "
                + "model pooled mean: \(String(format: "%.4f", report.overall.modelPooledMeanPercent))%, "
                + "model max: \(String(format: "%.4f", report.overall.modelMaxPercent))%)."
        )
    }

    @Test(.enabled(
        if: ColorReferenceReportConfig.outputDirectory != nil && ColorReferenceReportConfig.hasCompareEnvVar,
        "Disabled unless VECTA_COLOR_REPORT and VECTA_COLOR_REPORT_COMPARE=<before.json>:<after.json> are set"
    ))
    func compareReferenceReports() throws {
        let outputDir = try #require(ColorReferenceReportConfig.outputDirectory)
        let pair = try #require(
            ColorReferenceReportConfig.comparePair,
            "VECTA_COLOR_REPORT_COMPARE must be formatted as <before report.json>:<after report.json>"
        )

        try ColorReferenceReportWriter.writeComparison(
            beforeURL: pair.before,
            afterURL: pair.after,
            to: outputDir
        )
        print("ColorReferenceReportTests: wrote comparison.md to \(outputDir.path).")
    }
}
