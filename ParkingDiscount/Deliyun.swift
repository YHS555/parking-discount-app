import Foundation

struct LinkInfo { let origin: String; let punitId: String; let iden: String }
struct CarInfo { var unitName = ""; var addr = ""; var saleName = ""; var inTime = ""; var parkTime = 0; var chargeMoney = 0.0 }

enum DlyError: LocalizedError {
    case msg(String)
    var errorDescription: String? { if case .msg(let m) = self { return m }; return nil }
}

enum Deliyun {
    static func parseLink(_ s: String) throws -> LinkInfo {
        guard let u = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)),
              u.scheme == "https", let host = u.host,
              host == "deliyun.cn" || host.hasSuffix(".deliyun.cn") else {
            throw DlyError.msg("只支持得云（deliyun.cn）的 https 打折链接")
        }
        let q = Dictionary(uniqueKeysWithValues: (URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let punitId = q["punitId"] ?? q["i"] ?? ""
        let iden = q["iden"] ?? ""
        guard !punitId.isEmpty, punitId.allSatisfy(\.isNumber), !iden.isEmpty else {
            throw DlyError.msg("链接里缺 punitId 或 iden")
        }
        return LinkInfo(origin: "https://\(host)", punitId: punitId, iden: iden)
    }

    static func normalizePlate(_ s: String) -> String {
        s.filter { !$0.isWhitespace }.uppercased()
    }

    private static func post(_ link: LinkInfo, _ path: String, json: [String: Any]?, form: [String: String]?) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: link.origin + "/apis" + path)!)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 MicroMessenger/8.0.0", forHTTPHeaderField: "User-Agent")
        if let json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
        } else if let form {
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0.value)" }.joined(separator: "&").data(using: .utf8)
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw DlyError.msg("服务器错误")
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ecode = (obj["ecode"] as? NSNumber)?.intValue else {
            throw DlyError.msg("响应异常")
        }
        guard ecode == 0 else { throw DlyError.msg(obj["msg"] as? String ?? "请求失败") }
        return obj["data"] as? [String: Any] ?? [:]
    }

    static func unit(_ l: LinkInfo) async throws -> (String, String) {
        let d = try await post(l, "/pay/card/findUnitName", json: nil, form: ["punitId": l.punitId])
        return (d["unitName"] as? String ?? "", d["addr"] as? String ?? "")
    }

    static func saleInfo(_ l: LinkInfo) async throws -> (name: String, type: Double?, value: Double?) {
        let d = try await post(l, "/shop/wx/findSaleInfo", json: ["punitId": l.punitId, "iden": l.iden], form: nil)
        return (d["name"] as? String ?? "",
                (d["saleType"] as? NSNumber)?.doubleValue,
                (d["saleValue"] as? NSNumber)?.doubleValue)
    }

    static func car(_ l: LinkInfo, plate: String) async throws -> CarInfo {
        let d = try await post(l, "/shop/wx/findParkingCarInfo",
                               json: ["punitId": l.punitId, "plateNum": normalizePlate(plate)], form: nil)
        if (d["code"] as? NSNumber)?.intValue == 1 || d["chargeMoney"] == nil || d["chargeMoney"] is NSNull {
            throw DlyError.msg("没查到在场车辆")
        }
        var c = CarInfo()
        c.inTime = d["inTime"] as? String ?? ""
        c.parkTime = (d["parkTime"] as? NSNumber)?.intValue ?? 0
        c.chargeMoney = (d["chargeMoney"] as? NSNumber)?.doubleValue ?? 0
        return c
    }

    static func query(link: LinkInfo, plate: String) async throws -> CarInfo {
        async let u = unit(link)
        async let s = saleInfo(link)
        async let c = car(link, plate: plate)
        var info = try await c
        let (name, addr) = try await u
        info.unitName = name; info.addr = addr
        info.saleName = try await s.name
        return info
    }

    /// 打折一轮：现取规则 → sale → 重查金额。绝不调用支付接口。
    static func saleOnce(link: LinkInfo, plate: String) async throws -> CarInfo {
        let s = try await saleInfo(link)
        var body: [String: Any] = ["punitId": link.punitId, "iden": link.iden,
                                   "plateNum": normalizePlate(plate)]
        body["saleType"] = s.type.map { NSNumber(value: $0) } ?? NSNull()
        body["saleValue"] = s.value.map { NSNumber(value: $0) } ?? NSNull()
        _ = try await post(link, "/shop/wx/sale", json: body, form: nil)
        return try await car(link, plate: plate)
    }
}
