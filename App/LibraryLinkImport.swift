import Foundation
import SwiftData
import UIKit
import HopeCore

/// Library > Add from link, and Share > Hope > Add to her library: one link becomes a book (a story's text, all its
/// pages joined, `StoryLink`) or a comic (a gallery's page pictures in order, `ComicLink`), whichever the page is.
/// It runs in the link queue (`FoundMediaCenter`), so he can leave the screen or Hope. Nothing is saved half done:
/// a page or picture that couldn't be fetched just now (lost connection, or iOS stopped Hope after he left) ends the
/// run as `interrupted`, and the queue runs it again from the start when he's back.
/// Kept as it is, with no content screening (his rule), except the one line that always stays: a gallery whose title
/// or tags mark it as involving minors is refused and nothing of it is kept.
@MainActor
enum LibraryLinkImport {
    enum Outcome {
        case story(LiteratureStory)
        case comic(Comic)
        case failed(String)
        /// Stopped part way for a passing reason; nothing was kept. Run it again later.
        case interrupted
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
        let first: String
        if let given {
            first = given
        } else {
            switch await StoryLinkFetch.fetch(start) {
            case .html(let html): first = html
            case .transient: return .interrupted
            case .gone: return .failed(StoryLinkFetch.Problem.unreachable.localizedDescription)
            }
        }
        let (story, gallery) = await Task.detached(priority: .userInitiated) {
            (StoryLink.page(html: first, url: start), ComicLink.gallery(html: first, url: start))
        }.value
        if ComicLink.looksLikeComic(gallery, storyWords: StoryLink.wordCount(story.paragraphs)) {
            return await comic(start, first: gallery, context: context, progress: progress)
        }
        var firstStory: StoryLink.Page? = StoryLinkFetch.enough(story) ? story : nil
        if firstStory == nil, given != nil {
            switch await StoryLinkFetch.page(start) {
            case .page(let page): firstStory = page
            case .transient: return .interrupted
            case .empty: break
            }
        }
        guard let firstStory else { return .failed(StoryLinkFetch.Problem.noStory.localizedDescription) }
        return await self.story(start, first: firstStory, context: context, progress: progress)
    }

    // MARK: A story

    private static func story(_ start: URL, first: StoryLink.Page, context: ModelContext,
                              progress: @escaping (String) -> Void) async -> Outcome {
        var pages = [first]
        var walk = StoryLink.Walk(story: start, first: first)
        pageLoop: while let next = walk.nextPage() {
            if Task.isCancelled { return .interrupted }
            progress(pageLine(walk.pages, of: walk.knownTotal))
            try? await Task.sleep(for: .milliseconds(400))
            switch await StoryLinkFetch.page(next) {
            case .page(let page):
                pages.append(page)
                walk.take(page)
            case .transient:
                return .interrupted
            case .empty:
                // The story's last page (a page number past the end, or a page with no story text).
                break pageLoop
            }
        }
        if Task.isCancelled { return .interrupted }
        progress("Saving…")
        let book: LibraryImport.Book
        do {
            book = try await Task.detached(priority: .userInitiated) { try StoryLink.book(pages: pages, url: start) }.value
        } catch {
            return .failed(StoryLinkFetch.Problem.noStory.localizedDescription)
        }
        guard await waitForUnlock() else { return .interrupted }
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
        pageLoop: while let next = walk.nextPage(limit: ComicLink.maxGalleryPages) {
            if Task.isCancelled { return .interrupted }
            progress(pageLine(walk.pages, of: walk.knownTotal))
            try? await Task.sleep(for: .milliseconds(400))
            let html: String
            switch await StoryLinkFetch.fetch(next) {
            case .html(let text): html = text
            case .transient: return .interrupted
            case .gone: break pageLoop
            }
            let gallery = await Task.detached(priority: .userInitiated) { ComicLink.gallery(html: html, url: next) }.value
            if ComicLink.refuses(title: gallery.title, tags: gallery.tags) { return .failed(refusedMessage) }
            if gallery.images.isEmpty { break }
            pictures.append(gallery.images)
            walk.take(numbered: gallery.numberedPages, next: gallery.next)
        }
        let urls = ComicLink.join(pictures)
        let (names, interrupted) = await ComicLinkFetch.downloadAll(urls, referer: start) { done, total in
            progress("Saving page \(done) of \(total)…")
        }
        if interrupted || Task.isCancelled {
            ComicLinkFetch.remove(names)
            return .interrupted
        }
        guard names.count >= ComicLink.minImages else {
            ComicLinkFetch.remove(names)
            return .failed("Hope couldn't download that comic's pages. Try sharing it from Safari on the page that shows the full pictures.")
        }
        guard await waitForUnlock() else {
            ComicLinkFetch.remove(names)
            return .interrupted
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
            return .interrupted
        }
        return .comic(comic)
    }

    /// The on-device store can't be written while the phone is locked: wait for the unlock (the background time
    /// may run out first; then the job runs again when he's back). False when stopped while waiting.
    private static func waitForUnlock() async -> Bool {
        while !UIApplication.shared.isProtectedDataAvailable {
            if Task.isCancelled { return false }
            try? await Task.sleep(for: .seconds(2))
        }
        return !Task.isCancelled
    }

    private static func pageLine(_ page: Int, of total: Int?) -> String {
        if let total { return "Page \(page) of \(total)…" }
        return "Page \(page)…"
    }
}
