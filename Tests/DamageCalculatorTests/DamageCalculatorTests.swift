import DamageCalculator
import Testing

private let exampleDefense = DefenseParameters(
    attackerLevelCoefficient: 794,
    baseDefense: 952.8,
    defenseReduction: 0.4,
    penetrationRatio: 0.24,
    penetrationFlat: 27
)

private let exampleCommon = CommonMultipliers(
    ordinaryDamage: 1.6,
    resistance: 1.05,
    stun: 1.5
)

@Test("3.1 文档直伤期望算例")
func directDamageExample() {
    let result = DamageCalculator.direct(
        DirectDamageInput(
            settlementStat: 3000,
            motionValue: 10,
            critical: .expected(criticalRate: 0.8, criticalDamage: 1.5),
            defense: exampleDefense,
            common: exampleCommon
        )
    )

    #expect(abs(result.exact - 109_913.13) < 0.01)
    #expect(result.displayedPerHit == 109_914)
}

@Test("3.1 文档灼烧单跳算例")
func burnDamageExample() {
    let result = DamageCalculator.anomaly(
        AnomalyDamageInput(
            virtualAttack: 3000,
            anomalyMotionValue: 0.5,
            defense: exampleDefense,
            common: exampleCommon,
            virtualLevel: 60,
            virtualAnomalyProficiency: 400,
            anomalyBonus: 0.2
        )
    )

    #expect(abs(result.exact - 23_981.05) < 0.01)
    #expect(result.displayedPerHit == 23_982)
}

@Test("贯穿伤害跳过防御区")
func piercingIgnoresDefense() {
    let direct = DamageCalculator.direct(
        DirectDamageInput(
            settlementStat: 1000,
            motionValue: 1,
            defense: exampleDefense
        )
    )
    let piercing = DamageCalculator.direct(
        DirectDamageInput(
            settlementStat: 1000,
            motionValue: 1,
            defense: nil
        )
    )

    #expect(direct.exact < piercing.exact)
    #expect(piercing.exact == 1000)
}

@Test("暴击率按零到百分百钳制")
func criticalRateIsClamped() {
    #expect(CriticalCalculation.expected(criticalRate: 2, criticalDamage: 1.5).multiplier == 2.5)
    #expect(CriticalCalculation.expected(criticalRate: -1, criticalDamage: 1.5).multiplier == 1)
}

@Test("防御、抗性和易伤边界遵循公式")
func commonMultiplierBoundaries() {
    #expect(abs(exampleDefense.effectiveDefense - 407.4768) < 0.000_001)
    #expect(DamageCalculator.resistanceMultiplier(attributeResistance: 4) == 0)
    #expect(DamageCalculator.resistanceMultiplier(attributeReduction: 4) == 2)
    #expect(DamageCalculator.takenMultiplier(damageTakenReduction: 4) == 0.2)
    #expect(DamageCalculator.takenMultiplier(damageTakenIncrease: 4) == 2)
}

@Test("异常积蓄使用向下取整的异常掌控")
func buildupFloorsMastery() {
    let result = DamageCalculator.buildup(
        baseBuildup: 100,
        anomalyMastery: 149.9,
        efficiencyIncrease: 0.2,
        targetResistance: 0.1
    )

    #expect(abs(result - 160.92) < 0.000_001)
}

@Test("重复触发阈值最多累计十次")
func thresholdCapsAtTenRecords() {
    #expect(
        DamageCalculator.anomalyThreshold(baseThreshold: 3000, triggerNumber: 11)
            == DamageCalculator.anomalyThreshold(baseThreshold: 3000, triggerNumber: 10)
    )
}

@Test("灼烧紊乱与乱流按半秒向下取整")
func burnTimedMultipliers() {
    #expect(TimedAnomaly.burn.disorderMultiplier(remainingSeconds: 10) == 14.5)
    #expect(TimedAnomaly.burn.disorderMultiplier(remainingSeconds: 9.99) == 14)
    #expect(TimedAnomaly.burn.turbulenceMultiplier(remainingSeconds: 10) == 19)
}
