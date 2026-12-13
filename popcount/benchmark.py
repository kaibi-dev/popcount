"""Single-thread timing of one complete opening set, with distinct cold and hot costs."""

from statistics import median
from time import perf_counter_ns

from .episodes import search_openings
from .local import Popcount
from .native import OpeningBatch, ZigPopcount, search_native


def timed(fn, repetitions):
    samples = []
    for _ in range(repetitions):
        start = perf_counter_ns()
        value = fn()
        samples.append(perf_counter_ns() - start)
    return value, median(samples) / 1_000_000


def benchmark(rules, layout, repetitions, compare):
    if repetitions < 1:
        raise ValueError("Expected positive repetitions")
    env = ZigPopcount(rules, layout)
    batch = OpeningBatch(env)
    batch.evaluate()
    results, warm = timed(batch.evaluate, repetitions)
    ticks = sum(r.tick for r in results)
    (trace, stats), full = timed(lambda: search_native(ZigPopcount(rules, layout)), 7)
    report = dict(map=layout["map"], patch=rules["version"], openings=len(results),
                  wins=stats["victories"], ticks=ticks, repeats=repetitions,
                  warm_batch_ms=round(warm, 4), warm_episodes_per_second=round(len(results)*1000/warm),
                  warm_ticks_per_second=round(ticks*1000/warm), full_search_ms=round(full, 3))
    if compare:
        (reference, ref_stats), slow = timed(lambda: search_openings(Popcount(rules, layout)), 3)
        if reference != trace or stats != ref_stats:
            raise RuntimeError("Different winning trace or search summary")
        report.update(python_search_ms=round(slow, 3), full_search_speedup=round(slow/full, 1))
    return report
