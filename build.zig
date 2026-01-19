const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const root_zig = b.path("src/root.zig");
    const main_zig = b.path("src/main.zig");
    const wasm_zig = b.path("src/wasm.zig");

    const core = b.addModule("zsh_lisp", .{
        .root_source_file = root_zig,
        .target = target,
    });

    const exe = b.addExecutable(.{
        .name = "zsh-lisp",
        .root_module = b.createModule(.{
            .root_source_file = main_zig,
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zsh_lisp", .module = core },
            },
        }),
    });

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_cmd.addArgs(args);
    b.step("run", "Run zsh-lisp").dependOn(&run_cmd.step);

    const mod_tests = b.addTest(.{ .root_module = core });
    const run_mod_tests = b.addRunArtifact(mod_tests);

    const exe_tests = b.addTest(.{ .root_module = exe.root_module });
    const run_exe_tests = b.addRunArtifact(exe_tests);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_mod_tests.step);
    test_step.dependOn(&run_exe_tests.step);

    const dist_step = b.step("dist", "Build release artifacts (zig-out/dist)");
    const dist_optimize: std.builtin.OptimizeMode = .ReleaseFast;
    const dist_targets = [_]std.Target.Query{
        .{ .cpu_arch = .aarch64, .os_tag = .macos },
        .{ .cpu_arch = .x86_64, .os_tag = .macos },
        .{ .cpu_arch = .aarch64, .os_tag = .linux, .abi = .musl },
        .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .musl },
        .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu },
    };

    for (dist_targets) |target_query| {
        const dist_target = b.resolveTargetQuery(target_query);
        const target_triple = target_query.zigTriple(b.allocator) catch @panic("OOM");

        const dist_core = b.createModule(.{
            .root_source_file = root_zig,
            .target = dist_target,
            .optimize = dist_optimize,
        });

        const dist_exe = b.addExecutable(.{
            .name = b.fmt("zsh-lisp-{s}", .{target_triple}),
            .root_module = b.createModule(.{
                .root_source_file = main_zig,
                .target = dist_target,
                .optimize = dist_optimize,
                .strip = true,
                .imports = &.{
                    .{ .name = "zsh_lisp", .module = dist_core },
                },
            }),
        });

        const dist_basename = if (dist_target.result.os.tag == .windows) "zsh-lisp.exe" else "zsh-lisp";
        const install_dist_exe = b.addInstallArtifact(dist_exe, .{
            .dest_dir = .{ .override = .prefix },
            .dest_sub_path = b.fmt("dist/{s}/{s}", .{ target_triple, dist_basename }),
        });
        dist_step.dependOn(&install_dist_exe.step);
    }

    const wasm_step = b.step("wasm", "Build WebAssembly artifacts (zig-out/dist/wasm)");
    const wasm_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });

    const wasm_root_module = b.createModule(.{
        .root_source_file = wasm_zig,
        .target = wasm_target,
        .optimize = optimize,
        .strip = true,
    });
    wasm_root_module.export_symbol_names = &.{
        "zl_init",
        "zl_reset",
        "zl_last_len",
        "zl_alloc",
        "zl_free",
        "zl_eval",
    };

    const wasm_exe = b.addExecutable(.{
        .name = "zsh-lisp-wasm",
        .root_module = wasm_root_module,
    });
    wasm_exe.entry = .disabled;

    const install_wasm = b.addInstallArtifact(wasm_exe, .{
        .dest_dir = .{ .override = .prefix },
        .dest_sub_path = "dist/wasm/zsh-lisp.wasm",
    });
    wasm_step.dependOn(&install_wasm.step);

    const install_wasm_html = b.addInstallFile(b.path("src/assets/wasm/index.html"), "dist/wasm/index.html");
    wasm_step.dependOn(&install_wasm_html.step);
}
