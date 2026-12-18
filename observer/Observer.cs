using System.Text.Json;
using BTD_Mod_Helper;
using BTD_Mod_Helper.Extensions;
using HarmonyLib;
using Il2CppAssets.Scripts.Models.Bloons;
using Il2CppAssets.Scripts.Models.Bloons.Behaviors;
using Il2CppAssets.Scripts.Models.Map.Spawners;
using Il2CppAssets.Scripts.Models.SimulationBehaviors;
using Il2CppAssets.Scripts.Models.Towers;
using Il2CppAssets.Scripts.Models.Towers.Behaviors.Emissions;
using Il2CppAssets.Scripts.Models.Towers.Filters;
using Il2CppAssets.Scripts.Models.Towers.Projectiles.Behaviors;
using Il2CppAssets.Scripts.Models.Towers.Weapons;
using Il2CppAssets.Scripts.Simulation;
using Il2CppAssets.Scripts.Simulation.Towers;
using Il2CppAssets.Scripts.Simulation.Towers.Weapons;
using Il2CppAssets.Scripts.Unity;
using Il2CppAssets.Scripts.Unity.Player;
using Il2CppAssets.Scripts.Unity.UI_New.InGame;
using Il2CppAssets.Scripts.Unity.UI_New.Popups;
using MelonLoader;
using MelonLoader.Utils;

[assembly: MelonInfo(typeof(Popcount.Observer), "Popcount Observer", "0.3.5", "Popcount")]
[assembly: MelonGame("Ninja Kiwi", "BloonsTD6")]

namespace Popcount;

public sealed class Observer : BloonsTD6Mod
{
    private static Observer? instance;
    private static InGame I => InGame.instance;
    private static Il2CppAssets.Scripts.Unity.Bridge.UnityToSimulation B => I.bridge;
    private static readonly string Root = Path.Combine(MelonEnvironment.UserDataDirectory, "Popcount");
    private string? session;
    private string? launch;
    private bool headless;
    private long startupUntil;
    private bool offlineTests;
    private bool continued;
    private Btd6Player? testPlayer;
    private (bool towers, bool upgrades, bool heroes) previous;
    private HeadlessHost? host;
    private Il2CppAssets.Scripts.Models.Map.MapModel? previousMap;
    private StreamWriter? frames;
    private StreamWriter? changes;
    private bool pending;
    private int? origin;
    private int round;
    private int count;

    public override void OnInitialize()
    {
        headless = File.Exists(Path.Combine(Root, "arm-headless"));
        var arm = Path.Combine(Root, headless ? "arm-headless" : "arm");
        if (!File.Exists(arm)) return;
        var rawChoice = headless ? File.ReadAllText(arm) : "";
        string choice = "";
        string? output = headless ? Environment.GetEnvironmentVariable("POPCOUNT_CAPTURE_DIR") : null;
        if (headless)
        {
            foreach (var raw in rawChoice.Split('\n'))
            {
                var line = raw.Trim();
                if (line.Length == 0) continue;
                if (line.StartsWith("dir=", StringComparison.Ordinal))
                    output = line["dir=".Length..].Trim();
                else if (choice.Length == 0)
                    choice = line;
            }
        }
        if (string.IsNullOrEmpty(output)) output = Root;
        if (!Path.IsPathFullyQualified(output) || !Directory.Exists(output) ||
            new DriveInfo(Path.GetPathRoot(output)!).DriveType != DriveType.Fixed)
            throw new InvalidOperationException("Expected an existing local capture directory");
        session = Path.Combine(output, Guid.NewGuid().ToString("N"));
        launch = session;
        Directory.CreateDirectory(session);
        File.Move(arm, Path.Combine(session, "armed"));
        if (headless)
        {
            HeadlessHost.InstallIsolation(HarmonyInstance);
            offlineTests = choice == "offline-tests";
            if (offlineTests || choice == "continue-online")
            {
                startupUntil = Environment.TickCount64 + 180_000;
                LoggerInstance.Msg($"Startup option for this launch: {choice}");
            }
        }
        instance = this;
        LoggerInstance.Msg("Armed for solo calibration");
    }

    private void Close()
    {
        pending = false;
        origin = null;
        var writer = frames;
        frames = null;
        var changeWriter = changes;
        changes = null;
        try { writer?.Dispose(); }
        finally { changeWriter?.Dispose(); }
    }

    private void Failed(Exception e)
    {
        try { Close(); } catch (IOException) { frames = null; }
        LoggerInstance.Error(e.ToString());
    }

    private void Begin()
    {
        try
        {
            Close();
            if (headless && session == null && launch != null && File.Exists(Path.Combine(launch, "arm-next")))
                session = launch;
            pending = session != null;
        }
        catch (Exception e) { Failed(e); }
    }

    public override void OnMatchStart() => Begin();
    public override void OnRestart() => Begin();
    public override void OnMatchEnd() { try { Close(); } catch (Exception e) { Failed(e); } }
    private void ReleaseHost()
    {
        var current = host;
        host = null;
        try { current?.Dispose(); }
        catch (Exception e) { LoggerInstance.Error(e.ToString()); }
    }

    public override void OnDeinitializeMelon() { EndOfflineTests(); ReleaseHost(); instance = null; OnMatchEnd(); }

    private static bool TestAccess(Btd6Player player) =>
        instance?.testPlayer?.Pointer == player.Pointer && Game.IsOfflineMode && I?.IsCoop != true;

    [HarmonyPatch(typeof(Btd6Player), nameof(Btd6Player.IsModeUnlocked))]
    private static class SoloMode
    {
        public static void Postfix(Btd6Player __instance, bool __3, ref bool __result)
        {
            if (!__3 && TestAccess(__instance)) __result = true;
        }
    }

    [HarmonyPatch(typeof(Btd6Player), nameof(Btd6Player.IsMapUnlocked))]
    private static class SoloMap
    {
        public static void Postfix(Btd6Player __instance, ref bool __result)
        {
            if (TestAccess(__instance)) __result = true;
        }
    }

    private void EndOfflineTests()
    {
        previousMap = null;
        offlineTests = false;
        var player = testPlayer;
        testPlayer = null;
        if (player == null) return;
        (player.debugUnlockAllTowers, player.debugUnlockAllUpgrades, player.debugUnlockAllHeroes) = previous;
        LoggerInstance.Msg("Restored player debug flags");
    }

    // End private work before gameplay starts using the shared engine factories.
    [HarmonyPatch(typeof(Il2CppAssets.Scripts.Unity.UI_New.UI), "LoadGame")]
    private static class BeforeLoad
    {
        public static void Prefix() => instance?.ReleaseHost();
    }

    [HarmonyPatch(typeof(Simulation), nameof(Simulation.Initialise))]
    private static class BeforeSimulation
    {
        public static void Prefix()
        {
            if (!HeadlessHost.IsPrivate) instance?.ReleaseHost();
        }
    }

    // Main.PlayerLoadTasks waits for ModdingPopupChoice. Use the same
    // button as the player after ModdingPopup.OnEnable enables it.
    private void PollStartup()
    {
        if (Environment.TickCount64 >= startupUntil || (!offlineTests && Game.IsOfflineMode) || I != null)
        {
            startupUntil = 0;
            return;
        }
        if (Il2CppAssets.Scripts.Unity.Menu.MenuManager.instance?.GetCurrentMenuName() is "MainMenuUi" or "MainMenu")
        {
            startupUntil = 0;
            if (!offlineTests) return;
            if (!Game.IsOfflineMode) Game.EnableOfflineMode();
            if (!Game.IsOfflineMode) throw new InvalidOperationException("Offline mode unavailable");
            var player = Game.Player ?? throw new InvalidOperationException("Missing solo player");
            previous = (player.debugUnlockAllTowers, player.debugUnlockAllUpgrades, player.debugUnlockAllHeroes);
            testPlayer = player;
            player.debugUnlockAllTowers = player.debugUnlockAllUpgrades = player.debugUnlockAllHeroes = true;
            LoggerInstance.Msg("Offline mode confirmed. Solo test maps, modes, towers, upgrades and heroes enabled");
            return;
        }
        if (continued) return;
        var screen = PopupScreen.instance;
        if (screen == null || !screen.TryGetActivePopup(out var active) || active == null || !active.IsActive) return;
        var popup = active.TryCast<ModdingPopup>();
        if (popup == null || !popup.hasLinkAccount) return;
        var button = popup.continueBtn;
        if (button == null || !button.isActiveAndEnabled || !button.IsInteractable()) return;
        if (offlineTests)
        {
            if (!Game.IsOfflineMode) Game.EnableOfflineMode();
            if (!Game.IsOfflineMode) throw new InvalidOperationException("Offline mode unavailable");
        }
        else startupUntil = 0;
        continued = true;
        button.onClick.Invoke();
        LoggerInstance.Msg($"Selected Continue on the startup modding warning. Offline={Game.IsOfflineMode}");
    }

    public override void OnUpdate()
    {
        if (testPlayer != null && (!Game.IsOfflineMode || Game.Player?.Pointer != testPlayer.Pointer || I?.IsCoop == true))
            EndOfflineTests();
        if (startupUntil != 0)
        {
            try { PollStartup(); }
            catch (Exception e)
            {
                startupUntil = 0;
                EndOfflineTests();
                LoggerInstance.Warning("Review the startup prompt manually: " + e.Message);
            }
        }
        try { host?.Poll(); }
        catch (Exception e) { ReleaseHost(); LoggerInstance.Error(e.ToString()); }
        if (!pending) return;
        try
        {
            if (I == null || I.bridge == null || B.Simulation == null || B.Simulation.Map == null) return;
            pending = false;
            if (I.IsCoop) return;
            var next = Path.Combine(session!, "arm-next");
            Il2CppAssets.Scripts.Models.Map.MapModel? geometry = null;
            if (File.Exists(next))
            {
                var lines = File.ReadAllLines(next);
                File.Delete(next);
                if (lines.Length == 0 || lines[0].Trim() != B.GetMapName()) { session = null; return; }
                if (lines.Length > 1)
                {
                    if (!offlineTests || !Game.IsOfflineMode || previousMap == null ||
                        lines.Length != 2 || lines[1].Trim() != "geometry=" + previousMap.mapName)
                        throw new InvalidOperationException("Expected the preceding offline template's map");
                    geometry = previousMap;
                }
            }
            string folder = Path.Combine(session!, Guid.NewGuid().ToString("N"));
            session = null;
            Directory.CreateDirectory(folder);
            if (headless)
            {
                try
                {
                    host = new HeadlessHost(folder, I, geometry);
                    previousMap = offlineTests && geometry == null ? host.Map : null;
                }
                catch (Exception e) { LoggerInstance.Error(e.ToString()); }
            }
            var json = JsonSerializer.Serialize(Models());
            File.WriteAllText(Path.Combine(folder, "models.tmp"), json);
            File.Move(Path.Combine(folder, "models.tmp"), Path.Combine(folder, "models.json"));
            frames = new StreamWriter(File.Open(Path.Combine(folder, "frames.jsonl"), FileMode.CreateNew,
                                                FileAccess.Write, FileShare.Read));
            changes = new StreamWriter(File.Open(Path.Combine(folder, "changes.jsonl"), FileMode.CreateNew,
                                                 FileAccess.Write, FileShare.Read)) { AutoFlush = true };
            count = 0;
            LoggerInstance.Msg("Recording solo simulation in " + folder);
        }
        catch (Exception e) { Failed(e); }
    }

    private static object Layer(BloonModel b)
    {
        var children = b.behaviors?.Select(x => x?.TryCast<SpawnChildrenModel>())
            .FirstOrDefault(x => x != null)?.children?.ToArray();
        var grow = b.behaviors?.Select(x => x?.TryCast<GrowModel>()).FirstOrDefault(x => x != null);
        return new {
            b.name, b.id, b.baseId, b.speed, b.speedFrames, b.radius, b.maxHealth, b.danger,
            b.leakDamage, b.leakDamageSet, b.leakDamageMultiplier, b.isGrow, b.isFortified,
            b.isCamo, b.isMoab, b.isBoss, b.isInvulnerable, b.distributeDamageToChildren,
            properties = (int)b.bloonProperties, tags = b.tags?.ToArray(), children,
            growRate = grow?.rate, growTo = grow?.growToId,
            behaviors = b.behaviors?.Select(x => x?.GetIl2CppType().Name).ToArray()
        };
    }

    private static object WeaponInfo(WeaponModel w)
    {
        var p = w.projectile;
        var travel = p?.behaviors?.Select(x => x?.TryCast<TravelStraitModel>()).FirstOrDefault(x => x != null);
        var damage = p?.GetDamageModel();
        var arc = w.emission?.TryCast<ArcEmissionModel>();
        return new {
            w.name, w.rate, w.rateFrames, w.animationOffsetFrames, w.startInCooldown,
            w.customStartCooldownFrames, w.ejectX, w.ejectY, w.ejectZ, w.fireWithoutTarget,
            emission = w.emission?.GetIl2CppType().Name, arcCount = arc?.count,
            angle = arc?.angle, offset = arc?.offsetStart, slice = arc?.sliceSize,
            projectile = p?.name, radius = p?.radius, pierce = p?.pierce,
            pointCollision = p?.usePointCollisionWithBloons, interval = p?.checkCollisionIntervalFrames,
            projectileSpeed = travel?.Speed, speedFrames = travel?.speedFrames, lifespanFrames = travel?.lifespanFrames,
            damage = damage?.damage, distribute = damage?.distributeToChildren,
            maxDamage = damage?.maxDamage, ignoreMultipliers = damage?.ignoreDamageMultipliers,
            modifiers = p?.behaviors?.Select(x => x?.TryCast<DamageModifierForTagModel>())
                .Where(x => x != null).Select(x => new {
                    tags = x!.tags?.ToArray(), x.damageMultiplier, x.damageAddative, x.mustIncludeAllTags,
                    x.applyOverMaxDamage, x.ignoreTag
                }).ToArray(),
            immune = (int?)damage?.immuneBloonProperties, passImmune = damage?.ignoreImmunityDestroy,
            filters = p?.filters?.Select(x => x?.GetIl2CppType().Name).ToArray(),
            invisible = p?.filters?.Select(x => x?.TryCast<FilterInvisibleModel>())
                .FirstOrDefault(x => x != null)?.isActive,
            behaviors = p?.behaviors?.Select(x => x?.GetIl2CppType().Name).ToArray(),
            weaponBehaviors = w.behaviors?.Select(x => x?.GetIl2CppType().Name).ToArray()
        };
    }

    private static object TowerInfo(TowerModel t) => new {
        t.name, t.BaseId, t.range, t.radius, t.cost, t.tier, tiers = t.tiers?.ToArray(),
        t.isGlobalRange, t.ignoreBlockers, t.blockSelling,
        targets = t.targetTypes?.Select(x => x.id).ToArray(),
        upgrades = t.upgrades?.Select(next => {
            var u = B.Model.GetUpgrade(next.upgrade);
            return new { next.upgrade, next.tower, cost = u?.cost, path = u?.path, unlocked = Game.Player.HasUpgrade(next.upgrade) };
        }).ToArray(),
        attacks = t.GetAttackModels().Select(a => new {
            a.name, a.range, a.offsetX, a.offsetY, a.attackThroughWalls, a.framesBeforeRetarget,
            behaviors = a.behaviors?.Select(x => x?.GetIl2CppType().Name).ToArray(),
            weapons = a.weapons?.Select(WeaponInfo).ToArray()
        }).ToArray()
    };

    private static object Models()
    {
        var m = B.Model;
        var sim = B.Simulation;
        var splitter = sim.Map.spawner.spawnJunction.SplitterModel;
        var alt = splitter?.TryCast<AlternateRoundSplitterModel>();
        var paths = sim.Map.pathManager.paths.ToList().Select(p => new {
            p.def.pathId, length = p.Length, p.spawnDist, p.leakDist, p.isActive, p.isHidden,
            entrance = p.entryRouter != null, exit = p.exitRouter != null,
            samples = p.pointInfos?.Select(q => new [] { q.point.x, q.point.y }).ToArray()
        }).ToArray();
        var layers = m.bloons.Where(b => b != null && !b.isBoss).Select(Layer).ToArray();
        var towers = new List<object>();
        var errors = new List<string>();
        foreach (var t in m.towers)
        {
            if (t == null || t.isSubTower || t.IsHero()) continue;
            try { towers.Add(TowerInfo(t)); }
            catch (Exception e) { errors.Add(t.name + " " + e.Message); }
        }
        var bonus = m.behaviors.Select(x => x?.TryCast<BonusCashPerRoundModel>())
            .Where(x => x != null).ToArray();
        var prep = m.behaviors.Select(x => x?.TryCast<PreGamePrepModel>()).FirstOrDefault(x => x != null);
        var spikes = prep?.projectileModel;
        var hit = spikes?.GetDamageModel();
        var clear = spikes?.behaviors?.Select(x => x?.TryCast<ClearHitBloonsModel>()).FirstOrDefault(x => x != null);
        return new {
            schema = 1, version = UnityEngine.Application.version, map = B.GetMapName(), seed = m.randomSeed,
            roundBonus = Enumerable.Range(0, Math.Min(m.roundSet.rounds.Length, 200))
                .Select(n => bonus.Sum(x => x!.GetCashForRound(n))).ToArray(),
            doubleCash = sim.GetCashManager(B.GetInputId())?.doubleCash,
            prep = spikes == null ? null : new { fromExit = prep!.distFromEdgeOfMap, spikes.radius,
                spikes.pierce, damage = hit?.damage, immune = (int?)hit?.immuneBloonProperties,
                clearHits = clear?.intervalFrames },
            difficulty = B.GetDifficultyName(), mode = m.gameMode, startRound = B.GetCurrentRound() + 1,
            endRound = B.GetEndRound() + 1, m.sellMultiplier, m.sellValueMultiplier,
            m.map.mapWideBloonSpeed, tick = sim.time.elapsed,
            splitter = splitter?.GetIl2CppType().Name, order = splitter?.paths?.ToArray(),
            roundsPerPath = alt?.roundsPerPath, currentRoundOffset = alt?.currentRoundOffset,
            doesNotLoop = alt?.doesNotLoop, paths, layers, towers, errors,
            income = Enumerable.Range(0, Math.Min(m.roundSet.rounds.Length, 200))
                .Select(n => sim.GetIncomeMultiplierForRound(n)).ToArray()
        };
    }

    private void Record(object data)
    {
        if (frames == null) return;
        if (++count > 100000 || frames.BaseStream.Position > 256L * 1024 * 1024)
        {
            frames.WriteLine("{\"event\":\"limit\"}");
            Close();
            return;
        }
        frames.WriteLine(JsonSerializer.Serialize(data));
        if (count % 60 == 0) frames.Flush();
    }

    public override void OnRoundStart()
    {
        if (frames == null) return;
        try
        {
            origin = B.Simulation.time.elapsed;
            round = B.GetCurrentRound() + 1;
            Record(new { kind = "start", round, tick = origin });
        }
        catch (Exception e) { Failed(e); }
    }

    // The pipe acknowledgement can arrive several ticks after an action.
    // Record the actual model mutation time independently of the controller.
    private void Change(string op, Tower tower)
    {
        if (changes == null || HeadlessHost.IsPrivate) return;
        try
        {
            changes.WriteLine(JsonSerializer.Serialize(new { op, id = tower.Id.Raw,
                tick = B.Simulation.time.elapsed, round = B.GetCurrentRound() + 1, tower.towerModel.name }));
        }
        catch (Exception e) { Failed(e); }
    }

    public override void OnTowerPlaced(Tower tower) => Change("place", tower);
    public override void OnTowerUpgraded(Tower tower, string upgrade, TowerModel model) => Change("upgrade", tower);
    public override void OnTowerSold(Tower tower, float amount) => Change("sell", tower);

    public override void OnWeaponFire(Weapon weapon)
    {
        if (frames == null || origin == null) return;
        try
        {
            Record(new { kind = "fire", round, tick = B.Simulation.time.elapsed,
                         weapon.weaponModel.name, weapon.lastEmission, weapon.RateFrames,
                         weapon.animationOffsetFrames, weapon.animationStartedAt });
        }
        catch (Exception e) { Failed(e); }
    }

    private void End(string kind)
    {
        if (frames == null) return;
        try
        {
            Record(new { kind, round, tick = B.Simulation.time.elapsed, lives = B.GetHealth(),
                         shield = B.GetShield(), cash = B.GetCash(B.GetInputId()) });
            origin = null;
            frames?.Flush();
        }
        catch (Exception e) { Failed(e); }
    }

    public override void OnRoundEnd() => End("end");
    public override void OnDefeat() => End("defeat");
    public override void OnVictory() => End("victory");

    private void Sample(Simulation sim)
    {
        if (frames == null || origin == null || sim.Pointer != B.Simulation.Pointer) return;
        var tick = sim.time.elapsed;
        Record(new {
            kind = "frame", round, tick, frame = tick - origin, lives = B.GetHealth(), shield = B.GetShield(),
            cash = B.GetCash(B.GetInputId()),
            bloons = I.GetBloons().Select(b => new { id = b.Id.Raw, name = b.bloonModel.name,
                hp = b.Health, distance = b.DistanceTraveled, path = b.path?.def?.pathId,
                x = b.Position.X, y = b.Position.Y, leak = b.GetModifiedTotalLeakDamage() }).ToArray(),
            shots = I.GetProjectiles().Select(p => new { id = p.Id.Raw, tower = p.EmittedByTowerId.Raw,
                p.projectileModel.name, p.pierce, x = p.Position.X, y = p.Position.Y }).ToArray()
        });
    }

    [HarmonyPatch(typeof(Simulation), nameof(Simulation.Simulate))]
    private static class AfterTick
    {
        public static void Postfix(Simulation __instance)
        {
            if (HeadlessHost.IsPrivate) { NativeGame.Completed(__instance); return; }
            if (instance?.origin == null) return;
            try { instance.Sample(__instance); }
            catch (Exception e) { instance.Failed(e); }
        }
    }

    [HarmonyPatch(typeof(Weapon), "SpawnDart")]
    private static class AfterPrivateShot
    {
        public static void Postfix(Weapon __instance)
        {
            if (HeadlessHost.IsPrivate) NativeGame.Fire(__instance);
        }
    }
}
