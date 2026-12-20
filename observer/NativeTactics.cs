using System.Text.Json;
using BTD_Mod_Helper.Extensions;
using Il2CppAssets.Scripts;
using Il2CppAssets.Scripts.Models.Towers;
using Il2CppAssets.Scripts.Simulation.Corvus.TowerManager;
using Il2CppAssets.Scripts.Unity.Bridge;
using Il2CppInterop.Runtime.InteropTypes.Arrays;
using TechBotLink = Il2CppAssets.Scripts.Simulation.Towers.Behaviors.Abilities.Behaviors.TechBotLink;
using AbilityInput = Il2CppAssets.Scripts.Simulation.Towers.Behaviors.Abilities.CustomInputData;
using Point2 = Il2CppAssets.Scripts.Simulation.SMath.Vector2;

namespace Popcount;

internal sealed partial class NativeGame
{
    private IEnumerable<AbilityToSimulation> AllAbilities() => bridge.GetAllAbilities(player, false).ToList();

    private bool Usable(AbilityToSimulation a) => !Sim.GameOver && a.IsReady && a.IsEnabled &&
        !a.IsPassive && a.CanUseAbility() && (Active || a.model.canActivateBetweenRounds) &&
        (a.model.livesCost <= 0 || bridge.GetHealth() > a.model.livesCost);

    private static ObjectId[]? TowerTargets(Il2CppSystem.Object? input)
    {
        if (input == null) return null;
        return (input.TryCast<OverclockCIData>()?.validTowerIds ??
            input.TryCast<BloodSacrificeCIData>()?.validTowerIds ??
            input.TryCast<DoorGunnerCIData>()?.validTowerIds ??
            input.TryCast<RedeployCIData>()?.validTowerIds)?.ToArray();
    }

    private static int? RequiredPoints(Il2CppSystem.Object? input) =>
        input?.TryCast<SelectTargetCIData>()?.numberOfPoints ??
        input?.TryCast<AmbushTechCIData>()?.numberOfPoints ??
        (input?.TryCast<DeployCIData>() != null || input?.TryCast<RepositionTowerCIData>() != null ||
         input?.TryCast<RedeployCIData>() != null ? 1 : null);

    private object Abilities(bool detailed) => AllAbilities().Select(a => {
        var input = a.GetCustomInputClass();
        var args = !detailed || string.IsNullOrEmpty(input) ? null : a.GetCustomInputData();
        var target = args?.TryCast<SelectTargetCIData>();
        var deploy = args?.TryCast<DeployCIData>();
        return new { id = a.ability.Id.Raw, tower = a.TowerId.Raw, name = a.model.displayName,
            ready = a.IsReady, a.model.addedViaUpgrade, a.model.canActivateBetweenRounds,
            a.model.livesCost, enabled = a.IsEnabled, active = a.IsActive, passive = a.IsPassive,
            usable = Usable(a), remaining = a.CooldownRemaining, cooldown = a.CooldownTotal,
            charges = a.CurrentAdditionalCharges, input, validTowers = TowerTargets(args)?.Select(t => t.Raw).ToArray(),
            points = RequiredPoints(args), range = target?.withinRange ?? deploy?.withinRange,
            pathRange = target?.pathSegmentRange, deployment = deploy?.towerModelToDeploy?.name,
            redeploy = args?.TryCast<RedeployCIData>() != null };
    }).ToArray();

    private static Point2[] GetPoints(JsonElement j)
    {
        if (j.TryGetProperty("points", out var rows))
        {
            Require(rows.GetArrayLength() is >= 1 and <= 8, "Supply 1 to 8 target points");
            return rows.EnumerateArray().Select(Point).Select(p => new Point2(p.x, p.y)).ToArray();
        }
        if (!j.TryGetProperty("x", out _)) return Array.Empty<Point2>();
        var point = Point(j);
        return new [] { new Point2(point.x, point.y) };
    }

    private void ValidatePoints(SelectTargetCIData? target, Point2[] points, ObjectId owner)
    {
        if (target == null) return;
        Require(target.numberOfPoints <= 0 || target.numberOfPoints == points.Length, "Wrong point count");
        foreach (var p in points)
        {
            if (target.pathSegmentRange > 0)
                Require(bridge.IsPathSegmentIsInRange(p.x, p.y, target.pathSegmentRange), "Point too far from track");
            if (target.withinRange > 0 && string.IsNullOrEmpty(target.withinBaseTowerId))
            {
                var pos = Towers().Single(t => t.Id.Raw == owner.Raw).tower.Position;
                Require(Math.Pow(pos.X - p.x, 2) + Math.Pow(pos.Y - p.y, 2) <= Math.Pow(target.withinRange, 2),
                    "Point beyond range");
            }
        }
    }

    private void Aim(JsonElement j)
    {
        var tower = Own(j);
        var points = GetPoints(j);
        Require(tower.TargetType.isActionable && points.Length > 0, "Priority does not accept aim points");
        ValidatePoints(bridge.GetTargetTypeCustomInputData(tower.Id, tower.TargetType)?.TryCast<SelectTargetCIData>(),
                       points, tower.Id);
        if (points.Length == 1) bridge.ApplyTargetTypeData(player, tower.Id, tower.TargetType, points[0]);
        else bridge.ApplyTargetTypeData(player, tower.Id, tower.TargetType, new Il2CppStructArray<Point2>(points));
    }

    private void Activate(JsonElement j)
    {
        var id = j.GetProperty("id").GetUInt32();
        var a = AllAbilities().Single(x => x.ability.Id.Raw == id);
        Require(Usable(a), "Ability unavailable");
        var points = GetPoints(j);
        bool hasTower = j.TryGetProperty("target", out var key);
        if (string.IsNullOrEmpty(a.GetCustomInputClass()))
        {
            Require(!hasTower && points.Length == 0, "Ability takes no target");
            a.Activate(player);
            return;
        }
        var args = a.GetCustomInputData();
        var input = new AbilityInput { objectIdValue = ObjectId.Invalid };
        var allowed = TowerTargets(args);
        if (allowed != null)
        {
            Require(hasTower, "Ability requires a tower");
            var selected = allowed.Single(t => t.Raw == key.GetUInt32());
            input.objectIdValue = selected;
            Require(points.Length == (args?.TryCast<RedeployCIData>() == null ? 0 : 1), "Invalid destination count");
            if (points.Length == 1)
            {
                var tower = Towers().Single(x => x.Id.Raw == selected.Raw);
                Require(bridge.CanPlaceTowerAt(new UnityEngine.Vector2(points[0].x, points[0].y),
                    tower.Def, player, selected), "Invalid redeployment");
            }
        }
        else
        {
            Require(!hasTower && points.Length == Math.Max(1, RequiredPoints(args) ?? 1), "Invalid ability points");
            var point = new UnityEngine.Vector2(points[0].x, points[0].y);
            if (args?.TryCast<DeployCIData>() is { } deploy)
            {
                Require(deploy.towerModelToDeploy != null &&
                    bridge.CanPlaceTowerAt(point, deploy.towerModelToDeploy, player, ObjectId.Invalid), "Invalid deployment");
                if (deploy.withinRange > 0)
                    Require((point - new UnityEngine.Vector2(deploy.towerPos.x, deploy.towerPos.y)).magnitude <=
                        deploy.withinRange, "Deployment out of range");
            }
            if (args?.TryCast<RepositionTowerCIData>() is { } move)
            {
                var tower = Towers().Single(x => x.Id.Raw == move.towerId.Raw);
                Require(bridge.CanPlaceTowerAt(point, tower.Def, player, tower.Id), "Invalid reposition");
            }
        }
        if (points.Length > 0)
        {
            ValidatePoints(args?.TryCast<SelectTargetCIData>(), points, a.TowerId);
            input.vector2Value = points[0];
            if (points.Length > 1) input.vector2ValueArr = new Il2CppStructArray<Point2>(points);
        }
        a.ApplyCustomInputData(player, input);
    }

    private TowerToSimulation PlacedHero() =>
        Towers().FirstOrDefault(t => t.owner == player && t.Def.IsHero()) ??
        throw new ArgumentException("No hero placed");

    private object HeroInfo()
    {
        var h = PlacedHero();
        if (hero == "Geraldo")
        {
            var shop = bridge.GetGeraldoShopInventory(player);
            return new { hero, items = shop.StockItems.ToList().Select(item => {
                var model = bridge.Model.GetGeraldoItemWithName(item.name);
                return new { item.name, item.remaining, item.used, item.replenishingFromRound, item.roundUnlockedAt,
                    cost = shop.GetModifiedCost(item.name, true), level = model?.levelUnlockedAt,
                    betweenRounds = model?.canBeActivatedBetweenRounds };
            }).ToArray() };
        }
        if (hero == "Corvus" && Sim.GetCorvusManagerExists(player))
        {
            var manager = Sim.GetCorvusManager(player);
            return new { hero, mana = bridge.GetCorvusAvailableManaString(player), draining = bridge.IsCorvusManaDraining(player),
                stunned = bridge.IsCorvusStunned(player), spells = Enum.GetValues<CorvusSpellType>()
                    .Where(type => type != CorvusSpellType.None).Select(type => {
                        var model = manager.LookupSpellByType(type)?.corvusSpellModel;
                        var status = bridge.GetCorvusSpellStatus(type, player);
                        return new { spell = type.ToString(), cost = model?.initialManaCost, level = model?.unlocksAtLevel,
                            status.canSpellBeCast, status.isActive, status.cooldownPercent, status.activeDurationRemainingPercent };
                    }).ToArray() };
        }
        return new { hero, stats = TowerInfo(h) };
    }

    private void BuyItem(JsonElement j)
    {
        var h = PlacedHero();
        Require(h.Def.BaseId == "Geraldo", "Requires Geraldo");
        var shop = bridge.GetGeraldoShopInventory(player);
        var name = j.GetProperty("item").GetString();
        var stock = shop.StockItems.ToList().Single(item => item.name == name);
        var model = bridge.Model.GetGeraldoItemWithName(name);
        Require(stock.remaining > 0 && !shop.HasHitMaxPurchaseLimit(name) && model != null &&
            h.hero.level >= model.levelUnlockedAt && (Active || model.canBeActivatedBetweenRounds) &&
            shop.GetModifiedCost(name, true) <= bridge.GetAvailableCash(player), "Item unavailable");
        var p = Point(j);
        int remaining = stock.remaining;
        // The UI branches on towerId. PurchaseGeraldoItem_Impl (7e10d0)
        // only dispatches behaviors. CreateTowerAt also assigns the parent.
        if (!string.IsNullOrEmpty(model!.towerId))
        {
            Require(Il2CppAssets.Scripts.Unity.Game.IsOfflineMode, "Ground items require offline mode");
            var tower = model.GetGeraldoItemTowerModel(Sim, player, "");
            Require(tower != null && tower.geraldoItemName == name, "Missing item tower");
            double before = bridge.GetAvailableCash(player);
            int cost = shop.GetModifiedCost(name, true);
            int Owned() => Towers().Count(t => t.owner == player && t.Def.geraldoItemName == name &&
                t.tower.ParentId.Raw == h.Id.Raw);
            int count = Owned();
            PlaceShopTower(tower!, p);
            Require(Owned() == count + 1 && Math.Abs(bridge.GetAvailableCash(player) - (before - cost)) < 0.0001,
                "Native item ownership or payment mismatch");
        }
        else
        {
            Require(bridge.CheckGeraldoPurchaseLocation(p, player, model), "Item location unavailable");
            bridge.PurchaseGeraldoItem(player, p, model);
        }
        Require(stock.remaining == remaining - 1, "Native purchase did not debit one item");
    }

    // InputManager.CreateTowerAt (12c1180) runs placement, activation and
    // creation once. Pass the resolved tower directly, as UI placement does.
    private void PlaceShopTower(TowerModel tower, UnityEngine.Vector2 p)
    {
        Require(Sim.GetInputManager(player).CreateTowerAt(new Point2(p.x, p.y), tower,
            ObjectId.Invalid, false, false, false, false, -1, tower.cost != 0, -1), "Invalid shop placement");
    }

    private void Power(JsonElement j)
    {
        string? id = j.GetProperty("power").GetString();
        if (id == "TimeStop") id = "DartTime";
        Require(id is "SuperMonkeyStorm" or "MonkeyBoost" or "Thrive" or "DartTime" or "CashDrop" or
            "RoadSpikes" or "GlueTrap" or "MoabMine" or "CamoTrap" or "BananaFarmer" or "Pontoon" or
            "PortableLake" or "TechBot" or "EnergisingTotem", "Unknown standard power");
        var model = bridge.Model.GetPowerWithId(id);
        Require(model != null && model.PowerId == id && !model.isDisabledByGameMode &&
            (string.IsNullOrEmpty(model.availableInMode) || model.availableInMode == bridge.Model.gameMode) &&
            (Active || model.canBeActivatedBetweenRounds), "Power unavailable");
        bool targeted = model!.tower != null || id is "CashDrop" or "RoadSpikes" or "GlueTrap" or "MoabMine" or "CamoTrap";
        var p = targeted || j.TryGetProperty("x", out _) || j.TryGetProperty("y", out _) ? Point(j) : default;
        Require(Math.Abs(p.x) <= 150 && Math.Abs(p.y) <= 116 && (targeted || (p.x == 0 && p.y == 0)),
            "Invalid power position");
        var history = Sim.powerManager.powerPlaceHistory;
        int count = history.Count;
        // 12780d0 only debits Simulation.GetPowerInventory(player).
        // Player stock is consumed separately by PowersMenu (e53210).
        Require((model.tower != null || bridge.CheckPowerLocation(p, model)) &&
            Sim.powerManager.CheckAndConsumePower(model, player), "Invalid power location or exhausted simulation stock");
        if (model.tower != null)
        {
            Require(model.tower.powerName == id, "Mismatched power tower");
            PlaceShopTower(model.tower, p);
        }
        else bridge.ActivatePower(player, p, model);
        Require(history.Count == count + 1 && history[count].owner == player && history[count].powerId == id,
            "Native power activation mismatch");
    }

    private void TechBot(JsonElement j, bool ambush)
    {
        var bot = Own(j);
        Require(bot.Def.BaseId == "TechBot", "Expected TechBot");
        var link = bot.tower.entity.GetBehaviorInDependants<TechBotLink>()
            ?? throw new ArgumentException("TechBot link unavailable");
        // Both controls are native ability behaviors, including the hidden
        // Ambush action. They need the owning ability's ID, not the tower ID.
        var input = new AbilityInput { objectIdValue = ObjectId.Invalid };
        if (ambush)
        {
            var zone = link.GetAmbushTech();
            Require(link.techBotLinkModel.ambushTechActive && zone != null, "Ambush Tech unavailable");
            if (!j.TryGetProperty("x", out _) && !j.TryGetProperty("y", out _))
            {
                Require(zone!.IsZoneActive(), "No ambush zone");
                zone.Deselect();
                return;
            }
            var p = Point(j);
            Require(Math.Abs(p.x) <= 150 && Math.Abs(p.y) <= 116, "Invalid ambush position");
            input.vector2Value = new Point2(p.x, p.y);
            bridge.ApplyAbilityCustomInputData(player, bot.Id, zone!.ability.Id, input);
            Require(zone.IsZoneActive(), "Native ambush failed");
            return;
        }
        if (!j.TryGetProperty("target", out _))
        {
            Require(link.linkedTowers.Count > 0, "No link to remove");
            link.UnlinkAllTowers();
            return;
        }
        var target = Own(j, "target");
        var allowed = link.GetCustomInputData()?.TryCast<TechBotCIData>();
        Require(allowed != null && allowed.validTowerIds.ToList().Any(x => x.Raw == target.Id.Raw),
            "Invalid TechBot target");
        input.objectIdValue = target.Id;
        bridge.ApplyAbilityCustomInputData(player, bot.Id, link.ability.Id, input);
        Require(link.linkedTowers.ToList().Any(t => t.Id.Raw == target.Id.Raw), "Native link failed");
    }

    private void CastSpell(JsonElement j)
    {
        var name = j.GetProperty("spell").GetString();
        Require(PlacedHero().Def.BaseId == "Corvus" && Sim.GetCorvusManagerExists(player), "Requires Corvus");
        Require(Enum.TryParse<CorvusSpellType>(name, out var type) && Enum.IsDefined(type) &&
            type.ToString() == name && type != CorvusSpellType.None, "Unknown spell");
        var model = Sim.GetCorvusManager(player).LookupSpellByType(type)?.corvusSpellModel;
        var status = bridge.GetCorvusSpellStatus(type, player);
        Require(!bridge.IsCorvusStunned(player) && model != null && (status.canSpellBeCast || status.isActive),
            "Spell unavailable");
        bridge.ActivateCorvusSpell(player, model!);
    }
}
