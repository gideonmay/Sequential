#!/usr/bin/env swift
//	make-manual-pdf.swift: makes the offline manual, "docs/Sequential Manual.pdf",
//	from the Help book's English pages (the manual, then the keyboard shortcuts),
//	so there's one text to keep up to date. Run it from the source folder after
//	changing them:
//
//		swift Scripts/make-manual-pdf.swift [output.pdf]
//
//	2026/12/09 added

import AppKit
import PDFKit
import WebKit

let sourceFolder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let helpFolder = sourceFolder.appendingPathComponent("Resources/Sequential.help/Contents/Resources")
let pages = ["manual.html", "shortcuts.html"].map { helpFolder.appendingPathComponent("en.lproj/\($0)") }
let output = CommandLine.arguments.count > 1 ?
	URL(fileURLWithPath: CommandLine.arguments[1], relativeTo: sourceFolder) :
	sourceFolder.appendingPathComponent("docs/Sequential Manual.pdf")

for page in pages where !FileManager.default.fileExists(atPath: page.path) {
	FileHandle.standardError.write("make-manual-pdf: run it in Sequential's source folder (\(page.path) is missing)\n".data(using: .utf8)!)
	exit(1)
}

//	A4 with 2 cm margins
let printInfo = NSPrintInfo()
printInfo.paperSize = NSSize(width: 595.0, height: 842.0)
printInfo.topMargin = 57.0
printInfo.bottomMargin = 57.0
printInfo.leftMargin = 57.0
printInfo.rightMargin = 57.0
printInfo.horizontalPagination = .fit
printInfo.verticalPagination = .automatic
printInfo.isHorizontallyCentered = false
printInfo.isVerticallyCentered = false
printInfo.jobDisposition = .save

final class Renderer: NSObject, WKNavigationDelegate {
	let webView: WKWebView
	let window: NSWindow
	var finished: (() -> Void)?

	override init() {
		let size = NSSize(width: printInfo.paperSize.width - printInfo.leftMargin - printInfo.rightMargin, height: 800.0)
		webView = WKWebView(frame: NSRect(origin: .zero, size: size))
		window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
		super.init()
		window.contentView = webView
		webView.navigationDelegate = self
	}

	//	renders a page into a PDF file (paginated, as when printed)
	func render(_ page: URL, to file: URL, completion: @escaping () -> Void) {
		finished = { [unowned self] in
			let info = printInfo.copy() as! NSPrintInfo
			info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = file
			let operation = self.webView.printOperation(with: info)
			operation.showsPrintPanel = false
			operation.showsProgressPanel = false
			operation.view?.frame = self.webView.bounds
			operation.runModal(for: self.window, delegate: nil, didRun: nil, contextInfo: nil)
			//	the operation runs asynchronously; wait until the file is written
			func check() {
				if let document = PDFDocument(url: file), document.pageCount > 0 { completion() }
				else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: check) }
			}
			check()
		}
		webView.loadFileURL(page, allowingReadAccessTo: helpFolder)
	}

	func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
		//	WebKit's pagination ignores break-inside and break-after: an inline-block
		//	is moved to the next page whole, so make each table row a line of two
		//	inline-block cells, and keep a heading with the (short) block after it
		let script = """
			const style = document.createElement('style');
			style.textContent = `
				tr { display: block; border-top: 1px solid #bbb; white-space: nowrap; }
				td { display: inline-block; vertical-align: top; border: 0; box-sizing: border-box; white-space: normal; }
				td:first-child { width: 68%; }
				td:last-child { width: 32%; }
				td:only-child { width: 100%; }
				.options td:first-child { width: 12%; }
				.options td:last-child { width: 88%; }
				pre { white-space: pre; font-size: 0.8em; }
				.keep { display: inline-block; width: 100%; }
				.keep > h2, .keep > h3 { margin-top: 0; }
			`;
			document.head.appendChild(style);
			for (const heading of document.querySelectorAll('h2, h3')) {
				const next = heading.nextElementSibling;
				const box = document.createElement('div');
				if (!next || next.getBoundingClientRect().height > 250) {
					//	a long block: keep room for its first lines after the heading
					box.style.cssText = 'display: inline-block; width: 100%; padding-bottom: 80px; margin-bottom: -80px';
					heading.before(box);
					box.append(heading);
					continue;
				}
				box.className = 'keep';
				box.style.marginTop = getComputedStyle(heading).marginTop;
				heading.before(box);
				box.append(heading, next);
			}
			"""
		webView.evaluateJavaScript(script) { _, _ in
			//	let the layout settle
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.finished?() }
		}
	}
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let renderer = Renderer()
let temporaryFolder = FileManager.default.temporaryDirectory.appendingPathComponent("make-manual-pdf-\(getpid())")
try? FileManager.default.createDirectory(at: temporaryFolder, withIntermediateDirectories: true)
var parts: [URL] = []

func renderNext(_ index: Int) {
	guard index < pages.count else {
		let manual = PDFDocument()
		for part in parts {
			guard let document = PDFDocument(url: part) else { continue }
			for i in 0..<document.pageCount { manual.insert(document.page(at: i)!, at: manual.pageCount) }
		}
		manual.documentAttributes = [PDFDocumentAttribute.titleAttribute: "Sequential Manual",
									 PDFDocumentAttribute.subjectAttribute: "The Sequential image and comic viewer, and the sequential-tag command line tool"]
		try? FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
		let ok = manual.write(to: output)
		try? FileManager.default.removeItem(at: temporaryFolder)
		print(ok ? "make-manual-pdf: \(manual.pageCount) pages in \(output.path)" : "make-manual-pdf: couldn't write \(output.path)")
		exit(ok ? 0 : 1)
	}
	let part = temporaryFolder.appendingPathComponent("\(index).pdf")
	parts.append(part)
	renderer.render(pages[index], to: part) { renderNext(index + 1) }
}

DispatchQueue.main.async { renderNext(0) }
//	gives up when the rendering hangs
DispatchQueue.main.asyncAfter(deadline: .now() + 60.0) {
	FileHandle.standardError.write("make-manual-pdf: timed out\n".data(using: .utf8)!)
	exit(1)
}
app.run()
