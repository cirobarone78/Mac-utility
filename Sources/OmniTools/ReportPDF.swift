import AppKit
import UniformTypeIdentifiers
import UtilityCore

/// Trasforma un `HealthReport` in un PDF A4 a più pagine.
/// L'impaginazione la fa AppKit: il testo va in un NSTextView fuori schermo e si «stampa» su file.
@MainActor
enum ReportPDF {
    // Colori fissi chiari: il PDF è carta, i colori dinamici in tema scuro darebbero testo bianco su bianco.
    static let heading = NSColor(srgbRed: 0x0F / 255.0, green: 0x76 / 255.0, blue: 0x6E / 255.0, alpha: 1)
    static let body = NSColor(srgbRed: 0.10, green: 0.13, blue: 0.18, alpha: 1)
    static let muted = NSColor(srgbRed: 0.40, green: 0.44, blue: 0.50, alpha: 1)
    static let warning = NSColor(srgbRed: 0.72, green: 0.45, blue: 0.00, alpha: 1)
    static let danger = NSColor(srgbRed: 0.75, green: 0.13, blue: 0.13, alpha: 1)
    static let good = NSColor(srgbRed: 0.08, green: 0.50, blue: 0.30, alpha: 1)

    static func color(for tone: HealthReport.Tone) -> NSColor {
        switch tone {
        case .normal: body
        case .good: good
        case .warning: warning
        case .critical: danger
        }
    }

    static func attributedText(for report: HealthReport) -> NSAttributedString {
        let out = NSMutableAttributedString()

        func paragraph(before: CGFloat, after: CGFloat, indent: CGFloat = 0) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.paragraphSpacingBefore = before
            p.paragraphSpacing = after
            p.lineSpacing = 2
            p.firstLineHeadIndent = indent
            p.headIndent = indent
            return p
        }
        func add(_ text: String, font: NSFont, color: NSColor, style: NSParagraphStyle) {
            out.append(NSAttributedString(string: text + "\n", attributes: [
                .font: font, .foregroundColor: color, .paragraphStyle: style,
            ]))
        }

        let f = DateFormatter()
        f.locale = AppLocalization.displayLocale
        f.dateStyle = .full
        f.timeStyle = .short

        add(L("Stato del Mac"), font: .systemFont(ofSize: 24, weight: .bold), color: heading,
            style: paragraph(before: 0, after: 2))
        let when = f.string(from: report.date)
        add(L("Report di OmniTools · \(when)"), font: .systemFont(ofSize: 11),
            color: muted, style: paragraph(before: 0, after: 6))

        // «In sintesi», poi il confronto con un'analisi precedente (se c'è), poi le altre sezioni fisse.
        for section in report.displaySections {
            add(section.title, font: .systemFont(ofSize: 15, weight: .semibold), color: heading,
                style: paragraph(before: 18, after: 6))
            for line in section.lines {
                let weight: NSFont.Weight = line.tone == .critical ? .semibold : .regular
                add(line.text, font: .systemFont(ofSize: 11, weight: weight), color: color(for: line.tone),
                    style: paragraph(before: 0, after: 4, indent: 8))
            }
        }
        return out
    }

    /// Scrive il PDF A4. Va chiamata sul filo principale.
    static func write(_ text: NSAttributedString, to url: URL) throws {
        let info = NSPrintInfo()
        info.paperSize = NSSize(width: 595.28, height: 841.89)
        info.topMargin = 56
        info.bottomMargin = 56
        info.leftMargin = 50
        info.rightMargin = 50
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        // Si scrive prima in un file temporaneo: se qualcosa va storto, il report di prima resta intatto.
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("pdf")
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL.rawValue] = temp

        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        view.textContainerInset = .zero
        view.drawsBackground = false
        view.textStorage?.setAttributedString(text)
        if let container = view.textContainer, let layout = view.layoutManager {
            layout.ensureLayout(for: container)
            view.frame.size.height = ceil(layout.usedRect(for: container).height) + 1
        }

        let op = NSPrintOperation(view: view, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        guard op.run(), FileManager.default.fileExists(atPath: temp.path) else {
            try? FileManager.default.removeItem(at: temp)
            throw NSError(domain: "OmniTools", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: L("Il PDF non è stato creato.")])
        }
        // Se c'era già un file con lo stesso nome (l'utente ha confermato la sostituzione), lo rimpiazza.
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: url)
        }
    }

    /// Chiede dove salvare, scrive il PDF e lo apre in Anteprima. Restituisce nil se si annulla.
    @discardableResult
    static func save(report: HealthReport) throws -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        panel.nameFieldStringValue = HealthReport.fileName(now: report.date)
        panel.prompt = L("Salva report")
        panel.message = L("Il report contiene solo numeri e stati del Mac: niente file personali.")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        try write(attributedText(for: report), to: url)
        NSWorkspace.shared.open(url)
        return url
    }
}
