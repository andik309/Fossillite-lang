const std = @import("std");
const utils = @import("utils.zig");

pub const lowerer = @import("lowerer.zig");
pub const inliner = @import("inliner.zig");

const Span = utils.Span;
const Instruction = lowerer.Instruction;

pub const Restricter = struct {
    inliner: inliner.Inliner,
    restricted_functions: []Func,

    pub const Func = struct {
        params: []const inliner.TypeIndex,
        body: []const RestrictedInstruction,
    };

    pub const StaticValue = struct {
        mutable: bool,
        init_value: inliner.ValueContainer
    };



    pub fn deinit(self: *Restricter) void {
        for (self.restricted_functions) |restricted_func| {
            self.inliner.gpa.free(restricted_func.params);
            for (restricted_func.body) |instr| {
                instr.deinit(self.inliner.gpa);
            }
            self.inliner.gpa.free(restricted_func.body);
        }
        self.inliner.gpa.free(self.restricted_functions);
        self.inliner.deinit();
    }



    pub fn restrict_func(self: *Restricter, index: usize) !void {
        var body: std.ArrayList(RestrictedInstruction) = .empty;
        var restriction_actions: std.ArrayList(struct{ usize, bool }) = .empty;
        defer restriction_actions.deinit(self.inliner.gpa);
        try restriction_actions.append(self.inliner.gpa, .{ self.inliner.func_defs.items[index].body.start, false });
        // std.debug.print("appended {}\n", .{ self.inliner.func_defs.items[index].body.start });

        var index_mapping: std.AutoHashMap(usize, usize) = .init(self.inliner.gpa); // IR index -> RIR index
        defer index_mapping.deinit();

        while (restriction_actions.items.len != 0) {
            const curr_action_index: usize = restriction_actions.items.len-1;

            switch (self.inliner.instructions.items[restriction_actions.items[curr_action_index].@"0"].tag) {
                .identifier => {
                    switch (self.inliner.getDeclOriginFromInstInfos(restriction_actions.items[curr_action_index].@"0").?) {
                        .static_value => |static_value_index| {
                            try index_mapping.put(restriction_actions.items[curr_action_index].@"0", body.items.len);
                            try body.append(self.inliner.gpa, .{ .static_value_ref = .{ .static_value_index = static_value_index } });
                        },
                    }

                    _ = restriction_actions.pop();
                },
                // .int => |d| {},

                // .decl => |d| {},
                // .assign => |d| {},
                // .ret => |d| {},

                .call => |d| {
                    if (!restriction_actions.items[curr_action_index].@"1") {
                        // for (0..d.args.len) |i| try restriction_actions.append(self.inliner.gpa, .{ d.args[d.args.len-1-i].start, false }); TODO
                        try restriction_actions.append(self.inliner.gpa, .{ d.callee.start, false });

                        restriction_actions.items[curr_action_index].@"1" = true;
                    } else {
                        const args = try self.inliner.gpa.alloc(usize, d.args.len);
                        for (args, d.args) |*out, arg| out.* = index_mapping.get(arg.start).?;

                        try index_mapping.put(restriction_actions.items[curr_action_index].@"0", body.items.len);
                        try body.append(self.inliner.gpa, .{ .call_ref = .{
                            .instr = index_mapping.get(d.callee.start).?,
                            .args = args,
                        } });

                        _ = restriction_actions.pop();
                    }
                },

                .block => |d| {
                    if (!restriction_actions.items[curr_action_index].@"1") {
                        for (0..d.body.len) |i| try restriction_actions.append(self.inliner.gpa, .{ d.body[d.body.len-1-i].start, false });

                        try index_mapping.put(restriction_actions.items[curr_action_index].@"0", body.items.len);
                        try body.append(self.inliner.gpa, .{ .block = .{
                            .len = undefined,
                        } });

                        restriction_actions.items[curr_action_index].@"1" = true;
                    } else {
                        const instr_index = index_mapping.get(restriction_actions.items[curr_action_index].@"0").?;
                        body.items[instr_index].block.len = body.items.len-instr_index;

                        _ = restriction_actions.pop();
                    }
                },

                // .struct_def => |d| {},

                // .func_def => |d| {},

                else => try utils.todoAsError(),
            }
        }

        self.restricted_functions[index].body = try body.toOwnedSlice(self.inliner.gpa);
        self.restricted_functions[index].params = try self.inliner.gpa.alloc(inliner.TypeIndex, 0); // TODO
    }
};

pub const RestrictedInstruction = union(enum) {
    int: Int,

    call_ref: CallRef,

    static_value_ref: StaticValueRef,

    block: Block,


    pub const Int = struct {
        bits: u16,
        value: []const u8, // .len = std.math.divCeil(bits, 8)
    };

    /// for optimizer
    pub const CallIndex = struct { func_index: usize, args: []const usize };
    pub const CallRef   = struct { instr: usize, args: []const usize };
    pub const CallPtr   = struct { instr: usize, args: []const usize };

    pub const StaticValueRef   = struct { static_value_index: usize };
    /// for optimizer
    pub const StaticValuePtr   = struct { static_value_index: usize };
    /// for optimizer
    pub const StaticValuePlain = struct { static_value_index: usize };

    pub const FuncRef = struct { func_index: usize };
    /// for optimizer
    pub const FuncPtr = struct { func_index: usize };

    pub const RemoveRef = struct { instr: usize };
    pub const AddressOf = struct { instr: usize };

    pub const Assign = struct { target: usize, value: usize };
    /// for optimizer
    pub const AssignStaticValue = struct { static_value_index: usize, value: usize };

    /// for optimizer
    pub const GetLocalDeclPlain = struct { decl_instr: usize };
    pub const GetLocalDeclRef   = struct { decl_instr: usize };
    /// for optimizer
    pub const GetLocalDeclPtr   = struct { decl_instr: usize };

    pub const Block = struct {
        len: usize, // including block instruction
    };

    pub const Decl = struct { name: []const u8, mutable: bool, initializer: usize, parent_block: usize };

    pub fn deinit(self: RestrictedInstruction, gpa: std.mem.Allocator) void {
        switch (self) {
            .int => |d| {
                gpa.free(d.value);
            },
        
            .call_ref => |d| {
                gpa.free(d.args);
            },
        
            .static_value_ref => {},
        
            .block => {},
        }
    }
};

pub fn restrict(inliner_: inliner.Inliner) !void {
    var restricter: Restricter = .{
        .inliner = inliner_,
        .restricted_functions = try inliner_.gpa.alloc(Restricter.Func, inliner_.func_defs.items.len),
    };
    defer restricter.deinit();

    for (0..restricter.restricted_functions.len) |i| {
        try restricter.restrict_func(i);
    }


    for (restricter.restricted_functions, 0..) |restricted_func, i| {
        std.debug.print("{}:\n", .{ i });

        for (restricted_func.body) |instr| {
            switch (instr) {
                .block => |d| {
                    std.debug.print("block: {}\n", .{ d });
                },
                .call_ref => |d| {
                    std.debug.print("call_ref: {}\n", .{ d });
                },
                .int => |d| {
                    std.debug.print("int: {}\n", .{ d });
                },
                .static_value_ref => |d| {
                    std.debug.print("static_value_ref: {}\n", .{ d });
                },
            }
        }
    }
}
