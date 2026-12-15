import Foundation

enum PracticeModelPreference {
    /// Optional model for writing practice code; falls back to the Research Agent model.
    static let modelProfileIDKey = "ReadPaper.Practice.ModelProfileID"
}

/// A passage the reader wants to turn into code.
struct PracticeSelectionSeed: Equatable, Sendable {
    var paperID: UUID
    var paperTitle: String
    var quote: String
    var localContext: String?
    var citation: PaperCitation
    /// Exercise mode: leave the key lines for the reader and add tests.
    var isExercise: Bool
    /// The citation's link text, e.g. "Goodfellow et al., 2016, p. 12".
    var citationLabel: String
}

/// The original-side text on the reader's screen, sent with a typed request so "this
/// formula" or "the example above" can be resolved.
struct PracticeScreenContext: Equatable, Sendable {
    /// One-based; nil for HTML.
    var pageNumber: Int?
    var text: String

    static let maxCharacters = 4000

    init(pageNumber: Int?, text: String) {
        self.pageNumber = pageNumber
        self.text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxCharacters))
    }

    init(_ focus: ReadingFocus) {
        self.init(pageNumber: focus.pageIndex.map { $0 + 1 }, text: focus.text)
    }
}

/// What the generator asks the model for.
enum PracticeGenerationRequest: Equatable, Sendable {
    /// Code for a passage, or an exercise on it.
    case passage(PracticeSelectionSeed)
    /// A free-form request typed in the practice pane, with the screen when the reader
    /// left it attached.
    case instruction(String, screen: PracticeScreenContext?)
    /// Repair a cell that raised an error.
    case fix(code: String, error: String)
}

/// Variables and modules in the kernel, so new code reuses what earlier cells made.
struct PracticeKernelState: Equatable, Sendable {
    struct Variable: Equatable, Sendable {
        var name: String
        var type: String
        var shape: String?
        var module: String?
    }

    var pythonVersion: String?
    var variables: [Variable]

    /// Runs in the kernel without touching its history; prints one marked JSON line.
    static let probeCode = """
    def __freddie_state():
        import json as _j, sys as _s, types as _t
        _ns = get_ipython().user_ns
        _skip = {'In', 'Out', 'exit', 'quit', 'get_ipython', 'open'}
        _out = []
        for _k, _v in list(_ns.items()):
            if _k.startswith('_') or _k in _skip:
                continue
            _d = {'n': _k}
            if isinstance(_v, _t.ModuleType):
                _d['t'] = 'module'; _d['m'] = _v.__name__
            elif isinstance(_v, type):
                _d['t'] = 'class'
            elif isinstance(_v, (_t.FunctionType, _t.BuiltinFunctionType)):
                _d['t'] = 'function'
            else:
                _d['t'] = type(_v).__name__
                _sh = getattr(_v, 'shape', None)
                if _sh is not None:
                    try:
                        _d['s'] = str(tuple(_sh))
                    except Exception:
                        pass
            _out.append(_d)
        print('__FREDDIE_STATE__' + _j.dumps({'py': _s.version.split()[0], 'vars': _out[:80]}))
    __freddie_state()
    del __freddie_state
    """

    static let marker = "__FREDDIE_STATE__"

    init(pythonVersion: String?, variables: [Variable]) {
        self.pythonVersion = pythonVersion
        self.variables = variables
    }

    /// Reads the probe's output; nil when the marker is missing.
    init?(probeOutput: String) {
        guard let line = probeOutput.components(separatedBy: "\n").first(where: { $0.hasPrefix(Self.marker) }),
              let json = try? JSONDecoder().decode(PracticeJSON.self, from: Data(line.dropFirst(Self.marker.count).utf8))
        else { return nil }
        pythonVersion = json["py"]?.stringValue
        if case .array(let items) = json["vars"] {
            variables = items.compactMap { item in
                guard let name = item["n"]?.stringValue else { return nil }
                return Variable(
                    name: name,
                    type: item["t"]?.stringValue ?? "object",
                    shape: item["s"]?.stringValue,
                    module: item["m"]?.stringValue
                )
            }
        } else {
            variables = []
        }
    }

    var summary: String {
        var lines: [String] = []
        if let pythonVersion { lines.append("Python \(pythonVersion)") }
        if variables.isEmpty {
            lines.append("(no user variables yet)")
        }
        for variable in variables {
            if let module = variable.module {
                lines.append("- \(variable.name): module \(module)")
            } else if let shape = variable.shape {
                lines.append("- \(variable.name): \(variable.type), shape \(shape)")
            } else {
                lines.append("- \(variable.name): \(variable.type)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// The model's answer, split into its parts.
struct PracticeGeneratedCode: Equatable, Sendable {
    var explanation: String
    var code: String
    /// The reference solution of an exercise.
    var solution: String?
}

/// Prompts for practice code. The model gets the passage, the cells already in the
/// notebook and the kernel's variables; never the book's full text.
enum PracticePrompt {
    static let maxPreviousCodeCharacters = 8000
    static let maxErrorCharacters = 4000

    static func messages(
        for request: PracticeGenerationRequest,
        bookTitle: String,
        previousCells: [PracticeCell],
        kernelState: PracticeKernelState?,
        languageName: String
    ) -> [LLMCompletionMessage] {
        [
            LLMCompletionMessage(role: "system", content: systemPrompt(for: request, languageName: languageName)),
            LLMCompletionMessage(role: "user", content: userPrompt(
                for: request,
                bookTitle: bookTitle,
                previousCells: previousCells,
                kernelState: kernelState
            )),
        ]
    }

    static func systemPrompt(for request: PracticeGenerationRequest, languageName: String) -> String {
        var rules = """
        You write Python for a reader who is working through a technical book in a reading app. \
        Your code runs in the reader's Jupyter (IPython) kernel, next to the cells they already ran.

        Rules:
        - Reuse variables, functions and imports that already exist in the kernel when they fit; do not redefine them without reason.
        - Prefer the standard library, numpy, matplotlib and pandas. If another package is needed, make the first line `%pip install -q <package>`.
        - Keep it small and quick: it should finish within a minute on a laptop CPU. Use small synthetic data instead of downloading datasets unless the passage needs a specific dataset.
        - Make the result visible: print values or draw a plot with matplotlib, and check the outcome against what the passage says (an assert or a printed comparison) when possible.
        - Name things after the book's notation so the reader can map code to text. Comments in \(languageName), short.
        - Never read environment variables, credentials or files outside the current working directory, and never send data over the network except to install packages.
        """
        switch request {
        case .passage(let seed) where seed.isExercise:
            rules += """

            This is an exercise. Answer with:
            1. At most two sentences in \(languageName) describing the task.
            2. One ```python block: the scaffold. Leave the key lines the passage teaches for the reader, marked `# TODO` and ending in `raise NotImplementedError`. Below them, tests with assert statements that pass only when the TODOs are done correctly, then `print("All tests passed")`.
            3. A second ```python block: the same cell with the TODOs completed (the reference solution).
            """
        case .fix:
            rules += """

            A cell failed. Answer with one sentence in \(languageName) saying what was wrong, then the corrected full cell as one ```python block. Change only what the fix needs.
            """
        default:
            rules += """

            Answer with at most three sentences in \(languageName) explaining what the code shows, then exactly one ```python block.
            """
        }
        return rules
    }

    static func userPrompt(
        for request: PracticeGenerationRequest,
        bookTitle: String,
        previousCells: [PracticeCell],
        kernelState: PracticeKernelState?
    ) -> String {
        var sections: [String] = ["Book: \(bookTitle)"]
        if let kernelState {
            sections.append("Kernel state:\n\(kernelState.summary)")
        } else {
            sections.append("Kernel state: not connected yet; assume a fresh kernel.")
        }
        let previous = previousCode(previousCells)
        if !previous.isEmpty {
            sections.append("Cells already in the notebook (oldest first):\n\(previous)")
        }
        switch request {
        case .passage(let seed):
            sections.append("Passage the reader selected:\n\"\"\"\n\(seed.quote)\n\"\"\"")
            if let context = seed.localContext, !context.isEmpty, context != seed.quote {
                sections.append("Text around it:\n\"\"\"\n\(String(context.prefix(3000)))\n\"\"\"")
            }
            sections.append(seed.isExercise
                ? "Write an exercise that makes the reader implement what this passage describes."
                : "Write code that implements or demonstrates what this passage describes.")
        case .instruction(let text, let screen):
            if let screen {
                let page = screen.pageNumber.map { ", page \($0)" } ?? ""
                sections.append(
                    "What the reader has on screen right now (the book's original text\(page)). "
                        + "\"This\", \"the formula above\" and similar words in the request refer to it:\n\"\"\"\n\(screen.text)\n\"\"\""
                )
            } else {
                sections.append("The reader's screen is not included with this request. If the request depends on what they are looking at, say so briefly and ask them to select the passage.")
            }
            sections.append("The reader asks:\n\(text)")
        case .fix(let code, let error):
            sections.append("Failing cell:\n```python\n\(code)\n```")
            sections.append("Error:\n```\n\(String(error.suffix(maxErrorCharacters)))\n```")
        }
        return sections.joined(separator: "\n\n")
    }

    /// The most recent code cells that fit the budget, oldest first.
    static func previousCode(_ cells: [PracticeCell]) -> String {
        var budget = maxPreviousCodeCharacters
        var blocks: [String] = []
        for cell in cells.reversed() where cell.kind == .code {
            let source = cell.source.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !source.isEmpty else { continue }
            let clipped = source.count > 1500 ? String(source.prefix(1500)) + "\n# …" : source
            guard clipped.count <= budget else { break }
            budget -= clipped.count
            blocks.append("```python\n\(clipped)\n```")
        }
        return blocks.reversed().joined(separator: "\n")
    }

    /// Splits an answer into explanation, code and (for exercises) the solution.
    static func parse(_ text: String) -> PracticeGeneratedCode? {
        let blocks = codeBlocks(in: text)
        guard let first = blocks.first else { return nil }
        let explanation = String(text[..<first.range.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return PracticeGeneratedCode(
            explanation: explanation,
            code: first.code,
            solution: blocks.count > 1 ? blocks[1].code : nil
        )
    }

    /// The code written so far in a streamed answer, for showing it as it arrives.
    static func partialCode(_ text: String) -> String? {
        guard let opening = text.range(of: "```") else { return nil }
        let afterFence = text[opening.upperBound...]
        guard let lineEnd = afterFence.firstIndex(of: "\n") else { return "" }
        let body = afterFence[afterFence.index(after: lineEnd)...]
        if let closing = body.range(of: "```") {
            return String(body[..<closing.lowerBound]).trimmingTrailingNewlines()
        }
        return String(body)
    }

    struct CodeBlock {
        var range: Range<String.Index>
        var code: String
    }

    static func codeBlocks(in text: String) -> [CodeBlock] {
        var blocks: [CodeBlock] = []
        var searchStart = text.startIndex
        while let opening = text.range(of: "```", range: searchStart..<text.endIndex) {
            guard let lineEnd = text[opening.upperBound...].firstIndex(of: "\n") else { break }
            let language = text[opening.upperBound..<lineEnd].trimmingCharacters(in: .whitespaces).lowercased()
            let bodyStart = text.index(after: lineEnd)
            guard let closing = text.range(of: "```", range: bodyStart..<text.endIndex) else {
                // An unterminated last block (output cut short) still counts.
                if ["", "python", "py", "python3", "ipython"].contains(language) {
                    blocks.append(CodeBlock(
                        range: opening.lowerBound..<text.endIndex,
                        code: String(text[bodyStart...]).trimmingTrailingNewlines()
                    ))
                }
                break
            }
            if ["", "python", "py", "python3", "ipython"].contains(language) {
                blocks.append(CodeBlock(
                    range: opening.lowerBound..<closing.upperBound,
                    code: String(text[bodyStart..<closing.lowerBound]).trimmingTrailingNewlines()
                ))
            }
            searchStart = closing.upperBound
        }
        return blocks
    }

    /// The Markdown cell placed above generated code: the passage, its citation and the
    /// model's note. Readable in Jupyter and Colab as well.
    static func passageMarkdown(seed: PracticeSelectionSeed, explanation: String) -> String {
        let quote = PaperCitation.quoteMarkdown(quote: seed.quote, label: seed.citationLabel, citation: seed.citation)
        return explanation.isEmpty ? quote : quote + "\n\n" + explanation
    }
}

private extension String {
    func trimmingTrailingNewlines() -> String {
        var result = self
        while result.last == "\n" || result.last == "\r" { result.removeLast() }
        return result
    }
}
