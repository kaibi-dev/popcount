"""ctypes FFI bindings for Popcount ABI 4 (including tactical batch & spatial raster extensions)."""
from __future__ import annotations

import ctypes
import hashlib
import json
import os
import platform
import struct
from enum import IntEnum
from pathlib import Path
from typing import Optional

import numpy as np

# Canonical tower & hero vocabulary so identity embeddings transfer cleanly across maps and heroes.
CANONICAL_TOWERS = [
    "DartMonkey", "BoomerangMonkey", "BombShooter", "TackShooter", "IceMonkey", "GlueGunner", "Desperado",
    "SniperMonkey", "MonkeySub", "MonkeyBuccaneer", "MonkeyAce", "HeliPilot", "MortarMonkey", "DartlingGunner",
    "WizardMonkey", "SuperMonkey", "NinjaMonkey", "Alchemist", "Druid", "Mermonkey",
    "BananaFarm", "SpikeFactory", "MonkeyVillage", "EngineerMonkey", "BeastHandler",
    "BloonScrapper", "SkyWarden",
    "Quincy", "Gwendolin", "StrikerJones", "ObynGreenfoot", "CaptainChurchill", "Benjamin",
    "Ezili", "PatFusty", "Adora", "AdmiralBrickell", "Etienne", "Sauda", "Psi",
    "Geraldo", "Corvus", "Rosalia", "Silas",
]
TOWER_VOCAB_SIZE = 64
_TOWER_TO_ID = {name: i + 1 for i, name in enumerate(CANONICAL_TOWERS)}  # 0 reserved for padding/unknown


def tower_name_to_id(name: str) -> int:
    if name in _TOWER_TO_ID:
        return _TOWER_TO_ID[name]
    h = int(hashlib.blake2b(name.encode("utf-8"), digest_size=4).hexdigest(), 16)
    return 1 + len(CANONICAL_TOWERS) + (h % (TOWER_VOCAB_SIZE - 1 - len(CANONICAL_TOWERS)))


def _read_pcat_shop_names(raw: bytes) -> list[str]:
    if len(raw) >= 20 and raw[:4] == b"PCAT":
        meta_len = struct.unpack_from("<I", raw, 16)[0]
        if 0 < meta_len <= len(raw) - 20:
            try:
                info = json.loads(raw[20 : 20 + meta_len].decode("utf-8"))
                items = info.get("items", [])
                if items and isinstance(items, list):
                    return [str(it.get("tower", f"Shop{i}")) for i, it in enumerate(items)]
            except Exception:
                pass
    return []

PC_ABI = 4
PC_HOLD = 0xFFFFFFFF
PC_GRID_W = 75
PC_GRID_H = 58
PC_GRID_CELLS = PC_GRID_W * PC_GRID_H
PC_STATIC_CHANNELS = 10
PC_DYNAMIC_CHANNELS = 8
PC_CELL_SIZE = 4.0
PC_MIN_X = -150.0
PC_MIN_Y = -116.0


class Op(IntEnum):
    START = 0
    PLACE = 1
    UPGRADE = 2
    TARGET = 3
    SELL = 4
    CURSOR = 5
    AIM = 6
    COLLECT = 7
    ABILITY = 8
    MERGE = 9
    PET = 10
    LEVEL = 11
    REMOVE = 12
    GIZMO = 13
    SPELL = 14
    ITEM = 15
    FOCUS = 16
    MARKED = 17
    DEPOSIT = 18
    TOGGLE = 19
    PARAGON = 20
    POWER = 21
    LINK = 22
    AMBUSH = 23


class PcAction(ctypes.Structure):
    _fields_ = [
        ("op", ctypes.c_uint32),
        ("shop", ctypes.c_uint32),
        ("id", ctypes.c_int64),
        ("path", ctypes.c_uint32),
        ("previous", ctypes.c_uint32),
        ("x", ctypes.c_float),
        ("y", ctypes.c_float),
        ("target", ctypes.c_int64),
        ("x2", ctypes.c_float),
        ("y2", ctypes.c_float),
        ("points", ctypes.c_uint32),
    ]

    @classmethod
    def hold(cls) -> "PcAction":
        return cls(op=PC_HOLD, shop=PC_HOLD, id=-1, path=PC_HOLD, previous=0, x=0.0, y=0.0, target=-1, x2=0.0, y2=0.0, points=0)


class PcGlobalRow(ctypes.Structure):
    _fields_ = [
        ("round", ctypes.c_float),
        ("end", ctypes.c_float),
        ("cash", ctypes.c_float),
        ("lives", ctypes.c_float),
        ("shield", ctypes.c_float),
        ("tick", ctypes.c_float),
        ("phase", ctypes.c_float),
        ("active", ctypes.c_float),
        ("covered", ctypes.c_float),
    ]


class PcTowerRow(ctypes.Structure):
    _fields_ = [
        ("shop", ctypes.c_float),
        ("profile", ctypes.c_float),
        ("top", ctypes.c_float),
        ("middle", ctypes.c_float),
        ("bottom", ctypes.c_float),
        ("x", ctypes.c_float),
        ("y", ctypes.c_float),
        ("target", ctypes.c_float),
        ("range", ctypes.c_float),
        ("camo", ctypes.c_float),
        ("worth", ctypes.c_float),
        ("sale", ctypes.c_float),
        ("damage", ctypes.c_float),
        ("pops", ctypes.c_float),
        ("earned", ctypes.c_float),
        ("bank", ctypes.c_float),
        ("upgrade_top", ctypes.c_float),
        ("upgrade_middle", ctypes.c_float),
        ("upgrade_bottom", ctypes.c_float),
        ("hero_level", ctypes.c_float),
        ("hero_xp", ctypes.c_float),
        ("hero_required", ctypes.c_float),
        ("hero_price", ctypes.c_float),
    ]


class PcGroupRow(ctypes.Structure):
    _fields_ = [
        ("layer", ctypes.c_float),
        ("count", ctypes.c_float),
        ("start", ctypes.c_float),
        ("end", ctypes.c_float),
        ("hp", ctypes.c_float),
        ("speed", ctypes.c_float),
        ("leak", ctypes.c_float),
        ("camo", ctypes.c_float),
        ("moab", ctypes.c_float),
        ("lead", ctypes.c_float),
        ("regrow", ctypes.c_float),
    ]


class PcShopRow(ctypes.Structure):
    _fields_ = [
        ("profile", ctypes.c_float),
        ("price", ctypes.c_float),
        ("available", ctypes.c_float),
        ("free", ctypes.c_float),
        ("remaining", ctypes.c_float),
        ("range", ctypes.c_float),
        ("camo", ctypes.c_float),
        ("radius", ctypes.c_float),
    ]


class PcChoiceRow(ctypes.Structure):
    _fields_ = [
        ("op", ctypes.c_float),
        ("slot", ctypes.c_float),
        ("shop", ctypes.c_float),
        ("path", ctypes.c_float),
        ("previous", ctypes.c_float),
        ("x", ctypes.c_float),
        ("y", ctypes.c_float),
        ("cost", ctypes.c_float),
        ("coverage", ctypes.c_float),
    ]


class PcView(ctypes.Structure):
    _fields_ = [
        ("global_", PcGlobalRow),
        ("towers", ctypes.POINTER(PcTowerRow)),
        ("groups", ctypes.POINTER(PcGroupRow)),
        ("shop", ctypes.POINTER(PcShopRow)),
        ("choices", ctypes.POINTER(PcChoiceRow)),
        ("actions", ctypes.POINTER(PcAction)),
        ("tower_count", ctypes.c_uint32),
        ("group_count", ctypes.c_uint32),
        ("shop_count", ctypes.c_uint32),
        ("count", ctypes.c_uint32),
        ("build_count", ctypes.c_uint32),
        ("greedy", ctypes.c_uint32),
    ]


class PcPoint(ctypes.Structure):
    _fields_ = [("x", ctypes.c_float), ("y", ctypes.c_float)]


class PcTacticalOptions(ctypes.Structure):
    _fields_ = [
        ("anchors", ctypes.POINTER(PcPoint)),
        ("investments", ctypes.POINTER(ctypes.c_uint32)),
        ("anchor_count", ctypes.c_uint32),
        ("investment_count", ctypes.c_uint32),
        ("controller_only", ctypes.c_uint32),
    ]


class PcLiveRow(ctypes.Structure):
    _fields_ = [
        ("frame", ctypes.c_float),
        ("clock", ctypes.c_float),
        ("cursor", ctypes.c_float),
        ("x", ctypes.c_float),
        ("y", ctypes.c_float),
        ("mana", ctypes.c_float),
        ("draining", ctypes.c_float),
        ("rabbits", ctypes.c_float),
        ("magus_mana", ctypes.c_float),
        ("magus_mode", ctypes.c_float),
    ]


class PcControlRow(ctypes.Structure):
    _fields_ = [
        ("focus", ctypes.c_float),
        ("marked", ctypes.c_float),
        ("pursuit", ctypes.c_float),
        ("lifted", ctypes.c_float),
        ("points", ctypes.c_float),
        ("x", ctypes.c_float),
        ("y", ctypes.c_float),
        ("x2", ctypes.c_float),
        ("y2", ctypes.c_float),
        ("degree", ctypes.c_float),
        ("ready_in", ctypes.c_float),
        ("scrap", ctypes.c_float),
        ("stone", ctypes.c_float),
        ("pickles", ctypes.c_float),
        ("potion", ctypes.c_float),
        ("fertilizer", ctypes.c_float),
    ]


class PcArgumentsRow(ctypes.Structure):
    _fields_ = [
        ("ability", ctypes.c_float),
        ("target", ctypes.c_float),
        ("unit", ctypes.c_float),
        ("points", ctypes.c_float),
        ("x2", ctypes.c_float),
        ("y2", ctypes.c_float),
        ("controller", ctypes.c_float),
        ("degree", ctypes.c_float),
        ("object", ctypes.c_float),
    ]


class PcAbilityRow(ctypes.Structure):
    _fields_ = [
        ("slot", ctypes.c_float),
        ("index", ctypes.c_float),
        ("ready", ctypes.c_float),
        ("enabled", ctypes.c_float),
        ("toggled", ctypes.c_float),
        ("active", ctypes.c_float),
        ("usable", ctypes.c_float),
        ("passive", ctypes.c_float),
        ("hidden", ctypes.c_float),
        ("supported", ctypes.c_float),
        ("charges", ctypes.c_float),
        ("cooldown", ctypes.c_float),
        ("remaining", ctypes.c_float),
        ("between", ctypes.c_float),
        ("lives", ctypes.c_float),
        ("tower", ctypes.c_float),
        ("points", ctypes.c_float),
    ]


class PcEnemyRow(ctypes.Structure):
    _fields_ = [
        ("layer", ctypes.c_float),
        ("path", ctypes.c_float),
        ("hp", ctypes.c_float),
        ("x", ctypes.c_float),
        ("y", ctypes.c_float),
        ("distance", ctypes.c_float),
        ("left", ctypes.c_float),
        ("leak", ctypes.c_float),
        ("speed", ctypes.c_float),
        ("camo", ctypes.c_float),
        ("moab", ctypes.c_float),
        ("lead", ctypes.c_float),
        ("frozen", ctypes.c_float),
        ("invulnerable", ctypes.c_float),
    ]


class PcProjectileRow(ctypes.Structure):
    _fields_ = [
        ("slot", ctypes.c_float),
        ("x", ctypes.c_float),
        ("y", ctypes.c_float),
        ("dx", ctypes.c_float),
        ("dy", ctypes.c_float),
        ("radius", ctypes.c_float),
        ("pierce", ctypes.c_float),
        ("ttl", ctypes.c_float),
    ]


class PcItemRow(ctypes.Structure):
    _fields_ = [
        ("item", ctypes.c_float),
        ("cost", ctypes.c_float),
        ("level", ctypes.c_float),
        ("stock", ctypes.c_float),
        ("max", ctypes.c_float),
        ("purchases", ctypes.c_float),
        ("available", ctypes.c_float),
        ("replenish", ctypes.c_float),
    ]


class PcUnitRow(ctypes.Structure):
    _fields_ = [
        ("slot", ctypes.c_float),
        ("parent", ctypes.c_float),
        ("item", ctypes.c_float),
        ("x", ctypes.c_float),
        ("y", ctypes.c_float),
        ("rounds", ctypes.c_float),
        ("sale", ctypes.c_float),
        ("power", ctypes.c_float),
        ("stone", ctypes.c_float),
        ("pickles", ctypes.c_float),
        ("potion", ctypes.c_float),
        ("fertilizer", ctypes.c_float),
    ]


class PcSpellRow(ctypes.Structure):
    _fields_ = [
        ("spell", ctypes.c_float),
        ("level", ctypes.c_float),
        ("cost", ctypes.c_float),
        ("active", ctypes.c_float),
        ("usable", ctypes.c_float),
        ("cooldown", ctypes.c_float),
        ("remaining", ctypes.c_float),
    ]


class PcPetRow(ctypes.Structure):
    _fields_ = [
        ("slot", ctypes.c_float),
        ("path", ctypes.c_float),
        ("parent", ctypes.c_float),
        ("power", ctypes.c_float),
        ("required", ctypes.c_float),
        ("maximum", ctypes.c_float),
        ("x", ctypes.c_float),
        ("y", ctypes.c_float),
    ]


class PcObjectRow(ctypes.Structure):
    _fields_ = [
        ("x", ctypes.c_float),
        ("y", ctypes.c_float),
        ("price", ctypes.c_float),
        ("usable", ctypes.c_float),
        ("remaining", ctypes.c_float),
    ]


class PcTacticalView(ctypes.Structure):
    _fields_ = [
        ("core", PcView),
        ("live", PcLiveRow),
        ("controls", ctypes.POINTER(PcControlRow)),
        ("arguments", ctypes.POINTER(PcArgumentsRow)),
        ("abilities", ctypes.POINTER(PcAbilityRow)),
        ("bloons", ctypes.POINTER(PcEnemyRow)),
        ("projectiles", ctypes.POINTER(PcProjectileRow)),
        ("items", ctypes.POINTER(PcItemRow)),
        ("units", ctypes.POINTER(PcUnitRow)),
        ("spells", ctypes.POINTER(PcSpellRow)),
        ("pets", ctypes.POINTER(PcPetRow)),
        ("objects", ctypes.POINTER(PcObjectRow)),
        ("argument_count", ctypes.c_uint32),
        ("ability_count", ctypes.c_uint32),
        ("bloon_count", ctypes.c_uint32),
        ("projectile_count", ctypes.c_uint32),
        ("item_count", ctypes.c_uint32),
        ("unit_count", ctypes.c_uint32),
        ("spell_count", ctypes.c_uint32),
        ("pet_count", ctypes.c_uint32),
        ("object_count", ctypes.c_uint32),
    ]


def cell_to_world(cell: int, dx: float = 0.0, dy: float = 0.0) -> tuple[float, float]:
    gy, gx = divmod(int(cell), PC_GRID_W)
    x = PC_MIN_X + (gx + 0.5) * PC_CELL_SIZE + float(dx)
    y = PC_MIN_Y + (gy + 0.5) * PC_CELL_SIZE + float(dy)
    return x, y


def world_to_cell(x: float, y: float) -> Optional[int]:
    gx = int((x - PC_MIN_X) / PC_CELL_SIZE)
    gy = int((y - PC_MIN_Y) / PC_CELL_SIZE)
    if 0 <= gx < PC_GRID_W and 0 <= gy < PC_GRID_H:
        return gy * PC_GRID_W + gx
    return None


_LIB: Optional[ctypes.CDLL] = None


def _default_lib_candidates() -> list[Path]:
    env_path = os.environ.get("POPCOUNT_LIB")
    candidates: list[Path] = []
    if env_path:
        candidates.append(Path(env_path))
    repo_root = Path(__file__).resolve().parent.parent
    sys_name = platform.system()
    if sys_name == "Darwin":
        names = ["libpopcount.dylib", "libpopcount-dev.dylib"]
    elif sys_name == "Windows":
        names = ["popcount.dll", "popcount-dev.dll"]
    else:
        names = ["libpopcount.so", "libpopcount-dev.so"]
    for base in [repo_root / "zig-out", repo_root / "zig-out" / "lib", Path.cwd() / "zig-out"]:
        for name in names:
            candidates.append(base / name)
    return candidates


def load_lib(path: Optional[str | Path] = None) -> ctypes.CDLL:
    global _LIB
    if _LIB is not None and path is None:
        return _LIB
    lib_path: Optional[Path] = Path(path) if path is not None else None
    if lib_path is None:
        for cand in _default_lib_candidates():
            if cand.is_file():
                lib_path = cand
                break
    if lib_path is None or not lib_path.is_file():
        tried = ", ".join(str(p) for p in _default_lib_candidates())
        raise FileNotFoundError(
            f"Could not locate Popcount shared library. Build with `zig build lib -j1`. Checked: {tried}"
        )

    lib = ctypes.CDLL(str(lib_path))
    c_err = ctypes.c_char_p
    c_vp = ctypes.c_void_p

    lib.pc_match_abi.argtypes = []
    lib.pc_match_abi.restype = ctypes.c_uint32

    lib.pc_catalog_open.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t, ctypes.POINTER(c_vp)]
    lib.pc_catalog_open.restype = c_err
    lib.pc_catalog_drop.argtypes = [c_vp]
    lib.pc_catalog_drop.restype = None

    lib.pc_env_create.argtypes = [c_vp, ctypes.POINTER(ctypes.c_int32), ctypes.POINTER(c_vp)]
    lib.pc_env_create.restype = c_err
    lib.pc_env_reset.argtypes = [c_vp, ctypes.POINTER(ctypes.c_int32)]
    lib.pc_env_reset.restype = c_err
    lib.pc_env_fork.argtypes = [c_vp, ctypes.POINTER(c_vp)]
    lib.pc_env_fork.restype = c_err
    lib.pc_env_drop.argtypes = [c_vp]
    lib.pc_env_drop.restype = None
    lib.pc_env_apply_action.argtypes = [c_vp, ctypes.POINTER(PcAction)]
    lib.pc_env_apply_action.restype = c_err
    lib.pc_env_step.argtypes = [c_vp, ctypes.c_uint32, ctypes.c_bool]
    lib.pc_env_step.restype = c_err
    lib.pc_env_site.argtypes = [c_vp, ctypes.c_uint32, ctypes.c_float, ctypes.c_float, ctypes.c_int64, ctypes.POINTER(ctypes.c_float)]
    lib.pc_env_site.restype = ctypes.c_bool
    lib.pc_env_state.argtypes = [c_vp, ctypes.POINTER(ctypes.POINTER(ctypes.c_uint8)), ctypes.POINTER(ctypes.c_size_t)]
    lib.pc_env_state.restype = c_err
    lib.pc_env_tactical.argtypes = [c_vp, ctypes.POINTER(PcTacticalOptions), ctypes.POINTER(PcTacticalView)]
    lib.pc_env_tactical.restype = c_err
    lib.pc_env_static_raster.argtypes = [c_vp, ctypes.POINTER(ctypes.c_float), ctypes.c_size_t]
    lib.pc_env_static_raster.restype = c_err
    lib.pc_env_dynamic_raster.argtypes = [c_vp, ctypes.POINTER(ctypes.c_float), ctypes.c_size_t]
    lib.pc_env_dynamic_raster.restype = c_err
    lib.pc_env_site_mask.argtypes = [c_vp, ctypes.c_uint32, ctypes.POINTER(ctypes.c_uint8), ctypes.POINTER(ctypes.c_float), ctypes.c_size_t]
    lib.pc_env_site_mask.restype = c_err

    lib.pc_batch_create_tactical.argtypes = [c_vp, ctypes.POINTER(ctypes.c_int32), ctypes.c_size_t, ctypes.POINTER(PcTacticalOptions), ctypes.POINTER(c_vp)]
    lib.pc_batch_create_tactical.restype = c_err
    lib.pc_batch_tactical_views.argtypes = [c_vp]
    lib.pc_batch_tactical_views.restype = ctypes.POINTER(PcTacticalView)
    lib.pc_batch_step_timed.argtypes = [c_vp, ctypes.POINTER(ctypes.c_uint32), ctypes.POINTER(ctypes.c_uint32), ctypes.c_size_t, ctypes.c_bool]
    lib.pc_batch_step_timed.restype = c_err
    lib.pc_batch_step_actions.argtypes = [c_vp, ctypes.POINTER(PcAction), ctypes.POINTER(ctypes.c_uint32), ctypes.c_size_t, ctypes.c_bool]
    lib.pc_batch_step_actions.restype = c_err
    lib.pc_batch_fork_lane.argtypes = [c_vp, ctypes.c_size_t, ctypes.POINTER(c_vp)]
    lib.pc_batch_fork_lane.restype = c_err
    lib.pc_batch_site.argtypes = [c_vp, ctypes.c_size_t, ctypes.c_uint32, ctypes.c_float, ctypes.c_float, ctypes.c_int64, ctypes.POINTER(ctypes.c_float)]
    lib.pc_batch_site.restype = ctypes.c_bool
    lib.pc_batch_static_raster.argtypes = [c_vp, ctypes.c_size_t, ctypes.POINTER(ctypes.c_float), ctypes.c_size_t]
    lib.pc_batch_static_raster.restype = c_err
    lib.pc_batch_dynamic_raster.argtypes = [c_vp, ctypes.POINTER(ctypes.c_float), ctypes.c_size_t]
    lib.pc_batch_dynamic_raster.restype = c_err
    lib.pc_batch_site_mask.argtypes = [c_vp, ctypes.c_size_t, ctypes.c_uint32, ctypes.POINTER(ctypes.c_uint8), ctypes.POINTER(ctypes.c_float), ctypes.c_size_t]
    lib.pc_batch_site_mask.restype = c_err
    lib.pc_batch_reset.argtypes = [c_vp, ctypes.c_size_t, ctypes.c_int32]
    lib.pc_batch_reset.restype = c_err
    lib.pc_batch_set_jobs.argtypes = [c_vp, ctypes.c_uint32]
    lib.pc_batch_set_jobs.restype = c_err
    lib.pc_batch_lane_error.argtypes = [c_vp, ctypes.c_size_t]
    lib.pc_batch_lane_error.restype = c_err
    lib.pc_batch_drop.argtypes = [c_vp]
    lib.pc_batch_drop.restype = None

    abi = lib.pc_match_abi()
    if abi != PC_ABI:
        raise RuntimeError(f"Expected Popcount ABI {PC_ABI}, got {abi}")
    if path is None:
        _LIB = lib
    return lib


def _check(err: Optional[bytes], context: str = "") -> None:
    if err is not None:
        msg = err.decode("utf-8", errors="replace")
        raise RuntimeError(f"Popcount error{f' ({context})' if context else ''}: {msg}")


class Catalog:
    def __init__(self, path: str | Path, lib: Optional[ctypes.CDLL] = None):
        self.lib = lib or load_lib()
        self.path = Path(path)
        raw = self.path.read_bytes()
        buf = (ctypes.c_uint8 * len(raw)).from_buffer_copy(raw)
        ptr = ctypes.c_void_p()
        _check(self.lib.pc_catalog_open(buf, len(raw), ctypes.byref(ptr)), f"open {self.path.name}")
        self.ptr = ptr
        # Inspect once via a temporary env to grab map name, mode, start/end, shop names & static raster
        env = Env.create(self, seed=1)
        try:
            self.initial_state = env.state_dict()
            self.map_name: str = self.initial_state.get("map", self.path.stem)
            self.mode: str = self.initial_state.get("mode", "Clicks")
            self.start_round: int = int(self.initial_state.get("round", 6))
            self.end_round: int = int(self.initial_state.get("endRound", self.initial_state.get("end", 100)))
            names = _read_pcat_shop_names(raw)
            if not names:
                prices = self.initial_state.get("prices", {})
                if isinstance(prices, dict):
                    names = list(prices.keys())
            self.shop_names: list[str] = names
            self.shop_vocab_ids: list[int] = [tower_name_to_id(n) for n in names]
            self.static_raster: np.ndarray = env.static_raster()
        finally:
            env.close()

    def close(self) -> None:
        if getattr(self, "ptr", None):
            self.lib.pc_catalog_drop(self.ptr)
            self.ptr = None

    def __del__(self) -> None:
        self.close()


class Env:
    def __init__(self, ptr: ctypes.c_void_p, lib: ctypes.CDLL, catalog: Optional[Catalog] = None):
        self.ptr = ptr
        self.lib = lib
        self._catalog = catalog

    @classmethod
    def create(cls, catalog: Catalog, seed: Optional[int] = None) -> "Env":
        ptr = ctypes.c_void_p()
        seed_arg = ctypes.byref(ctypes.c_int32(seed)) if seed is not None else None
        _check(catalog.lib.pc_env_create(catalog.ptr, seed_arg, ctypes.byref(ptr)), "pc_env_create")
        return cls(ptr, catalog.lib, catalog)

    def fork(self) -> "Env":
        ptr = ctypes.c_void_p()
        _check(self.lib.pc_env_fork(self.ptr, ctypes.byref(ptr)), "pc_env_fork")
        return Env(ptr, self.lib, self._catalog)

    def reset(self, seed: Optional[int] = None) -> None:
        seed_arg = ctypes.byref(ctypes.c_int32(seed)) if seed is not None else None
        _check(self.lib.pc_env_reset(self.ptr, seed_arg), "pc_env_reset")

    def apply_action(self, action: PcAction) -> None:
        _check(self.lib.pc_env_apply_action(self.ptr, ctypes.byref(action)), "pc_env_apply_action")

    def step(self, ticks: int, until_idle: bool = True) -> None:
        _check(self.lib.pc_env_step(self.ptr, int(ticks), bool(until_idle)), "pc_env_step")

    def site(self, shop: int, x: float, y: float, exclude: int = -1) -> tuple[bool, float]:
        price = ctypes.c_float(0.0)
        ok = bool(self.lib.pc_env_site(self.ptr, int(shop), float(x), float(y), int(exclude), ctypes.byref(price)))
        return ok, float(price.value)

    def tactical(self) -> PcTacticalView:
        view = PcTacticalView()
        _check(self.lib.pc_env_tactical(self.ptr, None, ctypes.byref(view)), "pc_env_tactical")
        return view

    def static_raster(self) -> np.ndarray:
        out = np.empty((PC_STATIC_CHANNELS, PC_GRID_H, PC_GRID_W), dtype=np.float32)
        _check(
            self.lib.pc_env_static_raster(self.ptr, out.ctypes.data_as(ctypes.POINTER(ctypes.c_float)), out.size),
            "pc_env_static_raster",
        )
        return out

    def dynamic_raster(self, out: Optional[np.ndarray] = None) -> np.ndarray:
        if out is None:
            out = np.empty((PC_DYNAMIC_CHANNELS, PC_GRID_H, PC_GRID_W), dtype=np.float32)
        _check(
            self.lib.pc_env_dynamic_raster(self.ptr, out.ctypes.data_as(ctypes.POINTER(ctypes.c_float)), out.size),
            "pc_env_dynamic_raster",
        )
        return out

    def site_mask(self, shop: int, need_prices: bool = False) -> tuple[np.ndarray, Optional[np.ndarray]]:
        mask = np.empty((PC_GRID_H, PC_GRID_W), dtype=np.uint8)
        prices = np.empty((PC_GRID_H, PC_GRID_W), dtype=np.float32) if need_prices else None
        p_ptr = prices.ctypes.data_as(ctypes.POINTER(ctypes.c_float)) if prices is not None else None
        _check(
            self.lib.pc_env_site_mask(
                self.ptr, int(shop), mask.ctypes.data_as(ctypes.POINTER(ctypes.c_uint8)), p_ptr, mask.size
            ),
            "pc_env_site_mask",
        )
        return mask, prices

    def state_dict(self) -> dict:
        ptr = ctypes.POINTER(ctypes.c_uint8)()
        length = ctypes.c_size_t(0)
        _check(self.lib.pc_env_state(self.ptr, ctypes.byref(ptr), ctypes.byref(length)), "pc_env_state")
        raw = ctypes.string_at(ptr, length.value)
        return json.loads(raw.decode("utf-8"))

    def close(self) -> None:
        if getattr(self, "ptr", None):
            self.lib.pc_env_drop(self.ptr)
            self.ptr = None

    def __del__(self) -> None:
        self.close()


class Batch:
    def __init__(self, catalog: Catalog, seeds: list[int], jobs: int = 1):
        self.lib = catalog.lib
        self.catalog = catalog
        self.count = len(seeds)
        seed_arr = (ctypes.c_int32 * self.count)(*seeds)
        ptr = ctypes.c_void_p()
        _check(
            self.lib.pc_batch_create_tactical(catalog.ptr, seed_arr, self.count, None, ctypes.byref(ptr)),
            "pc_batch_create_tactical",
        )
        self.ptr = ptr
        self._views_ptr = self.lib.pc_batch_tactical_views(self.ptr)
        self._actions_buf = (PcAction * self.count)()
        self._ticks_buf = (ctypes.c_uint32 * self.count)()
        self._dyn_buf = np.empty((self.count, PC_DYNAMIC_CHANNELS, PC_GRID_H, PC_GRID_W), dtype=np.float32)
        if jobs > 1:
            self.set_jobs(jobs)

    def set_jobs(self, jobs: int) -> None:
        _check(self.lib.pc_batch_set_jobs(self.ptr, int(max(1, min(64, jobs)))), "pc_batch_set_jobs")

    def view(self, lane: int) -> PcTacticalView:
        return self._views_ptr[lane]

    def step_actions(self, actions: list[PcAction], ticks: list[int], until_idle: bool = True) -> None:
        for i, (act, dt) in enumerate(zip(actions, ticks)):
            self._actions_buf[i] = act
            self._ticks_buf[i] = int(dt)
        _check(
            self.lib.pc_batch_step_actions(self.ptr, self._actions_buf, self._ticks_buf, self.count, bool(until_idle)),
            "pc_batch_step_actions",
        )

    def dynamic_rasters(self) -> np.ndarray:
        _check(
            self.lib.pc_batch_dynamic_raster(
                self.ptr,
                self._dyn_buf.ctypes.data_as(ctypes.POINTER(ctypes.c_float)),
                self._dyn_buf.size,
            ),
            "pc_batch_dynamic_raster",
        )
        return self._dyn_buf

    def static_raster(self, lane: int = 0) -> np.ndarray:
        out = np.empty((PC_STATIC_CHANNELS, PC_GRID_H, PC_GRID_W), dtype=np.float32)
        _check(
            self.lib.pc_batch_static_raster(
                self.ptr, int(lane), out.ctypes.data_as(ctypes.POINTER(ctypes.c_float)), out.size
            ),
            "pc_batch_static_raster",
        )
        return out

    def site_mask(self, lane: int, shop: int, out_mask: Optional[np.ndarray] = None, out_prices: Optional[np.ndarray] = None) -> np.ndarray:
        if out_mask is None:
            out_mask = np.empty((PC_GRID_H, PC_GRID_W), dtype=np.uint8)
        p_ptr = out_prices.ctypes.data_as(ctypes.POINTER(ctypes.c_float)) if out_prices is not None else None
        _check(
            self.lib.pc_batch_site_mask(
                self.ptr,
                int(lane),
                int(shop),
                out_mask.ctypes.data_as(ctypes.POINTER(ctypes.c_uint8)),
                p_ptr,
                out_mask.size,
            ),
            "pc_batch_site_mask",
        )
        return out_mask

    def site(self, lane: int, shop: int, x: float, y: float, exclude: int = -1) -> tuple[bool, float]:
        price = ctypes.c_float(0.0)
        ok = bool(
            self.lib.pc_batch_site(
                self.ptr, int(lane), int(shop), float(x), float(y), int(exclude), ctypes.byref(price)
            )
        )
        return ok, float(price.value)

    def fork_lane(self, lane: int) -> Env:
        ptr = ctypes.c_void_p()
        _check(self.lib.pc_batch_fork_lane(self.ptr, int(lane), ctypes.byref(ptr)), "pc_batch_fork_lane")
        return Env(ptr, self.lib, self.catalog)

    def reset(self, lane: int, seed: int) -> None:
        _check(self.lib.pc_batch_reset(self.ptr, int(lane), int(seed)), "pc_batch_reset")

    def lane_error(self, lane: int) -> Optional[str]:
        err = self.lib.pc_batch_lane_error(self.ptr, int(lane))
        return err.decode("utf-8", errors="replace") if err is not None else None

    def close(self) -> None:
        if getattr(self, "ptr", None):
            self.lib.pc_batch_drop(self.ptr)
            self.ptr = None

    def __del__(self) -> None:
        self.close()
