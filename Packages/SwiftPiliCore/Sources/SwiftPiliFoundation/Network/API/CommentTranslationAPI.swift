import Foundation

/// Official comment translation (`bilibili.main.community.reply.v1.Reply/TranslateReply`).
public enum CommentTranslationAPI {
	public static let path = "bilibili.main.community.reply.v1.Reply/TranslateReply"

	/// Returns `rpid -> translated text`. Replies already in the target language are omitted.
	public static func translate(type: Int, oid: Int, rpids: [Int], locale: BiliGRPCLocale) async throws -> [Int: String] {
		guard !rpids.isEmpty else { return [:] }
		let response = try await BiliGRPCTransport.shared.call(
			path: path,
			message: encodeRequest(type: type, oid: oid, rpids: rpids),
			locale: locale
		)
		return try decodeResponse(response)
	}

	public static func encodeRequest(type: Int, oid: Int, rpids: [Int]) -> Data {
		var writer = ProtobufWriter()
		writer.varint(1, UInt64(max(0, type)))
		writer.varint(2, UInt64(max(0, oid)))
		writer.packedVarints(3, rpids.map { UInt64(max(0, $0)) })
		return writer.data
	}

	/// TranslateReplyResp { map<int64, ReplyInfo> translated_replies = 1; }
	/// ReplyInfo { Content translated_content = 17; } Content { string message = 1; }
	public static func decodeResponse(_ data: Data) throws -> [Int: String] {
		try data.withUnsafeBytes { raw throws -> [Int: String] in
			var result: [Int: String] = [:]
			var cursor = DanmakuWireCursor(raw)
			while !cursor.isAtEnd {
				let tag = try cursor.readTag()
				guard tag.field == 1, tag.wire == .lengthDelimited else {
					try cursor.skip(tag.wire)
					continue
				}
				var entry = DanmakuWireCursor(try cursor.readLengthDelimited())
				var rpid: Int?
				var text: String?
				while !entry.isAtEnd {
					let field = try entry.readTag()
					switch (field.field, field.wire) {
					case (1, .varint):
						rpid = Int(truncatingIfNeeded: try entry.readVarint())
					case (2, .lengthDelimited):
						text = try translatedMessage(in: entry.readLengthDelimited())
					default:
						try entry.skip(field.wire)
					}
				}
				if let rpid, let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
					result[rpid] = text
				}
			}
			return result
		}
	}

	private static func translatedMessage(in reply: UnsafeRawBufferPointer) throws -> String? {
		var cursor = DanmakuWireCursor(reply)
		var message: String?
		while !cursor.isAtEnd {
			let tag = try cursor.readTag()
			guard tag.field == 17, tag.wire == .lengthDelimited else {
				try cursor.skip(tag.wire)
				continue
			}
			var content = DanmakuWireCursor(try cursor.readLengthDelimited())
			while !content.isAtEnd {
				let field = try content.readTag()
				if field.field == 1, field.wire == .lengthDelimited {
					message = try content.readString()
				} else {
					try content.skip(field.wire)
				}
			}
		}
		return message
	}
}
