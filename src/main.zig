const std = @import("std");
const fslt = @import("fslt");

pub fn main(init: std.process.Init) !void {
    errdefer |err| if (err == std.mem.Allocator.Error.OutOfMemory) std.debug.print("buy more random-access memory\n", .{});

    _ = &init;

    // const start = std.Io.Clock.now(.real, init.io);

    try fslt.restricter.restrictFile(try std.Io.Dir.cwd().openDir(init.io, "proj_example", .{}), init.io, init.gpa, "main.fslt");

    // std.debug.print("\n{f}\n", .{ start.untilNow(init.io, .real) });
}
