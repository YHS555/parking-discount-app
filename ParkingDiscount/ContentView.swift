import SwiftUI

struct ContentView: View {
    @State private var plateChars: [String] = Array(repeating: "", count: 8)
    @State private var activeBox = 0
    @State private var manual = false
    @State private var manualPlate = ""
    @State private var linkText = ""
    @State private var maxRounds = 20
    @State private var showPrivate = false
    @State private var running = false
    @State private var stopRequested = false
    @State private var amount: Double? = nil
    @State private var initialAmount: Double? = nil
    @State private var unitName = ""
    @State private var inTime = ""
    @State private var logs: [String] = []

    private let provinces = Array("京沪粤津冀晋蒙辽吉黑苏浙皖闽赣鲁豫鄂湘桂琼川贵云渝藏陕甘青宁新").map(String.init)
    private let alnum = Array("0123456789ABCDEFGHJKLMNPQRSTUVWXYZ").map(String.init)

    private var plate: String {
        manual ? Deliyun.normalizePlate(manualPlate) : plateChars.joined()
    }
    private func maskedPlate(_ p: String) -> String {
        if showPrivate || p.count <= 2 { return p }
        return String(repeating: "*", count: p.count - 2) + p.suffix(2)
    }
    private var maskedUnit: String {
        showPrivate ? unitName : String(repeating: "*", count: max(unitName.count, 0))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("当前应付").foregroundStyle(.secondary)
                Text(amount.map { String(format: "¥%.2f", $0) } ?? "¥—")
                    .font(.system(size: 48, weight: .bold))
                if let i = initialAmount, let a = amount, i > a {
                    Text(String(format: "已减 ¥%.2f", i - a)).foregroundStyle(.green)
                }
                if !unitName.isEmpty { Text("停车场：\(maskedUnit)") }
                if !inTime.isEmpty { Text("入场时间：\(inTime)") }

                HStack {
                    Text("请输入车牌号码").font(.headline)
                    Spacer()
                    Button(showPrivate ? "隐藏" : "显示") { showPrivate.toggle() }
                }
                if manual {
                    TextField("车牌号码", text: $manualPlate)
                        .textFieldStyle(.roundedBorder)
                        .autocapitalization(.allCharacters)
                    Button("返回>>") { manual = false }
                } else {
                    HStack(spacing: 6) {
                        ForEach(0..<8, id: \.self) { i in
                            Button {
                                activeBox = i
                            } label: {
                                Text(plateChars[i].isEmpty ? (i == 7 ? "+\n新能源" : "") : (showPrivate || i >= plate.count - 2 ? plateChars[i] : "*"))
                                    .font(.system(size: i == 7 && plateChars[i].isEmpty ? 11 : 20))
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                    .background(Color(.secondarySystemBackground))
                                    .overlay(RoundedRectangle(cornerRadius: 6)
                                        .stroke(activeBox == i ? Color.green : Color.gray.opacity(0.4), lineWidth: activeBox == i ? 2 : 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    keyboard
                    Button("手动输入>>") { manual = true; manualPlate = plate }
                }

                Text("打折链接").font(.headline)
                TextField("粘贴停车场打折二维码链接", text: $linkText)
                    .textFieldStyle(.roundedBorder)
                    .autocapitalization(.none).disableAutocorrection(true)
                Text("扫停车场的打折二维码，把打开的链接复制粘贴到这里。")
                    .font(.footnote).foregroundStyle(.secondary)

                HStack {
                    Text("最多打")
                    Picker("", selection: $maxRounds) {
                        Text("10 次").tag(10); Text("20 次").tag(20); Text("30 次").tag(30)
                    }.pickerStyle(.menu)
                }

                HStack {
                    Button(running ? "停止" : "开始自动打折") {
                        if running { stopRequested = true } else { Task { await runLoop() } }
                    }
                    .buttonStyle(.borderedProminent).tint(.orange)
                    Button("只查询") { Task { await queryOnly() } }
                        .buttonStyle(.bordered).disabled(running)
                }
                Text("只打折，绝不支付。打折后在出口或原页面付款。")
                    .font(.footnote).foregroundStyle(.secondary)

                ForEach(Array(logs.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.footnote.monospaced())
                }
            }
            .padding()
        }
        .navigationTitle("停车打折")
    }

    private var keyboard: some View {
        let keys = activeBox == 0 ? provinces : alnum
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 8), spacing: 6) {
            ForEach(keys, id: \.self) { k in
                Button(k) {
                    plateChars[activeBox] = k
                    if activeBox < 7 { activeBox += 1 }
                }
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(6)
            }
            Button("删除") {
                if !plateChars[activeBox].isEmpty { plateChars[activeBox] = "" }
                else if activeBox > 0 { activeBox -= 1; plateChars[activeBox] = "" }
            }
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(Color(.secondarySystemBackground)).cornerRadius(6)
        }
    }

    private func log(_ s: String) { logs.append(s) }

    private func queryOnly() async {
        do {
            let link = try Deliyun.parseLink(linkText)
            let info = try await Deliyun.query(link: link, plate: plate)
            amount = info.chargeMoney; unitName = info.unitName; inTime = info.inTime
            log("查询 \(maskedPlate(plate))：应付 ¥\(String(format: "%.2f", info.chargeMoney))")
        } catch { log("查询失败：\(error.localizedDescription)") }
    }

    private func runLoop() async {
        running = true; stopRequested = false
        defer { running = false }
        do {
            let link = try Deliyun.parseLink(linkText)
            var info = try await Deliyun.query(link: link, plate: plate)
            amount = info.chargeMoney; initialAmount = info.chargeMoney
            unitName = info.unitName; inTime = info.inTime
            log("开始 \(maskedPlate(plate))：应付 ¥\(String(format: "%.2f", info.chargeMoney))")
            if info.chargeMoney <= 0 { log("金额为 0，无需打折"); return }
            var noDrop = 0
            for round in 1...maxRounds {
                if stopRequested { log("已手动停止"); return }
                info = try await Deliyun.saleOnce(link: link, plate: plate)
                let prev = amount ?? info.chargeMoney
                amount = info.chargeMoney; inTime = info.inTime
                if prev - info.chargeMoney > 0.001 {
                    noDrop = 0
                    log("第\(round)次：¥\(String(format: "%.2f", prev)) → ¥\(String(format: "%.2f", info.chargeMoney))")
                } else {
                    noDrop += 1
                    log("第\(round)次：金额未降（¥\(String(format: "%.2f", info.chargeMoney))）")
                }
                if info.chargeMoney <= 0 { log("已降到 0"); return }
                if noDrop >= 2 { log("连续 2 次不降，自动停"); return }
                try await Task.sleep(nanoseconds: 600_000_000)
            }
            log("达到上限 \(maxRounds) 次，停止")
        } catch { log("失败：\(error.localizedDescription)") }
    }
}
