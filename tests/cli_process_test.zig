//! The zisp executable run as a process: what it reads from standard
//! input, what it writes to standard output and standard error, and the
//! code it exits with.

const std = @import("std");
const testing = std.testing;
const exe_path = @import("zisp_exe").path;

const Outcome = struct {
    stdout: []u8,
    stderr: []u8,
    code: u8,

    fn deinit(self: Outcome) void {
        testing.allocator.free(self.stdout);
        testing.allocator.free(self.stderr);
    }
};

/// Run `script` with `/bin/sh`, where `$0` is the zisp executable and `$1`
/// is `dir`, a directory for the files a test writes.
fn shell(script: []const u8, dir: []const u8) !Outcome {
    const result = try std.process.run(testing.allocator, testing.io, .{
        .argv = &.{ "/bin/sh", "-c", script, exe_path, dir },
    });
    return .{
        .stdout = result.stdout,
        .stderr = result.stderr,
        .code = switch (result.term) {
            .exited => |code| code,
            else => return error.TestUnexpectedResult,
        },
    };
}

fn run(script: []const u8) !Outcome {
    return shell(script, ".");
}

/// A temporary directory, named relative to the working directory the
/// tests run in.
fn tmpPath(tmp: *const std.testing.TmpDir, buf: []u8) ![]const u8 {
    return std.fmt.bufPrint(buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
}

test "an uncaught error prints its condition's report and exits with 1" {
    const outcome = try run("\"$0\" -q --batch --eval '(error \"Stock file is empty.\")'");
    defer outcome.deinit();
    try testing.expectEqualStrings("zisp: error: Stock file is empty.\n", outcome.stderr);
    try testing.expectEqual(@as(u8, 1), outcome.code);
}

test "an uncaught error from inside the implementation prints its report" {
    const outcome = try run("\"$0\" -q --batch --eval '(car 5)'");
    defer outcome.deinit();
    try testing.expectEqualStrings("zisp: error: 5 is not of type LIST.\n", outcome.stderr);
}

test "load from --eval reports a file error naming the file" {
    const outcome = try run("\"$0\" -q --batch --eval '(load \"nothing.lisp\")'");
    defer outcome.deinit();
    try testing.expect(std.mem.startsWith(u8, outcome.stderr, "zisp: error: File error on "));
    try testing.expect(std.mem.endsWith(u8, outcome.stderr, "nothing.lisp.\n"));
}

test "--load of a missing file reports a file error naming the file" {
    const outcome = try run("\"$0\" -q --batch --load nothing.lisp");
    defer outcome.deinit();
    try testing.expectEqualStrings("zisp: error: File error on nothing.lisp.\n", outcome.stderr);
    try testing.expectEqual(@as(u8, 1), outcome.code);
}

test "the REPL exits with the code quit was given" {
    const outcome = try run("printf '(quit 3)\\n' | \"$0\"");
    defer outcome.deinit();
    try testing.expectEqual(@as(u8, 3), outcome.code);
}

test "the REPL started with -q exits with the code quit was given" {
    const outcome = try run("printf '(quit 3)\\n' | \"$0\" -q");
    defer outcome.deinit();
    try testing.expectEqual(@as(u8, 3), outcome.code);
}

test "the REPL prints a prompt before each read" {
    const outcome = try run("printf '(+ 1 2)\\n(list 1\\n 2)\\n' | \"$0\"");
    defer outcome.deinit();
    try testing.expectEqualStrings("zisp 0.0.0\n* 3\n* (1 2)\n* \n", outcome.stdout);
}

test "the REPL evaluates a form once its line is entered, before more input comes" {
    var child = try std.process.spawn(testing.io, .{
        .argv = &.{exe_path},
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .ignore,
    });
    defer child.kill(testing.io);
    try child.stdin.?.writeStreamingAll(testing.io, "(+ 40 2)\n");

    var seen: std.ArrayList(u8) = .empty;
    defer seen.deinit(testing.allocator);
    var buf: [256]u8 = undefined;
    while (std.mem.indexOf(u8, seen.items, "42\n") == null) {
        const n = try child.stdout.?.readStreaming(testing.io, &.{&buf});
        try testing.expect(n > 0);
        try seen.appendSlice(testing.allocator, buf[0..n]);
    }

    try child.stdin.?.writeStreamingAll(testing.io, "(quit 5)\n");
    child.stdin.?.close(testing.io);
    child.stdin = null;
    const term = try child.wait(testing.io);
    try testing.expectEqual(@as(u8, 5), term.exited);
}

test "a script whose first line starts with #! runs as an executable" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "report.lisp",
        .data = "#!/usr/bin/env zisp\n(format t \"args: ~S~%\" *command-line-arguments*)\n(quit 2)\n",
    });
    var path_buf: [128]u8 = undefined;
    const dir = try tmpPath(&tmp, &path_buf);
    const outcome = try shell(
        "chmod +x \"$1/report.lisp\" && PATH=\"$(dirname \"$0\"):$PATH\" \"$1/report.lisp\" bolts nuts",
        dir,
    );
    defer outcome.deinit();
    try testing.expectEqualStrings("args: (\"bolts\" \"nuts\")\n", outcome.stdout);
    try testing.expectEqual(@as(u8, 2), outcome.code);
}

test "a script reads the lines piped to it from *standard-input*" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "count.lisp",
        .data = "(format t \"~D lines~%\" (loop for line = (read-line nil nil) while line count t))\n",
    });
    var path_buf: [128]u8 = undefined;
    const dir = try tmpPath(&tmp, &path_buf);
    const outcome = try shell("printf 'bolts\\nnuts\\nwashers\\n' | \"$0\" \"$1/count.lisp\"", dir);
    defer outcome.deinit();
    try testing.expectEqualStrings("3 lines\n", outcome.stdout);
}

test "read-line under --batch reads a line of standard input" {
    const outcome = try run("printf 'restock\\n' | \"$0\" -q --batch --eval '(read-line)'");
    defer outcome.deinit();
    try testing.expectEqualStrings("\"restock\"\n", outcome.stdout);
}

test "y-or-n-p reads its answer from piped standard input" {
    const outcome = try run("printf 'y\\n' | \"$0\" -q --batch --eval '(y-or-n-p \"Restock?\")'");
    defer outcome.deinit();
    try testing.expect(std.mem.endsWith(u8, outcome.stdout, "T\n"));
}

test "*error-output* writes to standard error" {
    const outcome = try run("\"$0\" -q --batch --eval '(format *error-output* \"low stock~%\")' </dev/null");
    defer outcome.deinit();
    try testing.expectEqualStrings("low stock\n", outcome.stderr);
    try testing.expectEqualStrings("NIL\n", outcome.stdout);
}

test "*standard-output* is a synonym stream for *terminal-io*" {
    const outcome = try run("\"$0\" -q --batch --eval '(synonym-stream-symbol *standard-output*)' </dev/null");
    defer outcome.deinit();
    try testing.expectEqualStrings("*TERMINAL-IO*\n", outcome.stdout);
}
