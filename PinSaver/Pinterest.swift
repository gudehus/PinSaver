//
//  Pinterest.swift
//  Client for the internal resource API of the Pinterest website.
//  This is not an official API: it may change or be blocked at any time,
//  and using it is not permitted by Pinterest's terms. See README.md, "Legal notice".
//
import Foundation

typealias JSON = [String: Any]

let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

struct PinterestError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func text(_ value: Any?) -> String {
    if let s = value as? String { return s }
    if let n = value as? NSNumber { return n.stringValue }
    return ""
}

/// The few web resources PinSaver needs. Requests are made one at a time and deliberately slowly.
final class PinterestAPI {
    let session: URLSession

    init(cookies: [HTTPCookie]) {
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["User-Agent": userAgent]
        for cookie in cookies { config.httpCookieStorage?.setCookie(cookie) }
        session = URLSession(configuration: config)
    }

    var cookies: [HTTPCookie] { session.configuration.httpCookieStorage?.cookies ?? [] }

    var loggedIn: Bool { cookies.contains { $0.name == "_auth" && $0.value == "1" } }

    private func call(_ resource: String, _ options: JSON) async throws -> JSON {
        let data = try JSONSerialization.data(withJSONObject: ["options": options])
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let query = String(decoding: data, as: UTF8.self).addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        guard let url = URL(string: "https://www.pinterest.com/resource/\(resource)Resource/get/?data=\(query)&source_url=") else {
            throw PinterestError(message: String(localized: "Invalid request"))
        }
        var request = URLRequest(url: url)
        request.setValue("application/json, text/javascript, */*, q=0.01", forHTTPHeaderField: "Accept")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue("a89153f", forHTTPHeaderField: "X-APP-VERSION")
        request.setValue("active", forHTTPHeaderField: "X-Pinterest-AppState")
        request.setValue("www/[username].js", forHTTPHeaderField: "X-Pinterest-PWS-Handler")

        try await Task.sleep(nanoseconds: 700_000_000)  // deliberately slow
        let (body, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: body)) as? JSON
        guard status < 400, let result = json else {
            if status == 401 || status == 403 { throw PinterestError(message: String(localized: "Access denied (\(status)). Please sign in again.")) }
            if status == 404 { throw PinterestError(message: String(localized: "Not found. Is the profile name correct?")) }
            if status == 429 { throw PinterestError(message: String(localized: "Pinterest is rate limiting (429). Try again later.")) }
            throw PinterestError(message: String(localized: "Pinterest error \(status)"))
        }
        return result
    }

    /// Fetches page after page using Pinterest's "bookmarks" cursor.
    private func pages(_ resource: String, _ options: JSON, _ handle: ([JSON]) async throws -> Void) async throws {
        var options = options
        var last = ""
        while true {
            try Task.checkCancellation()
            let json = try await call(resource, options)
            let response = json["resource_response"] as? JSON
            var items = response?["data"] as? [JSON]
            if items == nil { items = (response?["data"] as? JSON)?["results"] as? [JSON] }
            guard let list = items else { throw PinterestError(message: String(localized: "Unexpected response from Pinterest")) }
            try await handle(list)
            let bookmarks = ((json["resource"] as? JSON)?["options"] as? JSON)?["bookmarks"] as? [String]
            guard let next = bookmarks?.first, next != "-end-", !next.hasPrefix("Y2JOb25lO"), next != last else { return }
            last = next
            options["bookmarks"] = bookmarks
        }
    }

    private func all(_ resource: String, _ options: JSON) async throws -> [JSON] {
        var result: [JSON] = []
        try await pages(resource, options) { result += $0 }
        return result
    }

    func boards(user: String) async throws -> [JSON] {
        try await all("Boards", ["username": user, "sort": "last_pinned_to", "field_set_key": "profile_grid_item",
                                 "filter_stories": false, "page_size": 25, "include_archived": true])
    }

    func sections(board: String) async throws -> [JSON] {
        try await all("BoardSections", ["board_id": board])
    }

    func boardPins(_ id: String, handle: ([JSON]) async throws -> Void) async throws {
        try await pages("BoardFeed", ["board_id": id, "field_set_key": "react_grid_pin", "prepend": false], handle)
    }

    func sectionPins(_ id: String, handle: ([JSON]) async throws -> Void) async throws {
        try await pages("BoardSectionPins", ["section_id": id], handle)
    }

    func userPins(_ user: String, handle: ([JSON]) async throws -> Void) async throws {
        try await pages("UserPins", ["username": user, "is_own_profile_pins": false, "field_set_key": "grid_item"], handle)
    }

    /// Avatar address and pin count as reported by Pinterest.
    func profile(_ user: String) async -> (avatar: String?, pins: Int?) {
        var avatar: String?
        var pins: Int?
        func read(_ data: JSON?) {
            for key in ["image_xlarge_url", "image_large_url", "image_medium_url", "image_small_url"] where avatar == nil {
                avatar = data?[key] as? String
            }
            if pins == nil { pins = data?["pin_count"] as? Int }
        }
        if let json = try? await call("User", ["username": user, "field_set_key": "profile"]) {
            read((json["resource_response"] as? JSON)?["data"] as? JSON)
        }
        if avatar == nil, let first = try? await call("Boards", ["username": user, "page_size": 1, "field_set_key": "profile_grid_item"]),
           let boards = (first["resource_response"] as? JSON)?["data"] as? [JSON] {
            // Fallback: the owner of the first board
            let owner = boards.first?["owner"] as? JSON
            avatar = owner?["image_medium_url"] as? String ?? owner?["image_small_url"] as? String
        }
        return (avatar, pins)
    }

    /// User name of the signed-in person, if Pinterest reveals it.
    func ownUsername() async -> String? {
        guard let json = try? await call("UserSettings", [:]) else { return nil }
        let data = (json["resource_response"] as? JSON)?["data"] as? JSON
        return data?["username"] as? String
    }
}

// MARK: - Images of a pin

/// One downloadable image. A pin can have several (carousels, story pins).
struct PinImage {
    let url: String
    let key: String    // entry in the "already downloaded" list
    let stem: String   // file name without extension

    init(pin: String, suffix: String, url: String) {
        self.url = url
        key = "pinterest" + pin + suffix
        stem = "pinterest_" + pin + (suffix.isEmpty ? "" : "_" + suffix)
    }
}

/// All images of a pin; videos, music and stickers are skipped.
func images(of pin: JSON) -> [PinImage] {
    let id = text(pin["id"])
    if id.isEmpty { return [] }
    let original = ((pin["images"] as? JSON)?["orig"] as? JSON)?["url"] as? String
    var cover: [PinImage] = []
    if let original = original { cover = [PinImage(pin: id, suffix: "", url: original)] }

    if let story = pin["story_pin_data"] as? JSON, let pages = story["pages"] as? [JSON] {
        var result: [PinImage] = []
        for page in pages {
            let blocks = page["blocks"] as? [JSON] ?? []
            let pageID = text(page["id"])
            for block in blocks {
                let type = text(block["type"])
                if type.contains("video") || type.contains("music") || type.contains("paragraph")
                    || type.contains("sticker") || block["video"] != nil { continue }
                if pages.count == 1, blocks.count == 1, let original = original {
                    result.append(PinImage(pin: id, suffix: pageID, url: original))
                    continue
                }
                var signature = text(block["image_signature"])
                if signature.isEmpty { signature = text(page["image_signature"]) }
                guard signature.count >= 6 else { continue }
                let chars = Array(signature)
                let fallback = "https://i.pinimg.com/originals/\(String(chars[0...1]))/\(String(chars[2...3]))/\(String(chars[4...5]))/\(signature).jpg"
                let originals = (((block["image"] as? JSON)?["images"] as? JSON)?["originals"] as? JSON)?["url"] as? String
                result.append(PinImage(pin: id, suffix: signature, url: originals ?? fallback))
            }
        }
        return result.isEmpty ? cover : result
    }

    if let carousel = pin["carousel_data"] as? JSON, let slots = carousel["carousel_slots"] as? [JSON] {
        var result: [PinImage] = []
        for slot in slots {
            guard let entry = (slot["images"] as? JSON)?.first,
                  let url = (entry.value as? JSON)?["url"] as? String else { continue }
            result.append(PinImage(pin: id, suffix: text(slot["id"]),
                                   url: url.replacingOccurrences(of: "/" + entry.key + "/", with: "/originals/")))
        }
        return result
    }

    return cover
}

/// Alternative addresses in case the original is refused (403).
func candidates(_ address: String) -> [URL] {
    var list = [address]
    let stem = address.lastIndex(of: ".").map { String(address[..<$0]) } ?? address
    for ext in ["jpg", "png", "webp", "gif"] { list.append(stem + "." + ext) }
    list.append(stem.replacingOccurrences(of: "/originals/", with: "/736x/") + ".jpg")
    var seen: Set<String> = []
    return list.filter { seen.insert($0).inserted }.compactMap { URL(string: $0) }
}
