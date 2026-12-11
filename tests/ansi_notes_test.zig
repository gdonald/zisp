const std = @import("std");
const testing = std.testing;

const harness_files = [_][]const u8{
    "tests/lisp/ansi-rt.lisp",
    "tests/lisp/ansi-suite.lisp",
    "tests/lisp/ansi-category.lisp",
};

const disable_call = "(rt::disable-note :";

test "the ansi-test harness switches no note off" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    for (harness_files) |path| {
        const source = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .unlimited);
        if (std.mem.indexOf(u8, source, disable_call)) |start| {
            std.debug.print("{s} switches a note off: {s}\n", .{ path, source[start..@min(source.len, start + 60)] });
            return error.NoteSwitchedOff;
        }
    }
}
