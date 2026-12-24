import Foundation

nonisolated struct PaceNewsReader: Sendable {
    struct Reference: Sendable {
        let id: Int
        let thread: String?
        var expiry = ContinuousClock.now.advanced(by: .seconds(120))
    }

    enum Request: Equatable, Sendable {
        case story(Int)
        case comments(Int)

        var destination: String {
            switch self {
            case .story: return "https://news.ycombinator.com/"
            case .comments(let id): return "https://news.ycombinator.com/item?id=\(id)"
            }
        }
    }

    struct Reading: Sendable {
        let text: String
        let id: Int
    }

    static func requestsComments(_ command: String) -> Bool {
        let words = command.replacingOccurrences(of: ",", with: " ").split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return words.wholeMatch(
            of:
                #/(?:(?:click on it|open it|click it|open the discussion) and )?read (?:me )?(?:the |its )?comments(?: also| too| as well)?/#
        ) != nil
    }

    static func parse(_ command: String, previous: Reference?, thread: String?) -> Request? {
        let words = command.replacingOccurrences(of: ",", with: " ").split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        if requestsComments(words) {
            guard let previous, previous.thread == thread, previous.expiry > .now else { return nil }
            return .comments(previous.id)
        }
        guard
            let match = words.wholeMatch(
                of:
                    #/(?:please )?(?:open|go to|show me) (?:hacker news|hackernews|hn) (?:and |then |and then )?read (?:me )?(?:the )?([a-z0-9]+) (news(?: item)?|story|post|article|headline|item)(?: aloud| out loud| to me)?/#
            )
        else { return nil }
        let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"]
        let ordinal = String(match.1)
        let rank =
            ordinals.firstIndex(of: ordinal).map { $0 + 1 } ?? Int(ordinal)
            ?? (1...30).first { number in
                let suffix = [11, 12, 13].contains(number) ? "th" : [1: "st", 2: "nd", 3: "rd"][number % 10] ?? "th"
                return ordinal == String(number) + suffix
            }
        guard let rank, (1...30).contains(rank) else { return nil }
        return .story(rank)
    }

    var fetch: @Sendable (URL) async throws -> Data = { try await Self.download($0) }

    func read(_ request: Request) async throws -> Reading {
        try Task.checkCancellation()
        switch request {
        case .story(let rank):
            let data = try await fetch(URL(string: request.destination)!)
            try Task.checkCancellation()
            let document = try Self.document(data)
            let rows = try document.nodes(forXPath: "//tr[@id and td/span[@class='rank' and text()='\(rank).']]")
            guard rows.count == 1, let row = rows.first as? XMLElement,
                let id = Int(row.attribute(forName: "id")?.stringValue ?? ""), id > 0,
                let link = try row.nodes(forXPath: ".//span[@class='titleline']/a[1]").first as? XMLElement,
                let title = Self.excerpt(link.stringValue), !title.isEmpty
            else { throw URLError(.cannotParseResponse) }
            return Reading(text: title, id: id)
        case .comments(let id):
            return try await readComments(id)
        }
    }

    private struct Item: Decodable, Sendable {
        let id: Int
        let type: String
        let kids: [Int]?
        let parent: Int?
        let text: String?
        let deleted: Bool?
        let dead: Bool?
    }

    private func item(_ id: Int) async throws -> Item {
        try Task.checkCancellation()
        guard id > 0, let url = URL(string: "https://hacker-news.firebaseio.com/v0/item/\(id).json") else {
            throw URLError(.badURL)
        }
        let data = try await fetch(url)
        let item = try JSONDecoder().decode(Item.self, from: data)
        guard item.id == id, item.deleted != true, item.dead != true else {
            throw URLError(.cannotParseResponse)
        }
        return item
    }

    private func readComments(_ id: Int) async throws -> Reading {
        let story = try await item(id)
        guard story.type == "story" else { throw URLError(.cannotParseResponse) }
        guard let ids = story.kids, !ids.isEmpty else {
            return Reading(text: "There are no comments on that story yet.", id: id)
        }
        // Keep the API's ranking even when the second reply arrives first.
        let comments = await withTaskGroup(of: (Int, String?).self) { group in
            for (rank, child) in ids.prefix(2).enumerated() {
                group.addTask {
                    guard let comment = try? await item(child), comment.type == "comment", comment.parent == id,
                        let text = comment.text
                    else { return (rank, nil) }
                    let html = "<html><head></head><body>" + text + "</body></html>"
                    guard let document = try? Self.document(Data(html.utf8)) else { return (rank, nil) }
                    return (rank, Self.excerpt(document.rootElement()?.stringValue))
                }
            }
            var results = [String?](repeating: nil, count: 2)
            for await (rank, text) in group { results[rank] = text }
            return results.compactMap { $0 }
        }
        try Task.checkCancellation()
        guard !comments.isEmpty else { throw URLError(.cannotParseResponse) }
        let text = comments.enumerated().map { "Comment \($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        return Reading(text: text, id: id)
    }

    private static func excerpt(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let text = raw.replacing(#/https?:\/\/\S+/#, with: "")
            .replacing(#/[<>{}\[\]\x00-\x1F]/#, with: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty, text != "deleted", text != "dead" else { return nil }
        if text.count <= 300 { return text }
        let prefix = text.prefix(300)
        return String(prefix.prefix(upTo: prefix.lastIndex(of: " ") ?? prefix.endIndex)) + "…"
    }

    private static func document(_ data: Data) throws -> XMLDocument {
        guard let html = String(data: data, encoding: .utf8), !html.localizedCaseInsensitiveContains("<!ENTITY") else {
            throw URLError(.cannotParseResponse)
        }
        let utf8 = "<head><meta http-equiv=\"Content-Type\" content=\"text/html; charset=utf-8\">"
        return try XMLDocument(
            xmlString: html.replacingOccurrences(of: "<head>", with: utf8),
            options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 3
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private static func download(_ url: URL) async throws -> Data {
        let (bytes, response) = try await session.bytes(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var data = Data()
        defer { bytes.task.cancel() }
        for try await byte in bytes {
            guard data.count < 512_000 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }
}
