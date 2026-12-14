import XCTest
@testable import ReadPaper

final class LocalizationBehaviorTests: XCTestCase {
    @MainActor
    func testLibraryControlsFollowLanguage() {
        let original = LanguageManager.shared.languageOverride
        defer { LanguageManager.shared.setLanguage(original) }
        for (language, search, focus) in [("en", "Search Library", "Focus Reading"), ("zh-Hans", "搜索资料库", "专注阅读")] {
            LanguageManager.shared.setLanguage(language)
            let bundle = LanguageManager.shared.bundle
            XCTAssertEqual(String(localized: "Search Library", bundle: bundle), search)
            XCTAssertEqual(String(localized: "Focus Reading", bundle: bundle), focus)
        }
    }

    @MainActor
    func testOutputTokenLimitErrorExplainsRecoveryInBothLanguages() {
        let originalOverride = LanguageManager.shared.languageOverride
        defer { LanguageManager.shared.setLanguage(originalOverride) }
        let error = LLMProviderError.outputTokenLimitExceeded(reason: "max_output_tokens")

        LanguageManager.shared.setLanguage("zh-Hans")
        XCTAssertEqual(
            error.localizedDescription,
            "模型在完成响应前已耗尽输出 token 额度（max_output_tokens）。请在“设置 → 模型 → 高级参数”中调高 Max tokens。推理消耗也计入额度，降低思考强度可能有帮助。"
        )

        LanguageManager.shared.setLanguage("en")
        XCTAssertEqual(
            error.localizedDescription,
            "The model reached its output token limit before finishing (max_output_tokens). Increase Max tokens in Settings > Models > Advanced Parameters. Reasoning tokens also count toward this limit; lowering Reasoning Effort may help."
        )
    }

    @MainActor
    func testAppOwnedErrorsUseCurrentLanguageOverride() {
        let originalOverride = LanguageManager.shared.languageOverride
        defer { LanguageManager.shared.setLanguage(originalOverride) }

        LanguageManager.shared.setLanguage("zh-Hans")
        XCTAssertEqual(PaperImportError.missingPDF.localizedDescription, "这篇论文没有可用的 PDF 附件。")
        XCTAssertEqual(PaperImportError.webPageRequiresVerification.localizedDescription,
                       "此页面需要浏览器验证。请在浏览器中打开并完成验证，再使用 Freddie 浏览器扩展保存。")
        XCTAssertEqual(
            PDFTextLayerError.scannedWithOCR.localizedDescription,
            "此 PDF 由扫描页面图像和 OCR 文字层组成。请使用“翻译扫描版 PDF”。"
        )
        XCTAssertEqual(LLMProviderValidationError.emptyAPIKey.localizedDescription, "API key 不能为空。")
        XCTAssertEqual(
            AppLocalization.localized("Use arXiv LaTeX structure for PDF translation"),
            "使用 arXiv LaTeX 结构改进 PDF 翻译"
        )
        XCTAssertEqual(AppLocalization.localized("PDF Annotations"), "PDF 标注")
        XCTAssertEqual(AppLocalization.localized("Retranslate PDF"), "重新翻译 PDF")
        XCTAssertEqual(AppLocalization.localized("Export as PDF (Bilingual)"), "导出为 PDF（双语）")
        XCTAssertEqual(
            AppLocalization.format("Export Translated PDF (First %d Pages, with Annotations)", 12),
            "导出译文 PDF（前 12 页，含标注）"
        )
        XCTAssertEqual(HTMLPDFExportError.renderingFailed.localizedDescription, "无法将 HTML 内容渲染为 PDF。")
        XCTAssertEqual(
            PDFAnnotationStoreError.sourceAndDestinationMatch.localizedDescription,
            "请选择其他位置，以保留原始 PDF。"
        )

        XCTAssertEqual(DocumentOutlineSource.repairedPDF.title, "PDF 自带（已修正）")
        XCTAssertEqual(OutlineError.noCandidates.localizedDescription, "未找到可靠的目录标题。")
        XCTAssertEqual(AppLocalization.localized("Note Selection"), "摘录笔记")
        XCTAssertEqual(AppLocalization.localized("Delete Record?"), "删除这条记录？")
        XCTAssertEqual(
            AppLocalization.localized("Ask across your papers, notes, and writings, with cited sources."),
            "跨论文、笔记与写作稿提问，回答均附原文出处。"
        )
        XCTAssertEqual(
            AppLocalization.localized("2303.08774 or https://example.com/paper"),
            "2303.08774 或 https://example.com/paper"
        )

        LanguageManager.shared.setLanguage("en")
        XCTAssertEqual(PaperImportError.missingPDF.localizedDescription, "No PDF attachment is available for this paper.")
        XCTAssertEqual(PaperImportError.webPageRequiresVerification.localizedDescription,
                       "This page requires browser verification. Open it in your browser, complete verification, then save it with the Freddie browser extension.")
        XCTAssertEqual(
            PDFTextLayerError.scannedWithOCR.localizedDescription,
            "This PDF uses scanned page images with an OCR text layer. Use Translate Scanned PDF instead."
        )
        XCTAssertEqual(AppLocalization.localized("PDF Annotations"), "PDF Annotations")
        XCTAssertEqual(AppLocalization.localized("Retranslate PDF"), "Retranslate PDF")
        XCTAssertEqual(AppLocalization.localized("Export as PDF (Bilingual)"), "Export as PDF (Bilingual)")
        XCTAssertEqual(AppLocalization.localized("Note Selection"), "Note Selection")
        XCTAssertEqual(AppLocalization.localized("Delete Record?"), "Delete Record?")
        XCTAssertEqual(HTMLPDFExportError.renderingFailed.localizedDescription, "Unable to render the HTML content as a PDF.")
    }
}
