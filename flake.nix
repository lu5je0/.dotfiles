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
      system = "x86_64-linux";
      pkgs = import nixpkgs {
        inherit system;
        config.allowUnfree = true;
      };
      pkgsDarwin = import inputs.nixpkgs-darwin {
        system = "aarch64-darwin";
        config.allowUnfree = true;
      };
      pkgsUnstableFor =
        system:
        import nixpkgs-unstable {
          inherit system;
          config.allowUnfree = true;
        };
      pkgsUnstable = pkgsUnstableFor system;
      commonPkgsFor = pkgs: import ./nix/common/pkgs { inherit pkgs inputs; };
      mkSystem =
        system: modules:
        nixpkgs.lib.nixosSystem {
          inherit system modules;
          specialArgs = {
            inherit inputs;
            pkgsUnstable = pkgsUnstableFor system;
          };
        };
    in
    {
      packages.${system} = import ./nix/nixos/pkgs {
        inherit pkgs pkgsUnstable inputs;
        commonPkgs = commonPkgsFor pkgs;
      };
      packages.aarch64-darwin = import ./nix/darwin/pkgs {
        pkgs = pkgsDarwin;
        inherit inputs;
        commonPkgs = commonPkgsFor pkgsDarwin;
      };

      darwinConfigurations.mac = nix-darwin.lib.darwinSystem {
        modules = [ ./nix/darwin ];
        specialArgs = {
          inherit inputs;
          pkgsUnstable = import inputs.nixpkgs-darwin-unstable {
            system = "aarch64-darwin";
            config.allowUnfree = true;
          };
        };
      };

      nixosConfigurations = {
        oneplus6 = mkSystem "aarch64-linux" [
          ./nix/nixos/profiles/base.nix
          ./nix/nixos/hosts/oneplus6
          ./nix/nixos/profiles/phone.nix
          ./nix/nixos/modules/nas-mount.nix
        ];
        raider = mkSystem system [
          ./nix/nixos/profiles/base.nix
          ./nix/nixos/hosts/raider
          ./nix/nixos/modules/nas-mount.nix
        ];
        huskar = mkSystem system [
          ./nix/nixos/profiles/base.nix
          ./nix/nixos/hosts/huskar
          ./nix/nixos/modules/gaming
          ./nix/nixos/profiles/desktop.nix
          ./nix/nixos/modules/nas-mount.nix
          ./nix/nixos/modules/glances
        ];
        jerry = mkSystem system [
          ./nix/nixos/profiles/base.nix
          ./nix/nixos/hosts/jerry
          inputs.wayland-scroll-factor.nixosModules.default
          ./nix/nixos/modules/gaming
          ./nix/nixos/profiles/desktop.nix
          ./nix/nixos/modules/nas-mount.nix
        ];
      };
    };
}
