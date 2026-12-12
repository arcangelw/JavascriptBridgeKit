enum DemoScenario: String, CaseIterable {
    case first = "第一次调用"
    case events = "订阅、取消与超时"
    case host = "自建视图与代理"
    case inventory = "库存模块"
    case recovery = "导航与恢复"
    case pair = "两个业务视图"

    var group: String {
        switch self {
        case .first, .events: return "快速接入"
        case .host: return "自定义宿主"
        case .inventory: return "业务扩展"
        case .recovery, .pair: return "生命周期与隔离"
        }
    }

    var webScene: String {
        switch self {
        case .inventory: return "inventory"
        case .events: return "events"
        case .first, .host, .recovery, .pair: return "echo"
        }
    }

    var recipe: String {
        switch self {
        case .first: return "Echo.swift · index.html\n两端都能看到本次输入和回显。"
        case .events: return "Echo.swift · index.html\n解除监听后计数不变，取消或超时后仍能回显。"
        case .host: return "ShopPage.swift · NavigationForwarder.swift · shop.html\n解绑后保留业务链接、对话框和宿主脚本。"
        case .inventory: return "InventoryModule.swift · inventory.js\n重装后库存不变。入库后若网页未同步，只需重新读取。"
        case .recovery: return "DemoRecovery.swift · denied.html\n拒绝页不执行业务，恢复后忽略旧调用结果。"
        case .pair: return "DemoSession.swift · NavigationForwarder.swift\n重建 B 后，A 仍可回显，事件计数不变。"
        }
    }

    var actions: [DemoAction] {
        switch self {
        case .first: return [.echo]
        case .events: return [.event, .echo]
        case .host, .inventory: return [.stock, .uninstall, .reinstall]
        case .recovery: return [.hold, .denied, .reload, .release, .back, .forward, .echo]
        case .pair: return [.echo, .event, .rebuild]
        }
    }
}

enum DemoAction: String, CaseIterable {
    case echo = "原生调网页"
    case event = "发事件"
    case missing = "未知方法"
    case pause = "长调用"
    case cancel = "取消"
    case reload = "重载"
    case denied = "拒绝页"
    case rebuild = "重建"
    case stock = "入库 +1"
    case uninstall = "卸载模块"
    case reinstall = "重新安装"
    case hold = "挂起旧调用"
    case release = "释放旧结果"
    case back = "后退"
    case forward = "前进"
}
