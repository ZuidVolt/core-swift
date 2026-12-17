const std = @import("std");

pub fn build(b: *std.Build) void {
    const enable_net = b.option(bool, "net", "Enable Core.Net + EspWiFi + lwIP") orelse false;
    const port = b.option([]const u8, "port", "Serial port for flashing") orelse "/dev/cu.usbmodem101";

    const build_recipe = if (enable_net) "build-esp32c6-net" else "build-esp32c6";
    const build_cmd = b.addSystemCommand(&.{ "just", build_recipe });
    build_cmd.setCwd(b.path("../.."));

    const default_step = b.getInstallStep();
    default_step.dependOn(&build_cmd.step);

    const flash_recipe = if (enable_net) "flash-esp32c6-net" else "flash-esp32c6";
    const flash_cmd = b.addSystemCommand(&.{ "just", flash_recipe, port });
    flash_cmd.setCwd(b.path("../.."));

    const flash_step = b.step("flash", "Build and flash XIAO ESP32-C6 firmware");
    flash_step.dependOn(&flash_cmd.step);
}
