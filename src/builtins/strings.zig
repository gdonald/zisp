//! String builtins. A string element is a character stored in one byte, so
//! indexing and in-place update are constant time. Characters past code 255
//! are rejected by the reader and by `(setf char)`; wider strings arrive
//! with specialized array element types.

const std = @import("std");
const value = @import("../runtime/value.zig");
const heap = @import("../runtime/heap.zig");
const symbol_mod = @import("../runtime/symbol.zig");
const character = @import("../runtime/character.zig");
const eval_mod = @import("../eval/eval.zig");
const function = @import("../eval/function.zig");

const Value = value.Value;
const Evaluator = eval_mod.Evaluator;
const Error = function.NativeError;

fn evaluator(p: *anyopaque) *Evaluator {
    return Evaluator.fromOpaque(p);
}

pub fn registerStrings(ev: *Evaluator) !void {
    _ = try ev.defineNative("STRING", &stringFn);
    _ = try ev.defineNative("SIMPLE-STRING-P", &simpleStringPFn);
    _ = try ev.defineNative("MAKE-STRING", &makeStringFn);
    _ = try ev.defineNative("CHAR", &charFn);
    _ = try ev.defineNative("SCHAR", &charFn);
    _ = try ev.defineNative("%SET-CHAR", &setCharFn);
    _ = try ev.defineNative("STRING=", comparisonFn(.eq, false));
    _ = try ev.defineNative("STRING/=", comparisonFn(.ne, false));
    _ = try ev.defineNative("STRING<", comparisonFn(.lt, false));
    _ = try ev.defineNative("STRING>", comparisonFn(.gt, false));
    _ = try ev.defineNative("STRING<=", comparisonFn(.le, false));
    _ = try ev.defineNative("STRING>=", comparisonFn(.ge, false));
    _ = try ev.defineNative("STRING-EQUAL", comparisonFn(.eq, true));
    _ = try ev.defineNative("STRING-NOT-EQUAL", comparisonFn(.ne, true));
    _ = try ev.defineNative("STRING-LESSP", comparisonFn(.lt, true));
    _ = try ev.defineNative("STRING-GREATERP", comparisonFn(.gt, true));
    _ = try ev.defineNative("STRING-NOT-GREATERP", comparisonFn(.le, true));
    _ = try ev.defineNative("STRING-NOT-LESSP", comparisonFn(.ge, true));
    _ = try ev.defineNative("STRING-UPCASE", &stringUpcaseFn);
    _ = try ev.defineNative("STRING-DOWNCASE", &stringDowncaseFn);
    _ = try ev.defineNative("STRING-CAPITALIZE", &stringCapitalizeFn);
    _ = try ev.defineNative("NSTRING-UPCASE", &nstringUpcaseFn);
    _ = try ev.defineNative("NSTRING-DOWNCASE", &nstringDowncaseFn);
    _ = try ev.defineNative("NSTRING-CAPITALIZE", &nstringCapitalizeFn);
    _ = try ev.defineNative("STRING-TRIM", &stringTrimFn);
    _ = try ev.defineNative("STRING-LEFT-TRIM", &stringLeftTrimFn);
    _ = try ev.defineNative("STRING-RIGHT-TRIM", &stringRightTrimFn);
    _ = try ev.defineNative("UNICODE-UPCASE", fullCaseFn(.upcase));
    _ = try ev.defineNative("UNICODE-DOWNCASE", fullCaseFn(.downcase));
    _ = try ev.defineNative("UNICODE-CAPITALIZE", fullCaseFn(.capitalize));
}

/// The characters of a string.
pub fn charsOf(v: Value) Error![]u32 {
    if (!heap.isString(v)) return Error.TypeError;
    return heap.asString(v).slice();
}

/// A string designator as a string: a string is itself, a symbol becomes
/// its name, and a character becomes a one-character string.
fn designatorString(ev: *Evaluator, v: Value) Error!Value {
    if (heap.isString(v)) return v;
    if (v.isSymbol()) return ev.heap.allocString(symbol_mod.symbol(v).name);
    if (v.tag() == .char) return ev.heap.allocStringFromChars(&.{v.toChar()});
    return Error.TypeError;
}

fn designatorText(ev: *Evaluator, v: Value) Error![]const u32 {
    return heap.asString(try designatorString(ev, v)).constSlice();
}

fn stringFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    return designatorString(ev, args[0]);
}

fn simpleStringPFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 1) return Error.WrongArgCount;
    return if (heap.isString(args[0])) value.T else value.NIL;
}

fn charCode(v: Value) Error!u32 {
    if (v.tag() != .char) return Error.TypeError;
    return v.toChar();
}

fn makeStringFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len == 0 or (args.len - 1) % 2 != 0) return Error.WrongArgCount;
    if (!args[0].isFixnum() or args[0].toFixnum() < 0) return Error.TypeError;
    const size: usize = @intCast(args[0].toFixnum());

    var given: [2]?Value = undefined;
    try keywordValues(ev, args[1..], &.{ "INITIAL-ELEMENT", "ELEMENT-TYPE" }, &given);
    const fill: u32 = if (given[0]) |v| try charCode(v) else ' ';
    var base = false;
    if (given[1]) |v| {
        if (v.equalsRaw(value.NIL)) {
            base = true;
        } else {
            if (!isCharacterType(v)) return Error.TypeError;
            base = !std.mem.eql(u8, symbol_mod.symbol(v).name, "CHARACTER");
        }
    }

    const result = try ev.heap.allocStringUninitialized(size);
    @memset(heap.asString(result).slice(), fill);
    heap.asString(result).base = base;
    return result;
}

/// Fill `out` with the value of each keyword in `names`, taken from its
/// leftmost occurrence in `opts`, or null when it is absent. Any other
/// keyword is a program error unless `:allow-other-keys` is true.
pub fn keywordValues(ev: *Evaluator, opts: []const Value, names: []const []const u8, out: []?Value) Error!void {
    if (opts.len % 2 != 0) return Error.WrongArgCount;
    @memset(out, null);
    const allow_kw = try ev.interner.internKeyword("ALLOW-OTHER-KEYS");
    var allow_other_keys: ?bool = null;
    var unknown_key = false;
    var i: usize = 0;
    outer: while (i < opts.len) : (i += 2) {
        if (opts[i].equalsRaw(allow_kw)) {
            if (allow_other_keys == null) allow_other_keys = !opts[i + 1].equalsRaw(value.NIL);
            continue;
        }
        for (names, out) |name, *slot| {
            if (!opts[i].equalsRaw(try ev.interner.internKeyword(name))) continue;
            if (slot.* == null) slot.* = opts[i + 1];
            continue :outer;
        }
        unknown_key = true;
    }
    if (unknown_key and allow_other_keys != true) return Error.ProgramError;
}

fn isCharacterType(spec: Value) bool {
    if (!spec.isSymbol()) return false;
    const n = symbol_mod.symbol(spec).name;
    return std.mem.eql(u8, n, "CHARACTER") or std.mem.eql(u8, n, "BASE-CHAR") or
        std.mem.eql(u8, n, "STANDARD-CHAR");
}

/// The element at `index_v`, bounds-checked against `chars`.
fn indexInto(chars: []const u32, index_v: Value) Error!usize {
    if (!index_v.isFixnum() or index_v.toFixnum() < 0) return Error.TypeError;
    const i: usize = @intCast(index_v.toFixnum());
    if (i >= chars.len) return Error.TypeError;
    return i;
}

/// Every character the string holds, past its fill pointer included,
/// which is what `char` and `schar` index.
fn storageOf(v: Value) Error![]u32 {
    if (!heap.isString(v)) return Error.TypeError;
    return heap.asString(v).allocated();
}

fn charFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 2) return Error.WrongArgCount;
    const chars = try storageOf(args[0]);
    return Value.fromChar(@intCast(chars[try indexInto(chars, args[1])]));
}

fn setCharFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 3) return Error.WrongArgCount;
    const chars = try storageOf(args[0]);
    const code = try charCode(args[2]);
    if (heap.asString(args[0]).nil_element or (code > 0xFF and heap.asString(args[0]).base)) return Error.TypeError;
    chars[try indexInto(chars, args[1])] = code;
    return args[2];
}

/// The `:start1 :end1 :start2 :end2` bounding indices the string comparisons
/// accept, resolved against the two strings they delimit.
const Bounds = struct {
    a: []const u32,
    b: []const u32,
    /// Where `a` starts inside its whole string, so a mismatch can be
    /// reported as an index into that string rather than into the slice.
    a_offset: usize,

    fn parse(ev: *Evaluator, a_all: []const u32, b_all: []const u32, opts: []const Value) Error!Bounds {
        var given: [4]?Value = undefined;
        try keywordValues(ev, opts, &.{ "START1", "END1", "START2", "END2" }, &given);
        const start1 = try boundOr(given[0], a_all.len, 0);
        const end1 = try boundOr(given[1], a_all.len, a_all.len);
        const start2 = try boundOr(given[2], b_all.len, 0);
        const end2 = try boundOr(given[3], b_all.len, b_all.len);
        if (start1 > end1 or start2 > end2) return Error.TypeError;
        return .{ .a = a_all[start1..end1], .b = b_all[start2..end2], .a_offset = start1 };
    }
};

/// A bounding index given as `v`, or `default` when it is absent or NIL.
fn boundOr(v: ?Value, limit: usize, default: usize) Error!usize {
    const given = v orelse return default;
    return (try boundValue(given, limit)) orelse default;
}

/// NIL means "leave the default"; anything else must be an index in range.
fn boundValue(v: Value, limit: usize) Error!?usize {
    if (v.equalsRaw(value.NIL)) return null;
    if (!v.isFixnum() or v.toFixnum() < 0) return Error.TypeError;
    const n: usize = @intCast(v.toFixnum());
    if (n > limit) return Error.TypeError;
    return n;
}

/// Both operands of a string comparison, resolved through their
/// designators and clipped to the bounding indices.
const Operands = struct {
    bounds: Bounds = undefined,

    fn resolve(self: *Operands, ev: *Evaluator, args: []const Value) Error!void {
        if (args.len < 2) return Error.WrongArgCount;
        const a = try designatorText(ev, args[0]);
        const b = try designatorText(ev, args[1]);
        self.bounds = try Bounds.parse(ev, a, b, args[2..]);
    }
};

/// How two strings ordered, and where they first differed. The index is
/// into the first string, counted from the start of the whole string
/// rather than from the region compared.
const Ordering = struct {
    index: usize,
    order: enum { less, same, greater },
};

fn orderOf(a: []const u32, b: []const u32, offset: usize, folded: bool) Ordering {
    var i: usize = 0;
    while (i < a.len and i < b.len) : (i += 1) {
        const ca = if (folded) character.upcase(@intCast(a[i])) else @as(u21, @intCast(a[i]));
        const cb = if (folded) character.upcase(@intCast(b[i])) else @as(u21, @intCast(b[i]));
        if (ca != cb) {
            return .{ .index = offset + i, .order = if (ca < cb) .less else .greater };
        }
    }
    if (a.len == b.len) return .{ .index = offset + i, .order = .same };
    return .{ .index = offset + i, .order = if (a.len < b.len) .less else .greater };
}

/// Which of the twelve comparisons a name stands for. The four that ask
/// about equality answer with `t` or `nil`; the rest answer with the
/// index where the two strings first differed.
const StringTest = enum { eq, ne, lt, gt, le, ge };

fn comparisonFn(comptime which: StringTest, comptime folded: bool) function.NativeFn {
    return struct {
        fn f(p: *anyopaque, args: []const Value) Error!Value {
            var ops = Operands{};
            try ops.resolve(evaluator(p), args);
            const found = orderOf(ops.bounds.a, ops.bounds.b, ops.bounds.a_offset, folded);
            const holds = switch (which) {
                .eq => found.order == .same,
                .ne => found.order != .same,
                .lt => found.order == .less,
                .gt => found.order == .greater,
                .le => found.order != .greater,
                .ge => found.order != .less,
            };
            if (!holds) return value.NIL;
            if (which == .eq) return value.T;
            return Value.fromFixnum(@intCast(found.index));
        }
    }.f;
}

// --- case conversion ---

/// The `:start` / `:end` region of one string, as an index pair into it.
const Region = struct {
    start: usize,
    end: usize,

    fn parse(ev: *Evaluator, len: usize, opts: []const Value) Error!Region {
        var given: [2]?Value = undefined;
        try keywordValues(ev, opts, &.{ "START", "END" }, &given);
        const region = Region{ .start = try boundOr(given[0], len, 0), .end = try boundOr(given[1], len, len) };
        if (region.start > region.end) return Error.TypeError;
        return region;
    }
};

const CaseKind = enum { upcase, downcase, capitalize };

fn recased(c: u32, upward: bool) u32 {
    return if (upward) character.upcase(@intCast(c)) else character.downcase(@intCast(c));
}

/// Rewrite `chars[region]` in place. Capitalization uppercases the first
/// character of each alphanumeric run and lowercases the rest.
fn recase(chars: []u32, region: Region, kind: CaseKind) void {
    var in_word = false;
    for (chars[region.start..region.end]) |*c| {
        switch (kind) {
            .upcase => c.* = recased(c.*, true),
            .downcase => c.* = recased(c.*, false),
            .capitalize => {
                const alphanumeric = character.isAlphanumeric(@intCast(c.*));
                c.* = recased(c.*, alphanumeric and !in_word);
                in_word = alphanumeric;
            },
        }
    }
}

/// The non-destructive case functions take a string designator and return a
/// fresh string; the `n` variants take a string and rewrite it in place.
fn recasedString(ev: *Evaluator, args: []const Value, kind: CaseKind, in_place: bool) Error!Value {
    if (args.len < 1) return Error.WrongArgCount;
    var target = args[0];
    if (!in_place) {
        target = try ev.heap.allocStringFromChars(try designatorText(ev, args[0]));
    }
    const chars = try charsOf(target);
    recase(chars, try Region.parse(ev, chars.len, args[1..]), kind);
    return target;
}

fn stringUpcaseFn(p: *anyopaque, args: []const Value) Error!Value {
    return recasedString(evaluator(p), args, .upcase, false);
}

fn stringDowncaseFn(p: *anyopaque, args: []const Value) Error!Value {
    return recasedString(evaluator(p), args, .downcase, false);
}

fn stringCapitalizeFn(p: *anyopaque, args: []const Value) Error!Value {
    return recasedString(evaluator(p), args, .capitalize, false);
}

fn nstringUpcaseFn(p: *anyopaque, args: []const Value) Error!Value {
    return recasedString(evaluator(p), args, .upcase, true);
}

fn nstringDowncaseFn(p: *anyopaque, args: []const Value) Error!Value {
    return recasedString(evaluator(p), args, .downcase, true);
}

fn nstringCapitalizeFn(p: *anyopaque, args: []const Value) Error!Value {
    return recasedString(evaluator(p), args, .capitalize, true);
}

// --- trimming ---

const TrimSides = struct { left: bool, right: bool };

/// True when `c` is one of the characters in the bag, a sequence of
/// character designators given as a list, a string or a vector.
fn inBag(ev: *Evaluator, bag: Value, c: u32) Error!bool {
    if (heap.isString(bag)) {
        return std.mem.indexOfScalar(u32, heap.asString(bag).constSlice(), c) != null;
    }
    if (bag.tag() == .heap and heap.heapType(bag) == .vector and heap.asArray(bag).rank == 1) {
        for (heap.arrayActive(bag)) |element| {
            if (element.tag() == .char and element.toChar() == c) return true;
        }
        return false;
    }
    var rest = bag;
    while (rest.isCons()) : (rest = heap.cdr(rest)) {
        const text = try designatorText(ev, heap.car(rest));
        if (text.len == 1 and text[0] == c) return true;
    }
    if (!rest.equalsRaw(value.NIL)) return Error.TypeError;
    return false;
}

fn trimmed(ev: *Evaluator, args: []const Value, sides: TrimSides) Error!Value {
    if (args.len != 2) return Error.WrongArgCount;
    const text = try designatorText(ev, args[1]);
    var start: usize = 0;
    var end: usize = text.len;
    if (sides.left) {
        while (start < end and try inBag(ev, args[0], text[start])) start += 1;
    }
    if (sides.right) {
        while (end > start and try inBag(ev, args[0], text[end - 1])) end -= 1;
    }
    return ev.heap.allocStringFromChars(text[start..end]);
}

fn stringTrimFn(p: *anyopaque, args: []const Value) Error!Value {
    return trimmed(evaluator(p), args, .{ .left = true, .right = true });
}

fn stringLeftTrimFn(p: *anyopaque, args: []const Value) Error!Value {
    return trimmed(evaluator(p), args, .{ .left = true, .right = false });
}

fn stringRightTrimFn(p: *anyopaque, args: []const Value) Error!Value {
    return trimmed(evaluator(p), args, .{ .left = false, .right = true });
}

// --- full Unicode case mapping ---

/// Where the standard's own case functions map one character to one,
/// these apply the full mappings, so a ligature or a sharp s expands and
/// a capital sigma picks its final form from context.
///
/// CLHS defines `string-upcase` in terms of `char-upcase`, which is a
/// one-to-one mapping, so these cannot replace it and are separate.
fn fullCaseFn(comptime kind: CaseKind) function.NativeFn {
    return struct {
        fn f(p: *anyopaque, args: []const Value) Error!Value {
            const ev = evaluator(p);
            if (args.len != 1) return Error.WrongArgCount;
            const text = try designatorText(ev, args[0]);

            var out: std.ArrayList(u32) = .empty;
            defer out.deinit(ev.allocator);
            var in_word = false;
            for (text, 0..) |code, i| {
                const c: u21 = @intCast(code);
                const upward = switch (kind) {
                    .upcase => true,
                    .downcase => false,
                    .capitalize => !in_word and character.isCased(c),
                };
                const expansion = if (upward)
                    character.fullUpcase(c)
                else
                    character.fullDowncase(c, isFinalPosition(text, i));
                for (expansion.slice()) |mapped| try out.append(ev.allocator, mapped);
                if (kind == .capitalize) in_word = character.isCased(c);
            }
            return ev.heap.allocStringFromChars(out.items);
        }
    }.f;
}

/// Unicode's Final_Sigma condition: the character is preceded by a cased
/// character and not followed by one.
fn isFinalPosition(text: []const u32, i: usize) bool {
    if (i == 0) return false;
    if (!character.isCased(@intCast(text[i - 1]))) return false;
    if (i + 1 >= text.len) return true;
    return !character.isCased(@intCast(text[i + 1]));
}
