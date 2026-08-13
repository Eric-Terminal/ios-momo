import Foundation

public enum DamageCalculator {
    public static func direct(_ input: DirectDamageInput) -> DamageResult {
        let baseDamage = input.settlementStat * input.motionValue + input.flatDamage
        let defenseMultiplier = input.defense?.multiplier ?? 1
        let piercingMultiplier = 1 + input.piercingBonus
        let common = input.common
        return DamageResult(
            exact: baseDamage
                * common.ordinaryDamage
                * input.critical.multiplier
                * defenseMultiplier
                * common.resistance
                * common.taken
                * common.stun
                * common.distance
                * piercingMultiplier
                * common.directTaken
                * common.special
        )
    }

    public static func anomaly(_ input: AnomalyDamageInput) -> DamageResult {
        let baseDamage = input.virtualAttack * input.anomalyMotionValue
        let levelMultiplier = 1 + Double(input.virtualLevel - 1) / 59
        let proficiencyMultiplier = input.virtualAnomalyProficiency / 100
        let common = input.common
        return DamageResult(
            exact: baseDamage
                * common.ordinaryDamage
                * input.defense.multiplier
                * common.resistance
                * common.taken
                * common.stun
                * levelMultiplier
                * proficiencyMultiplier
                * (1 + input.anomalyBonus)
                * input.anomalyCritical.multiplier
                * (1 + input.anomalyTaken)
                * common.special
        )
    }

    public static func buildup(
        baseBuildup: Double,
        anomalyMastery: Double,
        efficiencyIncrease: Double = 0,
        efficiencyReduction: Double = 0,
        targetResistance: Double = 0,
        targetResistanceReduction: Double = 0,
        distanceMultiplier: Double = 1
    ) -> Double {
        baseBuildup
            * floor(anomalyMastery) / 100
            * (1 + efficiencyIncrease - efficiencyReduction)
            * (1 - targetResistance + targetResistanceReduction)
            * distanceMultiplier
    }

    public static func anomalyThreshold(
        baseThreshold: Double,
        triggerNumber: Int
    ) -> Double {
        let recordedTrigger = min(max(triggerNumber, 1), 10)
        return baseThreshold * pow(1.02, Double(recordedTrigger - 1))
    }

    public static func resistanceMultiplier(
        attributeResistance: Double = 0,
        allDamageResistance: Double = 0,
        attributeReduction: Double = 0,
        allDamageReduction: Double = 0,
        resistanceIgnore: Double = 0
    ) -> Double {
        min(
            max(
                1 - attributeResistance - allDamageResistance
                    + attributeReduction + allDamageReduction + resistanceIgnore,
                0
            ),
            2
        )
    }

    public static func takenMultiplier(
        damageTakenIncrease: Double = 0,
        damageTakenReduction: Double = 0
    ) -> Double {
        min(max(1 + damageTakenIncrease - damageTakenReduction, 0.2), 2)
    }
}
