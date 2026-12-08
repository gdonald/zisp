//! Sequence builtins, generic over lists, vectors and strings.
//!
//! The algorithms work on a materialized element slice and rebuild a
//! sequence of the caller's kind at the end, so one implementation covers
//! all three representations.

const std = @import("std");
const value = @import("../runtime/value.zig");
const heap = @import("../runtime/heap.zig");
const symbol_mod = @import("../runtime/symbol.zig");
const equality = @import("../runtime/equality.zig");
const eval_mod = @import("../eval/eval.zig");
const function = @import("../eval/function.zig");
const arrays = @import("arrays.zig");

const Value = value.Value;
const Evaluator = eval_mod.Evaluator;
const Error = function.NativeError;

fn evaluator(p: *anyopaque) *Evaluator {
    return Evaluator.fromOpaque(p);
}

pub fn registerSequences(ev: *Evaluator) !void {
    _ = try ev.defineNative("CONCATENATE", &concatenateFn);
    _ = try ev.defineNative("COPY-SEQ", &copySeqFn);
    _ = try ev.defineNative("SUBSEQ", &subseqFn);
    _ = try ev.defineNative("REVERSE", &reverseFn);
    _ = try ev.defineNative("NREVERSE", &nreverseFn);
    _ = try ev.defineNative("MAP", &mapFn);
    _ = try ev.defineNative("REDUCE", &reduceFn);
    _ = try ev.defineNative("COUNT", &countFn);
    _ = try ev.defineNative("COUNT-IF", &countIfFn);
    _ = try ev.defineNative("COUNT-IF-NOT", &countIfNotFn);
    _ = try ev.defineNative("FIND", &findFn);
    _ = try ev.defineNative("FIND-IF", &findIfFn);
    _ = try ev.defineNative("FIND-IF-NOT", &findIfNotFn);
    _ = try ev.defineNative("POSITION", &positionFn);
    _ = try ev.defineNative("POSITION-IF", &positionIfFn);
    _ = try ev.defineNative("POSITION-IF-NOT", &positionIfNotFn);
    _ = try ev.defineNative("REMOVE", &removeFn);
    _ = try ev.defineNative("DELETE", &removeFn);
    _ = try ev.defineNative("REMOVE-IF", &removeIfFn);
    _ = try ev.defineNative("DELETE-IF", &removeIfFn);
    _ = try ev.defineNative("REMOVE-IF-NOT", &removeIfNotFn);
    _ = try ev.defineNative("DELETE-IF-NOT", &removeIfNotFn);
    _ = try ev.defineNative("SUBSTITUTE", &substituteFn);
    _ = try ev.defineNative("NSUBSTITUTE", &nsubstituteFn);
    _ = try ev.defineNative("SORT", &sortFn);
    _ = try ev.defineNative("STABLE-SORT", &sortFn);
    _ = try ev.defineNative("MERGE", &mergeFn);
    _ = try ev.defineNative("MISMATCH", &mismatchFn);
    _ = try ev.defineNative("SEARCH", &searchFn);
}

// --- sequence views ---

const Kind = enum { list, vector, string };

fn kindOf(ev: *Evaluator, v: Value) Error!Kind {
    if (v.equalsRaw(value.NIL) or v.isCons()) return .list;
    if (heap.isString(v)) return .string;
    if (v.tag() == .heap and heap.heapType(v) == .vector and heap.asArray(v).rank == 1) return .vector;
    return ev.typeMismatch(v, "SEQUENCE");
}

/// Append every element of `seq` to `out`. A string's elements come back
/// as characters, matching what `elt` yields.
fn collectElements(ev: *Evaluator, seq: Value, out: *std.ArrayList(Value)) Error!void {
    switch (try kindOf(ev, seq)) {
        .list => {
            var rest = seq;
            while (rest.isCons()) : (rest = heap.cdr(rest)) {
                try out.append(ev.allocator, heap.car(rest));
            }
            if (!rest.equalsRaw(value.NIL)) return ev.typeMismatch(rest, "LIST");
        },
        .string => for (heap.asString(seq).constSlice()) |c| {
            try out.append(ev.allocator, Value.fromChar(@intCast(c)));
        },
        .vector => for (heap.arrayActive(seq)) |element| {
            try out.append(ev.allocator, element);
        },
    }
}

/// A sequence of `elements` like `source`: a bit vector or a byte vector
/// for one, and of `source`'s kind otherwise.
fn buildLike(ev: *Evaluator, source: Value, elements: []const Value) Error!Value {
    return buildTyped(ev, try kindOf(ev, source), elementTypeOf(source), elements);
}

fn elementTypeOf(v: Value) heap.ElementType {
    if (v.tag() == .heap and heap.heapType(v) == .vector) return heap.asArray(v).element_type;
    if (heap.isString(v)) return heap.asString(v).elementType();
    return .t;
}

fn buildTyped(ev: *Evaluator, kind: Kind, element_type: heap.ElementType, elements: []const Value) Error!Value {
    if (kind == .string) {
        const made = try stringOf(ev, elements);
        heap.asString(made).base = element_type == .base_char;
        heap.asString(made).nil_element = element_type == .nil;
        return made;
    }
    if (kind != .vector or element_type == .t or element_type == .character) return build(ev, kind, elements);
    const limit: i64 = if (element_type == .bit) 1 else 255;
    for (elements) |e| {
        if (!e.isFixnum() or e.toFixnum() < 0 or e.toFixnum() > limit) return ev.typeMismatch(e, if (element_type == .bit) "BIT" else "(UNSIGNED-BYTE 8)");
    }
    const made = try ev.heap.allocArray(&.{elements.len}, element_type);
    @memcpy(heap.asArray(made).storage[0..elements.len], elements);
    return made;
}

fn build(ev: *Evaluator, kind: Kind, elements: []const Value) Error!Value {
    return switch (kind) {
        .list => listOf(ev, elements),
        .vector => ev.heap.allocVector(elements),
        .string => stringOf(ev, elements),
    };
}

fn listOf(ev: *Evaluator, elements: []const Value) Error!Value {
    const list = try ev.heap.list(elements);
    return list;
}

fn stringOf(ev: *Evaluator, elements: []const Value) Error!Value {
    const result = try ev.heap.allocStringUninitialized(elements.len);
    const chars = heap.asString(result).slice();
    for (elements, chars) |element, *c| {
        if (element.tag() != .char) return ev.typeMismatch(element, "CHARACTER");
        c.* = element.toChar();
    }
    return result;
}

// --- result types ---

/// How a sequence of the result type `spec` is built when the type is one
/// of the common names, or null when `%sequence-of-type` has to work it
/// out.
fn commonResultType(spec: Value) ?struct { kind: Kind, element_type: heap.ElementType } {
    if (!spec.isSymbol() or symbol_mod.symbol(spec).home == null) return null;
    const n = symbol_mod.symbol(spec).name;
    const names = [_]struct { []const u8, Kind, heap.ElementType }{
        .{ "LIST", .list, .t },
        .{ "VECTOR", .vector, .t },
        .{ "SIMPLE-VECTOR", .vector, .t },
        .{ "STRING", .string, .character },
        .{ "SIMPLE-STRING", .string, .character },
        .{ "BIT-VECTOR", .vector, .bit },
        .{ "SIMPLE-BIT-VECTOR", .vector, .bit },
    };
    if (!std.mem.eql(u8, symbol_mod.symbol(spec).home.?.name, "COMMON-LISP")) return null;
    for (names) |entry| {
        if (std.mem.eql(u8, n, entry[0])) return .{ .kind = entry[1], .element_type = entry[2] };
    }
    return null;
}

/// A sequence of the result type `spec` holding `elements`.
fn resultOfType(ev: *Evaluator, spec: Value, elements: []const Value) Error!Value {
    if (commonResultType(spec)) |common| return buildTyped(ev, common.kind, common.element_type, elements);
    var held = ev.heap.protect();
    defer held.close();
    try held.push(spec);
    try held.push(try listOf(ev, elements));
    const name = try ev.interner.intern("%SEQUENCE-OF-TYPE");
    const make = ev.env.lookupFunction(name) orelse return ev.unbound(name, Error.UnboundFunction);
    return ev.callFunction(make, held.items());
}

fn concatenateFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 1) return Error.WrongArgCount;

    var elements: std.ArrayList(Value) = .empty;
    defer elements.deinit(ev.allocator);
    for (args[1..]) |seq| {
        try collectElements(ev, seq, &elements);
    }
    return resultOfType(ev, args[0], elements.items);
}

// --- copying and slicing ---

fn copySeqFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    var elements: std.ArrayList(Value) = .empty;
    defer elements.deinit(ev.allocator);
    try collectElements(ev, args[0], &elements);
    return buildLike(ev, args[0], elements.items);
}

/// A bounding index: nil means "leave the default", anything else must be
/// a non-negative integer no larger than `limit`.
fn boundValue(v: Value, limit: usize) Error!?usize {
    if (v.equalsRaw(value.NIL)) return null;
    if (!v.isFixnum() or v.toFixnum() < 0) return Error.TypeError;
    const n: usize = @intCast(v.toFixnum());
    if (n > limit) return Error.TypeError;
    return n;
}

fn subseqFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 2 or args.len > 3) return Error.WrongArgCount;
    var elements: std.ArrayList(Value) = .empty;
    defer elements.deinit(ev.allocator);
    try collectElements(ev, args[0], &elements);

    const start = (try boundValue(args[1], elements.items.len)) orelse 0;
    const end = if (args.len == 3)
        (try boundValue(args[2], elements.items.len)) orelse elements.items.len
    else
        elements.items.len;
    if (start > end) return Error.TypeError;
    return buildLike(ev, args[0], elements.items[start..end]);
}

fn reverseFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    var elements: std.ArrayList(Value) = .empty;
    defer elements.deinit(ev.allocator);
    try collectElements(ev, args[0], &elements);
    std.mem.reverse(Value, elements.items);
    return buildLike(ev, args[0], elements.items);
}

/// `nreverse` reverses a vector or a string where it is, and gives a list
/// back as a fresh one.
fn nreverseFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    var elements: std.ArrayList(Value) = .empty;
    defer elements.deinit(ev.allocator);
    try collectElements(ev, args[0], &elements);
    std.mem.reverse(Value, elements.items);
    return replaceContents(ev, args[0], elements.items);
}

/// `elements` stored over the elements of `seq`, which keeps its identity
/// when it is a vector or a string. A list is built afresh.
fn replaceContents(ev: *Evaluator, seq: Value, elements: []const Value) Error!Value {
    if (try kindOf(ev, seq) == .list) return listOf(ev, elements);
    for (elements, 0..) |element, index| try arrays.storeAt(ev.heap, seq, index, element);
    return seq;
}

// --- keyword options ---

const OptionKey = enum {
    key,
    test_fn,
    test_not,
    start,
    end,
    from_end,
    count,
    initial_value,
    start1,
    end1,
    start2,
    end2,
};
const OptionSet = std.EnumSet(OptionKey);

fn keywordName(option: OptionKey) []const u8 {
    return switch (option) {
        .key => "KEY",
        .test_fn => "TEST",
        .test_not => "TEST-NOT",
        .start => "START",
        .end => "END",
        .from_end => "FROM-END",
        .count => "COUNT",
        .initial_value => "INITIAL-VALUE",
        .start1 => "START1",
        .end1 => "END1",
        .start2 => "START2",
        .end2 => "END2",
    };
}

/// The standard sequence keyword arguments. Each caller declares which of
/// them it accepts; anything else in the argument list is an error.
const Options = struct {
    key: ?Value = null,
    test_fn: ?Value = null,
    test_not: ?Value = null,
    start: usize = 0,
    end: ?usize = null,
    from_end: bool = false,
    count: ?i64 = null,
    initial_value: ?Value = null,
    start1: usize = 0,
    end1: ?usize = null,
    start2: usize = 0,
    end2: ?usize = null,

    /// The leftmost occurrence of a repeated keyword is the one used, and
    /// `:allow-other-keys` with a true value lets unknown keywords through.
    fn parse(ev: *Evaluator, args: []const Value, allowed: OptionSet) Error!Options {
        if (args.len % 2 != 0) return Error.ProgramError;
        const allow_kw = try ev.interner.internKeyword("ALLOW-OTHER-KEYS");
        var allow_other_keys = false;
        var i: usize = 0;
        while (i < args.len) : (i += 2) {
            if (args[i].equalsRaw(allow_kw)) {
                allow_other_keys = truthy(args[i + 1]);
                break;
            }
        }
        var options = Options{};
        var seen: OptionSet = .{};
        i = 0;
        outer: while (i < args.len) : (i += 2) {
            const given = args[i + 1];
            for (std.enums.values(OptionKey)) |option| {
                if (!allowed.contains(option)) continue;
                if (!args[i].equalsRaw(try ev.interner.internKeyword(keywordName(option)))) continue;
                if (!seen.contains(option)) try options.set(ev, option, given);
                seen.insert(option);
                continue :outer;
            }
            if (args[i].equalsRaw(allow_kw) or allow_other_keys) continue;
            return Error.ProgramError;
        }
        if (options.test_fn != null and options.test_not != null) return Error.ProgramError;
        return options;
    }

    fn set(self: *Options, ev: *Evaluator, option: OptionKey, given: Value) Error!void {
        switch (option) {
            .key => self.key = if (given.equalsRaw(value.NIL)) null else try callable(ev, given),
            .test_fn => self.test_fn = try callable(ev, given),
            .test_not => self.test_not = try callable(ev, given),
            .start => self.start = (try boundValue(given, std.math.maxInt(i32))) orelse 0,
            .end => self.end = try boundValue(given, std.math.maxInt(i32)),
            .from_end => self.from_end = !given.equalsRaw(value.NIL),
            .count => self.count = try countLimit(given),
            .initial_value => self.initial_value = given,
            .start1 => self.start1 = (try boundValue(given, std.math.maxInt(i32))) orelse 0,
            .end1 => self.end1 = try boundValue(given, std.math.maxInt(i32)),
            .start2 => self.start2 = (try boundValue(given, std.math.maxInt(i32))) orelse 0,
            .end2 => self.end2 = try boundValue(given, std.math.maxInt(i32)),
        }
    }

    /// Clamp `:start` / `:end` to a sequence of `len` elements.
    fn region(self: Options, len: usize) Error!Region {
        return Region.of(self.start, self.end, len);
    }
};

const Region = struct {
    start: usize,
    end: usize,

    fn of(start: usize, given_end: ?usize, sequence_length: usize) Error!Region {
        const end = given_end orelse sequence_length;
        if (start > sequence_length or end > sequence_length or start > end) return Error.TypeError;
        return .{ .start = start, .end = end };
    }

    fn width(self: Region) usize {
        return self.end - self.start;
    }
};

fn countLimit(given: Value) Error!?i64 {
    if (given.equalsRaw(value.NIL)) return null;
    if (!given.isFixnum()) return Error.TypeError;
    return given.toFixnum();
}

fn callable(ev: *Evaluator, designator: Value) Error!Value {
    if (function.isFunction(designator)) return designator;
    if (designator.isSymbol()) {
        return ev.env.lookupFunction(designator) orelse
            ev.unbound(designator, Error.UnboundFunction);
    }
    return Error.TypeError;
}

fn truthy(v: Value) bool {
    return !v.equalsRaw(value.NIL);
}

/// The element as the `:key` function sees it.
fn keyed(ev: *Evaluator, options: Options, element: Value) Error!Value {
    if (options.key) |k| return ev.callFunction(k, &.{element});
    return element;
}

/// Whether `element` matches `item` under `:test` / `:test-not`, defaulting
/// to `eql`.
fn itemMatches(ev: *Evaluator, options: Options, item: Value, element: Value) Error!bool {
    const subject = try keyed(ev, options, element);
    if (options.test_not) |t| return !truthy(try ev.callFunction(t, &.{ item, subject }));
    if (options.test_fn) |t| return truthy(try ev.callFunction(t, &.{ item, subject }));
    return equality.eql(item, subject);
}

/// Whether `element` satisfies a predicate, optionally inverted for the
/// `-if-not` variants.
fn predicateHolds(ev: *Evaluator, options: Options, pred: Value, element: Value, negate: bool) Error!bool {
    const held = truthy(try ev.callFunction(pred, &.{try keyed(ev, options, element)}));
    return held != negate;
}

/// Elements of a sequence, materialized so every algorithm can index them.
const Elements = struct {
    items: std.ArrayList(Value) = .empty,
    kind: Kind = .list,
    element_type: heap.ElementType = .t,

    fn of(ev: *Evaluator, seq: Value) Error!Elements {
        var self = Elements{ .kind = try kindOf(ev, seq), .element_type = elementTypeOf(seq) };
        errdefer self.deinit(ev);
        try collectElements(ev, seq, &self.items);
        return self;
    }

    fn deinit(self: *Elements, ev: *Evaluator) void {
        self.items.deinit(ev.allocator);
    }
};

// --- map ---

fn mapFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 2) return Error.WrongArgCount;
    const fn_v = try callable(ev, args[1]);

    var produced: std.ArrayList(Value) = .empty;
    defer produced.deinit(ev.allocator);
    try mapOver(ev, fn_v, args[2..], &produced);
    if (args[0].equalsRaw(value.NIL)) return value.NIL;
    return resultOfType(ev, args[0], produced.items);
}

/// Call `fn_v` on corresponding elements of every sequence, stopping at the
/// shortest, collecting each result.
fn mapOver(
    ev: *Evaluator,
    fn_v: Value,
    seqs: []const Value,
    produced: *std.ArrayList(Value),
) Error!void {
    if (seqs.len == 0) return Error.WrongArgCount;

    var collected: std.ArrayList(Elements) = .empty;
    defer {
        for (collected.items) |*e| e.deinit(ev);
        collected.deinit(ev.allocator);
    }
    var shortest: usize = std.math.maxInt(usize);
    for (seqs) |seq| {
        const elements = try Elements.of(ev, seq);
        try collected.append(ev.allocator, elements);
        shortest = @min(shortest, elements.items.items.len);
    }

    var call_args: std.ArrayList(Value) = .empty;
    defer call_args.deinit(ev.allocator);
    var i: usize = 0;
    while (i < shortest) : (i += 1) {
        call_args.clearRetainingCapacity();
        for (collected.items) |elements| {
            try call_args.append(ev.allocator, elements.items.items[i]);
        }
        try produced.append(ev.allocator, try ev.callFunction(fn_v, call_args.items));
    }
}

// --- reduce ---

const REDUCE_OPTIONS = OptionSet.initMany(&.{ .key, .from_end, .start, .end, .initial_value });

fn reduceFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 2) return Error.WrongArgCount;
    const fn_v = try callable(ev, args[0]);
    const options = try Options.parse(ev, args[2..], REDUCE_OPTIONS);

    var elements = try Elements.of(ev, args[1]);
    defer elements.deinit(ev);
    const region = try options.region(elements.items.items.len);

    var subjects: std.ArrayList(Value) = .empty;
    defer subjects.deinit(ev.allocator);
    for (elements.items.items[region.start..region.end]) |element| {
        try subjects.append(ev.allocator, try keyed(ev, options, element));
    }
    if (options.from_end) std.mem.reverse(Value, subjects.items);

    var accumulator: Value = undefined;
    var rest: []const Value = undefined;
    if (options.initial_value) |seed| {
        accumulator = seed;
        rest = subjects.items;
    } else {
        // With no seed and no elements the function is called on nothing.
        if (subjects.items.len == 0) return ev.callFunction(fn_v, &.{});
        accumulator = subjects.items[0];
        rest = subjects.items[1..];
    }
    for (rest) |subject| {
        accumulator = if (options.from_end)
            try ev.callFunction(fn_v, &.{ subject, accumulator })
        else
            try ev.callFunction(fn_v, &.{ accumulator, subject });
    }
    return accumulator;
}

// --- searching and counting ---

const ITEM_OPTIONS = OptionSet.initMany(&.{ .key, .test_fn, .test_not, .start, .end, .from_end });
const PREDICATE_OPTIONS = OptionSet.initMany(&.{ .key, .start, .end, .from_end });

/// What a search returns once it has an index: the element, its position,
/// or nothing at all for a counting pass.
const Want = enum { element, position };

/// Walk the region, in reverse when `:from-end` is set, calling `hit` for
/// each index whose element matches.
fn scan(
    ev: *Evaluator,
    elements: []const Value,
    options: Options,
    matcher: Matcher,
    want: Want,
) Error!Value {
    const region = try options.region(elements.len);
    var i: usize = region.start;
    while (i < region.end) : (i += 1) {
        const index = if (options.from_end) region.end - 1 - (i - region.start) else i;
        if (try matcher.matches(ev, options, elements[index])) {
            return switch (want) {
                .element => elements[index],
                .position => Value.fromFixnum(@intCast(index)),
            };
        }
    }
    return value.NIL;
}

/// Either an item compared under `:test`, or a predicate applied to each
/// element, possibly inverted.
const Matcher = union(enum) {
    item: Value,
    predicate: struct { fn_v: Value, negate: bool },

    fn matches(self: Matcher, ev: *Evaluator, options: Options, element: Value) Error!bool {
        return switch (self) {
            .item => |item| itemMatches(ev, options, item, element),
            .predicate => |pred| predicateHolds(ev, options, pred.fn_v, element, pred.negate),
        };
    }
};

/// Shared entry for `find` / `position` / `count` and their `-if` forms.
fn search(ev: *Evaluator, args: []const Value, spec: SearchSpec) Error!Value {
    if (args.len < 2) return Error.WrongArgCount;
    const options = try Options.parse(ev, args[2..], spec.allowed);
    const matcher: Matcher = if (spec.predicate)
        .{ .predicate = .{ .fn_v = try callable(ev, args[0]), .negate = spec.negate } }
    else
        .{ .item = args[0] };

    var elements = try Elements.of(ev, args[1]);
    defer elements.deinit(ev);
    if (spec.want) |want| return scan(ev, elements.items.items, options, matcher, want);

    const region = try options.region(elements.items.items.len);
    const counted = elements.items.items[region.start..region.end];
    var total: i64 = 0;
    for (0..counted.len) |step| {
        const index = if (options.from_end) counted.len - 1 - step else step;
        if (try matcher.matches(ev, options, counted[index])) total += 1;
    }
    return Value.fromFixnum(total);
}

/// One search entry point: what it matches on, and what it returns. A null
/// `want` means it counts instead of returning a hit.
const SearchSpec = struct {
    predicate: bool,
    negate: bool = false,
    want: ?Want,
    allowed: OptionSet,
};

fn findFn(p: *anyopaque, args: []const Value) Error!Value {
    return search(evaluator(p), args, .{ .predicate = false, .want = .element, .allowed = ITEM_OPTIONS });
}

fn findIfFn(p: *anyopaque, args: []const Value) Error!Value {
    return search(evaluator(p), args, .{ .predicate = true, .want = .element, .allowed = PREDICATE_OPTIONS });
}

fn findIfNotFn(p: *anyopaque, args: []const Value) Error!Value {
    return search(evaluator(p), args, .{
        .predicate = true,
        .negate = true,
        .want = .element,
        .allowed = PREDICATE_OPTIONS,
    });
}

fn positionFn(p: *anyopaque, args: []const Value) Error!Value {
    return search(evaluator(p), args, .{ .predicate = false, .want = .position, .allowed = ITEM_OPTIONS });
}

fn positionIfFn(p: *anyopaque, args: []const Value) Error!Value {
    return search(evaluator(p), args, .{ .predicate = true, .want = .position, .allowed = PREDICATE_OPTIONS });
}

fn positionIfNotFn(p: *anyopaque, args: []const Value) Error!Value {
    return search(evaluator(p), args, .{
        .predicate = true,
        .negate = true,
        .want = .position,
        .allowed = PREDICATE_OPTIONS,
    });
}

fn countFn(p: *anyopaque, args: []const Value) Error!Value {
    return search(evaluator(p), args, .{ .predicate = false, .want = null, .allowed = ITEM_OPTIONS });
}

fn countIfFn(p: *anyopaque, args: []const Value) Error!Value {
    return search(evaluator(p), args, .{ .predicate = true, .want = null, .allowed = PREDICATE_OPTIONS });
}

fn countIfNotFn(p: *anyopaque, args: []const Value) Error!Value {
    return search(evaluator(p), args, .{
        .predicate = true,
        .negate = true,
        .want = null,
        .allowed = PREDICATE_OPTIONS,
    });
}

// --- removal and substitution ---

const REMOVE_ITEM_OPTIONS = OptionSet.initMany(&.{
    .key, .test_fn, .test_not, .start, .end, .from_end, .count,
});
const REMOVE_PREDICATE_OPTIONS = OptionSet.initMany(&.{ .key, .start, .end, .from_end, .count });

/// Mark the elements a removal or substitution acts on. `:count` caps how
/// many are marked, taken from the end when `:from-end` is set.
fn markMatches(
    ev: *Evaluator,
    elements: []const Value,
    options: Options,
    matcher: Matcher,
    marks: []bool,
) Error!void {
    const region = try options.region(elements.len);
    var budget: i64 = options.count orelse std.math.maxInt(i64);
    var i: usize = region.start;
    while (i < region.end and budget > 0) : (i += 1) {
        const index = if (options.from_end) region.end - 1 - (i - region.start) else i;
        if (try matcher.matches(ev, options, elements[index])) {
            marks[index] = true;
            budget -= 1;
        }
    }
}

fn removeMarked(ev: *Evaluator, elements: Elements, marks: []const bool) Error!Value {
    var kept: std.ArrayList(Value) = .empty;
    defer kept.deinit(ev.allocator);
    for (elements.items.items, marks) |element, marked| {
        if (!marked) try kept.append(ev.allocator, element);
    }
    return buildTyped(ev, elements.kind, elements.element_type, kept.items);
}

fn removeWith(ev: *Evaluator, args: []const Value, spec: SearchSpec) Error!Value {
    if (args.len < 2) return Error.WrongArgCount;
    const options = try Options.parse(ev, args[2..], spec.allowed);
    const matcher: Matcher = if (spec.predicate)
        .{ .predicate = .{ .fn_v = try callable(ev, args[0]), .negate = spec.negate } }
    else
        .{ .item = args[0] };

    var elements = try Elements.of(ev, args[1]);
    defer elements.deinit(ev);
    const marks = try ev.allocator.alloc(bool, elements.items.items.len);
    defer ev.allocator.free(marks);
    @memset(marks, false);

    try markMatches(ev, elements.items.items, options, matcher, marks);
    return removeMarked(ev, elements, marks);
}

fn removeFn(p: *anyopaque, args: []const Value) Error!Value {
    return removeWith(evaluator(p), args, .{
        .predicate = false,
        .want = null,
        .allowed = REMOVE_ITEM_OPTIONS,
    });
}

fn removeIfFn(p: *anyopaque, args: []const Value) Error!Value {
    return removeWith(evaluator(p), args, .{
        .predicate = true,
        .want = null,
        .allowed = REMOVE_PREDICATE_OPTIONS,
    });
}

fn removeIfNotFn(p: *anyopaque, args: []const Value) Error!Value {
    return removeWith(evaluator(p), args, .{
        .predicate = true,
        .negate = true,
        .want = null,
        .allowed = REMOVE_PREDICATE_OPTIONS,
    });
}

/// The elements of `args[2]` with the ones `substitute` replaces replaced.
fn substituted(ev: *Evaluator, args: []const Value) Error!Elements {
    if (args.len < 3) return Error.WrongArgCount;
    const options = try Options.parse(ev, args[3..], REMOVE_ITEM_OPTIONS);

    var elements = try Elements.of(ev, args[2]);
    errdefer elements.deinit(ev);
    const marks = try ev.allocator.alloc(bool, elements.items.items.len);
    defer ev.allocator.free(marks);
    @memset(marks, false);

    try markMatches(ev, elements.items.items, options, .{ .item = args[1] }, marks);
    for (elements.items.items, marks) |*element, marked| {
        if (marked) element.* = args[0];
    }
    return elements;
}

fn substituteFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    var elements = try substituted(ev, args);
    defer elements.deinit(ev);
    return buildTyped(ev, elements.kind, elements.element_type, elements.items.items);
}

fn nsubstituteFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    var elements = try substituted(ev, args);
    defer elements.deinit(ev);
    if (elements.kind != .list) return replaceContents(ev, args[2], elements.items.items);
    var rest = args[2];
    for (elements.items.items) |element| {
        heap.setCar(ev.heap, rest, element);
        rest = heap.cdr(rest);
    }
    return args[2];
}

// --- sorting ---

const SORT_OPTIONS = OptionSet.initMany(&.{.key});

/// Strict ordering under the caller's predicate, seen through `:key`.
fn precedes(ev: *Evaluator, options: Options, pred: Value, a: Value, b: Value) Error!bool {
    const ka = try keyed(ev, options, a);
    const kb = try keyed(ev, options, b);
    return truthy(try ev.callFunction(pred, &.{ ka, kb }));
}

/// Bottom-up merge sort. Stable, and its comparator can fail, which
/// std.sort's cannot.
fn mergeSort(
    ev: *Evaluator,
    options: Options,
    pred: Value,
    items: []Value,
    scratch: []Value,
) Error!void {
    if (items.len < 2) return;
    const middle = items.len / 2;
    try mergeSort(ev, options, pred, items[0..middle], scratch[0..middle]);
    try mergeSort(ev, options, pred, items[middle..], scratch[middle..]);
    @memcpy(scratch, items);
    try mergeRuns(ev, options, pred, scratch[0..middle], scratch[middle..], items);
}

/// Merge two ordered runs into `out`, taking from `left` on a tie so equal
/// elements keep their original order.
fn mergeRuns(
    ev: *Evaluator,
    options: Options,
    pred: Value,
    left: []const Value,
    right: []const Value,
    out: []Value,
) Error!void {
    var i: usize = 0;
    var j: usize = 0;
    var o: usize = 0;
    while (i < left.len and j < right.len) : (o += 1) {
        if (try precedes(ev, options, pred, right[j], left[i])) {
            out[o] = right[j];
            j += 1;
        } else {
            out[o] = left[i];
            i += 1;
        }
    }
    while (i < left.len) : ({
        i += 1;
        o += 1;
    }) out[o] = left[i];
    while (j < right.len) : ({
        j += 1;
        o += 1;
    }) out[o] = right[j];
}

fn sortFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 2) return Error.WrongArgCount;
    const pred = try callable(ev, args[1]);
    const options = try Options.parse(ev, args[2..], SORT_OPTIONS);

    var elements = try Elements.of(ev, args[0]);
    defer elements.deinit(ev);
    const scratch = try ev.allocator.alloc(Value, elements.items.items.len);
    defer ev.allocator.free(scratch);
    try mergeSort(ev, options, pred, elements.items.items, scratch);
    return replaceContents(ev, args[0], elements.items.items);
}

fn mergeFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 4) return Error.WrongArgCount;
    const pred = try callable(ev, args[3]);
    const options = try Options.parse(ev, args[4..], SORT_OPTIONS);

    var left = try Elements.of(ev, args[1]);
    defer left.deinit(ev);
    var right = try Elements.of(ev, args[2]);
    defer right.deinit(ev);

    const total = left.items.items.len + right.items.items.len;
    const out = try ev.allocator.alloc(Value, total);
    defer ev.allocator.free(out);
    try mergeRuns(ev, options, pred, left.items.items, right.items.items, out);
    return resultOfType(ev, args[0], out);
}

// --- mismatch and search ---

const PAIR_OPTIONS = OptionSet.initMany(&.{
    .key, .test_fn, .test_not, .from_end, .start1, .end1, .start2, .end2,
});

/// Whether an element of the first sequence matches one of the second,
/// with `:key` applied to both.
fn pairMatches(ev: *Evaluator, options: Options, first: Value, second: Value) Error!bool {
    return itemMatches(ev, options, try keyed(ev, options, first), second);
}

/// The two sequences of a `mismatch` or `search` call, materialized, with
/// the regions their bounding indices select.
const Pair = struct {
    options: Options,
    first: Elements,
    second: Elements,
    region1: Region,
    region2: Region,

    fn of(ev: *Evaluator, args: []const Value) Error!Pair {
        if (args.len < 2) return Error.WrongArgCount;
        const options = try Options.parse(ev, args[2..], PAIR_OPTIONS);
        var first = try Elements.of(ev, args[0]);
        errdefer first.deinit(ev);
        var second = try Elements.of(ev, args[1]);
        errdefer second.deinit(ev);
        return .{
            .options = options,
            .region1 = try Region.of(options.start1, options.end1, first.items.items.len),
            .region2 = try Region.of(options.start2, options.end2, second.items.items.len),
            .first = first,
            .second = second,
        };
    }

    fn deinit(self: *Pair, ev: *Evaluator) void {
        self.first.deinit(ev);
        self.second.deinit(ev);
    }

    fn matchesAt(self: Pair, ev: *Evaluator, index1: usize, index2: usize) Error!bool {
        return pairMatches(ev, self.options, self.first.items.items[index1], self.second.items.items[index2]);
    }
};

fn mismatchFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    var pair = try Pair.of(ev, args);
    defer pair.deinit(ev);
    const region1 = pair.region1;
    const region2 = pair.region2;
    const shared = @min(region1.width(), region2.width());

    var offset: usize = 0;
    while (offset < shared) : (offset += 1) {
        if (pair.options.from_end) {
            if (!try pair.matchesAt(ev, region1.end - 1 - offset, region2.end - 1 - offset)) {
                return Value.fromFixnum(@intCast(region1.end - offset));
            }
        } else if (!try pair.matchesAt(ev, region1.start + offset, region2.start + offset)) {
            return Value.fromFixnum(@intCast(region1.start + offset));
        }
    }
    if (region1.width() == region2.width()) return value.NIL;
    const differs_at = if (pair.options.from_end) region1.end - shared else region1.start + shared;
    return Value.fromFixnum(@intCast(differs_at));
}

fn searchFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    var pair = try Pair.of(ev, args);
    defer pair.deinit(ev);
    const width = pair.region1.width();
    if (width > pair.region2.width()) return value.NIL;
    const origins = pair.region2.width() - width + 1;

    var step: usize = 0;
    while (step < origins) : (step += 1) {
        const origin = if (pair.options.from_end)
            pair.region2.start + origins - 1 - step
        else
            pair.region2.start + step;
        if (try matchesFrom(ev, pair, origin)) return Value.fromFixnum(@intCast(origin));
    }
    return value.NIL;
}

/// Whether the first sequence's region matches the second starting at
/// `origin`.
fn matchesFrom(ev: *Evaluator, pair: Pair, origin: usize) Error!bool {
    var offset: usize = 0;
    while (offset < pair.region1.width()) : (offset += 1) {
        if (!try pair.matchesAt(ev, pair.region1.start + offset, origin + offset)) return false;
    }
    return true;
}
