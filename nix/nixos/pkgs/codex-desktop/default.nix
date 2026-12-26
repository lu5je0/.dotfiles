{ pkgs, flake }:

# 官方 Linux 桌面包由上游适配 NixOS，启动命令为 chatgpt。
# 安装：nix profile add path:~/.dotfiles#codex-desktop
# 更新：在仓库根目录执行 nix flake update llm-agents，再 nix profile upgrade codex-desktop
let
  upstream = flake.packages.${pkgs.stdenv.hostPlatform.system}.chatgpt;
  patched = upstream.override {
    chatgpt-unwrapped = upstream.unwrapped.overrideAttrs (old: {
      postInstall = (old.postInstall or "") + ''
        archive="$out/lib/chatgpt/resources/app.asar"
        ${pkgs.asar}/bin/asar extract "$archive" app-src
        # 在 Chromium 更新 :focus-visible 前拦截 Super 本身，保留组合键、松键和 Tab 导航。
        entry=app-src/.vite/build/early-bootstrap.js
        cat > bootstrap.js <<'JS'
        require("electron").app.on("browser-window-created", (_, win) => {
          win.webContents.on("before-input-event", (event, input) => {
            if (input.type === "keyDown" && input.key === "Meta" &&
                !input.alt && !input.control && !input.shift) {
              event.preventDefault();
            }
          });
        });
        JS
        cat "$entry" >> bootstrap.js
        mv bootstrap.js "$entry"
        ${pkgs.asar}/bin/asar pack app-src "$archive" --unpack '*.node'
      '';
    });
  };
in
patched.overrideAttrs (old: {
  # 单独为 Codex 固定 Wayland，不依赖会话的 NIXOS_OZONE_WL。
  postInstall = (old.postInstall or "") + ''
    wrapProgram "$out/bin/chatgpt" --add-flags "--ozone-platform=wayland"
  '';
})
