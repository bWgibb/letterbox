import Foundation

public struct GHeader: Codable, Sendable { public var name: String; public var value: String
    public init(name: String, value: String) { self.name = name; self.value = value } }
public struct GBody: Codable, Sendable { public var attachmentId: String?; public var size: Int?; public var data: String?
    public init(attachmentId: String? = nil, size: Int? = nil, data: String? = nil) { self.attachmentId = attachmentId; self.size = size; self.data = data } }
public struct GPart: Codable, Sendable {
    public var partId: String?; public var mimeType: String?; public var filename: String?
    public var headers: [GHeader]?; public var body: GBody?; public var parts: [GPart]?
    public init(partId: String? = nil, mimeType: String? = nil, filename: String? = nil, headers: [GHeader]? = nil, body: GBody? = nil, parts: [GPart]? = nil) {
        self.partId = partId; self.mimeType = mimeType; self.filename = filename; self.headers = headers; self.body = body; self.parts = parts }
    public func header(_ name: String) -> String? { headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value }
}
public struct GMessage: Codable, Sendable {
    public var id: String; public var threadId: String; public var labelIds: [String]?
    public var snippet: String?; public var historyId: String?; public var internalDate: String?; public var payload: GPart?
    public init(id: String, threadId: String, labelIds: [String]? = nil, snippet: String? = nil, historyId: String? = nil, internalDate: String? = nil, payload: GPart? = nil) {
        self.id = id; self.threadId = threadId; self.labelIds = labelIds; self.snippet = snippet; self.historyId = historyId; self.internalDate = internalDate; self.payload = payload }
}
public struct GMessageRef: Codable, Sendable { public var id: String; public var threadId: String?; public var labelIds: [String]?
    public init(id: String, threadId: String? = nil, labelIds: [String]? = nil) { self.id = id; self.threadId = threadId; self.labelIds = labelIds } }
public struct GMessageList: Codable, Sendable { public var messages: [GMessageRef]?; public var nextPageToken: String?
    public init(messages: [GMessageRef]?, nextPageToken: String? = nil) { self.messages = messages; self.nextPageToken = nextPageToken } }
public struct GProfile: Codable, Sendable { public var emailAddress: String; public var historyId: String; public var messagesTotal: Int?
    public init(emailAddress: String, historyId: String, messagesTotal: Int? = nil) { self.emailAddress = emailAddress; self.historyId = historyId; self.messagesTotal = messagesTotal } }
public struct GLabel: Codable, Sendable { public var id: String; public var name: String; public var type: String?
    public init(id: String, name: String, type: String? = nil) { self.id = id; self.name = name; self.type = type } }
public struct GLabelList: Codable, Sendable { public var labels: [GLabel]?
    public init(labels: [GLabel]?) { self.labels = labels } }
public struct GHistoryMessage: Codable, Sendable { public var message: GMessageRef; public var labelIds: [String]?
    public init(message: GMessageRef, labelIds: [String]? = nil) { self.message = message; self.labelIds = labelIds } }
public struct GHistory: Codable, Sendable {
    public var id: String?
    public var messagesAdded: [GHistoryMessage]?; public var messagesDeleted: [GHistoryMessage]?
    public var labelsAdded: [GHistoryMessage]?; public var labelsRemoved: [GHistoryMessage]?
    public init(id: String? = nil, messagesAdded: [GHistoryMessage]? = nil, messagesDeleted: [GHistoryMessage]? = nil, labelsAdded: [GHistoryMessage]? = nil, labelsRemoved: [GHistoryMessage]? = nil) {
        self.id = id; self.messagesAdded = messagesAdded; self.messagesDeleted = messagesDeleted; self.labelsAdded = labelsAdded; self.labelsRemoved = labelsRemoved }
}
public struct GHistoryList: Codable, Sendable { public var history: [GHistory]?; public var nextPageToken: String?; public var historyId: String?
    public init(history: [GHistory]?, nextPageToken: String? = nil, historyId: String? = nil) { self.history = history; self.nextPageToken = nextPageToken; self.historyId = historyId } }
public struct GBatchModify: Codable, Sendable { public var ids: [String]; public var addLabelIds: [String]; public var removeLabelIds: [String]
    public init(ids: [String], addLabelIds: [String], removeLabelIds: [String]) { self.ids = ids; self.addLabelIds = addLabelIds; self.removeLabelIds = removeLabelIds } }

extension Data {
    public init?(base64URL s: String) {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        self.init(base64Encoded: t)
    }
    public var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
