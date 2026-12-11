//! Streams: opening and closing files, string streams, and the character
//! and byte operations over both.
//!
//! A file stream reads its contents in whole when it opens and writes its
//! buffer back when it closes, so there is no live cursor into the
//! operating system to keep in step.

const std = @import("std");
const arrays = @import("arrays.zig");
const value = @import("../runtime/value.zig");
const heap = @import("../runtime/heap.zig");
const character = @import("../runtime/character.zig");
const symbol_mod = @import("../runtime/symbol.zig");
const printer = @import("../runtime/printer.zig");
const eval_mod = @import("../eval/eval.zig");
const function = @import("../eval/function.zig");
const pathnames = @import("pathnames.zig");
const fs = @import("fs.zig");
const bignum = @import("../runtime/bignum.zig");
const readtables = @import("readtables.zig");
const readtable = @import("../reader/readtable.zig");

const Value = value.Value;
const Evaluator = eval_mod.Evaluator;
const Error = function.NativeError;
const Stream = heap.HeapStream;

fn evaluator(p: *anyopaque) *Evaluator {
    return Evaluator.fromOpaque(p);
}

pub fn registerStreams(ev: *Evaluator) !void {
    if (fs.available) {
        _ = try ev.defineNative("%OPEN", &openFn);
        _ = try ev.defineNative("FILE-LENGTH", &fileLengthFn);
    }
    _ = try ev.defineNative("CLOSE", &closeFn);
    _ = try ev.defineNative("STREAMP", &streampFn);
    _ = try ev.defineNative("INPUT-STREAM-P", directionFn(.input));
    _ = try ev.defineNative("OUTPUT-STREAM-P", directionFn(.output));
    _ = try ev.defineNative("OPEN-STREAM-P", &openStreamPFn);
    _ = try ev.defineNative("STREAM-ELEMENT-TYPE", &streamElementTypeFn);
    _ = try ev.defineNative("READ-CHAR", &readCharFn);
    _ = try ev.defineNative("PEEK-CHAR", &peekCharFn);
    _ = try ev.defineNative("UNREAD-CHAR", &unreadCharFn);
    _ = try ev.defineNative("WRITE-CHAR", &writeCharFn);
    // `read-line` reports whether the line ran to the end of the input.
    function.asFunction(try ev.defineNative("READ-LINE", &readLineFn)).preserves_values = true;
    _ = try ev.defineNative("WRITE-STRING", writeStringFn(false));
    _ = try ev.defineNative("WRITE-LINE", writeStringFn(true));
    _ = try ev.defineNative("READ-BYTE", &readByteFn);
    _ = try ev.defineNative("WRITE-BYTE", &writeByteFn);
    _ = try ev.defineNative("MAKE-STRING-INPUT-STREAM", &makeStringInputStreamFn);
    _ = try ev.defineNative("%STRING-INPUT-CONSUMED", &stringInputConsumedFn);
    _ = try ev.defineNative("MAKE-TWO-WAY-STREAM", &makeTwoWayStreamFn);
    _ = try ev.defineNative("TWO-WAY-STREAM-INPUT-STREAM", twoWaySideFn(.input));
    _ = try ev.defineNative("TWO-WAY-STREAM-OUTPUT-STREAM", twoWaySideFn(.output));
    _ = try ev.defineNative("MAKE-BROADCAST-STREAM", &makeBroadcastStreamFn);
    _ = try ev.defineNative("MAKE-SYNONYM-STREAM", &makeSynonymStreamFn);
    _ = try ev.defineNative("SYNONYM-STREAM-SYMBOL", componentFn(.synonym, .target, "SYNONYM-STREAM"));
    _ = try ev.defineNative("MAKE-CONCATENATED-STREAM", &makeConcatenatedStreamFn);
    _ = try ev.defineNative("CONCATENATED-STREAM-STREAMS", componentFn(.concatenated, .target, "CONCATENATED-STREAM"));
    _ = try ev.defineNative("MAKE-ECHO-STREAM", &makeEchoStreamFn);
    _ = try ev.defineNative("ECHO-STREAM-INPUT-STREAM", componentFn(.echo, .source, "ECHO-STREAM"));
    _ = try ev.defineNative("ECHO-STREAM-OUTPUT-STREAM", componentFn(.echo, .target, "ECHO-STREAM"));
    _ = try ev.defineNative("STREAM-EXTERNAL-FORMAT", &streamExternalFormatFn);
    _ = try ev.defineNative("INTERACTIVE-STREAM-P", &interactiveStreamPFn);
    _ = try ev.defineNative("CLEAR-INPUT", &clearInputFn);
    _ = try ev.defineNative("READ-CHAR-NO-HANG", &readCharFn);
    _ = try ev.defineNative("FILE-STRING-LENGTH", &fileStringLengthFn);
    _ = try ev.defineNative("BROADCAST-STREAM-STREAMS", &broadcastStreamStreamsFn);
    _ = try ev.defineNative("MAKE-STRING-OUTPUT-STREAM", &makeStringOutputStreamFn);
    _ = try ev.defineNative("GET-OUTPUT-STREAM-STRING", &getOutputStreamStringFn);
    _ = try ev.defineNative("%MAKE-FILL-POINTER-OUTPUT-STREAM", &makeFillPointerOutputStreamFn);
    _ = try ev.defineNative("FORCE-OUTPUT", &flushStreamFn);
    _ = try ev.defineNative("FINISH-OUTPUT", &flushStreamFn);
    _ = try ev.defineNative("CLEAR-OUTPUT", &noOpStreamFn);
    _ = try ev.defineNative("FILE-POSITION", &filePositionFn);
    _ = try ev.defineNative("LISTEN", &listenFn);

    for ([_][]const u8{
        "INPUT",     "OUTPUT",  "IO",                "PROBE",       "SUPERSEDE", "APPEND",
        "OVERWRITE", "RENAME",  "RENAME-AND-DELETE", "NEW-VERSION", "CREATE",    "UTF-8",
        "LATIN-1",   "DEFAULT", "EOF",
    }) |n| {
        _ = try ev.interner.internKeyword(n);
    }
    try bindStandardStreams(ev);
}

fn boolv(b: bool) Value {
    return if (b) value.T else value.NIL;
}

fn keywordIs(ev: *Evaluator, v: Value, name: []const u8) Error!bool {
    return v.equalsRaw(try ev.interner.internKeyword(name));
}

/// The value of each keyword argument in `names`, the leftmost of each
/// counting. An odd count, or another keyword without a true
/// `:allow-other-keys`, is a program error.
fn keywordArgs(comptime names: []const []const u8, ev: *Evaluator, args: []const Value) Error![names.len]?Value {
    if (args.len % 2 != 0) return Error.ProgramError;
    var found: [names.len]?Value = @splat(null);
    var allow_other: ?bool = null;
    var unknown = false;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        if (try keywordIs(ev, args[i], "ALLOW-OTHER-KEYS")) {
            if (allow_other == null) allow_other = !args[i + 1].equalsRaw(value.NIL);
            continue;
        }
        for (names, 0..) |name, n| {
            if (try keywordIs(ev, args[i], name)) {
                if (found[n] == null) found[n] = args[i + 1];
                break;
            }
        } else unknown = true;
    }
    if (unknown and allow_other != true) return Error.ProgramError;
    return found;
}

const Bounds = struct { start: usize, end: usize };

/// A `start` and `end` within a sequence of `length` elements. A missing
/// or NIL end is the length.
fn boundsOf(ev: *Evaluator, start: ?Value, end: ?Value, length: usize) Error!Bounds {
    const from: usize = if (start) |given| blk: {
        if (!given.isFixnum() or given.toFixnum() < 0 or given.toFixnum() > length) {
            return ev.typeMismatch(given, "UNSIGNED-BYTE");
        }
        break :blk @intCast(given.toFixnum());
    } else 0;
    const to: usize = if (end != null and !end.?.equalsRaw(value.NIL)) blk: {
        const given = end.?;
        if (!given.isFixnum() or given.toFixnum() < from or given.toFixnum() > length) {
            return ev.typeMismatch(given, "UNSIGNED-BYTE");
        }
        break :blk @intCast(given.toFixnum());
    } else length;
    return .{ .start = from, .end = to };
}

// --- the standard stream variables ---

/// `*terminal-io*` is the console, which reads standard input and writes
/// standard output, and `*error-output*` writes standard error. The other
/// standard streams are synonym streams for `*terminal-io*`.
fn bindStandardStreams(ev: *Evaluator) !void {
    var held = ev.heap.protect();
    defer held.close();
    const terminal = try ev.interner.intern("*TERMINAL-IO*");
    try held.push(try ev.heap.allocStream(consoleStream()));
    defineStandardStream(terminal, held.items()[0]);
    try held.push(try ev.heap.allocStream(emptyStream(.console, .output)));
    defineStandardStream(try ev.interner.intern("*ERROR-OUTPUT*"), held.items()[1]);
    for ([_][]const u8{
        "*STANDARD-INPUT*", "*STANDARD-OUTPUT*", "*TRACE-OUTPUT*", "*QUERY-IO*", "*DEBUG-IO*",
    }) |n| {
        var synonym = emptyStream(.synonym, .io);
        synonym.target = terminal;
        defineStandardStream(try ev.interner.intern(n), try ev.heap.allocStream(synonym));
    }
}

fn defineStandardStream(name: Value, stream: Value) void {
    const sym = symbol_mod.symbol(name);
    sym.value_cell = stream;
    sym.special = true;
}

/// The writer a console stream writes to: standard error for the one
/// `*error-output*` holds, where the host gave one.
pub fn consoleWriter(ev: *Evaluator, s: *Stream) Error!*std.Io.Writer {
    if (s.direction == .output) {
        if (ev.warn_out) |errors| return errors;
    }
    return ev.out orelse Error.NoOutputStream;
}

fn consoleStream() Stream {
    return emptyStream(.console, .io);
}

pub fn emptyStream(kind: heap.StreamKind, direction: heap.StreamDirection) Stream {
    return .{
        .header = undefined,
        .kind = kind,
        .direction = direction,
        .element = .character,
        .byte_bits = 8,
        .external_format = .utf8,
        .is_open = true,
        .path = value.NIL,
        .input = &.{},
        .position = 0,
        .output = .empty,
        .write_position = 0,
        .pending = null,
        .delete_on_close = value.NIL,
        .tokens = .empty,
        .target = value.NIL,
        .source = value.NIL,
        .block_depth = 0,
        .circle = null,
    };
}

// --- stream designators ---

/// A stream argument: an actual stream, `t` for the console, or `nil` for
/// standard input or output depending on which side is wanted.
pub const Side = enum { input, output };

pub fn streamOf(ev: *Evaluator, given: ?Value, side: Side) Error!*Stream {
    return sideOf(try designated(ev, given, side), side);
}

/// The stream that does the reading or writing for `s`: a two-way stream
/// reads from its input stream and writes to its output stream.
fn sideOf(s: *Stream, side: Side) *Stream {
    var at = s;
    while (true) {
        switch (at.kind) {
            .two_way, .echo => at = heap.asStream(if (side == .input) at.source else at.target),
            // A synonym stream is whatever its symbol holds now.
            .synonym => {
                const held = symbol_mod.symbol(at.target).value_cell;
                if (!heap.isStream(held)) return at;
                at = heap.asStream(held);
            },
            // A concatenated stream reads from the first of its streams
            // with something left, dropping those that have run out.
            .concatenated => {
                while (at.target.isCons()) {
                    const first = sideOf(heap.asStream(heap.car(at.target)), .input);
                    if (first.pending != null or first.position < first.input.len) return first;
                    at.target = heap.cdr(at.target);
                }
                return at;
            },
            else => return at,
        }
    }
}

fn designatorMismatch(ev: *Evaluator, v: Value) Error {
    ev.error_datum = v;
    ev.error_expected = try ev.heap.list(&.{
        try ev.interner.intern("OR"),
        try ev.interner.intern("STREAM"),
        try ev.interner.intern("BOOLEAN"),
    });
    return Error.TypeError;
}

fn designated(ev: *Evaluator, given: ?Value, side: Side) Error!*Stream {
    const v = given orelse value.NIL;
    if (heap.isStream(v)) return heap.asStream(v);
    const name = if (v.equalsRaw(value.T))
        "*TERMINAL-IO*"
    else if (v.equalsRaw(value.NIL))
        (if (side == .input) "*STANDARD-INPUT*" else "*STANDARD-OUTPUT*")
    else
        return designatorMismatch(ev, v);
    const sym = try ev.interner.intern(name);
    const bound = ev.env.lookupValue(sym) orelse return ev.unbound(sym, Error.UnboundVariable);
    if (!heap.isStream(bound)) return Error.TypeError;
    return heap.asStream(bound);
}

pub fn expectStream(ev: *Evaluator, v: Value) Error!*Stream {
    if (!heap.isStream(v)) return ev.typeMismatch(v, "STREAM");
    return heap.asStream(v);
}

fn streampFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 1) return Error.WrongArgCount;
    return boolv(heap.isStream(args[0]));
}

fn directionFn(comptime side: Side) function.NativeFn {
    return struct {
        fn f(p: *anyopaque, args: []const Value) Error!Value {
            const ev = evaluator(p);
            if (args.len != 1) return Error.WrongArgCount;
            var s = try expectStream(ev, args[0]);
            while (s.kind == .synonym) s = try synonymTarget(ev, s);
            return boolv(switch (side) {
                .input => isInput(s),
                .output => isOutput(s),
            });
        }
    }.f;
}

fn openStreamPFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    return boolv((try expectStream(ev, args[0])).is_open);
}

fn streamElementTypeFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    return streamElementType(ev, try expectStream(ev, args[0]));
}

/// A two-way or echo stream has its input stream's element type, a
/// concatenated stream its first stream's, and a broadcast stream its
/// last stream's, or T when there are none.
fn streamElementType(ev: *Evaluator, s: *Stream) Error!Value {
    return switch (s.kind) {
        .two_way, .echo => streamElementType(ev, heap.asStream(s.source)),
        .synonym => streamElementType(ev, try synonymTarget(ev, s)),
        .concatenated => if (s.target.isCons()) streamElementType(ev, heap.asStream(heap.car(s.target))) else value.T,
        .broadcast => if (lastStream(s)) |last| streamElementType(ev, last) else value.T,
        else => switch (s.element) {
            .character => ev.interner.intern("CHARACTER"),
            .base_char => ev.interner.intern("BASE-CHAR"),
            .nil => value.NIL,
            .unsigned_byte, .signed_byte => elementType(ev, s),
        },
    };
}

/// The last of a broadcast stream's streams, which answers the questions
/// about position and format put to it.
fn lastStream(s: *const Stream) ?*Stream {
    var rest = s.target;
    var last: ?*Stream = null;
    while (rest.isCons()) : (rest = heap.cdr(rest)) last = heap.asStream(heap.car(rest));
    return last;
}

fn elementType(ev: *Evaluator, s: *const Stream) Error!Value {
    return byteType(ev, if (s.element == .signed_byte) "SIGNED-BYTE" else "UNSIGNED-BYTE", s.byte_bits);
}

fn byteType(ev: *Evaluator, name: []const u8, bits: i64) Error!Value {
    return ev.heap.list(&.{ try ev.interner.intern(name), Value.fromFixnum(bits) });
}

// --- opening and closing files ---

const OpenOptions = struct {
    direction: heap.StreamDirection = .input,
    element: Element = .{},
    external_format: heap.ExternalFormat = .utf8,
    /// Null means the caller did not say, and the default depends on the
    /// direction: input errors, output creates.
    if_exists: ?Value = null,
    if_does_not_exist: ?Value = null,
};

/// A keyword given twice takes its first value, and the later ones go
/// unchecked.
fn parseOpenOptions(ev: *Evaluator, args: []const Value) Error!OpenOptions {
    if (args.len % 2 != 0) return Error.WrongArgCount;
    const names = [_][]const u8{ "DIRECTION", "ELEMENT-TYPE", "EXTERNAL-FORMAT", "IF-EXISTS", "IF-DOES-NOT-EXIST" };
    var seen: [names.len]bool = @splat(false);
    var options = OpenOptions{};
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const v = args[i + 1];
        const index = for (names, 0..) |name, n| {
            if (try keywordIs(ev, args[i], name)) break n;
        } else return Error.ProgramError;
        if (seen[index]) continue;
        seen[index] = true;
        switch (index) {
            0 => options.direction = try directionOf(ev, v),
            1 => options.element = try elementOf(ev, v),
            2 => options.external_format = try formatOf(ev, v),
            3 => options.if_exists = try checkedIfExists(ev, v),
            else => options.if_does_not_exist = try checkedIfMissing(ev, v),
        }
    }
    return options;
}

/// The options are checked when they are read rather than when they
/// apply, so a misspelling is caught whether or not the file exists.
fn checkedIfExists(ev: *Evaluator, v: Value) Error!Value {
    if (v.equalsRaw(value.NIL)) return v;
    for ([_][]const u8{
        "ERROR",  "SUPERSEDE",         "APPEND",      "OVERWRITE",
        "RENAME", "RENAME-AND-DELETE", "NEW-VERSION",
    }) |name| {
        if (try keywordIs(ev, v, name)) return v;
    }
    return Error.TypeError;
}

fn checkedIfMissing(ev: *Evaluator, v: Value) Error!Value {
    if (v.equalsRaw(value.NIL)) return v;
    if (try keywordIs(ev, v, "ERROR") or try keywordIs(ev, v, "CREATE")) return v;
    return Error.TypeError;
}

fn directionOf(ev: *Evaluator, v: Value) Error!heap.StreamDirection {
    if (try keywordIs(ev, v, "INPUT")) return .input;
    if (try keywordIs(ev, v, "OUTPUT")) return .output;
    if (try keywordIs(ev, v, "IO")) return .io;
    if (try keywordIs(ev, v, "PROBE")) return .probe;
    return Error.TypeError;
}

const Element = struct { kind: heap.StreamElement = .character, bits: u16 = 8 };

/// The widest integer element a stream takes.
const max_byte_bits = 4096;

/// `character`, `base-char` or `:default`, or an `(unsigned-byte n)` or
/// `(signed-byte n)` that `open` has already upgraded the caller's type to.
fn elementOf(ev: *Evaluator, v: Value) Error!Element {
    if (v.isSymbol()) {
        const n = symbol_mod.symbol(v).name;
        if (std.mem.eql(u8, n, "CHARACTER") or std.mem.eql(u8, n, "BASE-CHAR")) return .{};
        if (std.mem.eql(u8, n, "DEFAULT")) return .{};
        return ev.typeMismatch(v, "TYPE-SPECIFIER");
    }
    if (v.isCons() and heap.car(v).isSymbol()) {
        const head = symbol_mod.symbol(heap.car(v)).name;
        const rest = heap.cdr(v);
        if (rest.isCons() and heap.car(rest).isFixnum() and heap.cdr(rest).equalsRaw(value.NIL)) {
            const bits = heap.car(rest).toFixnum();
            if (bits >= 1 and bits <= max_byte_bits) {
                if (std.mem.eql(u8, head, "UNSIGNED-BYTE")) return .{ .kind = .unsigned_byte, .bits = @intCast(bits) };
                if (std.mem.eql(u8, head, "SIGNED-BYTE")) return .{ .kind = .signed_byte, .bits = @intCast(bits) };
            }
        }
    }
    return ev.typeMismatch(v, "TYPE-SPECIFIER");
}

fn formatOf(ev: *Evaluator, v: Value) Error!heap.ExternalFormat {
    if (try keywordIs(ev, v, "UTF-8") or try keywordIs(ev, v, "DEFAULT")) return .utf8;
    if (try keywordIs(ev, v, "LATIN-1")) return .latin1;
    return Error.TypeError;
}

fn readWholeFile(ev: *Evaluator, path: []const u8) Error!?[]u8 {
    const io = ev.io orelse return Error.FileError;
    return fs.readFile(io, ev.heap.allocator, path) catch |e| switch (e) {
        error.OutOfMemory => return Error.OutOfMemory,
        error.FileError => return null,
    };
}

fn openFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 1) return Error.WrongArgCount;
    const options = try parseOpenOptions(ev, args[1..]);
    var held = ev.heap.protect();
    defer held.close();
    try held.push(try pathnames.openedPathname(ev, args[0]));
    const path = try pathnames.hostNamestring(ev, held.items()[0]);
    const existing = try readWholeFile(ev, path);

    if (existing == null) {
        const missing = options.if_does_not_exist orelse try defaultIfMissing(ev, options);
        if (try keywordIs(ev, missing, "ERROR")) return pathnames.fileFailure(ev, args[0]);
        if (missing.equalsRaw(value.NIL)) return value.NIL;
        if (!try keywordIs(ev, missing, "CREATE")) return Error.TypeError;
    } else if (options.direction == .output or options.direction == .io) {
        const clash = options.if_exists orelse try ev.interner.internKeyword("NEW-VERSION");
        if (try keywordIs(ev, clash, "ERROR")) return pathnames.fileFailure(ev, args[0]);
        if (clash.equalsRaw(value.NIL)) return value.NIL;
    }

    var stream = emptyStream(.file, options.direction);
    stream.element = options.element.kind;
    stream.byte_bits = options.element.bits;
    stream.external_format = options.external_format;
    stream.path = held.items()[0];
    stream.input = existing orelse &.{};
    if (options.direction == .probe) {
        if (existing == null) {
            const io = ev.io orelse return Error.FileError;
            try fs.writeFile(io, path, "");
        }
        stream.is_open = false;
        return ev.heap.allocStream(stream);
    }
    if (options.direction == .output or options.direction == .io) {
        try prepareOutput(ev, &stream, path, existing, options);
    }
    return ev.heap.allocStream(stream);
}

fn defaultIfMissing(ev: *Evaluator, options: OpenOptions) Error!Value {
    return switch (options.direction) {
        .probe => value.NIL,
        .input => ev.interner.internKeyword("ERROR"),
        .output, .io => {
            const clash = options.if_exists orelse return ev.interner.internKeyword("CREATE");
            const keeps_file = try keywordIs(ev, clash, "OVERWRITE") or try keywordIs(ev, clash, "APPEND");
            return ev.interner.internKeyword(if (keeps_file) "ERROR" else "CREATE");
        },
    };
}

/// Set up the write buffer according to `:if-exists`. The file itself is
/// only touched at close, except for the two options that rename it.
fn prepareOutput(
    ev: *Evaluator,
    stream: *Stream,
    path: []const u8,
    existing: ?[]const u8,
    options: OpenOptions,
) Error!void {
    const clash = options.if_exists orelse try ev.interner.internKeyword("NEW-VERSION");
    if (existing == null) return;

    if (try keywordIs(ev, clash, "APPEND")) {
        try stream.output.appendSlice(ev.heap.storage, existing.?);
        stream.write_position = stream.output.items.len;
        return;
    }
    if (try keywordIs(ev, clash, "OVERWRITE")) {
        try stream.output.appendSlice(ev.heap.storage, existing.?);
        stream.write_position = 0;
        return;
    }
    const renaming = try keywordIs(ev, clash, "RENAME") or
        try keywordIs(ev, clash, "RENAME-AND-DELETE");
    if (renaming) {
        const backup = try std.fmt.allocPrint(ev.heap.allocator, "{s}.bak", .{path});
        const io = ev.io orelse return Error.FileError;
        try fs.rename(io, path, backup);
        if (try keywordIs(ev, clash, "RENAME-AND-DELETE")) {
            stream.delete_on_close = try ev.heap.allocString(backup);
        }
        return;
    }
    // :supersede and :new-version both start from nothing.
    const fresh = try keywordIs(ev, clash, "SUPERSEDE") or
        try keywordIs(ev, clash, "NEW-VERSION");
    if (!fresh) return Error.TypeError;
}

fn closeFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 1) return Error.WrongArgCount;
    const s = try expectStream(ev, args[0]);
    if (!s.is_open) return value.NIL;
    s.is_open = false;
    if (!fs.available or s.kind != .file) return value.T;
    // Translating a logical pathname allocates, which can move the stream.
    var held = ev.heap.protect();
    defer held.close();
    try held.push(args[0]);
    if (s.direction == .output or s.direction == .io) try writeBack(ev, held.items()[0]);
    const closed = heap.asStream(held.items()[0]);
    if (heap.isString(closed.delete_on_close)) {
        const io = ev.io orelse return Error.FileError;
        const backup = try heap.stringUtf8Alloc(ev.heap.allocator, closed.delete_on_close);
        fs.deleteFile(io, backup) catch {};
    }
    return value.T;
}

fn writeBack(ev: *Evaluator, stream: Value) Error!void {
    const io = ev.io orelse return Error.FileError;
    var held = ev.heap.protect();
    defer held.close();
    try held.push(stream);
    const path = try pathnames.hostNamestring(ev, heap.asStream(stream).path);
    try fs.writeFile(io, path, heap.asStream(held.items()[0]).output.items);
}

fn flushStreamFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len > 1) return Error.WrongArgCount;
    const s = try streamOf(ev, if (args.len == 1) args[0] else null, .output);
    if (s.kind == .console) {
        const out = try consoleWriter(ev, s);
        out.flush() catch return Error.WriteFailed;
    }
    if (fs.available and s.kind == .file and s.is_open and writes(s)) {
        try writeBack(ev, Value.fromHeapAddr(@intFromPtr(s)));
    }
    return value.NIL;
}

fn noOpStreamFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len > 1) return Error.WrongArgCount;
    _ = try streamOf(ev, if (args.len == 1) args[0] else null, .output);
    return value.NIL;
}

// --- composite streams ---

fn isInput(s: *Stream) bool {
    return s.direction == .input or s.direction == .io;
}

fn isOutput(s: *Stream) bool {
    return s.direction == .output or s.direction == .io or s.kind == .console;
}

/// A stream that reads, or one that writes, as a composite stream's part.
fn expectDirection(ev: *Evaluator, v: Value, side: Side) Error!void {
    const s = try expectStream(ev, v);
    if (if (side == .input) isInput(s) else isOutput(s)) return;
    ev.error_datum = v;
    ev.error_expected = try ev.heap.list(&.{
        try ev.interner.intern("SATISFIES"),
        try ev.interner.intern(if (side == .input) "INPUT-STREAM-P" else "OUTPUT-STREAM-P"),
    });
    return Error.TypeError;
}

/// `(make-two-way-stream input output)`: reads come from INPUT and
/// writes go to OUTPUT.
fn makeTwoWayStreamFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 2) return Error.WrongArgCount;
    try expectDirection(ev, args[0], .input);
    try expectDirection(ev, args[1], .output);
    var stream = emptyStream(.two_way, .io);
    stream.source = args[0];
    stream.target = args[1];
    return ev.heap.allocStream(stream);
}

fn twoWaySideFn(comptime side: Side) function.NativeFn {
    return struct {
        fn f(p: *anyopaque, args: []const Value) Error!Value {
            const ev = evaluator(p);
            if (args.len != 1) return Error.WrongArgCount;
            if (!heap.isStream(args[0]) or heap.asStream(args[0]).kind != .two_way) {
                return ev.typeMismatch(args[0], "TWO-WAY-STREAM");
            }
            const s = heap.asStream(args[0]);
            return if (side == .input) s.source else s.target;
        }
    }.f;
}

/// `(make-broadcast-stream &rest streams)`: a write goes to each of
/// STREAMS, and with none of them it goes nowhere.
fn makeBroadcastStreamFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    for (args) |arg| {
        try expectDirection(ev, arg, .output);
    }
    var held = ev.heap.protect();
    defer held.close();
    try held.push(try ev.heap.list(args));
    var stream = emptyStream(.broadcast, .output);
    stream.target = held.items()[0];
    return ev.heap.allocStream(stream);
}

/// `(make-synonym-stream symbol)`: a stream that is whatever stream the
/// symbol's value is when it is used.
fn makeSynonymStreamFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    if (!args[0].isSymbol()) return ev.typeMismatch(args[0], "SYMBOL");
    var stream = emptyStream(.synonym, .io);
    stream.target = args[0];
    return ev.heap.allocStream(stream);
}

/// `(make-concatenated-stream &rest input-streams)`: reads from each
/// stream in turn until all of them run out.
fn makeConcatenatedStreamFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    for (args) |arg| {
        try expectDirection(ev, arg, .input);
    }
    var held = ev.heap.protect();
    defer held.close();
    try held.push(try ev.heap.list(args));
    var stream = emptyStream(.concatenated, .input);
    stream.target = held.items()[0];
    return ev.heap.allocStream(stream);
}

/// `(make-echo-stream input output)`.
fn makeEchoStreamFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 2) return Error.WrongArgCount;
    try expectDirection(ev, args[0], .input);
    try expectDirection(ev, args[1], .output);
    var stream = emptyStream(.echo, .io);
    stream.source = args[0];
    stream.target = args[1];
    return ev.heap.allocStream(stream);
}

/// A reader of one part of a composite stream.
fn componentFn(comptime kind: heap.StreamKind, comptime part: enum { source, target }, comptime type_name: []const u8) function.NativeFn {
    return struct {
        fn f(p: *anyopaque, args: []const Value) Error!Value {
            const ev = evaluator(p);
            if (args.len != 1) return Error.WrongArgCount;
            if (!heap.isStream(args[0]) or heap.asStream(args[0]).kind != kind) return ev.typeMismatch(args[0], type_name);
            const s = heap.asStream(args[0]);
            return if (part == .source) s.source else s.target;
        }
    }.f;
}

fn streamExternalFormatFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    const s = try answering(ev, try expectStream(ev, args[0])) orelse return ev.interner.internKeyword("DEFAULT");
    return ev.interner.internKeyword(if (s.external_format == .latin1) "LATIN-1" else "UTF-8");
}

/// Only the terminal is interactive.
fn interactiveStreamPFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    const s = try expectStream(ev, args[0]);
    return boolv(sideOf(s, .input).kind == .console);
}

/// `(clear-input &optional stream)` drops what a person has typed and the
/// program has not read.
fn clearInputFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len > 1) return Error.WrongArgCount;
    const s = try streamOf(ev, if (args.len == 1) args[0] else null, .input);
    if (s.kind == .console) {
        s.position = s.input.len;
        s.pending = null;
    }
    return value.NIL;
}

/// `(file-string-length stream object)`: the bytes OBJECT, a string or a
/// character, takes in STREAM's external format.
fn fileStringLengthFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 2) return Error.WrongArgCount;
    const s = try answering(ev, try expectStream(ev, args[0])) orelse return Value.fromFixnum(1);
    const latin1 = s.external_format == .latin1;
    var bytes: usize = 0;
    if (args[1].tag() == .char) {
        bytes = if (latin1) 1 else std.unicode.utf8CodepointSequenceLength(args[1].toChar()) catch 1;
    } else if (heap.isString(args[1])) {
        for (heap.asString(args[1]).constSlice()) |c| {
            bytes += if (latin1) 1 else std.unicode.utf8CodepointSequenceLength(@intCast(c)) catch 1;
        }
    } else return ev.typeMismatch(args[1], "STRING");
    return Value.fromFixnum(@intCast(bytes));
}

fn broadcastStreamStreamsFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    if (!heap.isStream(args[0]) or heap.asStream(args[0]).kind != .broadcast) {
        return ev.typeMismatch(args[0], "BROADCAST-STREAM");
    }
    return heap.asStream(args[0]).target;
}

// --- reading and writing characters ---

pub fn expectInput(s: *Stream) Error!void {
    if (!s.is_open) return Error.FileError;
    if (s.direction != .input and s.direction != .io) return Error.TypeError;
}

fn expectOutput(s: *Stream) Error!void {
    if (!s.is_open) return Error.FileError;
    if (s.direction != .output and s.direction != .io and s.kind != .console) {
        return Error.TypeError;
    }
}

/// Add the next line of the evaluator's console source to the console
/// stream `s`. False when the source has no more, or there is no source.
/// Text already read is dropped first.
pub fn fillConsole(ev: *Evaluator, s: *Stream) Error!bool {
    const source = ev.console_source orelse return false;
    if (s.position >= s.input.len and s.pending == null) {
        ev.console_buffer.clearRetainingCapacity();
        s.input = ev.console_buffer.items;
        s.position = 0;
    }
    const line = source.takeDelimiterInclusive('\n') catch |e| switch (e) {
        error.EndOfStream, error.StreamTooLong => blk: {
            const rest = source.buffered();
            source.tossBuffered();
            break :blk rest;
        },
        error.ReadFailed => return false,
    };
    if (line.len == 0) return false;
    try ev.console_buffer.appendSlice(ev.allocator, line);
    s.input = ev.console_buffer.items;
    return true;
}

/// Whether a console stream has used all it holds and can read more.
fn consoleDrained(ev: *Evaluator, s: *Stream) bool {
    return s.kind == .console and ev.console_source != null and
        s.pending == null and s.position >= s.input.len;
}

/// The next character, decoding the stream's external format. Null at the
/// end of the input.
fn nextChar(s: *Stream) ?u21 {
    if (s.pending) |c| {
        s.pending = null;
        return c;
    }
    if (s.position >= s.input.len) return null;
    const byte = s.input[s.position];
    if (s.external_format == .latin1 or byte < 0x80) {
        s.position += 1;
        return byte;
    }
    const width = std.unicode.utf8ByteSequenceLength(byte) catch {
        s.position += 1;
        return byte;
    };
    if (s.position + width > s.input.len) {
        s.position += 1;
        return byte;
    }
    const decoded = std.unicode.utf8Decode(s.input[s.position .. s.position + width]) catch {
        s.position += 1;
        return byte;
    };
    s.position += width;
    return decoded;
}

/// The three trailing arguments the reading operations share:
/// `eof-error-p`, `eof-value`, and a recursive-call flag that is ignored.
pub const EofBehavior = struct {
    signal: bool,
    on_eof: Value,

    pub fn parse(args: []const Value, first: usize) Error!EofBehavior {
        if (args.len > first + 3) return Error.WrongArgCount;
        return .{
            .signal = if (args.len > first) !args[first].equalsRaw(value.NIL) else true,
            .on_eof = if (args.len > first + 1) args[first + 1] else value.NIL,
        };
    }

    pub fn result(self: EofBehavior, ev: *Evaluator, s: *Stream) Error!Value {
        if (self.signal) {
            ev.error_stream = Value.fromHeapAddr(@intFromPtr(s));
            return Error.EndOfFile;
        }
        return self.on_eof;
    }
};

/// A file stream opened for both reading and writing reads what it has
/// written: its reads go through the write buffer at the write position.
fn sharesBuffer(s: *const Stream) bool {
    return s.kind == .file and s.direction == .io;
}

fn syncRead(s: *Stream) void {
    if (!sharesBuffer(s)) return;
    s.input = s.output.items;
    s.position = s.write_position;
}

fn syncWrite(s: *Stream) void {
    if (sharesBuffer(s)) s.write_position = s.position;
}

/// The stream a synonym stream's symbol holds now.
fn synonymTarget(ev: *Evaluator, s: *Stream) Error!*Stream {
    const held = ev.env.lookupValue(s.target) orelse return ev.unbound(s.target, Error.UnboundVariable);
    if (!heap.isStream(held)) return ev.typeMismatch(held, "STREAM");
    return heap.asStream(held);
}

/// The next character of a stream of any kind, null at the end. An echo
/// stream writes what it reads to its output, except a character that
/// `unread-char` handed back to it.
fn readChar(ev: *Evaluator, s: *Stream) Error!?u21 {
    switch (s.kind) {
        .echo => {
            if (s.pending) |c| {
                s.pending = null;
                return c;
            }
            const c = try readChar(ev, heap.asStream(s.source)) orelse return null;
            try emit(ev, heap.asStream(s.target), c);
            return c;
        },
        .two_way => return readChar(ev, heap.asStream(s.source)),
        .synonym => return readChar(ev, try synonymTarget(ev, s)),
        .concatenated => {
            if (s.pending) |c| {
                s.pending = null;
                return c;
            }
            while (s.target.isCons()) : (s.target = heap.cdr(s.target)) {
                if (try readChar(ev, heap.asStream(heap.car(s.target)))) |c| return c;
            }
            return null;
        },
        else => {
            if (consoleDrained(ev, s)) _ = try fillConsole(ev, s);
            syncRead(s);
            defer syncWrite(s);
            return nextChar(s);
        },
    }
}

/// The character `readChar` would return next, left unread.
fn peekChar(ev: *Evaluator, s: *Stream) Error!?u21 {
    switch (s.kind) {
        .echo => return s.pending orelse peekChar(ev, heap.asStream(s.source)),
        .two_way => return peekChar(ev, heap.asStream(s.source)),
        .synonym => return peekChar(ev, try synonymTarget(ev, s)),
        .concatenated => {
            if (s.pending) |c| return c;
            while (s.target.isCons()) : (s.target = heap.cdr(s.target)) {
                if (try peekChar(ev, heap.asStream(heap.car(s.target)))) |c| return c;
            }
            return null;
        },
        else => {
            if (consoleDrained(ev, s)) _ = try fillConsole(ev, s);
            syncRead(s);
            const before = s.position;
            const pending = s.pending;
            defer {
                s.position = before;
                s.pending = pending;
            }
            return nextChar(s);
        },
    }
}

/// Whitespace in the current readtable.
fn isWhitespace(c: u21) bool {
    return switch (c) {
        '\t', '\n', 0x0B, 0x0C, '\r', ' ' => true,
        else => false,
    };
}

fn whitespaceIn(ev: *Evaluator, c: u21) bool {
    const rt = readtables.active(ev) orelse return isWhitespace(c);
    return readtable.syntaxOf(rt.table, c) == .whitespace;
}

/// The stream a reading function was given, checked for reading.
fn inputArgument(ev: *Evaluator, args: []const Value, at: usize) Error!*Stream {
    const s = try designated(ev, if (args.len > at) args[at] else null, .input);
    try expectInput(s);
    return s;
}

fn readCharFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    const eof = try EofBehavior.parse(args, 1);
    const s = try inputArgument(ev, args, 0);
    const c = try readChar(ev, s) orelse return eof.result(ev, s);
    return Value.fromChar(c);
}

/// `(peek-char &optional peek-type stream eof-error-p eof-value
/// recursive-p)`: NIL peeks at the next character, T at the next that is
/// not whitespace, and a character at the next that is that character.
/// The characters passed over are read.
fn peekCharFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    const eof = try EofBehavior.parse(args, 2);
    const peek_type = if (args.len > 0) args[0] else value.NIL;
    const wanted: ?u21 = if (peek_type.tag() == .char) peek_type.toChar() else null;
    if (wanted == null and !peek_type.equalsRaw(value.NIL) and !peek_type.equalsRaw(value.T)) {
        ev.error_datum = peek_type;
        ev.error_expected = try ev.heap.list(&.{
            try ev.interner.intern("OR"),
            try ev.interner.intern("BOOLEAN"),
            try ev.interner.intern("CHARACTER"),
        });
        return Error.TypeError;
    }
    const s = try inputArgument(ev, args, 1);
    while (true) {
        const c = try peekChar(ev, s) orelse return eof.result(ev, s);
        const found = if (wanted) |w| c == w else peek_type.equalsRaw(value.NIL) or !whitespaceIn(ev, c);
        if (found) return Value.fromChar(c);
        _ = try readChar(ev, s);
    }
}

fn unreadCharFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 1 or args.len > 2) return Error.WrongArgCount;
    if (args[0].tag() != .char) return ev.typeMismatch(args[0], "CHARACTER");
    const outer = try inputArgument(ev, args, 1);
    // An echo stream keeps the character itself so that reading it again
    // does not echo it twice, and a concatenated stream keeps it in case
    // the stream it came from has run out.
    const s = if (outer.kind == .echo or outer.kind == .concatenated) outer else sideOf(outer, .input);
    if (s.pending != null) return Error.ControlError;
    s.pending = args[0].toChar();
    return value.NIL;
}

/// Append one character to a stream's output, honoring its format.
fn emit(ev: *Evaluator, s: *Stream, c: u21) Error!void {
    if (s.kind == .pretty) {
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(c, &buf) catch return Error.TypeError;
        return @import("pprint.zig").recordText(ev, s, buf[0..n]);
    }
    if (s.kind == .console) {
        const out = try consoleWriter(ev, s);
        try printer.writeRawChar(out, c);
        ev.output_column = if (c == '\n') 0 else ev.output_column + 1;
        return;
    }
    var buf: [4]u8 = undefined;
    const bytes: []const u8 = if (s.external_format == .latin1) blk: {
        if (c > 0xFF) return Error.TypeError;
        buf[0] = @intCast(c);
        break :blk buf[0..1];
    } else blk: {
        const n = std.unicode.utf8Encode(c, &buf) catch return Error.TypeError;
        break :blk buf[0..n];
    };
    try emitBytes(ev, s, bytes);
}

/// Writes land at the write position, overwriting what is already there
/// before extending, which is what `:if-exists :overwrite` needs.
pub fn emitBytes(ev: *Evaluator, s: *Stream, bytes: []const u8) Error!void {
    if (s.kind == .pretty) return @import("pprint.zig").recordText(ev, s, bytes);
    if (s.kind == .two_way or s.kind == .echo or s.kind == .synonym) {
        const to = sideOf(s, .output);
        if (to == s) return Error.TypeError;
        return emitBytes(ev, to, bytes);
    }
    if (s.kind == .broadcast) {
        var rest = s.target;
        while (rest.isCons()) : (rest = heap.cdr(rest)) {
            try emitBytes(ev, heap.asStream(heap.car(rest)), bytes);
        }
        return;
    }
    if (s.kind == .console) {
        const out = try consoleWriter(ev, s);
        out.writeAll(bytes) catch return Error.WriteFailed;
        for (bytes) |b| {
            if (b == '\n') {
                ev.output_column = 0;
            } else if (b & 0xC0 != 0x80) {
                ev.output_column += 1;
            }
        }
        return;
    }
    if (s.kind == .string and !s.target.equalsRaw(value.NIL)) {
        const view = std.unicode.Utf8View.init(bytes) catch return Error.TypeError;
        var it = view.iterator();
        while (it.nextCodepoint()) |c| try arrays.pushExtend(ev, s.target, Value.fromChar(c));
        return;
    }
    for (bytes) |b| {
        if (s.write_position < s.output.items.len) {
            s.output.items[s.write_position] = b;
        } else {
            try s.output.append(ev.heap.storage, b);
        }
        s.write_position += 1;
    }
}

fn writeCharFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 1 or args.len > 2) return Error.WrongArgCount;
    if (args[0].tag() != .char) return Error.TypeError;
    const s = try streamOf(ev, if (args.len == 2) args[1] else null, .output);
    try expectOutput(s);
    try emit(ev, s, args[0].toChar());
    return args[0];
}

fn readLineFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    const eof = try EofBehavior.parse(args, 1);
    const s = try inputArgument(ev, args, 0);

    var codes: std.ArrayList(u32) = .empty;
    defer codes.deinit(ev.allocator);
    var saw_any = false;
    while (try readChar(ev, s)) |c| {
        saw_any = true;
        if (c == '\n') {
            return ev.setValues(&.{ try ev.heap.allocStringFromChars(codes.items), value.NIL });
        }
        try codes.append(ev.allocator, c);
    }
    if (!saw_any) {
        // A line that ends at the end of input is still a line; only an
        // empty read is the end of the file.
        return ev.setValues(&.{ try eof.result(ev, s), value.T });
    }
    return ev.setValues(&.{ try ev.heap.allocStringFromChars(codes.items), value.T });
}

/// `(write-string string &optional stream &key start end)`, and
/// `write-line`, which ends the text with a newline.
fn writeStringFn(comptime newline: bool) function.NativeFn {
    return struct {
        fn f(p: *anyopaque, args: []const Value) Error!Value {
            const ev = evaluator(p);
            if (args.len < 1) return Error.WrongArgCount;
            if (!heap.isString(args[0])) return ev.typeMismatch(args[0], "STRING");
            const keys = try keywordArgs(&.{ "START", "END" }, ev, if (args.len > 2) args[2..] else &.{});
            const text = heap.asString(args[0]).constSlice();
            const span = try boundsOf(ev, keys[0], keys[1], text.len);
            const s = try streamOf(ev, if (args.len > 1) args[1] else null, .output);
            try expectOutput(s);
            for (heap.asString(args[0]).constSlice()[span.start..span.end]) |c| try emit(ev, s, @intCast(c));
            if (newline) try emit(ev, s, '\n');
            return args[0];
        }
    }.f;
}

// --- bytes ---

fn readByteFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 1 or args.len > 3) return Error.WrongArgCount;
    const eof = try EofBehavior.parse(args, 1);
    const s = try expectStream(ev, args[0]);
    try expectInput(s);
    return try readElement(ev, s) orelse eof.result(ev, s);
}

/// The next integer element of a binary stream of any kind, null at the
/// end. An echo stream writes what it reads to its output.
fn readElement(ev: *Evaluator, s: *Stream) Error!?Value {
    switch (s.kind) {
        .echo => {
            // A bignum element allocates, which can move the echo stream.
            var held = ev.heap.protect();
            defer held.close();
            try held.push(Value.fromHeapAddr(@intFromPtr(s)));
            const element = try readElement(ev, heap.asStream(s.source)) orelse return null;
            try held.push(element);
            try writeElement(ev, heap.asStream(heap.asStream(held.items()[0]).target), element);
            return held.items()[1];
        },
        .two_way => return readElement(ev, heap.asStream(s.source)),
        .synonym => return readElement(ev, try synonymTarget(ev, s)),
        .concatenated => {
            while (s.target.isCons()) : (s.target = heap.cdr(s.target)) {
                if (try readElement(ev, heap.asStream(heap.car(s.target)))) |element| return element;
            }
            return null;
        },
        else => {
            if (s.element != .unsigned_byte and s.element != .signed_byte) {
                return ev.typeMismatch(Value.fromHeapAddr(@intFromPtr(s)), "STREAM");
            }
            syncRead(s);
            const width = elementWidth(s);
            if (s.position + width > s.input.len) return null;
            const bytes = s.input[s.position..][0..width];
            s.position += width;
            syncWrite(s);
            return try decodeElement(ev, s, bytes);
        },
    }
}

/// An integer element from its little-endian bytes.
fn decodeElement(ev: *Evaluator, s: *const Stream, bytes: []const u8) Error!Value {
    const signedness: std.builtin.Signedness = if (s.element == .signed_byte) .signed else .unsigned;
    const limbs = try ev.heap.allocator.alloc(std.math.big.Limb, std.math.big.int.calcTwosCompLimbCount(s.byte_bits));
    defer ev.heap.allocator.free(limbs);
    var number = std.math.big.int.Mutable{ .limbs = limbs, .len = 1, .positive = true };
    number.readTwosComplement(bytes, s.byte_bits, .little, signedness);
    return bignum.normalize(ev.heap, number.toConst());
}

fn writeByteFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 2) return Error.WrongArgCount;
    const s = try expectStream(ev, args[1]);
    try expectOutput(s);
    try writeElement(ev, s, args[0]);
    return args[0];
}

/// Write an integer element to a binary stream of any kind.
fn writeElement(ev: *Evaluator, s: *Stream, element: Value) Error!void {
    switch (s.kind) {
        .two_way, .echo => return writeElement(ev, heap.asStream(s.target), element),
        .synonym => return writeElement(ev, try synonymTarget(ev, s), element),
        .broadcast => {
            var rest = s.target;
            while (rest.isCons()) : (rest = heap.cdr(rest)) {
                try writeElement(ev, heap.asStream(heap.car(rest)), element);
            }
            return;
        },
        else => {},
    }
    if (s.element != .unsigned_byte and s.element != .signed_byte) {
        return ev.typeMismatch(Value.fromHeapAddr(@intFromPtr(s)), "STREAM");
    }
    const signedness: std.builtin.Signedness = if (s.element == .signed_byte) .signed else .unsigned;
    var scratch: bignum.Scratch = .{};
    if (!bignum.isInteger(element) or !scratch.view(element).fitsInTwosComp(signedness, s.byte_bits)) {
        ev.error_datum = element;
        ev.error_expected = try elementType(ev, s);
        return Error.TypeError;
    }
    const bytes = try ev.heap.allocator.alloc(u8, elementWidth(s));
    defer ev.heap.allocator.free(bytes);
    scratch.view(element).writeTwosComplement(bytes, .little);
    try emitBytes(ev, s, bytes);
}

// --- positions ---

fn elementWidth(s: *const Stream) usize {
    return switch (s.element) {
        .character, .base_char, .nil => 1,
        .unsigned_byte, .signed_byte => (@as(usize, s.byte_bits) + 7) / 8,
    };
}

fn writes(s: *const Stream) bool {
    return s.direction == .output or s.direction == .io;
}

/// The stream's contents in bytes: what has been written for an output
/// stream, what there is to read for an input one.
fn byteLength(s: *const Stream) usize {
    return if (writes(s)) s.output.items.len else s.input.len;
}

/// The stream that answers for `s` about its length, position and
/// format: a synonym stream's stream, a broadcast stream's last one, or
/// null for a broadcast stream with none.
fn answering(ev: *Evaluator, given: *Stream) Error!?*Stream {
    var s = given;
    while (true) {
        switch (s.kind) {
            .synonym => s = try synonymTarget(ev, s),
            .broadcast => s = lastStream(s) orelse return null,
            else => return s,
        }
    }
}

fn fileLengthFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    const s = try answering(ev, try expectStream(ev, args[0])) orelse return Value.fromFixnum(0);
    if (s.kind != .file) return ev.typeMismatch(args[0], "FILE-STREAM");
    return Value.fromFixnum(@intCast(byteLength(s) / elementWidth(s)));
}

/// `(file-position stream)` is the position in elements, NIL for the
/// console. `(file-position stream position)` moves it to an index,
/// `:start` or `:end`, and is NIL when the index is past the end.
fn filePositionFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 1 or args.len > 2) return Error.WrongArgCount;
    const s = try answering(ev, try expectStream(ev, args[0])) orelse return Value.fromFixnum(0);
    if (s.kind == .console or s.kind == .pretty) return value.NIL;
    const width = elementWidth(s);
    if (args.len == 1) {
        if (writes(s)) return Value.fromFixnum(@intCast(s.write_position / width));
        var at = s.position;
        if (s.pending) |c| at -= std.unicode.utf8CodepointSequenceLength(c) catch 1;
        return Value.fromFixnum(@intCast(at / width));
    }
    const length = byteLength(s);
    const target: usize = if (try keywordIs(ev, args[1], "START"))
        0
    else if (try keywordIs(ev, args[1], "END"))
        length
    else blk: {
        if (!args[1].isFixnum() or args[1].toFixnum() < 0) return Error.TypeError;
        break :blk std.math.mul(usize, @intCast(args[1].toFixnum()), width) catch return value.NIL;
    };
    if (target > length) return value.NIL;
    if (writes(s)) s.write_position = target else s.position = target;
    s.pending = null;
    return value.T;
}

fn listenFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len > 1) return Error.WrongArgCount;
    const s = try streamOf(ev, if (args.len == 1) args[0] else null, .input);
    if (s.kind == .console) return value.NIL;
    try expectInput(s);
    return boolv(s.pending != null or s.position < s.input.len);
}

// --- string streams ---

/// `(make-string-input-stream string &optional start end)`.
fn makeStringInputStreamFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 1 or args.len > 3) return Error.WrongArgCount;
    if (!heap.isString(args[0])) return ev.typeMismatch(args[0], "STRING");
    const chars = heap.asString(args[0]).constSlice();
    const span = try boundsOf(ev, if (args.len > 1) args[1] else null, if (args.len > 2) args[2] else null, chars.len);
    var stream = emptyStream(.string, .input);
    var bytes: std.ArrayList(u8) = .empty;
    for (chars[span.start..span.end]) |c| {
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(@intCast(c), &buf) catch return Error.TypeError;
        try bytes.appendSlice(ev.heap.allocator, buf[0..n]);
    }
    stream.input = try bytes.toOwnedSlice(ev.heap.allocator);
    return ev.heap.allocStream(stream);
}

/// How many characters have been read from a string input stream.
fn stringInputConsumedFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    const s = try expectStream(ev, args[0]);
    var count = std.unicode.utf8CountCodepoints(s.input[0..s.position]) catch s.position;
    if (s.pending != null) count -= 1;
    return Value.fromFixnum(@intCast(count));
}

fn makeStringOutputStreamFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    const keys = try keywordArgs(&.{"ELEMENT-TYPE"}, ev, args);
    var stream = emptyStream(.string, .output);
    if (keys[0]) |element_type| {
        switch (try arrays.elementTypeOf(ev, element_type)) {
            .base_char => stream.element = .base_char,
            .nil => stream.element = .nil,
            else => {},
        }
    }
    return ev.heap.allocStream(stream);
}

/// A string output stream that writes into `string` at its fill pointer.
fn makeFillPointerOutputStreamFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    if (!heap.isString(args[0]) or !heap.asString(args[0]).has_fill_pointer) return Error.TypeError;
    var stream = emptyStream(.string, .output);
    stream.target = args[0];
    return ev.heap.allocStream(stream);
}

/// The text written so far, which the stream then forgets.
fn getOutputStreamStringFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    const s = try expectStream(ev, args[0]);
    if (s.kind != .string) return Error.TypeError;
    const text = try ev.heap.allocString(s.output.items);
    heap.asString(text).base = s.element == .base_char;
    heap.asString(text).nil_element = s.element == .nil;
    s.output.clearRetainingCapacity();
    s.write_position = 0;
    return text;
}
