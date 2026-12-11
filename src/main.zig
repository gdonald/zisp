const std = @import("std");
const zisp = @import("zisp");
const cli = @import("cli");

pub fn main(init: std.process.Init) !u8 {
    if (init.environ_map.get("ZISP_LOG")) |list| zisp.log.enableNamed(list);

    var iter = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer iter.deinit();

    _ = iter.next(); // program name

    var buf: [64][]const u8 = undefined;
    var n: usize = 0;
    while (iter.next()) |arg| : (n += 1) {
        if (n >= buf.len) {
            cli.write("zisp: too many arguments (max {d})\n", .{buf.len});
            return @backingInt(cli.ExitCode.user_error);
        }
        buf[n] = arg;
    }

    const action = try cli.parseArgs(init.gpa, buf[0..n]);
    return switch (action) {
        .print_version => blk: {
            cli.write("zisp {s}\n", .{cli.VERSION});
            break :blk @backingInt(cli.ExitCode.success);
        },
        .print_help => blk: {
            cli.write("{s}", .{cli.HELP_TEXT});
            break :blk @backingInt(cli.ExitCode.success);
        },
        .user_error => |msg| blk: {
            cli.write("zisp: {s}\nTry 'zisp --help' for usage.\n", .{msg});
            break :blk @backingInt(cli.ExitCode.user_error);
        },
        .read_only => |path| readOnlyMode(init.gpa, init.io, path),
        .repl => replMode(init.gpa, init.io),
        .run => |plan| blk: {
            defer plan.deinit(init.gpa);
            break :blk runPlan(init.gpa, init.io, plan);
        },
    };
}

/// Execute a batch plan: run each `--eval` / `--load` op in order, then a
/// script if present, then drop into the REPL unless `--batch` was given.
fn runPlan(gpa: std.mem.Allocator, io: std.Io, plan: cli.Plan) !u8 {
    var out_buf: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.Writer.initStreaming(std.Io.File.stdout(), io, &out_buf);
    const out = &stdout_writer.interface;

    var repl = zisp.repl.Repl.initFrom(gpa, out, io, plan.image) catch |e| {
        cli.write("zisp: cannot start from {s}: {s}\n", .{ plan.image orelse "the boot sources", @errorName(e) });
        return @backingInt(cli.ExitCode.user_error);
    };
    defer repl.deinit();

    var stderr_writer = std.Io.File.Writer.initStreaming(std.Io.File.stderr(), io, &.{});
    repl.ev.warn_out = &stderr_writer.interface;

    var in_buf: [4096]u8 = undefined;
    var stdin_reader = std.Io.File.Reader.initStreaming(std.Io.File.stdin(), io, &in_buf);
    repl.ev.console_source = &stdin_reader.interface;

    for (plan.ops) |op| {
        const result = switch (op) {
            .eval => |expr| repl.evalForms(expr, true),
            .load => |path| repl.loadFile(path),
        };
        result catch |e| {
            if (e == error.Quit) break;
            try out.flush();
            reportError(repl, io, e);
            return @backingInt(cli.ExitCode.user_error);
        };
    }

    if (repl.ev.quit_code == null) {
        if (plan.script) |path| {
            try bindCommandLineArgs(repl, plan.script_args);
            repl.loadFile(path) catch |e| {
                if (e != error.Quit) {
                    try out.flush();
                    reportError(repl, io, e);
                    return @backingInt(cli.ExitCode.user_error);
                }
            };
        }
    }

    if (repl.ev.quit_code) |code| {
        try out.flush();
        return code;
    }

    if (!plan.batch and plan.script == null) {
        if (!plan.quiet) try out.print("zisp {s}\n", .{cli.VERSION});
        try runInteractive(repl, out);
        if (repl.ev.quit_code) |code| {
            try out.flush();
            return code;
        }
    }

    try out.flush();
    return @backingInt(cli.ExitCode.success);
}

/// Print a failed batch op's condition report to stderr.
fn reportError(repl: *zisp.repl.Repl, io: std.Io, e: anyerror) void {
    var stderr_writer = std.Io.File.Writer.initStreaming(std.Io.File.stderr(), io, &.{});
    const w = &stderr_writer.interface;
    w.writeAll("zisp: error: ") catch return;
    repl.writeFailure(e, w) catch w.writeAll(@errorName(e)) catch return;
    w.writeAll("\n") catch return;
}

/// Bind `*command-line-arguments*` to a list of the script's arguments.
fn bindCommandLineArgs(repl: *zisp.repl.Repl, script_args: []const []const u8) !void {
    var builder = repl.ev.heap.listBuilder();
    for (script_args) |arg| {
        try builder.append(try repl.ev.heap.allocString(arg));
    }
    const list = builder.finish();
    const sym = try repl.ev.interner.intern("*COMMAND-LINE-ARGUMENTS*");
    zisp.symbol.symbol(sym).value_cell = list;
}

/// Read all of stdin and feed it to the REPL.
fn replMode(gpa: std.mem.Allocator, io: std.Io) !u8 {
    var out_buf: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.Writer.initStreaming(std.Io.File.stdout(), io, &out_buf);
    const out = &stdout_writer.interface;

    try out.print("zisp {s}\n", .{cli.VERSION});

    var repl = try zisp.repl.Repl.init(gpa, out, io);
    defer repl.deinit();

    var stderr_writer = std.Io.File.Writer.initStreaming(std.Io.File.stderr(), io, &.{});
    repl.ev.warn_out = &stderr_writer.interface;

    var in_buf: [4096]u8 = undefined;
    var stdin_reader = std.Io.File.Reader.initStreaming(std.Io.File.stdin(), io, &in_buf);
    repl.ev.console_source = &stdin_reader.interface;

    try runInteractive(repl, out);
    try out.flush();
    return repl.ev.quit_code orelse @backingInt(cli.ExitCode.success);
}

fn runInteractive(repl: *zisp.repl.Repl, out: *std.Io.Writer) !void {
    try repl.run("");
    try out.flush();
}

/// Reads `path`, hands the bytes to `zisp.read_all.parseAll`, and prints
/// a one-line summary tailored for `tests/run-ansi.sh`'s grep aggregation.
fn readOnlyMode(gpa: std.mem.Allocator, io: std.Io, path: []const u8) !u8 {
    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch |e| {
        cli.write("FAIL {s}: {s}\n", .{ path, @errorName(e) });
        return @backingInt(cli.ExitCode.user_error);
    };
    defer file.close(io);

    var read_buf: [4096]u8 = undefined;
    var file_reader = std.Io.File.Reader.init(file, io, &read_buf);
    var source_list: std.ArrayList(u8) = .empty;
    defer source_list.deinit(gpa);
    file_reader.interface.appendRemainingUnlimited(gpa, &source_list) catch |e| {
        cli.write("FAIL {s}: {s}\n", .{ path, @errorName(e) });
        return @backingInt(cli.ExitCode.internal_error);
    };

    const outcome = try zisp.read_all.parseAll(gpa, source_list.items, path);
    switch (outcome) {
        .ok => |forms| {
            cli.write("OK {s} forms={d}\n", .{ path, forms });
            return @backingInt(cli.ExitCode.success);
        },
        .fail => |info| {
            cli.write(
                "FAIL {s}:{d}:{d} {s} after {d} forms\n",
                .{ path, info.pos.line, info.pos.column, @errorName(info.err), info.forms },
            );
            return @backingInt(cli.ExitCode.test_failure);
        },
    }
}
