import Foundation

public struct DefenseParameters: Equatable, Sendable {
    public let attackerLevelCoefficient: Double
    public let baseDefense: Double
    public let defenseIncrease: Double
    public let defenseReduction: Double
    public let defenseIgnore: Double
    public let penetrationRatio: Double
    public let penetrationFlat: Double
    public let fixedDefense: Double

    public init(
        attackerLevelCoefficient: Double,
        baseDefense: Double,
        defenseIncrease: Double = 0,
        defenseReduction: Double = 0,
        defenseIgnore: Double = 0,
        penetrationRatio: Double = 0,
        penetrationFlat: Double = 0,
        fixedDefense: Double = 0
    ) {
        self.attackerLevelCoefficient = attackerLevelCoefficient
        self.baseDefense = baseDefense
        self.defenseIncrease = defenseIncrease
        self.defenseReduction = defenseReduction
        self.defenseIgnore = defenseIgnore
        self.penetrationRatio = penetrationRatio
        self.penetrationFlat = penetrationFlat
        self.fixedDefense = fixedDefense
    }

    public var effectiveDefense: Double {
        max(
            0,
            (
                baseDefense * (1 + defenseIncrease - defenseReduction - defenseIgnore)
                    + fixedDefense
            ) * (1 - penetrationRatio) - penetrationFlat
        )
    }

    public var multiplier: Double {
        attackerLevelCoefficient / (attackerLevelCoefficient + effectiveDefense)
    }
}

public enum CriticalCalculation: Equatable, Sendable {
    case nonCritical
    case critical(criticalDamage: Double)
    case expected(criticalRate: Double, criticalDamage: Double)

    public var multiplier: Double {
        return switch self {
        case .nonCritical:
            1
        case let .critical(criticalDamage):
            1 + criticalDamage
        case let .expected(criticalRate, criticalDamage):
            1 + min(max(criticalRate, 0), 1) * criticalDamage
        }
    }
}

public struct CommonMultipliers: Equatable, Sendable {
    public let ordinaryDamage: Double
    public let resistance: Double
    public let taken: Double
    public let stun: Double
    public let distance: Double
    public let directTaken: Double
    public let special: Double

    public init(
        ordinaryDamage: Double = 1,
        resistance: Double = 1,
        taken: Double = 1,
        stun: Double = 1,
        distance: Double = 1,
        directTaken: Double = 1,
        special: Double = 1
    ) {
        self.ordinaryDamage = ordinaryDamage
        self.resistance = resistance
        self.taken = taken
        self.stun = stun
        self.distance = distance
        self.directTaken = directTaken
        self.special = special
    }
}

public struct DamageResult: Equatable, Sendable {
    public let exact: Double

    public var displayedPerHit: Int {
        Int(ceil(exact))
    }
}

public struct DirectDamageInput: Equatable, Sendable {
    public let settlementStat: Double
    public let motionValue: Double
    public let flatDamage: Double
    public let critical: CriticalCalculation
    public let defense: DefenseParameters?
    public let common: CommonMultipliers
    public let piercingBonus: Double

    public init(
        settlementStat: Double,
        motionValue: Double,
        flatDamage: Double = 0,
        critical: CriticalCalculation = .nonCritical,
        defense: DefenseParameters?,
        common: CommonMultipliers = CommonMultipliers(),
        piercingBonus: Double = 0
    ) {
        self.settlementStat = settlementStat
        self.motionValue = motionValue
        self.flatDamage = flatDamage
        self.critical = critical
        self.defense = defense
        self.common = common
        self.piercingBonus = piercingBonus
    }
}

public struct AnomalyDamageInput: Equatable, Sendable {
    public let virtualAttack: Double
    public let anomalyMotionValue: Double
    public let defense: DefenseParameters
    public let common: CommonMultipliers
    public let virtualLevel: Int
    public let virtualAnomalyProficiency: Double
    public let anomalyBonus: Double
    public let anomalyCritical: CriticalCalculation
    public let anomalyTaken: Double

    public init(
        virtualAttack: Double,
        anomalyMotionValue: Double,
        defense: DefenseParameters,
        common: CommonMultipliers = CommonMultipliers(),
        virtualLevel: Int,
        virtualAnomalyProficiency: Double,
        anomalyBonus: Double = 0,
        anomalyCritical: CriticalCalculation = .nonCritical,
        anomalyTaken: Double = 0
    ) {
        self.virtualAttack = virtualAttack
        self.anomalyMotionValue = anomalyMotionValue
        self.defense = defense
        self.common = common
        self.virtualLevel = virtualLevel
        self.virtualAnomalyProficiency = virtualAnomalyProficiency
        self.anomalyBonus = anomalyBonus
        self.anomalyCritical = anomalyCritical
        self.anomalyTaken = anomalyTaken
    }
}

public enum TimedAnomaly: String, CaseIterable, Sendable {
    case burn
    case shock
    case corruption
    case frostChill = "frost-chill"
    case frostbiteChill = "frostbite-chill"
    case flinch

    public func disorderMultiplier(remainingSeconds: Double) -> Double {
        let time = max(0, remainingSeconds)
        return switch self {
        case .burn:
            4.5 + floor(time / 0.5) * 0.5
        case .shock:
            4.5 + floor(time) * 1.25
        case .corruption:
            4.5 + floor(time / 0.5) * 0.625
        case .frostChill:
            4.5 + floor(time) * 0.075
        case .frostbiteChill:
            6 + floor(time) * 0.75
        case .flinch:
            4.5 + floor(time) * 0.075
        }
    }

    public func turbulenceMultiplier(remainingSeconds: Double) -> Double {
        let time = max(0, remainingSeconds)
        return switch self {
        case .burn:
            9 + floor(time / 0.5) * 0.5
        case .shock:
            6.5 + floor(time) * 1.25
        case .corruption:
            6.5 + floor(time / 0.5) * 0.625
        case .frostChill:
            13 + floor(time) * 0.075
        case .frostbiteChill:
            floor(time) * 0.75
        case .flinch:
            8 + floor(time) * 0.075
        }
    }
}
