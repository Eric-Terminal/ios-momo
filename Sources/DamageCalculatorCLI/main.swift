import DamageCalculator
import Foundation

private let usage = """
用法：
  new-eridu-damage example
  new-eridu-damage direct [参数]
  new-eridu-damage anomaly [参数]
  new-eridu-damage disorder-mv <类型> <剩余秒数>
  new-eridu-damage turbulence-mv <类型> <剩余秒数>

百分比参数使用游戏显示值，例如 60% 输入 60，1000% 倍率输入 1000。
运行 `new-eridu-damage direct --help` 或 `anomaly --help` 查看字段。
"""

private struct Arguments {
    var values: [String: String] = [:]
    var flags = Set<String>()

    init(_ raw: ArraySlice<String>) throws {
        var index = raw.startIndex
        while index < raw.endIndex {
            let key = raw[index]
            guard key.hasPrefix("--") else {
                throw CLIError.invalidArgument(key)
            }
            let next = raw.index(after: index)
            if next == raw.endIndex || raw[next].hasPrefix("--") {
                flags.insert(key)
                index = next
            } else {
                values[key] = raw[next]
                index = raw.index(after: next)
            }
        }
    }

    func number(_ key: String, default defaultValue: Double? = nil) throws -> Double {
        if let value = values[key], let number = Double(value), number.isFinite {
            return number
        }
        if let defaultValue { return defaultValue }
        throw CLIError.missingNumber(key)
    }

    func percent(_ key: String, default defaultValue: Double = 0) throws -> Double {
        try number(key, default: defaultValue) / 100
    }
}

private enum CLIError: LocalizedError {
    case invalidArgument(String)
    case missingNumber(String)
    case unknownCommand(String)
    case unknownAnomaly(String)

    var errorDescription: String? {
        switch self {
        case let .invalidArgument(value): "无法识别参数：\(value)"
        case let .missingNumber(key): "缺少有效数值：\(key)"
        case let .unknownCommand(command): "未知命令：\(command)"
        case let .unknownAnomaly(value): "未知异常类型：\(value)"
        }
    }
}

private func defense(from arguments: Arguments) throws -> DefenseParameters {
    DefenseParameters(
        attackerLevelCoefficient: try arguments.number("--level-coefficient", default: 794),
        baseDefense: try arguments.number("--enemy-defense", default: 952.8),
        defenseIncrease: try arguments.percent("--defense-increase"),
        defenseReduction: try arguments.percent("--defense-reduction"),
        defenseIgnore: try arguments.percent("--defense-ignore"),
        penetrationRatio: try arguments.percent("--penetration-ratio"),
        penetrationFlat: try arguments.number("--penetration-flat", default: 0),
        fixedDefense: try arguments.number("--fixed-defense", default: 0)
    )
}

private func common(from arguments: Arguments) throws -> CommonMultipliers {
    CommonMultipliers(
        ordinaryDamage: 1 + (try arguments.percent("--bonus")),
        resistance: try arguments.percent("--resistance-multiplier", default: 100),
        taken: try arguments.percent("--taken-multiplier", default: 100),
        stun: try arguments.percent("--stun-multiplier", default: 100),
        distance: try arguments.percent("--distance-multiplier", default: 100),
        directTaken: try arguments.percent("--direct-taken-multiplier", default: 100),
        special: try arguments.percent("--special-multiplier", default: 100)
    )
}

private func printResult(_ result: DamageResult) {
    print(String(format: "未取整：%.2f", result.exact))
    print("单段显示：\(result.displayedPerHit)")
}

private func direct(_ arguments: Arguments) throws {
    if arguments.flags.contains("--help") {
        print("""
        必填：--stat、--mv
        可选：--flat、--bonus、--crit-rate、--crit-damage、--enemy-defense、
        --level-coefficient、--defense-increase、--defense-reduction、--defense-ignore、
        --penetration-ratio、--penetration-flat、--fixed-defense、--resistance-multiplier、
        --taken-multiplier、--stun-multiplier、--distance-multiplier、
        --direct-taken-multiplier、--piercing-bonus、--special-multiplier、--piercing。
        """)
        return
    }
    let input = DirectDamageInput(
        settlementStat: try arguments.number("--stat"),
        motionValue: try arguments.percent("--mv"),
        flatDamage: try arguments.number("--flat", default: 0),
        critical: .expected(
            criticalRate: try arguments.percent("--crit-rate"),
            criticalDamage: try arguments.percent("--crit-damage")
        ),
        defense: arguments.flags.contains("--piercing") ? nil : try defense(from: arguments),
        common: try common(from: arguments),
        piercingBonus: try arguments.percent("--piercing-bonus")
    )
    printResult(DamageCalculator.direct(input))
}

private func anomaly(_ arguments: Arguments) throws {
    if arguments.flags.contains("--help") {
        print("""
        必填：--attack、--mv、--ap
        可选：--level、--anomaly-bonus、--anomaly-crit-rate、--anomaly-crit-damage，
        以及 direct 命令中的防御、bonus、抗性、易伤、失衡和特殊乘区参数。
        """)
        return
    }
    let input = AnomalyDamageInput(
        virtualAttack: try arguments.number("--attack"),
        anomalyMotionValue: try arguments.percent("--mv"),
        defense: try defense(from: arguments),
        common: try common(from: arguments),
        virtualLevel: Int(try arguments.number("--level", default: 60)),
        virtualAnomalyProficiency: try arguments.number("--ap"),
        anomalyBonus: try arguments.percent("--anomaly-bonus"),
        anomalyCritical: .expected(
            criticalRate: try arguments.percent("--anomaly-crit-rate"),
            criticalDamage: try arguments.percent("--anomaly-crit-damage")
        ),
        anomalyTaken: try arguments.percent("--anomaly-taken")
    )
    printResult(DamageCalculator.anomaly(input))
}

private func timedMultiplier(command: String, values: ArraySlice<String>) throws {
    guard values.count == 2, let seconds = Double(values[values.index(after: values.startIndex)]) else {
        throw CLIError.invalidArgument(values.joined(separator: " "))
    }
    let rawKind = values[values.startIndex]
    guard let kind = TimedAnomaly(rawValue: rawKind) else {
        throw CLIError.unknownAnomaly(rawKind)
    }
    let multiplier = command == "disorder-mv"
        ? kind.disorderMultiplier(remainingSeconds: seconds)
        : kind.turbulenceMultiplier(remainingSeconds: seconds)
    print(String(format: "倍率：%.4f（%.2f%%）", multiplier, multiplier * 100))
}

private func example() {
    let defense = DefenseParameters(
        attackerLevelCoefficient: 794,
        baseDefense: 952.8,
        defenseReduction: 0.4,
        penetrationRatio: 0.24,
        penetrationFlat: 27
    )
    let common = CommonMultipliers(
        ordinaryDamage: 1.6,
        resistance: 1.05,
        stun: 1.5
    )
    let directInput = DirectDamageInput(
        settlementStat: 3000,
        motionValue: 10,
        critical: .expected(criticalRate: 0.8, criticalDamage: 1.5),
        defense: defense,
        common: common
    )
    print("3.1 公式文档第 13 节：直伤期望")
    printResult(DamageCalculator.direct(directInput))

    let anomalyInput = AnomalyDamageInput(
        virtualAttack: 3000,
        anomalyMotionValue: 0.5,
        defense: defense,
        common: common,
        virtualLevel: 60,
        virtualAnomalyProficiency: 400,
        anomalyBonus: 0.2
    )
    print("\n同面板灼烧一跳")
    printResult(DamageCalculator.anomaly(anomalyInput))
}

do {
    let raw = Array(CommandLine.arguments.dropFirst())
    guard let command = raw.first else {
        print(usage)
        exit(EXIT_SUCCESS)
    }
    switch command {
    case "example":
        example()
    case "direct":
        try direct(Arguments(raw.dropFirst()))
    case "anomaly":
        try anomaly(Arguments(raw.dropFirst()))
    case "disorder-mv", "turbulence-mv":
        try timedMultiplier(command: command, values: raw.dropFirst())
    default:
        throw CLIError.unknownCommand(command)
    }
} catch {
    FileHandle.standardError.write(Data("错误：\(error.localizedDescription)\n\n\(usage)\n".utf8))
    exit(EXIT_FAILURE)
}
