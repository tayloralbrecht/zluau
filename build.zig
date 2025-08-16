const std = @import("std");

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const flags = &.{
        "-DLUA_API=extern\"C\"",
        "-DLUACODEGEN_API=extern\"C\"",
        "-DLUACODE_API=extern\"C\"",
    };

    // All build steps
    const steps = .{
        .@"test" = b.step("test", "Run unit tests"),
        .docs = b.step("docs", "Install docs"),
        .check_fmt = b.step("check-fmt", "Check formatting"),
        // Luau tools
        .luau_compile = b.step("luau-compile", "Run Luau compiler"),
        .luau_analysis = b.step("luau-analyze", "Run Luau analyze"),
        // Luau libs
        .luau_vm = b.step("luau-vm", "Build Luau VM lib"),
        .luau_codegen = b.step("luau-codegen", "Build Luau codegen lib"),
    };

    const opts = .{
        .cover = b.option(bool, "coverage", "Generate test coverage (requires kcov)") orelse false,
        .vector_size = b.option(u8, "vector-size", "Luau vector size (3 or 4, default 4)") orelse 4,
    };

    // Validate vector size
    if (opts.vector_size != 3 and opts.vector_size != 4) {
        std.log.err("Invalid vector size: {}. Must be either 3 or 4", .{opts.vector_size});
        return error.InvalidVectorSize;
    }

    const luau = b.lazyDependency("luau", .{}).?;

    // Luau VM lib
    const luau_vm = blk: {
        const mod = b.createModule(.{ .target = target, .optimize = optimize });

        mod.addCSourceFiles(.{
            .root = .{ .dependency = .{
                .dependency = luau,
                .sub_path = "",
            } },
            .files = &luau_vm_src_files,
            .flags = flags,
        });

        mod.addCMacro("LUA_USE_LONGJMP", "1");
        mod.addCMacro("LUA_VECTOR_SIZE", b.fmt("{d}", .{opts.vector_size}));

        mod.addIncludePath(luau.path("VM/include"));
        mod.addIncludePath(luau.path("VM/src"));
        mod.addIncludePath(luau.path("Common/include"));

        const lib = b.addLibrary(.{ .name = "luau_vm", .root_module = mod, .linkage = .static });

        lib.installHeadersDirectory(luau.path("VM/include"), "", .{});
        lib.linkLibCpp();

        b.installArtifact(lib);

        steps.luau_vm.dependOn(&lib.step);

        break :blk lib;
    };

    // Luau CodeGen lib
    const luau_codegen = blk: {
        const mod = b.createModule(.{ .target = target, .optimize = optimize });

        mod.addCSourceFiles(.{
            .root = .{ .dependency = .{
                .dependency = luau,
                .sub_path = "",
            } },
            .files = &luau_codegen_src_files,
            .flags = flags,
        });

        mod.addCMacro("LUA_VECTOR_SIZE", b.fmt("{d}", .{opts.vector_size}));

        mod.addIncludePath(luau.path("CodeGen/include"));
        mod.addIncludePath(luau.path("VM/src"));
        mod.addIncludePath(luau.path("Common/include"));

        const lib = b.addLibrary(.{ .name = "luau_codegen", .root_module = mod, .linkage = .static });

        lib.installHeader(luau.path("CodeGen/include/luacodegen.h"), "luacodegen.h");

        lib.linkLibCpp();
        lib.linkLibrary(luau_vm);

        b.installArtifact(lib);

        steps.luau_codegen.dependOn(&lib.step);

        break :blk lib;
    };

    // Luau compiler lib
    const luau_compiler = blk: {
        const mod = b.createModule(.{ .target = target, .optimize = optimize });

        mod.addCSourceFiles(.{
            .root = .{ .dependency = .{
                .dependency = luau,
                .sub_path = "",
            } },
            .files = &luau_compiler_lib_src_files,
            .flags = flags,
        });

        mod.addCMacro("LUA_USE_LONGJMP", "1");

        mod.addIncludePath(luau.path("Common/include"));
        mod.addIncludePath(luau.path("Ast/include"));
        mod.addIncludePath(luau.path("Compiler/include"));
        mod.addIncludePath(luau.path("Compiler/src"));

        const lib = b.addLibrary(.{ .name = "luau_compiler", .root_module = mod, .linkage = .static });

        lib.installHeader(luau.path("Compiler/include/luacode.h"), "luacode.h");
        lib.linkLibCpp();

        b.installArtifact(lib);

        break :blk lib;
    };

    // Luau compiler binary
    {
        const exe = b.addExecutable(.{ .name = "luau-compile", .target = target, .optimize = optimize });

        exe.addCSourceFiles(.{
            .root = .{ .dependency = .{
                .dependency = luau,
                .sub_path = "",
            } },
            .files = &luau_analyze_binary_src_files,
            .flags = flags,
        });

        addLuauIncludes(exe.root_module, luau);

        exe.linkLibrary(luau_vm);
        exe.linkLibrary(luau_codegen);
        exe.linkLibrary(luau_compiler);

        const run = b.addRunArtifact(exe);

        if (b.args) |args| {
            run.addArgs(args);
        }

        steps.luau_compile.dependOn(&run.step);
    }

    // Luau analyze binary
    {
        const exe = b.addExecutable(.{ .name = "luau-analyze", .target = target, .optimize = optimize });

        exe.addCSourceFiles(.{
            .files = &luau_analyze_binary_src_files,
            .flags = flags,
        });

        addLuauIncludes(exe.root_module, luau);

        exe.linkLibCpp();
        exe.linkLibrary(luau_vm);
        exe.linkLibrary(luau_compiler);

        const run = b.addRunArtifact(exe);
        if (b.args) |args| {
            run.addArgs(args);
        }

        steps.luau_analysis.dependOn(&run.step);
    }

    // Main module
    {
        const mod = b.addModule("luaz", .{
            .root_source_file = b.path("src/lib.zig"),
            .target = target,
            .optimize = optimize,
        });

        // Add C wrapper
        mod.addCSourceFile(.{
            .file = b.path("src/handler.cpp"),
            .flags = flags,
        });
        mod.addCMacro("LUA_VECTOR_SIZE", b.fmt("{d}", .{opts.vector_size}));
        mod.addIncludePath(luau.path("VM/include"));
        mod.addIncludePath(luau.path("Common/include"));
        mod.addIncludePath(luau.path("src"));

        mod.linkLibrary(luau_vm);

        // TODO: Make these optional
        mod.linkLibrary(luau_codegen);
        mod.linkLibrary(luau_compiler);

        const lib = b.addLibrary(.{
            .name = "luaz",
            .root_module = mod,
            .linkage = .static,
        });

        b.installArtifact(lib);

        // Docs
        const install_docs = b.addInstallDirectory(.{
            .source_dir = lib.getEmittedDocs(),
            .install_dir = .prefix,
            .install_subdir = "docs",
        });

        steps.docs.dependOn(&install_docs.step);
        b.getInstallStep().dependOn(&install_docs.step);
    }

    // zig build test
    {
        const unit_tests = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/tests.zig"),
                .target = target,
                .optimize = optimize,
            }),
        });

        // Add C wrapper
        unit_tests.root_module.addCSourceFile(.{
            .file = b.path("src/handler.cpp"),
            .flags = flags,
        });
        unit_tests.root_module.addCMacro("LUA_VECTOR_SIZE", b.fmt("{d}", .{opts.vector_size}));
        unit_tests.root_module.addIncludePath(luau.path("VM/include"));
        unit_tests.root_module.addIncludePath(luau.path("Common/include"));
        unit_tests.root_module.addIncludePath(luau.path("src"));

        // See https://zig.news/squeek502/code-coverage-for-zig-1dk1
        if (opts.cover) {
            unit_tests.setExecCmd(&[_]?[]const u8{
                "kcov",
                "--clean", // Don't accumulate data from multiple runs
                "--include-path=src/",
                b.pathJoin(&.{ b.install_path, "coverage" }),
                null,
            });
        }

        unit_tests.linkLibrary(luau_vm);
        unit_tests.linkLibrary(luau_codegen);
        unit_tests.linkLibrary(luau_compiler);
        unit_tests.linkLibCpp();

        const run_tests = b.addRunArtifact(unit_tests);
        steps.@"test".dependOn(&run_tests.step);
    }

    // zig build check-fmt
    {
        const run_fmt = b.addFmt(.{ .check = true, .paths = &.{"."} });

        steps.check_fmt.dependOn(&run_fmt.step);
    }

    // Guided tour example
    {
        const guided_tour = b.addExecutable(.{
            .name = "guided_tour",
            .root_source_file = b.path("examples/guided_tour.zig"),
            .target = target,
            .optimize = optimize,
        });

        guided_tour.root_module.addImport("luaz", b.modules.get("luaz").?);

        const run_guided_tour = b.addRunArtifact(guided_tour);
        if (b.args) |args| {
            run_guided_tour.addArgs(args);
        }

        const guided_tour_step = b.step("guided-tour", "Run the guided tour example");
        guided_tour_step.dependOn(&run_guided_tour.step);
    }
}

fn addLuauIncludes(mod: *std.Build.Module, luau: *std.Build.Dependency) void {
    mod.addIncludePath(luau.path("Common/include"));

    mod.addIncludePath(luau.path("VM/include"));
    mod.addIncludePath(luau.path("Runtime/include"));

    mod.addIncludePath(luau.path("Analysis/include"));
    mod.addIncludePath(luau.path("Config/include"));

    mod.addIncludePath(luau.path("EqSat/include"));
    mod.addIncludePath(luau.path("Navigator/include"));

    mod.addIncludePath(luau.path("Ast/include"));
    mod.addIncludePath(luau.path("Compiler/include"));
    mod.addIncludePath(luau.path("CodeGen/include"));

    mod.addIncludePath(luau.path("Require/Navigator/include"));
    mod.addIncludePath(luau.path("Require/Runtime/include"));

    mod.addIncludePath(luau.path("CLI/include"));
}

const luau_vm_src_files = [_][]const u8{
    "VM/src/lapi.cpp",
    "VM/src/laux.cpp",
    "VM/src/lbaselib.cpp",
    "VM/src/lbitlib.cpp",
    "VM/src/lbuffer.cpp",
    "VM/src/lbuflib.cpp",
    "VM/src/lbuiltins.cpp",
    "VM/src/lcorolib.cpp",
    "VM/src/ldblib.cpp",
    "VM/src/ldebug.cpp",
    "VM/src/ldo.cpp",
    "VM/src/lfunc.cpp",
    "VM/src/lgc.cpp",
    "VM/src/lgcdebug.cpp",
    "VM/src/linit.cpp",
    "VM/src/lmathlib.cpp",
    "VM/src/lmem.cpp",
    "VM/src/lnumprint.cpp",
    "VM/src/lobject.cpp",
    "VM/src/loslib.cpp",
    "VM/src/lperf.cpp",
    "VM/src/lstate.cpp",
    "VM/src/lstring.cpp",
    "VM/src/lstrlib.cpp",
    "VM/src/ltable.cpp",
    "VM/src/ltablib.cpp",
    "VM/src/ltm.cpp",
    "VM/src/ludata.cpp",
    "VM/src/lutf8lib.cpp",
    "VM/src/lveclib.cpp",
    "VM/src/lvmexecute.cpp",
    "VM/src/lvmload.cpp",
    "VM/src/lvmutils.cpp",
};

const luau_codegen_src_files = [_][]const u8{
    "CodeGen/src/AssemblyBuilderA64.cpp",
    "CodeGen/src/AssemblyBuilderX64.cpp",
    "CodeGen/src/BytecodeAnalysis.cpp",
    "CodeGen/src/BytecodeSummary.cpp",
    "CodeGen/src/CodeAllocator.cpp",
    "CodeGen/src/CodeBlockUnwind.cpp",
    "CodeGen/src/CodeGen.cpp",
    "CodeGen/src/CodeGenA64.cpp",
    "CodeGen/src/CodeGenAssembly.cpp",
    "CodeGen/src/CodeGenContext.cpp",
    "CodeGen/src/CodeGenUtils.cpp",
    "CodeGen/src/CodeGenX64.cpp",
    "CodeGen/src/EmitBuiltinsX64.cpp",
    "CodeGen/src/EmitCommonX64.cpp",
    "CodeGen/src/EmitInstructionX64.cpp",
    "CodeGen/src/IrAnalysis.cpp",
    "CodeGen/src/IrBuilder.cpp",
    "CodeGen/src/IrCallWrapperX64.cpp",
    "CodeGen/src/IrDump.cpp",
    "CodeGen/src/IrLoweringA64.cpp",
    "CodeGen/src/IrLoweringX64.cpp",
    "CodeGen/src/IrRegAllocA64.cpp",
    "CodeGen/src/IrRegAllocX64.cpp",
    "CodeGen/src/IrTranslateBuiltins.cpp",
    "CodeGen/src/IrTranslation.cpp",
    "CodeGen/src/IrUtils.cpp",
    "CodeGen/src/IrValueLocationTracking.cpp",
    "CodeGen/src/NativeProtoExecData.cpp",
    "CodeGen/src/NativeState.cpp",
    "CodeGen/src/OptimizeConstProp.cpp",
    "CodeGen/src/OptimizeDeadStore.cpp",
    "CodeGen/src/OptimizeFinalX64.cpp",
    "CodeGen/src/SharedCodeAllocator.cpp",
    "CodeGen/src/UnwindBuilderDwarf2.cpp",
    "CodeGen/src/UnwindBuilderWin.cpp",
    "CodeGen/src/lcodegen.cpp",
};

const luau_compiler_lib_src_files = [_][]const u8{
    "Compiler/src/BuiltinFolding.cpp",
    "Compiler/src/Builtins.cpp",
    "Compiler/src/BytecodeBuilder.cpp",
    "Compiler/src/Compiler.cpp",
    "Compiler/src/ConstantFolding.cpp",
    "Compiler/src/CostModel.cpp",
    "Compiler/src/TableShape.cpp",
    "Compiler/src/Types.cpp",
    "Compiler/src/ValueTracking.cpp",
    "Compiler/src/lcode.cpp",

    "Ast/src/Allocator.cpp",
    "Ast/src/Ast.cpp",
    "Ast/src/Confusables.cpp",
    "Ast/src/Cst.cpp",
    "Ast/src/Lexer.cpp",
    "Ast/src/Location.cpp",
    "Ast/src/Parser.cpp",
    "Ast/src/StringUtils.cpp",
    "Ast/src/TimeTrace.cpp",
};

const luau_analyze_binary_src_files = [_][]const u8{
    "Analysis/src/Anyification.cpp",
    "Analysis/src/ApplyTypeFunction.cpp",
    "Analysis/src/AstJsonEncoder.cpp",
    "Analysis/src/AstQuery.cpp",
    "Analysis/src/Autocomplete.cpp",
    "Analysis/src/AutocompleteCore.cpp",
    "Analysis/src/BuiltinDefinitions.cpp",
    "Analysis/src/BuiltinTypeFunctions.cpp",
    "Analysis/src/Clone.cpp",
    "Analysis/src/Constraint.cpp",
    "Analysis/src/ConstraintGenerator.cpp",
    "Analysis/src/ConstraintSolver.cpp",
    "Analysis/src/DataFlowGraph.cpp",
    "Analysis/src/DcrLogger.cpp",
    "Analysis/src/Def.cpp",
    "Analysis/src/EmbeddedBuiltinDefinitions.cpp",
    "Analysis/src/EqSatSimplification.cpp",
    "Analysis/src/Error.cpp",
    "Analysis/src/ExpectedTypeVisitor.cpp",
    "Analysis/src/FileResolver.cpp",
    "Analysis/src/FragmentAutocomplete.cpp",
    "Analysis/src/Frontend.cpp",
    "Analysis/src/Generalization.cpp",
    "Analysis/src/GlobalTypes.cpp",
    "Analysis/src/InferPolarity.cpp",
    "Analysis/src/Instantiation.cpp",
    "Analysis/src/Instantiation2.cpp",
    "Analysis/src/IostreamHelpers.cpp",
    "Analysis/src/JsonEmitter.cpp",
    "Analysis/src/LValue.cpp",
    "Analysis/src/Linter.cpp",
    "Analysis/src/Module.cpp",
    "Analysis/src/NonStrictTypeChecker.cpp",
    "Analysis/src/Normalize.cpp",
    "Analysis/src/OverloadResolution.cpp",
    "Analysis/src/Quantify.cpp",
    "Analysis/src/Refinement.cpp",
    "Analysis/src/RequireTracer.cpp",
    "Analysis/src/Scope.cpp",
    "Analysis/src/Simplify.cpp",
    "Analysis/src/Substitution.cpp",
    "Analysis/src/Subtyping.cpp",
    "Analysis/src/Symbol.cpp",
    "Analysis/src/TableLiteralInference.cpp",
    "Analysis/src/ToDot.cpp",
    "Analysis/src/ToString.cpp",
    "Analysis/src/TopoSortStatements.cpp",
    "Analysis/src/Transpiler.cpp",
    "Analysis/src/TxnLog.cpp",
    "Analysis/src/Type.cpp",
    "Analysis/src/TypeArena.cpp",
    "Analysis/src/TypeAttach.cpp",
    "Analysis/src/TypeChecker2.cpp",
    "Analysis/src/TypeFunction.cpp",
    "Analysis/src/TypeFunctionReductionGuesser.cpp",
    "Analysis/src/TypeFunctionRuntime.cpp",
    "Analysis/src/TypeFunctionRuntimeBuilder.cpp",
    "Analysis/src/TypeIds.cpp",
    "Analysis/src/TypeInfer.cpp",
    "Analysis/src/TypeOrPack.cpp",
    "Analysis/src/TypePack.cpp",
    "Analysis/src/TypePath.cpp",
    "Analysis/src/TypeUtils.cpp",
    "Analysis/src/TypedAllocator.cpp",
    "Analysis/src/Unifiable.cpp",
    "Analysis/src/Unifier.cpp",
    "Analysis/src/Unifier2.cpp",
    "Analysis/src/UserDefinedTypeFunction.cpp",

    "EqSat/src/Id.cpp",
    "EqSat/src/UnionFind.cpp",

    "Config/src/Config.cpp",
    "Config/src/LinterConfig.cpp",

    "Require/Navigator/src/PathUtilities.cpp",
    "Require/Navigator/src/RequireNavigator.cpp",

    "CLI/src/Analyze.cpp",
    "CLI/src/AnalyzeRequirer.cpp",
    "CLI/src/FileUtils.cpp",
    "CLI/src/Flags.cpp",
    "CLI/src/VfsNavigator.cpp",
};
