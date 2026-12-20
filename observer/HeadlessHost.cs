using System.Text.Json;
using BTD_Mod_Helper;
using HarmonyLib;
using Il2CppAssets.Scripts.Data.Skins;
using Il2CppAssets.Scripts.Models;
using Il2CppAssets.Scripts.Models.Towers.Projectiles;
using Il2CppAssets.Scripts.Unity.Bridge;
using Il2CppAssets.Scripts.Unity.Menu;
using Il2CppAssets.Scripts.Unity.UI_New.InGame;
using Il2CppAssets.Scripts.Unity.UI_New.Popups;

namespace Popcount;

// Commands run only on the Unity update thread at the main menu. In particular,
// FactoryFactory has static entity pools. Never construct a sibling during play.
internal sealed class HeadlessHost : IDisposable
{
    [ThreadStatic] private static bool privateCall;
    internal static bool IsPrivate => privateCall;
    private readonly string directory;
    private readonly string id = Guid.NewGuid().ToString("N");
    private readonly GameModel template;
    private readonly string hero;
    private readonly string[] acquiredKnowledge;
    private readonly bool doubleCash;
    private readonly object expected;
    private NativeGame? game;
    private NativeMetrics? metrics;
    private int next;
    private bool atMenu;
    private bool disposed;
    private bool offlineOnly;
    private long lastPoll;

    // This snapshot never leaves the host. Reading counts is independent of
    // the clone's stock and cannot grant or spend a player's powers.
    private static Dictionary<string, int> PlayerPowers()
    {
        var result = new Dictionary<string, int>(StringComparer.Ordinal);
        foreach (var pair in Il2CppAssets.Scripts.Unity.Game.Player.Data.powers)
            result.Add(pair.Key, pair.Value.ValueInt);
        return result;
    }

    private void VerifyProfile(Dictionary<string, int> before)
    {
        var data = Il2CppAssets.Scripts.Unity.Game.Player.Data;
        if (data.acquiredKnowledge.Count != acquiredKnowledge.Length ||
            acquiredKnowledge.Any(id => !data.acquiredKnowledge.Contains(id)) ||
            data.powers.Count != before.Count ||
            before.Any(p => !data.powers.ContainsKey(p.Key) || data.powers[p.Key].ValueInt != p.Value))
            throw new InvalidOperationException("Player knowledge or power inventory changed");
    }

    // Mod Helper emits parameterless round and result events for every simulation.
    // Suppress duplicate client notifications only inside a synchronous private call.
    private static bool DeliverGameEvent() => !privateCall;

    // The menu has cleared CosmeticHelper.orgPowerModels. Keep the native
    // clone step (58.2, 139a3e0), using the private model without skin swaps.
    private static bool PowerCosmetic(ProjectileModel __0, ref ProjectileModel __result)
    {
        if (!privateCall) return true;
        __result = __0.Clone().Cast<ProjectileModel>();
        return false;
    }

    // Hero placement queries the menu-cleared skin table during Act, outside Tick.
    private static bool PrivateTowerSkin(ref SkinData? __result)
    {
        if (!IsPrivate) return true;
        __result = null;
        return false;
    }

    // Headless clones have no live UI analytics tracker; suppress only during private calls.
    private static bool PrivatePowerAnalytics() => !privateCall;

    internal static void InstallIsolation(HarmonyLib.Harmony harmony)
    {
        var dispatch = AccessTools.Method(typeof(ModHelper), "PerformHook",
            new [] { typeof(Action<BloonsTD6Mod>) }) ?? throw new MissingMethodException("ModHelper.PerformHook");
        harmony.Patch(dispatch, prefix: new HarmonyMethod(typeof(HeadlessHost), nameof(DeliverGameEvent)));
        var cosmetic = AccessTools.Method(typeof(CosmeticHelper),
            nameof(CosmeticHelper.ApplyAssetChangesToPowerProjectileModel)) ??
            throw new MissingMethodException("CosmeticHelper.ApplyAssetChangesToPowerProjectileModel");
        harmony.Patch(cosmetic, prefix: new HarmonyMethod(typeof(HeadlessHost), nameof(PowerCosmetic)));
        var skin = AccessTools.Method(typeof(CosmeticHelper), nameof(CosmeticHelper.GetCosmeticsFromTowerModel),
            new [] { typeof(string), typeof(int) }) ??
            throw new MissingMethodException("CosmeticHelper.GetCosmeticsFromTowerModel");
        harmony.Patch(skin, prefix: new HarmonyMethod(typeof(HeadlessHost), nameof(PrivateTowerSkin)));
        var bloon = AccessTools.Method(typeof(CosmeticHelper), nameof(CosmeticHelper.GetBloonModel)) ??
            throw new MissingMethodException("CosmeticHelper.GetBloonModel");
        harmony.Patch(bloon, prefix: new HarmonyMethod(typeof(NativeGame), nameof(NativeGame.PrivateBloon)));
        var powerAnalytics = AccessTools.Method(typeof(Il2CppAssets.Scripts.Simulation.Tracking.AnalyticsTrackerSim),
            nameof(Il2CppAssets.Scripts.Simulation.Tracking.AnalyticsTrackerSim.OnPowerActive)) ??
            throw new MissingMethodException("AnalyticsTrackerSim.OnPowerActive");
        harmony.Patch(powerAnalytics, prefix: new HarmonyMethod(typeof(HeadlessHost), nameof(PrivatePowerAnalytics)));
    }

    internal Il2CppAssets.Scripts.Models.Map.MapModel Map => template.map;
    private readonly string? rulesMap;

    internal HeadlessHost(string folder, InGame source, Il2CppAssets.Scripts.Models.Map.MapModel? geometry = null)
    {
        var live = source.bridge;
        if (source.IsCoop || live.Model.isLoadedFromSave || live.Model.gameType != GameType.Standard ||
            live.Simulation.AreRoundsActive() || live.Simulation.GameOver ||
            live.GetCurrentRound() + 1 != Math.Max(1, live.Model.startRound))
            throw new InvalidOperationException("Expected a fresh, idle solo standard match");
        directory = folder;
        hero = source.SelectedHero;
        doubleCash = live.Simulation.GetCashManager(live.GetInputId()).doubleCash;
        expected = NativeGame.Boundary(live, hero);
        var knowledge = new List<string>();
        foreach (var key in Il2CppAssets.Scripts.Unity.Game.Player.Data.acquiredKnowledge) knowledge.Add(key);
        knowledge.Sort(StringComparer.Ordinal);
        acquiredKnowledge = knowledge.ToArray();
        template = ClonedGame.Copy(live.Model);
        if (geometry != null)
        {
            RequireOffline();
            if (geometry.mapDifficulty != template.map.mapDifficulty || template.reverseMode)
                throw new InvalidOperationException("Expected equal map difficulty and a forward route");
            rulesMap = template.map.mapName;
            template.map = ClonedGame.CopyMap(geometry);
            var boundary = JsonSerializer.SerializeToNode(expected)!.AsObject();
            boundary["map"] = template.map.mapName;
            expected = boundary;
        }
        Publish("captured");
    }

    private void Write(string name, object data)
    {
        var output = Path.Combine(directory, name);
        var temp = output + ".tmp";
        var start = NativeMetrics.Now;
        var bytes = JsonSerializer.SerializeToUtf8Bytes(data);
        var encoded = NativeMetrics.Now;
        File.WriteAllBytes(temp, bytes);
        // A Windows reader may briefly hold the previous response without
        // delete sharing. Retry only publication, never the simulation command.
        for (int attempt = 0; ; attempt++)
        {
            try
            {
                File.Move(temp, output, true);
                break;
            }
            catch (Exception ex) when (OperatingSystem.IsWindows() && attempt < 4 &&
                ex is IOException or UnauthorizedAccessException && (ex.HResult & 0xffff) is 5 or 32 or 33)
            {
                System.Threading.Thread.Sleep(5 << attempt);
            }
        }
        if (metrics is { } m)
        {
            m.Serialize += encoded - start;
            m.Write += NativeMetrics.Now - encoded;
            m.Bytes += bytes.Length;
        }
    }

    private void Publish(string status) => Write("host.json", new {
        schema = 1, eventVersion = 2, childVersion = 1, profileVersion = 1, seedVersion = 1, probeVersion = 1, maxPage = 1024, session = id, next, status, process = Environment.ProcessId,
        version = UnityEngine.Application.version, map = template.map.mapName,
        heroVersion = 1, bossVersion = 1, knowledgeVersion = 1, acquiredKnowledge,
        mode = template.gameMode, hero, seed = template.randomSeed, doubleCash, expected, rulesMap
    });

    private static bool MenuReady()
    {
        var menu = MenuManager.instance;
        return (InGame.instance == null || InGame.instance.bridge == null) &&
               menu != null && menu.GetCurrentMenuName() is "MainMenu" or "MainMenuUi" &&
               (PopupScreen.instance == null || !PopupScreen.instance.IsPopupActiveOrLoading());
    }

    internal void Poll()
    {
        if (disposed || Environment.TickCount64 - lastPoll < 5) return;
        lastPoll = Environment.TickCount64;
        if (!MenuReady()) return;
        if (!atMenu)
        {
            atMenu = true;
            Publish("ready");
        }
        string path = Path.Combine(directory, "request.json");
        if (!File.Exists(path)) return;
        string token = "";
        object response;
        try
        {
            if (new FileInfo(path).Length > 262144) throw new ArgumentException("Command too large");
            string json;
            try { json = File.ReadAllText(path); }
            catch (IOException ex) when ((ex.HResult & 0xffff) is 32 or 33)
            {
                // Windows may still hold the publisher's rename handle.
                // Leave the unparsed request in place for the next poll.
                return;
            }
            using var document = JsonDocument.Parse(json, new JsonDocumentOptions { MaxDepth = 16 });
            var request = document.RootElement;
            token = request.GetProperty("token").GetString() ?? "";
            if (token.Length != 32 || request.GetProperty("schema").GetInt32() != 1 ||
                request.GetProperty("session").GetString() != id || request.GetProperty("seq").GetInt32() != next)
                throw new ArgumentException("Stale session, command number or token");
            next++;
            privateCall = true;
            var start = NativeMetrics.Now;
            int before = metrics?.Ticks ?? 0;
            var op = request.GetProperty("op").GetString();
            var guarded = (op == "reset" && request.TryGetProperty("knowledge", out _)) ||
                (op == "act" && request.GetProperty("action").GetProperty("op").GetString() is "power" or "link" or "ambush");
            if (guarded)
            {
                RequireOffline();
                offlineOnly = true;
            }
            var powers = guarded ? PlayerPowers() : null;
            object result;
            try { result = Dispatch(request); }
            finally { if (powers != null) VerifyProfile(powers); }
            if (metrics is { } m)
            {
                m.Dispatch += NativeMetrics.Now - start;
                m.Requests++;
                m.MaxBatch = Math.Max(m.MaxBatch, m.Ticks - before);
            }
            if (!MenuReady()) throw new InvalidOperationException("Menu changed inside a simulation step");
            response = new { token, session = id, next, result };
        }
        catch (Exception error)
        {
            // A failed action can have partially executed. Only reset is safe.
            if (privateCall) Release();
            response = new { token, session = id, next, error = error.ToString() };
        }
        finally { privateCall = false; }
        // The absence of request.json is the final acknowledgement. A reader
        // must never observe the previous response while this one is publishing.
        Write("response.json", response);
        Publish("ready");
        File.Delete(path);
    }

    private object Dispatch(JsonElement request)
    {
        string op = request.GetProperty("op").GetString() ?? "";
        if (op == "release")
        {
            Release();
            return new { released = true };
        }
        if (op == "reset")
        {
            Release();
            bool overrideKnowledge = request.TryGetProperty("knowledge", out var knowledge);
            offlineOnly = overrideKnowledge || rulesMap != null || request.TryGetProperty("hero", out _) ||
                request.TryGetProperty("boss", out _) || request.TryGetProperty("elite", out _);
            if (offlineOnly) RequireOffline();
            if (request.TryGetProperty("profile", out var profile) && profile.GetBoolean())
            {
                RequireOffline();
                metrics = new NativeMetrics();
            }
            int? seed = null;
            var boundary = JsonSerializer.SerializeToNode(expected)!.AsObject();
            var activeHero = hero;
            if (request.TryGetProperty("hero", out var requestedHero))
            {
                activeHero = requestedHero.GetString() ?? "";
                if (string.IsNullOrWhiteSpace(activeHero)) throw new ArgumentException("Expected a hero base ID");
                boundary["hero"] = activeHero;
            }
            ClonedGame.Boss? boss = null;
            if (request.TryGetProperty("boss", out var requestedBoss))
            {
                var family = requestedBoss.GetString();
                if (family == null || !Enum.GetNames<Il2CppAssets.Scripts.Data.Boss.BossType>().Contains(family))
                    throw new ArgumentException("Unknown boss family");
                boss = new(family, request.TryGetProperty("elite", out var elite) && elite.GetBoolean());
                boundary["endRound"] = ClonedGame.Boss.Last;
            }
            else if (request.TryGetProperty("elite", out _)) throw new ArgumentException("Expected a boss family");
            if (request.TryGetProperty("seed", out var requestedSeed))
            {
                RequireOffline();
                seed = requestedSeed.GetInt32();
                // Only the new private model changes. Keep the captured
                // template and validate every other boundary field.
                boundary["seed"] = seed.Value;
            }
            ClonedGame.Probe? probe = null;
            if (request.TryGetProperty("probe", out var requestedProbe))
            {
                RequireOffline();
                var p = requestedProbe.Deserialize<ClonedGame.Probe>();
                if (p.first < 1 || p.last < p.first || p.last > 9999 ||
                    p.cash is < 0 or > 16777216 || p.lives is < 1 or > 16777216)
                    throw new ArgumentException("Invalid private probe");
                probe = p;
                boundary["round"] = p.first;
                boundary["endRound"] = p.last;
                boundary["cash"] = p.cash;
                boundary["lives"] = p.lives;
            }
            var start = NativeMetrics.Now;
            string[] active = Array.Empty<string>();
            var resolved = overrideKnowledge ? ClonedGame.WithKnowledge(template, knowledge, out active) : ClonedGame.Copy(template);
            if (overrideKnowledge)
            {
                if (probe == null)
                {
                    boundary["cash"] = resolved.cash;
                    boundary["lives"] = resolved.startingHealth;
                }
                boundary["shield"] = resolved.startingShield;
            }
            var expectedBoundary = boundary.ToJsonString();
            var bridge = ClonedGame.Create(resolved, activeHero, doubleCash, seed, probe, boss);
            game = new NativeGame(bridge, activeHero, metrics);
            if (overrideKnowledge || request.TryGetProperty("hero", out _)) game.VerifyHero();
            if (metrics != null)
            {
                metrics.Init = NativeMetrics.Now - start;
                metrics.Initial(bridge.Simulation);
            }
            var actual = NativeGame.Boundary(bridge, activeHero);
            if (JsonSerializer.Serialize(actual) != expectedBoundary)
                throw new InvalidOperationException("Initial state mismatch. Observed " +
                    expectedBoundary + " headless " + JsonSerializer.Serialize(actual));
            if (!overrideKnowledge) return game.State();
            var state = JsonSerializer.SerializeToNode(game.State())!.AsObject();
            state["knowledge"] = JsonSerializer.SerializeToNode(active);
            return state;
        }
        if (game == null) throw new InvalidOperationException("Reset the private simulation first");
        if (offlineOnly) RequireOffline();
        if (metrics is { } m)
        {
            RequireOffline();
            if (op == "metrics") return m.Snapshot();
        }
        return game.Execute(op, request);
    }

    private static void RequireOffline()
    {
        if (!Il2CppAssets.Scripts.Unity.Game.IsOfflineMode)
            throw new InvalidOperationException("Private overrides and profiling require offline mode");
    }

    private void Release()
    {
        var old = game;
        offlineOnly = false;
        metrics = null;
        game = null;
        old?.Dispose();
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        privateCall = true;
        try { Release(); }
        finally { privateCall = false; }
        Publish("closed");
    }
}
