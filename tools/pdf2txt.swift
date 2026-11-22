// Prints the text layer of a PDF (used by tools/lexi.py split for .pdf files).
// Usage: swift tools/pdf2txt.swift book.pdf
import Foundation
import PDFKit

guard CommandLine.arguments.count > 1, let document = PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments[1])) else {
    FileHandle.standardError.write(Data("usage: swift pdf2txt.swift <file.pdf>\n".utf8))
    exit(1)
}
for index in 0..<document.pageCount {
    // A blank line between pages; lexi.py re-joins wrapped lines into paragraphs.
    print((document.page(at: index)?.string ?? "") + "\n")
}
