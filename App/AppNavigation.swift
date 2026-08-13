import SwiftUI

enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: Self { self }

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

enum AppSection: String, CaseIterable, Identifiable {
    case overview
    case configurations
    case proxies
    case connections
    case rules
    case logs
    case inspection
    case rewrite
    case settings

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: "首页"
        case .configurations: "配置"
        case .proxies: "代理"
        case .connections: "连接"
        case .rules: "规则"
        case .logs: "日志"
        case .inspection: "解密"
        case .rewrite: "重写"
        case .settings: "设置"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "bolt.horizontal.circle"
        case .configurations: "doc.text"
        case .proxies: "point.3.connected.trianglepath.dotted"
        case .connections: "network"
        case .rules: "list.bullet.rectangle"
        case .logs: "text.alignleft"
        case .inspection: "lock.open.display"
        case .rewrite: "arrow.trianglehead.2.clockwise.rotate.90"
        case .settings: "gearshape"
        }
    }
}
