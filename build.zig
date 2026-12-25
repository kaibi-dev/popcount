const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const dev = b.option(bool, "dev", "Use Zig's fast development backend and separate outputs") orelse false;
    const name = if (dev) "popcount-dev" else "popcount";
    // Zig 0.17's AArch64 development backend can exhaust memory on this engine.
    const backend: ?bool = if (dev) target.result.cpu.arch != .x86_64 else null;
    // LLVM is needed for some dev targets, but its full optimizer isn't.
    const optimize: std.builtin.Optimize = b.option(std.builtin.Optimize, "optimize", "debug, safe, fast or small") orelse
        if (backend orelse false) .debug else .fast;
    const strip = b.option(bool, "strip", "Omit debug symbols") orelse
        (optimize == .fast or optimize == .small or (backend orelse false));
    // AArch64 dev uses LLVM too. Parallelize its two largest compilation
    // units without enabling the optimizer or changing runtime safety.
    const split = (!dev and optimize == .fast) or (dev and target.result.cpu.arch == .aarch64 and optimize == .debug);
    const cold: std.builtin.Optimize = if (dev) .debug else .small;
    // A Linux shared library runs under the host TLS setup. Use pthreads
    // because Zig standalone startup never initializes its thread layout.
    const host_threads: ?bool = if (target.result.os.tag == .linux) true else null;
    const lib = b.addLibrary(.{
        .name = name,
        .linkage = .dynamic,
        .use_llvm = backend,
        .root_module = b.createModule(.{
            .link_libc = host_threads,
            .root_source_file = if (split) b.addWriteFiles().add("library.zig", "") else b.path("native/popcount.zig"),
            .strip = strip,
            .target = target,
            .optimize = optimize,
        }),
    });
    if (split) {
        // Linking an object directly into a Zig compile would serialize
        // the two optimizers. Leave only DLL startup for the link step.
        const api = b.addObject(.{
            .name = "popcount-api",
            .use_llvm = backend,
            .root_module = b.createModule(.{
                .link_libc = host_threads,
                .root_source_file = b.path("native/popcount.zig"),
                .target = target,
                .optimize = optimize,
                .strip = strip,
                .pic = true,
            }),
        });
        if (target.result.os.tag == .windows) api.dll_export_fns = true;
        const compiler = driverObject(b, target, strip, cold, "ingest", "native/ingest.zig", "compileBytes", "popcount_compile_bytes");
        compiler.root_module.pic = true;
        lib.root_module.addObject(api);
        lib.root_module.addObject(compiler);
    }
    const exe = b.addExecutable(.{
        .name = name,
        .use_llvm = backend,
        .root_module = b.createModule(.{
            .root_source_file = if (split) null else b.path("native/main.zig"),
            .strip = strip,
            .target = target,
            .optimize = optimize,
        }),
    });
    if (split) {
        const runtime = b.addObject(.{
            .name = "popcount-runtime",
            .use_llvm = backend,
            .root_module = b.createModule(.{
                .root_source_file = b.path("native/main.zig"),
                .target = target,
                .optimize = optimize,
                .strip = strip,
            }),
        });
        // Keep all commands that actually step a Match in one optimizer.
        // Otherwise each object would rebuild the entire simulation on edits.
        exe.root_module.addObject(runtime);
        exe.root_module.addObject(driverObject(b, target, strip, cold, "assets", "native/assets.zig", "assetMain", "popcount_assets_cli"));
        exe.root_module.addObject(driverObject(b, target, strip, cold, "catalog", "native/assets.zig", "catalogMain", "popcount_catalog_cli"));
        // Decode and validate PCAT once for both products and the preview CLI.
        // This object has no simulation code and survives edits to the engine.
        const archive = driverObject(b, target, strip, optimize, "archive", "native/ingest.zig", "archive.openBytes", "popcount_open_bytes");
        archive.root_module.pic = true;
        exe.root_module.addObject(archive);
        lib.root_module.addObject(archive);
        exe.bundle_compiler_rt = true;
        // Object-only Windows imports from std.Io are invisible to the
        // final link steps. Supply their system libraries explicitly.
        if (target.result.os.tag == .windows) {
            for ([_]*Build.Module{ exe.root_module, lib.root_module }) |module| {
                module.linkSystemLibrary("ntdll", .{});
                module.linkSystemLibrary("kernel32", .{});
            }
        }
    }
    const library = b.addInstallArtifact(lib, .{ .dest_dir = .{ .override = .prefix } });
    const cli = b.addInstallArtifact(exe, .{ .dest_dir = .{ .override = .prefix }, .pdb_dir = .disabled });
    b.step("lib", "Build only the native library").dependOn(&library.step);
    b.step("cli", "Build only the standalone simulator").dependOn(&cli.step);
    b.getInstallStep().dependOn(&library.step);
    b.getInstallStep().dependOn(&cli.step);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    checks(b, exe);
    const tests = b.addTest(.{
        .name = "simulation",
        .use_llvm = backend,
        .root_module = b.createModule(.{
            .root_source_file = b.path("native/tests.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const test_step = b.step("test", "Run core and simulation tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    @import("tools/build.zig").install(b, target, optimize, dev).dependOn(test_step);
    b.step("run", "Run the standalone simulator").dependOn(&run.step);
}

const Build = std.Build;
const Step = Build.Step;

// @export only the raw C entry point. The driver module must itself be
// independent of main.zig, since Zig hashes even unused file imports.
fn driverObject(b: *Build, target: Build.ResolvedTarget, strip: bool, optimize: std.builtin.Optimize, comptime name: []const u8, source: []const u8, comptime entry: []const u8, comptime symbol: []const u8) *Step.Compile {
    const wrapper = b.addWriteFiles().add(
        name ++ "_root.zig",
        "pub const external_archive = true; comptime { @export(&@import(\"driver\")." ++ entry ++ ", .{ .name = \"" ++ symbol ++ "\" }); }",
    );
    const obj = b.addObject(.{
        .name = "popcount-" ++ name,
        .use_llvm = if (optimize == .debug) true else null,
        .root_module = b.createModule(.{
            .root_source_file = wrapper,
            .target = target,
            .optimize = optimize,
            .strip = strip,
        }),
    });
    obj.root_module.addAnonymousImport("driver", .{ .root_source_file = b.path(source) });
    return obj;
}

fn command(b: *Build, exe: *Step.Compile, name: []const u8) *Step.Run {
    const task = b.addRunArtifact(exe);
    task.addArg(name);
    task.expectExitCode(0);
    return task;
}

fn pack(b: *Build, exe: *Step.Compile, snapshot: Build.LazyPath, models: Build.LazyPath) Build.LazyPath {
    const task = command(b, exe, "pack");
    task.addFileArg(snapshot);
    task.addFileArg(models);
    return task.addOutputFileArg("test.pcat");
}

fn checks(b: *Build, exe: *Step.Compile) void {
    const step = b.step("check", "Check formatting, run a native episode, verify labels and probe upgrades");
    const fmt = b.addFmt(.{ .paths = &.{ b.path("build.zig"), b.path("native") }, .check = true });
    step.dependOn(&fmt.step);
    const fixture = pack(b, exe, b.path("examples/observation.json"), b.path("examples/models.json"));
    const record = command(b, exe, "run");
    record.addFileArg(fixture);
    const trace = record.captureStdOut(.{ .basename = "episode.json" });
    const labels = command(b, exe, "labels");
    labels.addFileArg(fixture);
    labels.addFileArg(trace);
    _ = labels.captureStdOut(.{ .basename = "labels.jsonl" });
    step.dependOn(&labels.step);
    const batch = command(b, exe, "bench");
    batch.addFileArg(fixture);
    batch.addArg("4");
    step.dependOn(&batch.step);

    const catalog = b.option(Build.LazyPath, "catalog", "Compiled catalog for the native upgrade sweep") orelse fixture;
    const sweep = command(b, exe, "sweep");
    sweep.addFileArg(catalog);
    if (b.option([]const u8, "family", "Only sweep this tower family")) |family| sweep.addArg(family);
    _ = sweep.captureStdOut(.{ .basename = "sweep.json" });
    step.dependOn(&sweep.step);

    if (b.option(Build.LazyPath, "recording", "Directory with the Logs observer and controller recording")) |dir| {
        const snapshot = dir.path(b, "combined-snapshot.json");
        const raw = command(b, exe, "import-models");
        raw.addFileArg(snapshot);
        raw.addFileArg(dir.path(b, "models.json"));
        const models = raw.addOutputFileArg("imported.json");
        raw.addFileArg(dir.path(b, "settings1.json"));
        const verify = command(b, exe, "live-labels");
        verify.addFileArg(pack(b, exe, snapshot, models));
        verify.addFileArg(dir.path(b, "combined-trace.json"));
        verify.addFileArg(dir.path(b, "frames.jsonl"));
        _ = verify.captureStdOut(.{ .basename = "demonstrations.jsonl" });
        step.dependOn(&verify.step);
    }
}
