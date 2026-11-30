//! File streams with a collection before every allocation.

const std = @import("std");
const testing = std.testing;
const zisp = @import("zisp");
const symbol_mod = zisp.symbol;
const heap_mod = zisp.heap;
const Evaluator = zisp.eval.Evaluator;

const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    interner: symbol_mod.Interner,
    heap: zisp.Heap,
    aw: std.Io.Writer.Allocating,
    ev: Evaluator,

    fn init(allocator: std.mem.Allocator) !*Fixture {
        const fx = try allocator.create(Fixture);
        fx.* = .{
            .arena = std.heap.ArenaAllocator.init(allocator),
            .interner = try symbol_mod.Interner.init(allocator),
            .heap = undefined,
            .aw = std.Io.Writer.Allocating.init(allocator),
            .ev = undefined,
        };
        try symbol_mod.initStandardSymbols(&fx.interner);
        fx.heap = zisp.Heap.init(fx.arena.allocator());
        fx.heap.torture = 0;
        fx.ev = Evaluator.init(allocator, &fx.heap, &fx.interner);
        fx.ev.out = &fx.aw.writer;
        fx.ev.io = testing.io;
        try zisp.eval.registerStandardSpecialForms(&fx.ev);
        try zisp.builtins.registerStandard(&fx.ev);
        try zisp.builtins.registerSystem(&fx.ev);
        return fx;
    }

    fn deinit(self: *Fixture, allocator: std.mem.Allocator) void {
        self.ev.deinit();
        self.aw.deinit();
        self.interner.deinit();
        self.arena.deinit();
        allocator.destroy(self);
    }

    fn evalStr(self: *Fixture, text: []const u8) !zisp.value.Value {
        var src = zisp.reader.Source.init(text);
        var rd = zisp.reader.Reader.init(&src, &self.heap, &self.interner);
        const form = (try rd.read()).?;
        return self.ev.eval(form);
    }
};

test "an output file stream keeps its pathname through collections while it opens" {
    const fx = try Fixture.init(testing.allocator);
    defer fx.deinit(testing.allocator);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "kept.txt", .data = "old\n" });
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/kept.txt", .{tmp.sub_path});
    defer testing.allocator.free(path);
    const form = try std.fmt.allocPrint(testing.allocator,
        \\(progn
        \\  (with-open-file (s "{s}" :direction :output :if-exists :rename-and-delete)
        \\    (write-string "new" s))
        \\  (with-open-file (s "{s}") (read-line s)))
    , .{ path, path });
    defer testing.allocator.free(form);

    fx.heap.torture = 1;
    fx.heap.objects.quarantine = true;
    const line = try fx.evalStr(form);
    fx.heap.torture = 0;

    const text = try heap_mod.stringUtf8Alloc(testing.allocator, line);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("new", text);
}
