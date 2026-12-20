using System.Text.Json;
using BTD_Mod_Helper.Extensions;
using Il2CppAssets.Scripts;
using Il2CppAssets.Scripts.Models.Towers;
using Il2CppAssets.Scripts.Simulation;
using Il2CppAssets.Scripts.Simulation.Towers.Weapons;
using Il2CppAssets.Scripts.Unity;
using Il2CppAssets.Scripts.Unity.Bridge;
using Vector2 = UnityEngine.Vector2;

namespace Popcount;

internal sealed partial class NativeGame : IDisposable
{
    private readonly UnityToSimulation bridge;
    private readonly string hero;
    private readonly int player;
    private readonly NativeMetrics? metrics;
    private Simulation Sim => bridge.Simulation;
    private bool Active => Sim.AreRoundsActive() && !Sim.GameOver;
    private int origin;
    private int frameRound;
    [ThreadStatic] private static NativeGame? recording;
    private readonly List<object> events = new();
    [ThreadStatic] private static NativeGame? stepping;
    [ThreadStatic] private static NativeGame? current;
    private bool completedTick;

    internal static void Completed(Simulation simulation)
    {
        if (stepping is { } game && simulation.Pointer == game.Sim.Pointer) game.completedTick = true;
    }

    // GetBloonModel (13a1d50) normally falls back to the root match model
    // when no player skin applies. The menu has already cleared that model.
    internal static bool PrivateBloon(string __0, ref Il2CppAssets.Scripts.Models.CosmeticHelper.BloonCosmeticData __result)
    {
        if ((stepping ?? current) is not { } game) return true;
        __result = new() { bloonModel = game.bridge.Model.GetBloon(__0) };
        return false;
    }

    internal static void Fire(Weapon weapon)
    {
        if (recording is not { } g) return;
        g.events.Add(new { kind = "fire", round = g.frameRound, tick = g.Sim.time.elapsed,
            tower = weapon.attack.tower.Id.Raw, parent = weapon.attack.tower.ParentId.Raw,
            weapon.weaponModel.name, weapon.RateFrames, weapon.animationOffsetFrames,
            weapon.lastEmission, weapon.animationStartedAt });
    }

    private object Trace(int count)
    {
        Require(Active, "Expected an active private round");
        events.Clear();
        long start = metrics == null ? 0 : NativeMetrics.Now;
        recording = this;
        try
        {
            int total = 0;
            for (int i = 0; i < count && Active && total < 16000; i++)
            {
                Tick();
                int tick = Sim.time.elapsed;
                int syncedNext = Sim.syncedRandom.PeekNext();
                float lives = Math.Max(0, bridge.GetHealth()), shield = bridge.GetShield();
                double cash = bridge.GetCash(player);
                // TowerManager.CreateTower (e1f3d0) stores ParentId on the child.
                // Sample even on the terminal tick and across trace page boundaries.
                var children = Towers().Where(t => t.Def.isSubTower).Select(t => new {
                    id = t.Id.Raw, parent = t.tower.ParentId.Raw, model = t.Def.name,
                    x = t.tower.Position.X, y = t.tower.Position.Y, t.damageDealt, t.pops
                }).ToArray();
                if (!Active)
                {
                    events.Add(new { kind = Sim.gameLost ? "defeat" : "end",
                        round = frameRound, tick, syncedNext, lives, shield, cash, children });
                    break;
                }
                var bloons = AllBloons().Select(b => new { id = b.Id.Raw, b.bloonModel.name, hp = b.Health,
                        x = b.Position.X, y = b.Position.Y, z = b.Position.Z, distance = b.DistanceTraveled, path = b.path?.def?.pathId,
                        leak = b.GetModifiedTotalLeakDamage() }).ToArray();
                var shots = Shots();
                total += bloons.Length + shots.Length;
                events.Add(new { kind = "frame", round = frameRound, tick, syncedNext, lives, shield, cash,
                    frame = Sim.roundTime.elapsed - origin, bloons, shots, children });
            }
            return new { events = events.ToArray(), active = Active, tick = Sim.time.elapsed };
        }
        finally
        {
            recording = null;
            events.Clear();
            if (metrics != null)
            {
                metrics.Trace += NativeMetrics.Now - start;
                metrics.Pages++;
            }
        }
    }

    internal NativeGame(UnityToSimulation test, string hero, NativeMetrics? metrics)
    {
        this.metrics = metrics;
        bridge = test;
        this.hero = hero;
        player = test.GetInputId();
        Check();
    }

    private void Check()
    {
        if (!HeadlessHost.IsPrivate || !Sim.IsHeadless || Sim.canEarnXP || !bridge.IsImmediateMode ||
            Sim.autoPlay || player != -1)
            throw new InvalidOperationException("Headless execution invariant failed");
    }

    public void Dispose()
    {
        if (Sim.IsHeadless) bridge.Destroy();
    }

    internal static object Boundary(UnityToSimulation b, string hero)
    {
        int p = b.GetInputId();
        return new { map = b.GetMapName(), difficulty = b.GetDifficultyName(), mode = b.Model.gameMode,
            round = b.GetCurrentRound() + 1, endRound = b.GetEndRound() + 1, player = p,
            lives = b.GetHealth(), shield = b.GetShield(), cash = b.GetAvailableCash(p),
            towers = b.Model.towerSet.Length, roundCount = b.Model.roundSet.rounds.Length,
            seed = b.Model.randomSeed, hero };
    }

    private static void Require(bool ok, string reason)
    {
        if (!ok) throw new ArgumentException(reason);
    }

    private static int Bounded(JsonElement j, string key, int min, int max)
    {
        int value = j.GetProperty(key).GetInt32();
        Require(value >= min && value <= max, $"Expected {key} in [{min}, {max}]");
        return value;
    }

    private static Vector2 Point(JsonElement j)
    {
        float x = j.GetProperty("x").GetSingle(), y = j.GetProperty("y").GetSingle();
        Require(Math.Abs(x) <= 220 && Math.Abs(y) <= 160, "Outside map bounds");
        return new Vector2(x, y);
    }

    private IEnumerable<TowerToSimulation> Towers() =>
        bridge.GetAllTowers().ToList().Where(t => t != null && !t.destroyed);

    private TowerToSimulation Own(JsonElement j, string field = "id")
    {
        uint key = j.GetProperty(field).GetUInt32();
        var tower = Towers().FirstOrDefault(t => t.Id.Raw == key);
        // TowerToSimulation.IsInputBlocked (7fea90) first reads the map
        // review UI. Only the area check applies to a private solo match.
        if (tower == null || tower.owner != player || !tower.IsSelectable ||
            Sim.Map.GetAreaAtPoint(tower.tower.Position.ToVector2())?.areaModel.isInputBlocking == true)
            throw new ArgumentException($"Unavailable tower {key}");
        return tower;
    }

    private IEnumerable<TowerModel> ShopModels()
    {
        foreach (var row in bridge.Model.towerSet)
        {
            var tower = bridge.Model.GetTowerFromId(row.towerId);
            if (tower != null && !tower.IsHero() && !tower.isSubTower && tower.tier == 0)
                yield return tower;
        }
        if (!string.IsNullOrEmpty(hero))
        {
            var model = bridge.Model.GetHeroWithNameAndLevel(hero, 1);
            if (model != null) yield return model;
        }
    }

    private TowerModel Lookup(JsonElement j)
    {
        string? id = j.GetProperty("tower").GetString();
        return ShopModels().FirstOrDefault(m => m.BaseId == id)
            ?? throw new ArgumentException($"Unknown shop entry {id}");
    }

    private bool Available(TowerModel m) =>
        // UnityToSimulation.HasTowerInventory first consults the InGame UI.
        // In the menu, query the private solo inventory directly.
        (m.IsHero() || Game.Player.HasUnlockedTower(m.BaseId)) && Sim.GetTowerInventory(player).HasInventory(m);

    internal void VerifyHero()
    {
        var model = bridge.Model.GetHeroWithNameAndLevel(hero, 1);
        Require(model != null && model.BaseId == hero && model.IsHero() && Available(model),
            $"Private hero {hero} missing from inventory");
    }

    private object Stock(TowerModel m)
    {
        var remaining = bridge.GetTowerInventoryRemaining(m, player);
        return new { tower = m.BaseId, model = m.name, hero = m.IsHero(), available = Available(m),
            remaining = remaining >= int.MaxValue ? (float?)null : remaining,
            price = bridge.GetTowerCost(m, player), free = bridge.GetFreeTowerCount(m, player),
            m.range, radius = m.radius, areas = m.areaTypes?.Select(x => x.ToString()).ToArray() };
    }

    private object Placements(JsonElement j)
    {
        var m = Lookup(j);
        var values = j.GetProperty("points");
        Require(values.GetArrayLength() is > 0 and <= 256, "Expected 1 to 256 points");
        return new { m.BaseId, available = Available(m), cost = bridge.GetTowerCost(m, player),
            points = values.EnumerateArray().Select(Point).Select(p => new {
                p.x, p.y, valid = bridge.CanPlaceTowerAt(p, m, player, ObjectId.Invalid)
            }).ToArray() };
    }

    private object LegalSites(JsonElement j)
    {
        var rows = j.GetProperty("points");
        Require(rows.GetArrayLength() is > 0 and <= 256, "Expected 1 to 256 points");
        var points = rows.EnumerateArray().Select(Point).ToArray();
        var requested = j.GetProperty("towers");
        Require(requested.GetArrayLength() is > 0 and <= 64, "Expected 1 to 64 shop entries");
        var models = ShopModels().ToDictionary(m => m.BaseId);
        return requested.EnumerateArray().Select(key => models[key.GetString()!])
            .ToDictionary(m => m.BaseId, m => points.Select(p =>
                bridge.CanPlaceTowerAt(p, m, player, ObjectId.Invalid)).ToArray());
    }

    private sealed record Offer(int path, int tier, string name, float cost, bool unlocked, bool blocked, string reason);

    private IEnumerable<Offer> Offers(TowerToSimulation t)
    {
        if (t.Def.IsHero() || t.IsNotUpgradeable || t.Def.upgrades == null) yield break;
        foreach (var next in t.Def.upgrades)
        {
            var model = bridge.Model.GetUpgrade(next.upgrade);
            if (model == null || model.path is < 0 or > 2) continue;
            int path = model.path, tier = t.Def.tiers[path] + 1;
            bool blocked = t.IsUpgradeBlocked(path, tier, out string reason);
            yield return new Offer(path, tier, next.upgrade, t.GetUpgradeCost(path, tier, -1, false),
                Game.Player.HasUpgrade(next.upgrade), blocked, reason);
        }
    }

    private object TowerInfo(TowerToSimulation t)
    {
        var model = t.Def;
        var h = t.hero;
        var row = new { id = t.Id.Raw, tower = model.BaseId, model = model.name, t.owner,
            x = t.tower.Position.X, y = t.tower.Position.Y, model.range, tiers = model.tiers?.ToArray(),
            target = t.TargetType?.id, targets = model.targetTypes?.Select(x => x.id).ToArray(),
            t.worth, t.sellFor, t.damageDealt, t.pops, t.cashEarned,
            bank = model.BaseId == "BananaFarm" ? t.GetBankAmount() : 0,
            camo = t.tower.CanTargetCamo(), model.ignoreBlockers, model.isGlobalRange,
            canAim = t.TargetType?.isActionable, canSell = bridge.Model.gameMode != "Clicks" &&
                !t.IsSellingBlocked && !model.blockSelling && t.IsSelectable, stunned = t.IsStunned,
            hero = h == null ? null : new { h.level, h.maxLevel, h.relativeXp, h.relativeXpForNextLevel, h.costToLevelUp },
            upgrades = Offers(t).ToArray() };
        if (!t.IsParagon) return row;
        var result = JsonSerializer.SerializeToNode(row)!.AsObject();
        var paragon = t.tower.entity.GetBehavior<Il2CppAssets.Scripts.Simulation.Towers.Behaviors.ParagonTower>();
        result["paragonDegree"] = paragon.Degree;
        result["paragonPending"] = paragon.doSacrifice;
        result["cashInvestment"] = paragon.nonUpgradeCashInvestment;
        return result;
    }

    private object TowerDetail(TowerToSimulation t) => new {
        stats = TowerInfo(t),
        buffs = t.GetTowerBuffsFromSim().ToList().Select(b => new {
            name = b.buffIndicator?.buffName, b.canCurrentlyBuff, b.availableBuffCount, b.unavailableBuffCount
        }).ToArray(),
        attacks = t.tower.towerModel.GetAttackModels().Select(a => new {
            a.name, a.range, weapons = a.weapons?.Select(w => new {
                w.name, w.rate, projectile = w.projectile?.name, pierce = w.projectile?.pierce,
                damage = w.projectile?.GetDamageModel()?.damage
            }).ToArray()
        }).ToArray()
    };

    private object Rounds(JsonElement j)
    {
        var rounds = bridge.Model.roundSet.rounds;
        int start = Bounded(j, "start", 1, rounds.Length), count = Bounded(j, "count", 1, 20);
        return Enumerable.Range(start, Math.Min(count, rounds.Length - start + 1)).Select(n => new {
            round = n, groups = rounds[n-1].groups.Select(g => new { g.bloon, g.count, g.start, g.end }).ToArray()
        }).ToArray();
    }

    internal object State(bool compact = false)
    {
        var phase = Sim.gameLost ? "defeat" : Sim.gameWon ? "victory" : "playing";
        return new { phase, terminal = Sim.GameOver, active = Active, tick = Sim.time.elapsed,
            round = bridge.GetCurrentRound() + 1, frame = Active ? Sim.roundTime.elapsed - origin : 0,
            roundTick = Sim.roundTime.elapsed, startRound = Math.Max(1, bridge.Model.startRound),
            endRound = bridge.GetEndRound() + 1, player, map = bridge.GetMapName(), hero,
            mode = bridge.Model.gameMode, difficulty = bridge.GetDifficultyName(),
            lives = Math.Max(0, bridge.GetHealth()), shield = bridge.GetShield(),
            cash = bridge.GetCash(player), availableCash = bridge.GetAvailableCash(player),
            cashSpent = Sim.cashSpent.Value,
            towers = compact ? null : Towers().Select(TowerInfo).ToArray(),
            abilities = compact ? null : Abilities(false),
            bloons = compact ? null : BloonCounts() };
    }

    private void Tick()
    {
        long start = metrics == null ? 0 : NativeMetrics.Now;
        int before = Sim.time.elapsed;
        // IL2CPP can log an exception and return after incrementing the clock.
        // Require the matching Simulate postfix before accepting a tick.
        completedTick = false;
        stepping = this;
        try
        {
            long call = metrics == null ? 0 : NativeMetrics.Now;
            bridge.Simulate();
            if (metrics != null) metrics.Simulate += NativeMetrics.Now - call;
        }
        finally { stepping = null; }
        if (!completedTick) throw new InvalidOperationException($"Native tick {before} aborted. Check the game log.");
        // Match SimulationTests.RunRounds without accumulating rendering work.
        bridge.GetAudioTasks()?.Clear();
        bridge.GetThrowawayEffects()?.Clear();
        if (Sim.time.elapsed != before + 1)
            throw new InvalidOperationException("Native simulation clock failed to advance");
        if (metrics != null)
        {
            metrics.Tick += NativeMetrics.Now - start;
            metrics.Ticks++;
            if (recording != null) metrics.Recorded++;
        }
    }

    internal object Execute(string op, JsonElement request)
    {
        Check();
        var prev = current;
        current = this;
        try
        {
            var result = Run(op, request);
            if (metrics != null && (op is "act" or "trace" or "advance") && !Active)
                metrics.Boundary(Sim);
            return result;
        }
        finally
        {
            current = prev;
        }
    }

    private object Run(string op, JsonElement request)
    {
        bool compact = request.TryGetProperty("compact", out var c) && c.GetBoolean();
        switch (op)
        {
            case "state": return State(compact);
            case "shop": return ShopModels().Select(Stock).ToArray();
            case "placements": return Placements(request);
            case "sites": return LegalSites(request);
            case "tower_detail": return TowerDetail(Own(request));
            case "rounds": return Rounds(request);
            case "abilities": return Abilities(true);
            case "hero": return HeroInfo();
            case "bloons": return Bloons();
            case "projectiles": return Shots();
            case "objects": return Objects();
            case "trace": return Trace(Bounded(request, "ticks", 1, 1024));
            case "advance":
                int count = Bounded(request, "ticks", 1, 4096);
                bool untilIdle = request.TryGetProperty("untilIdle", out var stop) && stop.GetBoolean();
                for (int i = 0; i < count && !Sim.GameOver && (!untilIdle || Active); ++i) Tick();
                return State(compact);
            case "act":
                Require(!Sim.GameOver, "The simulation has ended");
                Act(request.GetProperty("action"));
                Check();
                if (request.TryGetProperty("ticks", out _))
                {
                    int limit = Bounded(request, "ticks", 1, 4096);
                    for (int i = 0; i < limit && Active; ++i) Tick();
                }
                return State(compact);
            default: throw new ArgumentException($"Unknown operation {op}");
        }
    }
}
