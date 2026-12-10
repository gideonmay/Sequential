#!/usr/bin/env swift
//	make-manual-pdf.swift: makes the offline manual, "docs/Sequential Manual.pdf",
//	from the Help book's English pages (the manual, then the keyboard shortcuts),
//	so there's one text to keep up to date. Run it from the source folder after
//	changing them:
//
//		swift Scripts/make-manual-pdf.swift [output.pdf]
//
//	It adds a table of contents, an index, bookmarks (the PDF outline), page
//	numbers and links (the contents, the index and the pages' own links).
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

//	MARK: - rendering a page with WebKit

//	a heading or a term in bold, in the order of the page
struct Target: Decodable {
	let kind: String	//	h1, h2, h3 or b
	let text: String
}
struct PageInfo: Decodable {
	let targets: [Target]
	let anchors: [String: Int]	//	<a name> -> the index of the heading after it
}

final class Renderer: NSObject, WKNavigationDelegate {
	let webView: WKWebView
	let window: NSWindow
	var finished: (() -> Void)?
	var info: PageInfo?

	override init() {
		let size = NSSize(width: printInfo.paperSize.width - printInfo.leftMargin - printInfo.rightMargin, height: 800.0)
		webView = WKWebView(frame: NSRect(origin: .zero, size: size))
		window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
		super.init()
		window.contentView = webView
		webView.navigationDelegate = self
	}

	//	renders a page (a file, or HTML) into a PDF file, paginated as when printed
	func render(_ page: URL?, html: String? = nil, to file: URL, completion: @escaping (PageInfo?) -> Void) {
		info = nil
		try? FileManager.default.removeItem(at: file)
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
				if let document = PDFDocument(url: file), document.pageCount > 0 { completion(self.info) }
				else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: check) }
			}
			check()
		}
		if let page { webView.loadFileURL(page, allowingReadAccessTo: helpFolder) }
		else { webView.loadHTMLString(html!, baseURL: nil) }
	}

	func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
		//	WebKit's pagination ignores break-inside and break-after: an inline-block
		//	is moved to the next page whole, so make each table row a line of two
		//	inline-block cells, and keep a heading with the (short) block after it.
		//	Then list the headings and the terms in bold, for the contents and the index.
		let script = """
			const style = document.createElement('style');
			style.textContent = `
				* { font-variant-ligatures: none; }	/* their glyphs come out as wrong characters in the PDF's text */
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
			const elements = [...document.querySelectorAll('h1, h2, h3, b, a[name]')];
			const targets = [], anchors = {};
			let pending = [];
			for (const element of elements) {
				if (element.tagName == 'A') { pending.push(element.getAttribute('name')); continue; }
				const text = element.textContent.replace(/\\s+/g, ' ').trim();
				if (element.tagName != 'B') { for (const name of pending) anchors[name] = targets.length; pending = []; }
				targets.push({kind: element.tagName.toLowerCase(), text: text});
			}
			JSON.stringify({targets: targets, anchors: anchors});
			"""
		webView.evaluateJavaScript(script) { result, _ in
			if let json = result as? String { self.info = try? JSONDecoder().decode(PageInfo.self, from: Data(json.utf8)) }
			//	let the layout settle
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.finished?() }
		}
	}
}

//	MARK: - finding things in the rendered pages

//	a place in a part: its page, and the top left of the text
struct Place {
	let part: Int
	let page: Int
	let point: NSPoint
	let bounds: NSRect
}

func isLater(_ a: Place, than b: Place) -> Bool {
	if a.page != b.page { return a.page > b.page }
	if abs(a.bounds.maxY - b.bounds.maxY) > 2.0 { return a.bounds.maxY < b.bounds.maxY }
	return a.bounds.minX > b.bounds.minX
}

func isBoldOrLarge(_ selection: PDFSelection, _ kind: String) -> Bool {
	guard let font = selection.attributedString?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else { return false }
	return kind == "b" ? font.fontDescriptor.symbolicTraits.contains(.bold) : font.pointSize > 13.0
}

//	finds each target in a part, in order: headings by their larger font, terms by bold
func locate(_ info: PageInfo, in document: PDFDocument, part: Int) -> [Place?] {
	var places: [Place?] = []
	var previous: Place?
	var h1Size: CGFloat = 0.0
	for target in info.targets {
		var found: Place?
		//	text that wraps to the next line (or has a ligature) isn't found whole:
		//	then look for its first words
		let words = target.text.components(separatedBy: " ")
		var selections: [PDFSelection] = []
		for count in stride(from: words.count, through: 1, by: -1) {
			let text = words.prefix(count).joined(separator: " ")
			if count < words.count && text.count < 4 { break }
			selections = document.findString(text, withOptions: [.literal]).filter { selection in
				guard let page = selection.pages.first, let previous else { return true }
				let bounds = selection.bounds(for: page)
				return isLater(Place(part: part, page: document.index(for: page), point: .zero, bounds: bounds), than: previous)
			}
			if !selections.isEmpty && (count == words.count || selections.contains { isBoldOrLarge($0, target.kind) }) { break }
		}
		for selection in selections {
			guard let page = selection.pages.first, let font = selection.attributedString?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else { continue }
			let index = document.index(for: page)
			let bounds = selection.bounds(for: page)
			let place = Place(part: part, page: index, point: NSPoint(x: bounds.minX, y: bounds.maxY + 6.0), bounds: bounds)
			if let previous, !isLater(place, than: previous) { continue }
			let isBold = font.fontDescriptor.symbolicTraits.contains(.bold)
			switch target.kind {
			case "h1": if h1Size == 0.0 { h1Size = font.pointSize }
			case "b": if !isBold || font.pointSize > h1Size * 0.55 { continue }
			default: if font.pointSize < h1Size * 0.55 { continue }
			}
			found = place
			break
		}
		if let found { previous = found }
		places.append(found)
	}
	return places
}

//	the links in the rendered contents or index: each entry's label is found
//	(in order; by its first words when it wraps or has a ligature), then the
//	page numbers after it on its line link to their pages, or (wholeLine) the
//	line links to the entry's one target
func numberLinks(in document: PDFDocument, entries: [(label: String, pages: [Int])], wholeLine: Bool = false) -> [(page: Int, bounds: NSRect, target: Int, entry: Int)] {
	var links: [(page: Int, bounds: NSRect, target: Int, entry: Int)] = []
	var last: PDFSelection?
	func next(_ text: String, after selection: PDFSelection?) -> PDFSelection? {
		if let selection { return document.findString(text, fromSelection: selection, withOptions: [.literal]) }
		return document.findString(text, withOptions: [.literal]).first
	}
	for (e, entry) in entries.enumerated() {
		var label: PDFSelection?
		let words = entry.label.components(separatedBy: " ")
		for count in stride(from: words.count, through: 1, by: -1) {
			let text = words.prefix(count).joined(separator: " ")
			if count < words.count && text.count < 4 { break }
			if let found = next(text, after: last) { label = found; break }
		}
		guard let label, let page = label.pages.first else { continue }
		last = label
		let line = label.bounds(for: page)
		let p = document.index(for: page)
		if wholeLine {
			links.append((p, NSRect(x: printInfo.leftMargin, y: line.minY - 2.0, width: printInfo.paperSize.width - printInfo.leftMargin - printInfo.rightMargin, height: line.height + 4.0), entry.pages[0], e))
			continue
		}
		for target in entry.pages {
			guard let number = next(String(target), after: last), number.pages.first == page else { break }
			let bounds = number.bounds(for: page)
			guard abs(bounds.midY - line.midY) < line.height else { break }
			last = number
			links.append((p, bounds.insetBy(dx: -2.0, dy: -2.0), target, e))
		}
	}
	return links
}

func escape(_ text: String) -> String {
	text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
}

let css = (try? String(contentsOf: helpFolder.appendingPathComponent("main.css"), encoding: .utf8)) ?? ""
func listPage(title: String, body: String) -> String {
	"""
	<!DOCTYPE html><html><head><meta charset="utf-8"><style>\(css)
	* { font-variant-ligatures: none; }
	h1 { margin-bottom: 0.8em; }
	.line { display: flex; align-items: baseline; margin: 0.25em 0; }
	.line .fill { flex: 1; border-bottom: 1px dotted #999; margin: 0 0.4em; }
	.level1 { font-weight: bold; margin-top: 0.9em; }
	.level2 { margin-left: 1.5em; }
	.index .line { margin: 0.1em 0; font-size: 0.9em; }
	.group { display: inline-block; width: 100%; }
	.letter { font-weight: bold; margin-top: 0.8em; border-bottom: 1px solid #bbb; }
	</style></head><body><h1>\(escape(title))</h1>\(body)</body></html>
	"""
}

//	MARK: - making the manual

//	PDFKit logs every attributedString of a selection: keep its log out of ours
let standardError = FileHandle(fileDescriptor: dup(2))
freopen("/dev/null", "w", stderr)

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let renderer = Renderer()
let temporaryFolder = FileManager.default.temporaryDirectory.appendingPathComponent("make-manual-pdf-\(getpid())")
try? FileManager.default.createDirectory(at: temporaryFolder, withIntermediateDirectories: true)

func fail(_ message: String) -> Never {
	standardError.write("make-manual-pdf: \(message)\n".data(using: .utf8)!)
	try? FileManager.default.removeItem(at: temporaryFolder)
	exit(1)
}

var parts: [PDFDocument] = []
var infos: [PageInfo] = []
var places: [[Place?]] = []

func renderParts(_ index: Int, then: @escaping () -> Void) {
	guard index < pages.count else { then(); return }
	let file = temporaryFolder.appendingPathComponent("part\(index).pdf")
	renderer.render(pages[index], to: file) { info in
		guard let info, let document = PDFDocument(url: file) else { fail("couldn't render \(pages[index].lastPathComponent)") }
		parts.append(document)
		infos.append(info)
		places.append(locate(info, in: document, part: index))
		renderParts(index + 1, then: then)
	}
}

//	the index's name for a term: "File > Open Tagged…" is "Open Tagged (File)"
func indexName(_ text: String) -> String? {
	var name = text.trimmingCharacters(in: CharacterSet(charactersIn: " :…"))
	if name.hasSuffix("?") || name.isEmpty { return nil }
	let path = name.components(separatedBy: " > ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " …")) }
	if path.count > 1 { name = "\(path.last!) (\(path.dropLast().joined(separator: " > ")))" }
	return name
}

renderParts(0) {
	//	the numbers of the parts' pages: after the contents
	let bodyCount = parts.reduce(0) { $0 + $1.pageCount }
	func number(_ place: Place, contentsCount: Int) -> Int {
		contentsCount + parts[..<place.part].reduce(0) { $0 + $1.pageCount } + place.page + 1
	}

	//	the entries of the contents (h1 and h2) and the index (h2, h3 and terms)
	func contentsEntries(_ contentsCount: Int) -> [(label: String, level: Int, place: Place)] {
		var entries: [(label: String, level: Int, place: Place)] = []
		for (p, info) in infos.enumerated() {
			for (t, target) in info.targets.enumerated() where target.kind == "h1" || target.kind == "h2" {
				guard let place = places[p][t] else { continue }
				entries.append((target.text, target.kind == "h1" ? 1 : 2, place))
			}
		}
		return entries
	}
	var index: [String: (name: String, pages: [Int], places: [Place])] = [:]
	func addToIndex(_ name: String, _ place: Place) {
		let key = name.lowercased()
		var entry = index[key] ?? (name, [], [])
		entry.places.append(place)
		index[key] = entry
	}
	for (p, info) in infos.enumerated() {
		var section = ""	//	the h2 a target is in
		for (t, target) in info.targets.enumerated() where target.kind != "h1" {
			if target.kind == "h2" { section = target.text }
			guard let place = places[p][t], var name = indexName(target.text) else { continue }
			//	the command line section's subheadings (Usage, Examples...) and the tool itself
			let tool = section.components(separatedBy: "Command line: ").dropFirst().first
			if let tool, target.kind == "h2" { addToIndex(tool, place) }
			if let tool, target.kind == "h3" { name += " (\(tool))" }
			addToIndex(name, place)
		}
	}
	let indexKeys = index.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }

	func contentsHTML(_ contentsCount: Int, indexPage: Int) -> String {
		var body = ""
		for entry in contentsEntries(contentsCount) {
			body += "<div class=\"line level\(entry.level)\"><span>\(escape(entry.label))</span><span class=\"fill\"></span><span>\(number(entry.place, contentsCount: contentsCount))</span></div>\n"
		}
		body += "<div class=\"line level1\"><span>Index</span><span class=\"fill\"></span><span>\(indexPage)</span></div>\n"
		return listPage(title: "Contents", body: body)
	}
	func indexHTML(_ contentsCount: Int) -> (String, [(label: String, pages: [Int])]) {
		var body = "<div class=\"index\">"
		var entries: [(label: String, pages: [Int])] = []
		var letter = ""
		for key in indexKeys {
			let entry = index[key]!
			let first = String(entry.name.prefix(1)).uppercased()
			let numbers = Array(Set(entry.places.map { number($0, contentsCount: contentsCount) })).sorted()
			let line = "<div class=\"line\"><span>\(escape(entry.name))</span><span class=\"fill\"></span><span>\(numbers.map(String.init).joined(separator: ", "))</span></div>\n"
			//	a letter is kept with its first entry (an inline-block isn't split between pages)
			if first != letter { letter = first; body += "<div class=\"group\"><div class=\"letter\">\(escape(letter))</div>\(line)</div>\n" }
			else { body += line }
			entries.append((entry.name, numbers))
		}
		return (listPage(title: "Index", body: body + "</div>"), entries)
	}

	//	the contents' length doesn't depend on its numbers: render it once to count its pages
	let contentsFile = temporaryFolder.appendingPathComponent("contents.pdf")
	let indexFile = temporaryFolder.appendingPathComponent("index.pdf")
	renderer.render(nil, html: contentsHTML(1, indexPage: 999), to: contentsFile) { _ in
		guard let draft = PDFDocument(url: contentsFile) else { fail("couldn't render the contents") }
		let contentsCount = draft.pageCount
		let indexPage = contentsCount + bodyCount + 1
		let (html, indexEntries) = indexHTML(contentsCount)
		renderer.render(nil, html: html, to: indexFile) { _ in
			renderer.render(nil, html: contentsHTML(contentsCount, indexPage: indexPage), to: contentsFile) { _ in
				guard let contents = PDFDocument(url: contentsFile), let indexDocument = PDFDocument(url: indexFile), contents.pageCount == contentsCount else { fail("couldn't render the contents and the index") }
				finish(contents: contents, indexDocument: indexDocument, indexEntries: indexEntries, contentsEntries: contentsEntries(contentsCount), contentsCount: contentsCount, indexPage: indexPage)
			}
		}
	}
}

//	a place in the finished PDF: a page (from 0) and a point on it
struct Spot: Hashable {
	let page: Int
	let x: Int
	let y: Int
	var name: String { "p\(page)-\(x)-\(y)" }
}

func finish(contents: PDFDocument, indexDocument: PDFDocument, indexEntries: [(label: String, pages: [Int])], contentsEntries: [(label: String, level: Int, place: Place)], contentsCount: Int, indexPage: Int) {
	func start(ofPart part: Int) -> Int { contentsCount + parts[..<part].reduce(0) { $0 + $1.pageCount } }
	func spot(_ place: Place) -> Spot { Spot(page: start(ofPart: place.part) + place.page, x: Int(place.point.x), y: Int(place.point.y)) }
	func top(ofPage number: Int) -> Spot { Spot(page: number - 1, x: 0, y: Int(printInfo.paperSize.height)) }

	//	the links: (page, rect) -> a spot, or a URL
	var links: [(page: Int, bounds: NSRect, to: Spot)] = []
	var urlLinks: [(page: Int, bounds: NSRect, url: URL)] = []
	//	the contents: each line goes to its heading
	for link in numberLinks(in: contents, entries: contentsEntries.map { ($0.label, [0]) } + [("Index", [0])], wholeLine: true) {
		links.append((link.page, link.bounds, link.entry < contentsEntries.count ? spot(contentsEntries[link.entry].place) : top(ofPage: indexPage)))
	}
	//	the index: each page number goes to that page
	let indexStart = start(ofPart: parts.count)
	for link in numberLinks(in: indexDocument, entries: indexEntries) {
		links.append((indexStart + link.page, link.bounds, top(ofPage: link.target)))
	}
	//	the pages' own links: to a place in the same page, or (as a file URL) to the other page
	for (p, part) in parts.enumerated() {
		for i in 0..<part.pageCount {
			for annotation in part.page(at: i)!.annotations where annotation.type == "Link" {
				let page = start(ofPart: p) + i
				if let target = annotation.destination, let targetPage = target.page {
					links.append((page, annotation.bounds, Spot(page: start(ofPart: p) + part.index(for: targetPage), x: Int(target.point.x), y: Int(target.point.y))))
				} else if let url = annotation.url, url.isFileURL, let q = pages.firstIndex(where: { $0.lastPathComponent == url.lastPathComponent }) {
					if let anchor = url.fragment.flatMap({ infos[q].anchors[$0] }), let place = places[q][anchor] { links.append((page, annotation.bounds, spot(place))) }
					else { links.append((page, annotation.bounds, top(ofPage: start(ofPart: q) + 1))) }
				} else if let url = annotation.url, !url.isFileURL {
					urlLinks.append((page, annotation.bounds, url))
				}
			}
		}
	}

	//	the bookmarks: Contents, each page's h1 with its h2s and their h3s, Index
	//	(as CGPDFContextSetOutline wants them; PDFKit doesn't write an outline)
	final class Item {
		let title: String
		let spot: Spot
		var children: [Item] = []
		init(_ title: String, _ spot: Spot) { self.title = title; self.spot = spot }
		var dictionary: [String: Any] {
			var d: [String: Any] = ["Title": title, "Destination": spot.page + 1,
									"DestinationRect": CGRect(x: CGFloat(spot.x), y: CGFloat(spot.y), width: 0.0, height: 0.0).dictionaryRepresentation]
			if !children.isEmpty { d["Children"] = children.map { $0.dictionary } }
			return d
		}
	}
	var outline: [Item] = [Item("Contents", top(ofPage: 1))]
	for (p, info) in infos.enumerated() {
		var h1: Item?, h2: Item?
		for (t, target) in info.targets.enumerated() where target.kind != "b" {
			guard let place = places[p][t] else { continue }
			let item = Item(target.text, spot(place))
			switch target.kind {
			case "h1": outline.append(item); h1 = item; h2 = nil
			case "h2": if let h1 { h1.children.append(item) } else { outline.append(item) }; h2 = item
			default: if let parent = h2 ?? h1 { parent.children.append(item) } else { outline.append(item) }
			}
		}
	}
	outline.append(Item("Index", top(ofPage: indexPage)))

	//	all the pages, in order, with their numbers at the foot, their links and the spots they go to
	let sources: [PDFPage] = [contents, parts[0], parts[1], indexDocument].flatMap { document in (0..<document.pageCount).map { document.page(at: $0)! } }
	let spots = Set(links.map { $0.to })
	var mediaBox = NSRect(origin: .zero, size: printInfo.paperSize)
	try? FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
	let attributes: [String: Any] = [kCGPDFContextTitle as String: "Sequential Manual",
									 kCGPDFContextSubject as String: "The Sequential image and comic viewer, and the sequential-tag command line tool"]
	guard let context = CGContext(output as CFURL, mediaBox: &mediaBox, attributes as CFDictionary) else { fail("couldn't write \(output.path)") }
	for (i, page) in sources.enumerated() {
		context.beginPDFPage(nil)
		NSGraphicsContext.saveGraphicsState()
		NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
		page.draw(with: .mediaBox, to: context)
		if i > 0 {
			let text = NSAttributedString(string: "\(i + 1)", attributes: [.font: NSFont(name: "Lucida Grande", size: 9.0) ?? NSFont.systemFont(ofSize: 9.0), .foregroundColor: NSColor.gray])
			text.draw(at: NSPoint(x: (mediaBox.width - text.size().width) / 2.0, y: 28.0))
		}
		NSGraphicsContext.restoreGraphicsState()
		for spot in spots where spot.page == i { context.addDestination(spot.name as CFString, at: CGPoint(x: spot.x, y: spot.y)) }
		for link in links where link.page == i { context.setDestination(link.to.name as CFString, for: link.bounds) }
		for link in urlLinks where link.page == i { context.setURL(link.url as CFURL, for: link.bounds) }
		context.endPDFPage()
	}
	CGPDFContextSetOutline(context, ["Children": outline.map { $0.dictionary }] as CFDictionary)
	context.closePDF()
	try? FileManager.default.removeItem(at: temporaryFolder)

	let missing = infos.enumerated().flatMap { p, info in info.targets.enumerated().filter { places[p][$0.offset] == nil }.map { "\"\($0.element.text)\"" } }
	if !missing.isEmpty { standardError.write("make-manual-pdf: not found in the pages, so not in the contents or the index: \(missing.joined(separator: ", "))\n".data(using: .utf8)!) }
	print("make-manual-pdf: \(sources.count) pages, \(links.count + urlLinks.count) links in \(output.path)")
	exit(0)
}

//	gives up when the rendering hangs
DispatchQueue.main.asyncAfter(deadline: .now() + 120.0) { fail("timed out") }
app.run()
