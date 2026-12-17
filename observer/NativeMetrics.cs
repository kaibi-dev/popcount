using System.Diagnostics;
using Il2CppAssets.Scripts.Simulation;
using Il2CppAssets.Scripts.Simulation.Bloons;

namespace Popcount;

// Owned by one reset on the Unity thread. Counters are nested, in Stopwatch units.
// The unrecorded pass measures Simulate without the fire/trace collectors.
internal sealed class NativeMetrics
{
    private readonly List<object> rng = new();
    private static nint previousList;
    private bool? sameBloonList;
    internal long Init, Simulate, Tick, Trace, Dispatch, Serialize, Write, Bytes;
    internal int Ticks, Recorded, Requests, Pages, MaxBatch;
    internal static long Now => Stopwatch.GetTimestamp();

    internal void Initial(Simulation sim)
    {
        var list = sim.factory.GetFactory<Bloon>().up.Pointer;
        if (previousList != 0) sameBloonList = list == previousList;
        previousList = list;
        Boundary(sim);
    }

    internal void Boundary(Simulation sim)
    {
        if (rng.Count >= 10001) throw new InvalidOperationException("Too many decision samples");
        rng.Add(new { tick = sim.time.elapsed, synced = sim.syncedRandom.PeekNext(),
            unsynced = sim.unsyncedRandom.PeekNext() });
    }

    internal object Snapshot() => new {
        frequency = Stopwatch.Frequency, init = Init, simulate = Simulate, tickLoop = Tick,
        trace = Trace, dispatch = Dispatch, serialize = Serialize, write = Write, bytes = Bytes,
        ticks = Ticks, recorded = Recorded, requests = Requests, pages = Pages,
        maxBatch = MaxBatch, sameBloonList, rng
    };
}
