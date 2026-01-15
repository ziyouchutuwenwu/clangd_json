const std = @import("std");

const CompileCommand = struct {
    directory: []const u8,
    command: []const u8,
    file: []const u8,
};

pub fn generateCompileCommands(allocator: std.mem.Allocator, dir_path: []const u8) !void {
    const abs_dir_path = try std.fs.cwd().realpathAlloc(allocator, dir_path);
    defer allocator.free(abs_dir_path);

    const build_zig_path = try std.fs.path.join(allocator, &.{ abs_dir_path, "build.zig" });
    defer allocator.free(build_zig_path);

    const build_zig_content = try std.fs.cwd().readFileAlloc(allocator, build_zig_path, 1024 * 1024);
    defer allocator.free(build_zig_content);

    var c_source_files: std.ArrayListAligned([]const u8, null) = .empty;
    defer {
        for (c_source_files.items) |item| allocator.free(item);
        c_source_files.deinit(allocator);
    }

    var include_paths: std.ArrayListAligned([]const u8, null) = .empty;
    defer {
        for (include_paths.items) |item| allocator.free(item);
        include_paths.deinit(allocator);
    }

    var lines = std.mem.splitScalar(u8, build_zig_content, '\n');
    var in_c_source_block = false;
    var in_c_source_files_block = false;
    var c_source_root: ?[]const u8 = null;
    var in_include_path_block = false;

    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, "addCSourceFile(") != null and std.mem.indexOf(u8, line, "addCSourceFiles(") == null) {
            in_c_source_block = true;
        }

        if (std.mem.indexOf(u8, line, "addCSourceFiles(")) |_| {
            in_c_source_files_block = true;
        }

        if (std.mem.indexOf(u8, line, "addIncludePath")) |_| {
            in_include_path_block = true;
        }

        if (in_c_source_block) {
            if (std.mem.indexOf(u8, line, ".file")) |_| {
                if (std.mem.indexOf(u8, line, ".path(\"")) |start| {
                    const path_start = start + 7;
                    if (std.mem.indexOf(u8, line[path_start..], "\")")) |end| {
                        const file_path = try allocator.dupe(u8, line[path_start..][0..end]);
                        const abs_path = try std.fs.path.join(allocator, &.{ abs_dir_path, file_path });
                        try c_source_files.append(allocator, abs_path);
                    }
                }
            }
            if (std.mem.indexOf(u8, line, "});")) |_| {
                in_c_source_block = false;
            }
        }

        if (in_c_source_files_block) {
            if (std.mem.indexOf(u8, line, ".root")) |_| {
                if (std.mem.indexOf(u8, line, ".path(\"")) |start| {
                    const path_start = start + 7;
                    if (std.mem.indexOf(u8, line[path_start..], "\")")) |end| {
                        const root_path = try allocator.dupe(u8, line[path_start..][0..end]);
                        c_source_root = try std.fs.path.join(allocator, &.{ abs_dir_path, root_path });
                    }
                }
            }

            if (std.mem.indexOf(u8, line, ".files")) |_| {
                const files_content = line;
                if (std.mem.indexOf(u8, files_content, "&.{")) |start| {
                    const files_start = start + 3;
                    var brace_count: usize = 1;
                    var end_idx: ?usize = null;
                    for (files_content[files_start..], 0..) |c, i| {
                        if (c == '{') brace_count += 1;
                        if (c == '}') brace_count -= 1;
                        if (brace_count == 0) {
                            end_idx = files_start + i;
                            break;
                        }
                    }

                    if (end_idx) |end| {
                        const array_content = files_content[files_start..end];
                        var file_iter = std.mem.splitScalar(u8, array_content, '"');
                        var in_file = false;
                        while (file_iter.next()) |part| {
                            if (in_file) {
                                const trimmed = std.mem.trim(u8, part, ", ");
                                if (trimmed.len > 0) {
                                    const file_name = try allocator.dupe(u8, trimmed);
                                    if (c_source_root) |root| {
                                        const abs_path = try std.fs.path.join(allocator, &.{ root, file_name });
                                        try c_source_files.append(allocator, abs_path);
                                    }
                                }
                                in_file = false;
                            } else {
                                in_file = true;
                            }
                        }
                    }
                }
            }

            if (std.mem.indexOf(u8, line, "});")) |_| {
                in_c_source_files_block = false;
                if (c_source_root) |root| {
                    allocator.free(root);
                    c_source_root = null;
                }
            }
        }

        if (in_include_path_block) {
            if (std.mem.indexOf(u8, line, ".path(\"")) |start| {
                const path_start = start + 7;
                if (std.mem.indexOf(u8, line[path_start..], "\")")) |end| {
                    const include_path = try allocator.dupe(u8, line[path_start..][0..end]);
                    const abs_path = try std.fs.path.join(allocator, &.{ abs_dir_path, include_path });
                    try include_paths.append(allocator, abs_path);
                }
            }
            if (std.mem.indexOf(u8, line, ");")) |_| {
                in_include_path_block = false;
            }
        }
    }

    var compile_commands: std.ArrayListAligned(CompileCommand, null) = .empty;
    defer {
        for (compile_commands.items) |item| {
            allocator.free(item.directory);
            allocator.free(item.command);
            allocator.free(item.file);
        }
        compile_commands.deinit(allocator);
    }

    var command_buffer: std.ArrayListAligned(u8, null) = .empty;
    defer command_buffer.deinit(allocator);

    for (c_source_files.items) |file| {
        command_buffer.clearRetainingCapacity();

        try command_buffer.appendSlice(allocator, "clang");

        try command_buffer.appendSlice(allocator, " -x c");

        for (include_paths.items) |inc| {
            try command_buffer.appendSlice(allocator, " -I");
            try command_buffer.appendSlice(allocator, inc);
        }

        try command_buffer.appendSlice(allocator, " -std=c99");

        try command_buffer.appendSlice(allocator, " -isystem/usr/include");
        try command_buffer.appendSlice(allocator, " -isystem/usr/local/include");
        try command_buffer.appendSlice(allocator, " -isystem/usr/lib/clang/21/include");

        try command_buffer.appendSlice(allocator, " -c ");
        try command_buffer.appendSlice(allocator, file);

        const command = try command_buffer.toOwnedSlice(allocator);

        try compile_commands.append(allocator, CompileCommand{
            .directory = try allocator.dupe(u8, abs_dir_path),
            .command = command,
            .file = try allocator.dupe(u8, file),
        });
    }

    const output_path = try std.fs.path.join(allocator, &.{ abs_dir_path, "compile_commands.json" });
    defer allocator.free(output_path);

    const file = try std.fs.cwd().createFile(output_path, .{});
    defer file.close();

    var write_buffer: [4096]u8 = undefined;
    var writer = file.writer(&write_buffer);

    try writer.interface.writeAll("[\n");
    for (compile_commands.items, 0..) |cmd, i| {
        if (i > 0) try writer.interface.writeAll(",\n");
        try writer.interface.print("  {{\n", .{});
        try writer.interface.print("    \"directory\": \"{s}\",\n", .{cmd.directory});
        try writer.interface.print("    \"command\": \"{s}\",\n", .{cmd.command});
        try writer.interface.print("    \"file\": \"{s}\"\n", .{cmd.file});
        try writer.interface.writeAll("  }");
    }
    try writer.interface.writeAll("\n]\n");
    try writer.interface.flush();
}
