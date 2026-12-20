using System.Text.Json;
using BTD_Mod_Helper.Extensions;
using Il2CppAssets.Scripts;
using Il2CppAssets.Scripts.Models.Towers;
using Il2CppAssets.Scripts.Models.Towers.Behaviors;
using Il2CppAssets.Scripts.Simulation.Bloons;
using Il2CppAssets.Scripts.Simulation.Towers;
using Il2CppAssets.Scripts.Simulation.Towers.Behaviors;
using Il2CppAssets.Scripts.Simulation.Towers.Behaviors.Attack.Behaviors;
using Il2CppAssets.Scripts.Simulation.Towers.Projectiles;
using Il2CppAssets.Scripts.Simulation.Track;
using Il2CppAssets.Scripts.Unity.Bridge;

namespace Popcount;

internal sealed partial class NativeGame
{
    private void Act(JsonElement j)
    {
        string? op = j.GetProperty("op").GetString();
        double cash = bridge.GetAvailableCash(player);
        switch (op)
        {
            case "start":
                Require(!Active, "Round already active");
                origin = Sim.roundTime.elapsed;
                frameRound = bridge.GetCurrentRound() + 1;
                bridge.StartRound();
                Require(Active || Sim.GameOver || bridge.GetCurrentRound() + 1 > frameRound,
                    "Native round did not start");
                break;
            case "place":
            {
                var m = Lookup(j);
                var p = Point(j);
                Require(Available(m), "Tower locked or out of inventory");
                Require(bridge.GetFreeTowerCount(m, player) > 0 || cash >= bridge.GetTowerCost(m, player),
                    "Insufficient cash");
                Require(bridge.CanPlaceTowerAt(p, m, player, ObjectId.Invalid), "Illegal placement");
                bridge.CreateTowerAt(player, p, m, ObjectId.Invalid, false, null);
                break;
            }
            case "upgrade":
            {
                var t = Own(j);
                int path = Bounded(j, "path", 0, 2);
                var offer = Offers(t).SingleOrDefault(u => u.path == path);
                Require(offer != null && offer.unlocked && !offer.blocked && offer.cost <= cash,
                    "Locked, blocked or unaffordable upgrade");
                bridge.UpgradeTower(player, t.Id, path, 0, null);
                break;
            }
            case "level":
            {
                var t = Own(j);
                Require(t.hero != null && t.hero.level < t.hero.maxLevel && t.hero.costToLevelUp <= cash,
                    "Hero level unavailable");
                bridge.PurchaseHeroLevelUp(player, t.Id, null);
                break;
            }
            case "paragon":
            {
                var t = Own(j);
                uint investment = j.TryGetProperty("cashInvestment", out var amount) ? amount.GetUInt32() : 0;
                float cost = 0;
                Require(!t.IsParagon && t.Def.tier == 5 && t.Def.paragonUpgrade != null &&
                    Il2CppAssets.Scripts.Unity.Game.Player.HasUpgrade(t.Def.paragonUpgrade.upgrade) &&
                    t.CanUpgradeToParagon() &&
                    Sim.towerManager.CanUpgradeTowerParagon(t.tower, player, ref cost, investment) &&
                    cost >= 0 && (double)cost + investment <= cash, "Locked, blocked or unaffordable Paragon");
                bridge.UpgradeTowerParagon(player, t.Id, investment, null);
                Require(t.IsParagon, "Native Paragon upgrade failed");
                break;
            }
            case "merge": Beast(j, true); break;
            case "pet": Beast(j, false); break;
            case "sell":
            {
                var t = Own(j);
                Require(bridge.Model.gameMode != "Clicks" && !t.IsSellingBlocked && !t.Def.blockSelling, "Selling disabled");
                bridge.SellTower(player, t.Id);
                break;
            }
            case "target":
            {
                var t = Own(j);
                Require(!t.IsTargetTypeSwitchingLocked && t.Def.targetTypes.Length > 1, "Target mode unavailable");
                bridge.SetNextTowerTargetType(player, t.Id, j.GetProperty("previous").GetBoolean());
                break;
            }
            case "collect":
                if (j.TryGetProperty("id", out _))
                {
                    var t = Own(j);
                    Require(t.GetBankAmount() > 0, "Bank empty");
                    bridge.CollectFromBank(player, t.Id);
                }
                else bridge.CollectFromAllBanks(player);
                break;
            case "cursor": bridge.SetCursor(player, Point(j), true, false); break;
            case "aim": Aim(j); break;
            case "ability": Activate(j); break;
            case "item": BuyItem(j); break;
            case "power": Power(j); break;
            case "link": TechBot(j, false); break;
            case "ambush": TechBot(j, true); break;
            case "spell": CastSpell(j); break;
            case "gizmo":
            {
                uint key = j.GetProperty("id").GetUInt32();
                var gizmo = Sim.Map.gizmos.ToList().Single(g => g.Id.Raw == key);
                Require(gizmo.IsInteractable() && gizmo.GetActivateCost() <= cash, "Gizmo unavailable");
                bridge.OnInteractWithGizmo(player, gizmo);
                break;
            }
            case "remove":
            {
                uint key = j.GetProperty("id").GetUInt32();
                var r = Obstacles().Single(x => x.Id.Raw == key);
                Require(r.GetCost(Sim) <= cash && !bridge.CheckForStackedTowers(r), "Obstacle unavailable");
                bridge.SellRemoveable(player, r);
                break;
            }
            default: throw new ArgumentException($"Unknown action {op}");
        }
    }

    private void Beast(JsonElement j, bool merge)
    {
        var handler = Own(j);
        int path = Bounded(j, "path", 0, 2);
        Require(handler.Def.BaseId == "BeastHandler", "Expected a Beast Handler");
        var leash = handler.tower.entity.GetBehavior<BeastHandlerLeash>()
            ?? throw new ArgumentException("No leash");
        // The primary and secondary button slots follow the equipped
        // models, not the upgrade path numbers (ApplyCustomInputData, 1021280).
        bool second = leash.beastHandlerLeashModel.towerModel?.GetChild<BeastHandlerPetModel>()?.path != path;
        var pet = (second ? leash.LeashedTowerSecond : leash.LeashedTower)
            ?? throw new ArgumentException("Pet has not spawned");
        var model = pet.towerModel.GetChild<BeastHandlerPetModel>();
        Require(!pet.IsDestroyed && model != null && model.path == path &&
            !leash.IsBeastLostThroughContribution(pet.towerModel.BaseId), "Pet unavailable");
        string button = (merge ? "MergeButton" : "MoveButton") + (second ? "Second" : "");
        var input = new CustomInputData { towerBehaviorObjectId = leash.Id, buttonId = button,
            objectIdValue = ObjectId.Invalid };
        if (merge)
        {
            var target = Own(j, "target");
            Require(target.Def.BaseId == "BeastHandler" && target.Def.tiers[path] > 0 &&
                leash.IsTowerValidForMerge(pet, target.tower), "Invalid merge target");
            input.objectIdValue = target.Id;
            string beast = pet.towerModel.BaseId;
            bridge.ApplyTowerBehaviorCustomInputData(player, handler.Id, input);
            Require(leash.GetBeastHandlerContributingTowards(beast)?.tower.Id.Raw == target.Id.Raw,
                "Native merge failed");
            return;
        }
        var point = Point(j);
        var pos = new Il2CppAssets.Scripts.Simulation.SMath.Vector2(point.x, point.y);
        string baseId = pet.towerModel.BaseId;
        Require(Towers().Any(t => t.Def.BaseId == "BeastHandler" && t.owner == player &&
            (t.Id.Raw == handler.Id.Raw || (t.Def.tiers[path] > 0 &&
                t.tower.entity.GetBehavior<BeastHandlerLeash>() is { } other && leash.IsPartOfContributionChain(other, baseId))) &&
            (point - new UnityEngine.Vector2(t.tower.Position.X, t.tower.Position.Y)).magnitude <= t.tower.towerModel.range),
            "Pet destination outside handler territory");
        if (path == 2)
        {
            // The bird's ActionButton selects a drop segment, not a deployment.
            var target = leash.GetTowerBehaviorCustomInputData("ActionButton")?.TryCast<SelectTargetCIData>()
                ?? throw new ArgumentException("No bird destination available");
            ValidatePoints(target, new[] { pos }, handler.Id);
            pet.entity.GetBehaviorInDependants<GyrfalconPattern>().ApplyTargetTypeData(pos);
            return;
        }
        var deploy = leash.GetTowerBehaviorCustomInputData(button)?.TryCast<DeployCIData>();
        Require(model!.canMove && deploy?.towerModelToDeploy != null &&
            bridge.CanPlaceTowerAt(point, deploy.towerModelToDeploy, player, pet.Id), "Invalid pet deployment");
        input.vector2Value = pos;
        bridge.ApplyTowerBehaviorCustomInputData(player, handler.Id, input);
        Require(pet.Position.X == point.x && pet.Position.Y == point.y, "Native pet move failed");
    }

    private IEnumerable<Removeable> Obstacles() =>
        Sim.factory.GetFactory<Removeable>().up.ToList().Where(r => r.isActive);

    private object Objects() => new {
        obstacles = Obstacles().Select(r => new { id = r.Id.Raw, r.removeableModel.name,
            price = r.GetCost(Sim), blocked = bridge.CheckForStackedTowers(r) }).ToArray(),
        gizmos = Sim.Map.gizmos?.ToList().Where(g => g?.gizmoModel != null).Select(g => new { id = g.Id.Raw, g.gizmoModel.name,
            price = g.GetActivateCost(), available = g.IsInteractable() }).ToArray()
    };

    // Read the same post-tick factory lists that BloonsAgent reads via InGame.
    private List<Bloon> AllBloons() => Sim.factory.GetFactory<Bloon>().up.ToList();

    private object Bloons() => AllBloons().Select(b => new { id = b.Id.Raw, b.bloonModel.name, hp = b.Health,
            x = b.Position.X, y = b.Position.Y, distance = b.DistanceTraveled, path = b.path?.def?.pathId,
            pathLength = b.path?.Length, leakDamage = b.GetModifiedTotalLeakDamage(), b.bloonModel.speed,
            b.bloonModel.isCamo, b.bloonModel.isGrow, b.bloonModel.isFortified, b.bloonModel.isMoab,
            b.bloonModel.isBoss }).ToArray();

    private object BloonCounts() => AllBloons().GroupBy(b => b.bloonModel.name)
        .ToDictionary(g => g.Key, g => g.Count());

    private object[] Shots() => Sim.factory.GetFactory<Projectile>().up.ToList().Select(p => new {
        id = p.Id.Raw, tower = p.EmittedByTowerId.Raw, p.projectileModel.name,
        p.pierce, x = p.Position.X, y = p.Position.Y, z = p.Position.Z }).ToArray();
}
