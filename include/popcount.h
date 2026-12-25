/* Popcount ABI 4, 64-bit little-endian. Functions returning const char *
 * return NULL on success or a static error name. One mutating caller per
 * match or batch. Catalogs are immutable and reference counted. */
#ifndef POPCOUNT_H
#define POPCOUNT_H
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif

#define PC_ABI 4
#define PC_HOLD UINT32_MAX

typedef struct pc_catalog pc_catalog;
typedef struct pc_env pc_env;
typedef struct pc_batch pc_batch;
typedef enum {
    PC_START, PC_PLACE, PC_UPGRADE, PC_TARGET, PC_SELL, PC_CURSOR,
    PC_AIM, PC_COLLECT, PC_ABILITY, PC_MERGE, PC_PET, PC_LEVEL,
    PC_REMOVE, PC_GIZMO, PC_SPELL, PC_ITEM, PC_FOCUS, PC_MARKED, PC_DEPOSIT, PC_TOGGLE, PC_PARAGON,
    PC_POWER, PC_LINK, PC_AMBUSH
} pc_op;
typedef enum {
    PC_SUPER_MONKEY_STORM, PC_MONKEY_BOOST, PC_THRIVE, PC_DART_TIME, PC_CASH_DROP,
    PC_BANANA_FARMER, PC_PONTOON, PC_ROAD_SPIKES, PC_GLUE_TRAP, PC_MOAB_MINE,
    PC_CAMO_TRAP, PC_PORTABLE_LAKE, PC_TECH_BOT, PC_ENERGISING_TOTEM,
    PC_BANANA_FARMER_PRO, PC_SUPER_MONKEY_BEACON, PC_MONKEY_BOOST_PRO,
    PC_TECH_BOT_PRIME, PC_PORTABLE_LAKE_PRO
} pc_power_kind;
typedef struct {
    uint32_t op, shop;
    int64_t id;
    uint32_t path, previous;
    float x, y;
    int64_t target;
    float x2, y2;
    uint32_t points;
} pc_action;

typedef struct {
    float round, end, cash, lives, shield, tick, phase, active, covered;
} pc_global_row;
typedef struct {
    float shop, profile, top, middle, bottom, x, y, target, range, camo;
    float worth, sale, damage, pops, earned, bank;
    float upgrade_top, upgrade_middle, upgrade_bottom;
    float hero_level, hero_xp, hero_required, hero_price;
} pc_tower_row;
typedef struct {
    float layer, count, start, end, hp, speed, leak, camo, moab, lead, regrow;
} pc_group_row;
typedef struct {
    float profile, price, available, free, remaining, range, camo, radius;
} pc_shop_row;
typedef struct {
    float op, slot, shop, path, previous, x, y, cost, coverage;
} pc_choice_row;

typedef struct {
    pc_global_row global;
    const pc_tower_row *towers;
    const pc_group_row *groups;
    const pc_shop_row *shop;
    const pc_choice_row *choices;
    const pc_action *actions;
    uint32_t tower_count, group_count, shop_count, count, build_count, greedy;
} pc_view;

uint32_t pc_match_abi(void);
/* Importer geometry query. One byte per shape and point, in row-major order. */
const char *pc_placement_grid(const char *json, size_t size, uint8_t *out, size_t length);
/* Compile a matching UTF-8 snapshot / model pair. Release the returned bytes
   with pc_catalog_free after writing them or opening the catalog. */
const char *pc_catalog_compile(const uint8_t *snapshot, size_t snapshot_len,
                               const uint8_t *models, size_t models_len,
                               uint8_t **pcat, size_t *length);
void pc_catalog_free(uint8_t *pcat, size_t length);
const char *pc_catalog_open(const uint8_t *pcat, size_t length, pc_catalog **out);
void pc_catalog_drop(pc_catalog *);
const char *pc_env_create(pc_catalog *, const int32_t *seed, pc_env **out);
const char *pc_env_reset(pc_env *, const int32_t *seed);
const char *pc_env_fork(const pc_env *, pc_env **out);
void pc_env_drop(pc_env *);
/* PC_SPELL uses the CorvusSpellType number in path. PC_ITEM uses
   the zero-based Geraldo inventory index in path and a map point.
   pc_env_apply_json accepts the exact game spell or item name.
   PC_PARAGON uses id and optional cash investment in path (0 if unset).
   PC_POWER uses path = pc_power_kind, with one point for CashDrop, track
   powers and power towers. PC_LINK uses a TechBot id and a target tower id
   (-1 unlinks). PC_AMBUSH uses the TechBot id and 0 or 1 points (0 clears).
   These last four operations are offline extensions to the companion. */
const char *pc_env_apply_action(pc_env *, const pc_action *);
const char *pc_env_apply_json(pc_env *, const uint8_t *json, size_t length);
const char *pc_env_step(pc_env *, uint32_t ticks, bool until_idle);
bool pc_env_site(const pc_env *, uint32_t shop, float x, float y, int64_t exclude, float *price);

/* Single-match views and JSON bytes expire on the next observation, action,
 * reset or drop. The byte count excludes any terminating NUL. */
const char *pc_env_decision(pc_env *, pc_view *out);
const char *pc_env_state(pc_env *, const uint8_t **json, size_t *length);
const char *pc_env_plan(pc_env *, const uint8_t **json, size_t *length);
const char *pc_env_coverage(pc_env *, const uint8_t **json, size_t *length);
const char *pc_env_sweep(pc_env *, uint32_t frames, uint32_t checkpoint,
                         const uint32_t *shops, size_t count, uint32_t jobs,
                         const uint8_t **json, size_t *length);
const char *pc_env_actions(pc_env *, bool all_actions, const uint8_t **json, size_t *length);

/* One view per seed. The outer table is stable until drop. Rows belong to
 * their lane and expire on advancement or reset. Copy them to retain history.
 * PC_HOLD skips a lane, including a finished one. Invalid indices reject the
 * entire vector before mutation. After an execution error, reset or drop. */
const char *pc_batch_create(pc_catalog *, const int32_t *seeds, size_t count, pc_batch **out);
const pc_view *pc_batch_views(const pc_batch *);
const char *pc_batch_step(pc_batch *, const uint32_t *indices, size_t count);
const char *pc_batch_reset(pc_batch *, size_t index, int32_t seed);
/* jobs includes the caller, defaults to 1, and is limited to 1..64.
 * Workers persist until reconfiguration or drop. On an execution failure,
 * pc_batch_lane_error identifies which views must be reset before reading. */
const char *pc_batch_set_jobs(pc_batch *, uint32_t jobs);
const char *pc_batch_lane_error(const pc_batch *, size_t index);
void pc_batch_drop(pc_batch *);

/* Tactical extension to ABI 4. A NULL options pointer selects the complete
 * local command set, the catalog grid, route samples and zero investment.
 * Additional anchors and investment values must be unique. */
#define PC_TACTICAL_VERSION 1
#define PC_MAX_ANCHORS 32
#define PC_MAX_INVESTMENTS 16

typedef struct { float x, y; } pc_point;
typedef struct {
    const pc_point *anchors;
    const uint32_t *investments;
    uint32_t anchor_count, investment_count, controller_only;
} pc_tactical_options;

typedef struct {
    float frame, clock, cursor, x, y, mana, draining, rabbits;
    float magus_mana, magus_mode;
} pc_live_row;
typedef struct {
    float focus, marked, pursuit, lifted, points, x, y, x2;
    float y2, degree, ready_in, scrap, stone, pickles, potion, fertilizer;
} pc_control_row;
typedef struct {
    float ability, target, unit, points, x2, y2, controller, degree;
    float object;
} pc_arguments_row;
typedef struct {
    float slot, index, ready, enabled, toggled, active, usable, passive;
    float hidden, supported, charges, cooldown, remaining, between, lives, tower;
    float points;
} pc_ability_row;
typedef struct {
    float layer, path, hp, x, y, distance, left, leak;
    float speed, camo, moab, lead, frozen, invulnerable;
} pc_enemy_row;
typedef struct {
    float slot, x, y, dx, dy, radius, pierce, ttl;
} pc_projectile_row;
typedef struct {
    float item, cost, level, stock, max, purchases, available, replenish;
} pc_item_row;
typedef struct {
    float slot, parent, item, x, y, rounds, sale, power;
    float stone, pickles, potion, fertilizer;
} pc_unit_row;
typedef struct {
    float spell, level, cost, active, usable, cooldown, remaining;
} pc_spell_row;
typedef struct {
    float slot, path, parent, power, required, maximum, x, y;
} pc_pet_row;
typedef struct {
    float x, y, price, usable, remaining;
} pc_object_row;

typedef struct {
    pc_view core;
    pc_live_row live;
    const pc_control_row *controls;
    const pc_arguments_row *arguments;
    const pc_ability_row *abilities;
    const pc_enemy_row *bloons;
    const pc_projectile_row *projectiles;
    const pc_item_row *items;
    const pc_unit_row *units;
    const pc_spell_row *spells;
    const pc_pet_row *pets;
    const pc_object_row *objects;
    uint32_t argument_count, ability_count, bloon_count, projectile_count;
    uint32_t item_count, unit_count, spell_count, pet_count, object_count;
} pc_tactical_view;

/* controls[i] describes core.towers[i]. Arguments describe the final
 * argument_count choices, starting at core.count - argument_count.
 * For the earlier choices PC_PLACE uses one point, all others use none.
 * A negative slot denotes a missing reference. */
/* Optional offline power observations. These calls borrow the current
   view arena without invalidating an existing view. Read once per decision.
   Remaining is active ticks, except Thrive (rounds). Price is informational.
   linked is a tower row index or -1. A device with rounds >= 0 is a totem. */
typedef struct {
    float power, shop, stock, price, between, available, remaining;
} pc_power_row;
typedef struct {
    float slot, linked, radius, ambush, x, y, rounds;
    float linked2, linked3, manual, points;
    pc_point extra_points[5];
    float peels, reduction_due;
} pc_device_row;
typedef struct {
    float x, y, amount, delay, remaining;
} pc_power_drop_row;
typedef struct {
    const pc_power_row *powers;
    const pc_device_row *devices;
    const pc_power_drop_row *drops;
    uint32_t power_count, device_count, drop_count;
} pc_power_view;
const char *pc_env_power_view(pc_env *, pc_power_view *out);
const char *pc_batch_power_view(const pc_batch *, size_t lane, pc_power_view *out);
const char *pc_env_tactical(pc_env *, const pc_tactical_options *, pc_tactical_view *out);
const char *pc_env_tactical_actions(pc_env *, const pc_tactical_options *,
                                    const uint8_t **json, size_t *length);

/* Creating a tactical batch copies the options and their arrays. Call
 * pc_batch_step_timed instead of pc_batch_step. Select an action at the
 * current tick, then advance by ticks[lane]. PC_HOLD with nonzero ticks
 * advances without acting. until_idle stops at the end of an active round.
 * Reset and drop use the same functions as round-based batches. */
const char *pc_batch_create_tactical(pc_catalog *, const int32_t *seeds, size_t count,
                                      const pc_tactical_options *, pc_batch **out);
const pc_tactical_view *pc_batch_tactical_views(const pc_batch *);
const char *pc_batch_step_timed(pc_batch *, const uint32_t *indices,
                                const uint32_t *ticks, size_t count, bool until_idle);

/* Continuous action batch stepping and spatial rasterization (ABI 4 extension).
 * Grid covers [-150, 150] x [-116, 116] at 4x4 spacing (75x58 = 4350 cells),
 * laid out CHW row-major. Set actions[lane].op = PC_HOLD to advance without acting. */
#define PC_GRID_W 75
#define PC_GRID_H 58
#define PC_GRID_CELLS (PC_GRID_W * PC_GRID_H)
#define PC_STATIC_CHANNELS 10
#define PC_DYNAMIC_CHANNELS 8

const char *pc_batch_step_actions(pc_batch *, const pc_action *actions,
                                  const uint32_t *ticks, size_t count, bool until_idle);
const char *pc_batch_fork_lane(const pc_batch *, size_t lane, pc_env **out);
bool pc_batch_site(const pc_batch *, size_t lane, uint32_t shop, float x, float y,
                   int64_t exclude, float *price);
const char *pc_env_static_raster(const pc_env *, float *out, size_t length);
const char *pc_env_dynamic_raster(const pc_env *, float *out, size_t length);
const char *pc_env_site_mask(const pc_env *, uint32_t shop, uint8_t *mask,
                             float *prices, size_t length);
const char *pc_batch_static_raster(const pc_batch *, size_t lane, float *out, size_t length);
const char *pc_batch_dynamic_raster(const pc_batch *, float *out, size_t length);
const char *pc_batch_site_mask(const pc_batch *, size_t lane, uint32_t shop,
                               uint8_t *mask, float *prices, size_t length);

#ifdef __cplusplus
}
#endif
#endif
