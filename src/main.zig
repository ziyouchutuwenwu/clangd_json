const std = @import("std");

const clangd_json = @import("clangd_json");

pub fn main() !void {
    const gpa = std.heap.page_allocator;

    const args = try std.process.argsAlloc(gpa);
    defer std.process.argsFree(gpa, args);

    if (args.len < 2) {
        std.debug.print("用法: {s} xxx\n", .{args[0]});
        std.process.exit(1);
    }

    const dir_path = args[1];
    clangd_json.generateCompileCommands(gpa, dir_path) catch {
        std.debug.print("生成失败\n", .{});
        std.process.exit(1);
    };
    std.debug.print("生成成功\n", .{});
}

test "simple test" {
    const gpa = std.testing.allocator;
    var list: std.ArrayList(i32) = .empty;
    defer list.deinit(gpa);
    try list.append(gpa, 42);
    try std.testing.expectEqual(@as(i32, 42), list.pop());
}