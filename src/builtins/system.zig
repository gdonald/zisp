//! System and batch builtins: `format`, `load`, `quit` / `exit`, plus the
//! `*standard-output*` and `*features*` variables the batch driver and the
//! test harness rely on. These sit apart from the pure value builtins because
//! they reach the evaluator's output sink, filesystem, and exit channel.

const compiler = @import("../compiler/compiler.zig");
const std = @import("std");
const builtin = @import("builtin");
const value = @import("../runtime/value.zig");
const heap = @import("../runtime/heap.zig");
const circle_mod = @import("../runtime/circle.zig");
const symbol_mod = @import("../runtime/symbol.zig");
const printer = @import("../runtime/printer.zig");
const format = @import("format.zig");
const pprint = @import("pprint.zig");
const streams = @import("streams.zig");
const reader_mod = @import("../reader.zig");
const collect_mod = @import("../eval/collect.zig");
const eval_mod = @import("../eval/eval.zig");
const readtables = @import("readtables.zig");
const special_forms = @import("../eval/special_forms.zig");
const function = @import("../eval/function.zig");
const pathnames = @import("pathnames.zig");

const Value = value.Value;
const Evaluator = eval_mod.Evaluator;
const Error = function.NativeError;

/// Namestring behind a pathname designator: a string, or a pathname.
const fs = @import("fs.zig");

fn evaluator(p: *anyopaque) *Evaluator {
    return Evaluator.fromOpaque(p);
}

pub fn registerSystem(ev: *Evaluator) !void {
    _ = try ev.defineNative("FORMAT", &formatFn);
    _ = try ev.defineNative("%FORMAT-TAIL", &formatTailFn);
    if (fs.available) {
        _ = try ev.defineNative("%LOAD-FILE", &loadFileFn);
        _ = try ev.defineNative("%RESOLVE-LOAD-PATH", &resolveLoadPathFn);
        _ = try ev.defineNative("%COMPILE-FILE", &compileFileFn);
        _ = try ev.defineNative("TRUENAME", &truenameFn);
        _ = try ev.defineNative("PROBE-FILE", &probeFileFn);
        _ = try ev.defineNative("FILE-WRITE-DATE", &fileWriteDateFn);
    }
    _ = try ev.defineNative("PRIN1-TO-STRING", toStringFn(.escape));
    _ = try ev.defineNative("PRINC-TO-STRING", toStringFn(.plain));
    _ = try ev.defineNative("%WRITE-TO-STRING", toStringFn(.current));
    _ = try ev.defineNative("QUIT", &quitFn);
    _ = try ev.defineNative("%MACHINE-TYPE", &machineTypeFn);
    _ = try ev.defineNative("LISP-IMPLEMENTATION-VERSION", &lispVersionFn);
    _ = try ev.defineNative("%SOFTWARE-TYPE", &softwareTypeFn);
    _ = try ev.defineNative("EXIT", &quitFn);

    try installFeatures(ev);
}

fn installFeatures(ev: *Evaluator) !void {
    const os_feature = switch (builtin.os.tag) {
        .linux => "LINUX",
        .macos => "DARWIN",
        else => "UNIX",
    };
    const arch_feature = switch (builtin.cpu.arch) {
        .x86_64 => "X86-64",
        .aarch64 => "ARM64",
        else => "UNKNOWN-ARCH",
    };
    const names = [_][]const u8{ "ZISP", "ANSI-CL", "COMMON-LISP", os_feature, arch_feature };

    var builder = ev.heap.listBuilder();
    for (names) |name| try builder.append(try ev.interner.internKeyword(name));
    const list = builder.finish();
    const features = try ev.interner.intern("*FEATURES*");
    symbol_mod.symbol(features).value_cell = list;
    symbol_mod.symbol(features).special = true;
}

// --- format ---

fn formatFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 2) return Error.WrongArgCount;
    const dest = args[0];
    const control = args[1];
    if (function.isFunction(control)) return formatThroughFunction(ev, dest, control, args[2..]);
    if (!heap.isString(control)) return Error.TypeError;
    const ctrl = heap.asString(control).constSlice();
    const fmt_args = args[2..];

    // A nil destination collects into a fresh string and returns it.
    if (dest.equalsRaw(value.NIL)) {
        var aw = std.Io.Writer.Allocating.init(ev.allocator);
        defer aw.deinit();
        var column: usize = 0;
        _ = try format.run(ev, .{ .writer = &aw.writer, .column = &column }, ctrl, fmt_args);
        return ev.heap.allocString(aw.written());
    }

    // A destination of T is `*standard-output*`, where as a stream
    // designator T would be `*terminal-io*`.
    const stream = try streams.streamOf(ev, if (dest.equalsRaw(value.T)) value.NIL else dest, .output);
    if (stream.kind == .console) {
        const out = try streams.consoleWriter(ev, stream);
        _ = try format.run(ev, .{ .writer = out, .column = &ev.output_column }, ctrl, fmt_args);
        return value.NIL;
    }

    // Any other stream takes the rendered text as bytes, and a pretty
    // stream records what format writes, its layout directives included.
    var aw = std.Io.Writer.Allocating.init(ev.allocator);
    defer aw.deinit();
    var column: usize = try pprint.columnOf(ev, stream);
    const pretty_stream: ?*heap.HeapStream = if (stream.kind == .pretty) stream else null;
    _ = try format.run(ev, .{ .writer = &aw.writer, .column = &column, .pretty = pretty_stream, .ev = ev }, ctrl, fmt_args);
    if (pretty_stream == null) try streams.emitBytes(ev, stream, aw.written());
    return value.NIL;
}

/// `format` with a function for its control, which is what `formatter`
/// hands back. The function does the writing, so all this settles is
/// where it writes and what comes back.
fn formatThroughFunction(ev: *Evaluator, dest: Value, control: Value, rest: []const Value) Error!Value {
    var call: std.ArrayListUnmanaged(Value) = .empty;
    defer call.deinit(ev.allocator);

    const collecting = dest.equalsRaw(value.NIL);
    const target = if (collecting)
        try ev.heap.allocStream(streams.emptyStream(.string, .output))
    else if (dest.equalsRaw(value.T))
        try standardOutput(ev)
    else
        dest;

    var held = ev.heap.protect();
    defer held.close();
    try held.push(target);

    try call.append(ev.allocator, target);
    try call.appendSlice(ev.allocator, rest);
    _ = try ev.callFunction(control, call.items);

    if (!collecting) return value.NIL;
    const stream = try streams.expectStream(ev, target);
    const text = try ev.heap.allocString(stream.output.items);
    stream.output.clearRetainingCapacity();
    return text;
}

/// What `*standard-output*` names, which is where a destination of `t`
/// sends its output.
fn standardOutput(ev: *Evaluator) Error!Value {
    const sym = (ev.interner.cl.findPresent("*STANDARD-OUTPUT*") orelse return Error.NoOutputStream).sym;
    return ev.env.lookupValue(sym) orelse Error.NoOutputStream;
}

/// Write `control` to `stream` and hand back the arguments it did not
/// use, which is the contract a `formatter` function is called under.
fn formatTailFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 2) return Error.WrongArgCount;
    const control = args[1];
    if (function.isFunction(control)) {
        _ = try formatThroughFunction(ev, args[0], control, args[2..]);
        return value.NIL;
    }
    if (!heap.isString(control)) return Error.TypeError;
    const ctrl = heap.asString(control).constSlice();
    const rest = args[2..];

    const stream = try streams.streamOf(ev, args[0], .output);
    var consumed: usize = 0;
    if (stream.kind == .console) {
        const out = try streams.consoleWriter(ev, stream);
        consumed = try format.run(ev, .{ .writer = out, .column = &ev.output_column }, ctrl, rest);
    } else {
        var aw = std.Io.Writer.Allocating.init(ev.allocator);
        defer aw.deinit();
        var column: usize = try pprint.columnOf(ev, stream);
        const pretty_stream: ?*heap.HeapStream = if (stream.kind == .pretty) stream else null;
        consumed = try format.run(ev, .{ .writer = &aw.writer, .column = &column, .pretty = pretty_stream, .ev = ev }, ctrl, rest);
        if (pretty_stream == null) try streams.emitBytes(ev, stream, aw.written());
    }

    var builder = ev.heap.listBuilder();
    for (rest[@min(consumed, rest.len)..]) |arg| try builder.append(arg);
    return builder.finish();
}

// --- printing to a string ---

/// Whether a string comes out escaped always, never, or as
/// `*print-escape*` says.
const Escaping = enum { escape, plain, current };

fn toStringFn(comptime escaping: Escaping) function.NativeFn {
    return struct {
        fn f(p: *anyopaque, args: []const Value) Error!Value {
            const ev = evaluator(p);
            if (args.len != 1) return Error.WrongArgCount;
            const style: pprint.WriteStyle = switch (escaping) {
                .escape => .escape,
                .plain => .plain,
                .current => .current,
            };
            var held = ev.heap.protect();
            defer held.close();
            try held.push(try ev.heap.allocStream(streams.emptyStream(.string, .output)));
            try pprint.writeValue(ev, args[0], held.items()[0], style);
            return ev.heap.allocString(heap.asStream(held.items()[0]).output.items);
        }
    }.f;
}

// --- load ---

/// `(%load-file namestring print)`: evaluate the file at `namestring`,
/// printing the value of each form when `print` is true. `load` binds the
/// load variables around it.
fn loadFileFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 2) return Error.WrongArgCount;
    if (!heap.isString(args[0])) return ev.typeMismatch(args[0], "STRING");
    const io = ev.io orelse return Error.FileError;
    const path = try heap.stringUtf8Alloc(ev.heap.allocator, args[0]);
    const truename = truenameOf(ev, io, path) catch return pathnames.fileFailure(ev, args[0]);
    defer ev.allocator.free(truename);
    try loadFile(ev, path, truename, !args[1].equalsRaw(value.NIL));
    return value.T;
}

/// `(%resolve-load-path namestring)`: the namestring of the file `load`
/// reads for `namestring`, or nil when there is none.
fn resolveLoadPathFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    if (!heap.isString(args[0])) return ev.typeMismatch(args[0], "STRING");
    const io = ev.io orelse return Error.FileError;
    const path = try resolveLoadPath(ev, try heap.stringUtf8Alloc(ev.heap.allocator, args[0]));
    _ = fs.modified(io, path) catch return value.NIL;
    return ev.heap.allocString(path);
}

/// The file `load` reads for `path`. A name with a type, or one a file
/// has as it is, is that file. Otherwise it names a source file with the
/// type `lisp` and its fasl: the fasl is loaded, and compiled from the
/// source first when the source is newer or there is no fasl yet.
fn resolveLoadPath(ev: *Evaluator, path: []const u8) Error![]const u8 {
    const io = ev.io orelse return Error.FileError;
    const cut = if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| i + 1 else 0;
    if (std.mem.indexOfScalar(u8, path[cut..], '.') != null) return path;
    if (fs.modified(io, path)) |_| return path else |_| {}

    const source = try std.fmt.allocPrint(ev.heap.allocator, "{s}.lisp", .{path});
    const fasl = try pathnames.faslPathOf(ev.heap.allocator, source);
    const source_stat = fs.modified(io, source) catch null;
    const fasl_stat = fs.modified(io, fasl) catch null;
    if (source_stat) |src| {
        const stale = if (fasl_stat) |compiled| src.nanoseconds > compiled.nanoseconds else true;
        if (stale) {
            const compile_file = symbol_mod.symbol(try ev.interner.intern("COMPILE-FILE")).function_cell;
            _ = try ev.callFunction(compile_file, &.{try ev.heap.allocString(source)});
        }
        return fasl;
    }
    if (fasl_stat != null) return fasl;
    return path;
}

/// Read and evaluate every form in the file at `path`, with
/// `*load-pathname*` and `*load-truename*` bound to its pathname and
/// truename. The driver's `--load` and `--script` handling use it.
pub fn loadPath(ev: *Evaluator, path: []const u8) Error!void {
    const io = ev.io orelse return Error.FileError;
    const truename = truenameOf(ev, io, path) catch return pathnames.fileFailure(ev, try ev.heap.allocString(path));
    defer ev.allocator.free(truename);

    var bindings = try PathVarBindings.bind(ev, "*LOAD-PATHNAME*", "*LOAD-TRUENAME*", path, truename);
    defer bindings.restore();
    try loadFile(ev, path, truename, false);
}

fn loadFile(ev: *Evaluator, path: []const u8, truename: []const u8, print: bool) Error!void {
    const source = try readFileAlloc(ev, ev.io.?, path);
    defer ev.allocator.free(source);

    const chains = try enterNullLexicalEnvironment(ev);
    defer ev.env.restoreChains(chains);

    // CLHS 24.1: `load` binds `*package*`, so an `in-package` in the file
    // does not leak into whatever loaded it.
    const saved_package = ev.interner.currentPackage();
    defer ev.interner.setCurrentPackage(saved_package);

    if (compiler.fasl.isBinary(source)) return compiler.fasl.load(ev, source);

    // What `compile-file` wrote as text is compiled as it is loaded.
    const mark = ev.dynamicMark();
    defer ev.unwindSpecials(mark);
    if (std.mem.startsWith(u8, source, FASL_HEADER)) {
        try ev.bindSpecial(try ev.interner.internExtension("*EVALUATOR-MODE*"), try ev.interner.internKeyword("COMPILE"));
    }

    var text = reader_mod.Source.init(source);
    // A script's `#!` line names the program that runs it.
    if (std.mem.startsWith(u8, source, "#!")) {
        const end = std.mem.indexOfScalar(u8, source, '\n') orelse source.len;
        text.idx = @min(end + 1, source.len);
        text.line = 2;
    }
    var rd = reader_mod.Reader.initFull(&text, ev.heap, ev.interner, try ev.sourcePositions(), try ev.keepSourceName(truename));
    return evalForms(ev, &rd, print);
}

fn enterNullLexicalEnvironment(ev: *Evaluator) Error!usize {
    const chains = try ev.env.saveChains();
    ev.env.top_value = null;
    ev.env.top_function = null;
    return chains;
}

/// The first line of every fasl.
const FASL_HEADER = ";; zisp fasl (readable load-time forms)\n";

pub fn readFileAlloc(ev: *Evaluator, io: std.Io, path: []const u8) Error![]u8 {
    return fs.readFile(io, ev.allocator, path);
}

fn truenameOf(ev: *Evaluator, io: std.Io, path: []const u8) ![:0]u8 {
    return fs.realPath(io, ev.allocator, path);
}

fn truenameFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    const io = ev.io orelse return Error.FileError;
    const path = try pathnames.fileNamestring(ev, args[0]);
    const resolved = truenameOf(ev, io, path) catch return pathnames.fileFailure(ev, args[0]);
    defer ev.allocator.free(resolved);
    return pathnames.parsed(ev, resolved);
}

fn probeFileFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    const io = ev.io orelse return Error.FileError;
    const path = try pathnames.fileNamestring(ev, args[0]);
    const resolved = truenameOf(ev, io, path) catch return value.NIL;
    defer ev.allocator.free(resolved);
    return pathnames.parsed(ev, resolved);
}

/// Universal time counts from 1900-01-01, seventy years before the Unix epoch.
const UNIX_EPOCH_UNIVERSAL_TIME: i64 = 2208988800;

fn fileWriteDateFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    const io = ev.io orelse return Error.FileError;
    const path = try pathnames.fileNamestring(ev, args[0]);
    const mtime = fs.modified(io, path) catch return pathnames.fileFailure(ev, args[0]);
    const seconds: i64 = @intCast(@divFloor(mtime.nanoseconds, std.time.ns_per_s));
    return Value.fromFixnum(seconds + UNIX_EPOCH_UNIVERSAL_TIME);
}

/// The previous contents of the two variables `load` rebinds. A nested
/// `load` collects while these are out of their symbols' cells, so they
/// are pinned rather than held in the struct alone.
const PathVarBindings = struct {
    ev: *Evaluator,
    pathname_sym: Value,
    truename_sym: Value,
    pin_mark: usize,

    fn bind(
        ev: *Evaluator,
        pathname_var: []const u8,
        truename_var: []const u8,
        path: []const u8,
        truename: []const u8,
    ) Error!PathVarBindings {
        const p_sym = try ev.interner.intern(pathname_var);
        const t_sym = try ev.interner.intern(truename_var);
        const saved = PathVarBindings{
            .ev = ev,
            .pathname_sym = p_sym,
            .truename_sym = t_sym,
            .pin_mark = ev.pinMark(),
        };
        try ev.pin(symbol_mod.symbol(p_sym).value_cell);
        try ev.pin(symbol_mod.symbol(t_sym).value_cell);
        symbol_mod.symbol(p_sym).value_cell = try pathnames.parsed(ev, path);
        symbol_mod.symbol(t_sym).value_cell = try pathnames.parsed(ev, truename);
        return saved;
    }

    fn restore(self: *PathVarBindings) void {
        const pins = self.ev.pinned.items;
        symbol_mod.symbol(self.pathname_sym).value_cell = pins[self.pin_mark];
        symbol_mod.symbol(self.truename_sym).value_cell = pins[self.pin_mark + 1];
        self.ev.unpinTo(self.pin_mark);
    }
};

/// Read and evaluate every form in `source`, discarding the values.
pub fn evalSource(ev: *Evaluator, source: []const u8) Error!void {
    var text = reader_mod.Source.init(source);
    var rd = reader_mod.Reader.init(&text, ev.heap, ev.interner);
    return evalForms(ev, &rd, false);
}

fn evalForms(ev: *Evaluator, rd: *reader_mod.Reader, print: bool) Error!void {
    while (true) {
        // Between top-level forms nothing but the evaluator's own state
        // holds a value, which is what makes a collection safe here.
        try collect_mod.maybeCollect(ev);
        readtables.install(ev, rd);
        const form = rd.read() catch |e| return readtables.failure(e);
        const f = form orelse break;
        // The form is fresh structure nothing else holds.
        var held = ev.heap.protect();
        defer held.close();
        try held.push(f);
        const result = try ev.evalTopLevel(f);
        if (print) {
            try held.push(result);
            _ = try ev.callFunction(symbol_mod.symbol(try ev.interner.intern("PRINT")).function_cell, &.{result});
        }
    }
}

// --- compile-file ---

/// Process one top-level form per the CLHS 3.2.3.1 minimal-compilation
/// rules. `ctt` is compile-time-too mode. Forms destined for load time are
/// appended to `out`; compile-time evaluation happens immediately.
pub fn compileToplevel(ev: *Evaluator, form: Value, ctt: bool, out: *std.ArrayList(Value)) Error!void {
    // The forms collected for the fasl, and the one in hand, are held
    // through the evaluation that compiling does. `out` is a Zig list, so
    // a pin is what keeps its contents from being reclaimed.
    try ev.pin(form);
    defer ev.unpin();
    // Forms are compiled as they are processed, so a definition the rest
    // of the file depends on while it is being compiled is made now too.
    if (definesAtCompileTime(form)) _ = try ev.eval(form);
    var f = form;
    while (try ev.macroexpand1(f)) |expanded| {
        f = expanded;
        ev.repin(f);
    }

    if (f.isCons() and heap.car(f).isSymbol()) {
        const head = symbol_mod.symbol(heap.car(f)).name;
        if (std.mem.eql(u8, head, "PROGN")) {
            var rest = heap.cdr(f);
            while (rest.isCons()) {
                try compileToplevel(ev, heap.car(rest), ctt, out);
                rest = heap.cdr(rest);
            }
            if (!rest.equalsRaw(value.NIL)) return Error.BadArgList;
            return;
        }
        if (std.mem.eql(u8, head, "EVAL-WHEN")) {
            const args = heap.cdr(f);
            if (!args.isCons()) return Error.BadArgList;
            const s = try special_forms.parseSituations(ev, heap.car(args));
            const body = heap.cdr(args);
            if (s.load_toplevel) {
                // Body stays top-level; compile-time-too when :compile-toplevel
                // is present, or when :execute meets an already compile-time-too
                // context.
                const new_ctt = s.compile_toplevel or (s.execute and ctt);
                var rest = body;
                while (rest.isCons()) {
                    try compileToplevel(ev, heap.car(rest), new_ctt, out);
                    rest = heap.cdr(rest);
                }
                if (!rest.equalsRaw(value.NIL)) return Error.BadArgList;
                return;
            }
            if (s.compile_toplevel or (s.execute and ctt)) {
                var rest = body;
                while (rest.isCons()) {
                    _ = try ev.eval(heap.car(rest));
                    rest = heap.cdr(rest);
                }
                if (!rest.equalsRaw(value.NIL)) return Error.BadArgList;
                return;
            }
            return; // discarded
        }
        if (std.mem.eql(u8, head, "DEFMACRO")) {
            // Macro definitions become available at compile time and are
            // also part of the compiled file.
            _ = try ev.eval(f);
            try keepForLoad(ev, out, f);
            return;
        }
    }

    try keepForLoad(ev, out, f);
    if (ctt) _ = try ev.eval(f);
}

/// The definitions whose effect CLHS 3.2.3.1.1 and the dictionary entries
/// of the operators give at compile time: a class, a structure, a type, a
/// setf expander, a symbol macro or a compiler macro the rest of the file
/// can refer to while it is compiled.
const compile_time_definers = [_][]const u8{
    "DEFCLASS",            "DEFINE-CONDITION",     "DEFSTRUCT",           "DEFTYPE",
    "DEFSETF",             "DEFINE-SETF-EXPANDER", "DEFINE-SYMBOL-MACRO", "DEFINE-COMPILER-MACRO",
    "DEFINE-MODIFY-MACRO", "DEFCONSTANT",          "DEFPACKAGE",          "IN-PACKAGE",
};

fn definesAtCompileTime(form: Value) bool {
    if (!form.isCons() or !heap.car(form).isSymbol()) return false;
    const head = heap.car(form);
    const home = symbol_mod.homePackage(head) orelse return false;
    if (!std.mem.eql(u8, home.name, symbol_mod.CL_PACKAGE_NAME)) return false;
    for (compile_time_definers) |name| {
        if (std.mem.eql(u8, symbol_mod.symbol(head).name, name)) return true;
    }
    return false;
}

/// Collect a load-time form, pinning it for as long as the caller keeps
/// the list.
fn keepForLoad(ev: *Evaluator, out: *std.ArrayList(Value), f: Value) Error!void {
    try out.append(ev.allocator, f);
    try ev.pin(f);
    // Compiled now rather than once the file is read, so a macro the
    // file redefines later at compile time does not change this form.
    if (ev.fasl_codes) |codes| try codes.append(ev.allocator, try compiler.compileTopLevelForm(ev, f));
}

/// Minimal compilation of `source`: process every top-level form, collect
/// the load-time forms into `out`.
pub fn compileSource(ev: *Evaluator, source: []const u8, out: *std.ArrayList(Value)) Error!void {
    return compileSourceNamed(ev, source, "", out);
}

/// `compileSource` with where each form was read recorded under the name
/// `file`, for code compiled with `(debug 3)` to say.
pub fn compileSourceNamed(ev: *Evaluator, source: []const u8, file: []const u8, out: *std.ArrayList(Value)) Error!void {
    var text = reader_mod.Source.init(source);
    var rd = reader_mod.Reader.initFull(&text, ev.heap, ev.interner, try ev.sourcePositions(), try ev.keepSourceName(file));
    while (true) {
        readtables.install(ev, &rd);
        const form = rd.read() catch |e| return readtables.failure(e);
        const f = form orelse break;
        try compileToplevel(ev, f, false, out);
    }
}

/// `(%compile-file source-namestring fasl-namestring)`: minimal
/// compilation of the source file into the fasl. `compile-file` binds the
/// compile-file variables around it and answers its values.
fn compileFileFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 2) return Error.WrongArgCount;
    for (args) |arg| if (!heap.isString(arg)) return ev.typeMismatch(arg, "STRING");
    const path = try heap.stringUtf8Alloc(ev.heap.allocator, args[0]);
    const fasl_path = try heap.stringUtf8Alloc(ev.heap.allocator, args[1]);

    const io = ev.io orelse return Error.FileError;
    const source = try readFileAlloc(ev, io, path);
    defer ev.allocator.free(source);

    const chains = try enterNullLexicalEnvironment(ev);
    defer ev.env.restoreChains(chains);

    var load_forms: std.ArrayList(Value) = .empty;
    defer load_forms.deinit(ev.allocator);
    const pin_mark = ev.pinMark();
    defer ev.unpinTo(pin_mark);
    var codes: std.ArrayListUnmanaged(*const compiler.bytecode.Code) = .empty;
    defer codes.deinit(ev.allocator);
    {
        const outer_codes = ev.fasl_codes;
        ev.fasl_codes = &codes;
        defer ev.fasl_codes = outer_codes;
        try compileSourceNamed(ev, source, path, &load_forms);
    }

    try writeBinaryOrTextFasl(ev, io, fasl_path, load_forms.items, codes.items);
    return value.NIL;
}

/// The forms a fasl holds, with each literal object that has to be made
/// again at load time replaced by a reference to one made there, through
/// `%externalize-load-forms`. Where that is not defined the forms go as
/// they are.
fn externalizedForms(ev: *Evaluator, forms: []const Value, held: *@TypeOf(ev.heap.protect())) Error![]const Value {
    const externalize = ev.env.lookupFunction(try ev.interner.intern("%EXTERNALIZE-LOAD-FORMS")) orelse return forms;
    const list = try ev.heap.list(forms);
    try held.push(list);
    var rest = try ev.callFunction(externalize, &.{list});
    try held.push(rest);
    const start = held.items().len;
    while (rest.isCons()) : (rest = heap.cdr(rest)) try held.push(heap.car(rest));
    return held.items()[start..];
}

/// A binary fasl of `codes`, or a text one of `forms` where some literal
/// has no place in the binary format.
fn writeBinaryOrTextFasl(ev: *Evaluator, io: std.Io, path: []const u8, forms: []const Value, codes: []const *const compiler.bytecode.Code) Error!void {
    const big = symbol_mod.symbol(try ev.interner.intern("*%FASL-BIG-ENDIAN*")).value_cell;
    var writer: compiler.fasl.Writer = .{
        .ev = ev,
        .allocator = ev.allocator,
        .endian = if (big.equalsRaw(value.NIL) or big.equalsRaw(value.SPECIAL_UNBOUND)) .little else .big,
    };
    defer writer.deinit();
    const bytes = writer.build(codes) catch |err| switch (err) {
        error.Unencodable => return writeFasl(ev, io, path, forms),
        else => |e| return e,
    };
    try fs.writeFile(io, path, bytes);
}

fn writeFasl(ev: *Evaluator, io: std.Io, path: []const u8, forms: []const Value) Error!void {
    var text = std.Io.Writer.Allocating.init(ev.allocator);
    defer text.deinit();
    const w = &text.writer;
    w.writeAll(FASL_HEADER) catch return Error.OutOfMemory;
    var held = ev.heap.protect();
    defer held.close();
    for (try externalizedForms(ev, forms, &held)) |f| {
        // A gensym a macro put in more than one place has to read back as
        // one symbol, which is what the labels say.
        var state = try circle_mod.scan(ev.allocator, f);
        defer state.deinit(ev.allocator);
        var settings = format.prin1Settings(ev);
        settings.circle = &state;
        // Each form is read back in whatever package the forms before it
        // left current, so every symbol carries its package.
        settings.current_package = ev.interner.keyword;
        settings.read_case = .upcase;
        printer.write(ev.allocator, w, f, settings) catch return Error.OutOfMemory;
        w.writeByte('\n') catch return Error.OutOfMemory;
    }
    try fs.writeFile(io, path, text.written());
}

// --- the machine ---

fn lispVersionFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 0) return Error.WrongArgCount;
    return ev.heap.allocString(@import("build_options").version);
}

fn machineTypeFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 0) return Error.WrongArgCount;
    return ev.heap.allocString(@tagName(builtin.cpu.arch));
}

fn softwareTypeFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 0) return Error.WrongArgCount;
    return ev.heap.allocString(@tagName(builtin.os.tag));
}

// --- quit / exit ---

fn quitFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len > 1) return Error.WrongArgCount;
    var code: u8 = 0;
    if (args.len == 1) {
        if (!args[0].isFixnum()) return Error.TypeError;
        const n = args[0].toFixnum();
        if (n < 0 or n > 255) return Error.TypeError;
        code = @intCast(n);
    }
    ev.quit_code = code;
    return Error.Quit;
}
