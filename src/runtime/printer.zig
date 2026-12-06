//! Common Lisp printer.
//!
//! Three CL-named entry points share one core driver `write`:
//!
//!   * `prin1`  — readable, with escapes (`*print-escape*` T)
//!   * `princ`  — human, no escapes (`*print-escape*` NIL, `*print-readably*` NIL)
//!   * `print`  — newline + prin1 + space (CL's "fresh-line + readable + space")
//!
//! Settings track `*print-readably*` / `*print-escape*` / `*print-base*` /
//! `*print-radix*`. `*print-circle*` only requires the safe-from-
//! infinite-loop minimum here — cycles print as `#<cycle>` placeholders
//! rather than the full `#1=` / `#1#` markers, which wait for the pretty
//! printer.
//!
//! The bare `print` / `printToOwnedSlice` driver functions keep prin1-style
//! defaults and live alongside the CL-named variants.

const std = @import("std");
const value = @import("value.zig");
const heap = @import("heap.zig");
const character = @import("character.zig");
const circle_mod = @import("circle.zig");
const pathname = @import("pathname.zig");
const symbol = @import("symbol.zig");
const package = @import("package.zig");
const function = @import("../eval/function.zig");
const Value = value.Value;

const MAX_DEPTH: u32 = 1024;

/// How a symbol's name is cased on output, which is what
/// `*print-case*` names.
pub const Case = enum { upcase, downcase, capitalize };

/// The current readtable's case, which decides which characters of a
/// symbol's name need escaping and which `*print-case*` applies to
/// (CLHS 22.1.3.3.2).
pub const ReadCase = enum(u64) { upcase = 0, downcase = 1, preserve = 2, invert = 3 };

/// The object the last `NotReadable` failure could not print.
pub var unreadable_object: Value = .{ .raw = 0 };

/// Mirrors the CL `*print-...*` variables. `format.printerSettings`
/// reads them out of the dynamic environment; the defaults here are what
/// a caller with no evaluator to hand gets.
pub const Settings = struct {
    /// `*print-escape*` — wrap strings in quotes, escape symbols, etc.
    escape: bool = true,
    /// `*print-readably*` — when true, escape regardless of `escape`.
    /// CLHS 22.1.3.5: readably output must round-trip via `read`.
    readably: bool = false,
    /// `*read-default-float-format*`, as the exponent marker its type
    /// carries. A float of that type prints its exponent with `e` and
    /// needs no marker in fixed form.
    default_float: u8 = 'f',
    /// `*print-base*` — radix used for integer/ratio output; clamped to
    /// `[2, 36]`. Defaults to 10.
    base: u8 = 10,
    /// `*print-radix*` — when true, prefix radix indicator (`#b`, `#o`,
    /// `#x`, or `#nnR`) ahead of integers and ratios.
    radix: bool = false,
    /// Labels for `*print-circle*`. When set, an object that appears
    /// more than once prints as `#n=` the first time and `#n#` after.
    circle: ?*circle_mod.State = null,
    /// `*print-case*` — how a symbol whose name is upper case is cased
    /// on output. Only what escaping leaves unquoted is recased.
    case: Case = .upcase,
    /// `*print-level*` — how many levels down to print before an object
    /// stands in as `#`. Null prints every level.
    level: ?u32 = null,
    /// `*print-length*` — how many elements of a list or vector to print
    /// before the rest stands in as `...`. Null prints them all.
    length: ?u32 = null,
    /// `*print-gensym*` — mark an uninterned symbol with `#:`.
    gensym: bool = true,
    /// `*print-array*` — print the elements of an array other than a
    /// string, rather than `#<...>`.
    array: bool = true,
    /// The case of the readtable a printed symbol will be read with.
    read_case: ReadCase = .upcase,
    /// Value of `*package*`. Symbols accessible in it print unqualified;
    /// everything else gets a `pkg:` or `pkg::` prefix. When null there is
    /// no package context and no symbol is qualified.
    current_package: ?*package.Package = null,
    /// What prints an instance, which is `print-object` once an evaluator
    /// is at hand. Without one an instance prints as `#<CLASS>`.
    hook: ?ObjectHook = null,
    /// The one object the hook is not asked about, so `print-object`'s
    /// default method can hand an object back to the printer.
    unhooked: Value = .{ .raw = 0 },
};

/// Prints an object on the printer's behalf. `wants` says whether it
/// takes the object at all.
pub const ObjectHook = struct {
    context: *anyopaque,
    wants: *const fn (context: *anyopaque, v: Value) bool,
    print: *const fn (context: *anyopaque, writer: *std.Io.Writer, v: Value, settings: Settings) PrintError!void,
};

/// `prin1` defaults: `*print-escape*` T.
pub const PRIN1: Settings = .{ .escape = true, .readably = false };

/// `princ` defaults: `*print-escape*` NIL, `*print-readably*` NIL.
pub const PRINC: Settings = .{ .escape = false, .readably = false };

const PrintCtx = struct {
    writer: *std.Io.Writer,
    allocator: std.mem.Allocator,
    seen: std.AutoHashMapUnmanaged(u64, void),
    settings: Settings,

    fn effectiveEscape(self: *const PrintCtx) bool {
        return self.settings.escape or self.settings.readably;
    }
};

/// `NotReadable` is printing with `*print-readably*` on an object that
/// cannot be read back, which is `unreadable_object`.
pub const PrintError = std.Io.Writer.Error || std.mem.Allocator.Error || error{NotReadable};

fn notReadable(v: Value) PrintError {
    unreadable_object = v;
    return error.NotReadable;
}

/// Write `#<text>`, which no reader reads back.
fn writeUnreadable(ctx: *PrintCtx, v: Value, text: []const u8) PrintError!void {
    if (ctx.settings.readably) return notReadable(v);
    try ctx.writer.writeAll(text);
}

/// Write `v` to `writer` using the supplied settings. The other entry
/// points are thin wrappers around this one.
pub fn write(allocator: std.mem.Allocator, writer: *std.Io.Writer, v: Value, settings: Settings) PrintError!void {
    var ctx: PrintCtx = .{
        .writer = writer,
        .allocator = allocator,
        .seen = .{},
        .settings = settings,
    };
    defer ctx.seen.deinit(allocator);
    try printValue(&ctx, v, 0);
}

/// Readable output: strings quoted, symbols pipe-escaped when
/// they couldn't round-trip otherwise, characters as `#\X`/`#\Name`.
pub fn prin1(allocator: std.mem.Allocator, writer: *std.Io.Writer, v: Value) PrintError!void {
    return write(allocator, writer, v, PRIN1);
}

/// Human output: strings unquoted, symbols as bare names,
/// characters written as the character itself.
pub fn princ(allocator: std.mem.Allocator, writer: *std.Io.Writer, v: Value) PrintError!void {
    return write(allocator, writer, v, PRINC);
}

/// CL `print`: leading newline, then prin1, then trailing space.
pub fn print(allocator: std.mem.Allocator, writer: *std.Io.Writer, v: Value) PrintError!void {
    try writer.writeByte('\n');
    try prin1(allocator, writer, v);
    try writer.writeByte(' ');
}

/// Phase-0 alias kept for callers that pre-date the CL-named entries.
/// Equivalent to `prin1` (readable form).
pub fn printValueDefault(allocator: std.mem.Allocator, writer: *std.Io.Writer, v: Value) PrintError!void {
    return prin1(allocator, writer, v);
}

fn printValue(ctx: *PrintCtx, v: Value, depth: u32) PrintError!void {
    if (depth > MAX_DEPTH) {
        try ctx.writer.writeAll("#<deep>");
        return;
    }
    // `nil` is a symbol, so it is cased and escaped like any other.
    if (v.equalsRaw(value.NIL)) return printSymbol(ctx, v);
    // A shared object announces its label the first time and refers back
    // to it after, which is what lets a cycle terminate on paper.
    if (ctx.settings.circle) |state| {
        if (state.get(v)) |label| {
            const id = state.assign(label);
            if (label.printed) return ctx.writer.print("#{d}#", .{id});
            label.printed = true;
            try ctx.writer.print("#{d}=", .{id});
        }
    }
    if (ctx.settings.hook) |hook| {
        if (!v.equalsRaw(ctx.settings.unhooked) and hook.wants(hook.context, v)) {
            var inner = ctx.settings;
            inner.unhooked = .{ .raw = 0 };
            return hook.print(hook.context, ctx.writer, v, inner);
        }
    }
    switch (v.tag()) {
        .fixnum => try printInteger(ctx, v.toFixnum()),
        .cons => try printCons(ctx, v, depth),
        .symbol => try printSymbol(ctx, v),
        .heap => try printHeap(ctx, v, depth),
        .char => try printChar(ctx, v.toChar()),
        .special => try printSpecial(ctx, v),
        .single_float => try printFloat(ctx, f32, v.toSingleFloat(), 'f'),
        else => try ctx.writer.writeAll("#<?>"),
    }
}

fn printInteger(ctx: *PrintCtx, n: i64) PrintError!void {
    const base = clampBase(ctx.settings.base);
    if (ctx.settings.radix) try writeRadixPrefix(ctx, base);
    try writeIntegerInBase(ctx.writer, n, base);
    if (ctx.settings.radix and base == 10) {
        // CL writes a trailing `.` for base-10 integers when radix is
        // requested (`#10R12` is unusual; `12.` is the conventional form).
        try ctx.writer.writeByte('.');
    }
}

fn clampBase(base: u8) u8 {
    if (base < 2) return 2;
    if (base > 36) return 36;
    return base;
}

fn writeRadixPrefix(ctx: *PrintCtx, base: u8) PrintError!void {
    switch (base) {
        2 => try ctx.writer.writeAll("#b"),
        8 => try ctx.writer.writeAll("#o"),
        16 => try ctx.writer.writeAll("#x"),
        10 => {}, // trailing `.` instead, written after the digits
        else => try ctx.writer.print("#{d}r", .{base}),
    }
}

fn writeIntegerInBase(writer: *std.Io.Writer, n: i64, base: u8) PrintError!void {
    if (n == 0) {
        try writer.writeByte('0');
        return;
    }
    var buf: [65]u8 = undefined;
    var len: usize = 0;
    var negative = false;
    var u: u128 = blk: {
        if (n < 0) {
            negative = true;
            // Use u128 so `i64.min` doesn't overflow on negation.
            break :blk @as(u128, @intCast(-@as(i128, n)));
        }
        break :blk @as(u128, @intCast(n));
    };
    while (u > 0) : (len += 1) {
        const d = @as(u8, @intCast(u % base));
        u /= base;
        buf[len] = digitChar(d);
    }
    if (negative) {
        buf[len] = '-';
        len += 1;
    }
    // Reverse into the writer.
    var i: usize = len;
    while (i > 0) {
        i -= 1;
        try writer.writeByte(buf[i]);
    }
}

fn digitChar(d: u8) u8 {
    return if (d < 10) '0' + d else 'A' + (d - 10);
}

fn printSymbol(ctx: *PrintCtx, v: Value) PrintError!void {
    const name = symbol.name(v);
    if (!ctx.effectiveEscape()) return writeCased(ctx, name);
    try printSymbolPrefix(ctx, v, name);
    try printNamePart(ctx, name);
}

/// Emit whatever package qualification `v` needs to read back as itself
/// from `ctx.settings.current_package`.
fn printSymbolPrefix(ctx: *PrintCtx, v: Value, name: []const u8) PrintError!void {
    const home = symbol.homePackage(v) orelse {
        if (ctx.settings.gensym or ctx.settings.readably) try ctx.writer.writeAll("#:");
        return;
    };
    if (std.mem.eql(u8, home.name, symbol.KEYWORD_PACKAGE_NAME)) {
        try ctx.writer.writeByte(':');
        return;
    }
    const current = ctx.settings.current_package orelse return;
    if (current == home) return;
    if (current.findSymbol(name)) |found| {
        if (found.sym.equalsRaw(v)) return;
    }
    try printNamePart(ctx, home.name);
    try ctx.writer.writeAll(if (home.external.contains(name)) ":" else "::");
}

/// A name as it reads back: within `|...|` when the reader would not
/// read it as written, and cased as `*print-case*` and the readtable say.
fn printNamePart(ctx: *PrintCtx, part: []const u8) PrintError!void {
    if (!needsSymbolEscape(ctx, part)) return writeCased(ctx, part);
    try ctx.writer.writeByte('|');
    for (part) |c| {
        if (c == '|' or c == '\\') try ctx.writer.writeByte('\\');
        try ctx.writer.writeByte(c);
    }
    try ctx.writer.writeByte('|');
}

/// The characters of a name, decoded from its UTF-8.
fn codesOf(part: []const u8) std.unicode.Utf8Iterator {
    return (std.unicode.Utf8View.init(part) catch std.unicode.Utf8View.initUnchecked(part)).iterator();
}

/// A name written the way CLHS 22.1.3.3.2 says: `*print-case*` applies to
/// the characters the readtable folds to, under `:upcase` and
/// `:downcase`; `:preserve` writes the name as it is, and `:invert`
/// inverts a name whose letters are all one case.
fn writeCased(ctx: *PrintCtx, part: []const u8) PrintError!void {
    var upper = false;
    var lower = false;
    var scan = codesOf(part);
    while (scan.nextCodepoint()) |c| {
        if (character.isUpper(c)) upper = true;
        if (character.isLower(c)) lower = true;
    }
    var it = codesOf(part);
    var starting = true;
    while (it.nextCodepoint()) |c| {
        const alphanumeric = character.isAlphanumeric(c);
        const out: u21 = switch (ctx.settings.read_case) {
            .preserve => c,
            .invert => if (upper and lower) c else if (character.isUpper(c)) character.downcase(c) else character.upcase(c),
            .upcase => if (!character.isUpper(c)) c else switch (ctx.settings.case) {
                .upcase => c,
                .downcase => character.downcase(c),
                .capitalize => if (starting) c else character.downcase(c),
            },
            .downcase => if (!character.isLower(c)) c else switch (ctx.settings.case) {
                .downcase => c,
                .upcase => character.upcase(c),
                .capitalize => if (starting) character.upcase(c) else c,
            },
        };
        try writeRawChar(ctx.writer, out);
        starting = !alphanumeric;
    }
}

/// True if `name` needs `|...|` to read back as itself: an empty name,
/// one that would read as a number or a dot token, one holding a
/// character that is not a plain constituent, and one holding a letter
/// the readtable would fold to the other case.
fn needsSymbolEscape(ctx: *const PrintCtx, name: []const u8) bool {
    if (name.len == 0) return true;
    if (looksLikeNumber(name, ctx.settings.base)) return true;
    if (std.mem.indexOfNone(u8, name, ".") == null) return true;
    var it = codesOf(name);
    while (it.nextCodepoint()) |c| {
        if (c < 0x80 and !isSafeSymbolChar(@intCast(c))) return true;
        if (c >= 0x80 and !character.isGraphic(c)) return true;
        switch (ctx.settings.read_case) {
            .upcase => if (character.isLower(c)) return true,
            .downcase => if (character.isUpper(c)) return true,
            .preserve, .invert => {},
        }
    }
    return false;
}

/// Whether a token spelled `name` would read as a number, in decimal or
/// in `base`, which is a potential number of CLHS 2.3.1.1 that the
/// reader takes as one.
fn looksLikeNumber(name: []const u8, base: u8) bool {
    // A potential number never ends in a sign (CLHS 2.3.1.1), which is what
    // keeps `1+` and `1-` printing without escapes.
    if (name.len != 0 and (name[name.len - 1] == '+' or name[name.len - 1] == '-')) return false;
    var i: usize = 0;
    if (i < name.len and (name[i] == '+' or name[i] == '-')) i += 1;
    if (i >= name.len) return false;
    if (allDigits(name[i..], base)) return true;
    if (name[i] == '.') {
        // `.` alone, or `.foo` — not a number unless followed by a digit.
        if (i + 1 < name.len and std.ascii.isDigit(name[i + 1])) return true;
        return false;
    }
    return std.ascii.isDigit(name[i]);
}

fn allDigits(text: []const u8, base: u8) bool {
    if (text.len == 0) return false;
    for (text) |c| {
        const d: u8 = switch (c) {
            '0'...'9' => c - '0',
            'a'...'z' => c - 'a' + 10,
            'A'...'Z' => c - 'A' + 10,
            else => return false,
        };
        if (d >= base) return false;
    }
    return true;
}

fn isSafeSymbolChar(c: u8) bool {
    return switch (c) {
        'A'...'Z', 'a'...'z', '0'...'9' => true,
        '!', '$', '%', '&', '*', '+', '-', '.', '/', '<', '=', '>', '?', '@', '^', '_', '~', '[', ']', '{', '}' => true,
        else => false,
    };
}

fn printHeap(ctx: *PrintCtx, v: Value, depth: u32) PrintError!void {
    switch (heap.heapType(v)) {
        .string => try printString(ctx, heap.asString(v).constSlice()),
        .double_float => try printFloat(ctx, f64, heap.asDoubleFloat(v).value, 'd'),
        .ratio => try printRatio(ctx, v),
        .vector => try printArray(ctx, v, depth),
        .bignum => try printBignum(ctx, v),
        .complex => {
            const z = heap.asComplex(v);
            try ctx.writer.writeAll("#C(");
            try printValue(ctx, z.realpart, depth + 1);
            try ctx.writer.writeByte(' ');
            try printValue(ctx, z.imagpart, depth + 1);
            try ctx.writer.writeByte(')');
        },
        .random_state => {
            if (!ctx.settings.readably) return ctx.writer.writeAll("#<random-state>");
            // Read back by evaluating, with decimal words whatever the
            // read base is.
            const words = heap.asRandomState(v).state;
            try ctx.writer.print("#.(EXT:%RANDOM-STATE-FROM-WORDS {d}. {d}. {d}. {d}.)", .{ words[0], words[1], words[2], words[3] });
        },
        .readtable => try writeUnreadable(ctx, v, "#<readtable>"),
        .stream => try writeUnreadable(ctx, v, "#<stream>"),
        .structure => try printStructure(ctx, v, depth),
        .pathname => {
            if (ctx.settings.readably and !namestringReadsBack(heap.asPathname(v))) return notReadable(v);
            if (ctx.effectiveEscape()) try ctx.writer.writeAll("#P");
            const text = pathname.namestringOf(ctx.allocator, v) catch return error.WriteFailed;
            defer ctx.allocator.free(text);
            try printQuotedUtf8(ctx, text);
        },
        .package => {
            if (ctx.settings.readably) return notReadable(v);
            try ctx.writer.print("#<PACKAGE \"{s}\">", .{package.asPackage(v).name});
        },
        .function, .closure => {
            if (ctx.settings.readably) return notReadable(v);
            try printFunction(ctx, v);
        },
        else => {
            if (ctx.settings.readably) return notReadable(v);
            try ctx.writer.print("#<heap-object {x}>", .{v.toHeapAddr()});
        },
    }
}

/// Whether a pathname's namestring parses back into the same pathname.
/// A type with no name, or a name holding a dot with no type, does not:
/// `.txt` parses as a name.
fn namestringReadsBack(p: *const heap.HeapPathname) bool {
    // A logical namestring reads back as one only where its host is
    // defined, which the printer cannot know.
    if (p.is_logical) return false;
    // A parsed namestring has no host, device or version.
    for ([_]Value{ p.host, p.device, p.version }) |component| {
        if (!component.equalsRaw(value.NIL)) return false;
    }
    const has_type = !p.type_.equalsRaw(value.NIL);
    if (p.name.equalsRaw(value.NIL)) return !has_type;
    if (!heap.isString(p.name)) return true;
    const name = heap.asString(p.name).constSlice();
    if (name.len == 0) return !has_type;
    if (!has_type) return std.mem.indexOfScalar(u32, name, '.') == null;
    return true;
}

fn printFunction(ctx: *PrintCtx, v: Value) PrintError!void {
    const f = function.asFunction(v);
    if (f.kind == .funcallable) return printInstance(ctx, f.payload.funcallable.class);
    try ctx.writer.writeAll("#<");
    try writeCased(ctx, "FUNCTION");
    try ctx.writer.writeByte(' ');
    if (f.name) |name| {
        try writeCased(ctx, name);
    } else {
        try ctx.writer.writeByte('(');
        try writeCased(ctx, "LAMBDA");
        try ctx.writer.writeByte(')');
    }
    try ctx.writer.writeByte('>');
}

/// An instance printed with no hook to ask: its class's name, which is
/// the first slot every class keeps.
fn printInstance(ctx: *PrintCtx, class: Value) PrintError!void {
    try ctx.writer.writeAll("#<");
    if (heap.isStructure(class)) {
        const slots = heap.asStructure(class).constSlice()[0];
        if (heap.isArray(slots) and heap.asArray(slots).storage_len > 0) {
            const name = heap.arrayElements(slots)[0];
            if (name.isSymbol()) try writeCased(ctx, symbol.name(name));
        }
    }
    try ctx.writer.writeByte('>');
}

/// Slot names live on the structure name's plist under `%STRUCTURE-SLOTS`,
/// written there by `defstruct`. Matching the indicator by name keeps the
/// printer free of an interner reference.
const STRUCTURE_SLOTS = "%STRUCTURE-SLOTS";

fn structureSlotNames(name: Value) Value {
    var plist = symbol.symbol(name).plist;
    while (plist.isCons()) {
        const rest = heap.cdr(plist);
        if (!rest.isCons()) return value.NIL;
        const key = heap.car(plist);
        if (key.isSymbol() and std.mem.eql(u8, symbol.name(key), STRUCTURE_SLOTS)) {
            return heap.car(rest);
        }
        plist = heap.cdr(rest);
    }
    return value.NIL;
}

fn printStructure(ctx: *PrintCtx, v: Value, depth: u32) PrintError!void {
    if (tooDeep(ctx, depth)) return ctx.writer.writeByte('#');
    const obj = heap.asStructure(v);
    if (!obj.name.isSymbol()) return printInstance(ctx, obj.name);
    if (std.mem.eql(u8, symbol.name(obj.name), "RESTART") and obj.constSlice().len > 0) {
        try ctx.writer.writeAll("#<");
        try writeCased(ctx, "RESTART");
        try ctx.writer.writeByte(' ');
        try printValue(ctx, obj.constSlice()[0], depth + 1);
        return ctx.writer.writeByte('>');
    }
    try ctx.writer.writeAll("#S(");
    try printValue(ctx, obj.name, depth + 1);
    var names = structureSlotNames(obj.name);
    for (obj.constSlice(), 0..) |slot, index| {
        try ctx.writer.writeByte(' ');
        if (tooLong(ctx, index)) {
            try ctx.writer.writeAll("...");
            break;
        }
        if (names.isCons()) {
            const slot_name = heap.car(names);
            names = heap.cdr(names);
            if (slot_name.isSymbol()) {
                try ctx.writer.writeByte(':');
                try writeCased(ctx, symbol.name(slot_name));
                try ctx.writer.writeByte(' ');
            }
        }
        try printValue(ctx, slot, depth + 1);
    }
    try ctx.writer.writeByte(')');
}

/// String elements are characters, one per byte, so each is encoded back to
/// UTF-8 on the way out.
/// Text that is already UTF-8, printed with the quoting a string gets.
fn printQuotedUtf8(ctx: *PrintCtx, text: []const u8) PrintError!void {
    const escape = ctx.effectiveEscape();
    if (escape) try ctx.writer.writeByte('"');
    for (text) |b| {
        if (escape and (b == '"' or b == '\\')) try ctx.writer.writeByte('\\');
        try ctx.writer.writeByte(b);
    }
    if (escape) try ctx.writer.writeByte('"');
}

fn printString(ctx: *PrintCtx, s: []const u32) PrintError!void {
    const escape = ctx.effectiveEscape();
    if (escape) try ctx.writer.writeByte('"');
    for (s) |c| {
        if (escape and (c == '"' or c == '\\')) try ctx.writer.writeByte('\\');
        try writeRawChar(ctx.writer, @intCast(c));
    }
    if (escape) try ctx.writer.writeByte('"');
}

fn printBignum(ctx: *PrintCtx, v: Value) PrintError!void {
    const base = clampBase(ctx.settings.base);
    if (ctx.settings.radix) try writeRadixPrefix(ctx, base);
    try writeIntegerValue(ctx, v, base);
}

fn printRatio(ctx: *PrintCtx, v: Value) PrintError!void {
    const base = clampBase(ctx.settings.base);
    if (ctx.settings.radix) try writeRadixPrefix(ctx, base);
    const r = heap.asRatio(v);
    try writeIntegerValue(ctx, r.numerator, base);
    try ctx.writer.writeByte('/');
    try writeIntegerValue(ctx, r.denominator, base);
}

/// An integer component of a larger form, whichever representation it has.
fn writeIntegerValue(ctx: *PrintCtx, v: Value, base: u8) PrintError!void {
    if (v.isFixnum()) return writeIntegerInBase(ctx.writer, v.toFixnum(), base);
    const n = heap.asBignum(v).toConst();
    if (std.math.isPowerOfTwo(base)) return writePowerOfTwoDigits(ctx.writer, n, base);
    const text = n.toStringAlloc(ctx.allocator, base, .upper) catch
        return error.OutOfMemory;
    defer ctx.allocator.free(text);
    try ctx.writer.writeAll(text);
}

/// A bignum in a base whose digits are a fixed number of bits. The digits
/// are read straight out of the limbs, and one can straddle two limbs:
/// std's conversion reads each limb on its own, which gets base 8 wrong.
fn writePowerOfTwoDigits(writer: *std.Io.Writer, n: std.math.big.int.Const, base: u8) PrintError!void {
    const Limb = std.math.big.Limb;
    const limb_bits = @bitSizeOf(Limb);
    const width: usize = std.math.log2_int(u8, base);
    const bits = n.bitCountAbs();
    const digit_count = @max((bits + width - 1) / width, 1);
    if (!n.positive and !n.eqlZero()) try writer.writeByte('-');
    var index = digit_count;
    while (index > 0) {
        index -= 1;
        const bit = index * width;
        const limb_at = bit / limb_bits;
        const offset: std.math.Log2Int(Limb) = @intCast(bit % limb_bits);
        var digit: Limb = if (limb_at < n.limbs.len) n.limbs[limb_at] >> offset else 0;
        if (offset + width > limb_bits and limb_at + 1 < n.limbs.len) {
            const spill: std.math.Log2Int(Limb) = @intCast(limb_bits - @as(usize, offset));
            digit |= n.limbs[limb_at + 1] << spill;
        }
        try writer.writeByte(std.fmt.digitToChar(@intCast(digit & (base - 1)), .upper));
    }
}

/// Whether an object this deep stands in as `#` rather than printing
/// its parts, which is what `*print-level*` asks for. Only an object
/// with parts is abbreviated; a number or a symbol prints whatever the
/// level.
fn tooDeep(ctx: *const PrintCtx, depth: u32) bool {
    const level = ctx.settings.level orelse return false;
    return depth >= level;
}

/// Whether the element at `index` is past what `*print-length*` asks
/// for, so what is left stands in as `...`.
fn tooLong(ctx: *const PrintCtx, index: usize) bool {
    const length = ctx.settings.length orelse return false;
    return index >= length;
}

fn printCons(ctx: *PrintCtx, v: Value, depth: u32) PrintError!void {
    if (tooDeep(ctx, depth)) return ctx.writer.writeByte('#');
    // With labels in play the cycle guard is unnecessary, and it would
    // stop the tail of a circular list from printing as a back-reference.
    if (ctx.settings.circle != null) return printConsLabelled(ctx, v, depth);
    if (ctx.seen.contains(v.toConsAddr())) {
        try ctx.writer.writeAll("#<cycle>");
        return;
    }

    // `seen` holds the conses enclosing the one being printed, so a revisit
    // means a cycle. Structure merely shared between branches is not one, so
    // this spine leaves `seen` as it found it.
    var spine: std.ArrayList(u64) = .empty;
    defer {
        for (spine.items) |addr| _ = ctx.seen.remove(addr);
        spine.deinit(ctx.allocator);
    }

    try ctx.writer.writeByte('(');
    var cur = v;
    var first = true;
    var printed: usize = 0;
    while (cur.isCons()) {
        const cur_addr = cur.toConsAddr();
        if (!first and ctx.seen.contains(cur_addr)) {
            try ctx.writer.writeAll(" . #<cycle>");
            break;
        }
        try ctx.seen.put(ctx.allocator, cur_addr, {});
        try spine.append(ctx.allocator, cur_addr);

        if (!first) try ctx.writer.writeByte(' ');
        if (tooLong(ctx, printed)) {
            try ctx.writer.writeAll("...");
            break;
        }
        try printValue(ctx, heap.car(cur), depth + 1);
        printed += 1;
        first = false;

        const tail = heap.cdr(cur);
        if (tail.equalsRaw(value.NIL)) break;
        if (!tail.isCons()) {
            try ctx.writer.writeAll(" . ");
            try printValue(ctx, tail, depth + 1);
            break;
        }
        cur = tail;
    }
    try ctx.writer.writeByte(')');
}

/// A vector prints as `#(...)`; a higher-rank array as `#nA` followed by
/// its elements nested one list per dimension. With `*print-array*` off
/// an array other than a string prints as `#<...>`. A string or bit
/// vector is never abbreviated by `*print-level*`.
fn printArray(ctx: *PrintCtx, v: Value, depth: u32) PrintError!void {
    const a = heap.asArray(v);
    if (!ctx.settings.array and !ctx.settings.readably) return printArrayUnreadably(ctx, a);
    if (ctx.settings.readably and !readsBack(a)) return notReadable(v);
    const elements = heap.arrayActive(v);
    if (a.rank == 1 and a.element_type == .bit) {
        try ctx.writer.writeAll("#*");
        for (elements) |elem| {
            try ctx.writer.writeByte(if (elem.isFixnum() and elem.toFixnum() == 1) '1' else '0');
        }
        return;
    }
    if (tooDeep(ctx, depth)) return ctx.writer.writeByte('#');
    if (a.rank == 1) {
        try ctx.writer.writeAll("#(");
        for (elements, 0..) |elem, i| {
            if (i != 0) try ctx.writer.writeByte(' ');
            if (tooLong(ctx, i)) {
                try ctx.writer.writeAll("...");
                break;
            }
            try printValue(ctx, elem, depth + 1);
        }
        try ctx.writer.writeByte(')');
        return;
    }
    try ctx.writer.print("#{d}A", .{a.rank});
    if (a.rank == 0) return printValue(ctx, elements[0], depth + 1);
    try printArrayAxis(ctx, a.dimensions(), heap.arrayElements(v), 0, depth);
}

/// Whether an array printed as `#(...)` or `#nA` reads back as one like
/// it: one whose elements can be of any type, with a shape the contents
/// spell. A dimension of zero ahead of a nonzero one leaves the later
/// dimensions nothing to be read from.
fn readsBack(a: *const heap.HeapArray) bool {
    if (a.rank == 1 and a.element_type == .bit) return true;
    if (a.element_type != .t) return false;
    const dims = a.dimensions();
    for (dims, 0..) |d, i| {
        if (d != 0) continue;
        for (dims[i..]) |later| if (later != 0) return false;
    }
    return true;
}

fn printArrayUnreadably(ctx: *PrintCtx, a: *const heap.HeapArray) PrintError!void {
    try ctx.writer.writeAll("#<");
    try writeCased(ctx, if (a.rank == 1) (if (a.element_type == .bit) "BIT-VECTOR" else "VECTOR") else "ARRAY");
    for (a.dimensions()) |d| try ctx.writer.print(" {d}", .{d});
    try ctx.writer.writeByte('>');
}

/// One axis of a higher-rank array, starting at element `offset`: a list
/// of the slices below it, or the elements themselves at the innermost
/// axis. Each list is a level, and holds as many elements as
/// `*print-length*` allows.
fn printArrayAxis(
    ctx: *PrintCtx,
    dims: []const u64,
    elements: []const Value,
    offset: usize,
    depth: u32,
) PrintError!void {
    var stride: usize = 1;
    for (dims[1..]) |d| stride *= @intCast(d);
    try ctx.writer.writeByte('(');
    var i: usize = 0;
    while (i < dims[0]) : (i += 1) {
        if (i != 0) try ctx.writer.writeByte(' ');
        if (tooLong(ctx, i)) {
            try ctx.writer.writeAll("...");
            break;
        }
        if (dims.len == 1) {
            try printValue(ctx, elements[offset + i], depth + 1);
        } else if (tooDeep(ctx, depth + 1)) {
            try ctx.writer.writeByte('#');
        } else {
            try printArrayAxis(ctx, dims[1..], elements, offset + i * stride, depth + 1);
        }
    }
    try ctx.writer.writeByte(')');
}

/// Fixed-point form covers the magnitudes CLHS 22.1.3.1.3 names, and
/// exponential form covers the rest.
fn usesFixedForm(magnitude: f64) bool {
    return magnitude == 0 or (magnitude >= 1e-3 and magnitude < 1e7);
}

/// Print a float so it reads back as the same bits: shortest digits from
/// the Ryu renderer, always a decimal point, and the exponent marker the
/// type calls for.
fn printFloat(ctx: *PrintCtx, comptime T: type, x: T, marker: u8) PrintError!void {
    if (std.math.isNan(x)) return ctx.writer.writeAll("#<not-a-number>");
    if (std.math.isInf(x)) {
        return ctx.writer.writeAll(if (x < 0) "#<negative-infinity>" else "#<infinity>");
    }

    var buf: [std.fmt.float.bufferSize(.decimal, f64)]u8 = undefined;
    const magnitude = @abs(@as(f64, x));
    if (usesFixedForm(magnitude)) {
        const digits = std.fmt.float.render(&buf, x, .{ .mode = .decimal }) catch
            return error.WriteFailed;
        try ctx.writer.writeAll(digits);
        if (std.mem.indexOfScalar(u8, digits, '.') == null) try ctx.writer.writeAll(".0");
        // A fixed-form float of a non-default type still needs its marker.
        if (marker != ctx.settings.default_float) try ctx.writer.print("{c}0", .{marker});
        return;
    }

    const digits = std.fmt.float.render(&buf, x, .{ .mode = .scientific }) catch
        return error.WriteFailed;
    const split = std.mem.indexOfScalar(u8, digits, 'e') orelse digits.len;
    const mantissa = digits[0..split];
    try ctx.writer.writeAll(mantissa);
    if (std.mem.indexOfScalar(u8, mantissa, '.') == null) try ctx.writer.writeAll(".0");
    // A float of the default type spells its exponent with `e`.
    try ctx.writer.writeByte(if (marker == ctx.settings.default_float) 'e' else marker);
    try ctx.writer.writeAll(if (split < digits.len) digits[split + 1 ..] else "0");
}

/// The list form, where every tail is a candidate for a back-reference,
/// so a labeled tail becomes a dotted `. #n#`.
fn printConsLabelled(ctx: *PrintCtx, v: Value, depth: u32) PrintError!void {
    try ctx.writer.writeByte('(');
    try printValue(ctx, heap.car(v), depth + 1);
    var tail = heap.cdr(v);
    while (true) {
        if (tail.equalsRaw(value.NIL)) break;
        const labeled = if (ctx.settings.circle) |state| state.get(tail) != null else false;
        if (!tail.isCons() or labeled) {
            try ctx.writer.writeAll(" . ");
            try printValue(ctx, tail, depth + 1);
            break;
        }
        try ctx.writer.writeByte(' ');
        try printValue(ctx, heap.car(tail), depth + 1);
        tail = heap.cdr(tail);
    }
    try ctx.writer.writeByte(')');
}

/// `#\` and the character when it is graphic, which a space is, and
/// `#\` and its name otherwise.
fn printChar(ctx: *PrintCtx, c: u21) PrintError!void {
    if (!ctx.effectiveEscape()) {
        try writeRawChar(ctx.writer, c);
        return;
    }
    try ctx.writer.writeAll("#\\");
    if (c == ' ' or character.isGraphic(c)) return writeRawChar(ctx.writer, c);
    var buf: [character.NAME_BUFFER]u8 = undefined;
    if (character.nameForCodeInto(c, &buf)) |name| return ctx.writer.writeAll(name);
    try writeRawChar(ctx.writer, c);
}

/// Encode one character to UTF-8. Used for string elements and for the
/// literal text of a format control string, both of which hold characters.
pub fn writeRawChar(writer: *std.Io.Writer, c: u21) std.Io.Writer.Error!void {
    if (c < 0x80) {
        try writer.writeByte(@intCast(c));
        return;
    }
    var buf: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(c, &buf) catch {
        try writer.print("U+{X}", .{c});
        return;
    };
    try writer.writeAll(buf[0..n]);
}

fn printSpecial(ctx: *PrintCtx, v: Value) PrintError!void {
    switch (v.toSpecialIndex()) {
        0 => try ctx.writer.writeAll("#<unbound>"),
        1 => try ctx.writer.writeAll("#<eof>"),
        else => |idx| try ctx.writer.print("#<special:{d}>", .{idx}),
    }
}

/// Convenience: prints to a buffer using prin1 settings (Phase-0 default).
pub fn printToOwnedSlice(allocator: std.mem.Allocator, v: Value) ![]u8 {
    return writeToOwnedSlice(allocator, v, PRIN1);
}

/// Convenience: prints to a buffer using princ settings (no escapes).
pub fn princToOwnedSlice(allocator: std.mem.Allocator, v: Value) ![]u8 {
    return writeToOwnedSlice(allocator, v, PRINC);
}

/// Convenience: prints to a buffer using arbitrary settings.
pub fn writeToOwnedSlice(allocator: std.mem.Allocator, v: Value, settings: Settings) ![]u8 {
    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();
    try write(allocator, &aw.writer, v, settings);
    return aw.toOwnedSlice();
}
