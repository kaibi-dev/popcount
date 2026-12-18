using Il2CppAssets.Scripts.Models;
using Il2CppAssets.Scripts.Models.Map;
using Il2CppAssets.Scripts.Models.Map.Spawners;
using Il2CppAssets.Scripts.Models.Rounds;
using Il2CppAssets.Scripts.Models.SimulationBehaviors;
using Il2CppAssets.Scripts.SimulationTests;
using Il2CppAssets.Scripts.Unity.Bridge;

namespace Popcount;

// The game's GameModel.Clone builds only the base arrays. Resolved match fields
// are assigned after the constructor by GameModel.CreateModded.
internal static class ClonedGame
{
    // MapModel.Clone in 58.2 returns null. The map constructor owns a fresh
    // set of arrays. Some static map event/gizmo definitions also have null
    // clones. They are read by, and distinct from, the simulated map objects.
    private static T CopyDefinition<T>(T model) where T : Model =>
        model.Clone()?.Cast<T>() ?? throw new InvalidOperationException(
            $"No clone supplied for {model.GetIl2CppType().Name}");

    internal static MapModel CopyMap(MapModel map) => new(
        map.mapName,
        map.areas?.Select(CopyDefinition).ToArray(),
        map.blockers?.Select(CopyDefinition).ToArray(),
        map.coopAreaLayouts?.Select(CopyDefinition).ToArray(),
        map.paths.Select(CopyDefinition).ToArray(),
        map.removeables?.Select(CopyDefinition).ToArray(),
        map.gizmos?.ToArray(),
        map.regenRemovables?.Select(CopyDefinition).ToArray(),
        map.mapDifficulty,
        CopyDefinition<PathSpawnerModel>(map.spawner),
        map.mapEvents?.ToArray(),
        map.mapBehaviours?.ToArray(),
        map.mapWideBloonSpeed,
        map.simBehaviors?.Select(CopyDefinition).ToArray(),
        map.bossSpawnDistanceOverride,
        map.trackArrowDistanceOverride,
        map.trackArrowAmtOverride);

    internal static GameModel Copy(GameModel source)
    {
        var copy = source.Clone().Cast<GameModel>();
        if (copy.Pointer == source.Pointer || copy.towers.Pointer == source.towers.Pointer ||
            copy.bloons.Pointer == source.bloons.Pointer)
            throw new InvalidOperationException("Shared game model");
        copy.cash = source.cash;
        copy.startingHealth = source.startingHealth;
        copy.maxHealth = source.maxHealth;
        copy.startingShield = source.startingShield;
        copy.maxShield = source.maxShield;
        copy.sellMultiplier = source.sellMultiplier;
        copy.selectedDifficultyRating = source.selectedDifficultyRating;
        copy.maxSoftcapHealth = source.maxSoftcapHealth;
        copy.softcapHealthPercentModifier = source.softcapHealthPercentModifier;
        copy.difficultyId = source.difficultyId;
        copy.startRound = source.startRound;
        copy.endRound = source.endRound;
        copy.towerSellEnabled = source.towerSellEnabled;
        copy.maxTowerCount = source.maxTowerCount;
        copy.maxPowerCount = source.maxPowerCount;
        copy.leastCashUsed = source.leastCashUsed;
        copy.leastTiersUsed = source.leastTiersUsed;
        copy.ignoreLeastMode = source.ignoreLeastMode;
        copy.continueEnabled = source.continueEnabled;
        copy.doubleCashAllowed = source.doubleCashAllowed;
        copy.gameMode = source.gameMode;
        copy.gameType = source.gameType;
        copy.subGameType = source.subGameType;
        copy.randomSeed = source.randomSeed;
        copy.reverseMode = source.reverseMode;
        copy.raceSendRoundDelay = source.raceSendRoundDelay;
        copy.goldenBloonActive = source.goldenBloonActive;
        copy.bossBloonType = source.bossBloonType;
        copy.bossEliteMode = source.bossEliteMode;
        copy.bossRankedMode = source.bossRankedMode;
        copy.penaltyGraceTimeFrames = source.penaltyGraceTimeFrames;
        copy.penaltyGraceTimeSecondsPerRound = source.penaltyGraceTimeSecondsPerRound;
        copy.spawnHeroesAtLevel = source.spawnHeroesAtLevel;
        copy.monkeyMoneyReward = source.monkeyMoneyReward;
        copy.bossForcePreSpawnBoss = source.bossForcePreSpawnBoss;
        copy.bossSpawnDistanceOverride = source.bossSpawnDistanceOverride;
        copy.isApopalypse = source.isApopalypse;
        copy.startingRevives = source.startingRevives;
        copy.wasFastTrackApplied = source.wasFastTrackApplied;
        copy.heroXpMultiplier = source.heroXpMultiplier;
        copy.equalHeroXpDistribution = source.equalHeroXpDistribution;
        copy.sellValueMultiplier = source.sellValueMultiplier;
        copy.stopEndlessWavesOnLastRound = source.stopEndlessWavesOnLastRound;
        copy.isLoadedFromSave = source.isLoadedFromSave;
        copy.allowGarbageCollection = source.allowGarbageCollection;
        copy.showSunTempleSacrificeStats = source.showSunTempleSacrificeStats;
        copy.showParagonDegreePrediction = source.showParagonDegreePrediction;
        copy.globalBloonScale = source.globalBloonScale;
        copy.globalBossBloonScale = source.globalBossBloonScale;
        copy.globalTowerScale = source.globalTowerScale;
        copy.bossSpawnRounds = source.bossSpawnRounds?.ToArray();
        // StockStandardTowerInventory writes the selected hero's count into
        // heroSet itself. Never let a private reset modify the template rows.
        copy.heroSet = source.heroSet.Select(CopyDefinition).ToArray();
        copy.map = CopyMap(source.map);
        copy.SetRoundSet(CopyDefinition<RoundSetModel>(source.roundSet));
        if (source.incomeSet != null) copy.SetIncomeSet(CopyDefinition<IncomeSetModel>(source.incomeSet));
        copy.behaviors = source.behaviors.Select(CopyDefinition<SimulationBehaviorModel>).ToArray();
        if (copy.map.Pointer == source.map.Pointer || copy.roundSet.Pointer == source.roundSet.Pointer ||
            copy.map.paths.Pointer == source.map.paths.Pointer || copy.behaviors.Pointer == source.behaviors.Pointer)
            throw new InvalidOperationException("Shared path or round definitions");
        return copy;
    }

    internal readonly record struct Probe(int first, int last, int cash, int lives);
    internal readonly record struct Boss(string Family, bool Elite)
    {
        internal const int Last = 139;
        internal static readonly int[] Rounds = { 39, 59, 79, 99, 119 };

        internal void Configure(GameModel copy)
        {
            // Spawner (12b3710) constructs BossBloonManager for subtype 4.
            // OnRoundStart (128a7e0) indexes the full, zero-based calendar
            // even if the probe starts partway through the encounter.
            if (copy.isApopalypse) throw new ArgumentException("Boss encounters require distinct rounds");
            if (!Rounds.Any(r => r + 1 >= copy.startRound && r + 1 <= copy.endRound))
                throw new ArgumentException("No boss in private round range");
            for (int tier = 1; tier <= Rounds.Length; tier++)
            {
                string id = Family + (Elite ? "Elite" : "") + tier;
                if (copy.GetBloon(id)?.isBoss != true) throw new InvalidOperationException($"Missing boss model {id}");
            }
            copy.gameType = GameType.BossBloon;
            copy.subGameType = SubGameType.BossBloon;
            copy.bossBloonType = Family;
            copy.bossEliteMode = Elite;
            copy.bossRankedMode = false;
            copy.bossForcePreSpawnBoss = false;
            copy.bossSpawnRounds = Rounds;
        }
    }

    internal static UnityToSimulation Create(GameModel model, string hero, bool doubleCash, int? seed = null, Probe? probe = null, Boss? boss = null)
    {
        var copy = Copy(model);
        if (seed.HasValue) copy.randomSeed = seed.Value;
        if (boss.HasValue) copy.endRound = Boss.Last;
        if (probe is { } p)
        {
            copy.startRound = p.first;
            copy.endRound = p.last;
            copy.cash = p.cash;
            copy.startingHealth = p.lives;
            copy.maxHealth = Math.Max(copy.maxHealth, p.lives);
        }
        boss?.Configure(copy);
        var bridge = SimulationTestUtilities.CreateSimulation(copy, copy.map, hero, doubleCash);
        if (!bridge.Simulation.IsHeadless || bridge.Simulation.canEarnXP || !bridge.IsImmediateMode ||
            bridge.Model.Pointer != copy.Pointer)
        {
            string detail = $"headless={bridge.Simulation.IsHeadless}, xp={bridge.Simulation.canEarnXP}, " +
                $"immediate={bridge.IsImmediateMode}, sameModel={bridge.Model.Pointer == copy.Pointer}";
            if (bridge.Simulation.IsHeadless) bridge.Destroy();
            throw new InvalidOperationException("Native test bridge failed isolation checks: " + detail);
        }
        if (boss.HasValue && bridge.Simulation.Map.spawner.bossBloonManager?.spawnRounds?.ToArray().SequenceEqual(Boss.Rounds) != true)
        {
            bridge.Destroy();
            throw new InvalidOperationException("Private boss calendar failed to initialize");
        }
        // RunRounds normally autoplays. Expose explicit decision boundaries.
        bridge.Simulation.autoPlay = false;
        return bridge;
    }
}
