import Foundation
import SwiftData
import HopeCore

/// Library > Add from link, and Share > Hope > Add to her library: one link becomes a book (a story's text, all its
/// pages joined, `StoryLink`) or a comic (a gallery's page pictures in order, `ComicLink`), whichever the page is.
/// Kept as it is, with no content screening (his rule), except the one line that always stays: a gallery whose title
/// or tags mark it as involving minors is refused and nothing of it is kept.
@MainActor
enum LibraryLinkImport {
    enum Outcome {
        case story(LiteratureStory)
        case comic(Comic)
        case failed(String)
    }

    static let refusedMessage = "Hope won't keep this one: its title or tags mark it as involving minors."

    /// `sharedHTML` is the page Safari handed to Share > Hope (used for page 1 when it is page 1).
    /// `progress` gets short lines such as "Page 2 of 5…".
    static func run(_ link: URL, sharedHTML: String? = nil, context: ModelContext,
                    progress: @escaping (String) -> Void) async -> Outcome {
        guard link.scheme == "https", link.host != nil else { return .failed(StoryLinkFetch.Problem.badLink.localizedDescription) }
        let start = StoryLink.firstPage(link)
        progress("Opening the page…")
        let given = StoryLink.isLaterPage(link) ? nil : sharedHTML
        var html = given
        if html == nil { html = await StoryLinkFetch.html(start) }
        guard let first = html else { return .failed(StoryLinkFetch.Problem.unreachable.localizedDescription) }
        let (story, gallery) = await Task.detached(priority: .userInitiated) {
            (StoryLink.page(html: first, url: start), ComicLink.gallery(html: first, url: start))
        }.value
        if ComicLink.looksLikeComic(gallery, storyWords: StoryLink.wordCount(story.paragraphs)) {
            return await comic(start, first: gallery, context: context, progress: progress)
        }
        var firstStory: StoryLink.Page? = StoryLinkFetch.enough(story) ? story : nil
        if firstStory == nil, given != nil { firstStory = await StoryLinkFetch.page(start) }
        guard let firstStory else { return .failed(StoryLinkFetch.Problem.noStory.localizedDescription) }
        return await self.story(start, first: firstStory, context: context, progress: progress)
    }

    // MARK: A story

    private static func story(_ start: URL, first: StoryLink.Page, context: ModelContext,
                              progress: @escaping (String) -> Void) async -> Outcome {
        var pages = [first]
        var walk = StoryLink.Walk(story: start, first: first)
        while let next = walk.nextPage() {
            guard !Task.isCancelled else { return .failed("Stopped.") }
            progress(pageLine(walk.pages, of: walk.knownTotal))
            try? await Task.sleep(for: .milliseconds(400))
            guard let page = await StoryLinkFetch.page(next) else { break }
            pages.append(page)
            walk.take(page)
        }
        guard !Task.isCancelled else { return .failed("Stopped.") }
        progress("Saving…")
        let book: LibraryImport.Book
        do {
            book = try await Task.detached(priority: .userInitiated) { try StoryLink.book(pages: pages, url: start) }.value
        } catch {
            return .failed(StoryLinkFetch.Problem.noStory.localizedDescription)
        }
        switch BookImporter.save(book, source: "web", context: context) {
        case .saved(let saved): return .story(saved)
        case .failed(let message): return .failed(message)
        }
    }

    // MARK: A comic

    private static func comic(_ start: URL, first: ComicLink.Gallery, context: ModelContext,
                              progress: @escaping (String) -> Void) async -> Outcome {
        if ComicLink.refuses(title: first.title, tags: first.tags) { return .failed(refusedMessage) }
        var pictures = [first.images]
        var walk = StoryLink.Walk(story: start, numbered: first.numberedPages, next: first.next)
        while let next = walk.nextPage(limit: ComicLink.maxGalleryPages) {
            guard !Task.isCancelled else { return .failed("Stopped.") }
            progress(pageLine(walk.pages, of: walk.knownTotal))
            try? await Task.sleep(for: .milliseconds(400))
            guard let html = await StoryLinkFetch.html(next) else { break }
            let gallery = await Task.detached(priority: .userInitiated) { ComicLink.gallery(html: html, url: next) }.value
            if ComicLink.refuses(title: gallery.title, tags: gallery.tags) { return .failed(refusedMessage) }
            if gallery.images.isEmpty { break }
            pictures.append(gallery.images)
            walk.take(numbered: gallery.numberedPages, next: gallery.next)
        }
        let urls = ComicLink.join(pictures)
        let names = await ComicLinkFetch.downloadAll(urls, referer: start) { done, total in
            progress("Saving page \(done) of \(total)…")
        }
        guard !Task.isCancelled else {
            ComicLinkFetch.remove(names)
            return .failed("Stopped.")
        }
        guard names.count >= ComicLink.minImages else {
            ComicLinkFetch.remove(names)
            return .failed("Hope couldn't download that comic's pages. Try sharing it from Safari on the page that shows the full pictures.")
        }
        let host = (start.host ?? "").replacingOccurrences(of: "www.", with: "")
        let comic = Comic(title: first.title.isEmpty ? host : first.title, premise: "")
        comic.importedPages = names
        comic.isNew = true
        context.insert(comic)
        do {
            try context.save()
        } catch {
            context.delete(comic)
            ComicLinkFetch.remove(names)
            return .failed("Hope couldn't save that comic.")
        }
        return .comic(comic)
    }

    private static func pageLine(_ page: Int, of total: Int?) -> String {
        if let total { return "Page \(page) of \(total)…" }
        return "Page \(page)…"
    }
}
