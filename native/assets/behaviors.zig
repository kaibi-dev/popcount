//! Behavior classes accepted by the numeric projectile export. A required
//! field must accompany every class with a specialized simulation handler.
const std = @import("std");
const Text = []const u8;
pub fn member(set: []const Text, kind: Text) bool {
    for (set) |key| if (std.mem.eql(u8, kind, key)) return true;
    return false;
}

pub const damage = [_]Text{
    "DamageModifierForBloonStateAndTypeModel",
    "DamageModifierForBloonStateModel",
    "DamageModifierForBloonTypeModel",
    "DamageModifierForTagModel",
    "DamageModifierOnRetargetModel",
};

pub const mutation = [_]Text{
    "AddBehaviorToBloonModel",
    "AddBehaviorToSingleBloonModel",
    "AddBonusDamagePerHitToBloonModel",
    "AddTagToBloonModel",
    "BloonSlapModel",
    "FreezeModel",
    "KnockbackModel",
    "RemoveBloonTypeModifierModel",
    "RemoveDamageTypeModifierModel",
    "SlowForBloonModel",
    "SlowMaimMoabModel",
    "SlowMinusAbilityDurationModel",
    "SlowModel",
    "SlowOnPopModel",
};

pub const trigger = [_]Text{
    "CreateDistanceProjectileOnExhaustFractionModel",
    "CreateProjectileOnBlockerCollideModel",
    "CreateProjectileOnContactModel",
    "CreateProjectileOnExhaustFractionModel",
    "CreateProjectileOnExhaustPierceModel",
    "CreateProjectileOnExpireModel",
    "CreateProjectileOnIntervalModel",
    "DestroyWhenCollidingWithModel",
    "CreateProjectilesOnTrackOnExpireModel",
    "CreateProjectilesOnTrackOnExhaustFractionModel",
    "EmitOnDamageModel",
    "ScaleProjectileOverTimeModel",
};

pub const proxy = [_]Text{
    "AddBehaviorModifierForTagModel",
    "FreezeModifierForTagsModel",
    "SlowModifierForTagModel",
};

pub const base = [_]Text{
    // Marker behaviors are carried by name in the projectile export and
    // compiled into sparse flags by ingest/attacks.base.
    "PowerProjectileModel",
    "CantBeReflectedModel",
    "ExpireProjectileOnBossSpawnedModel",
    "ProjectileCreateEffectOnEmitModel",
    "AddHeatToBloonModel",
    "AdoraTrackTargetModel",
    "TrackTargetAfterDelayModel",
    "AgeModel",
    "Assets_Scripts_Models_Towers_Projectiles_Behaviors_CreateEffectOnExpireModel",
    "BigSqueezeFortifiedEffectModel",
    "ProjectileSetAnimationOnContactModel",
    "ChipMapBasedObjectModel",
    "CreateEffectFromCollisionToCollisionModel",
    "CreateEffectOnContactModel",
    "CreateEffectOnExhaustFractionModel",
    "CreateEffectOnExhaustedModel",
    "CreateEffectProjectileAfterTimeModel",
    "CreateLightningEffectModel",
    "CreateSoundOnDelayedCollisionModel",
    "CreateSoundOnProjectileCollisionModel",
    "CreateSoundOnProjectileExhaustModel",
    "CreateSoundOnProjectileExpireModel",
    "DamageModel",
    "DestroyWhenHitImmuneModel",
    "DisplayModel",
    "EndOfRoundClearBypassModel",
    "FadeProjectileModel",
    "FollowPathModel",
    "HeightOffsetProjectileModel",
    "InstantModel",
    "ProjectileFilterModel",
    "RemoveBloonModifiersModel",
    "RotateModel",
    "ScaleProjectileModel",
    "SetSpriteFromPierceModel",
    "ShowTextOnHitModel",
    "TrackTargetModel",
    "TrackTargetWithinTimeModel",
    "TravelStraitModel",
    "WeaponRateAnimationSpeedModel",
};

pub const point = [_]Text{
    "Locked",
    "Normal",
    "TargetSelectedPoint",
};

pub const track = [_]Text{
    "AutoTrack",
    "CloseTrack",
    "SmartTrack",
    "Track",
};

pub const air = [_]Text{
    "Centered",
    "Circle",
    "FigureEight",
    "FigureInfinite",
    "FollowTouch",
    "LockInPlace",
    "PatrolPoints",
    "Pursuit",
    "Wingmonkey",
};

pub const Handler = struct { kind: Text, field: Text };
pub const flight = [_]Handler{
    .{ .kind = "AccelerateModel", .field = "accelerate" },
    .{ .kind = "AcidPoolModel", .field = "pool" },
    .{ .kind = "AddAcidicMixtureToProjectileModel", .field = "mixture" },
    .{ .kind = "AddBerserkerBrewToProjectileModel", .field = "mixture" },
    .{ .kind = "AddToScrapperModel", .field = "scrapper" },
    .{ .kind = "AgeRandomModel", .field = "randomAge" },
    .{ .kind = "ArriveAtTargetModel", .field = "arrival" },
    .{ .kind = "BloonTagDamageOverrideModel", .field = "sky" },
    .{ .kind = "ChilledModel", .field = "sky" },
    .{ .kind = "AddCorvusManaModel", .field = "manaOnEmit" },
    .{ .kind = "ClearHitBloonsModel", .field = "clearHits" },
    .{ .kind = "ClearHitBloonsWhenNoLongerCollidingModel", .field = "clearOnExit" },
    .{ .kind = "CollideExtraPierceReductionModel", .field = "extraPierce" },
    .{ .kind = "CollideOnlyWithTargetModel", .field = "bound" },
    .{ .kind = "CollideReducePierceForBloonStateModel", .field = "statePierce" },
    .{ .kind = "CreateGreatWhiteEffectModel", .field = "shark" },
    .{ .kind = "CreateTowerModel", .field = "sentry" },
    .{ .kind = "CreateTypedTowerModel", .field = "sentry" },
    .{ .kind = "DamageImmunityBypassModel", .field = "bypass" },
    .{ .kind = "DamageInRingRadiusModel", .field = "innerRing" },
    .{ .kind = "DamageModifierForCashAmountModel", .field = "cashScale" },
    .{ .kind = "CarryBloonModel", .field = "carry" },
    .{ .kind = "DamageModifierForLifeBelowMaxModel", .field = "belowLife" },
    .{ .kind = "DamageModifierForManaShieldModel", .field = "perShield" },
    .{ .kind = "ProjectileCreateShieldOnPopModel", .field = "shieldOnPop" },
    .{ .kind = "DamageModifierPrimordialWrathModel", .field = "primordial" },
    .{ .kind = "DamageModifierWrathModel", .field = "wrath" },
    .{ .kind = "DamagePercentOfMaxModel", .field = "healthDamage" },
    .{ .kind = "DamageUpTagTowersModel", .field = "heatBuff" },
    .{ .kind = "DamageUpTowersModel", .field = "heatBuff" },
    .{ .kind = "DelayBloonChildrenSpawningModel", .field = "holdFrames" },
    .{ .kind = "DestroyIfTargetLostModel", .field = "mixture" },
    .{ .kind = "SilasApplyRimeModel", .field = "rime" },
    .{ .kind = "BuffAttackSpeedOnDamageWithFiltersModel", .field = "focusRate" },
    .{ .kind = "SpawnZombieOnBloonDestroyedModel", .field = "zombie" },
    .{ .kind = "SilasTrackTargetModel", .field = "frostTracking" },
    .{ .kind = "PsiEffectModel", .field = "psi" },
    .{ .kind = "PsiPsionicScreamModel", .field = "psi" },
    .{ .kind = "BrickellFreezeOtherMinesModel", .field = "mineDelay" },
    .{ .kind = "ExpireProjectileOnParentDestroyedModel", .field = "ownerRequired" },
    .{ .kind = "DestroyProjectileIfTowerDestroyedModel", .field = "ownerRequired" },
    .{ .kind = "DistributeToChildrenBloonModifierModel", .field = "forceCarry" },
    .{ .kind = "EatBloonModel", .field = "trap" },
    .{ .kind = "WallOfTreesModel", .field = "trap" },
    .{ .kind = "EmitOnDamageWithStateModel", .field = "sky" },
    .{ .kind = "ExpireProjectileAtScreenEdgeModel", .field = "screenEdge" },
    .{ .kind = "FallToGroundModel", .field = "fall" },
    .{ .kind = "FrozenRemainsExplosionModel", .field = "sky" },
    .{ .kind = "GalvanizedModel", .field = "sky" },
    .{ .kind = "HeatItUpDamageBuffModel", .field = "heatBuff" },
    .{ .kind = "IgnoreInsufficientPierceModel", .field = "extraPierce" },
    .{ .kind = "IncreaseBloonWorthWithTierModel", .field = "trojan" },
    .{ .kind = "JungleVineEffectModel", .field = "vineAge" },
    .{ .kind = "LightningModel", .field = "lightning" },
    .{ .kind = "LightningRodEmitModel", .field = "sky" },
    .{ .kind = "MapBorderReboundModel", .field = "borderRebound" },
    .{ .kind = "MorphBloonModel", .field = "morph" },
    .{ .kind = "PierceUpTowersModel", .field = "heatBuff" },
    .{ .kind = "ProjectileBlockerCollisionReboundModel", .field = "rebound" },
    .{ .kind = "ProjectileZeroRotationModel", .field = "zeroRotation" },
    .{ .kind = "PushBackModel", .field = "push" },
    .{ .kind = "RandomRangeTravelStraitModel", .field = "randomRange" },
    .{ .kind = "RefreshPierceModel", .field = "refresh" },
    .{ .kind = "RemoveMutatorsFromBloonModel", .field = "removeMutators" },
    .{ .kind = "IgnoreCollisionAfterCollideModel", .field = "contactDelay" },
    .{ .kind = "RetargetOnContactModel", .field = "bounce" },
    .{ .kind = "SaudaAfflictionDamageModifierModel", .field = "affliction" },
    .{ .kind = "ScaleDamageWithTimeModel", .field = "damageGrowth" },
    .{ .kind = "ScaleProjectileOverTimeModel", .field = "sizeGrowth" },
    .{ .kind = "ScrapProjectileModel", .field = "scrapShot" },
    .{ .kind = "StripChildrenModel", .field = "trojan" },
    .{ .kind = "TranceBloonModel", .field = "trance" },
    .{ .kind = "TravelAlongPathModel", .field = "rail" },
    .{ .kind = "TravelCurvyModel", .field = "curvy" },
    .{ .kind = "TravelStraitSlowdownModel", .field = "slowdown" },
    .{ .kind = "WindModel", .field = "wind" },
    .{ .kind = "WindlashModel", .field = "sky" },
};

pub const emission = [_]Text{
    "SingleEmissionModel",         "ArcEmissionModel",                 "AdoraEmissionModel",         "InstantDamageEmissionModel",
    "MultiInstantEmissionModel",   "EmissionWithOffsetsModel",         "RandomEmissionModel",        "RandomArcEmissionModel",
    "RandomTargetSpreadModel",     "SingleEmmisionTowardsTargetModel", "SingleEmissionAtTowerModel", "ParallelEmissionModel",
    "LineProjectileEmissionModel", "EmissionOverTimeModel",            "EmissionClosestOffsetModel",
};

pub fn output(kind: Text) ?Text {
    for (flight) |f| if (std.mem.eql(u8, kind, f.kind)) return f.field;
    return null;
}
