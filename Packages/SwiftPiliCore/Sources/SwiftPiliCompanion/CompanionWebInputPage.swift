import Foundation

public enum CompanionWebInputPage {
	private struct ClientBootstrap: Codable {
		let token: String
		let kind: String
		let title: String
		let subtitle: String
	}

	public static func render(
		token: String,
		context: CompanionRemoteInputContext?
	) -> String {
		let kind = context?.kind ?? .commentReply
		let isDanmaku = kind == .danmaku
		let titleText = (context?.title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
			$0.isEmpty ? nil : $0
		} ?? (isDanmaku ? "Send Danmaku / 发送弹幕" : "Write Comment / 发送评论")
		let subtitleText = makeSubtitle(context: context, isDanmaku: isDanmaku)

		let bootstrap = ClientBootstrap(
			token: token,
			kind: kind.rawValue,
			title: titleText,
			subtitle: subtitleText
		)
		let bootstrapJSON = encodeSafeJSONForScript(bootstrap)
		let escapedTitle = escapeHTML(titleText)
		let escapedSubtitle = escapeHTML(subtitleText)
		let pageHeading = isDanmaku ? "Danmaku Input / 弹幕输入" : "Comment Input / 评论输入"
		let placeholder = isDanmaku
			? "Type danmaku to send to Apple TV... / 输入弹幕内容..."
			: "Type your comment or reply... / 输入评论或回复..."
		let submitLabel = isDanmaku ? "Send Danmaku / 发送弹幕" : "Post Comment / 发送评论"

		return """
		<!DOCTYPE html>
		<html lang="en">
		<head>
		<meta charset="utf-8">
		<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
		<title>SwiftPiliTV Remote Input</title>
		<style>
		:root {
			color-scheme: light dark;
			--bg: #f5f5f7;
			--card: #ffffff;
			--text: #111114;
			--muted: #666670;
			--border: rgba(0, 0, 0, 0.12);
			--accent: #fb7299;
			--accent-ink: #ffffff;
			--ok: #1b873f;
			--err: #c9342c;
		}
		@media (prefers-color-scheme: dark) {
			:root {
				--bg: #0f0f12;
				--card: #1a1a20;
				--text: #f4f4f6;
				--muted: #a0a0ab;
				--border: rgba(255, 255, 255, 0.14);
				--ok: #46c06f;
				--err: #ff6961;
			}
		}
		* { box-sizing: border-box; }
		body {
			margin: 0;
			padding: max(16px, env(safe-area-inset-top)) 16px max(24px, env(safe-area-inset-bottom));
			background: var(--bg);
			color: var(--text);
			font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
			line-height: 1.45;
		}
		.wrap {
			max-width: 560px;
			margin: 0 auto;
		}
		.card {
			background: var(--card);
			border: 1px solid var(--border);
			border-radius: 16px;
			padding: 18px;
		}
		.eyebrow {
			font-size: 12px;
			font-weight: 600;
			letter-spacing: 0.03em;
			color: var(--accent);
			margin: 0 0 6px;
		}
		h1 {
			font-size: 20px;
			line-height: 1.3;
			margin: 0 0 6px;
			word-break: break-word;
		}
		.sub {
			font-size: 13px;
			color: var(--muted);
			margin: 0 0 16px;
		}
		textarea {
			width: 100%;
			min-height: 132px;
			padding: 12px;
			border-radius: 12px;
			border: 1px solid var(--border);
			background: transparent;
			color: var(--text);
			font: inherit;
			font-size: 16px;
			resize: vertical;
			outline: none;
		}
		textarea:focus {
			border-color: var(--accent);
		}
		.options {
			margin-top: 14px;
			display: grid;
			gap: 12px;
		}
		.row-label {
			display: block;
			font-size: 13px;
			font-weight: 600;
			color: var(--muted);
			margin-bottom: 6px;
		}
		.swatches {
			display: flex;
			flex-wrap: wrap;
			gap: 8px;
			align-items: center;
		}
		.swatch {
			width: 30px;
			height: 30px;
			border-radius: 999px;
			border: 2px solid var(--border);
			padding: 0;
			cursor: pointer;
		}
		.swatch[aria-pressed="true"] {
			border-color: var(--accent);
			transform: scale(1.1);
		}
		.modes {
			display: flex;
			gap: 8px;
			flex-wrap: wrap;
		}
		.mode-btn {
			padding: 8px 12px;
			border-radius: 10px;
			border: 1px solid var(--border);
			background: transparent;
			color: var(--text);
			font: inherit;
			font-size: 14px;
			cursor: pointer;
		}
		.mode-btn[aria-pressed="true"] {
			background: var(--accent);
			border-color: var(--accent);
			color: var(--accent-ink);
			font-weight: 600;
		}
		.actions {
			margin-top: 16px;
			display: flex;
			gap: 10px;
			align-items: center;
		}
		.submit {
			flex: 1;
			min-height: 48px;
			border: 0;
			border-radius: 12px;
			background: var(--accent);
			color: var(--accent-ink);
			font: inherit;
			font-size: 16px;
			font-weight: 600;
			cursor: pointer;
		}
		.submit:disabled {
			opacity: 0.55;
			cursor: default;
		}
		.status {
			margin-top: 12px;
			font-size: 14px;
			min-height: 20px;
		}
		.status.ok { color: var(--ok); }
		.status.err { color: var(--err); }
		.hidden { display: none; }
		</style>
		</head>
		<body>
		<main class="wrap">
			<section class="card">
				<p class="eyebrow">SwiftPiliTV / \(escapeHTML(pageHeading))</p>
				<h1>\(escapedTitle)</h1>
				<p class="sub">\(escapedSubtitle)</p>
				<form id="input-form">
					<textarea id="text-input" maxlength="1000" placeholder="\(escapeHTML(placeholder))" required></textarea>
					<div id="danmaku-options" class="options\(isDanmaku ? "" : " hidden")">
						<div>
							<span class="row-label">Color / 颜色</span>
							<div class="swatches" id="color-swatches">
								<button type="button" class="swatch" data-color="16777215" style="background:#ffffff" aria-label="White" aria-pressed="true"></button>
								<button type="button" class="swatch" data-color="16711680" style="background:#ff0000" aria-label="Red" aria-pressed="false"></button>
								<button type="button" class="swatch" data-color="16776960" style="background:#ffff00" aria-label="Yellow" aria-pressed="false"></button>
								<button type="button" class="swatch" data-color="65280" style="background:#00ff00" aria-label="Green" aria-pressed="false"></button>
								<button type="button" class="swatch" data-color="65535" style="background:#00ffff" aria-label="Cyan" aria-pressed="false"></button>
								<button type="button" class="swatch" data-color="16480921" style="background:#fb7299" aria-label="Pink" aria-pressed="false"></button>
							</div>
						</div>
						<div>
							<span class="row-label">Position / 位置</span>
							<div class="modes" id="mode-buttons">
								<button type="button" class="mode-btn" data-mode="1" aria-pressed="true">Scroll / 滚动</button>
								<button type="button" class="mode-btn" data-mode="5" aria-pressed="false">Top / 顶部</button>
								<button type="button" class="mode-btn" data-mode="4" aria-pressed="false">Bottom / 底部</button>
							</div>
						</div>
					</div>
					<div class="actions">
						<button id="submit-btn" class="submit" type="submit">\(escapeHTML(submitLabel))</button>
					</div>
					<div id="status" class="status" role="status" aria-live="polite"></div>
				</form>
			</section>
		</main>
		<script id="companion-config" type="application/json">\(bootstrapJSON)</script>
		<script>
		(function () {
			var configEl = document.getElementById("companion-config");
			var config = JSON.parse(configEl.textContent || "{}");
			var form = document.getElementById("input-form");
			var input = document.getElementById("text-input");
			var submitBtn = document.getElementById("submit-btn");
			var statusEl = document.getElementById("status");
			var selectedColor = 16777215;
			var selectedMode = 1;

			var swatches = document.querySelectorAll("#color-swatches .swatch");
			for (var i = 0; i < swatches.length; i++) {
				swatches[i].addEventListener("click", function () {
					selectedColor = parseInt(this.getAttribute("data-color"), 10) || 16777215;
					for (var j = 0; j < swatches.length; j++) {
						swatches[j].setAttribute("aria-pressed", swatches[j] === this ? "true" : "false");
					}
				});
			}

			var modeBtns = document.querySelectorAll("#mode-buttons .mode-btn");
			for (var k = 0; k < modeBtns.length; k++) {
				modeBtns[k].addEventListener("click", function () {
					selectedMode = parseInt(this.getAttribute("data-mode"), 10) || 1;
					for (var m = 0; m < modeBtns.length; m++) {
						modeBtns[m].setAttribute("aria-pressed", modeBtns[m] === this ? "true" : "false");
					}
				});
			}

			function setStatus(message, kind) {
				statusEl.textContent = message;
				statusEl.className = "status " + (kind || "");
			}

			form.addEventListener("submit", function (event) {
				event.preventDefault();
				var text = input.value.trim();
				if (!text) {
					setStatus("Please enter text before sending. / 请先输入内容。", "err");
					input.focus();
					return;
				}
				submitBtn.disabled = true;
				setStatus("Sending... / 发送中...", "");
				var payload = {
					kind: config.kind || "comment_reply",
					text: text
				};
				if (config.kind === "danmaku") {
					payload.danmakuColor = selectedColor;
					payload.danmakuMode = selectedMode;
				}
				fetch("/api/v1/input", {
					method: "POST",
					headers: {
						"Content-Type": "application/json",
						"Authorization": "Bearer " + (config.token || "")
					},
					body: JSON.stringify(payload)
				}).then(function (resp) {
					return resp.json().catch(function () { return {}; }).then(function (data) {
						if (!resp.ok || data.ok === false) {
							throw new Error(data.message || ("HTTP " + resp.status));
						}
						input.value = "";
						setStatus("Sent to Apple TV. / 已发送到 Apple TV。", "ok");
					});
				}).catch(function (err) {
					setStatus("Failed: " + (err && err.message ? err.message : "Network error"), "err");
				}).finally(function () {
					submitBtn.disabled = false;
				});
			});
		})();
		</script>
		</body>
		</html>
		"""
	}

	private static func makeSubtitle(context: CompanionRemoteInputContext?, isDanmaku: Bool) -> String {
		var parts: [String] = []
		if let targetID = context?.targetID, !targetID.isEmpty {
			parts.append("Target: \(targetID)")
		}
		if let seconds = context?.mediaTimeSeconds, seconds >= 0 {
			let total = Int(seconds.rounded(.down))
			let minutes = total / 60
			let secs = total % 60
			parts.append(String(format: "At %02d:%02d", minutes, secs))
		}
		if parts.isEmpty {
			return isDanmaku
				? "Submits to your Apple TV session over local Wi-Fi."
				: "Posts through your Apple TV session over local Wi-Fi."
		}
		return parts.joined(separator: " / ")
	}

	private static func escapeHTML(_ text: String) -> String {
		text
			.replacingOccurrences(of: "&", with: "&amp;")
			.replacingOccurrences(of: "<", with: "&lt;")
			.replacingOccurrences(of: ">", with: "&gt;")
			.replacingOccurrences(of: "\"", with: "&quot;")
			.replacingOccurrences(of: "'", with: "&#39;")
	}

	private static func encodeSafeJSONForScript<T: Encodable>(_ value: T) -> String {
		guard let data = try? CompanionJSONCoding.encoder.encode(value),
			  let raw = String(data: data, encoding: .utf8) else {
			return "{}"
		}
		// Prevent "</script>" breakout inside inline <script> JSON payload.
		return raw
			.replacingOccurrences(of: "<", with: "\\u003c")
			.replacingOccurrences(of: ">", with: "\\u003e")
			.replacingOccurrences(of: "&", with: "\\u0026")
	}
}
