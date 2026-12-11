//! Acceptance corpora written in Lisp.
//!
//! Each file under `tests/lisp/` listed here holds self-checking forms:
//! every top-level form must evaluate to T.

const std = @import("std");
const testing = std.testing;
const zisp = @import("zisp");
const value = zisp.value;
const symbol_mod = zisp.symbol;
const Evaluator = zisp.eval.Evaluator;

const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    interner: symbol_mod.Interner,
    heap: zisp.Heap,
    ev: Evaluator,

    fn init(allocator: std.mem.Allocator) !*Fixture {
        const fx = try allocator.create(Fixture);
        fx.* = .{
            .arena = std.heap.ArenaAllocator.init(allocator),
            .interner = try symbol_mod.Interner.init(allocator),
            .heap = undefined,
            .ev = undefined,
        };
        try symbol_mod.initStandardSymbols(&fx.interner);
        fx.heap = zisp.Heap.init(fx.arena.allocator());
        fx.ev = Evaluator.init(allocator, &fx.heap, &fx.interner);
        fx.ev.io = testing.io;
        try zisp.eval.registerStandardSpecialForms(&fx.ev);
        try zisp.builtins.registerStandard(&fx.ev);
        return fx;
    }

    fn deinit(self: *Fixture, allocator: std.mem.Allocator) void {
        self.ev.deinit();
        self.interner.deinit();
        self.arena.deinit();
        allocator.destroy(self);
    }
};

/// Evaluate every form in `text`, requiring T from each, and return how
/// many were checked. The corpus runs twice: interpreted, then with every
/// top-level form compiled first.
fn runCorpus(name: []const u8, text: []const u8) !u32 {
    const interpreted = try runCorpusIn(name, text, false);
    const compiled = try runCorpusIn(name, text, true);
    try testing.expectEqual(interpreted, compiled);
    return interpreted;
}

fn runCorpusIn(name: []const u8, text: []const u8, compile: bool) !u32 {
    const fx = try Fixture.init(testing.allocator);
    defer fx.deinit(testing.allocator);
    if (compile) {
        const mode = try fx.interner.internExtension("*EVALUATOR-MODE*");
        symbol_mod.symbol(mode).value_cell = try fx.interner.internKeyword("COMPILE");
    }

    var tk = zisp.reader.Source.init(text);
    var rd = zisp.reader.Reader.init(&tk, &fx.heap, &fx.interner);
    zisp.builtins.readtables.install(&fx.ev, &rd);
    var checked: u32 = 0;
    while (try rd.read()) |form| {
        checked += 1;
        const got = fx.ev.evalTopLevel(form) catch |e| {
            std.debug.print("{s} form {d}{s}: eval error {s}\n", .{ name, checked, modeLabel(compile), @errorName(e) });
            return e;
        };
        if (!got.equalsRaw(value.T)) {
            std.debug.print("{s} form {d}{s}: expected T\n", .{ name, checked, modeLabel(compile) });
            return error.TestUnexpectedResult;
        }
    }
    return checked;
}

fn modeLabel(compile: bool) []const u8 {
    return if (compile) " compiled" else "";
}

test "compile corpus" {
    const checked = try runCorpus("compile", @embedFile("lisp/compile-corpus.lisp"));
    try testing.expectEqual(@as(u32, 108), checked);
}

test "eval and compile corpus" {
    const checked = try runCorpus("eval-and-compile", @embedFile("lisp/eval-and-compile-corpus.lisp"));
    try testing.expectEqual(@as(u32, 16), checked);
}

test "data and control flow corpus" {
    const checked = try runCorpus("data-and-control-flow", @embedFile("lisp/data-and-control-flow-corpus.lisp"));
    try testing.expectEqual(@as(u32, 29), checked);
}

test "constant pools" {
    const checked = try runCorpus("const-pool", @embedFile("lisp/const-pool.lisp"));
    try testing.expectEqual(@as(u32, 7), checked);
}

test "compiled closures share their bindings" {
    const checked = try runCorpus("compiled-closures", @embedFile("lisp/compiled-closures.lisp"));
    try testing.expectEqual(@as(u32, 6), checked);
}

test "call site caches" {
    const checked = try runCorpus("inline-cache", @embedFile("lisp/inline-cache.lisp"));
    try testing.expectEqual(@as(u32, 5), checked);
}

test "optimize levels" {
    const checked = try runCorpus("optimize-levels", @embedFile("lisp/optimize-levels.lisp"));
    try testing.expectEqual(@as(u32, 13), checked);
}

test "inline expansion" {
    const checked = try runCorpus("inline", @embedFile("lisp/inline.lisp"));
    try testing.expectEqual(@as(u32, 7), checked);
}

test "type declarations in compiled code" {
    const checked = try runCorpus("type-declarations", @embedFile("lisp/type-declarations.lisp"));
    try testing.expectEqual(@as(u32, 6), checked);
}

test "foreign function interface" {
    const checked = try runCorpus("ffi", @embedFile("lisp/ffi-corpus.lisp"));
    try testing.expectEqual(@as(u32, 37), checked);
}

test "callbacks from C into Lisp" {
    const checked = try runCorpus("ffi-callbacks", @embedFile("lisp/ffi-callbacks.lisp"));
    try testing.expectEqual(@as(u32, 13), checked);
}

test "C structures" {
    const checked = try runCorpus("ffi-structs", @embedFile("lisp/ffi-structs.lisp"));
    try testing.expectEqual(@as(u32, 14), checked);
}

test "allocators for foreign memory" {
    const checked = try runCorpus("ffi-allocators", @embedFile("lisp/ffi-allocators.lisp"));
    try testing.expectEqual(@as(u32, 14), checked);
}

test "Zig expressions evaluated at Zig compile time" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const text = try std.fmt.allocPrint(
        testing.allocator,
        "(progn (setq zisp-zig:*zig-cache-directory* \".zig-cache/tmp/{s}/\") t)\n{s}",
        .{ tmp.sub_path, @embedFile("lisp/zig-comptime.lisp") },
    );
    defer testing.allocator.free(text);
    const checked = try runCorpus("zig-comptime", text);
    try testing.expectEqual(@as(u32, 49), checked);
}

test "files and file streams" {
    const checked = try runCorpus("file-streams", @embedFile("lisp/file-streams.lisp"));
    try testing.expectEqual(@as(u32, 28), checked);
}

test "inferred types in compiled code" {
    const checked = try runCorpus("type-inference", @embedFile("lisp/type-inference.lisp"));
    try testing.expectEqual(@as(u32, 12), checked);
}

test "tail calls keep the frame count" {
    const checked = try runCorpus("tco-frame-count", @embedFile("lisp/tco-frame-count.lisp"));
    try testing.expectEqual(@as(u32, 9), checked);
}

test "the heap walker visits each reachable object once" {
    const checked = try runCorpus("image-walk", @embedFile("lisp/image-walk.lisp"));
    try testing.expectEqual(@as(u32, 4), checked);
}

test "an image round trip keeps shared structure and cycles" {
    const checked = try runCorpus("image-roundtrip", @embedFile("lisp/image-roundtrip.lisp"));
    try testing.expectEqual(@as(u32, 4), checked);
}

test "every kind of object survives an image round trip" {
    const checked = try runCorpus("image-serializers", @embedFile("lisp/image-serializers.lisp"));
    try testing.expectEqual(@as(u32, 9), checked);
}

test "loop corpus" {
    const checked = try runCorpus("loop", @embedFile("lisp/loop-corpus.lisp"));
    try testing.expectEqual(@as(u32, 206), checked);
}

test "return-from and go reach only a block or tag written around them" {
    const checked = try runCorpus("lexical-exits", @embedFile("lisp/lexical-exits.lisp"));
    try testing.expectEqual(@as(u32, 8), checked);
}

test "do, dolist, dotimes and psetq corpus" {
    const checked = try runCorpus("iteration", @embedFile("lisp/iteration-corpus.lisp"));
    try testing.expectEqual(@as(u32, 21), checked);
}

test "do and do* corpus" {
    const checked = try runCorpus("do", @embedFile("lisp/do-corpus.lisp"));
    try testing.expectEqual(@as(u32, 9), checked);
}

test "list and plist corpus" {
    const checked = try runCorpus("list", @embedFile("lisp/list-corpus.lisp"));
    try testing.expectEqual(@as(u32, 104), checked);
}

test "sequence corpus" {
    const checked = try runCorpus("sequence", @embedFile("lisp/sequence-corpus.lisp"));
    try testing.expectEqual(@as(u32, 56), checked);
}

test "handler-case corpus" {
    const checked = try runCorpus("handler-case", @embedFile("lisp/handler-case-corpus.lisp"));
    try testing.expectEqual(@as(u32, 11), checked);
}

test "closure capture corpus" {
    const checked = try runCorpus("closure-capture", @embedFile("lisp/closure-capture-corpus.lisp"));
    try testing.expectEqual(@as(u32, 8), checked);
}

test "format directives corpus" {
    const checked = try runCorpus("format", @embedFile("lisp/format-directives-corpus.lisp"));
    try testing.expectEqual(@as(u32, 48), checked);
}

test "reader syntax corpus" {
    const checked = try runCorpus("reader-syntax", @embedFile("lisp/reader-syntax-corpus.lisp"));
    try testing.expectEqual(@as(u32, 28), checked);
}

test "reader macros corpus" {
    const checked = try runCorpus("reader-macros", @embedFile("lisp/reader-macros-corpus.lisp"));
    try testing.expectEqual(@as(u32, 32), checked);
}

test "pretty printer corpus" {
    const checked = try runCorpus("pretty-printer", @embedFile("lisp/pretty-printer-corpus.lisp"));
    try testing.expectEqual(@as(u32, 21), checked);
}

test "environment corpus" {
    const checked = try runCorpus("environment", @embedFile("lisp/environment-corpus.lisp"));
    try testing.expectEqual(@as(u32, 51), checked);
}

test "displaced string corpus" {
    const checked = try runCorpus("displaced-string", @embedFile("lisp/displaced-string-corpus.lisp"));
    try testing.expectEqual(@as(u32, 8), checked);
}

test "condition class corpus" {
    const checked = try runCorpus("condition-class", @embedFile("lisp/condition-class-corpus.lisp"));
    try testing.expectEqual(@as(u32, 49), checked);
}

test "handler search corpus" {
    const checked = try runCorpus("handler-search", @embedFile("lisp/handler-search.lisp"));
    try testing.expectEqual(@as(u32, 22), checked);
}

test "macrolet corpus" {
    const checked = try runCorpus("macrolet", @embedFile("lisp/macrolet-corpus.lisp"));
    try testing.expectEqual(@as(u32, 12), checked);
}

test "restart corpus" {
    const checked = try runCorpus("restart", @embedFile("lisp/restart-corpus.lisp"));
    try testing.expectEqual(@as(u32, 34), checked);
}

test "with-condition-restarts corpus" {
    const checked = try runCorpus("with-condition-restarts", @embedFile("lisp/with-condition-restarts.lisp"));
    try testing.expectEqual(@as(u32, 6), checked);
}

test "symbol-macrolet corpus" {
    const checked = try runCorpus("symbol-macrolet", @embedFile("lisp/symbol-macrolet-corpus.lisp"));
    try testing.expectEqual(@as(u32, 10), checked);
}

test "special declaration corpus" {
    const checked = try runCorpus("special-declaration", @embedFile("lisp/special-declaration-corpus.lisp"));
    try testing.expectEqual(@as(u32, 8), checked);
}

test "function body corpus" {
    const checked = try runCorpus("function-body", @embedFile("lisp/function-body-corpus.lisp"));
    try testing.expectEqual(@as(u32, 19), checked);
}

test "subtypep corpus" {
    const checked = try runCorpus("subtypep", @embedFile("lisp/subtypep-corpus.lisp"));
    try testing.expectEqual(@as(u32, 162), checked);
}

test "unwind-protect corpus" {
    const checked = try runCorpus("unwind-protect", @embedFile("lisp/unwind-protect-corpus.lisp"));
    try testing.expectEqual(@as(u32, 22), checked);
}

test "defclass, slot options and slot access corpus" {
    const checked = try runCorpus("clos-classes", @embedFile("lisp/clos-classes.lisp"));
    try testing.expectEqual(@as(u32, 44), checked);
}

test "initialization protocol corpus" {
    const checked = try runCorpus("init-protocol", @embedFile("lisp/init-protocol.lisp"));
    try testing.expectEqual(@as(u32, 13), checked);
}

test "generic functions and method combinations corpus" {
    const checked = try runCorpus("clos-generic", @embedFile("lisp/clos-generic.lisp"));
    try testing.expectEqual(@as(u32, 49), checked);
}

test "define-method-combination long form corpus" {
    const checked = try runCorpus("dmc-long-form", @embedFile("lisp/dmc-long-form.lisp"));
    try testing.expectEqual(@as(u32, 15), checked);
}

test "class redefinition corpus" {
    const checked = try runCorpus("class-redef", @embedFile("lisp/class-redef.lisp"));
    try testing.expectEqual(@as(u32, 16), checked);
}

test "change-class corpus" {
    const checked = try runCorpus("clos-redef", @embedFile("lisp/clos-redef.lisp"));
    try testing.expectEqual(@as(u32, 11), checked);
}

test "instance initialization protocol call order" {
    const checked = try runCorpus("init-protocol", @embedFile("lisp/init-protocol.lisp"));
    try testing.expectEqual(@as(u32, 13), checked);
}

test "class precedence list corpus" {
    const checked = try runCorpus("c3", @embedFile("lisp/c3-corpus.lisp"));
    try testing.expectEqual(@as(u32, 11), checked);
}

test "metaobject protocol corpus" {
    const checked = try runCorpus("clos-mop", @embedFile("lisp/clos-mop.lisp"));
    try testing.expectEqual(@as(u32, 33), checked);
}

test "define-method-combination long form parsing corpus" {
    const checked = try runCorpus("dmc-parse", @embedFile("lisp/dmc-parse.lisp"));
    try testing.expectEqual(@as(u32, 5), checked);
}

test "slot definition introspection corpus" {
    const checked = try runCorpus("slot-introspection", @embedFile("lisp/slot-introspection.lisp"));
    try testing.expectEqual(@as(u32, 8), checked);
}

test "validate-superclass corpus" {
    const checked = try runCorpus("validate-superclass", @embedFile("lisp/validate-superclass.lisp"));
    try testing.expectEqual(@as(u32, 4), checked);
}

test "print-object dispatch corpus" {
    const checked = try runCorpus("print-object", @embedFile("lisp/print-object-dispatch.lisp"));
    try testing.expectEqual(@as(u32, 22), checked);
}
