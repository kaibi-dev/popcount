using System.Text.Json;
using Il2CppAssets.Scripts.Data.Knowledge;
using Il2CppAssets.Scripts.Models;
using Il2CppAssets.Scripts.Models.Map;
using Il2CppAssets.Scripts.Models.Map.Spawners;
using Il2CppAssets.Scripts.Models.Rounds;
using Il2CppAssets.Scripts.Models.SimulationBehaviors;
using Il2CppAssets.Scripts.Models.Towers.Behaviors;
using Il2CppAssets.Scripts.Models.Towers.Behaviors.Abilities.Behaviors;
using Il2CppAssets.Scripts.SimulationTests;
using Il2CppAssets.Scripts.Unity;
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

    // UI.LoadGameEnumerator builds [difficulty, mode, ...ActiveKnowledge.Get()].
    // CreateModded (13a6770) clones the base before resolving those names in
    // AllMods. Never stack them on the already modded idle capture.
    internal static GameModel WithKnowledge(GameModel template, JsonElement selection, out string[] active)
    {
        var basis = Game.instance.model;
        var choices = basis.allKnowledge.ToDictionary(k => k.name, StringComparer.Ordinal);
        var ids = selection.ValueKind switch {
            JsonValueKind.String when selection.GetString() == "all" => choices.Keys.ToArray(),
            JsonValueKind.String when selection.GetString() == "none" => Array.Empty<string>(),
            JsonValueKind.Array => selection.EnumerateArray().Select(x => x.GetString() ?? "").ToArray(),
            _ => throw new ArgumentException("Expected all, none, or knowledge IDs")
        };
        var selected = ids.ToHashSet(StringComparer.Ordinal);
        if (selected.Count != ids.Length || !selected.IsSubsetOf(choices.Keys))
            throw new ArgumentException("Duplicate or unknown knowledge ID");
        if (ids.Length > 0 && template.gameMode is "Clicks" or "CHIMPS")
            throw new ArgumentException("Knowledge disabled for this mode");
        // CreateModded resets the static CT relic manager. Only enter with
        // empty relic state, in a standard solo host at the main menu.
        if (RelicKnowledgeManager.activeCtRelics?.Count > 0 || template.wasFastTrackApplied)
            throw new InvalidOperationException("Expected standard rules without relics or Fast Track");

        var mods = new Il2CppSystem.Collections.Generic.List<string>();
        mods.Add(template.difficultyId);
        mods.Add(template.gameMode);
        var effects = new HashSet<string>(StringComparer.Ordinal);
        foreach (var k in basis.allKnowledge.Where(k => selected.Contains(k.name)))
        {
            if (k.mod == null || k.mod.name != k.name || basis.GetModModel(k.name) == null)
                throw new InvalidOperationException($"Unresolved knowledge mod {k.name}");
            mods.Add(k.name);
            foreach (var m in k.mod.mutatorMods) effects.Add(m.GetIl2CppType().Name);
        }
        var copy = basis.CreateModded(mods, null, null, CopyMap(template.map),
            CopyDefinition<RoundSetModel>(template.roundSet));
        if (copy == null || copy.Pointer == basis.Pointer || copy.towers.Pointer == basis.towers.Pointer ||
            copy.bloons.Pointer == basis.bloons.Pointer || copy.powers.Pointer == basis.powers.Pointer ||
            copy.heroSet.Pointer == basis.heroSet.Pointer || copy.map.Pointer == template.map.Pointer)
            throw new InvalidOperationException("Shared knowledge model");
        // The UI sets these match identifiers after CreateModded. Keep the
        // native result for rules, behaviors, towers, powers and inventories.
        copy.gameMode = template.gameMode;
        copy.difficultyId = template.difficultyId;
        copy.selectedDifficultyRating = template.selectedDifficultyRating;
        copy.gameType = template.gameType;
        copy.subGameType = template.subGameType;
        copy.randomSeed = template.randomSeed;
        VerifyEffects(copy, effects);
        active = selected.OrderBy(x => x, StringComparer.Ordinal).ToArray();
        return copy;
    }

    private static void VerifyEffects(GameModel model, HashSet<string> effects)
    {
        void Check(string kind, Func<bool> applied)
        {
            if (effects.Contains(kind) && !applied())
                throw new InvalidOperationException($"Knowledge effect missing: {kind}");
        }
        if (model.startingHealth <= 0 || model.cash < 0 || model.heroSet.Length == 0)
            throw new InvalidOperationException("Incomplete mode rules");
        // 58.2 constructor (13ac0f0) and MoreCash's StartingCashModModel.
        // Other modes can replace or scale cash in CalcStartingCash (13a5c00).
        if (model.gameMode is "Standard" or "Easy" or "Medium" or "Hard" &&
            model.cash != (effects.Contains("StartingCashModModel") ? 850 : 650))
            throw new InvalidOperationException("Unexpected standard starting cash");
        Check("StartingShieldModModel", () => model.gameMode == "Impoppable" || model.startingShield == 25);
        Check("AmbushTechModModel", () => model.GetPowerWithId("TechBot")?
            .GetDescendant<TechBotLinkModel>()?.ambushTechActive == true);
        Check("PreGamePrepModModel", () => model.behaviors.Any(m => m.TryCast<PreGamePrepModel>() != null));
        Check("HeroXpInjectionModModel", () => model.behaviors.Any(m => m.TryCast<HeroXpInjectionModel>()?.levels == 2));
        Check("WingmonkeyModModel", () => model.behaviors.Any(m => m.TryCast<WingmonkeySimulationModel>() != null));
        Check("TCBOOModModel", () => model.towers.Any(t => t.BaseId == "SuperMonkey" &&
            t.GetDescendant<MonkeyTempleModel>()?.checkForThereCanOnlyBeOne == true));
        Check("DoorGunnerModModel", () => model.towers.Any(t => t.BaseId == "HeliPilot" &&
            t.GetDescendant<RedeployModel>()?.isDoorGunnerActive == true));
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

    // Takes ownership of the private model returned by Copy or WithKnowledge.
    internal static UnityToSimulation Create(GameModel copy, string hero, bool doubleCash, int? seed, Probe? probe, Boss? boss)
    {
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
