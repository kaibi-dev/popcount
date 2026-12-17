using System.Text.Json;
using BTD_Mod_Helper.Extensions;
using Il2CppAssets.Scripts;
using Il2CppAssets.Scripts.Models.Towers;
using Il2CppAssets.Scripts.Simulation.Corvus.TowerManager;
using Il2CppAssets.Scripts.Unity.Bridge;
using Il2CppInterop.Runtime.InteropTypes.Arrays;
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
        Require(bridge.CheckGeraldoPurchaseLocation(p, player, model!), "Item location unavailable");
        bridge.PurchaseGeraldoItem(player, p, model!);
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
