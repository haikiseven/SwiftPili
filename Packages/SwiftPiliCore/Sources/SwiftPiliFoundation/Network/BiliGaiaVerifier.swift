import Foundation

public enum BiliGaiaVoucherDetector {
	private static let marker = Data("\"v_voucher\"".utf8)

	public static func extractVoucher(from data: Data) -> String? {
		guard data.range(of: marker) != nil else { return nil }
		guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
			return nil
		}
		if let top = object["v_voucher"] as? String {
			let trimmed = top.trimmingCharacters(in: .whitespacesAndNewlines)
			if !trimmed.isEmpty { return trimmed }
		}
		if let payload = object["data"] as? [String: Any],
		   let nested = payload["v_voucher"] as? String {
			let trimmed = nested.trimmingCharacters(in: .whitespacesAndNewlines)
			if !trimmed.isEmpty { return trimmed }
		}
		return nil
	}
}

@MainActor
public final class BiliGaiaVerifier {
	public typealias CaptchaPresenter = @MainActor @Sendable (_ gt: String, _ challenge: String, _ token: String) async -> CaptchaValidation?

	public static let shared = BiliGaiaVerifier()

	public var captchaPresenter: CaptchaPresenter?

	private struct RegisterEnvelope: Decodable {
		let code: Int
		let message: String?
		let data: RegisterData?

		struct RegisterData: Decodable {
			struct Geetest: Decodable {
				let gt: String
				let challenge: String
			}

			let token: String?
			let geetest: Geetest?
		}
	}

	private struct ValidateEnvelope: Decodable {
		let code: Int
		let message: String?
		let data: ValidateData?

		struct ValidateData: Decodable {
			let isValid: Int?
			let griskID: String?

			enum CodingKeys: String, CodingKey {
				case isValid = "is_valid"
				case griskID = "grisk_id"
			}
		}
	}

	private static let cancelCooldown: TimeInterval = 60
	private var activeTask: Task<String?, Never>?
	private var lastCancelledAt: Date?

	public init(captchaPresenter: CaptchaPresenter? = nil) {
		self.captchaPresenter = captchaPresenter
	}

	public func verify(vVoucher: String) async -> String? {
		if let existing = activeTask {
			return await existing.value
		}
		if let lastCancelledAt, Date().timeIntervalSince(lastCancelledAt) < Self.cancelCooldown {
			return nil
		}
		let task = Task<String?, Never> { @MainActor [weak self] in
			guard let self else { return nil }
			return await self.performVerification(vVoucher: vVoucher)
		}
		activeTask = task
		let result = await task.value
		activeTask = nil
		return result
	}

	private func performVerification(vVoucher: String) async -> String? {
		guard let captchaPresenter else {
			PlayerLog.log("[Gaia] Skipping v_voucher verification — no captchaPresenter configured")
			return nil
		}

		guard let registration = await registerVoucher(vVoucher),
			  let token = registration.token, !token.isEmpty,
			  let geetest = registration.geetest,
			  !geetest.gt.isEmpty, !geetest.challenge.isEmpty else {
			PlayerLog.log("[Gaia] register failed for v_voucher")
			return nil
		}

		guard let validation = await captchaPresenter(
			geetest.gt,
			geetest.challenge,
			token
		) else {
			lastCancelledAt = Date()
			PlayerLog.log("[Gaia] User cancelled v_voucher verification")
			return nil
		}

		guard let griskID = await validateCaptcha(validation), !griskID.isEmpty else {
			PlayerLog.log("[Gaia] validate rejected captcha solution")
			return nil
		}

		BuvidManager.setCookie(name: "x-bili-gaia-vtoken", value: griskID)
		await BiliRiskControlCircuitBreaker.shared.recordSuccess()
		PlayerLog.log("[Gaia] v_voucher verified and x-bili-gaia-vtoken stored")
		return griskID
	}

	private func registerVoucher(_ vVoucher: String) async -> RegisterEnvelope.RegisterData? {
		var params: [String: String] = ["v_voucher": vVoucher]
		if let csrf = AuthManager.shared.biliJct, !csrf.isEmpty {
			params["csrf"] = csrf
		}
		do {
			let data = try await BiliAPIClient.shared.requestRaw(
				BiliEndpoint(
					path: "/x/gaia-vgate/v1/register",
					method: .post,
					params: params,
					signType: .none
				)
			)
			let envelope = try JSONDecoder().decode(RegisterEnvelope.self, from: data)
			guard envelope.code == 0 else { return nil }
			return envelope.data
		} catch {
			PlayerLog.log("[Gaia] register error: \(error)")
			return nil
		}
	}

	private func validateCaptcha(_ validation: CaptchaValidation) async -> String? {
		var params: [String: String] = [
			"token": validation.token,
			"challenge": validation.challenge,
			"validate": validation.validate,
			"seccode": validation.seccode,
			"chip": "1",
		]
		if let csrf = AuthManager.shared.biliJct, !csrf.isEmpty {
			params["csrf"] = csrf
		}
		do {
			let data = try await BiliAPIClient.shared.requestRaw(
				BiliEndpoint(
					path: "/x/gaia-vgate/v1/validate",
					method: .post,
					params: params,
					signType: .none
				)
			)
			let envelope = try JSONDecoder().decode(ValidateEnvelope.self, from: data)
			guard envelope.code == 0,
				  envelope.data?.isValid == 1,
				  let griskID = envelope.data?.griskID, !griskID.isEmpty else {
				return nil
			}
			return griskID
		} catch {
			PlayerLog.log("[Gaia] validate error: \(error)")
			return nil
		}
	}
}
