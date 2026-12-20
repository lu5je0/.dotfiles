{
  description = "lu5je0's NixOS and macOS configuration";

  inputs = {
    # nixos
    nixpkgs.url = "https://channels.nixos.org/nixos-26.11/nixexprs.tar.zst";
    nixpkgs-unstable.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.zst";

    # darwin
    nixpkgs-darwin.url = "https://channels.nixos.org/nixpkgs-26.11/nixexprs.tar.zst";
    nixpkgs-darwin-unstable.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.zst";
    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/nix-darwin-26.11";
      inputs.nixpkgs.follows = "nixpkgs-darwin";
    };

    # 跟随上游更新，保留上游 nixpkgs 以复用桌面包依赖与缓存。
    llm-agents = {
      url = "github:numtide/llm-agents.nix";
    };

    panel-stats = {
      url = "github:lu5je0/panel-stats";
      flake = false;
    };

    arcglyph = {
      url = "github:lu5je0/arcglyph";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    fcitx5-wetypex = {
      url = "github:lu5je0/fcitx5-wetypex/8e6ef47b95d3166021ee6a366e32511e4653391e";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    wayland-scroll-factor = {
      url = "github:daniel-g-carrasco/wayland-scroll-factor";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      nixpkgs,
      nixpkgs-unstable,
      nix-darwin,
      ...
    }@inputs:
    let
      mkPkgs =
        source: system:
        import source {
          inherit system;
          config.allowUnfree = true;
        };

      mkNixosPackages =
        system:
        import ./nix/nixos/pkgs {
          inherit inputs;
          pkgs = mkPkgs nixpkgs system;
          pkgsUnstable = mkPkgs nixpkgs-unstable system;
        };

      mkDarwinPackages =
        system:
        import ./nix/darwin/pkgs {
          inherit inputs;
          pkgs = mkPkgs inputs.nixpkgs-darwin system;
        };

      mkNixosSystem =
        system: modules:
        nixpkgs.lib.nixosSystem {
          inherit system modules;
          specialArgs = {
            inherit inputs;
            pkgsUnstable = mkPkgs nixpkgs-unstable system;
          };
        };

      mkDarwinSystem =
        system: modules:
        nix-darwin.lib.darwinSystem {
          modules = [ { nixpkgs.hostPlatform = system; } ] ++ modules;
          specialArgs = {
            inherit inputs;
            pkgsUnstable = mkPkgs inputs.nixpkgs-darwin-unstable system;
          };
        };
    in
    {
      # 按平台导出本地包，供 nix build .#neovim 等命令独立构建。随系统安装的包由各平台的安装清单决定。
      packages = {
        x86_64-linux = mkNixosPackages "x86_64-linux";
        aarch64-linux = mkNixosPackages "aarch64-linux";
        aarch64-darwin = mkDarwinPackages "aarch64-darwin";
      };

      nixosConfigurations = {
        oneplus6 = mkNixosSystem "aarch64-linux" [
          ./nix/nixos/profiles/base.nix
          ./nix/nixos/hosts/oneplus6
          ./nix/nixos/profiles/phone.nix
          ./nix/nixos/modules/nas-mount.nix
        ];
        raider = mkNixosSystem "x86_64-linux" [
          ./nix/nixos/profiles/base.nix
          ./nix/nixos/hosts/raider
          ./nix/nixos/modules/nas-mount.nix
        ];
        huskar = mkNixosSystem "x86_64-linux" [
          ./nix/nixos/profiles/base.nix
          ./nix/nixos/hosts/huskar
          ./nix/nixos/modules/gaming
          ./nix/nixos/profiles/desktop.nix
          ./nix/nixos/modules/nas-mount.nix
          ./nix/nixos/modules/glances
        ];
        jerry = mkNixosSystem "x86_64-linux" [
          ./nix/nixos/profiles/base.nix
          ./nix/nixos/hosts/jerry
          ./nix/nixos/modules/gaming
          ./nix/nixos/profiles/desktop.nix
          ./nix/nixos/modules/nas-mount.nix
          inputs.wayland-scroll-factor.nixosModules.default
        ];
      };

      darwinConfigurations = {
        mac = mkDarwinSystem "aarch64-darwin" [
          ./nix/darwin
        ];
      };
    };
}
