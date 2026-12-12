import SwiftUI

extension DemoScenario {
    var key: String {
        switch self {
        case .first: "first"
        case .events: "events"
        case .host: "host"
        case .inventory: "inventory"
        case .recovery: "recovery"
        case .pair: "pair"
        }
    }

    var symbol: String {
        switch self {
        case .first: "arrow.left.arrow.right"
        case .events: "bell.badge"
        case .host: "safari"
        case .inventory: "shippingbox"
        case .recovery: "arrow.clockwise.circle"
        case .pair: "rectangle.split.2x1"
        }
    }

    var summary: String {
        switch self {
        case .first: "两端各发一段文字，核对收到的回显。"
        case .events: "观察事件计数，取消长调用或等待超时。"
        case .host: "在商店页接入库存，解绑后继续使用宿主功能。"
        case .inventory: "入库后核对数量，试验异常响应与模块重装。"
        case .recovery: "切换到拒绝页，验证旧结果不会写入新页面。"
        case .pair: "给 A 发事件，单独重建 B，检查实例隔离。"
        }
    }

    var steps: [String] {
        switch self {
        case .first:
            [
                "原生注册 native.echo，网页注册 web.echo。等两端就绪后再调用。",
                "修改原生输入，点「原生调网页」。对照网页收到的文本和最近结果。",
                "在网页输入另一段文字，点「网页调原生」。请求和返回值应相同。",
            ]
        case .events:
            [
                "网页用 on 订阅 app.notice。点「订阅事件」，再从原生发一次事件。",
                "点「解除监听」后再次发事件。原生仍可投递，网页计数应保持不变。",
                "发起长调用后点「取消调用」，再发起一次并等待 10 秒。出现 cancelled 和 timedOut 后，回显仍应成功。",
            ]
        case .host:
            [
                "在创建 ShopWebView 前调用 prepare，设置自己的两个代理，再用 bind 绑定并转发导航事件。",
                "安装库存模块后读取 7 件，入库至 8 件。卸载后尝试读取，再重新安装并读取，库存仍为 8 件。",
                "点「业务链接」后检查宿主，再打开并关闭网页对话框。解绑后在同一页重复操作，每次只应处理一次。",
                "点「新文档」。脚本顺序仍是目录、收银，SDK 显示 undefined。返回目录重进即可重新绑定。",
            ]
        case .inventory:
            [
                "用 install 批量注册库存方法并保存句柄。网页先订阅 inventory.changed，再读取 A1 的 7 件库存。",
                "点「入库 +1」，网页应显示 8 件。点「错误库存样本」，校验失败后仍显示 8 件。",
                "卸载模块并读取，应收到 methodNotFound。点「重新安装」后手动读取，仍为 8 件。",
            ]
        case .recovery:
            [
                "在允许来源注册 native.held，点「挂起旧调用」，在最近结果中确认请求正在等待。",
                "进入「拒绝页」。宿主拒绝主文档来源（forbiddenOrigin），原生业务进入 0 次。网页未完成握手，调用未发送（notReady）。点「重载」回到允许页。",
                "回显一次，再释放旧结果。新页面应保持原值。用后退、前进验证恢复后仍能调用。",
            ]
        case .pair:
            [
                "为每个视图创建独立桥接实例，共用一个按视图转发事件的导航代理。",
                "分别回显，再给 A 发一个事件。A 计数为 1，B 仍为 0。",
                "只重建 B，再次从 A 回显。A 的输入和计数应保留。窄屏可在上方切换实例。",
            ]
        }
    }
}

struct DemoGuide: View {
    let scenario: DemoScenario

    var body: some View {
        List {
            Section {
                Label(scenario.rawValue, systemImage: scenario.symbol).font(.headline)
                Text(scenario.summary)
            }
            Section("接入与验证") {
                ForEach(Array(scenario.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(index + 1)").font(.headline.monospacedDigit()).foregroundColor(Color(DemoStyle.accent))
                        Text(step).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Section("参考文件与预期结果") {
                Text(scenario.recipe).textSelection(.enabled)
            }
        }
        .listStyle(.insetGrouped)
    }
}
