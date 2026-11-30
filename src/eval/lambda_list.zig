const std = @import("std");
const value = @import("../runtime/value.zig");
const heap = @import("../runtime/heap.zig");
const symbol_mod = @import("../runtime/symbol.zig");
const eval_mod = @import("eval.zig");
const env_mod = @import("env.zig");

const Value = value.Value;
const Evaluator = eval_mod.Evaluator;
const Error = eval_mod.Error;
const Frame = env_mod.Frame;

const Section = enum { required, optional, rest, key, aux };

const Optional = struct { name: Value, init: Value, supplied: Value };
const Keyword = struct { kw: Value, name: Value, init: Value, supplied: Value };
const Aux = struct { name: Value, init: Value };

const Parsed = struct {
    has_whole: bool = false,
    whole: Value = undefined,
    has_env: bool = false,
    env_var: Value = undefined,
    required: std.ArrayList(Value) = .empty,
    optional: std.ArrayList(Optional) = .empty,
    has_rest: bool = false,
    rest: Value = undefined,
    has_key: bool = false,
    keys: std.ArrayList(Keyword) = .empty,
    allow_other: bool = false,
    aux: std.ArrayList(Aux) = .empty,

    fn deinit(self: *Parsed, allocator: std.mem.Allocator) void {
        self.required.deinit(allocator);
        self.optional.deinit(allocator);
        self.keys.deinit(allocator);
        self.aux.deinit(allocator);
    }
};

fn markerSection(name: []const u8, macro: bool) ?Section {
    if (std.mem.eql(u8, name, "&OPTIONAL")) return .optional;
    if (std.mem.eql(u8, name, "&REST")) return .rest;
    if (macro and std.mem.eql(u8, name, "&BODY")) return .rest;
    if (std.mem.eql(u8, name, "&KEY")) return .key;
    if (std.mem.eql(u8, name, "&AUX")) return .aux;
    return null;
}

fn keywordOf(ev: *Evaluator, name_sym: Value) Error!Value {
    return ev.interner.internKeyword(symbol_mod.symbol(name_sym).name);
}

/// A binding target is a symbol, or — in macro lambda lists — a nested
/// destructuring pattern.
fn isTarget(v: Value, macro: bool) bool {
    return v.isSymbol() or (macro and v.isCons());
}

/// Split a `(name [init [supplied]])` tail into its init form and supplied-p
/// variable. `entry` is the cons after the variable name (so the cdr of the
/// spec). Returns NIL for any part that is absent.
fn parseInitSupplied(tail: Value) Error!struct { init: Value, supplied: Value } {
    if (tail.equalsRaw(value.NIL)) return .{ .init = value.NIL, .supplied = value.NIL };
    if (!tail.isCons()) return Error.BadArgList;
    const init = heap.car(tail);
    const after_init = heap.cdr(tail);
    if (after_init.equalsRaw(value.NIL)) return .{ .init = init, .supplied = value.NIL };
    if (!after_init.isCons()) return Error.BadArgList;
    const supplied = heap.car(after_init);
    if (!supplied.isSymbol()) return Error.TypeError;
    if (!heap.cdr(after_init).equalsRaw(value.NIL)) return Error.BadArgList;
    return .{ .init = init, .supplied = supplied };
}

fn parse(ev: *Evaluator, allocator: std.mem.Allocator, params: Value, macro: bool, top: bool) Error!Parsed {
    var p: Parsed = .{};
    errdefer p.deinit(allocator);

    var section: Section = .required;
    var rest_filled = false;
    var rest_seen = false;
    var expect_env = false;

    var cur = params;

    if (macro and cur.isCons()) {
        const first = heap.car(cur);
        if (first.isSymbol() and std.mem.eql(u8, symbol_mod.symbol(first).name, "&WHOLE")) {
            const tail = heap.cdr(cur);
            if (!tail.isCons()) return Error.BadArgList;
            const whole_var = heap.car(tail);
            if (!isTarget(whole_var, macro)) return Error.TypeError;
            p.has_whole = true;
            p.whole = whole_var;
            cur = heap.cdr(tail);
        }
    }

    while (!cur.equalsRaw(value.NIL)) {
        if (!cur.isCons()) {
            // Dotted lambda list: the terminating atom is a rest variable.
            if (!macro or !cur.isSymbol()) return Error.BadArgList;
            if (rest_seen or section == .key or section == .aux) return Error.BadArgList;
            p.has_rest = true;
            p.rest = cur;
            break;
        }
        const elem = heap.car(cur);
        cur = heap.cdr(cur);

        if (expect_env) {
            if (!elem.isSymbol()) return Error.TypeError;
            p.has_env = true;
            p.env_var = elem;
            expect_env = false;
            continue;
        }

        if (elem.isSymbol()) {
            const name = symbol_mod.symbol(elem).name;
            if (std.mem.eql(u8, name, "&ALLOW-OTHER-KEYS")) {
                p.allow_other = true;
                continue;
            }
            if (macro and std.mem.eql(u8, name, "&ENVIRONMENT")) {
                if (!top or p.has_env) return Error.BadArgList;
                expect_env = true;
                continue;
            }
            if (macro and std.mem.eql(u8, name, "&WHOLE")) return Error.BadArgList;
            if (markerSection(name, macro)) |sec| {
                section = sec;
                if (sec == .rest) rest_seen = true;
                if (sec == .key) p.has_key = true;
                continue;
            }
        }

        switch (section) {
            .required => {
                if (!isTarget(elem, macro)) return Error.TypeError;
                try p.required.append(allocator, elem);
            },
            .optional => {
                if (elem.isSymbol()) {
                    try p.optional.append(allocator, .{ .name = elem, .init = value.NIL, .supplied = value.NIL });
                } else if (elem.isCons()) {
                    const name = heap.car(elem);
                    if (!isTarget(name, macro)) return Error.TypeError;
                    const is = try parseInitSupplied(heap.cdr(elem));
                    try p.optional.append(allocator, .{ .name = name, .init = is.init, .supplied = is.supplied });
                } else return Error.BadArgList;
            },
            .rest => {
                if (rest_filled) return Error.BadArgList;
                if (!isTarget(elem, macro)) return Error.TypeError;
                p.has_rest = true;
                p.rest = elem;
                rest_filled = true;
            },
            .key => {
                if (elem.isSymbol()) {
                    try p.keys.append(allocator, .{
                        .kw = try keywordOf(ev, elem),
                        .name = elem,
                        .init = value.NIL,
                        .supplied = value.NIL,
                    });
                } else if (elem.isCons()) {
                    const head = heap.car(elem);
                    var kw: Value = undefined;
                    var name: Value = undefined;
                    if (head.isSymbol()) {
                        name = head;
                        kw = try keywordOf(ev, head);
                    } else if (head.isCons()) {
                        kw = heap.car(head);
                        if (!kw.isSymbol()) return Error.TypeError;
                        const name_tail = heap.cdr(head);
                        if (!name_tail.isCons()) return Error.BadArgList;
                        name = heap.car(name_tail);
                        if (!isTarget(name, macro)) return Error.TypeError;
                        if (!heap.cdr(name_tail).equalsRaw(value.NIL)) return Error.BadArgList;
                    } else return Error.BadArgList;
                    const is = try parseInitSupplied(heap.cdr(elem));
                    try p.keys.append(allocator, .{ .kw = kw, .name = name, .init = is.init, .supplied = is.supplied });
                } else return Error.BadArgList;
            },
            .aux => {
                if (elem.isSymbol()) {
                    try p.aux.append(allocator, .{ .name = elem, .init = value.NIL });
                } else if (elem.isCons()) {
                    const name = heap.car(elem);
                    if (!name.isSymbol()) return Error.TypeError;
                    const tail = heap.cdr(elem);
                    var init = value.NIL;
                    if (tail.isCons()) {
                        init = heap.car(tail);
                        if (!heap.cdr(tail).equalsRaw(value.NIL)) return Error.BadArgList;
                    } else if (!tail.equalsRaw(value.NIL)) return Error.BadArgList;
                    try p.aux.append(allocator, .{ .name = name, .init = init });
                } else return Error.BadArgList;
            },
        }
    }
    if (expect_env) return Error.BadArgList;
    if (rest_seen and !rest_filled and !p.has_rest) return Error.BadArgList;
    return p;
}

/// Structural validation only — no argument binding, no init evaluation.
/// `macro` permits macro-lambda-list syntax (`&body`, `&whole`,
/// `&environment`, nested patterns, dotted lists).
pub fn validate(ev: *Evaluator, params: Value, macro: bool) Error!void {
    return validateInner(ev, params, macro, true);
}

fn validateInner(ev: *Evaluator, params: Value, macro: bool, top: bool) Error!void {
    // A lambda list is parsed on every call, so its parts go on the host
    // stack unless there are too many of them.
    var buffer: [1024]u8 align(16) = undefined;
    var buffer_first = std.heap.BufferFirstAllocator.init(&buffer, ev.allocator);
    const allocator = buffer_first.allocator();
    var p = try parse(ev, allocator, params, macro, top);
    defer p.deinit(allocator);
    if (!macro) return;
    if (p.has_whole and p.whole.isCons()) try validateInner(ev, p.whole, true, false);
    for (p.required.items) |r| {
        if (r.isCons()) try validateInner(ev, r, true, false);
    }
    for (p.optional.items) |o| {
        if (o.name.isCons()) try validateInner(ev, o.name, true, false);
    }
    if (p.has_rest and p.rest.isCons()) try validateInner(ev, p.rest, true, false);
    for (p.keys.items) |k| {
        if (k.name.isCons()) try validateInner(ev, k.name, true, false);
    }
}

/// Parse `params` and bind `args` into `frame`. Init forms are evaluated in
/// the current environment, so they see parameters bound earlier in the list.
/// Bind one parameter. A symbol proclaimed special takes a dynamic binding
/// on the evaluator's shallow-binding stack instead of a frame slot.
fn bindVar(ev: *Evaluator, frame: *Frame, sym: Value, val: Value) Error!void {
    if (symbol_mod.symbol(sym).special) return ev.bindSpecial(sym, val);
    return frame.bind(ev.env.frameAllocator(), sym, val);
}

/// Whether one of the `declare` forms leading `body` declares `sym`
/// special, which makes a binding of it in that scope dynamic.
pub fn declaresSpecial(ev: *const Evaluator, body: Value, sym: Value) bool {
    var forms = body;
    while (forms.isCons()) : (forms = heap.cdr(forms)) {
        const form = heap.car(forms);
        if (heap.isString(form)) continue;
        if (!form.isCons() or !heap.car(form).equalsRaw(ev.sym_declare)) return false;
        var specs = heap.cdr(form);
        while (specs.isCons()) : (specs = heap.cdr(specs)) {
            const spec = heap.car(specs);
            if (!spec.isCons() or !heap.car(spec).equalsRaw(ev.sym_special)) continue;
            var names = heap.cdr(spec);
            while (names.isCons()) : (names = heap.cdr(names)) {
                if (heap.car(names).equalsRaw(sym)) return true;
            }
        }
    }
    return false;
}

/// Bind `sym` dynamically when it is special everywhere or `body`
/// declares it special, and in `frame` otherwise.
pub fn bindScoped(ev: *Evaluator, frame: *Frame, sym: Value, val: Value, body: Value) Error!void {
    if (declaresSpecial(ev, body, sym)) {
        try ev.bindSpecial(sym, val);
        return frame.bind(ev.env.frameAllocator(), sym, value.SPECIAL_DYNAMIC);
    }
    return bindVar(ev, frame, sym, val);
}

/// Mark in `frame` every symbol the `declare` forms leading `body`
/// declare special that the binding form did not bind, so a reference in
/// the body reads the value cell past any outer lexical binding.
pub fn markFreeSpecials(ev: *Evaluator, frame: *Frame, body: Value) Error!void {
    var forms = body;
    while (forms.isCons()) : (forms = heap.cdr(forms)) {
        const form = heap.car(forms);
        if (heap.isString(form)) continue;
        if (!form.isCons() or !heap.car(form).equalsRaw(ev.sym_declare)) return;
        var specs = heap.cdr(form);
        while (specs.isCons()) : (specs = heap.cdr(specs)) {
            const spec = heap.car(specs);
            if (!spec.isCons() or !heap.car(spec).equalsRaw(ev.sym_special)) continue;
            var names = heap.cdr(spec);
            while (names.isCons()) : (names = heap.cdr(names)) {
                const name = heap.car(names);
                if (name.isSymbol() and frame.find(name) == null) {
                    try frame.bind(ev.env.frameAllocator(), name, value.SPECIAL_DYNAMIC);
                }
            }
        }
    }
}

pub fn bindInto(ev: *Evaluator, params: Value, args: []const Value, frame: *Frame, body: Value) Error!void {
    // A lambda list is parsed on every call, so its parts go on the host
    // stack unless there are too many of them.
    var buffer: [1024]u8 align(16) = undefined;
    var buffer_first = std.heap.BufferFirstAllocator.init(&buffer, ev.allocator);
    const allocator = buffer_first.allocator();
    var p = try parse(ev, allocator, params, false, true);
    defer p.deinit(allocator);

    if (args.len < p.required.items.len) return Error.WrongArgCount;
    var pos: usize = 0;
    for (p.required.items) |sym| {
        try bindScoped(ev, frame, sym, args[pos], body);
        pos += 1;
    }

    for (p.optional.items) |opt| {
        if (pos < args.len) {
            try bindScoped(ev, frame, opt.name, args[pos], body);
            pos += 1;
            if (!opt.supplied.equalsRaw(value.NIL)) try bindScoped(ev, frame, opt.supplied, value.T, body);
        } else {
            try bindScoped(ev, frame, opt.name, try ev.eval(opt.init), body);
            if (!opt.supplied.equalsRaw(value.NIL)) try bindScoped(ev, frame, opt.supplied, value.NIL, body);
        }
    }

    const remaining = args[pos..];

    if (p.has_rest) {
        const list = try ev.heap.list(remaining);
        try bindScoped(ev, frame, p.rest, list, body);
    }

    if (p.has_key) {
        if (remaining.len % 2 != 0) return Error.ProgramError;
        for (remaining, 0..) |v, i| {
            if (i % 2 == 0 and !v.isSymbol()) return Error.ProgramError;
        }
        try bindKeys(ev, &p, remaining, frame, body);
    } else if (!p.has_rest and remaining.len > 0) {
        return Error.WrongArgCount;
    }

    for (p.aux.items) |a| {
        try bindScoped(ev, frame, a.name, try ev.eval(a.init), body);
    }
    try markFreeSpecials(ev, frame, body);
}

/// Match parsed `&key` parameters against `pairs` (a flat keyword/value
/// sequence) and bind them into `frame`. Duplicate keywords: first wins.
fn bindKeys(ev: *Evaluator, p: *const Parsed, pairs: []const Value, frame: *Frame, body: Value) Error!void {
    const aok = try ev.interner.internKeyword("ALLOW-OTHER-KEYS");

    var allow = p.allow_other;
    var j: usize = 0;
    while (j < pairs.len) : (j += 2) {
        if (pairs[j].equalsRaw(aok)) {
            if (!pairs[j + 1].equalsRaw(value.NIL)) allow = true;
            break;
        }
    }

    for (p.keys.items) |k| {
        var found = false;
        var jj: usize = 0;
        while (jj < pairs.len) : (jj += 2) {
            if (pairs[jj].equalsRaw(k.kw)) {
                try bindTarget(ev, k.name, pairs[jj + 1], frame, body);
                if (!k.supplied.equalsRaw(value.NIL)) try bindScoped(ev, frame, k.supplied, value.T, body);
                found = true;
                break;
            }
        }
        if (!found) {
            try bindTarget(ev, k.name, try ev.eval(k.init), frame, body);
            if (!k.supplied.equalsRaw(value.NIL)) try bindScoped(ev, frame, k.supplied, value.NIL, body);
        }
    }

    if (!allow) {
        var jj: usize = 0;
        while (jj < pairs.len) : (jj += 2) {
            const argkw = pairs[jj];
            if (argkw.equalsRaw(aok)) continue;
            var known = false;
            for (p.keys.items) |k| {
                if (k.kw.equalsRaw(argkw)) {
                    known = true;
                    break;
                }
            }
            if (!known) return Error.ProgramError;
        }
    }
}

/// Whether a macro lambda list has an `&environment` parameter at its
/// top level, the one place CLHS 3.4.4 allows it.
pub fn namesEnvironment(params: Value) bool {
    var rest = params;
    while (rest.isCons()) : (rest = heap.cdr(rest)) {
        const item = heap.car(rest);
        if (item.isSymbol() and std.mem.eql(u8, symbol_mod.symbol(item).name, "&ENVIRONMENT")) return true;
    }
    return false;
}

/// Bind a macro call `form` against a macro lambda list. `&whole` sees the
/// full form, the pattern proper destructures the form's cdr, and
/// `&environment` binds `env`. Special declarations leading `body` make
/// the bindings of the names they declare dynamic.
pub fn bindMacro(ev: *Evaluator, params: Value, form: Value, env: Value, frame: *Frame, body: Value) Error!void {
    if (!form.isCons()) return Error.TypeError;
    try destructure(ev, params, form, heap.cdr(form), env, true, frame, body);
    try markFreeSpecials(ev, frame, body);
}

/// Bind a destructuring pattern to `val` in `frame`, as `destructuring-bind`
/// does. The pattern may use the full macro lambda-list syntax except
/// `&environment`.
pub fn bindPattern(ev: *Evaluator, pattern: Value, val: Value, frame: *Frame, body: Value) Error!void {
    try bindTarget(ev, pattern, val, frame, body);
    try markFreeSpecials(ev, frame, body);
}

/// Bind `target` (a symbol or a nested pattern) to `val`. NIL is the empty
/// pattern: it binds nothing and requires `val` to be NIL.
fn bindTarget(ev: *Evaluator, target: Value, val: Value, frame: *Frame, body: Value) Error!void {
    if (target.equalsRaw(value.NIL)) {
        if (!val.equalsRaw(value.NIL)) return Error.WrongArgCount;
        return;
    }
    if (target.isSymbol()) return bindScoped(ev, frame, target, val, body);
    if (target.isCons()) return destructure(ev, target, val, val, value.NIL, false, frame, body);
    return Error.TypeError;
}

fn destructure(ev: *Evaluator, params: Value, whole: Value, args: Value, env: Value, top: bool, frame: *Frame, body: Value) Error!void {
    // A lambda list is parsed on every call, so its parts go on the host
    // stack unless there are too many of them.
    var buffer: [1024]u8 align(16) = undefined;
    var buffer_first = std.heap.BufferFirstAllocator.init(&buffer, ev.allocator);
    const allocator = buffer_first.allocator();
    var p = try parse(ev, allocator, params, true, top);
    defer p.deinit(allocator);

    if (p.has_whole) try bindTarget(ev, p.whole, whole, frame, body);
    if (p.has_env) try bindScoped(ev, frame, p.env_var, env, body);

    var list = args;
    for (p.required.items) |r| {
        if (!list.isCons()) return Error.WrongArgCount;
        try bindTarget(ev, r, heap.car(list), frame, body);
        list = heap.cdr(list);
    }

    for (p.optional.items) |opt| {
        if (list.isCons()) {
            try bindTarget(ev, opt.name, heap.car(list), frame, body);
            list = heap.cdr(list);
            if (!opt.supplied.equalsRaw(value.NIL)) try bindScoped(ev, frame, opt.supplied, value.T, body);
        } else {
            try bindTarget(ev, opt.name, try ev.eval(opt.init), frame, body);
            if (!opt.supplied.equalsRaw(value.NIL)) try bindScoped(ev, frame, opt.supplied, value.NIL, body);
        }
    }

    if (p.has_rest) try bindTarget(ev, p.rest, list, frame, body);

    if (p.has_key) {
        var pairs: std.ArrayList(Value) = .empty;
        defer pairs.deinit(ev.allocator);
        var cur = list;
        while (!cur.equalsRaw(value.NIL)) {
            if (!cur.isCons()) return Error.BadArgList;
            const kw = heap.car(cur);
            if (!kw.isSymbol()) return Error.ProgramError;
            const next = heap.cdr(cur);
            if (!next.isCons()) return Error.ProgramError;
            try pairs.append(ev.allocator, kw);
            try pairs.append(ev.allocator, heap.car(next));
            cur = heap.cdr(next);
        }
        try bindKeys(ev, &p, pairs.items, frame, body);
    } else if (!p.has_rest and !list.equalsRaw(value.NIL)) {
        return Error.WrongArgCount;
    }

    for (p.aux.items) |a| {
        try bindScoped(ev, frame, a.name, try ev.eval(a.init), body);
    }
}
